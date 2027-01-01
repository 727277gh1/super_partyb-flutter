part of 'conversation_page.dart';

// 本文件承载对话页的**对外配置与展示小组件**：`ConversationPage` 的参数表
// （两端装配契约）与日期分隔 / 未读分隔 / AppBar 标题。页面状态与时间线
// 装配留在 `_ConversationPageState` 所在的库根文件。

/// 对话页：时间线 + 输入框。
///
/// ## 数据来源
///
/// [controller] 的 `items` 流（归约后的 `List<ConversationItem>`）。页面**不做**
/// 任何归约/合并——那是 `spb_domain` 的职责，页面只负责渲染。
///
/// ## 自动滚到底
///
/// 新项到达时若用户**已在底部附近**则自动滚到底；若用户正在向上翻看历史
/// 则**不打扰**（否则滚动位置会被强制拽走，无法回看）。判定阈值见
/// [_autoScrollThreshold]。
///
/// 这是桌面 IM 的标准行为：无条件自动滚动会让「用户正在读历史时来一条新消息」
/// 变成一场与滚动的拔河。
class ConversationPage extends StatefulWidget {
  const ConversationPage({
    super.key,
    required this.controller,
    this.title,
    this.titleIsTwinExploration = false,
    this.onResolveConfirmation,
    this.onResolveFeedback,
    this.onAcceptHabit,
    this.onEditAndAcceptHabit,
    this.onDismissHabit,
    this.onSnoozeHabit,
    this.onSpecAction,
    this.onSelectAgent,
    this.onSend,
    this.onSendAttachments,
    this.voiceRecorder,
    this.onTranscribeAudio,
    this.onRetryTurn,
    this.enableSearch = false,
    this.overflowItems,
    this.onFlush,
    this.onFlushWithStrategy,
    this.onNewSession,
    this.onCancelTurn,
    this.onLoadOlder,
    this.loadVisualization,
    this.onVisualizationForeground,
    this.onReconnect,
    this.onDownloadAgentFile,
    this.onLoadThumbnailAgentFile,
    this.onOpenAgentFile,
    this.onRevealAgentFile,
    this.onPreviewAgentFile,
    this.onOpenLink,
    this.historyKey,
    this.draftStore,
    this.anchorTurnId,
    this.anchorBackfillPages = defaultAnchorBackfillPages,
    this.onAnchorResolved,
    this.loadPending,
    this.undoPending,
    this.pendingReloadKey,
    this.activities,
    this.activitiesSnapshot,
    this.contextUsage,
    this.contextUsageSnapshot,
    this.usageSummary,
    this.usageSummarySnapshot,
    this.executionStatus,
    this.executionStatusSnapshot,
    this.dispatchProgress,
    this.dispatchProgressSnapshot,
    this.ttsStatus,
    this.ttsStatusSnapshot,
    this.staleTurnIds,
    this.staleTurnIdsSnapshot,
    this.outboxEntries,
    this.outboxSnapshot,
    this.onCancelOutbox,
    this.onRetryOutbox,
    this.onRemoveOutbox,
    this.actions,
    this.emptyHint = '还没有对话，输入消息开始吧',
  });

  final ChatStreamController controller;

  /// AppBar 右侧追加的操作（不覆盖连接指示等内置项）。
  ///
  /// ## 为什么提供这个插槽而不要求调用方自建 Scaffold
  ///
  /// 桌面端要在 AppBar 放「交付物侧边栏开关」，但它不属于对话页的固有部件
  /// （移动端没有侧边栏）。提供一个**只在尾部追加**的插槽，移动端不传即可，
  /// 无需各平台自建一整套 Scaffold。
  final List<Widget>? actions;

  /// AppBar 标题。null 时不显示 AppBar。
  ///
  /// ## 为什么标题由调用方给，而不是页面自己拉 group
  ///
  /// 页面只拿到 `controller` 与一堆注入回调，**不持有** `ChatGroup`——权威
  /// group 由两端 router 的 `_loadGroup()` 拉取（它们各自还要用它渲染设置
  /// 面板 / Agent 标签）。故标题是装配层的事，页面只负责渲染。
  ///
  /// ⚠️ 两端装配层都传的是 **group.title**（对话名），而不是固定的「对话」：
  /// 进入某个对话后 AppBar 必须回答「我在哪个对话里」，而列表页的 AppBar 已经
  /// 叫「对话」——两处同名会让用户看不出自己是否真的进去了。
  final String? title;

