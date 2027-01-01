import 'package:spb_models/spb_models.dart';

import 'chat_http.dart';
import 'chat_results.dart';

class ChatUploadEndpoints {
  ChatUploadEndpoints(this._http);
  final ChatHttp _http;

  // ==================== 桌面悬浮输入窗（无归属入口）====================

  /// `POST /me/quick-capture` —— 桌面端悬浮输入窗的提交端点。
  ///
  /// ## 为什么走 `/me/*` 而不是 `/users/:uid/chat/messages`
  ///
  /// 悬浮窗是一个 480×86 的单行输入框，**没有对话上下文**：用户按 Alt+Space 打字
  /// 回车时，屏幕上没有「当前对话」可言。服务端为此提供专设端点，语义是「把一句话
  /// 交给平台，由平台决定它属于哪个对话」——与 MQ inbound 同一条分类链。
  ///
  /// 路径挂 `/me/*` 的原因：桌面壳**不知道也不应知道**自己的 user_id，身份由服务端
  /// 从网关注入的 session 解析。若做成 `/users/:id/*`，壳就得先拿 id 再发第二条请求，
  /// 且拿到 id 后还能改它（徒增一个越权面）。
  ///
  /// ## 请求体只有 `input`（安全设计，不是偷懒）
  ///
  /// 服务端**刻意不接受** `group_id` / `agent_id` / `user_id`：本端点的整个意义就是
  /// 「调用方不指定归属」，开放这三个字段等于让调用方绕过分类链、把消息塞进任意
  /// 对话（越权写入他人 group 的入口）。故本方法**不提供**这些参数。
  ///
  /// ## 返回值：`group_id` 是本端点的产出
  ///
  /// 同步返回 [QuickCaptureResult.groupId] 是关键——桌面壳据此把主窗口导航到该对话。
  /// 但要注意 [QuickCaptureResult.isFeedbackRecorded] 是**终态**（不建 turn），
  /// 此时不应导航、不应等回答。
  Future<QuickCaptureResult> quickCapture({required String input}) async {
    final res = await _http.post('/me/quick-capture', body: {'input': input});
    return QuickCaptureResult.fromJson(ChatHttp.asMap(res));
  }

  /// `POST /me/quick-capture/attachments` —— 上传附件到通用入站暂存区。
  ///
  /// ## 为什么先上传再投递（两个请求）
  ///
  /// 入队接口只接受**元数据**（download_url），字节必须先落盘。这不是设计缺陷：
  /// 附件可达 50 MiB，塞进消息体会让它被 json.Marshal 写进 mq-server 的 WAL，
  /// 且 at-least-once 下每次重投都重复传输同一份字节。
  ///
  /// ## 为什么只传字节，不传 URL
  ///
  /// 服务端（PartyB）会带着自己的服务级凭证去访问它。若由客户端指定 URL，
  /// 就出现了一个 SSRF 面（可指向任意内网地址）。故本方法只传字节，
  /// 由服务端上传 UFS 并返回 file_id。
  ///
  /// 返回 [QuickCaptureUpload]，其中 [QuickCaptureUpload.fileId] 要填进
  /// [enqueueQuickCapture] 的 `attachments`。
  ///
  /// ## 为什么同时接受 [path] 与 [bytes]（而不是只留一个）
  ///
  /// 两个来源的物理限制不同：
  ///
  ///   - 拖拽/文件选择给到的是**磁盘上的路径**（[path]）。走这条路时用
  ///     [MultipartFile.fromFile]，Dio 从磁盘流式读取——50 MiB 的文件不会在
  ///     内存里出现第二份副本。
  ///   - 剪贴板粘贴给到的是**内存里的字节**（[bytes]），根本没有路径可传。
  ///
  /// 两者都接受后，调用方无需为「粘贴的图」先写一个临时文件。
  ///
  /// ## 为什么优先用 [path]
  ///
  /// [bytes] 那条路要把整个文件先读进内存（调用方读 + 本层 multipart 缓冲），
  /// 而桌面端最常见的附件来源恰好是有路径的文件。故有路径时必须走路径。
  Future<QuickCaptureUpload> uploadQuickCaptureAttachment({
    List<int>? bytes,
    String? path,
    required String filename,
    String? contentType,
  }) async {
    // Why 用运行时抛错而不是 assert：assert 只在 debug 构建里生效，release
    // 下会被完全剔除。若调用方两个都没传，bytes! 会抛一个空指针错误——错误
    // 信息指向 bytes 而不是「你没传参数」，排障成本高。
    if ((bytes == null) == (path == null)) {
      throw ArgumentError(
        'uploadQuickCaptureAttachment 必须且只能给 bytes 或 path 之一',
      );
    }
    final data = await _http.upload(
      '/me/quick-capture/attachments',
      filename: filename,
      contentType: contentType,
      bytes: bytes,
      path: path,
    );
    return QuickCaptureUpload.fromJson(data);
  }

