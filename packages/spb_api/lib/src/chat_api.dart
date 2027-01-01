import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart' show unwrapItems;
import 'chat_groups.dart';
import 'chat_http.dart';
import 'chat_messages.dart';
import 'chat_results.dart';
import 'chat_uploads.dart';

export 'chat_results.dart';

/// 聊天领域 API 客户端。
///
/// 端点全部来自 Go API 真实路由（见 `apps/go-api/internal/server/`）：
/// - `chat.go` → `/chat/groups*`
/// - `chat_stream.go` → `/users/:user_id/chat/*`
/// - `chat_ext.go` → goal / schedule / fork / workspace-sync
///
/// ⚠️ 本类只做「调用 + 反序列化」，**不含业务决策**（如路由、重试策略）。
class ChatApi {
  ChatApi(Dio dio) : _http = ChatHttp(dio);
  final ChatHttp _http;
  late final _groups = ChatGroupEndpoints(_http);
  late final _messages = ChatMessageEndpoints(_http);
  late final _uploads = ChatUploadEndpoints(_http);

  // 端点实现见 [ChatGroupEndpoints]。
  Future<VisualizationRevision> visualizationRevision(
    String groupId,
    String artifactId,
    int revision,
  ) => _groups.visualizationRevision(groupId, artifactId, revision);

  Future<VisualizationRecoveryPage> visualizationEvents(
    String groupId, {
    int after = 0,
    int? through,
  }) => _groups.visualizationEvents(groupId, after: after, through: through);

  Future<List<ChatGroup>> listGroups({
    String? status,
    int limit = 50,
    int offset = 0,
  }) => _groups.listGroups(status: status, limit: limit, offset: offset);

  Future<ChatGroup> getGroup(String groupId) => _groups.getGroup(groupId);

  Future<ChatGroup> createGroup({
    required String title,
    String? agentId,
    Map<String, dynamic>? metadata,
  }) => _groups.createGroup(title: title, agentId: agentId, metadata: metadata);

  Future<ChatGroup> patchGroup(
    String groupId, {
    String? title,
    String? status,
    String? goal,
    Map<String, dynamic>? metadata,
  }) => _groups.patchGroup(
    groupId,
    title: title,
    status: status,
    goal: goal,
    metadata: metadata,
  );

  Future<void> regenerateTitle(String groupId) =>
      _groups.regenerateTitle(groupId);

  Future<void> deleteGroup(String groupId) => _groups.deleteGroup(groupId);

  Future<void> archiveGroup(String groupId) => _groups.archiveGroup(groupId);

  Future<void> unarchiveGroup(String groupId) =>
      _groups.unarchiveGroup(groupId);

  Future<List<int>> downloadSnapshotMarkdown(
    String groupId,
    String snapshotId,
  ) => _groups.downloadSnapshotMarkdown(groupId, snapshotId);

  Future<List<int>> downloadSnapshotHtml(String groupId, String snapshotId) =>
      _groups.downloadSnapshotHtml(groupId, snapshotId);

  Future<ArchiveSnapshotSiteAction> redeploySnapshotSite(
    String groupId,
    String snapshotId,
  ) => _groups.redeploySnapshotSite(groupId, snapshotId);

  Future<ArchiveSnapshotSiteAction> publishSnapshotSite(
    String groupId,
    String snapshotId,
  ) => _groups.publishSnapshotSite(groupId, snapshotId);

  Future<void> setGroupGoalGate(
    String groupId, {
    bool? enabled,
    int? maxAutoTurns,
  }) => _groups.setGroupGoalGate(
    groupId,
    enabled: enabled,
    maxAutoTurns: maxAutoTurns,
  );

  Future<void> setGroupTts(
    String groupId, {
    bool? enabled,
    bool? narrateThinking,
    String? narrationMode,
    bool? fileSummary,
  }) => _groups.setGroupTts(
    groupId,
    enabled: enabled,
    narrateThinking: narrateThinking,
    narrationMode: narrationMode,
    fileSummary: fileSummary,
  );

