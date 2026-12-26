/// 聊天事件类型常量。
///
/// ⚠️ **真源是 Go 侧 `apps/go-api/internal/chatbus/broker.go` 的 `Event*` 常量**。
/// 本文件是它的镜像，新增/改名事件必须两边同步，否则客户端会静默丢弃未知事件。
///
/// WHY 用 `String` 常量而非 Dart `enum`：服务端可能新增事件类型，而旧客户端
/// 不认识它。用 enum 时解析未知值要么抛异常、要么需要 fallback 分支；用字符串
/// 则天然容忍未知类型（走 [ChatEvent.isKnown] 判定后按通用方式渲染）。
/// 这是**向前兼容**的刻意选择——移动端发布后无法强制用户升级。
class EventTypes {
  // 私有构造：本类是**纯常量命名空间**（全部成员是 `static const String`），
  // 只用于防止实例化，任何地方都不会调用。`// coverage:ignore-line` 是因为
  // 它**结构上不可达**（库外不可见、库内无调用），不是「漏测」。
  const EventTypes._(); // coverage:ignore-line

  // ---- 基础执行流 ----
  static const start = 'start';
  static const message = 'message';
  static const messageInterrupted = 'message_interrupted';
  static const thought = 'thought';
  static const plan = 'plan'; // 保留给未来真实 plan 事件，勿用于心跳
  static const heartbeat = 'heartbeat'; // Transient，不落库不渲染

  /// 执行中的活动快照（`internal/chat/turn_worker.go` 的
  /// `upgradeHeartbeatToActivity`：把 executor 心跳升级而来）。
  ///
  /// **Transient**：与 [heartbeat] 同族（不落库、不回放），payload 是
  /// `{elapsed_ms, last_event_type?, since_last_event_ms?, content?}`。
  /// 用途是在「执行中但还没有正文」的空窗期展示「已运行多久 + 上一步是什么」，
  /// 避免用户误判为卡死。**不进 [timelineVisible]**：它是进度提示，不是时间线正文。
  static const turnActivity = 'turn_activity';

  static const toolCall = 'tool_call';
  static const toolResult = 'tool_result';
  static const error = 'error';
  static const done = 'done';
  static const contextUpdate = 'context_update';

  /// 用户发出的消息（落库事件，每个 turn 的首个事件）。
  ///
  /// ⚠️ **不在 `chatbus/broker.go` 的 `Event*` 常量里**——它由
  /// `internal/chat/enqueue.go` 以字面量 `"user_message"` 落库（单事务内写
  /// `chat_turns` + `user_message` + 附加事件 + `queue_state`）。
  /// 这印证了「`broker.go` 不是完整事件集」：**新增事件时必须同时核对落库点**，
  /// 只看 `broker.go` 会漏掉本类型，而它是时间线里渲染用户气泡的唯一依据。
  static const userMessage = 'user_message';

  /// 确认超时失效（`internal/chat/turn_worker.go` 的 `writeConfirmationExpired`）。
  ///
  /// 与 [confirmationResolved] 成对：前者是「已作废」，后者是「已作答」。
  /// 两者都需把 UI 上的确认卡置为不可交互，否则用户会对着一张早已失效的卡点下去。
  static const confirmationExpired = 'confirmation_expired';

  // ---- 分发阶段进度（首 token 之前）----

