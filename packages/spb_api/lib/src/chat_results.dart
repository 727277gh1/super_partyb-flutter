import 'package:spb_models/spb_models.dart';

/// `POST /users/:user_id/chat/routing-preview` 的响应。
///
/// ## ⚠️ 这不是「归属预览」（名字有迷惑性）
///
/// 端点叫 routing-preview，但**响应里没有 group_id**。它预览的是
/// **「这句话会用哪个 agent」**，且当前服务端只走兜底路径（embedding 级联已下线）。
/// 详见 `ChatApi.routingPreview` 的说明。
///
/// UI 展示时必须如实说明这一点：不能写成「将发送到某对话」——服务端没给那个
/// 信息，写成那样是编造。
class RoutingPreview {
  const RoutingPreview({
    required this.resolvedAgentId,
    required this.routeSource,
    this.focusTopic,
    this.candidates = const [],
    this.trace = const {},
    this.raw = const {},
  });

  /// 服务端解析出的 agent id。可能为空串（没有 active agent 时）。
  final String resolvedAgentId;

  /// 路由来源。当前**恒为** `"fallback"`（链 A 已下线）。
  final String? routeSource;

  /// 聚焦话题。级联下线后**恒为 null**（保留字段以便将来恢复）。
  final String? focusTopic;

  /// 候选 agent（当前是「前 5 个 active agent」，与输入语义无关）。
  final List<RoutingCandidate> candidates;

  /// 服务端 trace（上线回归比对的观测点）。
  final Map<String, dynamic> trace;

  /// 原始响应，保留未建模字段。
  final Map<String, dynamic> raw;

  /// 是否走了兜底路径（当前总是）。
  bool get isFallback => routeSource == 'fallback';

  /// 解析出的候选里能否找到 [resolvedAgentId] 对应的名字。
  ///
  /// 找不到时返回 null（服务端可能只给了 id，或候选被截断到 5 条之外）。
  String? get resolvedAgentName {
    for (final c in candidates) {
      if (c.agentId == resolvedAgentId) return c.name;
    }
    return null;
  }

  factory RoutingPreview.fromJson(Map<String, dynamic> json) => RoutingPreview(
    resolvedAgentId: (json['resolved_agent_id'] ?? '').toString(),
    routeSource: _nonEmptyStr(json['route_source']),
    focusTopic: _nonEmptyStr(json['focus_topic']),
    candidates: (json['candidates'] is List)
        ? (json['candidates'] as List<dynamic>)
              .whereType<Map<dynamic, dynamic>>()
              .map(
                (m) => RoutingCandidate.fromJson(Map<String, dynamic>.from(m)),
              )
              .toList(growable: false)
        : const <RoutingCandidate>[],
    trace: json['trace'] is Map
        ? Map<String, dynamic>.from(json['trace'] as Map<dynamic, dynamic>)
        : const <String, dynamic>{},
    raw: json,
  );

  @override
  String toString() =>
      'RoutingPreview(agent: $resolvedAgentId, source: $routeSource, '
      'candidates: ${candidates.length})';
}

/// 路由预览里的一个候选 agent。
class RoutingCandidate {
  const RoutingCandidate({
    required this.agentId,
    required this.name,
    this.description,
    this.groupName,
  });

  final String agentId;
  final String name;

  /// 可能为 null（服务端 `nullStr`）。
  final String? description;

  /// agent 所属分组名。服务端未取到时为 null。
  final String? groupName;