  /// 当前对话是否为孪生自建探索群（`metadata.kind=twin_exploration`）：
  /// 为真时在 AppBar 标题旁展示「孪生探索」胶囊（与对话列表同口径）。
  ///
  /// 由装配层判断（它们持有 `_group`）；页面仍不拉 group。
  final bool titleIsTwinExploration;

  /// 确认卡选项回调。参数为（group id, 卡行 id, 选项文案）。
  ///
  /// ## 为什么必须带 groupId（issue #1）
  ///
  /// 真实写端点是 `POST /api/chat/groups/:group_id/confirmations/:id/resolve`
  /// ——路径里必须有 group_id。只传 confirmationId 无法拼出该路径，
  /// 调用方只能报 404（且是静默的）。
  ///
  /// 为 null 时确认卡按钮禁用。
  final void Function(String groupId, String confirmationId, String option)?
  onResolveConfirmation;

  /// 归属反馈卡回调。参数为（回执 token, 是否准确）。
  ///
  /// 与 [onResolveConfirmation] 同理注入：真实写端点是
  /// `POST /chat/feedback/:token/resolve`，页面只收集意图，请求与错误翻译
  /// 归调用方（也使 widget test 无需 HTTP mock）。
  ///
  /// ## 返回 `Future` 而不是 `void`（与 [onResolveConfirmation] 不同）
  ///
  /// 归属反馈的回执是**一次性 CAS**，而确认卡的失败会由服务端在下个 turn 内
  /// 回 `confirmation_resolved`/`confirmation_expired` 重新收敛；反馈没有这条
  /// 回路。若回调不把结果交回来，页面就只能盲目置灰或什么都不做：
  ///
  /// - 盲目置灰 → 一次网络故障就把卡片变成只读，用户再无重试入口；
  /// - 什么都不做 → 用户看到「点了没反应」（2026-10 的真实报障，当时还叠加了
  ///   请求体键名错误，见 `ChatApi.resolveFeedback` 的说明）。
  ///
  /// 故这里要求返回 `Future`：成功才置灰，失败由页面提示并保留可重试。
  /// 回调抛出的异常按「失败」处理（调用方无需自己吞）。
  ///
  /// 为 null 时反馈卡按钮禁用。
  final Future<void> Function(String token, bool correct)? onResolveFeedback;

  /// 习惯建议卡：接受（`action=accept`）。
  ///
  /// 服务端会据此建出 active pattern（`misc_extra.go` 的
  /// `createPatternFromSuggestion`），所以这是**有副作用的写操作**，
  /// app 层应给出成功/失败反馈。
  ///
  /// 为 null 时接受按钮不显示。
  final void Function(HabitSuggestionItem suggestion)? onAcceptHabit;

  /// 习惯建议卡：忽略（`action=dismiss`，服务端写 24h 冷却窗口）。
  final void Function(HabitSuggestionItem suggestion)? onDismissHabit;

  /// 习惯建议卡：就地编辑后接受（`action=edit_and_accept` + `pattern_patch`）。
  ///
  /// 与 [onAcceptHabit] 同属「建出 active pattern」的写操作，区别只是服务端
  /// 会先把 patch 合并进候选值（`applyPatternPatch`，出现即覆盖、未出现即保留）。
  ///
  /// patch 的字段集由服务端下发的 `editable_fields` 决定（见
  /// `HabitSuggestionEditor`），本页不做任何筛选。
  ///
  /// 为 null 时编辑入口不显示。
  final void Function(
    HabitSuggestionItem suggestion,
    Map<String, dynamic> patch,
  )?
  onEditAndAcceptHabit;

  /// 习惯建议卡：稍后提醒（`action=snooze` + 选中的时长）。
  ///
  /// 时长→`snooze_until` 的换算在 [HabitSnoozeOption.untilIso]（UTC），
  /// 不由本页做：那是契约计算，归 `spb_models`，否则两个端会算出不同时区。
  final void Function(HabitSuggestionItem suggestion, HabitSnoozeOption option)?
  onSnoozeHabit;

  /// spec 卡片上的动作回调（建议卡 `copy_text`、归属反馈卡 `send_next_input`）。
  ///
  /// 页面只上抛动作，由 app 层决定怎么处理（copy_text → 回填输入框、
  /// send_next_input → 直接发送），保持「页面不持有 ChatApi」的分层约定。
  final void Function(SpecUiAction action)? onSpecAction;