  /// 「建 turn 之前」的分发阶段进度（`chatbus/broker.go` 的 `EventDispatchStage`）。
  ///
  /// 填补的正是客户端唯一的黑屏窗口：用户按下发送 → 收到该 turn 首个事件
  /// 之间（实测中位 3~28ms，长尾可达 3.7s）。分类 / 向量编码 / 入队都发生在
  /// **建 turn、定 group 之前**，所以这条事件**没有 turn、没有 group**，
  /// 也不能落库（`chat_events.turn_id` NOT NULL）。
  ///
  /// ## 归因只能靠 `request_id`
  ///
  /// 它是 **Transient** + user 级广播：同一用户的其他设备、小程序 BFF、
  /// quick capture 的分发帧都会到达同一条 SSE 连接。区分「是不是本端这条消息」
  /// 的唯一依据是 payload 里的 `request_id`（= 客户端 `send()` 生成的幂等键，
  /// 与服务端 `req.RequestID`、`DispatchStageTracker` 的键一致）。
  ///
  /// ## 不是时间线正文
  ///
  /// 与 [turnActivity] 同族：**不进 [timelineVisible]**，走侧通道，供 composer
  /// 上方的进度条。它不落库、断线不回放，故**不能当权威状态**（重连后必须
  /// 按本地计时降级，等 timeline 纠正）。
  ///
  /// ## 契约（`phase` 区分开始与收尾，见 super_partyb#181）
  ///
  /// - 段开始：`{phase:"start", request_id, name, start_ms, budget_ms}`
  /// - 段结束：`{phase:"end", …, end_ms, status, reason}`
  /// - root 帧（`name="dispatch"`）：开始带预算，收尾带
  ///   `{elapsed_ms, unattributed_ms, critical, dropped}`
  ///
  /// 段名闭集真源 Go `chatpipeline/pipeline_stages.go`（含父子路径
  /// `parent/child`，如 `router.query_encode/embedding.encode`）；**未知段名
  /// 必须兜底渲染**，服务端新增段不能让 UI 空转。
  ///
  /// 服务端**默认不发**（`SPB_DISPATCH_EVENTS` 默认 false），未开启时本类型
  /// 只用于让 [ChatEvent.isKnown] 不误判（否则每帧都落一条「未知事件类型」
  /// debug 日志）。
  static const dispatchStage = 'dispatch_stage';

  // ---- Turn 生命周期与 gate 诊断 ----
  static const executorStarted = 'executor_started';
  static const executorCompleted = 'executor_completed';
  static const gateEvaluated = 'gate_evaluated';
  static const gateCompleted = 'gate_completed';
  static const gateError = 'gate_error';

  // ---- 前置链路由 / 确认 ----
  static const routingSelected = 'routing_selected';
  static const confirmationRequired = 'confirmation_required';
  static const confirmationResolved = 'confirmation_resolved';
  static const adaptiveDecision = 'adaptive_decision';
  static const ttsStarted = 'tts_started';
  static const ttsCompleted = 'tts_completed';
  static const ttsFailed = 'tts_failed';
  static const retryScheduled = 'retry_scheduled';
  static const followUpSuggested = 'follow_up_suggested';

  /// 已持久化的设备调用可领取；payload 仅含 callId/deviceId，不含动作参数。
  /// 由本地能力协调器订阅原始用户 SSE，不受当前聚焦 group 过滤。
  static const localCapabilityAvailable = 'local_capability_available';
  static const queueState = 'queue_state';

  /// 用户对「这条消息归属哪个对话」的人工反馈（正确/错误）。
  static const routingFeedback = 'routing_feedback';

  /// 向用户**征询**归属是否正确（提问，非标注）。与 [routingFeedback] 一问一答。
  static const routingFeedbackRequest = 'routing_feedback_request';

  // ---- Goal Gate ----
  static const goalGateDecision = 'goal_gate_decision';
  static const goalGateStopped = 'goal_gate_stopped';

  /// 任务轮次诊断通知（`chatgate/goal_gate.go`）。
  ///
  /// **落库事件**（`FormDurable`，`timeline: true`）：同一任务累计占用轮次达阈值
  /// 时，本轮被换成「先诊断规划」的诊断轮。payload `{task_id, rounds, threshold}`
  /// + 可选 `{max_rounds_per_task, reason, task_title}`。
  ///
  /// 与 [goalGateStopped] 是**一对相反的结论**：本项说「还在跑，但先回头审计划」，
  /// 后者说「已经停了」。归约结果为 `GoalGateReplanItem`（见 `event_reducer.dart`）。
  static const goalGateReplan = 'goal_gate_replan';

  static const scheduleCreated = 'schedule_created';
  static const groupMetadataUpdated = 'group_metadata_updated';

