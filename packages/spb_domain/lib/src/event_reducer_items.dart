part of 'event_reducer.dart';

/// `confirmation_required`：确认卡（卡行 id 在 payload 的 `confirmation_id`）。
void _applyConfirmationRequired(_Reduction r, ChatEvent ev) {
  r.items.add(
    ConfirmationItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      question: ev.text.isNotEmpty
          ? ev.text
          : (ev.payload?['question']?.toString() ?? '需要确认'),
      options: _stringList(ev.payload?['options']),
      // ⚠️ 卡行 id，**不是** ev.eventId。两者由服务端独立生成：
      // `emitConfirmationRequired` 给事件 `ID: NewID()`，而卡行 id 来自
      // `EnsureConfirmationCard` 并作为 `confirmation_id` 放进 payload。
      // 用 ev.eventId 调 resolve 会 404（0 行受影响，无报错）。
      confirmationId: ev.payload?['confirmation_id']?.toString() ?? '',
      // group_id 必须带上：真实 resolve 路径是
      // /api/chat/groups/:group_id/confirmations/:id/resolve（issue #1）。
      // SSE 是 user 级订阅，事件自带的 groupId 就是该卡所属对话。
      groupId: ev.groupId,
    ),
  );
}

/// `visualization_published`：可视化卡片（按事件 id 幂等）。
void _applyVisualizationPublished(_Reduction r, ChatEvent ev) {
  if (!r.items.any((item) => item.id == ev.eventId)) {
    r.items.add(
      VisualizationItem(
        id: ev.eventId,
        createdAt: ev.createdAt,
        turnId: ev.turnId,
        groupId: ev.groupId,
        reference: VisualizationPublished.fromJson(ev.payload ?? {}),
      ),
    );
  }
}

/// `follow_up_suggested`：后续提问建议（空建议不产出卡片）。
void _applyFollowUpSuggested(_Reduction r, ChatEvent ev) {
  final suggestions = ev.followUpSuggestions;
  if (suggestions.isNotEmpty) {
    r.items.add(
      FollowUpSuggestionItem(
        id: ev.eventId,
        createdAt: ev.createdAt,
        turnId: ev.turnId,
        suggestions: suggestions,
        // 按下标对位：agent_id 是 omitempty，历史建议缺失为 null
        // （不切 agent，保持原行为）。长度不一致时 agentIdAt 越界
        // 返回 null，不会错位到别的建议上。
        agentIds: ev.followUpAgentIds,
      ),
    );
  }
}

/// `goal_gate_decision`：目标进度卡（同 turn 幂等，解析失败则不产出）。
void _applyGoalGateDecision(_Reduction r, ChatEvent ev) {
  // 目标进度卡：只渲染 spec_schema 能解析出来的情形——解析失败（形状
  // 漂移/损坏）时**不产出该项**，时间线其余部分照常。
  // 与 webapp 同语义：每 turn 取最后一条（多轮续跑只展示最新进度），
  // 故同 turn 已有时替换。
  final doc = parseSpecUi(ev.specSchema);
  if (doc != null) {
    _upsertGoalProgress(
      r.items,
      GoalProgressItem(
        id: ev.eventId,
        createdAt: ev.createdAt,
        turnId: ev.turnId,
        spec: doc,
      ),
    );
  }
}

/// `routing_feedback_request`：归属反馈请求卡（同 turn 幂等）。
void _applyRoutingFeedbackRequest(_Reduction r, ChatEvent ev) {
  // 归属反馈请求：turn **完成后**问用户「这条消息归到这个对话对吗」。
  // 语义真源在 payload 的 question/options[]（spec 是服务端另一路呈现，
  // 客户端忽略是设计内路径，见 FeedbackRequestItem 的类文档）。
  //
  // token 缺失时仍然入表（服务端不变量是「产出事件 ⇒ 必有 token」，
  // 缺失属异常载荷），但 canResolve=false，UI 会禁用按钮。
  _upsertFeedbackRequest(
    r.items,
    FeedbackRequestItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      token: ev.feedbackToken,
      question: ev.feedbackQuestion,
      options: ev.feedbackOptions,
      chosenGroupId: ev.feedbackChosenGroupId,
      evaluatedTurnId: ev.feedbackEvaluatedTurnId ?? ev.turnId,
    ),
  );
}

