import 'package:uuid/uuid.dart';

/// 一次投递事务的受理状态。
///
/// `delivered` 布尔只能表达「已受理 / 未投递」，但网络超时与 502 的真实语义是
/// **不知道服务端是否已入队**。把它当成「未投递」会让页面用新请求键重发，
/// 而服务端可能已经消费了第一次请求——重复建 turn。
enum SubmissionAcceptance {
  /// 确定没有发出 enqueue（本地校验、读文件、上传阶段失败），可以补传附件后重试。
  notSubmitted,

  /// 服务端已受理（收到 2xx）。
  accepted,

  /// 已发出 enqueue 但没拿到可判定响应（超时、断网、5xx）。
  /// 只能复用原请求键与原载荷重试，不能换键、不能重新上传。
  acceptanceUnknown,
}

/// 附件来源快照 + 已获得的 UFS 上传句柄。
///
/// 快照在认领时固定：即使调用方之后删了临时文件，重试仍用认领时的来源；
/// [fileId] 一旦拿到就不再重传（成功上传不重传）。
class SubmissionAttachment {
  SubmissionAttachment({
    required this.filename,
    this.path,
    List<int>? bytes,
    this.contentType,
  }) : _bytes = bytes;

  final String filename;
  final String? path;
  final String? contentType;
  List<int>? _bytes;

  List<int>? get bytes => _bytes;

  /// 服务端返回的 UFS 句柄；null 表示还没成功上传。
  String? fileId;

  bool get uploaded => fileId != null;

  /// 来源是否已就绪；页面认领时可能只有文件名（字节稍后异步读取）。
  bool get hasSource => bytes != null || path != null;

  /// 读取完成后补上内存字节（仅无路径来源）。
  void attachBytes(List<int> value) {
    if (path == null && _bytes == null) {
      _bytes = value;
    }
  }

  @override
  String toString() => 'SubmissionAttachment($filename, uploaded=$uploaded)';
}

/// 按账号保存的投递事务。
///
/// 事务独立于页面 State 存活：页面重建后仍由 [SubmissionAttemptStore] 返回同一个
/// [requestId]，因此「受理结果未知」不会因为用户关窗/重开而换键重发。
class SubmissionAttempt {
  SubmissionAttempt({
    required this.accountId,
    required this.sessionId,
    required this.revision,
    this.attachmentRevision = 0,
    required this.requestId,
    required this.input,
    required this.attachments,
    required this.requiresAllAttachments,
    bool enableGroupTts = false,
  }) : _enableGroupTts = enableGroupTts;

  final String accountId;

  /// 发起时的采集会话 id；切账号或换会话后不得复用。
  final String sessionId;

  /// 发起时的草稿版本；版本变化后旧结果不能清空新草稿，也不能继续发旧载荷。
  final int revision;

  /// 附件增删独立于正文版本，同名替换也会产生新版本。
  final int attachmentRevision;

  /// 固定、合法的 UUID v4，作为 `client_request_id`。
  final String requestId;

  final String input;
  final List<SubmissionAttachment> attachments;
  final bool requiresAllAttachments;

  bool _enableGroupTts;
  bool get enableGroupTts => _enableGroupTts;

  SubmissionAcceptance acceptance = SubmissionAcceptance.notSubmitted;

  /// 是否已经真正发出过 enqueue。发出后载荷冻结，重试只允许原键原载荷。
  bool enqueueAttempted = false;

  /// 是否冻结：发出 enqueue 后（含未知结果）不允许重新上传或改正文。
  bool get payloadFrozen =>
      enqueueAttempted ||
      acceptance == SubmissionAcceptance.acceptanceUnknown ||
      acceptance == SubmissionAcceptance.accepted;

  bool get isAccepted => acceptance == SubmissionAcceptance.accepted;

  bool get isUnknown => acceptance == SubmissionAcceptance.acceptanceUnknown;

  List<String> get uploadedFileIds => [
    for (final attachment in attachments)
      if (attachment.fileId != null) attachment.fileId!,
  ];