  // ---- Agent 文件产物（agent.file.*）----
  //
  // ⚠️ **这些事件不在 `chatbus/broker.go` 的 `Event*` 常量里**——它们由
  // `workers/groupsync`、`workers/agentfilerender`、`tts/service.go` 各自
  // emit。印证了顶部「broker.go 不是完整事件集」的告警：新增事件时必须
  // 全仓 grep `agent.file.` 而非只看 broker.go。
  //
  // 生产实测（2927 条）：created 1821 / modified 1001 / deleted 105。
  // 删除事件**不带 `ufs_file_id` / `size_bytes`**（生产库 11/11 条均缺），
  // 故身份判定必须用 `relative_path`，不能用 fileId（见 reducer 的收敛逻辑）。

  /// 前缀，用于前缀匹配而非穷举枚举（服务端可能新增 `agent.file.renamed`）。
  static const agentFilePrefix = 'agent.file.';
  static const agentFileCreated = 'agent.file.created';
  static const agentFileModified = 'agent.file.modified';
  static const agentFileDeleted = 'agent.file.deleted';

  /// goal / task 变更通知（不落库，仅广播）。
  static const goalUpdated = 'goal_updated';

  /// group 自身的生命周期变更通知（创建/删除/归档/恢复/改名/元数据）。
  ///
  /// **Transient**：真源在 `chat_groups` 表，事件只提示「你手上的 group 列表
  /// 过期了」。payload = `{op, group: {id, title, status, ...}}`，op 值域见
  /// `internal/chat/group_events.go` 的 `GroupEventOp`（created / deleted /
  /// archived / active / title / metadata）。发布口只有 `PublishGroupUpdated`。
  ///
  /// 与 [groupTitleUpdated] 的关系：后者是 Title Gate 在 turn 收尾时发的**已落库**
  /// 事件（有 turn），本事件覆盖 title 之外的 group 生命周期变更，两者共存。
  /// **不进 [timelineVisible]**：它驱动对话列表刷新，不是时间线正文。
  static const groupUpdated = 'group_updated';

  /// 分组标题被自动生成/改写（`internal/chatgate/title_gate.go`）。
  ///
  /// **Transient**：真源在 `chat_groups.title`，事件只提示「你手上的标题过期了」。
  /// 客户端收到后应重新拉 group 详情，而非把 payload 里的标题当权威值渲染。
  static const groupTitleUpdated = 'group_title_updated';

  /// 待办清单失效通知（`internal/workers/groupsync/control.go:notifyTodoChanged`）。
  ///
  /// **Transient**：真源是 GET（`workspace-sync/reviews` 的挂起队列 + `local-files`
  /// 的 `sync_state`），事件只提示「你手上的清单过期了」。payload 只保证 `op`
  /// （`created` = 新挂起项 / `resolved` = 已被处理），其余键（`review_id`、
  /// `path`、`reason`…）客户端**必须能缺失**——不得从事件推导列表或计数。
  ///
  /// 信封是群级 `{user_id, group_id}`，**没有 turn**（同步拦截发生在 worker 的
  /// 扫描/文件事件里，多数与 turn 无关，`chat_events.turn_id` 是 NOT NULL，
  /// 故服务端只广播不落库）。
  ///
  /// 本仓的接法：`ChatStreamController` 按**事件类型**提前分流到
  /// `todoChanges` 通道（`TodoChange`），不落缓冲、不推进游标；消费方是设置页
  /// 的待确认同步项区块（收到即重拉，15 秒轮询保留作兜底——事件只省掉那段等待，
  /// 丢了也不坏事）。登记在这里还有第二个理由：它必须出现在
  /// 目录对拍的 `all` 里，否则
  /// `shouldSurfaceUnknown` 会把它当成「服务端新增的时间线事件」——虽然
  /// Transient 让它本就走不到那一步，但「既没实现也没登记」是灰区，而灰区正是
  /// #116 要消灭的东西。
  static const todoChanged = 'todo.changed';

