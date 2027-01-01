part of 'event_reducer.dart';

/// `user_message`：用户消息（每个 turn 的首个事件，见 Go 侧 `chat/enqueue.go`）。
void _applyUserMessage(_Reduction r, ChatEvent ev) {
  // 正文在 `payload['input']`，**不在** `payload['text']`——故不能直接用
  // [ChatEvent.text]（它对 user_message 恒为空串）。
  final text = _userMessageText(ev);
  final attachments = MessageAttachment.parseList(ev.payload?['attachments']);
  if (text.isEmpty && attachments.isEmpty) return;

  // 去重：`enqueue.go` 把 user_message 放进 `broadcasts`，即服务端**会**
  // 通过 SSE 推它；而 [ChatStreamController.send] 已用**同一 turnId** 插过
  // 一条乐观回显。不做去重就会渲染出「本地气泡 + 服务端气泡」两个。
  final items = r.items;
  final existing = _indexOfUserMessage(items, ev.turnId);
  final userItem = UserMessageItem(
    id: ev.eventId,
    createdAt: ev.createdAt,
    text: text,
    attachments: ev.payload?.containsKey('attachments') == true
        ? attachments
        : (existing != null && items[existing] is UserMessageItem
              ? (items[existing] as UserMessageItem).attachments
              : const []),
    turnId: ev.turnId,
    // 来源真源是事件 `source`：`twin/system/schedule` 要与用户输入区分。
    // 本地回显的 `client` 与未知值由 fromEventSource fail-open 为 user。
    inputSource: UserMessageInputSource.fromEventSource(ev.source),
    // 服务端 `user_message` 事件不带 agent_id（那是客户端回显独有的键）。
    // 原位替换时**保留**本地已知的那个，否则「重发」会在权威帧到达后
    // 丢掉 agent 选择——用户看到的输入框还选着某 agent，重发却换了人。
    agentId:
        _nonEmptyString(ev.payload?['agent_id']) ??
        (existing != null && items[existing] is UserMessageItem
            ? (items[existing] as UserMessageItem).agentId
            : null),
    // issue #52：`pending: true` 是乐观回显独有的键（[ChatStreamController.send]
    // 在请求在飞时注入；服务端权威帧不带它，`?? false` 落回常态）。
    // 转正（`_settleLocalEcho`）与权威帧到达都会原位替换成 false，
    // 故「发送中」是短暂状态；SSE 断线期间看到的 pending 只说明
    // 响应未落地——与 [isStreaming] 的清除路径同一取向（§5.8）。
    pending: ev.payload?['pending'] == true,
  );
  if (existing != null) {
    // 原位替换：保持它排在 assistant 流式段落之前。
    items[existing] = userItem;
  } else {
    items.add(userItem);
  }
}

