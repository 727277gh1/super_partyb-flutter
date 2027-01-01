part of 'event_reducer.dart';

/// 单趟归约的可变累加器（只由 [EventReducer.reduce] 创建，不对外暴露）。
///
/// ## 为什么是一个类而不是 `reduce` 里的局部变量
///
/// 归约原先是一个 949 行的单函数：十几个可变局部变量 + 一个覆盖全部事件族的
/// `switch`，任何新增事件都要在同一个函数里找位置。按事件族拆成
/// `(_Reduction, ChatEvent) → void` 的处理函数后，累加器必须能被跨函数读写，
/// 故收进这个类。
///
/// 归约本身仍是**纯函数**：累加器随每次 [EventReducer.reduce] 新建，不跨调用
/// 存活（跨调用状态会随分页/回填顺序不同而漂移）。
class _Reduction {
  final items = <ConversationItem>[];

  // Gate 决策走独立通道（见 ReductionResult.gateDecisions 的说明）。
  //
  // 在同一个循环里收集，而不是事后 `collectGateDecisions(events)`：
  // 事件流是 Iterable，可能是惰性流（如 `_buffer.map(...)`）；迭代两次
  // 会重算或拿到不同结果。单趟保证两个输出基于同一批事件。
  final gateDecisions = <GateDecision>[];

  // 执行中活动快照，按 turnId 取最新（见 ReductionResult.activities）。
  //
  // 同在一个循环里收集的理由与 gateDecisions 相同（单趟、同一批事件）。
  // 它**不**进 items：进度提示不是对话正文（与 webapp 的
  // `categorizeEvent('turn_activity') === 'event'` 同语义）。
  final activities = <String, TurnActivitySnapshot>{};

  // 上下文用量快照（`context_update`）。
  //
  // 单个值而非 Map：用量是**对话级**状态（当前上下文窗口被占了多少），
  // 不是 per-turn 的——同一 turn 内 telemetry 与 compaction 会交替到达，
  // 各自只带部分字段，故用 `mergedWith` 逐字段累积（见 ContextUsage 类文档）。
  //
  // 它**不**进 items：用量是诊断/状态信息，不是对话正文（对齐 webapp 把
  // 它渲染在右侧状态侧边栏而非时间线）。
  ContextUsage? contextUsage;

  // 执行等待/重试状态（`queue_state` / `retry_scheduled`）。
  //
  // 单个值而非 Map：它是「当前这个 group 里哪个 turn 在等」的一行提示，
  // 同一时刻只需要展示一条（最新的等待者胜出）。
  //
  // ## 为什么清除要按 turn 作用域 + 按事件顺序
  //
  // 这两类事件在 Go 侧**是落库的**（非 Transient，见 ExecutionStatus 类文档），
  // 故回放一段「排队 → 起跑 → 回复」的历史时也会经过这里。清除必须按
  // globalSeq 升序自然生效（本循环就是升序），回放才能得到与实时一致的终态
  // ——否则历史回放会永远挂着一条「排队中」。
  //
  // 作用域限同 turn：别的 turn 的正文不该抹掉本 turn 的排队提示。
  ExecutionStatus? executionStatus;

  // 语音播报状态（`tts_started` / `tts_completed` / `tts_failed`）。
  //
  // 非空且默认为 [TtsPhase.idle]：调用方无需到处判空，UI 用 [TtsStatus.hasStatus]
  // 决定是否渲染。
  //
  // ## 为什么不能按「当前流式的 turn」查表
  //
  // 终态（completed/failed）在 turn 结束后才到达，那时已经没有流式项了
  // （`_streamingItem` 为 null）。若按 turnId 查表，恰恰在最需要展示
  // 「合成完成 / 失败原因」时查不到。故取「最近一条」而非「当前 turn 的」。
  //
  // ## 跨 turn 失效
  //
  // 新 turn 的 `user_message` 到达时置回 idle（见下方），避免「上一轮的已完成」
  // 横幅粘在新一轮上。
  TtsStatus ttsStatus = const TtsStatus.idle();

  String lastEventId = '';

  // 当前正在累积的 assistant 段落 / thought 段落。
  // 用索引而非对象引用，因为 copyWith 会替换对象。
  int? currentAssistantIdx;
  int? currentThoughtIdx;