  /// pigo session 文件缺失（`internal/chatexec/pigo_session_file.go`）。
  ///
  /// 属诊断事件：说明某个 agent 绑定的 session 已丢失，服务端会自愈重建。
  /// 默认不渲染给用户，仅供排查。
  static const pigoSessionMissing = 'pigo_session_missing';

  // ---- 习惯（habit）----
  //
  // 真源：`internal/workers/habit/timeline_events.go` 的 `EventHabitSuggestion*`
  // 常量（该文件注释明示「前端 habit-timeline.mts 与 projector.extractFeedback
  // 均按这两个字面量识别，改动即破坏契约」）。
  //
  // ⚠️ 本仓库的 `spb_models/test/event_types_test.dart` 与 Go 侧的
  // `chatbus/broker.go` **都不含**这两个常量——`broker.go` 只登记经它广播的
  // 类型，而 habit 事件由 `habit.TimelineEmitter` 用字面量直接 `Publish`。
  // 这正是「只对 broker.go 做镜像会漏事件」的实例（同 [userMessage] 的境遇）。

  /// 检测器产出新的习惯候选建议。
  ///
  /// 落库事件（非 Transient），payload 见 `BuildSuggestionCreatedPayload`：
  /// `{suggestion_id, habit_pattern_id(候选为 null), status, trigger_type,
  /// recommendation{action,confidence,reasons}, rule_draft{topic_key,
  /// trigger_type,trigger_config,preferred_agent_id,delivery_group_id,
  /// target_acceptance_level}, evidence, editable_fields}`。
  static const habitSuggestionCreated = 'habit_suggestion_created';

  /// 用户已处理（accept / dismiss / snooze / edit_and_accept）某条建议。
  ///
  /// payload 见 `BuildSuggestionResolvedPayload`：`{suggestion_id, status,
  /// action, user_feedback, resolved_pattern_id, snooze_until, topic_key}`。
  ///
  /// ⚠️ 该事件附在**与 created 同一个 turn** 上（服务端 resolve 时重新取该
  /// group 最近一条 turn），故客户端按 `suggestion_id` 匹配（见
  /// `HabitSuggestionItem`），不能按 turnId。
  static const habitSuggestionResolved = 'habit_suggestion_resolved';

  /// 习惯规则被重新校准。
  ///
  /// ⚠️ **Go 侧当前没有任何产出点**（`workers/habit/projector.go` 注释确认
  /// Python 时代的事件未随迁移补上），webapp 的消费列表里却仍列着它，
  /// `habit_insights.go` 的 `countRecalibrationEvents` 也在查它（故
  /// `recalibration.total_count` 恒为 0）。声明常量只为让 `isKnown` 不误判，
  /// **不要**据此在 UI 上做「重校准次数」的确定性展示。
  static const habitPatternRecalibrated = 'habit_pattern_recalibrated';

  /// 自动执行的习惯跑完一轮（习惯回环的 **Reward 环**）。
  ///
  /// ## ⚠️ Go 侧当前**不产出**该事件（契约漂移，客户端无法修正）
  ///
  /// Python 时代由 `apps/orchestrator/chat_turn_worker_internal/habit_postprocess.py`
  /// 落库并广播；Go 迁移时**有意未补**：
  ///
  /// - `workers/habit/turn_terminal.go:35` 注释写明「属于奖励信号而非状态回写…
  ///   不在本任务范围」；
  /// - `workers/habit/projector.go:363` 只在**读取端**识别它（`reward` →
  ///   `reward_count`），全仓**没有任何 `Emit` 调用**产出该类型。
  ///
  /// 本客户端仍然消费它，理由是**两侧都指向同一结论**：
  ///
  /// 1. webapp 已在渲染（`lib/habit-timeline.mts` 的「习惯强化」标签 +
  ///    `chat-timeline.ts` 的 `formatHabitAutoRunCompletedSummary`）；
  /// 2. 服务端 projector 的注释明说识别它是「以便未来补齐事件时直接生效」。
  ///
  /// 故这里按**已冻结的 payload 契约**实现（形状取自 Python 的
  /// `build_habit_auto_run_completed_payload`），事件一旦补上即刻可见，
  /// 无需再改客户端。
  static const habitAutoRunCompleted = 'habit_auto_run_completed';