  /// `POST /me/quick-capture/enqueue` —— 把（可带附件的）消息投进 mq-server 队列。
  ///
  /// ## 与 [quickCapture] 的差别
  ///
  /// 语义相同（无归属入口），差别有二：
  ///
  /// | | `/me/quick-capture` | `/me/quick-capture/enqueue` |
  /// |---|---|---|
  /// | 链路 | 直接走 chatpipeline | 投进 mq-server 队列，由 worker 消费 |
  /// | 附件 | ❌ | ✅ |
  /// | 返回 | `group_id`（可导航） | 仅 202 受理 |
  ///
  /// ## 为什么不返回 group_id（调用方不能据此导航）
  ///
  /// 归属判定发生在 worker 侧，是**异步**的。本端点只保证「投递已受理」。
  /// 需要立即导航的场景应用 [quickCapture]（但它不支持附件）。
  ///
  /// 客户端观察结果的方式是订阅 SSE（与其它异步 turn 一致）。
  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) async {
    await _http.post(
      '/me/quick-capture/enqueue',
      body: {
        'input': input,
        if (attachments.isNotEmpty) 'attachments': attachments,
        if (enableGroupTts) 'enable_group_tts': true,
        if (clientRequestId != null) 'client_request_id': clientRequestId,
      },
    );
  }

  // ==================== 交付物回传（workspace-sync）====================

  /// `POST /chat/groups/:group_id/workspace-sync/ufs-upload` —— 回传本地改动。
  ///
  /// 服务端一次完成两件事（`workspace_sync.go` 的 `ufsUpload`）：
  /// UFS overwrite（新版本入 `file_versions`）+ 写 workspace 挂载目录
  /// （`sync_status=local_synced`），agent 在下一个 turn 就能读到新内容。
  ///
  /// ## 端点前缀必须带 `/chat`
  ///
  /// 注册链：`router.go` 的 `chatRG := r.Group("/chat")` → `chat_ext.go`
  /// 挂 `workspace-sync`。漏掉 `/chat` 会 **404**（不在任何路由树里）。
  ///
  /// ## [relativePath] 是**组内**相对路径
  ///
  /// 服务端自己拼 `workspace/groups/{groupId}/`。若把同步目录里的
  /// `{gid}/` 前缀也传上去，文件会落到 `workspace/groups/{gid}/{gid}/...`
  /// ——不报错，但位置不对，且下轮同步会在两个位置各出现一份。调用方
  /// （回传编排）负责用 `uploadTargetFor` 剥前缀。
  ///
  /// ## 为什么同时接受 [path] 与 [bytes]（同 [uploadQuickCaptureAttachment]）
  ///
  /// 拖拽/文件选择来的文件有磁盘路径，`MultipartFile.fromFile` 流式读取；
  /// 内存里的字节（如从 `LocalFileReader.readBytes` 读到的）没有路径可传。
  /// 有路径时必须优先走路径，避免大文件在内存里多一份副本。
  ///
  /// ## 体积上限不做客户端预判
  ///
  /// 服务端按 `WorkbenchWorkspaceUploadMaxBytes` 拒收（默认 50 MiB，可配），
  /// 超限返回 **413**。客户端拿不到服务端实际生效值，故不复制这个上限，
  /// 而是接住 413 改走 quick-capture 附件链兑底（见
  /// `docs/deliverable-upload-and-conflict.md` §2.1③）。
  ///
  /// ## 响应不含 etag，不能 markSynced
  ///
  /// `fileEntryToMap` 不回 etag，客户端无法据此把文件标记为「已同步」。
  /// 收口靠下一轮同步：远端 etag 已变 → 重新下载刚上传的内容 → 脏状态
  /// 自然清除。因此 UI 只能说「已回传」，不能说「已同步」。
  Future<WorkspaceFileUpload> uploadWorkspaceFile({
    required String groupId,
    required String relativePath,
    List<int>? bytes,
    String? path,
    required String filename,
    String? contentType,
  }) async {
    // 同 [uploadQuickCaptureAttachment]：运行时校验而非 assert（release 下
    // assert 被剔除，两个都没传时会变成难定位的空指针）。
    if ((bytes == null) == (path == null)) {
      throw ArgumentError('uploadWorkspaceFile 必须且只能给 bytes 或 path 之一');
    }
    final data = await _http.upload(
      '/chat/groups/$groupId/workspace-sync/ufs-upload',
      filename: filename,
      contentType: contentType,
      bytes: bytes,
      path: path,
      relativePath: relativePath,
    );
    return WorkspaceFileUpload.fromJson(data);
  }

  /// `GET /chat/groups/:group_id/workspace-sync/reviews` —— 待确认的同步项。
  ///
  /// 这是 **groupsync worker 的挂起队列**，与 `confirmation_required` 确认卡
  /// 完全无关（后者走 `chat_confirmations` + SSE，见 [resolveConfirmation]）。
  ///
  /// ## 什么时候会有待确认项
  ///
  /// worker 在派发上传前会按目录/文件统计，命中任一上限就**不派发**并把集合
  /// 挂起（`control.go` 的 `evaluateHoldsLocked`）：
  ///
  /// | reason | 触发条件 | 服务端默认阈值 |
  /// |---|---|---|
  /// | `file_too_large` | 单文件体积 | `GROUPSYNC_MAX_FILE_SIZE_BYTES`（10 MiB） |
  /// | `too_many_files` | 单目录待传数 | `GROUPSYNC_MAX_BATCH_FILES`（500） |
  /// | `file_burst` | 窗口内新增数 | `GROUPSYNC_MAX_BURST_FILES`（200） |
  /// | `batch_too_large` | 单目录累计字节 | `GROUPSYNC_MAX_BATCH_BYTES`（100 MiB） |
  ///
  /// 阈值可由部署覆盖，故客户端**不复制**这些数字（也不据此预判）——
  /// 只在拿到 reviews 后如实展示原因。
  ///
  /// ## 为什么用户必须看到它
  ///
  /// 挂起期间这些文件**不会进 UFS**，于是下行同步也永远拉不到：
  /// 用户的症状是「我让 agent 生成的报告没出现在交付物里」，而界面上
  /// 没有任何解释。不接这个端点就等于让文件静默卡死。
  ///
  /// ## `enabled: false` 不是错误
  ///
  /// worker 未启用 / 尚未就绪时端点恒 200 + 空 items + `enabled: false`
  /// （`workspace_sync_reviews.go` 的 `listSyncReviews`）。这与「已启用但没有
  /// 待确认项」必须区分，故返回整页而不是裸列表。
  ///
  /// ## 没有任何 SSE 事件
  ///
  /// 服务端不为挂起/解除 emit 事件（webapp 同样靠轮询，见
  /// `WorkspaceSyncReviews.tsx` 的 `refreshInterval: 15000`）。客户端只能定时
  /// 查询，见 `spb_domain` 的 `collectWorkspaceSyncReviews`。
  Future<WorkspaceSyncReviewsPage> listWorkspaceSyncReviews(
    String groupId,
  ) async {
    final res = await _http.get(
      '/chat/groups/${Uri.encodeComponent(groupId)}/workspace-sync/reviews',
    );
    final map = ChatHttp.asMap(res);
    // 响应恒为对象（`{enabled, items}`）；形状漂移时 ChatHttp.asMap 会抛 ParseError，
    // 不让它退化成「没有待确认项」——后者会让用户以为文件没被挂起。
    return WorkspaceSyncReviewsPage.fromJson(map, groupId: groupId);
  }

  /// `POST /chat/groups/:group_id/workspace-sync/reviews/resolve`
  ///
  /// ## 必须带 [revision]（乐观锁）
  ///
  /// `revision` 是这批文件快照的 hash。若用户查看期间文件集合变了（agent 又
  /// 写出了新文件），服务端返回 **409**（`ErrReviewChanged`）——调用方应据此
  /// **刷新列表**让用户按新集合重新决定，不能重试旧列表（服务端的语义是
  /// 「只批准当时那一份快照」，重试只会一直 409）。
  ///
  /// ## 其他错误码
  ///
  /// - **400**：`action` 不是 `sync`/`ignore`，或缺少 `id`/`revision`；
  /// - **409**：见上（集合已变）；
  /// - **503**：文件同步未启用 / worker 未就绪 —— 不是暂时性网络故障，
  ///   重试无用，应如实报给用户。
  ///
  /// ## `ignore` 的语义是「写进基线」，不是「删掉」
  ///
  /// 服务端把这些文件记入 baseline，之后即使内容再变也要等下一条**新**改动
  /// 才重新进入候选（`ResolveReview` 的注释：「仅批准/忽略当前快照，不对后来
  /// 新增的文件永久放行」）。UI 文案不能说成「已删除」。
  Future<void> resolveWorkspaceSyncReview({
    required String groupId,
    required String reviewId,
    required String revision,
    required WorkspaceSyncReviewAction action,
  }) async {
    await _http.post(
      '/chat/groups/${Uri.encodeComponent(groupId)}/workspace-sync/reviews/resolve',
      body: {'id': reviewId, 'revision': revision, 'action': action.wire},
    );
  }
}