/// `habit_suggestion_created`：习惯候选建议卡（唯一入口，缺 suggestion_id 不产出）。
void _applyHabitSuggestionCreated(_Reduction r, ChatEvent ev) {
  // 习惯候选建议：服务端检测到周期性行为后发的事件，是用户看到建议卡
  // 的**唯一**入口（webapp / 小程序均渲染）。
  //
  // 之前该事件落到 `default:` 分支被静默丢弃——同 `agent.file.*` 曾被
  // 吐掉 2927 条的缺陷类别。显式分支是本次修复的核心。
  //
  // payload 不完整（无 suggestion_id）时**不产出该项**：没有身份键
  // 就无法与后续 resolved 合并，也无法提交 accept/dismiss。
  final suggestion = HabitSuggestion.fromEventPayload(
    ev.payload ?? const {},
    groupId: ev.groupId,
    userId: ev.userId,
    createdAt: ev.createdAt,
  );
  if (suggestion != null) {
    _upsertHabitSuggestion(
      r.items,
      HabitSuggestionItem(
        id: ev.eventId,
        createdAt: ev.createdAt,
        turnId: ev.turnId,
        suggestionId: suggestion.id,
        topicKey: suggestion.topicKey,
        triggerType: suggestion.triggerType,
        triggerConfig: suggestion.triggerConfig,
        preferredAgentId: suggestion.preferredAgentId,
        targetAcceptanceLevel: suggestion.targetAcceptanceLevel,
        confidence: suggestion.confidence,
        reasons: suggestion.reasons,
        evidence: suggestion.evidence,
        editableFields: suggestion.editableFields,
      ),
    );
  }
}

/// `habit_auto_run_completed`：习惯自动执行完成（终态通知，无 topic_key 也产出）。
void _applyHabitAutoRunCompleted(_Reduction r, ChatEvent ev) {
  // 习惯自动执行完成：习惯回环的 Reward 环，给用户「服务端真的帮你
  // 跑了一轮」的可见反馈。
  //
  // 之前该事件落到 `default:` 分支被静默丢弃——与
  // `habit_suggestion_created` 同因（不在 `chatbus/broker.go` 的
  // 常量表里，只对着 broker.go 做镜像必然漏掉）。
  //
  // ⚠️ Go 侧当前**不产出**本事件（见 [EventTypes.habitAutoRunCompleted]
  // 的说明）：本分支是按已冻结契约实现的前向兼容，一旦补齐即刻生效。
  //
  // 无 topic_key 也**照常产出**（与建议卡不同）：本项不靠它作身份键，
  // 空 topic 只会渲染成「未命名习惯」，比整条事件消失好得多。
  _upsertHabitAutoRun(
    r.items,
    HabitAutoRunItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      topicKey: ev.habitAutoRunTopicKey ?? '',
      runId: ev.habitAutoRunRunId,
      patternId: ev.habitAutoRunPatternId,
      serverSummary: ev.habitAutoRunSummary,
    ),
  );
}

/// `habit_pattern_recalibrated`：习惯规则校准通知。
void _applyHabitPatternRecalibrated(_Reduction r, ChatEvent ev) {
  // 习惯规则校准：根据反馈把「将来会多频繁地打扰你」改了。
  //
  // 这条是 #116 的目录对拍测试抓到的第一个真 bug：服务端有产出点
  // （`chatpipeline` 的反馈提交路径）、webapp 已渲染、目录写着
  // `consumers: ["webapp","miniapp","flutter"]`，而本仓**没有 case**，
  // 落到 `default:` 静默丢弃。用户看到的现象就是「它突然不提醒我了 /
  // 突然又开始提醒了」，且没有任何解释。
  //
  // 无 topic_key 也照常产出（与 [HabitAutoRunItem] 同一取向）：本项不靠它
  // 作身份键，空 topic 只会渲染成「未命名习惯」。
  _appendIfAbsent(
    r.items,
    HabitRecalibrationItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      topicKey: ev.habitRecalibrationTopicKey ?? '',
      previousLevel: ev.habitRecalibrationPreviousLevel ?? '',
      nextLevel: ev.habitRecalibrationNextLevel ?? '',
      reason: ev.habitRecalibrationReason ?? '',
      blockingRatio: ev.habitRecalibrationBlockingRatio,
      acceptanceRatio: ev.habitRecalibrationAcceptanceRatio,
    ),
  );
}