  // 尚未被权威快照接管的流式段落索引（每种类型各一份）。
  //
  // ## 为什么不能用 currentAssistantIdx / currentThoughtIdx 代替（2026-11-18，一次真实缺陷）
  //
  // 服务端对同一段文本先发 `transient: true` 的增量（`pigo_core.go` 的
  // `handleUpdate` → `flushEventTransient`），再发一份权威快照（`message_end`）；
  // 前端契约是「增量追加、快照替换」（见 `chatbus.Event.Transient` 的注释）。
  //
  // 但 `tool_call` 是段落边界（见 toolCall 分支），而 pigo 的 toolCalls 增量帧
  // **先于**本轮的 message_end 到达——于是快照到达时 current*Idx 已被置空，旧
  // 逻辑走了「新建一段」分支，**同一段文本被渲染两次**。生产表现：客户端出现
  // 重复的思考内容，刷新后消失（增量不落库，回放只剩快照那一份）。
  //
  // 故另记一份「本段流式文本尚未被快照接管」的索引：它不被段落边界清掉，只被
  // 快照消费（或下一段增量覆盖）。
  int? pendingAssistantIdx;
  int? pendingThoughtIdx;

  // Go 的增量帧没有 eventId，seq/globalSeq 也为 0。直接把 eventId 当行 ID
  // 会让多段正文共用空 Key，连权威帧到达后也保留冲突（copyWith 保留身份）。
  // 用首帧元数据生成仅供展示的稳定 ID；同时间戳的新段加序号，避免毫秒精度
  // 或同轮工具前后分段再次撞车。只在新建段落时计数，不随 token 数量变化，
  // 因而与控制器合并增量的行为一致；前插其他历史也不会改变已有首帧的身份。
  final anonymousTextCounts = <String, int>{};

  // turnId + call_id → items 中的索引，用于把 tool_result 合并回对应的 call。
  //
  // ⚠️ 键必须含 turnId：call_id 的唯一性由**产生它的会话**保证（pigo 每
  // 次 run 自产），同一 group 的不同 turn 若复用了同一执行器会话之外的路
  // 径（如重试重放、历史回填边界），理论上可能撞名——按裸 call_id 合并
  // 会把第二个 turn 的调用并进第一个 turn 的行（实测：测试夹具里两个
  // turn 复用 c0/c1/c2 就复现了）。同 turn 内 call_id 重复则仍合并
  // （见 toolCall 分支的长注释）。
  final toolIdxById = <String, int>{};

  // 收到过终态事件（`done` / `error`）的 turn 集合。
  //
  // ## 为什么必须在归约时收集（不能事后从 items 反推）
  //
  // `done` **不产出任何 item**：它只把流式段落标记为完成（见 [_sealStreaming]）。
  // 因此「一个已完成的 turn」与「一个回填出来、仍在跑的 turn」在归约结果里
  // **完全一致**（都是 `[UserMessageItem, AssistantMessageItem(isStreaming:false)]`）。
  // 想区分二者，只能在遍历事件时顺手记下终态——这正是本集合的用途。
  //
  // ## 为什么是派生数据而不是新增 item
  //
  // 与 [ReductionResult.activities] / [ReductionResult.executionStatus] 同取向：
  // 终态是**控制信息**而非对话正文，塞一个 item 进去会在时间线上多渲染一条
  // 用户没发过的内容。故只作为 [ReductionResult] 的附加字段派生出来，
  // `reduce` 的签名（只收事件）保持不变。
  final terminalTurnIds = <String>{};

  // 未知事件已计入的 eventId（见 default 分支的去重理由）。只作用于本次归约，
  // 不跨调用累积——归约是纯函数，跨调用状态会随分页/回填顺序不同而漂移。
  final unknownSeenEventIds = <String>{};

  String textItemId(ChatEvent event) {
    if (event.eventId.isNotEmpty) return event.eventId;
    final identity = jsonEncode([
      event.groupId,
      event.turnId,
      event.eventType,
      event.seq,
      event.createdAt.microsecondsSinceEpoch,
    ]);
    final occurrence = anonymousTextCounts[identity] ?? 0;
    anonymousTextCounts[identity] = occurrence + 1;
    return 'local-text:$identity:$occurrence';
  }