  /// turn 收尾的 token 用量（`internal/chatexec/usage.go` 的 `TokenUsageEvent`）。
  ///
  /// ## 为什么是独立业务事件，而不是挂在 `done` / `executor_completed` 上
  ///
  /// - `executor_completed` 是**诊断事件**：受 `runtime.diagnostics_*` 开关控制，
  ///   且在 `eventretention.purgeableEventTypes` 清理白名单里——账单不能被保留期
  ///   清掉，也不能随诊断开关消失；
  /// - `done` 是 turn 生命周期事件，与「有没有采到用量」无因果关系
  ///   （取消 / 超时也照样记账，见 `turn_worker` 的发射点）。
  ///
  /// ## 它是**落库**事件，但**不进** [timelineVisible]
  ///
  /// Go 侧 `chatbus.Event.Transient` 未设（零值 false），故它落 `chat_events`
  /// 表、带有效 eventId：**SSE 游标应当推进**，断线回放也应覆盖它（事件行本身
  /// 不渲染，但 `recordEventId` 必须走通用路径）。
  ///
  /// 而观测数据不该挤占对话事件（也不该占小程序 `limit=200` 的历史配额），故
  /// 它**不在**渲染白名单里——归约器无 case、不产生时间线条目。客户端要展示的
  /// 是**聚合值**，真源是 `GET /chat/groups/:id/usage-summary`（服务端
  /// `SUM(json_extract(...))`），不是把事件加起来（缓冲有上限、会裁掉旧的）。
  static const tokenUsage = 'token_usage';

  /// 不可变可视化版本已发布；渲染与恢复消费者另行接入。
  static const visualizationPublished = 'visualization.published';

  /// 本客户端已知的全部事件类型。
  ///
  /// 新增事件时同步加进来；[ChatEvent.isKnown] 依赖它区分「服务端发了新事件」
  /// 与「契约漂移导致解析失败」。
  static const Set<String> all = {
    localCapabilityAvailable,
    visualizationPublished,
    tokenUsage,
    start,
    message,
    messageInterrupted,
    thought,
    plan,
    heartbeat,
    turnActivity,
    toolCall,
    toolResult,
    error,
    done,
    contextUpdate,
    userMessage,
    executorStarted,
    executorCompleted,
    gateEvaluated,
    gateCompleted,
    gateError,
    routingSelected,
    confirmationRequired,
    confirmationResolved,
    adaptiveDecision,
    ttsStarted,
    ttsCompleted,
    ttsFailed,
    retryScheduled,
    followUpSuggested,
    dispatchStage,
    queueState,
    routingFeedback,
    routingFeedbackRequest,
    goalGateDecision,
    goalGateStopped,
    goalGateReplan,
    scheduleCreated,
    groupMetadataUpdated,
    goalUpdated,
    confirmationExpired,
    groupUpdated,
    todoChanged,
    groupTitleUpdated,
    pigoSessionMissing,
    habitSuggestionCreated,
    habitSuggestionResolved,
    habitPatternRecalibrated,
    habitAutoRunCompleted,
    // agent.file.* 不列入：见 [timelineVisible] 的前缀匹配说明。
  };