/// `goal_gate_stopped`：Goal Gate 终止（目标达成 / 达轮次上限 / 受阻或出错）。
void _applyGoalGateStopped(_Reduction r, ChatEvent ev) {
  // Goal Gate 终止（目标达成 / 达到自动轮次上限 / 任务受阻或出错）。
  //
  // 之前该事件落到 `default:` 分支被静默丢弃，尽管
  // `EventTypes.timelineVisible` 早已收录它（见 event_types.dart 的集合）
  // ——即「集合说它可见、实现却把它丢了」。后果是用户看到 agent 不再
  // 自动续跑却没有任何解释。
  //
  // payload 无通用 `content` 字段，文案由 [GoalGateStoppedItem.message]
  // 按 reason 映射（与 miniapp `goalGateStoppedContent()` 逐条一致）。
  // reason 缺失（异常载荷）时仍**照常产出**：兜底文案「自动推进已停止」
  // 仍传达结论，比整条事件消失好得多（与 [HabitAutoRunItem] 同取向）。
  r.items.add(
    GoalGateStoppedItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      reason: ev.payload?['reason']?.toString() ?? '',
      detail: _nonEmptyString(ev.payload?['detail']),
      autoTurnCount: _intOrNull(ev.payload?['auto_turn_count']),
      maxAutoTurns: _intOrNull(ev.payload?['max_auto_turns']),
    ),
  );
}

/// `goal_gate_replan`：任务轮次诊断通知（本轮改成「先诊断规划」）。
void _applyGoalGateReplan(_Reduction r, ChatEvent ev) {
  // 任务轮次诊断通知：同一任务占用轮次达阈值，本轮改成「先诊断规划」。
  //
  // 此前它既在 `EventTypes.timelineVisible` 之外、也没有 case，直接落到
  // `default:` 被静默丢弃——用户只看到一轮没有正文推进的回复，无从知道
  // 那是平台主动止损。字段缺失时仍**照常产出**：文案退化为「已占用多轮」
  // 而不是编造 0 轮（见 [GoalGateReplanItem.userText]）。
  r.items.add(
    GoalGateReplanItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      taskTitle: ev.payload?['task_title']?.toString() ?? '',
      rounds: _intOrNull(ev.payload?['rounds']),
      threshold: _intOrNull(ev.payload?['threshold']),
      reason: ev.payload?['reason']?.toString() ?? '',
    ),
  );
}

/// `schedule_created`：自动续跑已排程（与 `goal_gate_stopped` 成对）。
void _applyScheduleCreated(_Reduction r, ChatEvent ev) {
  // 自动续跑已排程（Goal Gate 即将继续）。
  //
  // 与上面的 `goal_gate_stopped` 是**一对**：本项说「即将继续」，后者说
  // 「已停止」。此前它落在 `default:` 分支被静默丢弃，用户看到界面静止
  // 时无法区分「在等一会儿接着跑」与「已经停了」。
  //
  // delay_seconds 缺失（异常载荷）时仍**照常产出**：文案退化为
  // 「已排入下一轮自动继续」而不编造秒数（见 [ScheduleCreatedItem.userText]），
  // 比整条事件消失好得多（与 [HabitAutoRunItem] 同取向）。
  r.items.add(
    ScheduleCreatedItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      delaySeconds: ev.scheduleDelaySeconds,
      reason: ev.payload?['reason']?.toString() ?? '',
      autoTurnCount: _intOrNull(ev.payload?['auto_turn_count']),
      maxAutoTurns: _intOrNull(ev.payload?['max_auto_turns']),
    ),
  );
}