  /// 把选中 Agent 切到指定 id（建议卡标注了 agent_id 时）。
  ///
  /// 与 [onSpecAction] 分开：切 agent 是**本地 UI 状态**，不是网络动作，
  /// app 层只需 setState 即可，走同一回调会把两件事耦合。
  final void Function(String agentId)? onSelectAgent;

  /// 自定义发送逻辑。为 null 时用 `controller.send(input: text)`。
  ///
  /// 之所以可覆盖：悬浮窗等入口走 `QuickCaptureUseCase`（无归属），
  /// 而本页是「已知 group」的常规发送。
  final Future<void> Function(String text)? onSend;
  final Future<void> Function(ChatAttachmentSubmission submission)?
  onSendAttachments;

  /// 麦克风录音能力；由 app 装配层按平台注入。
  final VoiceRecorder? voiceRecorder;

  /// 服务端转写回调。页面不直接持有 API client。
  final Future<String> Function(VoiceRecording recording)? onTranscribeAudio;

  /// 重发一个**已失败**的 turn（用原输入重新投递一轮）。
  ///
  /// ## 为什么需要它
  ///
  /// `error` 事件是回合终态（服务端不会再产出任何内容），用户唯一的出路是
  /// 把那段输入再发一次。没有这个入口，用户只能手动重打一遍——而重打的输入
  /// 会变成一个**新 turn**，与失败那轮并列显示，历史里留下两条几乎一样的用户
  /// 消息（webapp 的 `handleRetryTurn` 正是为此存在）。
  ///
  /// ## 为什么不复用 `onSend`
  ///
  /// `onSend` 的语义是「发一条**新**消息」：它走 `/users/:uid/chat/messages`
  /// 的完整前置链（分类 → 路由 → 归属判定），并生成新的 `request_id`。
  /// 重发要的是「锁定原 group + 原 agent，不再跑路由」，并**换一个新
  /// `request_id`**（否则命中幂等去重，返回那个已失败的 turn，等于什么都没做）。
  /// 这两点在装配层用 [ChatStreamController.send] 的 `groupId`/`agentId`/
  /// `routingMode` 参数表达，页面不该知道。
  ///
  /// 参数是失败 turn 的输入文本与当时选中的 agent。
  ///
  /// 为 null 时错误条不展示「重发」按钮。
  final Future<void> Function(String text, String? agentId)? onRetryTurn;

  /// 「立即发送」：把服务端缓冲区里已 pending 的消息立即合并提交。
  ///
  /// null = 不显示该入口（如移动端或未接线时）。
  ///
  /// 与 [onSend] 的区别见 `MessageComposer` 的类文档：前者发**新的一条**，
  /// 本回调推**已经排队的那批**。
  ///
  /// 返回 [FlushResult] 而非 `void`：服务端可能回 `confirmation_required`
  /// （HTTP 200 但**什么都没提交**），需要选策略后重试。
  final FlushPending? onFlush;

  /// 按用户选定的冲突策略重新提交（[onFlush] 返回待确认时才会用到）。
  final FlushWithStrategy? onFlushWithStrategy;

  /// 「清空上下文」（同 group 新会话）的回调。null 时入口隐藏。
  ///
  /// 本页只负责透传给 [MessageComposer]（确认框与在途禁用都在那里），真实
  /// 动作是 `POST /chat/groups/:gid/sessions/switch`（`force_new_session: true`），
  /// 由 app 层注入——与 [onSend] 同一约定：页面不依赖 `spb_api`。
  final Future<void> Function()? onNewSession;

  /// 下载 agent 文件产物的回调。null 时下载按钮禁用。
  ///
  /// 页面不直接依赖 `spb_api`：真实下载（`UfsApi.download` + 落盘）由 app 层注入。
  final Future<void> Function(AgentFileItem file)? onDownloadAgentFile;

  /// 加载 agent 文件缩略图（仅图片类有意义）。返回字节则内联渲染，null/失败退化为图标。
  ///
  /// 与 [onDownloadAgentFile] 同取向：页面不依赖 `spb_api`，真实请求
  /// （`UfsApi.thumbnail`）由 app 层注入。
  ///
  /// **未注入时卡片完全不发请求**（`AgentFileCard._maybeLoadThumbnail` 在
  /// loader 为 null 时直接返回），故只读时间线用法不受影响。
  final Future<List<int>?> Function(AgentFileItem file)?
  onLoadThumbnailAgentFile;