/// `message`：正文帧。区分增量（追加）与权威帧（替换/接管）是本归约器的核心。
void _applyMessage(_Reduction r, ChatEvent ev) {
  final text = ev.text;
  if (text.isEmpty) return;

  final items = r.items;
  if (ev.isIncremental) {
    // 增量帧：追加；权威帧已封段时另开新段。
    final idx = r.currentAssistantIdx;
    if (idx != null &&
        items[idx] is AssistantMessageItem &&
        (items[idx] as AssistantMessageItem).isStreaming) {
      final prev = items[idx] as AssistantMessageItem;
      items[idx] = prev.copyWith(text: prev.text + text, isStreaming: true);
      r.pendingAssistantIdx = idx;
    } else {
      r.currentAssistantIdx = items.length;
      r.pendingAssistantIdx = items.length;
      items.add(
        AssistantMessageItem(
          id: r.textItemId(ev),
          createdAt: ev.createdAt,
          text: text,
          turnId: ev.turnId,
          isStreaming: true,
          agentId: ev.agentId,
        ),
      );
    }
  } else if (ev.isAuthoritativeFrame) {
    // 权威帧：先接回它自己那段流式文本（见 pendingAssistantIdx 的说明），
    // 没接上就按旧规则「替换当前段落 / 新建」。
    final adopted = EventReducer._adoptPending(
      items,
      r.pendingAssistantIdx,
      ev.turnId,
      text,
      isThought: false,
    );
    if (adopted != null) {
      r.currentAssistantIdx = adopted;
      r.pendingAssistantIdx = null;
      return;
    }
    final idx = r.currentAssistantIdx;
    if (idx != null && items[idx] is AssistantMessageItem) {
      items[idx] = (items[idx] as AssistantMessageItem).copyWith(
        text: text,
        isStreaming: false,
      );
    } else {
      r.currentAssistantIdx = items.length;
      items.add(
        AssistantMessageItem(
          id: r.textItemId(ev),
          createdAt: ev.createdAt,
          text: text,
          turnId: ev.turnId,
          isStreaming: false,
          agentId: ev.agentId,
        ),
      );
    }
  } else {
    // 非流式 message（如历史 timeline 里的完整消息）：独立成项。
    r.currentAssistantIdx = items.length;
    items.add(
      AssistantMessageItem(
        id: r.textItemId(ev),
        createdAt: ev.createdAt,
        text: text,
        turnId: ev.turnId,
        isStreaming: false,
        agentId: ev.agentId,
      ),
    );
  }
}

/// `message_interrupted`：中断快照。
void _applyMessageInterrupted(_Reduction r, ChatEvent ev) {
  // 中断快照接管本 turn 尚未被权威帧认领的增量；历史回放则独立成段。
  if (ev.text.isEmpty) return;
  final items = r.items;
  final pending = r.pendingAssistantIdx;
  if (pending != null &&
      pending < items.length &&
      items[pending] is AssistantMessageItem &&
      items[pending].turnId == ev.turnId) {
    items[pending] = (items[pending] as AssistantMessageItem).copyWith(
      text: ev.text,
      isStreaming: false,
      interrupted: true,
    );
  } else {
    items.add(
      AssistantMessageItem(
        id: r.textItemId(ev),
        createdAt: ev.createdAt,
        turnId: ev.turnId,
        text: ev.text,
        agentId: ev.agentId,
        interrupted: true,
      ),
    );
  }
  r.pendingAssistantIdx = null;
  r.currentAssistantIdx = null;
}

/// `thought`：思考段。与正文同构，但**不**沿用 `currentThoughtIdx` 做权威帧替换。
void _applyThought(_Reduction r, ChatEvent ev) {
  final text = ev.text;
  if (text.isEmpty) return;

  final items = r.items;
  if (ev.isIncremental) {
    final idx = r.currentThoughtIdx;
    if (idx != null && items[idx] is ThoughtItem) {
      final prev = items[idx] as ThoughtItem;
      items[idx] = prev.copyWith(text: prev.text + text, isStreaming: true);
      r.pendingThoughtIdx = idx;
    } else {
      r.currentThoughtIdx = items.length;
      r.pendingThoughtIdx = items.length;
      items.add(
        ThoughtItem(
          id: r.textItemId(ev),
          createdAt: ev.createdAt,
          text: text,
          turnId: ev.turnId,
          isStreaming: true,
        ),
      );
    }
  } else if (ev.isAuthoritativeFrame) {
    // 权威帧：快照是段内完整文本。先接回它自己那段流式文本，否则新建。
    //
    // ⚠️ 这里**不能**用 currentThoughtIdx 当替换目标：历史回放里一个
    // turn 的多轮思考都是无增量的权威帧，接续替换会把上一轮的思考段
    // 覆盖掉（正文丢失比多一段严重）。
    final adopted = EventReducer._adoptPending(
      items,
      r.pendingThoughtIdx,
      ev.turnId,
      text,
      isThought: true,
    );
    if (adopted != null) {
      r.currentThoughtIdx = adopted;
      r.pendingThoughtIdx = null;
      return;
    }
    r.currentThoughtIdx = items.length;
    items.add(
      ThoughtItem(
        id: r.textItemId(ev),
        createdAt: ev.createdAt,
        text: text,
        turnId: ev.turnId,
        isStreaming: false,
      ),
    );
  } else {
    // 非流式 thought（如历史 timeline 里的完整快照）：独立成项。
    r.currentThoughtIdx = items.length;
    items.add(
      ThoughtItem(
        id: r.textItemId(ev),
        createdAt: ev.createdAt,
        text: text,
        turnId: ev.turnId,
        isStreaming: false,
      ),
    );
  }
}