  /// 处理一条事件：先收顶部通道（不产 item 的状态类事件），再按事件族分发。
  ///
  /// 顶部通道的注释统一说明「为什么在循环顶部而不是 switch 分支里」：这些
  /// 事件都**不产 items**，但产出 [ReductionResult] 的附加字段；放进
  /// `default:` 就等于宣称它们被丢弃。
  void apply(ChatEvent ev) {
    if (!ev.transient && ev.eventId.isNotEmpty) {
      lastEventId = ev.eventId;
    }

    final gate = gateDecisionFrom(ev);
    if (gate != null) gateDecisions.add(gate);

    // turn_activity：按 turnId 取最新。
    //
    // WHY 在循环顶部而非 switch 分支里：`default:` 分支的语义是「控制事件，
    // 不进对话列表也不进任何通道」；放进去就等于宣称它被丢弃。它确实不产
    // items，但产出 activities——与 adaptive_decision 同样的「顶部收集 +
    // default 不管」写法（这正是修复 2927 条事件被吞时确立的取向）。
    //
    // 同 turn 多条只保留最后一条：服务端每次心跳重算 elapsed_ms，越新越准
    // （对齐 webapp chat-timeline.ts 的 `group.activity = {...}` 覆盖写）。
    final activity = TurnActivitySnapshot.fromEvent(ev);
    if (activity != null) activities[activity.turnId] = activity;

    // context_update：累积成对话级用量快照。
    //
    // WHY 在循环顶部而非 switch 分支里：与 turn_activity 同因——`default:`
    // 分支的语义是「控制事件，不进对话列表也不进任何通道」；放进去就等于
    // 宣称它被丢弃。它确实不产 items，但产出 contextUsage。
    //
    // ⚠️ 该事件在 Go 侧走 `flushEvent`（落库）而非 `flushEventTransient`，
    // 故**会**带有效 eventId/globalSeq、**会**推进 SSE 游标——这里无需像
    // goal_updated 那样做 Transient 豁免。上面的游标推进已按 `!transient`
    // 把关，两条路径一致。
    if (ev.eventType == EventTypes.contextUpdate) {
      final parsed = ContextUsage.fromEventPayload(ev.payload ?? const {});
      if (parsed != null) {
        // 同 turn 内多条按到达顺序合并；跨 turn 同样合并（窗口大小不变，
        // 最新一轮的用量覆盖旧值）。
        contextUsage = contextUsage?.mergedWith(parsed) ?? parsed;
      }
    }

    // queue_state / retry_scheduled：维护「尚未回复的原因」。
    //
    // WHY 在循环顶部而非 switch 分支里：与 turn_activity / context_update 同因
    // ——`default:` 分支的语义是「控制事件，不进对话列表也不进任何通道」，
    // 放进去就等于宣称它被丢弃。它确实不产 items，但产出 executionStatus。
    //
    // ⚠️ 清除必须**先于**设置判定，且限同 turn：`queue_state` 的
    // `state=cancelled` 既是「清除信号」又属该事件类型，两者互斥
    // （fromEvent 只在 state=queued 时非 null）。
    final status = ExecutionStatus.fromEvent(ev);
    if (status != null) {
      // 新的等待者胜出（可能是另一个 turn 在排队）。
      executionStatus = status;
    } else if (executionStatus != null &&
        executionStatus!.turnId == ev.turnId &&
        ExecutionStatus.clearsOn(ev)) {
      executionStatus = null;
    }

    // tts_started / tts_completed / tts_failed：维护播报状态。
    //
    // WHY 在循环顶部而非 switch 分支里：与 turn_activity / executionStatus 同因
    // ——`default:` 分支的语义是「不进对话列表也不进任何通道」，放进去就等于
    // 宣称它被丢弃。它确实不产 items，但产出 ttsStatus。
    //
    // ⚠️ 覆盖按到达顺序（本循环即 globalSeq 升序）即可，无需额外时序处理：
    // `tts_started` 是 Transient（不落库），两个终态**落库**，故回放一段
    // 「started → completed」会自然得到终态。
    final tts = TtsStatus.fromEvent(ev);
    if (tts != null) {
      ttsStatus = tts;
    } else if (ttsStatus.hasStatus &&
        ev.eventType == EventTypes.userMessage &&
        ev.turnId != ttsStatus.turnId) {
      // 新 turn 开始：上一轮的播报状态已过期，不要粘在新一轮上。
      // （只对新 turn 生效：同 turn 重放的 user_message 不应清掉本 turn 状态。）
      ttsStatus = const TtsStatus.idle();
    }

    switch (ev.eventType) {
      case EventTypes.userMessage:
        _applyUserMessage(this, ev);

      case EventTypes.start:
        // 新 turn 开始：闭合上一段的流式状态，避免光标一直闪。
        currentAssistantIdx = null;
        currentThoughtIdx = null;
        pendingAssistantIdx = null;
        pendingThoughtIdx = null;

      case EventTypes.message:
        _applyMessage(this, ev);

      case EventTypes.messageInterrupted:
        _applyMessageInterrupted(this, ev);

      case EventTypes.thought:
        _applyThought(this, ev);

      case EventTypes.toolCall:
        _applyToolCall(this, ev);

      case EventTypes.toolResult:
        _applyToolResult(this, ev);

      case EventTypes.error:
        _applyError(this, ev);

      case EventTypes.done:
        _applyDone(this, ev);

      case EventTypes.routingSelected:
        _applyRoutingSelected(this, ev);

      case EventTypes.confirmationRequired:
        _applyConfirmationRequired(this, ev);

      case EventTypes.confirmationResolved:
      case EventTypes.confirmationExpired:
        // 两者都意味着「这张确认卡不再可交互」，UI 处理相同（置灰/隐藏按钮）：
        //   - confirmation_resolved：用户已作答；
        //   - confirmation_expired：超时作废（`turn_worker.go` 的
        //     `writeConfirmationExpired`，由 TTL 回收触发）。
        _markConfirmationResolved(items, ev.turnId);

      case EventTypes.visualizationPublished:
        _applyVisualizationPublished(this, ev);

      case EventTypes.followUpSuggested:
        _applyFollowUpSuggested(this, ev);

      case EventTypes.goalGateDecision:
        _applyGoalGateDecision(this, ev);

      case EventTypes.routingFeedbackRequest:
        _applyRoutingFeedbackRequest(this, ev);

      case EventTypes.routingFeedback:
        // 用户已作答（服务端 CAS 消费成功后写的标注事件）。把被评价 turn 上的
        // 请求标记为已解决。payload 里**没有** token/事件 id，唯一的可靠匹配键
        // 是 turnId（事件附在被评价的 turn 上，与请求的 evaluated_turn_id 相同；
        // 见 Go classify_feedback_resolve.go 的 appendTurnEvent(target.TurnID…)）。
        _markFeedbackResolved(items, ev.turnId);

      case EventTypes.agentFileCreated:
      case EventTypes.agentFileModified:
      case EventTypes.agentFileDeleted:
        _mergeAgentFile(items, ev);

      case EventTypes.habitSuggestionCreated:
        _applyHabitSuggestionCreated(this, ev);

      case EventTypes.habitSuggestionResolved:
        _applyHabitSuggestionResolved(items, ev);

      case EventTypes.habitAutoRunCompleted:
        _applyHabitAutoRunCompleted(this, ev);

      case EventTypes.habitPatternRecalibrated:
        _applyHabitPatternRecalibrated(this, ev);

      case EventTypes.goalGateStopped:
        _applyGoalGateStopped(this, ev);

      case EventTypes.goalGateReplan:
        _applyGoalGateReplan(this, ev);

      case EventTypes.scheduleCreated:
        _applyScheduleCreated(this, ev);

      case EventTypes.pigoSessionMissing:
        _applyPigoSessionMissing(this, ev);

      default:
        _applyUnhandledEvent(this, ev);
    }
  }

  ReductionResult toResult() => ReductionResult(
    items: EventReducer._pinFollowUpsToTurnEnd(items),
    lastEventId: lastEventId,
    gateDecisions: gateDecisions,
    activities: activities,
    contextUsage: contextUsage,
    executionStatus: executionStatus,
    ttsStatus: ttsStatus,
    terminalTurnIds: terminalTurnIds,
  );
}