  /// 用系统默认程序打开 agent 文件（的本地副本）。
  ///
  /// 与 [onDownloadAgentFile] 同取向：页面不碰平台 IO，真实动作
  /// （解析本地路径 → 必要时先下载 → `caps.openFile`）由 app 层注入。
  ///
  /// **为 null 时卡片不渲染该菜单项**（而非渲染一个点了没反应的项）。
  /// 移动端就是这样：它注入 `NoopDesktopCapabilities`，`openFile` 恒 false，
  /// 接上只会让用户点「打开」得到「无法打开文件」。
  final OpenAgentFile? onOpenAgentFile;

  /// 在系统文件管理器中定位 agent 文件。null 时不渲染该菜单项（同
  /// [onOpenAgentFile]）。
  final RevealAgentFile? onRevealAgentFile;

  /// 文件预览能力（文本 / 图片 / 外部跳转）。
  ///
  /// 与 [onDownloadAgentFile] 同取向：页面不依赖 `spb_api`，真实取数
  /// （`UfsApi.download`）与 URL 拼接由 app 层注入。
  ///
  /// **为 null 时卡片不渲染预览按钮**——只读时间线用法完全不受影响。
  final AgentFilePreviewCallbacks? onPreviewAgentFile;

  /// 打开 Markdown 回复里的链接。null 时链接不响应点击（仅保留样式）。
  ///
  /// 与 [onDownloadAgentFile] 同理：打开 URL 属平台 IO（桌面端走 `xdg-open` /
  /// `open` / `explorer`，移动端走 `url_launcher`），页面只收集意图，由 app
  /// 层注入。
  final void Function(String url, String title)? onOpenLink;

  /// 停止正在生成的轮次（入参是 [ConversationItem.turnId]）。
  ///
  /// ## 为什么用注入而不是直接调 `ChatApi.cancelTurn`
  ///
  /// 与 [onResolveConfirmation] 同理：本页只收集意图（用户点了停止），请求与
  /// 错误翻译归调用方。页面不持有 `ChatApi`，故 widget test 里无需 HTTP mock
  /// 就能验证「什么条件下可点、点了传什么 turnId」。
  ///
  /// 为 null 时**不展示**停止按钮（保持「只读时间线」用法）。
  final Future<void> Function(String turnId)? onCancelTurn;

  /// 向上翻页：加载更早的历史。
  ///
  /// 返回 `false` 表示「已到最早一条」，本页据此**停止**继续触发——否则每次滚动
  /// 到顶部都会发一个注定为空的请求（服务端游标 `global_seq < 0` 恒无结果）。
  ///
  /// 为 null 时不展示「加载更早」入口（保持「只读时间线」用法）。
  final Future<bool> Function()? onLoadOlder;
  final LoadVisualization? loadVisualization;
  final void Function(bool)? onVisualizationForeground;

  /// 手动重连 SSE。
  ///
  /// ## 为什么需要它
  ///
  /// `SseClient` 自带指数退避重连，但退避到 `maxRetries` 后会把状态置为
  /// [SseState.failed] **永久停手**；而 `reconnecting` 期间遇到长退避时，用户
  /// 也可能不想等。两种情况下用户都需要一个「现在就再试一次」的入口。
  ///
  /// ## 为什么用注入而不是直接调 `controller.reconnect()`
  ///
  /// 与 [onCancelTurn] 同理：页面只收集意图，请求归调用方。页面已在用
  /// `controller` 读 items/连接状态，但重连是**动作**而非数据，注入后 widget
  /// test 里不需要真 SseClient 就能验证「什么状态下可点、点了几次」。
  ///
  /// 为 null 时指示器不可点（保持纯展示）。
  final VoidCallback? onReconnect;

  /// 当前对话的身份（两端都传 `groupId`）。
  ///
  /// ## 为什么必须显式传，而不能自己看出来
  ///
  /// 翻页终止标记（「已到最早一条」）的**有效范围是「一个对话」**，换了对话必须
  /// 重置。但本页无法自行察觉切换：SSE 是 user 级订阅，切 group 走的是
  /// `ChatStreamController.switchGroup`——**控制器实例不变**，`_ChatPage` 也未带
  /// `key`，故 State 被复用，`didUpdateWidget` 里 `oldWidget.controller ==
  /// widget.controller`。
  ///
  /// 不重置的后果：在 A 对话翻到头后切到 B，`_reachedOldest` 仍是 true，B 的
  /// 历史永远翻不出来（且毫无报错）。
  ///
  /// 不复用 [pendingReloadKey]：那个参数只在待处理栏接线时才存在，而翻页与它
  /// 无关——两者的值碰巧都是 groupId，但耦合会让「只接线待处理栏」的用法
  /// 静默带走翻页的正确性。
  final String? historyKey;