  factory RoutingCandidate.fromJson(Map<String, dynamic> json) =>
      RoutingCandidate(
        agentId: (json['agent_id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        description: _nonEmptyStr(json['description']),
        groupName: _nonEmptyStr(json['group_name']),
      );
}

/// `POST /users/:user_id/chat/messages/flush` 的响应。
///
/// ## 两种结果（服务端都用 **HTTP 200** 返回）
///
/// | status | 含义 | 客户端应做 |
/// |---|---|---|
/// | `confirmation_required` | 有多条 pending 且未指定策略，**什么都没提交** | 让用户选策略后重试 |
/// | 其它/空（提交成功） | 已合并成 turn | 刷新待处理栏 |
///
/// 故「HTTP 200」**不等于**「提交成功」——必须看 [status]。
class FlushResult {
  const FlushResult({
    required this.status,
    this.turnId,
    this.flushStrategy,
    this.consumedMessageIds = const [],
    this.reason,
    this.options = const [],
    this.preview = const {},
    this.raw = const {},
  });

  /// 服务端状态。空串 = 成功且服务端未给 status（成功分支只返回 turn_id 等）。
  final String status;

  /// 新建的 turn id（成功时有值）。
  final String? turnId;

  /// 实际使用的策略：`latest_only` / `merge_all` / `new_group`。
  final String? flushStrategy;

  /// 被合并进该 turn 的收件箱消息 id。
  final List<String> consumedMessageIds;

  /// 待确认时的原因（如 `multiple_pending_messages`）。
  final String? reason;

  /// 待确认时可选的策略列表。
  final List<String> options;

  /// 待确认时的预览（`latest_input` / `merged_input` / `group_id`）。
  final Map<String, dynamic> preview;

  final Map<String, dynamic> raw;

  /// 是否处于「需要用户选冲突策略」状态（未提交）。
  bool get needsConfirmation => status == 'confirmation_required';

  /// 是否已成功提交（合并出 turn）。
  ///
  /// 判据是 [turnId] 非空：待确认分支没有 turn_id，而成功分支一定有。
  bool get committed => !needsConfirmation && (turnId ?? '').isNotEmpty;

  factory FlushResult.fromJson(Map<String, dynamic> json) => FlushResult(
    status: (json['status'] ?? '').toString(),
    turnId: _nonEmptyStr(json['turn_id']),
    flushStrategy: _nonEmptyStr(json['flush_strategy']),
    consumedMessageIds: (json['consumed_message_ids'] is List)
        ? (json['consumed_message_ids'] as List)
              .map((e) => e.toString())
              .toList(growable: false)
        : const [],
    reason: _nonEmptyStr(json['reason']),
    options: (json['options'] is List)
        ? (json['options'] as List)
              .map((e) => e.toString())
              .toList(growable: false)
        : const [],
    preview: json['preview'] is Map
        ? Map<String, dynamic>.from(json['preview'] as Map)
        : const {},
    raw: json,
  );

  @override
  String toString() => needsConfirmation
      ? 'FlushResult(待确认冲突, options: $options)'
      : 'FlushResult(turn: $turnId, strategy: $flushStrategy) ';
}

/// 把 JSON 值转成「非空字符串或 null」。
///
/// 服务端用 `omitempty` 与 `nullStr` 两种方式表达「没有」，故空串与 null 都要
/// 归一成 null——否则调用方得同时判两种，很容易漏一种。
String? _nonEmptyStr(Object? v) {
  if (v == null) return null;
  final s = v.toString();
  return s.isEmpty ? null : s;
}

/// `POST /chat/groups/:group_id/turns` 的响应（Go 侧 `CreateTurnResponse`）。
///
/// ## 为什么不用 `ChatTurn`
///
/// 该端点返回的是 `{status, groupId, turnId}`（camelCase，**平铺**），
/// 而 `ChatTurn` 需要 `id`/`group_id`/`user_id`/`input_text`/`created_at` 等
/// snake_case 字段。用 `ChatTurn.fromJson` 解析它只会得到一堆空串（不报错），
/// 调用方拿到的是个「看似存在实则全空」的对象——比直接 400 更难排查。
///
/// 需要完整 turn 时再调 `ChatApi.getTurn`。
class CreateTurnResult {
  const CreateTurnResult({
    required this.turnId,
    required this.groupId,
    required this.status,
  });

  final String turnId;
  final String groupId;

  /// 固定为 `queued`（服务端 `c.JSON(201, ...{Status: "queued"})`）。
  final String status;

  factory CreateTurnResult.fromJson(Map<String, dynamic> json) =>
      CreateTurnResult(
        // 兼容 snake_case：服务端用 camelCase，但历史/网关改写可能出现下划线。
        turnId: (json['turnId'] ?? json['turn_id'] ?? '').toString(),
        groupId: (json['groupId'] ?? json['group_id'] ?? '').toString(),
        status: (json['status'] ?? 'queued').toString(),
      );
}

/// `POST /users/:user_id/chat/messages` 的响应（Go 侧 `SendMessageResponse`）。
///
/// 服务端可能返回**新建 turn** 或**命中已有 turn**（同 request_id 幂等命中），
/// 后者通过 [deduped] 标识；还可能**什么都没建**（[deferred]，见下）。
///
/// ## 第三种终态：`deferred`（super_partyb#168 / 本仓库 #113）
///
/// 群正忙时服务端不建 turn，把输入缓冲进 `chat_inbox_messages(pending)`，
/// 返回 **HTTP 202**：
///
/// ```json
/// {"turn_id":"","group_id":"…","status":"deferred","deferred":true,
///  "inbox_message_id":"…","agent_id":"…"}
/// ```
///
/// `turn_id` 是空串**且这是确定语义**（没有 turn 可等），不是超时或降级。
/// 续跑时服务端会为这条输入新建一轮，那个 turn 的 `user_message` 事件 payload
/// 里带**同一个** `inbox_message_id`——这是客户端把「排队中的气泡」与「真正
/// 开跑的那一轮」对上号的唯一可靠凭据（见 `ChatStreamController` 的
/// `_absorbDeferredEcho`）。
class SendMessageResult {
  const SendMessageResult({
    required this.turnId,
    required this.groupId,
    required this.status,
    this.requestId,
    this.deduped = false,
    this.deferred = false,
    this.inboxMessageId,
    this.raw = const {},
  });

  final String turnId;

  /// 最终判定的归属 group。**无归属入口提交时这里是服务端的分类结果**，
  /// 桌面端悬浮窗据此导航到对应对话。
  final String groupId;

  final String status;
  final String? requestId;

  /// 是否命中了已有 turn（幂等去重）。
  final bool deduped;

  /// 输入被缓冲进 inbox，**没有建 turn**（群正忙，见类文档）。
  ///
  /// 判据是服务端显式的 `deferred: true` 或 `status == "deferred"`——不看
  /// 「`turn_id` 是否为空」：`feedback_recorded` 同样是空 turnId 但语义完全
  /// 不同（那是控制指令已被消费，不会有后续轮次）。
  final bool deferred;

  /// 被缓冲的那条 inbox 消息 ID（仅 [deferred] 时有值）。
  ///
  /// 续跑出的 `user_message` 事件 payload 里带同一个值，用于把乐观回显
  /// 「吸收」进真正的那一轮，而不是在时间线上再冒一个气泡。
  final String? inboxMessageId;

  final Map<String, dynamic> raw;

  factory SendMessageResult.fromJson(Map<String, dynamic> json) {
    // 服务端可能把 turn 放在 `turn` 子对象里，也可能平铺在顶层。
    final turn = json['turn'] is Map
        ? Map<String, dynamic>.from(json['turn'] as Map)
        : json;
    return SendMessageResult(
      turnId: (turn['id'] ?? turn['turn_id'] ?? json['turn_id'] ?? '')
          .toString(),
      groupId: (turn['group_id'] ?? json['group_id'] ?? '').toString(),
      status: (turn['status'] ?? json['status'] ?? 'queued').toString(),
      requestId: (json['request_id'] ?? turn['request_id']) as String?,
      deduped: json['deduped'] == true || json['deduplicated'] == true,
      deferred:
          json['deferred'] == true ||
          (turn['status'] ?? json['status']) == 'deferred',
      inboxMessageId: _nonEmptyStr(
        json['inbox_message_id'] ?? json['inboxMessageId'],
      ),
      raw: json,
    );
  }
}

/// `POST /me/quick-capture` 的响应（Go 侧 `quickCaptureResponse`）。
///
/// ## 两种终态语义（`status`）
///
/// | status | 含义 | 桌面壳应做 |
/// |---|---|---|
/// | `queued` | 已建 turn 入队 | 导航到 [groupId] 并等回答 |
/// | `feedback_recorded` | 命中归属反馈元指令，**不建 turn** | 不导航、不等回答 |
///
/// 服务端用 String 而非 bool 表达状态，以便新增状态时不必改响应形状；
/// 故这里也用 String + 语义化 getter，而非 enum。
///
/// 注意 [feedbackRecorded] 时 [turnId] 为空串（服务端不填该字段）。
class QuickCaptureResult {
  const QuickCaptureResult({
    required this.turnId,
    required this.groupId,
    required this.status,
    this.createdGroup = false,
    this.matchedTitle,
    this.routeSource,
    this.raw = const {},
  });

  /// 新建的 turn ID。`feedback_recorded` 时为空串。
  final String turnId;

  /// 服务端判定的归属 group。
  ///
  /// **这是本端点的核心产出**：调用方没给 group_id，归属由分类链判定。
  final String groupId;

  /// `queued` / `feedback_recorded`。见类文档的语义表。
  final String status;

  /// 是否为本轮**新建**了 group（而非落到既有对话）。
  final bool createdGroup;

  /// 匹配到的 group 标题（服务端 `omitempty`，可能缺失）。
  final String? matchedTitle;

  /// 归属判定来源（如 `fastpath` / `llm`），供诊断与埋点。
  final String? routeSource;

  /// 原始响应，保留未建模字段以备调试。
  final Map<String, dynamic> raw;

  /// 是否为终态：不建 turn，调用方**不应导航、不应等待回答**。
  ///
  /// 判定依据是 `status == 'feedback_recorded'`。刻意用显式比较而非
  /// `status != 'queued'`：服务端未来新增状态时，未知状态不应被误当成终态
  /// （那会让一条真正入队的消息被静默丢弃）。
  bool get isFeedbackRecorded => status == 'feedback_recorded';

  /// 是否成功入队（有 turn 可等）。
  bool get isQueued => status == 'queued';

  /// 是否应当导航到 [groupId]。
  ///
  /// 与 [isQueued] 同义，但命名从「UI 该做什么」的角度表达，避免调用方
  /// 直接比较字符串。
  bool get shouldNavigate => isQueued && groupId.isNotEmpty;

  factory QuickCaptureResult.fromJson(Map<String, dynamic> json) =>
      QuickCaptureResult(
        turnId: (json['turn_id'] ?? json['turnId'] ?? '').toString(),
        groupId: (json['group_id'] ?? json['groupId'] ?? '').toString(),
        status: (json['status'] ?? '').toString(),
        createdGroup: json['created_group'] == true,
        matchedTitle: json['matched_title'] as String?,
        routeSource: json['route_source'] as String?,
        raw: json,
      );

  @override
  String toString() =>
      'QuickCaptureResult(status=$status, group=$groupId, turn=$turnId'
      '${createdGroup ? ', createdGroup' : ''})';
}

/// 当前登录用户（`GET /api/auth/me`，Go 侧 `authHandlers.me`）。
///
/// ## 用途：提供 `userId`
///
/// `ChatApi` 的 `/users/:user_id/chat/*` 系列都需要 userId，而客户端不解析 JWT、
/// 不申请 API Key（身份由网关 OIDC 注入）。本模型是拿到 userId 的唯一途径。
///
/// 服务端返回 snake_case 的 `id`/`email`/`name`/`role`/`roles`/`permissions`/`status`。
/// 其中 `roles` 是数组（`useIsAdmin()` 依赖 `roles.includes('admin')`），
/// 而 `role` 是单个字符串——两者并存是既有事实，不要试图合并。
class CurrentUser {
  const CurrentUser({
    required this.id,
    required this.email,
    required this.name,
    this.role,
    this.roles = const [],
    this.permissions = const [],
    this.status,
    this.raw = const {},
  });

  final String id;
  final String email;
  final String name;

  /// 单个角色字符串（服务端 `users.role` 列）。
  final String? role;

  /// 角色数组。服务端保证非 null（空角色时返回 `[]`），UI 用它判管理员。
  final List<String> roles;

  /// 权限列表。当前服务端恒返回 `[]`（预留）。
  final List<String> permissions;

  final String? status;

  final Map<String, dynamic> raw;

  /// 是否为管理员。对齐 webapp 的 `useIsAdmin()`。
  bool get isAdmin => roles.contains('admin') || role == 'admin';

  bool get hasId => id.isNotEmpty;

  /// 是否自设了昵称（`users.name` 非空）。
  ///
  /// ## `name` 已经是**回退后的结果**，不需要客户端再拼回退链
  ///
  /// 服务端 `GET /api/auth/me` 已按 `user.display_name` 偏好 → `users.name` →
  /// `email` 解析好昵称（见 Go `auth_me_test.go` 的
  /// `TestAuthMeFallsBackToUserName` / `TestAuthMePrefersDisplayPrefs`），
  /// 故客户端**不要**自己再拿 `preferences.displayName` 拼一遍回退链——那会与
  /// 服务端结果不一致（例如偏好被另一台设备清空时）。
  ///
  /// 本 getter 只用于判断「是否已有一个可展示的名称」。
  bool get hasName => name.isNotEmpty;

  /// 展示用名称（昵称 → 邮箱）；两者都空时返回空串，由调用方给占位文案。
  String get displayNameFallback => name.isNotEmpty ? name : email;

  /// 头像地址（服务端 `/api/auth/me` 的 `avatar_url`）。
  ///
  /// 服务端已把 `user.avatar_url` 偏好合并进来；**空串 = 未设置**，渲染侧应回落
  /// 内置图标（服务端下发前不做 URL 校验，故渲染前需自行 sanitize）。
  ///
  /// 从 [raw] 取：本类未把它提成构造参数（后加字段，硬加会破坏既有调用方），
  /// 而 `raw` 保留了完整响应。
  String get avatarUrl => (raw['avatar_url'] ?? '').toString();

  factory CurrentUser.fromJson(Map<String, dynamic> json) => CurrentUser(
    id: (json['id'] ?? '').toString(),
    email: (json['email'] ?? '').toString(),
    name: (json['name'] ?? '').toString(),
    role: json['role'] as String?,
    roles: _stringList(json['roles']),
    permissions: _stringList(json['permissions']),
    status: json['status'] as String?,
    raw: json,
  );

  static List<String> _stringList(Object? v) {
    if (v is! List) return const [];
    return v.map((e) => e.toString()).where((s) => s.isNotEmpty).toList();
  }

  @override
  String toString() => 'CurrentUser($id, roles=$roles)';
}

/// `POST /me/quick-capture/attachments` 的响应。
///
/// 只保留客户端真正要用的字段：`file_id` 要回填进
/// `ChatApi.enqueueQuickCapture` 的 `attachments`，其余供 UI 展示进度/预览。
class QuickCaptureUpload {
  const QuickCaptureUpload({
    required this.fileId,
    this.fileName,
    this.size = 0,
    this.mimeType,
  });

  /// 服务端在 UFS 侧生成的文件 ID。
  ///
  /// ## 为什么是 file_id 而不是文件名
  ///
  /// 附件字节现在直传 UFS（不再先落 mq-server），服务端用 UFS 返回的 ID
  /// 作为句柄。客户端必须原样回传——它不是「文件名」，不能自行拼装或改名。
  ///
  /// 消费侧会带着服务级凭证用它去 UFS 取字节；若允许客户端指定 URL，
  /// 就成了一个 SSRF 面（可指向任意内网地址）。
  final String fileId;

  /// 服务端回显的文件名（仅用于 UI 展示，**不**用于投递）。
  ///
  /// 可为空：该值只作展示，缺失不影响链路。
  final String? fileName;

  /// 字节数。
  final int size;

  /// 服务端回显的 MIME 类型（可能为空）。
  final String? mimeType;

  factory QuickCaptureUpload.fromJson(Map<String, dynamic> json) =>
      QuickCaptureUpload(
        fileId: (json['file_id'] ?? '').toString(),
        fileName: json['file_name'] as String?,
        size: (json['size'] as num?)?.toInt() ?? 0,
        mimeType: json['mime_type'] as String?,
      );

  /// 上传是否拿到了可用的 file_id。
  ///
  /// 为 false 时不应把它放进 enqueue 的 attachments——服务端会 400
  /// （附件 file_id 不能为空/不合法）。
  bool get isValid => fileId.isNotEmpty;

  @override
  String toString() => 'QuickCaptureUpload($fileId, $size bytes)';
}

/// `POST /chat/groups/:group_id/workspace-sync/ufs-upload` 的响应。
///
/// ## 服务端形状（`workspace_sync.go` 的 `ufsUpload` 尾部）
///
/// ```json
/// {
///   "group_id": "...",
///   "relative_path": "reports/x.md",
///   "file": {"id": "...", "name": "...", "path": "...", "size": 12,
///            "mime_type": "...", "is_directory": false, "updated_at": "..."},
///   "absolute_path": "/opt/<app>/.../workspace/groups/.../reports/x.md",
///   "size_bytes": 12,
///   "sync_status": "local_synced",
///   "needs_local_sync": false
/// }
/// ```
///
/// ## ⚠️ 没有 `etag`（这是本模型刻意不提供 etag 的原因）
///
/// `fileEntryToMap` 不回 etag（`workspace_sync.go:711`）。调用方**不能**用本响应
/// 去 `markSynced`——那样会把一个空的 etag 写进状态，下轮预检时本地记录 etag
/// 为 null，于是每次都被判成 `conflict`。收口只能靠下一轮同步重新下载。
class WorkspaceFileUpload {
  const WorkspaceFileUpload({
    required this.groupId,
    required this.relativePath,
    this.fileId,
    this.fileName,
    this.filePath,
    this.fileSize = 0,
    this.fileMimeType,
    this.absolutePath,
    this.etag,
    this.sizeBytes = 0,
    this.syncStatus,
    this.raw = const {},
  });

  /// 服务端回显的 group（应等于请求里的 groupId）。
  final String groupId;

  /// 服务端**归一化后**的组内相对路径。
  ///
  /// 值得与请求值对比：服务端会走 `normalizeWorkspaceRelativePath`（去前导
  /// 斜杠、折叠 `./` 等），若请求值非法它会**回退到用文件名**（见
  /// `ufsUpload` 的 err 分支）——那时 [relativePath] 与请求值不同，文件其实
  /// 落到了别处。回传编排应据此发现「我传的路径没被采纳」。
  final String relativePath;

  /// UFS 侧文件 id。
  final String? fileId;

  final String? fileName;

  /// UFS materialized path（如 `workspace/groups/{gid}/reports/x.md`）。
  final String? filePath;

  /// UFS 侧文件大小（响应 `file.size`）。
  final int fileSize;

  final String? fileMimeType;

  /// UFS 内容指纹（`W/"<file_id>:<updated_at_unix_nano>"`）。
  ///
  /// 回传用例（DeliverableUploadUseCase）上传成功后把它写进同步状态
  /// （SyncState.markSynced），下次回传的预检（precheckUpload）才能正确判定
  /// 「远端没被写过 → clean」，否则每次重传都会误判成冲突。旧版服务端
  /// （2026-11-07 之前的 ufs-upload 响应）不回 etag，此时为 null——预检
  /// 退回「缺 etag 归入冲突」的保守语义（多一次物化，不丢数据）。
  final String? etag;

  /// 服务端本地 workspace 里的绝对路径（诊断用，客户端一般不用）。
  final String? absolutePath;

  /// 本次写入的字节数（响应 `size_bytes`）。
  final int sizeBytes;

  /// 服务端同步状态，正常为 `local_synced`。
  final String? syncStatus;

  /// 原始响应，保留未建模字段以备调试。
  final Map<String, dynamic> raw;

  /// 服务端是否确认已同步到本地 workspace。
  ///
  /// 只认 `local_synced`：若服务端将来新增中间状态（如 `pending`），
  /// 调用方不应把它当成完成——「已回传」的语义必须由服务端明确确认。
  bool get isLocalSynced => syncStatus == 'local_synced';

  factory WorkspaceFileUpload.fromJson(Map<String, dynamic> json) {
    final file = json['file'] is Map
        ? Map<String, dynamic>.from(json['file'] as Map)
        : const <String, dynamic>{};
    return WorkspaceFileUpload(
      groupId: (json['group_id'] ?? '').toString(),
      relativePath: (json['relative_path'] ?? '').toString(),
      fileId: file['id']?.toString(),
      fileName: file['name']?.toString(),
      filePath: file['path']?.toString(),
      fileSize: (file['size'] as num?)?.toInt() ?? 0,
      fileMimeType: file['mime_type']?.toString(),
      etag: file['etag']?.toString(),
      absolutePath: json['absolute_path']?.toString(),
      sizeBytes: (json['size_bytes'] as num?)?.toInt() ?? 0,
      syncStatus: json['sync_status']?.toString(),
      raw: json,
    );
  }

  @override
  String toString() =>
      'WorkspaceFileUpload($relativePath, $sizeBytes bytes, '
      'status=$syncStatus)';
}

/// `GET /chat/confirmations` 的一页结果：条目 + 服务端权威总数。
///
/// [total] 与 [items] 来自同一次请求、同一套过滤条件（status / 未过期 /
/// 非归属反馈 / 本人），因此 `total > items.length` 就确定「还有没返回的」。
/// 旧服务端不返回 `total` 时为 null——调用方只能退回「满页 = 可能还有更多」。
class ConfirmationsPage {
  const ConfirmationsPage({required this.items, this.total});

  final List<ChatConfirmation> items;
  final int? total;

  @override
  String toString() => 'ConfirmationsPage(${items.length} items, total=$total)';
}