  /// 渲染进对话时间线的事件类型（其余为控制/诊断事件，不直接展示）。
  //
  // ⚠️ **`agent.file.*` 走前缀匹配而非列入本集合**：服务端可能新增
  // `agent.file.renamed` 之类，穷举枚举会让新类型静默落到 default 分支被
  // 丢弃（正是本次修复前 2927 条事件被吞的根因）。`ChatEvent.isTimelineVisible`
  // 除判定本集合外，还判定 `eventType.startsWith(agentFilePrefix)`——
  // 故本集合不含任何 `agent.file.*`，避免「既在集合里又被前缀覆盖」的冗余。
  static const Set<String> timelineVisible = {
    visualizationPublished,
    userMessage,
    start,
    message,
    messageInterrupted,
    thought,
    toolCall,
    toolResult,
    error,
    done,
    routingSelected,
    confirmationRequired,
    confirmationResolved,
    followUpSuggested,
    goalGateDecision,
    goalGateStopped,
    // 任务轮次诊断：本轮被换成「先诊断规划」（见 [goalGateReplan]）。
    // 父集合必须收录，否则 [shouldSurfaceUnknown] 会把它当新增时间线事件上报；
    // 归约器已有显式 case，渲染为一条居中窄条提示。
    goalGateReplan,
    // 自动续跑排程（`chatgate/goal_gate.go:519` 的 emitScheduleCreated）。
    //
    // 与 [goalGateStopped] 是**一对**：本项说「即将继续」，后者说「已停止」。
    // 用户看到界面静止时需要知道是「它过多久会自己接着跑」还是「它已经停了」
    // ——只渲染其中一个都会让人误判当前状态。
    //
    // 安全进时间线：该事件属 `chatbus/broker.go` 的「持久化到 chat_events」
    // 一组（`Transient` 未设，零值 false），故会落库、会被 cursor 回放。
    scheduleCreated,
    // 习惯自动执行完成。与两个 suggestion 事件同族（都是习惯回环的用户可见
    // 节点），且 webapp 的时间线同样渲染它——见 [habitAutoRunCompleted] 的
    // 说明：Go 侧暂无产出点，这里先按契约声明，补齐后即刻生效。
    habitAutoRunCompleted,

    // ---- 以下 6 个由服务端目录（`event-catalog.json`）的 `timeline: true` 补齐 ----
    //
    // 它们此前**缺失于本集合**，而 `ChatEvent.isTimelineVisible` 的唯一消费者是
    // 测试（生产归约器直接 switch 类型），于是「集合说不可见、实现却有 case」
    // 无人发现。issue #116 引入目录对拍后当场全红——这正是「集合与实现两侧
    // 都要对齐目录」的价值。
    //
    // 语义上不全是「新增一行」：`confirmation_expired` / `resolved` 这类是
    // **状态变更**（把已存在的卡置为不可交互），仍属时间线事件（目录如此声明）。
    confirmationExpired,
    routingFeedbackRequest,
    routingFeedback,
    habitSuggestionCreated,
    habitSuggestionResolved,
    // 习惯规则校准：webapp 已渲染（`habit-timeline.mts`），本仓此前落到
    // default 分支被静默丢弃（#116 抓到的第一个真 bug）。
    habitPatternRecalibrated,
  };

  /// 可能改变站内通知表（`owner_notices`）的事件类型——**只作失效信号**。
  ///
  /// 消费方是 `NoticeCenter`：收到信号就 `GET /me/notices` 拉一次，
  /// **绝不从事件 payload 里推导通知内容**。为什么必须这么分工：
  ///
  /// - **收敛去重**：服务端按 `(群, 状态)` 做 `dedupe_key`，同一群同一状态只保留
  ///   最近一条未读、新事件覆盖旧内容（`cmd/server/turn_notify.go` 的注释写明了
  ///   理由：终态是流水账，一个活跃群一天几十条，直接插行会把确认卡的信号淹掉）。
  ///   事件是「每轮一条」，照它弹横幅就会把一个群的一整天刷成几十条。
  /// - **跨端已读**：`read_at` 在表里。你在 webapp 点掉之后本端要撤横幅，事件流
  ///   里没有这一笔。
  /// - **文案/深链的唯一来源在服务端**（`internal/notify` 的 `matrix.go`），
  ///   客户端另拼一份必然漂移，且多端文案会不一致。
  ///
  /// 收录标准是「服务端在写 `owner_notices` 的同时会发这条事件」：轮次终态
  /// （`done` / `error`）与确认卡三种状态（`confirmation_*`）。
  ///
  /// ⚠️ **不在本集合里的通知**（`sandbox_suppressed` 等没有对应事件）只能靠
  /// 周期轮询兜底——这正是「SSE 加速、轮询兜底」而不是「用 SSE 取代轮询」的
  /// 原因，见 `docs/design-decisions/runtime-and-ops.md` §6.111。
  static const Set<String> noticeAffecting = {
    done,
    error,
    confirmationRequired,
    confirmationResolved,
    confirmationExpired,
  };