  Future<void> setGroupGoal(String groupId, String goalText) =>
      _groups.setGroupGoal(groupId, goalText);

  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int limit = 200,
    String? beforeGlobalSeq,
  }) => _groups.groupTimeline(
    groupId,
    limit: limit,
    beforeGlobalSeq: beforeGlobalSeq,
  );

  Future<GroupUsageSummary> groupUsageSummary(String groupId) =>
      _groups.groupUsageSummary(groupId);

  // 端点实现见 [ChatMessageEndpoints]。
  Future<CreateTurnResult> createTurn(
    String groupId, {
    required String input,
    String? requestId,
    String source = 'direct',
    String? channel,
    String? metadata,
  }) => _messages.createTurn(
    groupId,
    input: input,
    requestId: requestId,
    source: source,
    channel: channel,
    metadata: metadata,
  );

  Future<List<ChatTurn>> listTurns(
    String groupId, {
    int limit = 50,
    int offset = 0,
  }) => _messages.listTurns(groupId, limit: limit, offset: offset);

  Future<ChatTurn> getTurn(String turnId) => _messages.getTurn(turnId);

  Future<void> cancelTurn(String turnId) => _messages.cancelTurn(turnId);

  Future<SendMessageResult> sendMessage(
    String userId, {
    required String input,
    String? groupId,
    String? agentId,
    String routingMode = 'auto',
    String? requestId,
    Map<String, dynamic>? options,
    List<String> fileContext = const [],
  }) => _messages.sendMessage(
    userId,
    input: input,
    groupId: groupId,
    agentId: agentId,
    routingMode: routingMode,
    requestId: requestId,
    options: options,
    fileContext: fileContext,
  );

  Future<List<ChatInboxMessage>> pendingMessages(
    String userId, {
    String? groupId,
    int limit = 20,
  }) => _messages.pendingMessages(userId, groupId: groupId, limit: limit);

  Future<void> undoMessage(String userId, String messageId) =>
      _messages.undoMessage(userId, messageId);

  Future<FlushResult> flushMessages(String userId, {String? groupId}) =>
      _messages.flushMessages(userId, groupId: groupId);

  Future<FlushResult> flushMessagesDetailed(
    String userId, {
    String? groupId,
    List<String>? messageIds,
    String? conflictStrategy,
  }) => _messages.flushMessagesDetailed(
    userId,
    groupId: groupId,
    messageIds: messageIds,
    conflictStrategy: conflictStrategy,
  );

  // 端点实现见 [ChatUploadEndpoints]。
  Future<QuickCaptureResult> quickCapture({required String input}) =>
      _uploads.quickCapture(input: input);

  Future<QuickCaptureUpload> uploadQuickCaptureAttachment({
    List<int>? bytes,
    String? path,
    required String filename,
    String? contentType,
  }) => _uploads.uploadQuickCaptureAttachment(
    bytes: bytes,
    path: path,
    filename: filename,
    contentType: contentType,
  );

  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) => _uploads.enqueueQuickCapture(
    input: input,
    attachments: attachments,
    clientRequestId: clientRequestId,
    enableGroupTts: enableGroupTts,
  );

  Future<WorkspaceFileUpload> uploadWorkspaceFile({
    required String groupId,
    required String relativePath,
    List<int>? bytes,
    String? path,
    required String filename,
    String? contentType,
  }) => _uploads.uploadWorkspaceFile(
    groupId: groupId,
    relativePath: relativePath,
    bytes: bytes,
    path: path,
    filename: filename,
    contentType: contentType,
  );

  Future<WorkspaceSyncReviewsPage> listWorkspaceSyncReviews(String groupId) =>
      _uploads.listWorkspaceSyncReviews(groupId);

  Future<void> resolveWorkspaceSyncReview({
    required String groupId,
    required String reviewId,
    required String revision,
    required WorkspaceSyncReviewAction action,
  }) => _uploads.resolveWorkspaceSyncReview(
    groupId: groupId,
    reviewId: reviewId,
    revision: revision,
    action: action,
  );

  // ==================== 当前用户 ====================

  /// `GET /api/auth/me` —— 取当前登录用户。
  ///
  /// ## 为什么必须有这个方法
  ///
  /// [ChatApi] 里所有 `/users/:user_id/chat/*` 方法都要调用方传 `userId`，但此前
  /// **没有任何地方能拿到它**：客户端不解析 JWT、不申请 API Key，身份由网关 OIDC
  /// 注入。本端点是唯一能问到「我是谁」的入口（服务端从 session 解析，不接受参数）。
  ///
  /// 注意路径前缀是 `/api`（`router.go` 里 `apiv1 := r.Group("/api")` 下的
  /// `auth` 组），与 `/chat/*`、`/me/*` 并列而非嵌套。
  Future<CurrentUser> me() async {
    final res = await _http.get('/api/auth/me');
    return CurrentUser.fromJson(ChatHttp.asMap(res));
  }

  // ==================== 用户偏好 ====================

  /// `GET /me/preferences` —— 读当前用户的偏好。
  ///
  /// ## ⚠️ 路径**不带** `/api` 前缀
  ///
  /// 用户级端点在服务端挂在 `r.Group("/me")`（与 `/me/turns` 同组，见
  /// `router.go` 的 `meRG := r.Group("/me")`），**不在** `apiv1 := r.Group("/api")`
  /// 下。写成 `/api/me/preferences` 会 404，且因前端会把失败降级成「选项区空白」，
  /// 界面上不报错、很难定位——webapp 用回归测试钉住了这一条
  /// （`apps/webapp/src/lib/api/user-preferences.test.ts` 的 `pathOf(...)` 断言
  /// `toBe("/me/preferences")`），客户端照抄该约束。
  ///
  /// 注意与上面 [me] 的对比：那个是 `/api/auth/me`（**带** `/api`）。两个端点的
  /// 前缀不同是既有事实，不能「统一」。
  ///
  /// 服务端只返回**已显式设置**的项，但 `reply_language` 恒有值（未设置时为
  /// `auto`），故调用方无需区分「字段缺失」与「默认」。
  Future<UserPreferences> getPreferences() async {
    final res = await _http.get('/me/preferences');
    return UserPreferences.fromJson(ChatHttp.asMap(res));
  }

  /// `PUT /me/preferences` —— 部分更新偏好，返回**生效值**。
  ///
  /// ## 只提交显式传入的键
  ///
  /// 服务端是**部分更新**语义（未提交的保持原值），且显式校验「至少要提交一个
  /// 字段」（全空 body 返回 400）。故这里用 `if (x != null)` 逐键拼接，而非提交
  /// 一个完整对象——后者会把未编辑的字段一并覆盖，且空串会被当成「清空」
  /// （例如只改昵称却把回复语言重置成 auto）。
  ///
  /// ## 空串是**有效入参**（清除），不是「不传」
  ///
  /// 三个字段的空串各有语义，且服务端都接受：
  /// - `displayName: ''` / `avatarUrl: ''` → 清除自设值，展示侧回落默认；
  /// - `defaultAgentId: ''` → 恢复「跟随系统默认」（服务端删记录）；
  /// - `replyLanguage: 'auto'` → 同上（删记录），**不是**空串。
  ///
  /// ## reminder 开关的语义（2026-11 起）
  ///
  /// [followUpSuggest] / [habitSuggest] / [agentRecommend] / [goalJudge] /
  /// [goalDiscovery] / [specJson] 都是**运行时开关**：改完下一轮生效、对该用户全部会话
  /// 生效。它们**不再**是「新建 group 的默认播种值」——群级 metadata 键与
  /// 专用端点已随服务端重构移除（Go `452cc432` / `47e9950e` / `1bdbc38c` /
  /// `7a814ed6` / `040855fe`）。
  ///
  /// 缺省方向**各不相同**，勿照抄：`follow_up_suggest` / `habit_suggest` /
  /// `goal_judge` / `goal_discovery` / `spec_json` 缺省关（判定/注入/误发现有真实成本，
  /// 不该由平台默认替用户按下），`agent_recommend` 缺省**开**（未表态时
  /// 服务端下发 true）。
  ///
  /// 同样只在非 null 时写入：传 `false` 是**有意义的显式关闭**，与「不传」
  /// （保持原值）必须区分——若写成 `if (x == true)` 就会永远无法关闭。
  ///
  /// [twinPushEnabled]（`twin_push_enabled`）同属运行时开关，但它落在孪生域：
  /// 缺省关，且只在 `twin_push_available=true`（部署开了 `TWIN_EXPLORATION_ENABLED`）
  /// 时才有意义——面板据此置灰（契约见 api-contract §5.2.4）。
  ///
  /// ## 非法 `replyLanguage` 会 400（而非静默回落）
  ///
  /// 服务端对白名单外的语言值直接 400 并带上 `supported` 列表。这是**有意**的：
  /// 静默回落 `auto` 会让用户以为设置成功了。故调用方必须把该错误透出给用户，
  /// 不能吞掉。
  ///
  /// ⚠️ 服务端的文案在 [HttpError.body] 里，**不在** `message`——后者恒为
  /// `"HTTP 400"`（见 `ChatHttp`）。要展示给用户必须从 body 提取
  /// `error` / `message` 字段（参见 `GroupSettingsUseCase` 的 `_errorDetail`）。
  ///
  /// ## 返回的是服务端**回读的生效值**
  ///
  /// 与群设置写端点只回布尔不同，这里回的就是完整偏好对象，调用方可直接用它
  /// 替换本地状态（无需再发一次 GET）。
  Future<UserPreferences> updatePreferences({
    String? displayName,
    String? avatarUrl,
    String? replyLanguage,
    String? defaultAgentId,
    String? habitNotifyChannels,
    bool? followUpSuggest,
    bool? habitSuggest,
    bool? agentRecommend,
    bool? goalJudge,
    bool? goalDiscovery,
    bool? specJson,
    bool? twinPushEnabled,
  }) async {
    final body = <String, dynamic>{
      if (displayName != null) 'display_name': displayName,
      if (avatarUrl != null) 'avatar_url': avatarUrl,
      if (replyLanguage != null) 'reply_language': replyLanguage,
      if (defaultAgentId != null) 'default_agent_id': defaultAgentId,
      if (habitNotifyChannels != null)
        'habit_notify_channels': habitNotifyChannels,
      if (followUpSuggest != null) 'follow_up_suggest': followUpSuggest,
      if (habitSuggest != null) 'habit_suggest': habitSuggest,
      if (agentRecommend != null) 'agent_recommend': agentRecommend,
      if (goalJudge != null) 'goal_judge': goalJudge,
      if (goalDiscovery != null) 'goal_discovery': goalDiscovery,
      if (specJson != null) 'spec_json': specJson,
      if (twinPushEnabled != null) 'twin_push_enabled': twinPushEnabled,
    };
    final res = await _http.put('/me/preferences', body: body);
    return UserPreferences.fromJson(ChatHttp.asMap(res));
  }

  /// `GET /me/turns` —— 跨 group 列出当前用户的最近轮次。
  ///
  /// ## 身份来自网关注入的 `X-User-ID`
  ///
  /// 路径里没有 user_id（服务端 `user_turns.go` 的 `currentUser(c)` 取网关
  /// 注入的头），故不需要调用方传 userId。
  ///
  /// ## 参数
  ///
  /// - [limit]：返回条数（服务端默认 100、上限 200）；
  /// - [days]：时间窗口（服务端默认 7、限制 1–90）；
  /// - [status] / [source] / [groupId]：可选过滤。
  ///
  /// 走 [_http.get]（内部调 `ChatHttp`）：`createDio` 的 `validateStatus` 放行 4xx，
  /// 不补判会把 `404 {"error":...}` 当成功解析成空列表。
  Future<List<ChatTurnSummary>> listMyTurns({
    int limit = 50,
    int? days,
    String? status,
    String? source,
    String? groupId,
  }) async {
    final res = await _http.get(
      '/me/turns',
      query: {
        'limit': limit,
        if (days != null) 'days': days,
        if (status != null) 'status': status,
        if (source != null) 'source': source,
        if (groupId != null) 'group_id': groupId,
      },
    );
    return unwrapItems(res, ChatTurnSummary.fromJson);
  }

  /// `GET /me/turns/search?q=&limit=` —— 跨 group 按输入文本关键字搜索轮次。
  ///
  /// ## 响应形状与 [listMyTurns] **完全相同**
  ///
  /// 服务端 `user_turns.go` 的 `search` 与 `list` 尾部都调
  /// `turnToListItem(t, groupTitle, habitTurnIDs)`，故这里同样是
  /// `{items: [...]}` 的 [ChatTurnSummary] 投影。
  ///
  /// ⚠️ **不要**改用 [ChatSearchHit]：那是
  /// `/users/:uid/chat/search`（`chat_stream.go` 的 `search`）的投影，字段是
  /// `input_text` / `agent_id`，与本端点不同。误用的后果见 [ChatSearchHit]
  /// 类文档（每个命中项都退化成空对象，不报错）。
  ///
  /// ## 服务端不认筛选条件
  ///
  /// `search` 只读 `q` 与 `limit`（`parseLimit(c.Query("limit"), 20, 50)`）；
  /// **没有** `days` / `status` / `source` / `group_id`。调用方不要在搜索模式下
  /// 继续展示筛选器为「生效中」（UI 侧必须显式提示或禁用）。
  ///
  /// ## 空 [query] 直接返回空列表，**不发请求**
  ///
  /// 服务端对 trim 后为空的 `q` 返回 **400** `{"error":"q is required"}`
  /// （`user_turns.go:169`）。这里拦在客户端：一个必然失败的往返对调用方没有
  /// 价值，且 400 会被 `ChatHttp` 抛成 `SpbError`——调用方得为一个「输入还没打
  /// 完」的正常中间态去处理异常。
  ///
  /// 这是本文件里少有的「客户端主动拦下请求」的方法，与其余方法的「照实转发」
  /// 惯例不同，故显式记录。
  ///
  /// ## limit 的语义
  ///
  /// 服务端默认 20、上限 50（超限静默夹到 50，不报错），故客户端不必自己夹。
  Future<List<ChatTurnSummary>> searchMyTurns({
    required String query,
    int limit = 20,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final res = await _http.get(
      '/me/turns/search',
      query: {'q': q, 'limit': limit},
    );
    return unwrapItems(res, ChatTurnSummary.fromJson);
  }

  /// `GET /users/:user_id/chat/search?q=&limit=`
  ///
  /// ## 返回的是 turn 摘要，**不是** `ChatEvent`
  ///
  /// 服务端（`chat_stream.go` 的 `search`）返回的是
  /// `{turn_id, group_id, group_title, input_text, created_at, agent_id}`，
  /// **没有** `event_id` / `event_type`。用 `ChatEvent.fromJson` 解析每一项都会
  /// 抛 `FormatException`（该方法对缺失的必需字段做显式校验）。
  ///
  /// 这个陷阱的来源是端点名：它挂在 `/chat/*` 下、又由 `chat_stream.go` 实现，
  /// 很容易让人以为返回事件流的一部分。
  ///
  /// ## limit 的语义
  ///
  /// 服务端 `parseLimit(c.Query("limit"), 20, 50)`：默认 20、上限 50。传超过 50
  /// 会被夹到 50（不会报错），故客户端不必自己夹。
  Future<List<ChatSearchHit>> search(
    String userId, {
    required String query,
    int? limit,
  }) async {
    final res = await _http.get(
      '/users/$userId/chat/search',
      query: {'q': query, if (limit != null) 'limit': limit},
    );
    return unwrapItems(res, ChatSearchHit.fromJson);
  }

  /// `POST /users/:user_id/chat/routing-preview`
  ///
  /// 预览「这句话会落到哪个 agent」。
  ///
  /// ## ⚠️ 服务端当前**只返回兜底默认 Agent**（文案不得夸大）
  ///
  /// 原实现调 `chatrouter.Resolve` 展示 embedding 级联的 trace；**该级联已移除**
  /// （链 A 下线，见 super_partyb AGENTS.md「相似度算法与打分」）。现在服务端返回
  /// 的是 `PickDefaultAgent` 的结果：用户级 `user.default_agent_id` > 系统级
  /// `router.default_agent_id` > 名字序第一个 active agent（`chat_stream.go` 的
  /// `routingPreview`）。
  ///
  /// 因此：
  /// - **不会返回 group**：响应里没有 `group_id`，归属仍由发消息时的分类链决定；
  /// - `route_source` 恒为 `"fallback"`，`votes` 恒为空；
  /// - `candidates` 是**全部 active agent 的前 5 个**（按 id 排序），与这句话的
  ///   语义无关，不能当成「候选排序」。
  ///
  /// 用 [RoutingPreview.fromJson] 解析返回值得到强类型结果（推荐）。
  ///
  /// 不在本方法里直接返回 `RoutingPreview`：本方法的返回类型是既有公开契约
  /// （`Map`），改它会是一个破坏性变更；而解析只需一行。
  Future<Map<String, dynamic>> routingPreview(
    String userId, {
    required String input,
    String? groupId,
  }) async {
    final res = await _http.post(
      '/users/$userId/chat/routing-preview',
      body: {'input': input, if (groupId != null) 'group_id': groupId},
    );
    return ChatHttp.asMap(res);
  }

  // ==================== 运行时参数 ====================

  /// `GET /api/chat/turn-runtime` —— 只读的 turn 运行时参数。
  ///
  /// ## 为什么客户端要拉它（而不是硬编码阈值）
  ///
  /// 客户端的「超时兜底」（距最后一条事件过久仍未收到 `done` 时停掉流式光标）
  /// 需要一个阈值，而服务端是可配置的：生产
  /// `CHAT_TURN_REQUEST_TIMEOUT_SECONDS=600`，客户端若写 300 就会把长 turn
  /// 提前判成静止。故这里拉取**服务端生效值**，避免两侧常量漂移
  /// （详见 [TurnRuntime] 类文档）。
  ///
  /// ## 权限
  ///
  /// 与其它 `/api/*` 端点一致，只要求登录态（不要求管理员）——超时时长不是
  /// 机密，而要求管理员会让普通用户拿不到值、只能回落硬编码，等于没修。
  Future<TurnRuntime> turnRuntime() async {
    final res = await _http.get('/api/chat/turn-runtime');
    return TurnRuntime.fromJson(ChatHttp.asMap(res));
  }

  // ==================== 自动续跑排程 ====================

  /// `GET /api/chat/groups/:group_id/auto-schedules` —— 列出排程。
  ///
  /// ## ⚠️ 路径带 `/api` 前缀（与下面的停用端点不同）
  ///
  /// 两个端点注册在不同的路由组：
  ///
  /// | 端点 | 注册位置 | 实际路径 |
  /// |---|---|---|
  /// | 列出 | `ext_routes.go` 的 `registerScheduleRoutes(api.Group("/chat/groups"))` | `/api/chat/groups/…/auto-schedules`（**复数**） |
  /// | 停用 | `chat_ext.go` 的 `rg.POST("/groups/:group_id/auto-schedule/stop")`（`/chat` 组） | `/chat/groups/…/auto-schedule/stop`（**单数**） |
  ///
  /// 写错任一即 404。客户端已有同类先例（[turnRuntime] 也走 `/api`）。
  ///
  /// ## ⚠️ 必须传 `agent_id` 并本地按 group 过滤
  ///
  /// 服务端 handler（`admin.go` 的 `listByAgent`）**忽略路径里的 `:group_id`**，
  /// 只读 `c.Query("agent_id")`，SQL 是 `WHERE agent_id = ?`。不传 `agent_id`
  /// 会得到空集；传了则得到「该 agent 的全部排程」（可能跨多个 group）。
  /// 故调用方需再用 [ChatTurnSchedule.groupId] 本地过滤出当前 group——
  /// 那层过滤由 spb_domain 的用例做（本层只负责传输）。
  ///
  /// `agent_id` 取 `ChatGroup.activeSession.agentId`（`GET /chat/groups/:id`
  /// 已填）。
  Future<List<ChatTurnSchedule>> listAutoSchedules(
    String groupId, {
    String? agentId,
    int limit = 50,
  }) async {
    final res = await _http.get(
      '/api/chat/groups/$groupId/auto-schedules',
      query: {if (agentId != null) 'agent_id': agentId, 'limit': limit},
    );
    return unwrapItems(res, ChatTurnSchedule.fromJson);
  }

  /// `POST /chat/groups/:group_id/auto-schedule/stop` —— 撤销该 group 下所有
  /// 未触发的 goal_gate 续跑排程。
  ///
  /// ⚠️ 路径**不带** `/api` 前缀，且是**单数** `auto-schedule/stop`
  /// （与 [listAutoSchedules] 的复数 `auto-schedules` 不同）。
  ///
  /// 返回被撤销的条数（服务端 `{group_id, disabled_count}`）。服务端谓词是
  /// `enabled=1 AND run_count < max_runs AND dedupe_key LIKE 'goal_gate:%'`
  /// 且按 `policy_json.meta.group_id` 过滤，故**不会**误伤 retry / fastpath，
  /// 也**不会**碰别的 group。
  ///
  /// 调用方写完应**回读列表**（而非回读 group）——停用改变的是排程集合。
  Future<int> stopAutoSchedule(String groupId) async {
    final res = await _http.post('/chat/groups/$groupId/auto-schedule/stop');
    final map = ChatHttp.asMap(res);
    final raw = map['disabled_count'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw) ?? 0;
    return 0;
  }

  // ==================== 确认卡 ====================

  /// `GET /chat/confirmations` 的请求窗口上限。
  ///
  /// **请求用多少条，判定「满页 = 可能还有更多」就必须用多少条**：列表页把响应
  /// 拿去 [PendingConfirmationSummary.fromItems] 时传的就是这个符号
  /// （`apps/*/lib/router.dart`）。两处各写一个字面量 `50` 时，任何一处改动都会让
  /// 「至少 N 项」与「50+」静默变成谎话，且不会触发编译错误。
  ///
  /// 服务端没有 offset/cursor，但有 `total`（同过滤条件下的全部条数，见
  /// [listConfirmationsPage]）；仅在旧服务端不返回 `total` 时才需要拿这个窗口
  /// 上限去推断「至少」。
  static const int kConfirmationsRequestLimit = 50;

  /// `GET /chat/confirmations` —— 跨 group 的待确认列表。
  Future<List<Map<String, dynamic>>> listConfirmations({
    String? status,
    int limit = kConfirmationsRequestLimit,
  }) async {
    final res = await _http.get(
      '/chat/confirmations',
      query: {if (status != null) 'status': status, 'limit': limit},
    );
    return unwrapItems(res, (m) => m);
  }

  /// [listConfirmations] 的强类型版本（推荐调用方使用）。
  //
  // 不修改 [listConfirmations] 的签名（避免破坏既有测试），而是在外层做一层
  // `ChatConfirmation.fromJson` 转换。字段名漂移会在解析时得到 null 而非
  // 静默拿到错误值，调用方也能拿到编译期字段访问。
  Future<List<ChatConfirmation>> listConfirmationsTyped({
    String? status,
    int limit = kConfirmationsRequestLimit,
  }) async {
    final page = await listConfirmationsPage(status: status, limit: limit);
    return page.items;
  }

  /// [listConfirmationsTyped] + 服务端权威总数（`total`）。
  ///
  /// Go 侧 `global_confirmations.go` 在同一次请求里给出 `{"items": [...], "total": N}`，
  /// `total` 与 `items` 同一套过滤条件（status / 未过期 / 非归属反馈 / 本人）。
  /// 有它之后概览页 hero 可以写确定数字，而不是拿「满页」推测「至少 50 项」。
  /// 旧服务端不返回 `total` 时保持 `null`，调用方退回窗口推断。
  Future<ConfirmationsPage> listConfirmationsPage({
    String? status,
    int limit = kConfirmationsRequestLimit,
  }) async {
    final res = await _http.get(
      '/chat/confirmations',
      query: {if (status != null) 'status': status, 'limit': limit},
    );
    final map = ChatHttp.asMap(res);
    return ConfirmationsPage(
      items: unwrapItems(map, ChatConfirmation.fromJson),
      total: _parseOptionalCount(map['total']),
    );
  }

  /// 服务端计数字段（`total` / `disabled_count` 之类）：数字或数字字符串都接受，
  /// 缺失/不可解析返回 null（不编造 0）。
  static int? _parseOptionalCount(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }

  /// `GET /api/chat/groups/:group_id/confirmations` —— **按 group 过滤**的确认卡列表。
  ///
  /// ⚠️ **路径必须带 `/api` 前缀**（与 [resolveConfirmation] 同一族）。
  /// 该端点在 Go 侧挂在 `registerExtRoutes(apiv1, ...)` 里（`ext_routes.go:40`），
  /// 而 `apiv1 := r.Group("/api")`（`router.go:168`）——故完整路径是
  /// `/api/chat/groups/:group_id/confirmations`。
  ///
  /// 此前拼的是 `/chat/groups/:group_id/confirmations`（缺 `/api`）——该路径在
  /// 路由表里**不存在**（`/chat` 组下只有 `/chat/confirmations` 这个扁平列表，
  /// 见 [listConfirmations]），故调用必然 404。本方法此前无生产调用者，
  /// 缺陷因此长期潜伏（与 §6.14 的 `createTurn` 同一模式）。
  ///
  /// 注意 webapp 的 `listGroupConfirmations` 也拼这个路径且**同样缺 `/api`**
  /// （`group-chat.ts:1569`）——那是上游的既有缺陷，不在本仓库修复范围；
  /// 客户端按**服务端真实路由表**拼，不照抄 webapp 的 bug。
  Future<List<Map<String, dynamic>>> groupConfirmations(String groupId) async {
    final res = await _http.get('/api/chat/groups/$groupId/confirmations');
    return unwrapItems(res, (m) => m);
  }

  /// `POST /api/chat/groups/:group_id/confirmations/:confirmation_id/resolve`
  ///
  /// ## 路径必须带 group_id（issue #1：写错会静默 404）
  ///
  /// 真实路由表（在 `super_partyb/apps/go-api` 内枚举 `r.Routes()` 得到）：
  ///
  /// ```
  /// ROUTE  GET    /chat/confirmations
  /// ROUTE  GET    /api/chat/groups/:group_id/confirmations
  /// ROUTE  POST   /api/chat/groups/:group_id/confirmations/:confirmation_id/resolve
  /// ROUTE  POST   /api/chat/groups/:group_id/confirmations/:confirmation_id/confirm
  /// ROUTE  POST   /api/chat/groups/:group_id/confirmations/:confirmation_id/reject
  /// ```
  ///
  /// **`/chat/confirmations` 下只有 GET 列表**；三个写端点全在
  /// `/api/chat/groups/:gid/confirmations/` 下。挂载点：
  /// `ext_routes.go:39` 的 `registerConfirmRoutes(api.Group("/chat/groups/:group_id/confirmations"), db)`，
  /// 而 `api` 是 `router.go` 里的 `apiv1 := r.Group("/api")`。
  ///
  /// 历史教训：曾一度改成不带 group_id 的全局路径（依据是 webapp 的调用路径），
  /// 但**webapp 那条路径同样 404**。判断「哪个路径对」
  /// 不能靠读前端调用方（它可能与后端漂移），必须枚举真实路由表。
  ///
  /// ## 请求体键是 `action` 而非 `decision`
  ///
  /// 服务端 `misc.go:resolve` 绑定的结构体是 `{Action, Comment}`，用 `decision` 会
  /// 被 JSON 绑定忽略（不报错）→ `action` 取默认值 `"resolved"`。
  /// 因为 `resolved_action` 当前无下游消费者，这个错误**不会报错也不会崩溃**，
  /// 只是把用户选的动作静默丢掉。
  ///
  /// [confirmationId] 必须是**卡行 id**（`chat_confirmations.id`），不是事件 id
  /// ——见 `ConfirmationItem.confirmationId` 的说明。
  Future<void> resolveConfirmation(
    String groupId,
    String confirmationId, {
    required String action,
    String? comment,
  }) => _http.post(
    '/api/chat/groups/$groupId/confirmations/$confirmationId/resolve',
    body: {'action': action, if (comment != null) 'comment': comment},
  );

  // ==================== 归属反馈 ====================

  /// `POST /chat/feedback/:token/resolve`
  ///
  /// 用户在「这条消息归属对吗」卡片上点按钮时调用（可视化渠道直接解决，
  /// 不经消息通道）。与 IM 文本回执共用同一套消费逻辑。
  ///
  /// ## ⚠️ 请求体键是 `reply`（字符串），不是 `correct`（布尔）
  ///
  /// 服务端 `feedback_resolve.go` 的入参结构只有 `reply` / `index` / `group_id`：
  ///
  /// ```go
  /// type resolveFeedbackRequest struct {
  ///     Reply   string `json:"reply"`
  ///     Index   int    `json:"index"`
  ///     GroupID string `json:"group_id"`
  /// }
  /// ```
  ///
  /// 它把 `reply` 交给 `confirmtext.IsAffirmVerdict` / `IsDenyVerdict` 判定，
  /// 再合成回执文本 `反馈#<token>#正确` 交给统一的 `ParseFeedback`。
  ///
  /// **发 `{'correct': bool}` 会静默失败**：`ShouldBindJSON` 忽略未知字段，
  /// `Reply` 留空 → `composeFeedbackReply` 返回 `""` → `400 reply is required`。
  /// 这是 2026-10 的真实缺陷（与 §6.14 的 `createTurn` 发 `input` 而非
  /// `inputText` 同一类）：卡片点了没反应，而客户端把 400 吞成了 `debugPrint`。
  ///
  /// 文案用「准确 / 不准确」而不是「正确 / 错误」——两者都在服务端词表里，
  /// 但前者正是卡片上按钮的 label（`FeedbackRequestCard.defaultOptions`），
  /// 保持一致可减少「我点的是准确、发出去的是正确」这类疑问。
  Future<void> resolveFeedback(String token, {required bool correct}) =>
      _http.post(
        '/chat/feedback/$token/resolve',
        body: {'reply': correct ? '准确' : '不准确'},
      );
}