/// `error`：终态之一。
void _applyError(_Reduction r, ChatEvent ev) {
  // error 与 done 同属终态：服务端在超时/执行异常时会先发 error 再发 done，
  // 两者都意味着「本轮不会再产出」。对齐 webapp `terminalLifecycleFromEvent`。
  if (ev.turnId.isNotEmpty) r.terminalTurnIds.add(ev.turnId);
  // 是否给「重发」由服务端 code 决定（super_partyb#182）：OOM 与
  // internal_error 重发必然再撞同一面墙，限流/超时/挂死值得再试。
  // 历史事件与未来新 code 都没有 code 可依 → fail-open 保 true。
  // 详见 `ErrorCodeTraits.failOpen` 的两条理由。
  r.items.add(
    ErrorItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      message: ev.errorMessage ?? '未知错误',
      turnId: ev.turnId,
      code: ev.errorCode,
      detail: ev.errorDetail,
      isRecoverable: ErrorCodes.traits(ev.errorCode).retryable,
    ),
  );
}

/// `done`：终态，闭合所有流式段落。
void _applyDone(_Reduction r, ChatEvent ev) {
  // 同时登记到 terminalTurnIds——`done` 本身不产 item，若不在这里记录，
  // 归约结果就无法区分「已完成的 turn」与「回填出来仍在跑的 turn」
  // （见 terminalTurnIds 的说明）。
  if (ev.turnId.isNotEmpty) r.terminalTurnIds.add(ev.turnId);
  r.currentAssistantIdx = null;
  r.currentThoughtIdx = null;
  _sealStreaming(r.items);
}

/// `routing_selected`：归属判定结果（默认不占一行，合并进同 turn 的用户气泡）。
void _applyRoutingSelected(_Reduction r, ChatEvent ev) {
  // 归属判定结果。**默认不占一行**：绝大多数 `routing_selected` 是
  // `fixed_reuse` / `classify_reuse` 之类「就落在当前对话」的零信息量
  // 结论（webapp 也不在时间线渲染它），此前每个 turn 都多出一行「归属：
  // fixed_reuse」，把正文挤出视野。
  //
  // 现在的做法：把原始字段合并进**同 turn** 的 [UserMessageItem]（与
  // `agent_id` 的继承同一模式），由 UI 经 [routingAttributionNotice]
  // 决定是否在气泡上显示徽标；只有「孤儿事件」（找不到用户气泡：空文本
  // 消息被跳过 / 缓冲裁剪边界 / 旧数据缺 turnId）才回退成独立提示行，
  // 且**无聊的孤儿直接丢弃**、未知原因 fail-open 保留。
  final reason = ev.routingReason;
  final switched = ev.routingSwitched;
  final merged = _mergeRoutingIntoUserMessage(
    r.items,
    turnId: ev.turnId,
    reason: reason,
    switched: switched,
  );
  if (merged) return;
  if (switched || !isRoutineRoutingReason(reason)) {
    r.items.add(
      RoutingNoticeItem(
        id: ev.eventId,
        createdAt: ev.createdAt,
        turnId: ev.turnId,
        groupId: ev.routingGroupId,
        reason: reason,
        switched: switched,
      ),
    );
  }
}
