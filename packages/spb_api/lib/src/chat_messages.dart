import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart' show unwrapItems;
import 'chat_http.dart';
import 'chat_results.dart';

class ChatMessageEndpoints {
  ChatMessageEndpoints(this._http);
  final ChatHttp _http;

  // ==================== 轮次 ====================

  /// `POST /chat/groups/:group_id/turns` —— 直接建 turn（不经消息流）。
  ///
  /// 常规对话请用 [sendMessage]（`/users/:uid/chat/messages`），它会跑完整
  /// 前置链（分类 → 路由 → 归属判定）。本方法用于「已知 group 且要绕过前置链」
  /// 的场景（如重试、脚本化操作）。
  ///
  /// ## ⚠️ 请求体字段与响应形状都与 [sendMessage] 不同
  ///
  /// 本端点绑定的是 Go 的 `CreateTurnRequest`（`internal/server/chat.go:476`）：
  ///
  /// ```go
  /// type CreateTurnRequest struct {
  ///     RequestID string `json:"requestId"`   // 注意是 camelCase，不是 request_id
  ///     UserID    string `json:"userId"`      // 已弃用，不参与鉴权
  ///     InputText string `json:"inputText"`   // ← 必填；发 `input` 会 400
  ///     Source    string `json:"source"`
  ///     Channel   string `json:"channel"`
  ///     Metadata  string `json:"metadata"`
  /// }
  /// ```
  ///
  /// 响应是 `CreateTurnResponse{status, groupId, turnId}`（camelCase，**平铺**），
  /// 不是 `ChatTurn`。历史上这里发的是 `{input, agent_id, request_id}` 并解析成
  /// `ChatTurn` —— 字段名与形状**双双不符**，实际调用必然 400
  /// （`InputText` 的 `binding:"required"` 失败）。本方法此前无生产调用者，
  /// 故这个缺陷没有暴露出来（见 #11 的「未接端点族」收口）。
  ///
  /// `agent_id` **不是**本端点的参数：`CreateTurnRequest` 没有该字段，
  /// 服务端按 group 的 active session 决定 agent。要指定 agent 请用
  /// [switchGroupAgent] 或 [sendMessage] 的 `agentId`。
  Future<CreateTurnResult> createTurn(
    String groupId, {
    required String input,
    String? requestId,
    String source = 'direct',
    String? channel,
    String? metadata,
  }) async {
    final res = await _http.post(
      '/chat/groups/$groupId/turns',
      body: {
        'inputText': input,
        if (requestId != null) 'requestId': requestId,
        'source': source,
        if (channel != null) 'channel': channel,
        if (metadata != null) 'metadata': metadata,
      },
    );
    return CreateTurnResult.fromJson(ChatHttp.asMap(res));
  }

  /// `GET /chat/groups/:group_id/turns`
  Future<List<ChatTurn>> listTurns(
    String groupId, {
    int limit = 50,
    int offset = 0,
  }) async {
    final res = await _http.get(
      '/chat/groups/$groupId/turns',
      query: {'limit': limit, 'offset': offset},
    );
    return unwrapItems(res, ChatTurn.fromJson);
  }

  /// `GET /chat/turns/:turn_id`
  Future<ChatTurn> getTurn(String turnId) async {
    final res = await _http.get('/chat/turns/$turnId');
    return ChatTurn.fromJson(ChatHttp.asMap(res));
  }

  /// `POST /chat/turns/:turn_id/cancel`
  Future<void> cancelTurn(String turnId) =>
      _http.post('/chat/turns/$turnId/cancel');

  // ==================== 用户消息流（含无归属入口）====================

  /// `POST /users/:user_id/chat/messages`
  ///
  /// ## 这是主要发消息入口
  ///
  /// 请求体字段（对齐 Go 侧 `sendChatToAgentRequest`）：
  /// - `input`：消息文本
  /// - `group_id`：**可省略**。省略时服务端走完整分类链判定归属，
  ///   这正是「无归属入口」（桌面端悬浮窗、MQ inbound）的语义。
  /// - `agent_id`：可省略，省略时由路由决定
  /// - `routing.mode`：`auto`（默认，允许路由）或 `manual`（强制用 group_id）
  /// - `request_id`：客户端幂等键，同值重复提交不新建 turn
  ///
  /// ⚠️ **桌面端悬浮输入窗必须不带 group_id**，与 MQ inbound 保持同一语义。
  /// 详见 super_partyb AGENTS.md「桌面端」章节。
  ///
  /// 返回：入队结果（含 turn_id 与最终判定的 group_id）。
  Future<SendMessageResult> sendMessage(
    String userId, {
    required String input,
    String? groupId,
    String? agentId,
    String routingMode = 'auto',
    String? requestId,
    Map<String, dynamic>? options,
    List<String> fileContext = const [],
  }) async {
    if (fileContext.isNotEmpty &&
        (groupId == null || groupId.isEmpty || fileContext.length > 10)) {
      throw ArgumentError('附件消息需要指定对话，且一次最多 10 个文件');
    }
    final res = await _http.post(
      '/users/$userId/chat/messages',
      body: {
        'input': input,
        if (groupId != null && groupId.isNotEmpty) 'group_id': groupId,
        if (agentId != null && agentId.isNotEmpty) 'agent_id': agentId,
        'routing': {'mode': routingMode},
        if (requestId != null) 'request_id': requestId,
        if (options != null) 'options': options,
        if (fileContext.isNotEmpty)
          'file_context': [
            for (final id in fileContext) {'file_id': id},
          ],
      },
    );
    return SendMessageResult.fromJson(ChatHttp.asMap(res));
  }