  /// 按会话保存草稿的存储；null 时用共享实例。
  final ChatDraftStore? draftStore;

  /// 深链锚点：要落到「哪一轮」（`?turn=<turnId>`）。
  ///
  /// 由装配层从路由参数取来（`/chat/{groupId}?turn={turnId}`），页面只负责
  /// **落位与状态**。空 / 非法值（[normalizeTurnAnchor] 归一后为 null）等价于
  /// 「没有锚点」，页面不做任何事——锚点来自 URL，任何人都能改，页面不能因为
  /// 一个脏参数抛异常或把自己钉在某处。
  ///
  /// ## 作用域：已加载的轮次 + 有界补页（issue #108）
  ///
  /// 首屏回填 200 条事件 + 实时流累积，早期轮次可能根本不在
  /// [ChatStreamController.snapshot] 里。目标轮不在区间时，页面会经
  /// [onLoadOlder] **自动向上补页**，最多 [anchorBackfillPages] 页；补到即落位，
  /// 补不到才给一次可见提示（[TurnAnchorOutcome.missing]）。
  ///
  /// ## 为什么不无限补
  ///
  /// 一次深链把整个历史拉下来既是几十个请求，也让「点一下等多久」不可控；
  /// 而补页会同时驱动「首屏滚到底」与「滚到顶翻页」两条既有通路，页数必须
  /// 有界才能让三者不互相抢滚动位置（`chat.md` §6.92）。
  final String? anchorTurnId;

  /// 锚点越界时最多自动向上补几页历史（issue #108）。
  ///
  /// `0` = 不补页（只认已加载范围）。默认 [defaultAnchorBackfillPages]。
  ///
  /// ## 单独开参数而不是写死常量
  ///
  /// 上限是**可测、可调**的行为参数：页面测试要能构造「第 3 页才命中」与
  /// 「页数用尽」，不靠堆几十轮真实历史；装配层将来若发现 5 页不够（长对话
  /// 的分享链接），也只改这一处。
  final int anchorBackfillPages;

  /// [anchorBackfillPages] 的默认值：5 页。
  ///
  /// 每页是 `onLoadOlder` 的一批（服务端 `before_global_seq` 分页，客户端按
  /// 200 条首屏 + 之后每页 50 条），5 页 ≈ 250~1000 条事件，覆盖「几天前的
  /// 一轮」。
  static const int defaultAnchorBackfillPages = 5;

  /// 锚点定位结果（每个锚点值**每个结果**至多回调一次）。
  ///
  /// `missing` 也会随每次 items 变化重试定位（以便用户向上翻页把目标轮载入后
  /// **自动补跳**），但回调与提示都按锚点值去重——否则翻页过程中会反复刷屏、
  /// 回调也会被当成「新的失败」重复消费。
  ///
  /// 页面自己会给出 `missing` 的可见提示（它持有 `ScaffoldMessenger`），本回调
  /// 是给装配层做「清地址栏 / 统计 / 埋点」用的——不透传不会影响正确性。
  final void Function(TurnAnchorOutcome outcome)? onAnchorResolved;

  /// 加载当前 group 的待处理收件箱消息。
  ///
  /// ## 为什么是「加载 + 撤销」两个回调，而不是收一个 `ChatApi`
  ///
  /// 撤销需要 **userId**（`POST /users/:uid/chat/messages/:id/undo`），而页面
  /// 不该知道 userId 从哪来（那要走 `/api/auth/me`，两端时机不同）。注入后
  /// 本页在 widget test 里可以完整验证（含 409 分支），不需要 HTTP mock。
  ///
  /// 为 null 时不展示待处理栏（保持「只读时间线」用法）。
  final LoadPendingMessages? loadPending;

  /// 撤销一条待处理消息（参数是 `ChatInboxMessage.id`，不是 turn id）。
  final UndoPendingMessage? undoPending;