/// `pigo_session_missing`：会话绑定失效（诊断事件，历史里唯一解释）。
void _applyPigoSessionMissing(_Reduction r, ChatEvent ev) {
  // 会话绑定失效（幽灵 session_id）：服务端已清空绑定、本轮新建会话。
  //
  // 这是**诊断事件**（Go 侧 `Diagnostic: true`），默认只落库不广播，
  // 故主要在拉 timeline 历史时到达——但它的价值恰恰在历史里：用户
  // 回头看会发现「这里开始 agent 不记得上下文了」，本条是唯一解释。
  //
  // content 为空时仍产出：正文缺失说明载荷异常，但「会话绑定失效」
  // 这个结论本身仍值得展示（用兜底文案，不编造 session_id）。
  r.items.add(
    DiagnosticNoticeItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      content:
          _nonEmptyString(ev.payload?['content']) ?? '检测到失效的会话绑定，本次将新建会话继续',
      sessionId: _nonEmptyString(ev.payload?['session_id']),
    ),
  );
}

/// `default`：契约漂移出口 + 控制事件丢弃。
void _applyUnhandledEvent(_Reduction r, ChatEvent ev) {
  // 契约漂移出口（issue #116 / #117）：服务端新增了本仓**不认识**、
  // 又会落库、又不是诊断类的事件类型时，产一行「未知事件（type）×N」。
  //
  // WHY 在 default 的最前面且立即 return：这类事件没有任何已知的归约
  // 语义，能做的只有「让它可见」。判据与三条件的理由见
  // [EventTypes.shouldSurfaceUnknown]（控制类在 [EventTypes.diagnosticOnly]
  // 里登记，不会被误当成新的时间线事件刷屏）。
  if (EventTypes.shouldSurfaceUnknown(
    eventType: ev.eventType,
    transient: ev.transient,
    diagnostic: ev.diagnostic,
  )) {
    // 重放/回填交叠会让**同一条**事件在输入里出现两次（SSE cursor 与
    // timeline 重叠窗口）。按 eventId 去重，避免计数虚高；无 eventId
    // 的按到达顺序计（它们本来就无法判定重复）。
    if (ev.eventId.isEmpty || r.unknownSeenEventIds.add(ev.eventId)) {
      _appendUnknownEvent(r.items, ev);
    }
    return;
  }

  // heartbeat / gate_evaluated / gate_completed / gate_error / tts_* 等
  // 控制事件不进入对话列表，也不进 gate 决策通道。
  //
  // ⚠️ `adaptive_decision` / `goal_gate_decision` **不在**本分支的
  // 「丢弃」之列：它们已在循环顶部经 `gateDecisionFrom(ev)` 收进 gate
  // 决策通道（见 ReductionResult.gateDecisions）。这正是修复前的缺口——
  // 常量已在 EventTypes 声明，但归约器把这两类连同上面的噪声事件一起
  // 静默丢弃了。
  //
  // ⚠️ `goal_gate_stopped` / `pigo_session_missing` / `schedule_created`
  // **都不再**在本分支的「丢弃」之列（此前它们确实落在这里）：前两者
  // 是 Goal Gate 终止与上下文丢失的唯一可见信号，后者是「即将继续」
  // 的唯一信号。三者都在上方有显式 case——`EventTypes.timelineVisible`
  // 早已收录它们，而实现漏了分支，这正是「集合与实现单侧漂移」的形态
  // （由 `event_types_consistency_test.dart` 守卫）。
  //
  // ⚠️ 该分支也**不**包含 `agent.file.*`（已在上方 case 处理）。
  // 文件卡依赖产物事件。将事件移入此分支前，须确认已有对应的归约或消费路径。
  //
  // ⚠️ `group_title_updated` 落在这里是**有意**的，不是遗漏：它是
  // Transient 的「你手上的标题过期了」通知，真源在 `chat_groups.title`，
  // 时间线里不该出现「已改名」气泡。它由 `GroupUpdate.fromEvent`
  // 归一后走 `groupUpdates` 通道驱动列表刷新
  // （见 `ChatStreamController._onFrame` 的例外推送）。
}

/// 插入或替换目标进度卡（同 turn 幂等，与 webapp「每 turn 取最后一条」一致）。
///
/// 多轮续跑会产生多条 goal_gate_decision（每轮一条），不替换的话时间线
/// 会堆一堆过期进度。以事件 id 为身份键：replace 后 [GoalProgressItem.id]
/// 保持**最新那条的 id**（列表 diff 以它为准）。
void _upsertGoalProgress(
  List<ConversationItem> items,
  GoalProgressItem incoming,
) {
  if (incoming.turnId.isNotEmpty) {
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (it is GoalProgressItem && it.turnId == incoming.turnId) {
        items[i] = incoming;
        return;
      }
    }
  }
  items.add(incoming);
}

