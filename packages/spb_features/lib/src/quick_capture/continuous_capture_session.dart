import 'dart:async';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

/// 连续听写的设备生命周期。草稿和撤销历史跨开关麦保留，启动资格只属于本次操作。
class ContinuousCaptureSession {
  ContinuousCaptureSession({
    required String initialText,
    required this.onChanged,
    required this.onWarning,
    required this.isActive,
    void Function(VoiceReentryReason)? onReentry,
  }) : draft = ContinuousVoiceSession(initialText: initialText) {
    edits = VoiceDraftEditSession(
      voice: draft,
      decisions: VoiceDecisionSession(voice: draft),
    );
    editor = VoiceDraftEditController(edits);
    decisions = VoiceDecisionFlow(edits, onReentry: onReentry);
  }

  final void Function() onChanged;
  final void Function(String) onWarning;
  final bool Function(VoiceActivationController) isActive;
  final ContinuousVoiceSession draft;
  late final VoiceDraftEditSession edits;
  late final VoiceDraftEditController editor;
  late final VoiceDecisionFlow decisions;

  int _actionEpoch = 0;
  String _sessionId = 'vs${DateTime.now().microsecondsSinceEpoch}';
  Object? _opening;
  bool _listeningPaused = false;

  int get actionEpoch => _actionEpoch;
  String get sessionId => _sessionId;
  bool get active => draft.phase != ContinuousVoicePhase.off;
  bool get starting => _opening != null;

  /// 显式暂停或结束后，提交消息和重播也不能替用户重新开麦。
  bool get listeningPaused => _listeningPaused;
  void suppressListening() => _listeningPaused = true;

  void cancelActions(String reason) {
    _actionEpoch++;
    decisions.cancel(reason);
    editor.cancel(reason);
  }

  /// 终止页面侧采集。设备可能正移交给播放或命令监听，由接管方决定如何关麦。
  void detach() {
    _opening = null;
    draft.stop();
  }

  void reset(String reason, {bool newSession = false}) {
    cancelActions(reason);
    detach();
    decisions.clear();
    edits.invalidate(reason);
    if (newSession) _renewId();
  }

  void _renewId() {
    _sessionId = 'vs${DateTime.now().microsecondsSinceEpoch}-$_actionEpoch';
  }

  /// 停止听写保留未回答的重输问题，显式跳过后才解锁提交。
  void end(String reason) {
    cancelActions(reason);
    detach();
    decisions.stopCapture();
    edits.invalidate(reason);
  }

  Future<void> stop(
    VoiceActivationController? voice, {
    required bool handsFree,
  }) async {
    suppressListening();
    end('结束连续听写');
    if (handsFree) {
      await voice?.stop();
    } else {
      await voice?.stopContinuous();
    }
  }

  Future<void> start(
    VoiceActivationController voice, {
    Future<void> Function()? stopPlayback,
    bool Function(LocalVoiceCommand)? onLocalCommand,
    required void Function() onPlaybackFailure,
  }) async {
    if (active || !isActive(voice)) return;
    cancelActions('开始新的连续听写');
    _renewId();
    _listeningPaused = false;
    draft.start();
    // 仅在接管唤醒时登记早于页面到达的转写，普通重复通知不产生新句子。
    if (draft.canListen &&
        (voice.transcript?.isNotEmpty ?? false) &&
        (voice.phase == VoiceActivationPhase.transcribing ||
            voice.phase == VoiceActivationPhase.review)) {
      draft.beginUtterance();
    }
    await _open(
      voice,
      () => voice.startContinuousListening(onLocalCommand: onLocalCommand),
      stopPlayback: stopPlayback,
      onPlaybackFailure: onPlaybackFailure,
    );
  }

  Future<void> togglePause(VoiceActivationController voice) async {
    if (!active || !isActive(voice)) return;
    if (draft.phase == ContinuousVoicePhase.paused || voice.continuousIdle) {
      _listeningPaused = false;
      draft.resume();
      await _open(
        voice,
        voice.continuousMode
            ? voice.resumeContinuous
            : () => voice.startContinuousListening(),
        resuming: true,
      );
      return;
    }
    suppressListening();
    _opening = null;
    cancelActions('暂停连续听写');
    if (draft.isProcessing) draft.fail('已暂停，未完成的语音动作已取消');
    draft.pause();
    onChanged();
    if (voice.continuousMode) {
      await voice.pauseContinuous();
    } else {
      // 设备还在初始化，pauseContinuous 此时无效，撤销尚未开麦的启动请求。
      await voice.stopContinuous();
    }
  }

  Future<void> _open(
    VoiceActivationController voice,
    Future<void> Function() open, {
    bool resuming = false,
    Future<void> Function()? stopPlayback,
    void Function()? onPlaybackFailure,
  }) async {
    final operation = _opening = Object();
    bool current() {
      if (_opening != operation) return false;
      if (isActive(voice)) return true;
      // 宿主的可用性 getter 可能先于路由通知变化。仅本操作仍持有设备时关麦。
      detach();
      unawaited(voice.stop());
      return false;
    }

    onChanged();
    try {
      if (stopPlayback != null) {
        try {
          await stopPlayback();
        } catch (_) {
          // 停播未确认就不再开麦。页面提示当前轮次失败，旧轮次不能中断新播放。
          if (current()) {
            draft.stop();
            onPlaybackFailure?.call();
          }
          return;
        }
      }
      if (!current()) return;
      final failure = resuming ? '无法恢复采集' : '无法开始连续听写，请检查麦克风权限后重试';
      try {
        await open();
      } catch (_) {
        // 原生异常可能携带设备信息，只反馈固定提示，失效操作不改新会话。
        if (current()) {
          draft.stop();
          onWarning(failure);
        }
        return;
      }
      if (!current()) return;
      if (!voice.continuousMode || !_started.contains(voice.phase)) {
        draft.stop();
        onWarning(voice.error ?? failure);
      }
    } finally {
      // 旧开麦即使晚于停止、重开才返回，也不能释放新请求的启动标志。
      if (_opening == operation) {
        _opening = null;
        if (isActive(voice)) onChanged();
      }
    }
  }

  static const _started = {
    VoiceActivationPhase.starting,
    VoiceActivationPhase.listening,
    VoiceActivationPhase.recording,
    VoiceActivationPhase.transcribing,
    VoiceActivationPhase.review,
  };
}
