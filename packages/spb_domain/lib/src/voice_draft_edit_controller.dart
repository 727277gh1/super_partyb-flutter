import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'voice_draft_edit.dart';

/// 改写传输由宿主注入；领域层只持有通用取消信号。
typedef VoiceDraftEditAction = Future<VoiceDraftEditResponse> Function(
  VoiceDraftEditRequest request,
  CancelSignal signal,
);

sealed class VoiceDraftEditResult {
  const VoiceDraftEditResult._(this._generation);

  final int _generation;
}

final class VoiceDraftEditRejected extends VoiceDraftEditResult {
  const VoiceDraftEditRejected._(super.generation) : super._();
}

final class VoiceDraftEditDiscarded extends VoiceDraftEditResult {
  const VoiceDraftEditDiscarded._(super.generation) : super._();
}

/// 已核对关联字段；宿主再次核对页面资格后才交给 session.apply。
final class VoiceDraftEditCompleted extends VoiceDraftEditResult {
  const VoiceDraftEditCompleted._(super.generation, {required this.response})
    : super._();

  final VoiceDraftEditResponse response;
}

final class VoiceDraftEditFailed extends VoiceDraftEditResult {
  const VoiceDraftEditFailed._(
    super.generation, {
    required this.request,
    required this.error,
  }) : super._();

  final VoiceDraftEditRequest request;
  final Object error;
}

/// 一次改写请求的生命周期：快照、关联校验、取消与 busy 所有权。
///
/// 草稿写入/撤销仍由 [VoiceDraftEditSession] 负责；提示、转写消费与页面资格
/// 由宿主处理。取消先释放请求所有权，旧请求的成功、失败与收尾都不能
/// 清掉后来请求的 busy。busy 持续到宿主消费结果并调用 [finish]，避免消费转写时
/// 重入页面监听器。宿主也可用 [isCurrent] 拦住 Future 返回后的迟到处理。
class VoiceDraftEditController {
  VoiceDraftEditController(this.session);

  final VoiceDraftEditSession session;
  CancelSignal? _active;
  int _sequence = 0;
  int _generation = 0;

  bool get isBusy => _active != null;

  bool isCurrent(VoiceDraftEditResult result) =>
      result._generation == _generation;

  /// 宿主处理完结果后释放 busy；旧结果不能释放新请求。
  bool finish(VoiceDraftEditResult result) {
    if (!isCurrent(result) ||
        result is VoiceDraftEditRejected ||
        _active == null) {
      return false;
    }
    _active = null;
    return true;
  }

  void cancel(String reason) {
    _generation++;
    final signal = _active;
    _active = null;
    if (signal != null && !signal.isCancelled) signal.cancel(reason);
  }

  Future<VoiceDraftEditResult> run({
    required String sessionId,
    required String instruction,
    required VoiceDraftEditAction edit,
    required bool Function() isCurrent,
  }) async {
    if (isBusy) return VoiceDraftEditRejected._(_generation);
    final data = session.begin(
      sessionId: sessionId,
      utteranceId: 'e${++_sequence}',
      instruction: instruction,
    );
    if (data == null) return VoiceDraftEditRejected._(_generation);
    final generation = ++_generation;
    final signal = CancelSignal();
    _active = signal;
    final request = VoiceDraftEditRequest(
      sessionId: data.sessionId,
      utteranceId: data.utteranceId,
      baseRevision: data.baseRevision,
      originalText: data.originalText,
      instruction: data.instruction,
    );
    // 页面资格检查可能同步检出账号切换并取消请求，检查后再次核对所有权。
    bool canComplete() =>
        identical(_active, signal) &&
        !signal.isCancelled &&
        isCurrent() &&
        identical(_active, signal) &&
        !signal.isCancelled;
    try {
      final response = await edit(request, signal);
      if (!canComplete()) return VoiceDraftEditDiscarded._(generation);
      if (response.sessionId != request.sessionId ||
          response.utteranceId != request.utteranceId ||
          response.baseRevision != request.baseRevision) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      return VoiceDraftEditCompleted._(generation, response: response);
    } on Object catch (error) {
      if (!canComplete()) return VoiceDraftEditDiscarded._(generation);
      return VoiceDraftEditFailed._(generation, request: request, error: error);
    }
  }
}