/// 插入习惯自动执行完成项（按事件 id 幂等）。
///
/// ## 为什么用事件 id 而不是 runId
///
/// 同一事件会在「SSE cursor 回放」与「timeline 回填」的交叠窗口到达两次；
/// 两者带的是**同一个 eventId**，故按 id 去重即可。用 `runId` 会在载荷缺它
/// （旧载荷/降级载荷）时失去幂等性，而事件 id 是 ChatEvent 必有的。
///
/// 与 [_upsertHabitSuggestion] 不同：本项是**终态通知**（无后续事件改写它），
/// 故不保留旧字段，重复到达时以先到者为准（不重建、不刷 createdAt——
/// 列表排序不应因重放而漂移）。
void _upsertHabitAutoRun(
  List<ConversationItem> items,
  HabitAutoRunItem incoming,
) {
  for (final it in items) {
    if (it is HabitAutoRunItem && it.id == incoming.id) return;
  }
  items.add(incoming);
}

/// 仅在 id 不存在时追加（重放/回填交叠时同一事件会到达两次）。
void _appendIfAbsent(List<ConversationItem> items, ConversationItem item) {
  for (final it in items) {
    if (it.id == item.id && it.runtimeType == item.runtimeType) return;
  }
  items.add(item);
}

/// 未知事件按 `(turnId, eventType)` 合并计数（见 [UnknownEventItem] 的类文档）。
void _appendUnknownEvent(List<ConversationItem> items, ChatEvent ev) {
  final id = 'unknown:${ev.turnId}:${ev.eventType}';
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    if (it is UnknownEventItem && it.id == id) {
      items[i] = it.bumped();
      return;
    }
  }
  items.add(
    UnknownEventItem(
      id: id,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      eventType: ev.eventType,
    ),
  );
}

/// 插入或更新习惯建议卡（按 suggestionId 幂等）。
///
/// ## 为什么不用 turnId 作幂等键
///
/// 同一 turn 上可能有多条不同的建议（不同 suggestion_id），也可能一条
/// created + 一条 resolved。按 turnId 合并会把不同建议错并成一张。
///
/// ## 重放时保留先到者的 createdAt
///
/// SSE cursor 回放与 timeline 回填交叠时同一事件会到达两次。若每次都把
/// createdAt 换成新值，列表排序会因重放而漂移（用户看到卡片位置跳动）。
/// 故更新时保留原卡的 createdAt 与 id。
void _upsertHabitSuggestion(
  List<ConversationItem> items,
  HabitSuggestionItem incoming,
) {
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    if (it is HabitSuggestionItem && it.suggestionId == incoming.suggestionId) {
      items[i] = incoming.copyWith(
        // 保留已处理状态：resolved 先于 created 到达的反常序下，
        // 不能因为来了一个「未处理」的 created 就把已处理重置。
        userFeedback: it.userFeedback,
        resolvedPatternId: it.resolvedPatternId,
        snoozeUntil: it.snoozeUntil,
      );
      return;
    }
  }
  items.add(incoming);
}

/// 把 `habit_suggestion_resolved` 应用到已存在的建议卡上。
///
/// 无匹配卡时**什么都不做**（不新建）——resolved 不带 `rule_draft`，
/// 新建出来的卡会缺 topic_key 与触发配置。见调用点的说明。
void _applyHabitSuggestionResolved(List<ConversationItem> items, ChatEvent ev) {
  final suggestionId = ev.habitSuggestionId;
  if (suggestionId == null) return;
  // `action` 是请求动作（accept/dismiss/snooze/edit_and_accept），
  // `user_feedback` 是写库值（accepted/dismissed/snoozed）。
  // 优先读 user_feedback；缺失时从 action 推（兼容旧载荷）。
  final feedback =
      HabitUserFeedback.from(ev.habitUserFeedback) ??
      HabitUserFeedback.from(
        HabitSuggestionAction.from(ev.habitResolvedAction)?.feedback,
      );
  if (feedback == null) return;
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    if (it is HabitSuggestionItem && it.suggestionId == suggestionId) {
      items[i] = it.copyWith(
        userFeedback: feedback,
        resolvedPatternId: ev.habitResolvedPatternId,
        snoozeUntil: ev.habitSnoozeUntil,
      );
      return;
    }
  }
}