  /// 变化时重新加载待处理消息（传 groupId）。
  ///
  /// 见 [PendingMessagesBar.reloadKey]：切换 group 时 State 会被复用，
  /// 不靠这个键就会一直显示上一个 group 的待处理消息。
  final String? pendingReloadKey;

  /// 执行中活动快照流（`turn_activity`，Transient）。
  ///
  /// ## 它解决什么问题
  ///
  /// 执行器在「已起跑但还没吐出任何正文」的空窗期是静默的（读代码、跑 bash、
  /// 等模型首 token），此时时间线不动，用户分不清「在干活」与「卡死了」。
  /// 本流携带「已运行多久 + 上一步是什么」，用于展示进度。
  ///
  /// ## 为什么是 Map 而不是单条快照
  ///
  /// SSE 是 user 级订阅，一条流里可能同时存在多个 turn 的活动。单条快照只能
  /// 表达「最近一次事件属于哪个 turn」，若那个 turn 不是当前流式的 turn，
  /// 页面就无法拿到自己需要的那条。Map 按 turnId 索引，直查即得。
  ///
  /// 为 null 时不展示活动指示（与 [activitiesSnapshot] 一同省略）。
  final Stream<Map<String, TurnActivitySnapshot>>? activities;

  /// 首帧活动快照（供首屏渲染，避免等下一次推送）。
  ///
  /// 与 [activities] 的关系同 `controller.snapshot` 与 `controller.items`：
  /// 快照是同步初值，流是后续增量。两者都要传，否则「事件在订阅前已到达」
  /// 会让指示器到下一次心跳（约 15s）才出现。
  final Map<String, TurnActivitySnapshot>? activitiesSnapshot;

  /// 上下文用量流（`context_update` 归约输出）。
  ///
  /// ## 为什么渲染在顶部而不在时间线里
  ///
  /// 用量是**持续变化的一行状态数字**（每次压缩、每轮 pigo 收尾都会刷），
  /// 不是对话正文。进时间线会不断插入/更新条目把对话冲散，而回看历史时
  /// 旧值毫无意义。webapp 同样把它放在状态侧边栏（`WorkbenchStatusSidebar`）
  /// 而非消息流。
  ///
  /// ## 与 [activities] 同取向
  ///
  /// 都是「调用方注入才订阅」的旁路状态：未注入时本页是纯只读时间线。
  /// 为 null 时不展示用量区。
  final Stream<ContextUsage?>? contextUsage;

  /// 首帧用量快照（同步初值）。
  ///
  /// 读 `controller.contextUsageSnapshot` 是同步 getter，建立不了依赖，故首帧
  /// 值必须由调用方显式传入（同 [activitiesSnapshot]）。
  final ContextUsage? contextUsageSnapshot;

  /// group 级 token 消耗合计流（`usage-summary` 基线 + `token_usage` 增量）。
  ///
  /// ## 与 [contextUsage] 的分工（两个量，不可合并）
  ///
  /// - 本参数：**账单**——这个对话总共烧了多少 token（服务端 SUM 聚合，
  ///   单调递增）；
  /// - [contextUsage]：**水位**——当前占多少上下文窗口（`context_update`
  ///   快照，compaction 后会变小）。
  ///
  /// 两者都在顶部读数区展示但各自成行；塞进同一个「已用 / 窗口」会得到一个
  /// 既不解释账单也不解释压缩的数字（webapp 状态侧栏为此拆成两段）。
  ///
  /// 为 null 时不展示消耗区（同 [contextUsage] 的「注入才订阅」取向）。
  final Stream<GroupUsageSummary?>? usageSummary;

  /// 首帧消耗快照（同步初值，同 [contextUsageSnapshot]）。
  final GroupUsageSummary? usageSummarySnapshot;

  /// 执行等待/重试状态流（`queue_state` / `retry_scheduled` 归约输出）。
  ///
  /// ## 它回答什么
  ///
  /// 「我发了消息，为什么还没回复」——是**在排队等名额**，还是**在重试**。
  /// 两者在时间线上都没有任何内容，没有它就只能干等。
  ///
  /// ## 与 [activities] 的关系：同一槽位，本流优先
  ///
  /// [activities] 是「已在跑但没正文」，本流是「还没开始跑」。两者不会同时
  /// 有意义，故共用时间线底部那一条状态位，且本流胜出（对齐 webapp 的
  /// `turn.activity && !turn.queueReason` 判定）。
  ///
  /// 为 null 时不展示。未注入时本页不展示等待提示（同 [activities]）。
  final Stream<ExecutionStatus?>? executionStatus;