  /// 流式增量事件：收到时应「追加」而非「替换」。
  ///
  /// 与权威帧的区分规则见 [ChatEvent.transient]：Transient 的 message/thought
  /// 是增量片段，非 Transient 的是完整快照。
  static const Set<String> streamIncremental = {message, thought};

  /// 服务端会发、但**本仓有意不渲染**的事件类型（诊断/控制类）。
  ///
  /// ## 为什么需要这张表（它不属于 [all]）
  ///
  /// [all] 的语义是「本仓认识」。下面这些类型本仓**确实不认识**（没有归约分支、
  /// 没有渲染器），但服务端目录（`event-catalog.json`）明确写着 `timeline: false`
  /// 且 `consumers: ["debug"]`——它们是**控制/诊断事件**，进时间线才是错的。
  ///
  /// 若只靠 [isKnown] 判「要不要渲染未知类型」，它们会被当成「服务端新增的
  /// 时间线事件」而渲染成「未知事件」行——每一次执行都会冒出
  /// `executor_startup` / `retry_push_done` / `session_rotated` 之类的噪声。
  /// 那比静默丢弃更糟：用户会以为客户端坏了。
  ///
  /// ## 判据从哪来
  ///
  /// `super_partyb/apps/go-api/docs/event-catalog.json`：`timeline: false` 且不在
  /// [all] 里的类型，登记在这里（vendored 副本在
  /// `packages/spb_models/fixtures/`）。`test/event_catalog_test.dart` 断言
  /// 「目录里每个 `timeline:false` 的类型，要么在 [all] 里、要么在这里」——
  /// 服务端新增控制类事件时必须把它登记进来（或实现它），否则测试红。
  ///
  /// ## 与 `ChatEvent.diagnostic` 的区别
  ///
  /// `diagnostic` 是**服务端**逐事件打的标记（`chatbus/catalog.go` 的
  /// `diagnostics_exempt`/投递规则）；本表是**客户端**的静态登记，用于「服务端没
  /// 打标、本仓也没有分支」时区分「新增的控制事件」与「新增的时间线事件」。
  /// 两者都要看，任一说「不渲染」就不渲染。
  static const Set<String> diagnosticOnly = {
    // 服务端工作账本：只持久化、不广播；同步事件目录时显式登记。
    'autonomy_delivered',
    'executor_fallback',
    'executor_startup',
    'retry_push_done',
    'schedule_enqueued',
    'schedule_triggered',
    'session_handoff',
    'session_handoff_bridge',
    'session_handoff_requested',
    'session_handoff_stage',
    'session_rotated',
    'session_summary',
    'skills_skipped',
    'turn_reminder_injected',
  };

  /// 是否应当把「本仓不认识的类型」渲染成一行「未知事件」。
  ///
  /// 三个条件全部满足才算「契约漂移」：
  ///
  /// 1. **不认识**（不在 [all]）；
  /// 2. **落库**（`transient == false`）——增量/心跳类不该进时间线；
  /// 3. **不像控制事件**：既没被服务端标 `diagnostic`，也不在 [diagnosticOnly] 里。
  ///
  /// 命中时由归约器产出一条 [UnknownEventItem]（同 turn 同类型合并计数），
  /// 让「服务端新增了时间线事件、客户端版本落后」这件事**可见**而不是静默丢帧；
  /// 未命中时照旧只记日志（由 [ChatStreamController] 每个类型记一次）。
  static bool shouldSurfaceUnknown({
    required String eventType,
    required bool transient,
    required bool diagnostic,
  }) =>
      !all.contains(eventType) &&
      !transient &&
      !diagnostic &&
      !diagnosticOnly.contains(eventType);
}