/// 插入或替换归属反馈请求（同 turn 幂等）。
///
/// ## 为什么按 evaluatedTurnId 幂等
///
/// 服务端用 partial unique index（迁移 0025）保证同一 turn 只有一条反馈
/// 请求；但客户端会看到**重放**（SSE cursor 回放 + timeline 回填的交叠窗口）。
/// 不幂等的话，同一次登录会出现两张同问题卡片。
///
/// 同 turn 已有请求时**保留原卡、不新增**（服务端也只存一条）；若新事件的
/// 字段更完整（如历史回填先到的是无 token 的降级载荷），就地更新原卡——
/// createdAt 取原卡的（排序不应因重放漂移）。
void _upsertFeedbackRequest(
  List<ConversationItem> items,
  FeedbackRequestItem incoming,
) {
  // evaluatedTurnId 语义优先（它与请求事件的 turnId 可以不同）；
  // 请求事件必挂在一个 turn 上，故回退后非空。
  final turnKey = incoming.evaluatedTurnId ?? incoming.turnId;
  if (turnKey.isNotEmpty) {
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (it is! FeedbackRequestItem) continue;
      final existingKey = it.evaluatedTurnId ?? it.turnId;
      if (existingKey == turnKey) {
        // 同 turn 已有：保留原卡身份，仅当新载荷更完整时补字段。
        if (it.token.isEmpty && incoming.token.isNotEmpty) {
          items[i] = FeedbackRequestItem(
            id: it.id,
            createdAt: it.createdAt,
            turnId: it.turnId,
            token: incoming.token,
            question: incoming.question.isNotEmpty
                ? incoming.question
                : it.question,
            options: incoming.options.isNotEmpty
                ? incoming.options
                : it.options,
            chosenGroupId: it.chosenGroupId ?? incoming.chosenGroupId,
            evaluatedTurnId: it.evaluatedTurnId,
            resolved: it.resolved,
          );
        }
        return;
      }
    }
  }
  items.add(incoming);
}

/// 把 [turnId] 上的归属反馈请求标记为已答。
///
/// 与 [_markConfirmationResolved] 同构：从后往前找第一条同 turn 且未解决的
/// 请求。[turnId] 为空时退化为「最近一条未解决」（历史数据或异常事件下
/// 宁可多标一张，也不静默丢掉状态变更）。
void _markFeedbackResolved(List<ConversationItem> items, String turnId) {
  for (var i = items.length - 1; i >= 0; i--) {
    final it = items[i];
    if (it is! FeedbackRequestItem || it.resolved) continue;
    // 匹配键是被评价的 turn（与请求事件的 evaluated_turn_id 一致），
    // 其次退而用请求事件自身的 turnId（两者通常相同）。
    final matches =
        turnId.isNotEmpty &&
        (it.evaluatedTurnId == turnId || it.turnId == turnId);
    if (!matches) continue;
    items[i] = it.copyWith(resolved: true);
    return;
  }
}

/// 把 [turnId] 上最近一条未解决的确认卡标记为已解决。
///
/// ## 为什么必须按 turnId 匹配
///
/// 原实现（内联在 `confirmationResolved` 分支里）只找「最近一条未解决」，
/// 并不校验 turn 归属，而注释却写着「按 turnId 匹配」——两者不一致。
///
/// 这个缺口在 `confirmationExpired` 接入后**会真的出错**：该事件由 turn worker
/// 按 turn 发出（`writeConfirmationExpired(ctx, turn)`），当多个 turn 同时挂着
/// 确认卡时，A 的过期事件会把 B 的卡片误标为已解决。故此处补上归属校验。
///
/// [turnId] 为空时（历史数据或异常事件）退化为「最近一条未解决」，
/// 宁可多标一张也不静默丢掉状态变更。
void _markConfirmationResolved(List<ConversationItem> items, String turnId) {
  for (var i = items.length - 1; i >= 0; i--) {
    final it = items[i];
    if (it is! ConfirmationItem || it.resolved) continue;
    if (turnId.isNotEmpty && it.turnId != turnId) continue;
    items[i] = ConfirmationItem(
      id: it.id,
      createdAt: it.createdAt,
      turnId: it.turnId,
      question: it.question,
      options: it.options,
      resolved: true,
      // 必须带上卡行 id 与 groupId：标记已解决只是渲染状态，而 resolve 调用
      // 两者都需要（路径含 group_id，见 issue #1）。
      // 若此处丢失，同一 turn 上「先解决的卡」会退化为不可 resolve 的项
      // （例如重绘后 UI 需要重新读取该卡）。
      confirmationId: it.confirmationId,
      groupId: it.groupId,
    );
    return;
  }
}