  /// 首帧等待状态（同步初值，同 [contextUsageSnapshot]）。
  final ExecutionStatus? executionStatusSnapshot;

  /// 首 token 之前的分发进度流（`dispatch_stage`，Transient；issue #114）。
  ///
  /// ## 它补的是 [executionStatus] **之前**那一段
  ///
  /// [executionStatus] 说的是「服务端已建 turn、正在排队/重试」；而分类归属、
  /// 匹配 Agent、入队发生在**建 turn 之前**，此前对用户完全不可见（生产长尾
  /// 3711ms）。这条流带着「当前在哪一段」，由 [DispatchProgressBar] 渲染。
  ///
  /// ## 与 [executionStatus] 共用同一条槽位（时间线底部、输入框之上）
  ///
  /// 两者不重叠：分发结束（root 收尾帧）即收起进度条、把等待交回
  /// [executionStatus]。同时显示只会在「旧轮还在跑、新消息正在分发」时出现，
  /// 那时确实是两次等待，分别显示是对的。
  ///
  /// 为 null 时不展示（同 [activities] 的「注入才订阅」取向）；服务端
  /// `SPB_DISPATCH_EVENTS` 关闭时永远不会有帧，故未接线的一端零行为变化。
  final Stream<DispatchStageProgress?>? dispatchProgress;

  /// 首帧分发进度快照（同步初值，同 [activitiesSnapshot]）。
  final DispatchStageProgress? dispatchProgressSnapshot;

  /// 语音播报状态流（`tts_started` / `tts_completed` / `tts_failed` 归约输出）。
  ///
  /// ## 只做状态展示，不引入播放
  ///
  /// 本参数只驱动一条状态文字，**不**持有可播放句柄、**不**触发播放；
  /// 音频文件仍走交付物同步链路。
  ///
  /// ## 为什么贴顶而不进时间线
  ///
  /// 语音是文本回复的衍生物，不是独立的一条回复。它又是「最近一次播报」的
  /// 单值状态（终态事件在 turn 结束后才到达，那时已无流式项可关联），故与
  /// [contextUsage] 同属**常驻读数区**，不进时间线。
  ///
  /// 为 null 时不展示。未注入时本页不展示播报状态。
  final Stream<TtsStatus?>? ttsStatus;

  /// 首帧播报状态（同步初值，同 [contextUsageSnapshot]）。
  ///
  /// 非空：无播报事件时为 [TtsPhase.idle]，UI 用 [TtsStatus.hasStatus] 判断。
  final TtsStatus? ttsStatusSnapshot;

  /// 「长时间无进展」的 turn 集合流（见 `ChatStreamController.staleTurnIds`）。
  ///
  /// ## 为什么由 app 层注入而不是页面自己计时
  ///
  /// 判据是「距最后一次事件」——而 `turn_activity` 是「执行器仍在跑」的直接
  /// 证据却**不进 [controller.items]**（走 activities 通道）。页面只看得见
  /// items，据此计时会把「只有工具心跳、尚无正文」的长 turn 误判成卡死。
  ///
  /// ## 语义是提示，不是终态
  ///
  /// 收到某个 turnId 时，本页**只**做两件事：停掉它的流式光标、让位提示条。
  /// **不**禁用取消——turn 可能真在跑，而取消是用户此时唯一的出路。
  ///
  /// 未注入时不展示超时提示——保持本页在未接线时仍是纯只读时间线
  /// （同 [onCancelTurn] / [activities] 的取向）。
  final Stream<Set<String>>? staleTurnIds;

  /// 超时集合的同步初值（同 [contextUsageSnapshot]）。
  final Set<String>? staleTurnIdsSnapshot;

  /// 离线队列的「待发送」条（issue #26 切片 C / issue #30）。
  ///
  /// null = 不展示（未接线时；页面单测不必造队列）。
  ///
  /// ## 为什么是「一个流 + 一个快照 + 三个回调」，而不是直接注入 `OutboxQueue`
  ///
  /// 与 `loadPending` / `undoPending` 同一取向：本包只做渲染与交互，网络/存储
  /// 实现由 app 注入。且本包只依赖契约类型 `OutboxEntry`，不需要知道队列的
  /// 重试/持久化实现。
  ///
  /// ## 为什么快照与流都要（同 `activities` 的取向）
  ///
  /// 页面可能在队列已有条目**之后**才挂载（从列表页点进来）。只看流会错过
  /// 那一次推送，首帧显示为空。
  final Stream<List<OutboxEntry>>? outboxEntries;