  /// `GET /users/:user_id/chat/messages/pending?group_id=&limit=`
  ///
  /// 查询尚未处理的**收件箱消息**，用于冷启动时恢复进行中的对话。
  ///
  /// ⚠️ 返回的是 `chat_inbox_messages` 行（见 Go 侧 `inboxToDict`），**不是**
  /// [ChatTurn]：字段名是 `input`（而非 `input_text`）、`agent_type`、`processed_at`。
  /// 路径名有迷惑性，但服务端实现就在 `internal/server/chat_inbox.go` 的 `pending`。
  ///
  /// 默认只返回 `pending`（服务端在无 `group_id` 时还会多取一批再按状态过滤），
  /// 故调用方拿到的都是 [ChatInboxMessage.isPending] 为 true 的条目。
  Future<List<ChatInboxMessage>> pendingMessages(
    String userId, {
    String? groupId,
    int limit = 20,
  }) async {
    final res = await _http.get(
      '/users/$userId/chat/messages/pending',
      query: {if (groupId != null) 'group_id': groupId, 'limit': limit},
    );
    return unwrapItems(res, ChatInboxMessage.fromJson);
  }

  /// `POST /users/:user_id/chat/messages/:message_id/undo`
  Future<void> undoMessage(String userId, String messageId) =>
      _http.post('/users/$userId/chat/messages/$messageId/undo');

  /// `POST /users/:user_id/chat/messages/flush`
  ///
  /// 把缓冲区中的 pending 收件箱消息立即合并成一个 turn（通常用于「输入完立刻
  /// 发送」）。
  ///
  /// ## 为什么返回 [FlushResult] 而不是 `void`
  ///
  /// 原签名是 `Future<void>`，那会**丢掉一个关键状态**：服务端在「有**多条**
  /// pending 且未指定 `conflict_strategy`」时返回 **HTTP 200** 加
  /// `{status: "confirmation_required", ...}`——**什么都没提交**，而是要求
  /// 调用方选一个冲突策略后重试。只看状态码会把它当成成功。
  ///
  /// 把返回类型从 `Future<void>` 放宽到 `Future<FlushResult>` 是**兼容性变更**：
  /// 忽略返回值的既有调用方式（`await api.flushMessages(...)`）完全不受影响，
  /// 而需要区分两种结果的调用方拿到了信息。
  ///
  /// ## 为什么只传 `group_id`
  ///
  /// 服务端还接受 `message_ids`（指定要 flush 哪几条）。本方法只做
  /// 「把当前 group 的 pending 全部立即提交」这一种用法，与 UI 的
  /// 「立即发送」按钮语义一致。需要指定 message_ids 或冲突策略时用
  /// [flushMessagesDetailed]。
  Future<FlushResult> flushMessages(String userId, {String? groupId}) async {
    final res = await _http.post(
      '/users/$userId/chat/messages/flush',
      body: {if (groupId != null) 'group_id': groupId},
    );
    return FlushResult.fromJson(ChatHttp.asMap(res));
  }

  /// 带完整参数的 flush（可指定 `message_ids` 与 `conflict_strategy`）。
  ///
  /// 用于「多条 pending 待确认」后用户选定策略的重试。见 [flushMessages] 的
  /// 说明。
  Future<FlushResult> flushMessagesDetailed(
    String userId, {
    String? groupId,
    List<String>? messageIds,
    String? conflictStrategy,
  }) async {
    final res = await _http.post(
      '/users/$userId/chat/messages/flush',
      body: {
        if (groupId != null) 'group_id': groupId,
        if (messageIds != null && messageIds.isNotEmpty)
          'message_ids': messageIds,
        if (conflictStrategy != null) 'conflict_strategy': conflictStrategy,
      },
    );
    return FlushResult.fromJson(ChatHttp.asMap(res));
  }
}