/// `user_message` 的正文：优先 `payload['input']`，回退 [ChatEvent.text]。
///
/// 只接受 String 与数字的字符串形式（`input` 恒为字符串，但防御异常载荷）。
String _userMessageText(ChatEvent ev) {
  final raw = ev.payload?['input'];
  if (raw is String) return raw;
  if (raw != null) return raw.toString();
  return ev.text;
}

/// 找同一 turn 上已有的用户消息项（用于乐观回显与服务端事件的去重）。
///
/// 倒序扫描：取最近一条，与其余「按 turn 闭合」的逻辑保持一致的取向。
int? _indexOfUserMessage(List<ConversationItem> items, String turnId) {
  if (turnId.isEmpty) return null;
  for (var i = items.length - 1; i >= 0; i--) {
    final it = items[i];
    if (it is UserMessageItem && it.turnId == turnId) return i;
  }
  return null;
}

/// 把 `routing_selected` 的原始字段合并进**同 turn** 的 [UserMessageItem]。
///
/// 返回是否找到并合并了目标项；false = 孤儿事件，调用方回退成独立提示行。
///
/// ## 两个易错点
///
/// - **item.id 保持不变**（不换成路由事件的 eventId）：id 是列表 diff 的
///   键，换掉会重挂整个气泡；后续事件仍按 turnId 找它，无碍。
/// - **必须新建实例**而非改旧对象：[ConversationItem] 家族全是不可变值类型
///   （[AssistantMessageItem.copyWith] 同型），原地改引用可变字段会在
///   `identical` 缓存（§6.47 气泡实例缓存）与测试断言上同时出错。
bool _mergeRoutingIntoUserMessage(
  List<ConversationItem> items, {
  required String turnId,
  required String? reason,
  required bool switched,
}) {
  final idx = _indexOfUserMessage(items, turnId);
  if (idx == null) return false;
  final prev = items[idx] as UserMessageItem;
  if (prev.routingReason == reason && prev.routingSwitched == switched) {
    return true;
  }
  items[idx] = UserMessageItem(
    id: prev.id,
    createdAt: prev.createdAt,
    text: prev.text,
    turnId: prev.turnId,
    agentId: prev.agentId,
    inputSource: prev.inputSource,
    routingReason: reason,
    routingSwitched: prev.routingSwitched || switched,
    pending: prev.pending,
    attachments: prev.attachments,
  );
  return true;
}

/// 把仍在 streaming 的段落标记为完成（收到 done 或流中断时调用）。
void _sealStreaming(List<ConversationItem> items) {
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    if (it is AssistantMessageItem && it.isStreaming) {
      items[i] = it.copyWith(isStreaming: false);
    } else if (it is ThoughtItem && it.isStreaming) {
      items[i] = it.copyWith(isStreaming: false);
    } else if (it is ToolCallItem && !it.isComplete) {
      // 未收到结果的工具调用标记为完成（带提示），避免 UI 永远转圈。
      items[i] = it.copyWith(isComplete: true, output: '(无输出)');
    }
  }
}

List<String> _stringList(Object? v) {
  if (v is! List) return const [];
  return v.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
}

/// 取非空字符串，空串/空白串/非字符串均归 null。
///
/// 服务端用 `omitempty` 与空串两种方式表达「没有」，故不能只判 null——
/// 把空串当「有值」会让 UI 渲染出空白行（如 `detail: ""`）。
String? _nonEmptyString(Object? v) {
  if (v is! String) return null;
  final t = v.trim();
  return t.isEmpty ? null : t;
}

/// 取整数，非 num / 非有限值归 null。
///
/// JSON 解码可能给出 `double`（如 `3.0`），故不能直接 `as int?`。
int? _intOrNull(Object? v) => v is num ? v.toInt() : null;