  /// 队列快照（供首帧渲染）。
  final List<OutboxEntry>? outboxSnapshot;

  /// 取消一条待发送消息（返回 false = 被拒绝，条目正在投递中）。
  final Future<bool> Function(String id)? onCancelOutbox;

  /// 手动重试一条（针对彻底失败的条目）。
  final Future<bool> Function(String id)? onRetryOutbox;

  /// 丢弃一条（删除，不再投递）。
  final Future<void> Function(String id)? onRemoveOutbox;

  /// 是否在 AppBar 展示「在本对话中搜索」入口。
  ///
  /// ## 为什么由本页自己实现（而不是交给 app 层）
  ///
  /// 搜索命中后要**滚回时间线的某一条**，那需要本页的 `ScrollController` 与
  /// 归约后的 `_items`。两者都是页面私有 State，app 层拿不到。故本参数是
  /// **开关**，不是实现注入。
  ///
  /// ## 为什么默认 false
  ///
  /// 移动端 AppBar 此前已无余量（见 issue #31：≤412dp 溢出），若默认开启会
  /// 把「未接线的调用方」也一起撑破。故默认关闭，由各端在确认空间足够后
  /// 显式打开（桌面端有宽屏空间；移动端先修 AppBar 再开）。
  final bool enableSearch;

  /// 窄屏溢出菜单的条目。null = 不渲染溢出菜单（宽屏或未接线）。
  ///
  /// ## 为什么由调用方提供条目、页面负责渲染
  ///
  /// 三个低频入口（对话设置 / 任务清单 / 目标历史）的**动作**属于各端
  /// （它们各自持有弹层与 State），而「在本对话中搜索」的**动作**属于本页
  /// （需要页面的 `ScrollController` 与 `_items`）。
  ///
  /// 故页面把两者合成一个菜单：调用方给条目，页面把自己的搜索项**追加在
  /// 末尾**并渲染整个菜单。若让调用方渲染菜单，搜索项就得由调用方触发——
  /// 而它拿不到页面私有 State。
  ///
  /// 见 issue #31（窄屏 AppBar 溢出）。
  final List<ConversationOverflowItem>? overflowItems;

  final String emptyHint;

  @override
  State<ConversationPage> createState() => _ConversationPageState();
}

/// 时间线日期分隔：今天 / 昨天 / yyyy-MM-dd。
class _ConversationDateHeader extends StatelessWidget {
  const _ConversationDateHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final line = Expanded(
      child: Divider(height: SpbSpacing.lg, color: SpbLine.hairline(scheme)),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Semantics(
        header: true,
        child: Row(
          children: [
            line,
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
              child: Text(
                label,
                key: ValueKey('conversation-date-$label'),
                style: SpbType.badge(theme.textTheme)?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            line,
          ],
        ),
      ),
    );
  }
}

/// 上翻历史时新消息起点分隔。
class _ConversationUnreadDivider extends StatelessWidget {
  const _ConversationUnreadDivider();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Semantics(
        header: true,
        child: Row(
          children: [
            Expanded(
              child: Divider(
                height: SpbSpacing.lg,
                color: scheme.primary.withValues(alpha: 0.4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
              child: Text(
                '以下为新消息',
                key: const ValueKey('conversation-unread-divider'),
                style: SpbType.badge(
                  theme.textTheme,
                )?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
              ),
            ),
            Expanded(
              child: Divider(
                height: SpbSpacing.lg,
                color: scheme.primary.withValues(alpha: 0.4),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// AppBar 标题（可带「孪生探索」胶囊）。
///
/// 窄屏/大字号下优先保留对话名：放不下胶囊时只显示标题，避免 AppBar 溢出
/// （移动端窄屏 AppBar 余量本就紧张，见 issue #31）。
class _ConversationAppBarTitle extends StatelessWidget {
  const _ConversationAppBarTitle({
    required this.title,
    required this.twinExploration,
  });

  final String title;
  final bool twinExploration;

  @override
  Widget build(BuildContext context) {
    final text = Text(title, overflow: TextOverflow.ellipsis);
    if (!twinExploration) return text;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 200) return text;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: text),
            const SizedBox(width: SpbSpacing.sm),
            const TwinExplorationTag(),
          ],
        );
      },
    );
  }
}