  /// 是否与当前草稿/附件快照同身份（决定复用还是新建事务）。
  ///
  /// 有意**不比较** [sessionId]：页面重建后会话 id 会变，但同一账号、同版本、
  /// 同正文与附件仍必须复用原请求键（否则重建一次就换键重发）。
  bool matches({
    required String accountId,
    required String sessionId,
    required int revision,
    required String input,
    required List<String> filenames,
    int attachmentRevision = 0,
  }) {
    if (this.accountId != accountId ||
        this.attachmentRevision != attachmentRevision ||
        this.revision != revision ||
        this.input != input) {
      return false;
    }
    if (attachments.length != filenames.length) return false;
    for (var i = 0; i < filenames.length; i++) {
      if (attachments[i].filename != filenames[i]) return false;
    }
    return true;
  }

  /// 上传成功后登记句柄；同一文件名只登记一次。
  void recordUpload(String filename, String fileId) {
    for (final attachment in attachments) {
      if (attachment.filename == filename && attachment.fileId == null) {
        attachment.fileId = fileId;
        return;
      }
    }
  }

  void markAccepted() => acceptance = SubmissionAcceptance.accepted;

  void markNotSubmitted() => acceptance = SubmissionAcceptance.notSubmitted;

  void markUnknown() => acceptance = SubmissionAcceptance.acceptanceUnknown;

  @override
  String toString() =>
      'SubmissionAttempt($requestId, account=$accountId, rev=$revision, '
      'acceptance=$acceptance, attachments=${attachments.length})';
}

/// 应用生命周期内按账号保存的事务表。
///
/// 不持久化到磁盘：本任务只要求「应用生命周期内保留，不自动后台重发」。页面
/// State 销毁不影响此对象（由 app 级 Provider 持有）；切账号也不会删掉旧账号的
/// 未知事务，返回原账号时仍复用原请求键。
class SubmissionAttemptStore {
  SubmissionAttemptStore({String Function()? requestIdFactory})
    : _requestIdFactory = requestIdFactory ?? const Uuid().v4;

  final String Function() _requestIdFactory;
  final Map<String, SubmissionAttempt> _byAccount = {};

  SubmissionAttempt? attemptFor(String accountId) => _byAccount[accountId];

  /// 原子认领：调用方在任何异步读取/上传之前同步调用它。
  ///
  /// - 已有「受理未知」事务：无论当前草稿是否变化，都返回原事务（不能换键）。
  /// - 同账号、同正文与附件版本且内容匹配时复用原事务。
  /// - 其他情况：废弃旧事务并生成新的 UUID。
  SubmissionAttempt claim({
    required String accountId,
    required String sessionId,
    required int revision,
    required String input,
    required List<SubmissionAttachment> attachments,
    int attachmentRevision = 0,
    bool requiresAllAttachments = false,
    bool enableGroupTts = false,
  }) {
    final existing = _byAccount[accountId];
    if (existing != null && existing.isUnknown) return existing;
    if (existing != null &&
        existing.matches(
          accountId: accountId,
          sessionId: sessionId,
          revision: revision,
          attachmentRevision: attachmentRevision,
          input: input,
          filenames: [
            for (final attachment in attachments) attachment.filename,
          ],
        )) {
      if (!existing.payloadFrozen) existing._enableGroupTts = enableGroupTts;
      return existing;
    }
    final attempt = SubmissionAttempt(
      accountId: accountId,
      sessionId: sessionId,
      revision: revision,
      attachmentRevision: attachmentRevision,
      requestId: _requestIdFactory(),
      input: input,
      attachments: attachments,
      requiresAllAttachments: requiresAllAttachments,
      enableGroupTts: enableGroupTts,
    );
    _byAccount[accountId] = attempt;
    return attempt;
  }

  /// 当前账号是否仍持有这个事务（防止旧页面的迟到结果清理新事务）。
  bool isCurrent(SubmissionAttempt attempt) =>
      identical(_byAccount[attempt.accountId], attempt);

  /// 只清理「对应版本」的事务：页面重建后若版本已变，保留新事务。
  bool clearAccepted({
    required String accountId,
    required String requestId,
    required int revision,
  }) {
    final existing = _byAccount[accountId];
    if (existing == null ||
        existing.requestId != requestId ||
        existing.revision != revision ||
        !existing.isAccepted) {
      return false;
    }
    _byAccount.remove(accountId);
    return true;
  }

  /// 仅测试/登出清理用。
  void clearAccount(String accountId) => _byAccount.remove(accountId);

  void clearAll() => _byAccount.clear();
}