/// 阶段优先级（action 取最新态）：deleted > modified > created。
const _fileStageRank = {'created': 0, 'modified': 1, 'deleted': 2};

/// 合并 `agent.file.*` 事件为 [AgentFileItem]。
///
/// 关键规则（对齐 webapp `chat-timeline.ts` 的 `byFile` + `fileIdentitySeen`
/// 双集合与 `mergeFileEventLifecycle`）：
///
/// 1. **身份键 = 归一化 relative_path**。删除事件历史上不带 `ufs_file_id`
///    （生产 11/11 条均缺），且同路径删除重建会换 id——用 id 收敛会把同一
///    文件拆成多张卡。
/// 2. **created/modified 无 fileId 则跳过**（对齐 webapp：`if (!isDeleted &&
///    !fileId) continue`）。删除事件例外，因为它本就没有 fileId。
/// 3. **位置锚点 = 首次出现**（items 中首次插入的位置）。后续事件原地更新
///    同一张卡，不跳动位置。
/// 4. **action 取阶段更高者**（deleted > modified > created），避免乱序到达
///    时 action 退回 created。
/// 5. **展示属性取最新非空**：fileId / mimeType / sizeBytes 被后续事件的非空
///    值覆盖，但不被空值冲掉（删除事件无 fileId，不能把创建时的 id 冲掉）。
/// 6. **lifecycle 累积时间点**：created 锁定首次 createdAt，modified/deleted
///    记各自时间。
/// 7. **TTS 产物**：渲染为语音条目（设置 [AgentFileItem.ttsKind]），
///    而非跳过。前缀匹配仅识别 `reports/tts/` 下的音频；parseTTSAudioPath
///    解析不出（如 turn_id 含非法字符）的回落为普通文件卡（ttsKind=null）。
void _mergeAgentFile(List<ConversationItem> items, ChatEvent ev) {
  // 构造交给 [AgentFileItem.fromEvent]（**唯一**工厂）：详情面板逐事件渲染、
  // 不走归约，若两边各拼一份，规则会各自漂移。这里只负责「合并进列表」。
  final fresh = AgentFileItem.fromEvent(ev);
  if (fresh == null) return; // 异常载荷 / 未来新增子类型：暂不处理

  final existingIdx = _indexOfAgentFile(items, fresh.id);
  if (existingIdx == null) {
    // 首次出现：插入新卡。
    items.add(fresh);
    return;
  }

  // 原地合并：保持首次出现的位置锚点与 createdAt，更新最新态。
  final prev = items[existingIdx] as AgentFileItem;
  final prevRank = _fileStageRank[prev.action] ?? 0;
  final nextRank = _fileStageRank[fresh.action] ?? 0;
  final mergedAction = nextRank >= prevRank ? fresh.action : prev.action;

  items[existingIdx] = AgentFileItem(
    id: prev.id,
    createdAt: prev.createdAt,
    turnId: prev.turnId,
    relativePath: fresh.relativePath.isEmpty
        ? prev.relativePath
        : fresh.relativePath,
    fileName: fresh.fileName.isEmpty ? prev.fileName : fresh.fileName,
    displayName: fresh.displayName.isEmpty
        ? prev.displayName
        : fresh.displayName,
    action: mergedAction,
    // 取最新非空（删除事件无 fileId，不冲掉创建时的 id）。
    ufsFileId: (fresh.ufsFileId != null && fresh.ufsFileId!.isNotEmpty)
        ? fresh.ufsFileId
        : prev.ufsFileId,
    mimeType: fresh.mimeType ?? prev.mimeType,
    sizeBytes: fresh.sizeBytes ?? prev.sizeBytes,
    ttsKind: fresh.ttsKind ?? prev.ttsKind,
    modifiedAt: fresh.modifiedAt ?? prev.modifiedAt,
    deletedAt: fresh.deletedAt ?? prev.deletedAt,
  );
}

/// 取最近一张。
int? _indexOfAgentFile(List<ConversationItem> items, String identity) {
  for (var i = items.length - 1; i >= 0; i--) {
    final it = items[i];
    if (it is AgentFileItem && it.id == identity) return i;
  }
  return null;
}
