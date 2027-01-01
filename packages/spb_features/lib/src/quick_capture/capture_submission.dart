import 'package:flutter/foundation.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

/// 无归属入口只接收正文与附件，归属交给服务端判定。
/// 磁盘文件以路径上传，无路径来源由 [CaptureSubmission] 提供字节。
typedef OverlaySubmit = Future<QuickCaptureEnqueueResult> Function({
  required String input,
  required List<QuickCaptureAttachment> attachments,
  void Function(int done, int total)? onUploadProgress,
  SubmissionAttempt? attempt,
  bool Function()? canEnqueue,
});

typedef SubmissionScope = ({
  String account,
  String session,
  int revision,
  int attachmentRevision,
  int activity,
  bool active,
});

class CaptureSubmissionResult {
  const CaptureSubmissionResult({
    required this.result,
    required this.input,
    required this.requestId,
    required this.fileCount,
    this.thrownError,
    required this.canClear,
    required this.canContinue,
  });

  final QuickCaptureEnqueueResult result;
  final String input;
  final String? requestId;
  final int fileCount;
  final SpbError? thrownError;
  final bool canClear;
  final bool canContinue;
}

/// 页面级提交事务。请求键与已上传句柄由应用级 [SubmissionAttemptStore] 保留。
class CaptureSubmission extends ChangeNotifier {
  Object? _running;
  bool _disposed = false;
  (int, int)? _progress;

  bool get busy => _running != null;
  (int, int)? get progress => _progress;

  Future<void> run({
    required String text,
    required List<DroppedFile> files,
    required bool automatic,
    required bool enableGroupTts,
    required SubmissionAttemptStore? store,
    required SubmissionScope Function() scope,
    required Future<void> Function(bool Function() current) prepare,
    required OverlaySubmit submit,
    required ValueChanged<CaptureSubmissionResult> onComplete,
  }) async {
    if (_disposed || busy) return;
    final start = scope();
    if (!start.active) return;
    final input = text.trim();
    final sources = List.of(files);
    // 先认领再停采集。双击、Enter 与语音确认共享同一把锁。
    final attempt = store?.claim(
      accountId: start.account,
      sessionId: start.session,
      revision: start.revision,
      attachmentRevision: start.attachmentRevision,
      input: input,
      attachments: [
        for (final f in sources)
          SubmissionAttachment(filename: f.name, path: f.path),
      ],
      requiresAllAttachments: automatic,
      enableGroupTts: enableGroupTts,
    );
    final submittedText = attempt?.input ?? input;
    final operation = _running = Object();
    notifyListeners();

    // 受理未知时允许用户在新稿上显式重试原事务。入队资格绑定点击时的
    // 上下文，清稿资格还要比对原事务的正文、版本和附件。
    bool current() => !_disposed && scope() == start;
    var fileCount = 0;
    SpbError? thrownError;
    QuickCaptureEnqueueResult result;
    try {
      await prepare(current);
      if (!current()) throw const ValidationError('提交上下文已变化，消息尚未入队');
      final attachments = await _prepareFiles(sources, attempt, current);
      fileCount = attachments.length;
      if (!current()) throw const ValidationError('提交上下文已变化，消息尚未入队');
      result = await submit(
        input: submittedText,
        attachments: attachments,
        attempt: attempt,
        canEnqueue: current,
        onUploadProgress: (done, total) {
          if (_disposed || _running != operation) return;
          _progress = (done, total);
          notifyListeners();
        },
      );
    } on SpbError catch (error) {
      thrownError = error;
      result = QuickCaptureEnqueueResult(
        delivered: false,
        error: error,
        acceptance: attempt?.acceptance,
      );
    } finally {
      _running = null;
      _progress = null;
      if (!_disposed) notifyListeners();
    }
    if (_disposed) return;
    final now = scope();
    final canClear =
        result.delivered &&
        now.account == start.account &&
        now.revision == start.revision &&
        now.attachmentRevision == start.attachmentRevision &&
        (attempt == null ||
            attempt.matches(
              accountId: now.account,
              sessionId: now.session,
              revision: now.revision,
              attachmentRevision: now.attachmentRevision,
              input: input,
              filenames: [for (final file in sources) file.name],
            ));
    if (canClear && attempt != null) {
      store!.clearAccepted(
        accountId: start.account,
        requestId: attempt.requestId,
        revision: attempt.revision,
      );
    }
    onComplete(
      CaptureSubmissionResult(
        result: result,
        input: submittedText,
        requestId: attempt?.requestId,
        thrownError: thrownError,
        fileCount: fileCount,
        canClear: canClear,
        canContinue: canClear && now == start,
      ),
    );
  }

  Future<List<QuickCaptureAttachment>> _prepareFiles(
    List<DroppedFile> files,
    SubmissionAttempt? attempt,
    bool Function() current,
  ) async {
    if (attempt?.payloadFrozen ?? false) return const [];
    final attachments = <QuickCaptureAttachment>[];
    for (final (index, file) in files.indexed) {
      if (!current()) break;
      final path = file.path;
      if (path != null) {
        attachments.add(
          QuickCaptureAttachment(path: path, filename: file.name),
        );
        continue;
      }
      final snapshot = attempt?.attachments[index];
      try {
        final bytes = snapshot?.bytes ?? await file.readBytes();
        snapshot?.attachBytes(bytes);
        attachments.add(
          QuickCaptureAttachment(bytes: bytes, filename: file.name),
        );
      } on Object {
        // 快照缺失来源时由 enqueue 用例汇总失败，自动发送必须等附件齐全。
        SpbLog.warn('读取附件失败');
      }
    }
    return attachments;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
