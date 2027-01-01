import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';

import 'voice_activation_diagnostics.dart';
import 'voice_recorder.dart';
import 'speech_audio.dart';
import 'speech_record_config.dart';
import 'local_speaker.dart';
import 'local_voice_command.dart';
import 'pcm_audio_source.dart';
import 'fixed_wake_word.dart';
export 'fixed_wake_word.dart';
export 'local_voice_command.dart';
export 'local_speaker.dart'
    show
        LocalSpeakerExtractor,
        SpeakerCaptureInfo,
        SpeakerEnrollmentCheck,
        SpeakerMatchResult,
        SpeakerPcmSegment,
        SpeakerThreshold,
        judgeSpeaker,
        prepareSpeakerPcm,
        speakerCaptureVersion,
        speakerEmbeddingDim,
        speakerMinRejectVoicedDuration,
        speakerModelId,
        speakerThresholdForDuration,
        speakerVerificationThresholdForDuration;

export 'pcm_audio_source.dart';
export 'speech_record_config.dart' show AecStatus, pickHeadsetInputDevice;
export 'voice_activation_diagnostics.dart';

enum VoiceActivationPhase {
  off,
  starting,
  enrolling,
  listening,
  recording,
  transcribing,
  review,
  paused,
  error,
}

/// 连续听写的采集端点参数（帧 = 20 ms）。
///
/// 与一次性命令的默认值分开：连续模式关闭「无语音自动结束」（那会先于会话
/// 空闲预算触发，永远等不到 30 秒），改由会话空闲暂停；收句仍靠静音判停。
class ContinuousCaptureConfig {
  const ContinuousCaptureConfig({
    this.silenceFrames = 60,
    this.noSpeechFrames = 0,
    this.maxFrames = 1500,
    this.idleTimeout = const Duration(seconds: 30),
    this.preRollFrames = 25,
  });

  /// 有声后连续静音多少帧收句（默认 1.2 秒，与旧命令一致）。
  final int silenceFrames;

  /// 全程无语音多少帧结束；0 表示不结束（由 [idleTimeout] 接管）。
  final int noSpeechFrames;

  /// 单句硬上限（默认 30 秒）。
  final int maxFrames;

  /// 会话空闲预算：只累计处于采集态的时间。
  final Duration idleTimeout;

  /// 连续路径回填多少前置音频，覆盖用户开口到检测之间的空白（默认 0.5 秒）。
  final int preRollFrames;
}

/// 模板匹配与指令录音的本机生命周期。网络和持久化由 app 注入。
/// 默认关闭，重启不自动打开麦克风；停止/登出令旧 ASR 结果失效。
/// 可取消转写注入签名：装配层把 [CancelSignal] 桥到真实传输的取消令牌。
typedef VoiceTranscribeCancellable = Future<String> Function(
  VoiceRecording recording,
  CancelSignal signal,
);

class VoiceActivationController extends ChangeNotifier {
  VoiceActivationController({
    required this.source,
    required this.loadTemplates,
    required this.saveTemplates,
    required this.transcribe,
    this.transcribeCancellable,
    this.speakerExtractor,
    this.recognizeLocalCommand,
    this.openFixedWakeDetector,
    this.loadFixedWakePreference,
    this.saveFixedWakePreference,
    required this.onWake,
    this.foregroundOnly = false,
    this.loadAutoResume,
    this.saveAutoResume,
    this.loadMuteDuringPlayback,
    this.saveMuteDuringPlayback,
    this.continuousConfig = const ContinuousCaptureConfig(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  final PcmAudioSource source;
  final Future<String?> Function() loadTemplates;
  final Future<void> Function(String) saveTemplates;

  /// 转写注入（V1 签名）。不接 [transcribeCancellable] 时行为与旧版完全一致：
  /// 只能在结果回来时丢弃，无法中止在途请求。
  final Future<String> Function(VoiceRecording) transcribe;

  /// 可取消版转写（可选）。装配层拿到取消信号后桥到真实 HTTP 取消令牌，
  /// 让停止/切后台/设备抢占/离页/开始下一句能真正中止在途请求，而不是白等
  /// 90/120 秒默认超时。未注入时回退到 [transcribe]。
  final VoiceTranscribeCancellable? transcribeCancellable;
  final Future<void> Function() onWake;

  /// 当前在途转写的取消信号；null 表示没有在途请求。
  CancelSignal? _transcribeSignal;

  /// 连续听写的采集端点在装配时确定，不随单次命令变化。
  final ContinuousCaptureConfig continuousConfig;

  /// 移动端只在前台监听；宿主推送可见状态。
  ///
  /// 默认为 false 时行为与引入偏好前一致：回前台不会自动开麦，需手动开关。
  final bool foregroundOnly;
  bool _foreground = true;
  bool get foreground => _foreground;

  /// 「回前台自动恢复监听」偏好的读写；不注入时恒为关闭且不可修改。
  final Future<bool> Function()? loadAutoResume;
  final Future<void> Function(bool)? saveAutoResume;
  bool _resumeOnForeground = false;

  /// 用户显式开启的「回前台自动恢复监听」；默认关闭。
  bool get resumeOnForeground => _resumeOnForeground;

  Future<void> setForeground(bool value) async {
    if (_disposed || _foreground == value) return;
    _foreground = value;
    if (!value) {
      _diagnosticEvent('应用进入后台，停止采集');
      await stop();
    } else {
      _notify();
      // 开麦是敏感动作，只有用户显式选择过才自动恢复。
      if (_resumeOnForeground &&
          !_enabled &&
          !busy &&
          !_editingTemplates &&
          _manualUsers == 0 &&
          canListenForWake) {
        _diagnosticEvent('回到前台，按偏好自动恢复监听');
        await setEnabled(true);
      }
    }
  }

  /// 保存用户选择。开关监听本身仍由 [setEnabled] 负责。
  Future<void> setResumeOnForeground(bool value) async {
    if (_disposed || _resumeOnForeground == value) return;
    final save = saveAutoResume;
    if (save == null) return;
    try {
      await save(value);
    } catch (_) {
      // 写入偏好失败（存储不可用）时只把原因展示给用户：错误己在设置卡
      // 可见，且偏好是配置而非数据，不必回滚或抛出。
      if (_disposed) return;
      error = '保存偏好失败，请重试';
      _notify();
      return;
    }
    if (_disposed) return;
    _resumeOnForeground = value;
    _diagnosticEvent(value ? '已开启回前台自动恢复监听' : '已关闭回前台自动恢复监听');
    _notify();
  }

  final _mfcc = WakeWordMfcc();
  final SpeakerExtractor? speakerExtractor;
  final Future<LocalVoiceCommand?> Function(Uint8List pcm)?
  recognizeLocalCommand;
  bool Function(LocalVoiceCommand)? _onLocalCommand;

  /// 播报/等待期收到一段话但没命中口令。页面据此回一句提示，控制器自己
  /// 不弹提示（只有页面知道当前是「等回复」还是「正在播报」）。
  void Function()? _onIgnoredUtterance;
  final Future<FixedWakeDetector> Function()? openFixedWakeDetector;
  final Future<bool> Function()? loadFixedWakePreference;
  final Future<void> Function(bool)? saveFixedWakePreference;
  bool _preferFixedWake = false;
  bool _profileLoadFailed = false;
  bool get usesFixedWake =>
      !_profileLoadFailed &&
      openFixedWakeDetector != null &&
      (_templates.length < 3 || _preferFixedWake);
  bool get canListenForWake => usesFixedWake || _templates.length >= 3;

  Future<void> setFixedWakePreference(bool fixed) async {
    if (_disposed || !loaded || busy || _enabled || _continuous) return;
    _editingTemplates = true;
    _notify();
    try {
      await saveFixedWakePreference?.call(fixed);
      if (!_disposed) _preferFixedWake = fixed;
    } catch (_) {
      // 保留已生效的选择，设置页展示可重试的错误。
      if (!_disposed) error = '保存唤醒词选择失败，请重试';
    } finally {
      _editingTemplates = false;
      _notify();
    }
  }

  FixedWakeDetector? _fixedWake;
  bool _decodingWake = false;
  final _wakeFrames = Queue<(Uint8List, bool)>();

  final _templates = <WakeWordTemplate>[];
  final _pendingWake = <WakeWordTemplate>[];
  final _pendingVectors = <List<double>>[];
  List<double>? _reference;
  bool _preferSpeaker = false;
  SpeakerCaptureInfo? _enrollmentCapture;
  SpeakerEnrollmentCheck? _enrollmentCheck;
  bool _referenceStale = false;
  bool get hasSpeaker => _reference != null;
  bool get preferSpeaker => _preferSpeaker;

  /// 当前声纹参考是否由旧版采集处理生成，需要重新注册。
  bool get speakerReferenceStale => _reference != null && _referenceStale;
  SpeakerCaptureInfo? get enrollmentCapture => _enrollmentCapture;
  SpeakerEnrollmentCheck? get enrollmentCheck => _enrollmentCheck;

  /// 设置页提示：旧参考或上次注册自检偏低，建议在当前设备/路由重录。
  String? get speakerReferenceWarning {
    if (_speakerModelChanged) {
      return '声纹模型已更新，旧声纹参考不再适用（唤醒词仍保留）；请在当前设备和相同麦克风路由下重新录制 3 遍唤醒词和一句自然语句。';
    }
    if (_reference == null) return null;
    if (_referenceStale) {
      return '声纹参考由旧版采集处理生成，可能与当前麦克风不匹配；建议在当前设备和相同麦克风路由下重新录制 3 遍唤醒词和一句自然语句。';
    }
    if (_enrollmentCheck?.low ?? false) {
      return '上次注册的几段语音一致性偏低，建议在当前设备和相同麦克风路由下重新注册。';
    }
    return null;
  }

  int get enrollmentStep => _pendingWake.length;
  bool get naturalSample => speakerExtractor != null && enrollmentStep == 3;
  String? speakerNotice;
  void cancelRegistration() {
    _pendingWake.clear();
    _pendingVectors.clear();
    if (!_disposed &&
        (phase == VoiceActivationPhase.enrolling || _editingTemplates)) {
      unawaited(stop());
    }
  }

  /// 旧声纹档案（旧模型）的唤醒模板仍可读，但参考向量已不适用，
  /// 需在当前模型下重新注册。
  bool _speakerModelChanged = false;
  bool get speakerModelChanged => _speakerModelChanged;

  String _profile(
    List<WakeWordTemplate> wake,
    List<double> ref,
    bool enabled, {
    SpeakerCaptureInfo? capture,
    SpeakerEnrollmentCheck? check,
  }) => jsonEncode({
    'version': 2,
    'model': speakerModelId,
    'wake': wake.map((t) => t.toJson()).toList(),
    'reference': ref,
    'preferSpeaker': enabled,
    if (capture != null) 'capture': capture.toJson(),
    if (check != null) 'check': check.toJson(),
  });

  Future<void> setPreferSpeaker(bool enabled) async {
    if (!hasSpeaker || busy || _continuous || _enabled) return;
    _editingTemplates = true;
    _notify();
    try {
      await saveTemplates(
        _profile(
          _templates,
          _reference!,
          enabled,
          capture: _enrollmentCapture,
          check: _enrollmentCheck,
        ),
      );
      if (!_disposed) _preferSpeaker = enabled;
    } catch (_) {
      // 页面会展示保存失败的提示，保留此前已保存的偏好。
      if (!_disposed) error = '保存说话人偏好失败';
    } finally {
      _editingTemplates = false;
      _notify();
    }
  }

  List<WakeWordTemplate> get templates => List.unmodifiable(_templates);
  VoiceActivationPhase phase = VoiceActivationPhase.off;
  String? error;
  String? transcript;
  int transcriptRevision = 0;
  double threshold = 0.25;
  bool loaded = false;
  bool _disposed = false;
  bool _enabled = false;
  bool get enabled => _enabled;
  bool get busy =>
      _editingTemplates ||
      phase == VoiceActivationPhase.starting ||
      phase == VoiceActivationPhase.enrolling ||
      phase == VoiceActivationPhase.recording ||
      phase == VoiceActivationPhase.transcribing;

  /// 是否处于连续听写会话（采集流在同一会话内复用，不因每次转写重开）。
  bool get continuousMode => _continuous;
  bool _continuous = false;

  // 进入连续模式前还要等初始化和旧流关闭。此时 stopContinuous 也要能撤销请求，
  // 但不能递增设备 _epoch，否则会误伤仍在运行的唤醒监听。
  int _continuousRequest = 0;

  /// 连续会话是否因空闲/用户暂停而停在 `paused`，草稿仍保留。
  bool get continuousIdle => _continuousIdle;
  bool _continuousIdle = false;

  /// 进入连续模式前唤醒监听是否已开启；停止连续时据此回到待唤醒。
  bool _restoreWakeAfterContinuous = false;

  /// 采集租约丢失（通话/媒体/手动录音/设备切换）的原因；非 null 表示会话已结束。
  String? get leaseLossReason => _leaseLossReason;
  String? _leaseLossReason;

  /// 租约丢失计数，宿主可用它去重提示或使旧授权失效。
  int leaseLossRevision = 0;

  final Future<bool> Function()? loadMuteDuringPlayback;
  final Future<void> Function(bool)? saveMuteDuringPlayback;
  bool _muteDuringPlayback = false;
  bool get muteDuringPlayback => _muteDuringPlayback;
  bool _savingPlaybackPreference = false;
  bool get canChangePlaybackPreference =>
      loaded &&
      !_disposed &&
      !_savingPlaybackPreference &&
      !_replySuspended &&
      saveMuteDuringPlayback != null;

  Future<void> setMuteDuringPlayback(bool value) async {
    if (!canChangePlaybackPreference) return;
    _savingPlaybackPreference = true;
    _notify();
    try {
      await saveMuteDuringPlayback!(value);
      _muteDuringPlayback = value;
    } catch (_) {
      // 保存失败已通过 error 文案告知用户，不改变已生效的内存状态。
      if (!_disposed) error = '保存播报麦克风设置失败';
    } finally {
      _savingPlaybackPreference = false;
      _notify();
    }
  }

  bool _replySuspended = false;
  bool _replyRestoreWake = false;
  bool get replySuspended => _replySuspended;

  /// 等待或播报中只识别离线口令，不进入唤醒、转写或发送链路。
  bool get monitoringReply => _monitoringReply;
  bool _monitoringReply = false;
  bool get canResumeAfterReply =>
      _replySuspended && !_disposed && _foreground && _manualUsers == 0;

  /// 免手本轮先关麦且不恢复唤醒；页面另持有有界的继续意愿。
  Future<void> suspendForReply() {
    if (_disposed || !_foreground || _manualUsers > 0) {
      return Future.error(StateError('输入设备暂不可用'));
    }
    if (!_replySuspended) {
      _replyRestoreWake = _restoreWakeAfterContinuous || _enabled;
    }
    return _stopCapture(forReply: true);
  }

  /// 免手播报前打开监听；相邻分段复用同一采集流。
  ///
  /// 全程监听（§11.30）：播报与等待回复期间麦克风不关，但**只跑离线口令**，
  /// 外放的 TTS 一律不进 ASR（桌面端没有回声消除）。
  Future<void> monitorDuringReply({
    bool Function(LocalVoiceCommand)? onLocalCommand,
    void Function()? onIgnoredUtterance,
  }) async {
    if (_monitoringReply && !_disposed && _foreground) {
      // 已在本轮播报的共享租约内时，不需要重新打开设备，只更新回调。
      if (onLocalCommand != null) _onLocalCommand = onLocalCommand;
      if (onIgnoredUtterance != null) _onIgnoredUtterance = onIgnoredUtterance;
      return;
    }
    if (_disposed || !_foreground || _manualUsers > 0) {
      throw StateError('输入设备暂不可用');
    }
    if (_monitoringReply) return;
    if (!_replySuspended) await suspendForReply();
    if (!_replySuspended || _disposed || !_foreground) {
      throw StateError('输入会话已结束');
    }
    _monitoringReply = true;
    if (onLocalCommand != null) _onLocalCommand = onLocalCommand;
    _onIgnoredUtterance = onIgnoredUtterance;
    await _open(enrollment: false);
    if (!_monitoringReply ||
        _subscription == null ||
        phase != VoiceActivationPhase.listening) {
      throw StateError('无法打开播报监听');
    }
    _diagnosticEvent('播报期间监听麦克风，只跑离线口令');
    _notify();
  }

  /// 播报许可结束后关闭监听，不恢复唤醒或连续听写。
  Future<void> stopReplyMonitoring() async {
    if (_monitoringReply || _replySuspended) await stop();
  }

  Future<bool> resumeAfterReply({
    bool Function(LocalVoiceCommand)? onLocalCommand,
  }) async {
    if (!canResumeAfterReply) return false;
    final restoreWake = _replyRestoreWake;
    _replySuspended = false;
    if (_monitoringReply) {
      _monitoringReply = false;
      _continuous = true;
      _continuousIdle = false;
      _onLocalCommand = onLocalCommand;
      _restoreWakeAfterContinuous = restoreWake;
      // 丢弃播报时的所有音频上下文，不能成为下一句的 pre-roll。
      _resetAudio();
      _resumeContinuousCapture();
      return true;
    }
    await startContinuousListening(onLocalCommand: onLocalCommand);
    final resumed = _continuous && phase == VoiceActivationPhase.listening;
    if (resumed) _restoreWakeAfterContinuous = restoreWake;
    return resumed;
  }

  /// 最近一句的音频质量；只在“提示”层使用，不参与发送资格。
  VoiceCaptureQuality? get lastCaptureQuality => _lastQuality;
  VoiceCaptureQuality? _lastQuality;

  /// 连续空闲预算：只累计采集态时间，处理/暂停不计。
  Duration _captureElapsed = Duration.zero;
  DateTime? _captureTick;
  int _epoch = 0;
  StreamSubscription<Uint8List>? _subscription;
  StreamSubscription<PcmAudioSourceEvent>? _sourceEvents;
  Future<void> _deviceTail = Future.value();
  Future<void>? _loading;
  Timer? _watchdog;
  DateTime? _lastAudio;
  int _manualUsers = 0;
  bool _editingTemplates = false;
  List<int> _pending = [];
  final _preRoll = Queue<Uint8List>();
  final _enrollment = <List<double>>[];
  bool _enrollmentStarted = false;
  int _enrollmentPcmFrames = 0;
  BytesBuilder _command = BytesBuilder(copy: false);
  Uint8List? _retryAudio;

  /// 当前语音段的有声帧原始倒谱。倒谱均值归一化要用整段统计，所以每次重算
  /// 这一段（而不是逐帧流式喂给 DTW）。
  final _matchSegment = <List<double>>[];
  bool _commandOnly = false;
  // 唤醒后的录音可能中途被免手页接管，提示必须取当前模式，而非开麦时的模式。
  String get _retrySpeechHint => _continuous
      ? '直接再说一次即可'
      : _commandOnly
      ? '请重新开始语音输入'
      : '请重新说唤醒词';
  int _frames = 0;
  int _silence = 0;
  int _speechFrames = 0;
  int _candidateHits = 0;
  int _cooldown = 0;
  double _noiseFloor = _initialNoiseFloor;

  /// 连续低于 [_nearSilentRms] 的帧数，只用于区分待机与采集异常。
  int _silentRun = 0;

  // 输入增益因设备而异，不能用固定 0.008 RMS 挡住已能匹配模板的正常语音。
  // 保留 [_voicedFloorRms] 下限和噪声比值，同时限制估计上浮；
  // 最终唤醒仍需 DTW/KWS 命中。
  // 上限放宽到 [_maxEnergyThreshold]：旧的 0.002 封顶会让环境噪声 RMS 一旦
  // 超过 0.002，每帧都「高于门槛」，底噪不再更新，录音只能等硬上限。
  double get _energyThreshold =>
      math.max(_voicedFloorRms, math.min(_maxEnergyThreshold, _noiseFloor * 3));

  /// 能量门槛的安全上限，防止异常值把门槛推到正常语音之上。
  static const double _maxEnergyThreshold = 0.05;

  /// 启动/重置时的底噪估计：门槛约 0.0018，与旧封顶相当，低增益语音也能过；
  /// 实际环境噪声更高时由非周期帧缓慢抬升。
  static const double _initialNoiseFloor = 0.0006;

  /// 低于此 RMS 视为数字静音/量化噪声：既不参与有声判定，也不做周期性匹配。
  static const double _voicedFloorRms = 0.0005;

  /// 低于此 RMS 视为采集链路近乎静音（约 -74 dBFS）。正常麦克风在安静房间的
  /// 自噪声也在 0.0003 以上，而实测失效链路只有 0.0001 左右，用它把
  /// 「安静待机」和「没有信号」分开。
  static const double _nearSilentRms = 0.0002;

  /// 连续 2 秒低于 [_nearSilentRms] 才提示采集异常，避免安静房间误报。
  static const int _nearSilentFrames = 100;

  /// 匹配最长步长（帧）：长模板整段重算代价高，按步长降低重算频率。
  /// 上限 10 帧（200 ms），仍在 [_preRoll] 的 200 ms 覆盖范围内。
  static const int _maxMatchStride = 10;

  final ValueNotifier<VoiceActivationDiagnostics> diagnostics = ValueNotifier(
    const VoiceActivationDiagnostics(),
  );

  /// 麦克风输入电平（0..1，按 RMS 归一化并平滑）。
  ///
  /// 与 [diagnostics] 的 2 Hz 刷新分开：波形需要 ~20 Hz 的实时反馈，但不应
  /// 触发整页 `notifyListeners()`。页面只订阅这个 notifier，不接触原始音频。
  final ValueNotifier<double> inputLevel = ValueNotifier(0);

  Timer? _diagnosticsTimer;
  AecStatus? _lastAecStatus;
  String? _lastInputDevice;
  SpeakerMatchResult? _lastSpeakerMatch;
  final _diagnosticEvents = Queue<String>();
  String? _lastEventMessage;
  int _lastEventRepeat = 1;
  int _packets = 0;
  int _emptyPackets = 0;
  int _validFrames = 0;
  int _zeroFrames = 0;
  int _wakes = 0;
  double _rms = 0;
  double _captureMaxRms = 0;
  int _aboveThresholdFrames = 0;
  double _peak = 0;
  double _meanAbs = 0;
  final Queue<double> _recentRms = Queue<double>();
  double _inputLevel = 0;
  bool _speech = false;
  double? _distance;
  double? _bestDistance;
  String _decision = '监听未开启';

  /// 诊断订阅单独以 2 Hz 刷新，不触发草稿、导航或整个设置页的重建。
  void setDiagnosticsEnabled(bool enabled) {
    if (_disposed) return;
    _diagnosticsTimer?.cancel();
    _diagnosticsTimer = null;
    _publishDiagnostics();
    if (enabled) {
      _diagnosticsTimer = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => _publishDiagnostics(),
      );
    }
  }

  VoiceActivationDiagnostics diagnosticSnapshot() {
    final last = _lastAudio;
    return VoiceActivationDiagnostics(
      phase: phase.name,
      enabled: _enabled,
      foreground: _foreground,
      templateCount: _templates.length,
      fixedWake: usesFixedWake,
      threshold: threshold,
      packets: _packets,
      emptyPackets: _emptyPackets,
      validFrames: _validFrames,
      zeroFrames: _zeroFrames,
      rms: _rms,
      captureMaxRms: _captureMaxRms,
      aboveThresholdFrames: _aboveThresholdFrames,
      peak: _peak,
      meanAbs: _meanAbs,
      recentMaxRms: _recentRms.fold<double>(
        0,
        (maximum, value) => value > maximum ? value : maximum,
      ),
      recentAverageRms: _recentRms.isEmpty
          ? 0
          : _recentRms.reduce((sum, value) => sum + value) / _recentRms.length,
      noiseFloor: _noiseFloor,
      energyThreshold: _energyThreshold,
      speech: _speech,
      distance: _distance,
      bestDistance: _bestDistance,
      candidateHits: _candidateHits,
      wakes: _wakes,
      lastFrameAgeMs: last == null
          ? null
          : _now().difference(last).inMilliseconds,
      reason: phase == VoiceActivationPhase.listening ? _decision : status,
      lastAecStatus: _lastAecStatus,
      echoDelayEstimate: source is EchoDelayReporter
          ? (source as EchoDelayReporter).readEchoDelayEstimate()
          : null,
      echoRuntime: source is EchoRuntimeReporter
          ? (source as EchoRuntimeReporter).readEchoRuntimeState()
          : null,
      lastInputDevice: _lastInputDevice,
      lastSpeakerMatch: _lastSpeakerMatch,
      speakerReferenceStale: speakerReferenceStale,
      speakerModelChanged: _speakerModelChanged,
      enrollmentCapture: _enrollmentCapture,
      enrollmentCheck: _enrollmentCheck,
      events: List.unmodifiable(_diagnosticEvents),
    );
  }

  void _publishDiagnostics() {
    if (!_disposed) diagnostics.value = diagnosticSnapshot();
  }

  void _diagnosticEvent(String message) {
    final at = _now().toIso8601String();
    // 连续重复的同一事件只保留一条并计数，避免 16 条窗口被循环事件占满。
    if (message == _lastEventMessage && _diagnosticEvents.isNotEmpty) {
      _lastEventRepeat++;
      _diagnosticEvents.removeLast();
      _diagnosticEvents.add('$at $message（连续 $_lastEventRepeat 次）');
      return;
    }
    _lastEventMessage = message;
    _lastEventRepeat = 1;
    _diagnosticEvents.add('$at $message');
    if (_diagnosticEvents.length > 16) _diagnosticEvents.removeFirst();
  }

  /// 只在待机时重置，不改变指令录音的终点判断或打开新的麦克风。
  void resetNoiseEstimate() {
    if (phase != VoiceActivationPhase.listening) return;
    _noiseFloor = _initialNoiseFloor;
    _candidateHits = _speechFrames = _silence = 0;
    _matchSegment.clear();
    _distance = _bestDistance = null;
    _decision = '噪声估计已重置，等待唤醒词';
    _diagnosticEvent('用户重置噪声估计');
    _publishDiagnostics();
  }

  String get status => switch (phase) {
    VoiceActivationPhase.listening when _monitoringReply => '播报中，麦克风监听已开启',
    VoiceActivationPhase.listening when _continuous => '正在听写，可以直接说话',
    VoiceActivationPhase.recording when _continuous => '正在录音；停顿后自动转写',
    VoiceActivationPhase.transcribing when _continuous => '正在转写语音…',
    VoiceActivationPhase.paused when _continuous => '连续听写已暂停',
    VoiceActivationPhase.off => '唤醒监听已关闭',
    VoiceActivationPhase.starting => '正在打开麦克风…',
    VoiceActivationPhase.enrolling when naturalSample => '请读一句自然语句，然后停顿',
    VoiceActivationPhase.enrolling => '请只说一遍唤醒词，然后停顿',
    VoiceActivationPhase.listening => '正在监听唤醒词',
    VoiceActivationPhase.recording =>
      _commandOnly ? '正在录制语音指令；停顿后自动转写' : '已唤醒，请说出指令；停顿后自动转写',
    VoiceActivationPhase.transcribing => '正在上传指令并转写…',
    VoiceActivationPhase.review => '转写已完成，请检查草稿后发送',
    VoiceActivationPhase.paused => '录音或媒体播放期间暂停唤醒',
    VoiceActivationPhase.error => error ?? '语音唤醒不可用',
  };

  void _notify() {
    if (!_disposed) {
      _publishDiagnostics();
      notifyListeners();
    }
  }

  Future<void> initialize() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await loadTemplates();
      if (_disposed) return;
      if (raw != null && raw.isNotEmpty) {
        if (raw.length > 300000) throw const FormatException();
        final decoded = jsonDecode(raw);
        // version 2 是带声纹档案的格式；模型 id 不一致时只能当旧模板用，
        // 不能拿旧模型的参考向量去比新模型的特征。
        final versionedProfile = decoded is Map && decoded['version'] == 2;
        final profile = versionedProfile && decoded['model'] == speakerModelId;
        final value = versionedProfile ? decoded['wake'] : decoded;
        if (value is! List || value.length > 5) throw const FormatException();
        final parsed = value
            .map(
              (v) => WakeWordTemplate.fromJson(
                Map<String, dynamic>.from(v as Map),
              ),
            )
            .toList();
        if (profile) {
          final ref = (decoded['reference'] as List)
              .map((v) => (v as num).toDouble())
              .toList();
          if (parsed.length != 3 || decoded['preferSpeaker'] is! bool) {
            throw const FormatException();
          }
          _reference = unitSpeakerVector(ref);
          _preferSpeaker = decoded['preferSpeaker'] as bool;
          _enrollmentCapture = SpeakerCaptureInfo.fromJson(decoded['capture']);
          _enrollmentCheck = SpeakerEnrollmentCheck.fromJson(decoded['check']);
          _referenceStale =
              _enrollmentCapture == null ||
              _enrollmentCapture!.version != speakerCaptureVersion;
          _speakerModelChanged = false;
        } else {
          _reference = null;
          _enrollmentCapture = null;
          _enrollmentCheck = null;
          _referenceStale = false;
          _speakerModelChanged = versionedProfile;
          _lastSpeakerMatch = null;
        }
        _templates.addAll(parsed);
      }
    } catch (_) {
      // 将损坏模板转成设置页可操作的提示，不打印用户的本地语音特征。
      _profileLoadFailed = true;
      if (!_disposed) error = '无法读取唤醒模板，请清除后重新录制';
    }
    try {
      _preferFixedWake = await loadFixedWakePreference?.call() ?? false;
    } catch (_) {
      // 已注册的用户默认继续使用自录模板。
      _preferFixedWake = false;
    }
    try {
      _resumeOnForeground = await loadAutoResume?.call() ?? false;
    } catch (_) {
      // 偏好读失败不比模板损坏严重：退回默认关闭（不自动开麦）。
      _resumeOnForeground = false;
    }
    if (loadMuteDuringPlayback != null) {
      try {
        _muteDuringPlayback = await loadMuteDuringPlayback!();
      } catch (_) {
        // 读不到已存的隐私选择时按关麦处理。
        _muteDuringPlayback = true;
      }
    }
    if (_disposed) return;
    loaded = true;
    _notify();
  }

  Future<T> _device<T>(Future<T> Function() action) {
    final result = _deviceTail.then((_) => action());
    _deviceTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<void> enroll() async {
    await initialize();
    if (_disposed ||
        !_foreground ||
        busy ||
        _editingTemplates ||
        _manualUsers > 0 ||
        (speakerExtractor == null && _templates.length >= 5)) {
      return;
    }
    await stop();
    await _open(enrollment: true);
  }

  Future<void> setEnabled(bool value) async {
    if (!value) return stop();
    // 连续模式与唤醒监听互斥：两个订阅会同时写缓冲，设备也只能有一个流。
    if (_continuous) return;
    final requestEpoch = _epoch;
    await initialize();
    if (_disposed ||
        requestEpoch != _epoch ||
        _continuous ||
        !_foreground ||
        busy ||
        _editingTemplates ||
        !canListenForWake) {
      return;
    }
    if (_enabled) return;
    _enabled = true;
    error = null;
    if (_manualUsers > 0) {
      phase = VoiceActivationPhase.paused;
      _notify();
      return;
    }
    await _open(enrollment: false);
  }

  void setThreshold(double value) {
    threshold = value.clamp(0.02, 0.40);
    _candidateHits = 0;
    _diagnosticEvent('调整 DTW 阈值');
    _notify();
  }

  /// 从快捷入口（桌面快捷方式 / 小组件）直接录一条指令，不需要唤醒词。
  ///
  /// 与唤醒路径的区别：不走 DTW，也不要求模板；录音终点、转写、重试和草稿
  /// 消费完全复用同一套逻辑。若原本在监听，录完仍回到监听。
  Future<void> startVoiceCommand() async {
    await initialize();
    if (_disposed || !_foreground || _editingTemplates || _manualUsers > 0) {
      return;
    }
    // 连续会话优先：切到命令模式必须先显式结束连续听写。
    if (_continuous) return;
    // `starting` 可以被打断：它只代表上一次开麦还没返回（例如回前台自动恢复
    // 监听正在等 `source.start()`）。`_open` 的 epoch 会让旧续体自行退出并
    // 交还设备，所以这里若按 [busy] 直接返回，用户点了快捷入口就什么也不会
    // 发生——而那时控制器恰好正忙是常态。
    if (phase == VoiceActivationPhase.enrolling ||
        phase == VoiceActivationPhase.recording ||
        phase == VoiceActivationPhase.transcribing) {
      return;
    }
    // 先关掉可能正在运行的监听流，避免两个订阅同时写 _pending。
    try {
      await _closeAudio();
    } catch (_) {
      // 设备已经不可用；下面的 _open 会再报一次可控提示。
    }
    if (_disposed || !_foreground) return;
    await _open(enrollment: false, command: true);
  }

  /// 显式开启连续听写：只开一次采集流，每句收句后在同一流上继续监听。
  ///
  /// 与 [startVoiceCommand] 的差别：不需要唤醒词、不要求模板，也不在每句
  /// 结束后关麦；由 [pauseContinuous]/[stopContinuous] 或租约丢失结束会话。
  Future<void> startContinuousListening({
    bool Function(LocalVoiceCommand)? onLocalCommand,
  }) async {
    _replySuspended = false;
    final request = ++_continuousRequest;
    final epoch = _epoch;
    bool stale() =>
        request != _continuousRequest ||
        epoch != _epoch ||
        _disposed ||
        !_foreground ||
        _editingTemplates ||
        _manualUsers > 0;
    await initialize();
    if (stale()) {
      return;
    }
    if (_continuous) return;
    _onLocalCommand = onLocalCommand;
    _restoreWakeAfterContinuous = _enabled;
    // 唤醒词刚把相位切到 recording 时，页面才挂载并请求连续模式。此时关麦重开
    // 会丢掉用户唤醒后已经说的话，也让页面判定「无法开始」。直接把这段录音
    // 并入连续会话：本轮照常收句转写，acknowledge 后在同一流上继续听。
    //
    // transcribing / review 同理：录音已收句，只差结果或结果已到。此时重开会把
    // 正在处理的这一句挤出会话；并入后由页面按连续会话消费该结果。
    if (phase == VoiceActivationPhase.recording ||
        phase == VoiceActivationPhase.transcribing ||
        phase == VoiceActivationPhase.review) {
      _closeFixedWake();
      _continuous = true;
      _continuousIdle = false;
      _leaseLossReason = null;
      _commandOnly = false;
      _captureTick = _now();
      _captureElapsed = Duration.zero;
      _diagnosticEvent('把唤醒录音并入连续听写');
      _notify();
      return;
    }
    if (busy) return;
    try {
      await _closeAudio();
    } catch (_) {
      // 设备已不可用；下面的 _open 会给出可控提示。
    }
    if (stale()) return;
    _continuous = true;
    _continuousIdle = false;
    _leaseLossReason = null;
    _lastQuality = null;
    await _open(enrollment: false, continuous: true);
  }

  /// 用户暂停（也可由页面在空闲超时后调用）：关麦但保留连续会话与草稿。
  Future<void> pauseContinuous({String? message}) async {
    if (!_continuous) return;
    _epoch++;
    // 暂停时本句已作废。立即通知传输层中止，恢复时不再重试这段录音。
    _cancelTranscribe('暂停连续听写');
    _retryAudio = null;
    _continuousIdle = true;
    phase = VoiceActivationPhase.paused;
    error = message ?? '已暂停连续听写；草稿已保留';
    _resetAudio();
    _diagnosticEvent('连续听写暂停');
    _notify();
    try {
      await _closeAudio();
    } catch (_) {
      // 设备已不可用，续录时会重新报错。
    }
  }

  /// 从暂停恢复：重新开流，空闲预算归零。
  Future<void> resumeContinuous() async {
    if (!_continuous || _continuousIdle == false || busy) return;
    if (_disposed || !_foreground) return;
    _continuousIdle = false;
    error = null;
    await _open(enrollment: false, continuous: true);
  }

  /// 结束连续会话（草稿由页面保留）。
  ///
  /// 若进入连续模式前唤醒监听是开启的，停止后回到待唤醒（重新开麦听唤醒词），
  /// 否则用户说完一次就得再去设置里手动打开监听。手动进入连续模式（唤醒原本
  /// 关闭）则保持关闭，不擅自开麦。
  Future<void> stopContinuous() async {
    _continuousRequest++;
    if (!_continuous) return;
    final restoreWake = _restoreWakeAfterContinuous;
    _restoreWakeAfterContinuous = false;
    await stop();
    if (!restoreWake ||
        _disposed ||
        !_foreground ||
        _continuous ||
        !canListenForWake) {
      return;
    }
    await setEnabled(true);
  }

  Future<void> clearTemplates() async {
    if (_disposed || _editingTemplates) return;
    _editingTemplates = true;
    try {
      await stop();
      await saveTemplates('[]');
      if (_disposed) return;
      _profileLoadFailed = false;
      _templates.clear();
      _reference = null;
      _preferSpeaker = false;
      _enrollmentCapture = null;
      _enrollmentCheck = null;
      _referenceStale = false;
      _lastSpeakerMatch = null;
      _pendingWake.clear();
      _pendingVectors.clear();
      error = null;
    } catch (_) {
      // 保留旧模板并在设置页提示失败。
      if (!_disposed) error = '删除模板失败，请重试';
    } finally {
      _editingTemplates = false;
      _notify();
    }
  }

  Future<void> _open({
    required bool enrollment,
    bool command = false,
    bool continuous = false,
  }) async {
    if (_disposed || !_foreground) return;
    final epoch = ++_epoch;
    phase = VoiceActivationPhase.starting;
    error = null;
    transcript = null;
    _retryAudio = null;
    _resetAudio();
    _commandOnly = command;
    if (continuous) {
      _continuous = true;
      _continuousIdle = false;
      _captureElapsed = Duration.zero;
      _captureTick = _now();
    }
    _packets = _emptyPackets = _validFrames = _zeroFrames = _wakes = 0;
    _lastAudio = null;
    _rms = _captureMaxRms = 0;
    _aboveThresholdFrames = 0;
    _speech = false;
    _inputLevel = 0;
    if (!_disposed) inputLevel.value = 0;
    _silentRun = 0;
    _bestDistance = null;
    _decision = '等待有效音频帧';
    _diagnosticEvent(
      enrollment
          ? '开始录制模板'
          : command
          ? '快捷入口开始录制指令'
          : '开始监听',
    );
    final fixed =
        _enabled &&
        !continuous &&
        !_monitoringReply &&
        !enrollment &&
        usesFixedWake;
    _matchSegment.clear();
    _notify();
    try {
      await _device(() async {
        if (_disposed || epoch != _epoch) return;
        if (fixed) {
          final detector = await openFixedWakeDetector!();
          if (_disposed || epoch != _epoch) {
            detector.close();
            return;
          }
          _fixedWake = detector;
        }
        if (source case final PcmAudioEventSource eventSource) {
          _sourceEvents = eventSource.events.listen(
            (event) {
              if (_disposed || epoch != _epoch) return;
              final message = switch (event) {
                PcmAudioSourceEvent.interrupted =>
                  '麦克风被系统或音频设备切换暂停，请确认通话、蓝牙及耳机状态后重新开启',
                PcmAudioSourceEvent.stopped => '麦克风已被系统停止，请重新开启监听',
                PcmAudioSourceEvent.unsupportedFormat =>
                  '麦克风实际格式不支持 16 kHz 单声道，请切换输入设备后重新开启',
              };
              unawaited(_handleCaptureLeaseLoss(message));
            },
            onError: (Object _) {
              if (!_disposed && epoch == _epoch) {
                unawaited(_handleCaptureLeaseLoss('无法读取麦克风状态，请重新开启监听'));
              }
            },
          );
        }
        final input = source;
        final stream =
            (continuous || _monitoringReply) && input is DictationPcmAudioSource
            ? await input.startDictation()
            : await input.start();
        if (_disposed || epoch != _epoch) {
          await source.stop();
          return;
        }
        phase = enrollment
            ? VoiceActivationPhase.enrolling
            : command
            ? VoiceActivationPhase.recording
            : VoiceActivationPhase.listening;
        if (command) {
          // 指令录音从第一个完整帧开始计，命令行不需要前置缓存。
          _command = BytesBuilder(copy: false);
          _frames = _silence = _speechFrames = 0;
        }
        if (input case final PcmAudioInputInfo info) {
          _lastInputDevice = info.inputDeviceLabel;
          _diagnosticEvent(
            _lastInputDevice == null ? '输入设备：系统默认' : '输入设备：$_lastInputDevice',
          );
        }
        if (input is RecordPcmAudioSource) {
          _lastAecStatus = null;
          // 桌面端跑的是自带 WebRTC APM，不是系统 AEC：别让 probeSpeechAec 的
          // 「未请求系统 AEC」把真正启用的 AEC 说成没开。
          final desktopAec = input.readEchoRuntimeState().available
              ? AecStatus.desktopApm
              : null;
          unawaited(
            probeSpeechAec().then((status) {
              if (_disposed || epoch != _epoch) return;
              _lastAecStatus = desktopAec ?? status;
              _publishDiagnostics();
            }),
          );
        }
        final openedAt = _now();
        _subscription = stream.listen(
          (bytes) {
            if (!_disposed && epoch == _epoch && _subscription != null) {
              _accept(bytes);
            }
          },
          onError: (Object _) {
            if (epoch == _epoch) unawaited(_fail('麦克风音频中断，请检查输入设备后重新开启'));
          },
          onDone: () {
            if (epoch == _epoch && !_disposed) {
              unawaited(_fail('麦克风已停止，请重新开启监听'));
            }
          },
        );
        _watchdog = Timer.periodic(const Duration(seconds: 2), (_) {
          if (epoch == _epoch &&
              !_disposed &&
              _now().difference(_lastAudio ?? openedAt) >
                  const Duration(seconds: 5)) {
            unawaited(_fail('未收到麦克风音频，请检查输入设备后重新开启'));
          }
        });
        _notify();
      });
    } on VoicePermissionDeniedException {
      if (epoch == _epoch) {
        await _fail(
          '需要麦克风权限。${voicePermissionSettingsInstructions(currentVoicePermissionPlatform())}',
        );
      }
    } catch (_) {
      // 插件错误统一显示设备检查提示，不透传包含路径的原生错误。
      if (epoch == _epoch) {
        await _fail(
          fixed && _fixedWake == null
              ? '本地唤醒模型不可用，请重试或录制自定义唤醒词'
              : '无法打开麦克风，请检查设备和录音系统依赖',
        );
      }
    }
  }

  bool _processingReplyCommand = false;

  /// 播报结束后的回声尾时间闸：这段时间内起句的语音按回声残留丢弃。
  ///
  /// 外放停播后麦克风里仍有残余混响；桌面端没有回声消除，这段时间的音频
  /// 既不能当口令，也不能送去声纹或 ASR。
  static const Duration replyEchoTail = Duration(milliseconds: 600);

  /// 候选段的能量闸：头部 RMS 低于该值就不值得跑口令识别与声纹校验。
  ///
  /// 取数字静音底噪的两倍（安静房间约 0.001），高于它时再按噪声估计的两倍；
  /// 麦克风增益差异很大，不能用固定绝对值（正常低增益语音只有 0.0015～0.003）。
  double get _speakerEnergyFloor =>
      math.max(_voicedFloorRms * 2, _noiseFloor * 2);

  DateTime? _replyPlaybackEndedAt;
  DateTime? _utteranceOnsetAt;

  /// 回复音频真正停播时由宿主调用（播完/跳过/停止/失败/暂停）。
  ///
  /// 只记时间戳，不接触音频；`_now` 可注入，测试用假时钟推进。
  void noteReplyPlaybackEnded() {
    if (_disposed) return;
    _replyPlaybackEndedAt = _now();
  }

  /// 本句起句是否落在播报结束后的回声尾里。
  ///
  /// 播报期间起句（打断）不算：那时是用户主动说话，不是停播后的残留。
  bool _inReplyEchoTail() {
    final ended = _replyPlaybackEndedAt;
    final onset = _utteranceOnsetAt;
    if (ended == null || onset == null) return false;
    final sinceEnd = onset.difference(ended);
    return !sinceEnd.isNegative && sinceEnd < replyEchoTail;
  }

  void _resetAudio() {
    _processingReplyCommand = false;
    _utteranceOnsetAt = null;
    _pending = [];
    _preRoll.clear();
    _enrollment.clear();
    _enrollmentStarted = false;
    _enrollmentPcmFrames = 0;
    _matchSegment.clear();
    _command = BytesBuilder(copy: false);
    _frames = _silence = _speechFrames = _candidateHits = _cooldown = 0;
    _noiseFloor = _initialNoiseFloor;
    _silentRun = 0;
    _recentRms.clear();
    _peak = 0;
    _meanAbs = 0;
    _distance = null;
  }

  void _accept(Uint8List bytes) {
    if (_continuous &&
        (phase == VoiceActivationPhase.listening ||
            phase == VoiceActivationPhase.recording)) {
      _tickContinuousIdle();
      // 空闲预算耗尽：本次包不再写入缓冲，避免暂停后还残留音频。
      if (phase == VoiceActivationPhase.paused) return;
    }
    _packets++;
    if (bytes.isEmpty) {
      _emptyPackets++;
      return;
    }
    // 只有完整 20 ms 音频帧才算存活；空包/零碎字节不能续命。
    // 转写与 review 仍检查流存活，但不保留它们的音频或提取特征。
    final data = <int>[..._pending, ...bytes];
    const frameBytes = WakeWordMfcc.frameSamples * 2;
    final completeFrames = data.length ~/ frameBytes;
    if (completeFrames > 0) {
      _lastAudio = _now();
      _validFrames += completeFrames;
    }
    if (_processingReplyCommand ||
        (phase != VoiceActivationPhase.listening &&
            phase != VoiceActivationPhase.enrolling &&
            phase != VoiceActivationPhase.recording)) {
      _pending = data.sublist(completeFrames * frameBytes);
      return;
    }
    var offset = 0;
    while (offset + frameBytes <= data.length) {
      final raw = Uint8List.fromList(data.sublist(offset, offset + frameBytes));
      offset += frameBytes;
      final samples = List<double>.generate(WakeWordMfcc.frameSamples, (i) {
        var value = raw[i * 2] | (raw[i * 2 + 1] << 8);
        if (value >= 32768) value -= 65536;
        return value / 32768;
      });
      _frame(samples, raw);
      if (_processingReplyCommand) break;
      if (phase != VoiceActivationPhase.listening &&
          phase != VoiceActivationPhase.enrolling &&
          phase != VoiceActivationPhase.recording) {
        break;
      }
    }
    _pending = data.sublist(offset);
    // 转写期间不保留插件可能积压的音频。
    if (_pending.length >= frameBytes) _pending = [];
  }

  void _frame(List<double> pcm, Uint8List raw) {
    var energy = 0.0;
    var peak = 0.0;
    var absoluteSum = 0.0;
    for (final value in pcm) {
      energy += value * value;
      final absolute = value.abs();
      peak = math.max(peak, absolute);
      absoluteSum += absolute;
    }
    final rms = math.sqrt(energy / pcm.length);
    _captureMaxRms = math.max(_captureMaxRms, rms);
    _peak = peak;
    _meanAbs = absoluteSum / pcm.length;
    _recentRms.addLast(rms);
    if (_recentRms.length > 50) _recentRms.removeFirst();
    final aboveNoise = rms > _energyThreshold;
    // 按当帧门槛统计，不能用复制时的噪声估计倒推；不等于识别出人声。
    if (aboveNoise) _aboveThresholdFrames++;
    final voiced = rms > _voicedFloorRms && _hasVoicedOnset(pcm);
    // 连续模式用有声周期性而非单纯 RMS 推进 VAD；否则持续环境噪声会不断
    // 清零静音计数，让录音只能等到硬时长上限。PCM 始终原样入缓冲，不丢辅音。
    final speech =
        aboveNoise && ((!_continuous && !_monitoringReply) || voiced);
    _rms = rms;
    _speech = speech;
    // 0.25 约等于大声说话；开方后低音量也能看出波形，静音则接近 0。
    final target = math.sqrt((rms / 0.25).clamp(0.0, 1.0));
    final smoothed = math.max(target, _inputLevel * 0.72);
    if ((smoothed - _inputLevel).abs() > 0.004) {
      _inputLevel = smoothed;
      if (!_disposed) inputLevel.value = smoothed;
    }
    if (energy == 0) _zeroFrames++;
    // 非对称跟踪：低于底噪时快速下降；高于底噪时仅用无周期性（非语音）帧
    // 缓慢上浮，让持续环境噪声能抬高底噪而不被语音拉高。
    if (rms < _noiseFloor) {
      _noiseFloor = 0.9 * _noiseFloor + 0.1 * rms;
    } else if (!voiced) {
      _noiseFloor =
          (aboveNoise ? 0.995 : 0.98) * _noiseFloor +
          (aboveNoise ? 0.005 : 0.02) * rms;
    }
    if (_monitoringReply) {
      // 播报/等待期只认离线口令：缓冲与收句复用连续听写那套 VAD，但不能
      // 触发唤醒、ASR 或草稿追加（桌面端没有回声消除，外放的 TTS 会回来）。
      if (phase == VoiceActivationPhase.recording) {
        _frames++;
        _recordFrame(raw, speech);
        return;
      }
      _continuousListeningFrame(raw, speech);
      return;
    }
    _frames++;
    if (phase == VoiceActivationPhase.recording) {
      _recordFrame(raw, speech);
      return;
    }
    if (phase == VoiceActivationPhase.enrolling) {
      // 模板只收有声帧：近静音帧的倒谱方向是噪声，录进模板会以单帧代价 1
      // 永久抬高后续距离。声纹注册仍要连续原句 PCM，单独累积到 _command。
      if (speech || _enrollmentStarted) {
        _enrollmentStarted = true;
        if (speakerExtractor != null) {
          _command.add(raw);
          _enrollmentPcmFrames++;
        }
        if (speech) {
          _enrollment.add(_mfcc.extract(pcm));
          _silence = 0;
          _speechFrames++;
        } else {
          _silence++;
        }
      }
      if (_silence >= 25 && _enrollment.isNotEmpty) {
        unawaited(_saveEnrollment());
      } else if (_enrollment.length >= (naturalSample ? 425 : 175) ||
          _frames >= (naturalSample ? 550 : 400)) {
        unawaited(
          _fail(
            naturalSample
                ? '请读一句 2～8 秒的自然语句，然后停顿'
                : '录制未完成：请在安静环境中说一遍 0.4～3 秒的唤醒词，然后停顿',
          ),
        );
      }
      return;
    }
    if (_continuous) {
      _continuousListeningFrame(raw, speech);
      return;
    }
    if (_cooldown > 0) {
      _cooldown--;
      _decision = '唤醒冷却中';
      return;
    }
    final detector = _fixedWake;
    if (detector != null) {
      _decision = '正在本地检测「${FixedWakeDetector.phrase}」';
      _wakeFrames.addLast((raw, speech));
      if (_wakeFrames.length > 100) {
        // 避免慢设备累积待机音频，或在用户停止说话很久后才触发。
        unawaited(_fail('本地唤醒检测跟不上麦克风输入，请重新开启或使用自录模板'));
      } else if (!_decodingWake && _wakeFrames.length >= 4) {
        unawaited(_detectFixedWake(detector));
      }
      return;
    }
    _preRoll.addLast(raw);
    if (_preRoll.length > 10) _preRoll.removeFirst();
    if (speech) {
      _speechFrames++;
      _silence = 0;
    } else if (++_silence >= 25) {
      _speechFrames = 0;
      _matchSegment.clear();
      _candidateHits = 0;
    }
    _silentRun = rms < _nearSilentRms ? _silentRun + 1 : 0;
    // 静音/停顿帧不进入匹配：近静音帧的倒谱方向是噪声，单帧代价接近 1，
    // 一句话中间多几十毫秒停顿就能把平均距离抬过阈值。
    final matched = speech && _matchSegmentFrame(_mfcc.extract(pcm));
    // 待机时绝大多数帧是静音：把「安静待机」和「采集近乎静音」分开，否则
    // 面板会长期挂着一条看起来像报错的判定，把用户引向无用的灵敏度调整。
    _decision = matched
        ? '模板已匹配，正在确认'
        : !speech
        ? (energy == 0
              ? '输入为全零帧，请检查麦克风或系统隐私开关'
              : _silentRun >= _nearSilentFrames
              ? '麦克风输入近乎静音，请检查输入路由、系统麦克风开关或其他应用占用'
              : '待机中，等待唤醒词')
        : _distance != null
        ? '模板距离未通过阈值'
        : '等待完整短语的有效匹配路径';
    // 距离只在有声帧上、按整段 CMVN 计算，阈值就是界面上的匹配灵敏度：
    // 本段已有至少 200 ms 有声且距离过阈值即可确认。旧实现额外要求「5 帧内
    // 命中两帧或阈值一半的强匹配」，会让滑块显示的阈值比实际门槛严一倍。
    if (!matched || _speechFrames < 10) {
      return;
    }
    _beginWake('模板匹配确认，开始指令录音');
  }

  /// 追加一帧有声倒谱；满足长度与步长条件时对整段做 CMVN 后重跑 DTW。
  /// 返回本段是否已出现距离不超过阈值的完整模板匹配。
  bool _matchSegmentFrame(List<double> rawFeatures) {
    _matchSegment.add(rawFeatures);
    if (_templates.isEmpty) return false;
    var shortest = _templates.first.frames.length;
    var longest = shortest;
    for (final template in _templates) {
      final frames = template.frames.length;
      if (frames < shortest) shortest = frames;
      if (frames > longest) longest = frames;
    }
    final minFrames = (shortest * 0.6).floor();
    final maxFrames = (longest * 1.7).ceil();
    // 超过最长模板允许的时长后，旧帧不再可能落在任何路径里，滑窗丢弃。
    if (_matchSegment.length > maxFrames) {
      _matchSegment.removeRange(0, _matchSegment.length - maxFrames);
    }
    final length = _matchSegment.length;
    if (length < minFrames) return false;
    // 整段均值每帧都在变，重算才准确；长模板按步长降低重算频率，步长上限
    // 仍在 [_preRoll] 的覆盖范围内。
    final stride = math.min(_maxMatchStride, math.max(1, longest ~/ 50));
    if (length != minFrames && (length - minFrames) % stride != 0) {
      return false;
    }
    final features = _normalizeSegment((shortest + longest) ~/ 2);
    final matcher = WakeWordMatcher(List.of(_templates));
    var best = double.infinity;
    var last = double.infinity;
    for (final frame in features) {
      matcher.add(frame, threshold: threshold);
      last = matcher.lastDistance;
      if (last < best) best = last;
    }
    _distance = last.isFinite ? last : null;
    if (best.isFinite) {
      _bestDistance = math.min(_bestDistance ?? double.infinity, best);
    }
    if (best > threshold) return false;
    _candidateHits++;
    return true;
  }

  /// 用最近 [window] 帧（约一个模板时长）的均值做 CMVN。
  /// 用整段均值时，同段内短语之前的其它声音（稳定环境声、电视）会把均值拉偏；
  /// 只用最近一段则不会，同时保留对信道与噪声的抵消。
  List<List<double>> _normalizeSegment(int window) {
    final start = math.max(0, _matchSegment.length - window);
    final mean = WakeWordFeatures.mean(_matchSegment.sublist(start));
    return [
      for (final frame in _matchSegment)
        WakeWordFeatures.normalizeFrame(frame, mean),
    ];
  }

  void _recordFrame(Uint8List raw, bool speech) {
    _command.add(raw);
    if (speech) {
      _speechFrames++;
      _silence = 0;
      // 有声视为活动：连续模式空闲预算归零。
      _captureElapsed = Duration.zero;
    } else {
      _silence++;
    }
    final silenceLimit = _continuous ? continuousConfig.silenceFrames : 60;
    final maxLimit = _continuous ? continuousConfig.maxFrames : 3000;
    final noSpeechLimit = _continuous ? continuousConfig.noSpeechFrames : 400;
    // 连续/播报模式都允许短句在 5 帧（100 ms）后收句；起句阶段的
    // pre-roll 语音帧已计入 _speechFrames，不能再要求录音阶段额外凑 200 ms。
    final hasSpeech = _continuous || _monitoringReply || _speechFrames >= 5;
    if ((hasSpeech && _silence >= silenceLimit) || _frames >= maxLimit) {
      unawaited(finishRecording());
    } else if (noSpeechLimit > 0 &&
        _speechFrames < 10 &&
        _frames >= noSpeechLimit) {
      _returnToListening(
        _continuous ? '未听到完整语音，$_retrySpeechHint' : '未听到完整指令，$_retrySpeechHint',
      );
    }
  }

  Future<void> _detectFixedWake(FixedWakeDetector detector) async {
    _decodingWake = true;
    try {
      while (_wakeFrames.length >= 4) {
        final batch = BytesBuilder(copy: false);
        for (var i = 0; i < 4; i++) {
          final (frame, _) = _wakeFrames.removeFirst();
          batch.add(frame);
          // 模型按 320 ms 步长输出并需要右侧上下文，保留最后 600 ms。
          _preRoll.addLast(frame);
          if (_preRoll.length > 30) _preRoll.removeFirst();
        }
        final hit = await detector.detect(batch.takeBytes());
        if (_fixedWake != detector || phase != VoiceActivationPhase.listening) {
          return;
        }
        if (hit) {
          final tail = _wakeFrames.toList();
          _wakeFrames.clear();
          _beginWake('固定唤醒词已命中，开始指令录音');
          // 推理期间收到的后续帧仍属于第一条指令，照常计入录音端点。
          for (final (frame, speech) in tail) {
            if (phase != VoiceActivationPhase.recording) break;
            _frames++;
            _recordFrame(frame, speech);
          }
          return;
        }
      }
    } catch (_) {
      // 当前监听失败会关麦并显示原因，已结束的会话无需再次提示。
      if (_fixedWake == detector) await _fail('本地唤醒检测中断，请重新开启监听');
    } finally {
      if (_fixedWake == detector) _decodingWake = false;
    }
  }

  void _beginWake(String event) {
    _wakes++;
    _commandOnly = false;
    _decision = '已唤醒';
    _diagnosticEvent(event);
    _utteranceOnsetAt = _now();
    phase = VoiceActivationPhase.recording;
    _command = BytesBuilder(copy: false);
    // 带入检测延迟期间已经说出的正文开头。
    for (final chunk in _preRoll) {
      _command.add(chunk);
    }
    _preRoll.clear();
    _frames = _silence = _speechFrames = 0;
    _notify();
    final epoch = _epoch;
    unawaited(
      onWake().catchError((Object _) {
        if (!_disposed && epoch == _epoch) {
          _diagnosticEvent('打开快速输入页失败');
          error = '无法打开语音输入页，请从快速输入入口打开';
          _notify();
        }
      }),
    );
  }

  /// 连续模式下的空闲累计：只在采集态推进，处理/暂停不计时。
  void _tickContinuousIdle() {
    final now = _now();
    final previous = _captureTick;
    _captureTick = now;
    if (previous == null) return;
    final delta = now.difference(previous);
    if (delta <= Duration.zero) return;
    _captureElapsed += delta;
    if (_captureElapsed >= continuousConfig.idleTimeout) {
      unawaited(_pauseContinuousForIdle());
    }
  }

  /// 轻量起声筛选，不是声纹验证。16 kHz / 20 ms 帧经四点平均降采样，
  /// 在 80–500 Hz 基频范围查找周期性；白噪声和孤立脉冲通常无稳定周期。
  /// 去均值避免直流偏置被误认作周期。连续模式用它判断起录与收句静音，
  /// 原始帧仍完整保留，不会裁掉清辅音。
  static bool _hasVoicedOnset(List<double> pcm) {
    final frame = Float64List(pcm.length ~/ 4);
    var sum = 0.0;
    for (var i = 0; i < frame.length; i++) {
      final j = i * 4;
      final v = (pcm[j] + pcm[j + 1] + pcm[j + 2] + pcm[j + 3]) / 4;
      frame[i] = v;
      sum += v;
    }
    final mean = sum / frame.length;
    for (var i = 0; i < frame.length; i++) {
      frame[i] -= mean;
    }
    for (var lag = 8; lag <= 50; lag++) {
      var xy = 0.0, xx = 0.0, yy = 0.0;
      for (var i = lag; i < frame.length; i++) {
        final x = frame[i], y = frame[i - lag];
        xy += x * y;
        xx += x * x;
        yy += y * y;
      }
      if (xy > 0 && xy * xy > 0.49 * xx * yy) return true;
    }
    return false;
  }

  /// 连续监听中不跑唤醒词匹配；pre-roll 覆盖起声检测延迟。
  void _continuousListeningFrame(Uint8List raw, bool speech) {
    _preRoll.addLast(raw);
    while (_preRoll.length > continuousConfig.preRollFrames) {
      _preRoll.removeFirst();
    }
    if (_cooldown > 0) {
      _cooldown--;
      _decision = '等待下一句';
      return;
    }
    if (speech) {
      _speechFrames++;
      _silence = 0;
      _captureElapsed = Duration.zero;
    } else if (++_silence >= 2) {
      _speechFrames = 0;
    }
    _decision = speech ? '听到声音，准备收句' : '等待说话';
    if (speech && _speechFrames >= 5) _startContinuousUtterance();
  }

  void _startContinuousUtterance() {
    speakerNotice = null;
    _utteranceOnsetAt = _now();
    phase = VoiceActivationPhase.recording;
    _command = BytesBuilder(copy: false);
    for (final chunk in _preRoll) {
      _command.add(chunk);
    }
    _preRoll.clear();
    // 起句检测期间累计的有效帧属于当前短命令，保留它们，避免「发送」等
    // 短口令在进入 recording 后重新计数而被误判为太短。
    _frames = _silence = 0;
    _diagnosticEvent('连续听写开始收句');
    _notify();
  }

  /// 从完整 PCM 统计一次采集的质量元数据。
  ///
  /// 用最终字节重算，而不是逐帧增量：pre-roll 帧也算入本句，增量计数会漏掉
  /// 它们，导致时长/全零比例偏小。
  VoiceCaptureQuality _measureQuality(Uint8List pcm) {
    const frameSamples = WakeWordMfcc.frameSamples;
    final frames = pcm.length ~/ (frameSamples * 2);
    if (frames == 0) {
      return const VoiceCaptureQuality(
        durationMs: 0,
        zeroRatio: 0,
        clippedRatio: 0,
        meanRms: 0,
      );
    }
    var zeroFrames = 0;
    var clippedFrames = 0;
    var rmsSum = 0.0;
    for (var frame = 0; frame < frames; frame++) {
      var energy = 0.0;
      var allZero = true;
      var clipped = false;
      for (var i = 0; i < frameSamples; i++) {
        final offset = (frame * frameSamples + i) * 2;
        var value = pcm[offset] | (pcm[offset + 1] << 8);
        if (value >= 32768) value -= 65536;
        final sample = value / 32768.0;
        energy += sample * sample;
        if (value != 0) allZero = false;
        if (sample.abs() >= 0.985) clipped = true;
      }
      if (allZero) zeroFrames++;
      if (clipped) clippedFrames++;
      rmsSum += math.sqrt(energy / frameSamples);
    }
    return VoiceCaptureQuality(
      durationMs: frames * 20,
      zeroRatio: zeroFrames / frames,
      clippedRatio: clippedFrames / frames,
      meanRms: rmsSum / frames,
    );
  }

  Future<void> _pauseContinuousForIdle() async {
    if (!_continuous || _disposed) return;
    if (phase != VoiceActivationPhase.listening &&
        phase != VoiceActivationPhase.recording) {
      return;
    }
    _epoch++;
    _continuousIdle = true;
    phase = VoiceActivationPhase.paused;
    error = '长时间没有说话，已暂停；草稿已保留';
    _resetAudio();
    _diagnosticEvent('连续听写空闲超时，暂停采集');
    _notify();
    try {
      await _closeAudio();
    } catch (_) {
      // 设备已不可用；恢复时会重新报错。
    }
  }

  /// 采集租约丢失：结束连续会话，不自动开麦续录。
  Future<void> _handleCaptureLeaseLoss(String message) async {
    if (_continuous || _monitoringReply) {
      _leaseLossReason = message;
      leaseLossRevision++;
      _continuous = false;
      _monitoringReply = false;
      _continuousIdle = false;
      _diagnosticEvent('采集租约丢失，连续会话结束');
    }
    await _fail(message);
  }

  /// 转写已消费：同一采集流上重置缓冲，回到监听（不关麦）。
  void _resumeContinuousCapture() {
    _command = BytesBuilder(copy: false);
    _utteranceOnsetAt = null;
    _preRoll.clear();
    _pending = [];
    _retryAudio = null;
    _frames = _silence = _speechFrames = _candidateHits = _cooldown = 0;
    // 处理耗时不计入空闲预算。
    _captureTick = _now();
    _captureElapsed = Duration.zero;
    phase = VoiceActivationPhase.listening;
    _inputLevel = 0;
    if (!_disposed) inputLevel.value = 0;
    error = null;
    _diagnosticEvent(_monitoringReply ? '继续播报监听' : '回到连续听写');
    _notify();
  }

  Future<void> _saveEnrollment() async {
    final epoch = _epoch;
    // 只含录到的有声帧，无需再裁尾；与监听共用同一套 CMVN。
    final features = WakeWordFeatures.normalize(_enrollment);
    if (_speechFrames < (naturalSample ? 65 : 15) ||
        features.length < 20 ||
        features.length > (naturalSample ? 400 : 150)) {
      await _fail(
        naturalSample ? '请用正常音量读一句完整的话（约 2～8 秒）' : '唤醒词太短或太长，请录制 0.4～3 秒的短语',
      );
      return;
    }
    _editingTemplates = true;
    phase = VoiceActivationPhase.starting;
    _notify();
    final extractor = speakerExtractor;
    final rawPcm = extractor == null
        ? null
        : Uint8List.sublistView(
            _command.takeBytes(),
            0,
            math.max(0, _enrollmentPcmFrames - _silence) *
                WakeWordMfcc.frameSamples *
                2,
          );
    // 注册与校验共用同一套首尾静音裁剪，避免两边送入声纹模型的输入分布不同。
    final segment = rawPcm == null ? null : prepareSpeakerPcm(rawPcm);
    final next = extractor == null
        ? [..._templates, WakeWordTemplate(features)]
        : naturalSample
        ? [..._pendingWake]
        : [..._pendingWake, WakeWordTemplate(features)];
    try {
      // 先关闭采集再持久化，录制按钮不会留下后台录音。
      await _closeAudio();
      if (_disposed || epoch != _epoch) return;
      if (extractor != null) {
        if (segment!.pcm.isEmpty) {
          if (epoch == _epoch) await _fail('未检测到有效语音，请重试');
          return;
        }
        final vector = unitSpeakerVector(await extractor(segment.pcm));
        if (_disposed || epoch != _epoch) return;
        if (!naturalSample) {
          _pendingWake.add(next.last);
          _pendingVectors.add(vector);
          _resetAudio();
          phase = VoiceActivationPhase.off;
          return;
        }
        final ref = unitSpeakerVector(
          List.generate(
            vector.length,
            (i) =>
                vector[i] +
                _pendingVectors.fold<double>(0, (s, v) => s + v[i]) /
                    _pendingVectors.length,
          ),
        );
        final check = buildSpeakerEnrollmentCheck(
          wakeVectors: _pendingVectors,
          naturalVector: vector,
          reference: ref,
        );
        final capture = SpeakerCaptureInfo(
          version: speakerCaptureVersion,
          enrolledAt: _now(),
          inputDevice: _lastInputDevice,
          aecStatus: _lastAecStatus,
        );
        await saveTemplates(
          _profile(next, ref, _preferSpeaker, capture: capture, check: check),
        );
        if (_disposed) return;
        _reference = ref;
        _enrollmentCapture = capture;
        _enrollmentCheck = check;
        _referenceStale = false;
        _speakerModelChanged = false;
        _pendingWake.clear();
        _pendingVectors.clear();
        _diagnosticEvent('注册自检：${check.summary}');
      } else {
        await saveTemplates(jsonEncode(next.map((t) => t.toJson()).toList()));
      }
      if (_disposed) return;
      _profileLoadFailed = false;
      _templates
        ..clear()
        ..addAll(next);
      if (epoch == _epoch) {
        _resetAudio();
        phase = VoiceActivationPhase.off;
      }
    } catch (_) {
      // 保存失败通过状态提示用户，不在日志中记录模板内容。
      if (epoch == _epoch) await _fail('保存唤醒模板失败，请重试');
    } finally {
      _editingTemplates = false;
      _command = BytesBuilder(copy: false);
      _notify();
    }
  }

  Future<void> finishRecording() async {
    if (phase != VoiceActivationPhase.recording || _processingReplyCommand) {
      return;
    }
    if (_speechFrames < 5) {
      _returnToListening(
        _continuous ? '语音太短，$_retrySpeechHint' : '指令太短，$_retrySpeechHint',
      );
      return;
    }
    // 播报刚停 600 ms 内起句的语音可能是外放回声尾：整句丢弃，不跑口令、
    // 声纹或 ASR。
    if (_inReplyEchoTail()) {
      _diagnosticEvent('播报结束后 ${replyEchoTail.inMilliseconds} ms 内起句，按回声尾丢弃');
      _returnToListening('刚结束播报，这句没有收录；请再说一次');
      return;
    }
    if (_monitoringReply) {
      await _finishReplyCommand();
      return;
    }
    var pcm = _command.takeBytes();
    // 保留 200 ms 尾部上下文，移除长静音/非语音尾巴，减少 ASR 杂字并让短口令
    // 尽量留在本地识别的 3 秒预算内。_silence 是连续末尾非语音帧数。
    const tailContextFrames = 10;
    const frameBytes = WakeWordMfcc.frameSamples * 2;
    final trimFrames = _silence > tailContextFrames
        ? _silence - tailContextFrames
        : 0;
    if (trimFrames > 0) {
      pcm = Uint8List.sublistView(pcm, 0, pcm.length - trimFrames * frameBytes);
    }
    pcm = trimSpeechPcm16(pcm);
    _lastQuality = _measureQuality(pcm);
    // 收句后立即丢弃缓冲：转写期间的插件音频不能成为下一句的 pre-roll。
    _preRoll.clear();
    _pending = [];
    _retryAudio = _wav(pcm);
    await retryTranscription();
  }

  /// 播报/等待期收句：只跑离线口令，失败也绝不交给 ASR。
  ///
  /// 超过三秒的录音直接当「没在说口令」丢掉：这种长度不是口令，而把它送去
  /// 转写就会把外放的 TTS 当成用户输入（桌面端没有回声消除）。
  Future<void> _finishReplyCommand() async {
    // 收句后推理期间只维护流的存活状态，避免后续静音帧重复收句。
    _processingReplyCommand = true;
    var pcm = _command.takeBytes();
    const tailContextFrames = 10;
    const frameBytes = WakeWordMfcc.frameSamples * 2;
    final trimFrames = _silence > tailContextFrames
        ? _silence - tailContextFrames
        : 0;
    if (trimFrames > 0) {
      pcm = Uint8List.sublistView(pcm, 0, pcm.length - trimFrames * frameBytes);
    }
    pcm = trimSpeechPcm16(pcm);
    _preRoll.clear();
    _pending = [];
    _retryAudio = null;
    final epoch = _epoch;
    // 能量闸：播报期的外放回声尾与远处噪声电平低于自适应门槛；只有确实有人
    // 在麦克风近处说话才值得跑口令识别与声纹校验。
    final segment = prepareSpeakerPcm(pcm);
    if (segment.pcm.isEmpty || segment.headRms < _speakerEnergyFloor) {
      _processingReplyCommand = false;
      _diagnosticEvent('播报期口令能量不足，按环境声忽略');
      _onIgnoredUtterance?.call();
      if (_disposed || epoch != _epoch || !_monitoringReply) return;
      _resumeContinuousCapture();
      return;
    }
    const maxCommandPcmBytes = 3 * WakeWordMfcc.sampleRate * 2;
    final recognize = recognizeLocalCommand;
    LocalVoiceCommand? command;
    if (recognize != null &&
        pcm.isNotEmpty &&
        pcm.length <= maxCommandPcmBytes) {
      try {
        command = await recognize(pcm)
            .timeout(const Duration(milliseconds: 1500));
      } catch (_) {
        // 本地模型不可用时宁可当没听懂，也不能回退到 ASR。
        command = null;
      }
    }
    if (_disposed || epoch != _epoch || !_monitoringReply) return;
    // 仅对命中的口令提取声纹，避免为每段外放运行声纹模型。
    if (command != null && _preferSpeaker) {
      final result = await _verifySpeaker(pcm).timeout(
        const Duration(seconds: 1),
        onTimeout: () =>
            const SpeakerMatchResult(matched: false, failure: '声纹校验超时'),
      );
      if (_disposed || epoch != _epoch || !_monitoringReply) return;
      _recordSpeakerMatch('回复口令', result);
      if (!result.matched) command = null;
    }
    _processingReplyCommand = false;
    final consume = _onLocalCommand;
    if (command == null || consume == null || !consume(command)) {
      _onIgnoredUtterance?.call();
    }
    // 消费「停止」时回调会同步关闭监听，不能再把状态改回 listening。
    if (_disposed || epoch != _epoch || !_monitoringReply) return;
    _resumeContinuousCapture();
    _diagnosticEvent('播报监听继续等待口令');
  }

  Future<SpeakerMatchResult> _verifySpeaker(Uint8List pcm) async {
    final reference = _reference;
    final extract = speakerExtractor;
    if (reference == null || extract == null) {
      return const SpeakerMatchResult(matched: false, failure: '声纹未注册或提取器不可用');
    }
    try {
      final segment = prepareSpeakerPcm(pcm);
      if (segment.pcm.isEmpty) {
        return const SpeakerMatchResult(matched: false, failure: '全静音');
      }
      final vector = await extract(segment.pcm);
      return judgeSpeaker(
        similarity: speakerSimilarity(reference, vector),
        voicedDuration: segment.voicedDuration,
      );
    } catch (_) {
      // 声纹提取失败按「未匹配」处理：不放行，也不中断听写。
      return const SpeakerMatchResult(matched: false, failure: '声纹提取失败');
    }
  }

  /// 只记录结果摘要（数值与状态），不记音频或向量。
  void _recordSpeakerMatch(String stage, SpeakerMatchResult result) {
    _lastSpeakerMatch = result;
    _diagnosticEvent('$stage声纹：${result.summary}');
    _publishDiagnostics();
  }

  Future<void> retryTranscription() async {
    final audio = _retryAudio;
    if (_disposed ||
        audio == null ||
        phase == VoiceActivationPhase.transcribing) {
      return;
    }
    final epoch = _epoch;
    phase = VoiceActivationPhase.transcribing;
    _inputLevel = 0;
    if (!_disposed) inputLevel.value = 0;
    error = null;
    // 新的一次请求：先把上一次（若还挂着）的取消信号收掉，避免两个信号并存。
    _transcribeSignal?.cancel('开始新的转写');
    final signal = CancelSignal();
    _transcribeSignal = signal;
    _diagnosticEvent('开始指令转写');
    _notify();
    try {
      if (_preferSpeaker && (_continuous || !_commandOnly)) {
        // 这是已经通过本地命令识别的短口令；不再额外要求 500 ms 的
        // _speechFrames，声纹提取器本身按有效时长选择阈值。
        final result = await _verifySpeaker(Uint8List.sublistView(audio, 44));
        if (_disposed || epoch != _epoch || signal.isCancelled) return;
        _recordSpeakerMatch('听写', result);
        if (!result.matched) {
          _transcribeSignal = null;
          speakerNotice = result.insufficient
              ? '语音太短，未能确认是本人；本句未上传或发送，请再说一次'
              : '未能确认是本人，本句未上传或发送；请再说一次';
          _returnToListening(speakerNotice);
          return;
        }
      }
      speakerNotice = null;
      final recognize = recognizeLocalCommand;
      final consume = _onLocalCommand;
      // 三秒预算包含起声前的缓冲和收句静音；长录音直接交给完整转写。
      const maxCommandPcmBytes = 3 * WakeWordMfcc.sampleRate * 2;
      if (_continuous &&
          consume != null &&
          recognize != null &&
          audio.length - 44 <= maxCommandPcmBytes) {
        LocalVoiceCommand? command;
        try {
          command = await recognize(Uint8List.sublistView(audio, 44))
              .timeout(const Duration(milliseconds: 1500));
        } catch (_) {
          // 本地设备或模型不可用时，原录音仍可交给已有 ASR。
          _diagnosticEvent('本地口令识别不可用');
        }
        if (_disposed || epoch != _epoch || signal.isCancelled) return;
        if (command != null && consume(command)) {
          if (identical(_transcribeSignal, signal)) _transcribeSignal = null;
          if (identical(_retryAudio, audio)) _retryAudio = null;
          // 暂停等动作可能已同步收回采集资格。
          if (!_disposed && epoch == _epoch && !signal.isCancelled) {
            _resumeContinuousCapture();
          }
          return;
        }
      }
      final recording = VoiceRecording(
        bytes: audio,
        filename: 'voice.wav',
        contentType: 'audio/wav',
      );
      final cancellable = transcribeCancellable;
      final text =
          (cancellable != null
                  ? await cancellable(recording, signal)
                  : await transcribe(recording))
              .trim();
      if (_disposed || epoch != _epoch || signal.isCancelled) return;
      if (identical(_transcribeSignal, signal)) _transcribeSignal = null;
      // 空文本也是已完成的一句，交给页面按「没听清」消费后恢复监听；
      // 不保留相同音频反复重试，也不把它误报成网络或配置故障。
      transcript = text;
      transcriptRevision++;
      _retryAudio = null;
      error = text.isEmpty ? '没有听清这一句，请重说' : null;
      phase = VoiceActivationPhase.review;
      _diagnosticEvent(text.isEmpty ? '未识别到语音，等待继续听写' : '转写完成，等待草稿消费');
      _notify();
    } catch (_) {
      // 音频留在有界内存中供重试，错误在语音面板内展示。
      if (identical(_transcribeSignal, signal)) _transcribeSignal = null;
      if (_disposed || epoch != _epoch || signal.isCancelled) return;
      error = '转写失败，请检查网络和服务端语音配置后重试，或取消录音';
      phase = VoiceActivationPhase.error;
      _diagnosticEvent('指令转写失败，等待重试或取消');
      _notify();
    }
  }

  bool get canRetry =>
      _retryAudio != null && phase == VoiceActivationPhase.error;

  /// 丢弃本次结果但**不结束**当前采集会话。
  ///
  /// 与 [acknowledgeTranscript] 的区别是收尾方式：那个把相位打回监听/关闭，
  /// 用于「这条结果已经变成草稿」；这里只清掉结果，用于「同一条会话还要继续
  /// 录」（如语音命令的「重录」）——若也走 acknowledge，相位会先落到 `off`
  /// 再重新开麦，这段时间页面无从判断是「用户要重录」还是「录音自然结束」。
  ///
  /// 不清 `transcriptRevision`：页面已处理该版本，重复消费由调用方负责。
  void discardTranscript() {
    if (transcript == null) return;
    transcript = null;
    _notify();
  }

  /// 草稿已消费后再恢复采集，避免页面尚未显示时被下一句覆盖。
  void acknowledgeTranscript(int revision) {
    if (revision != transcriptRevision ||
        phase != VoiceActivationPhase.review) {
      return;
    }
    transcript = null;
    if (_continuous) {
      _resumeContinuousCapture();
      return;
    }
    _returnToListening();
  }

  void cancelRecording() {
    if (phase == VoiceActivationPhase.transcribing) {
      // 转写中取消：先中止请求，再回到可继续听的相位。
      _cancelTranscribe('用户取消本次语音');
      _retryAudio = null;
      _returnToListening('录音已取消');
      return;
    }
    if (phase == VoiceActivationPhase.recording || canRetry) {
      _returnToListening('录音已取消');
    }
  }

  void _returnToListening([String? message]) {
    if (_continuous || _monitoringReply) {
      // 没拿到结果（无语音/太短/取消）：同一条流继续听，关麦由会话控制。
      _command = BytesBuilder(copy: false);
      _utteranceOnsetAt = null;
      _retryAudio = null;
      _preRoll.clear();
      _pending = [];
      _matchSegment.clear();
      _frames = _silence = _speechFrames = _candidateHits = 0;
      _captureTick = _now();
      if (phase != VoiceActivationPhase.paused) {
        phase = VoiceActivationPhase.listening;
      }
      _inputLevel = 0;
      if (!_disposed) inputLevel.value = 0;
      error = message;
      _notify();
      return;
    }
    // 快捷入口不是监听会话：结束时必须关麦，否则「录完一条指令」会留下
    // 一个永远不会再用的麦克风占用（用户看到持续录音提示）。
    final closeDevice = _commandOnly && !_enabled;
    _commandOnly = false;
    _command = BytesBuilder(copy: false);
    _retryAudio = null;
    _matchSegment.clear();
    _preRoll.clear();
    _cooldown = 75;
    _frames = _silence = _speechFrames = _candidateHits = 0;
    phase = _enabled
        ? VoiceActivationPhase.listening
        : VoiceActivationPhase.off;
    error = message;
    _diagnosticEvent(_enabled ? '返回唤醒监听，进入冷却' : '返回关闭状态');
    _notify();
    if (closeDevice) {
      unawaited(_closeAudio().catchError((Object _) {}));
    }
  }

  Future<void> pauseForManualRecording({bool forHandsFreeReply = false}) async {
    if (_disposed) return;
    if (forHandsFreeReply && (_monitoringReply || _replySuspended)) {
      // 本页免手播报共享监听；监听没开起来（降级成只播不采）时同样只借租约，
      // 不能把「自己的播报」当成外来占用而把本轮回复停掉（§11.30）。
      _manualUsers++;
      return;
    }
    // 本页回复已经显式关麦，允许它暂借设备；其他媒体/录音撤销自动续听资格。
    if (_continuous ||
        _monitoringReply ||
        (_replySuspended && !forHandsFreeReply)) {
      _monitoringReply = false;
      _replySuspended = false;
      _onLocalCommand = null;
      _onIgnoredUtterance = null;
      _leaseLossReason = '录音或媒体播放占用麦克风，连续听写已结束';
      leaseLossRevision++;
      _continuous = false;
      _continuousIdle = false;
      _diagnosticEvent('采集租约转交手动录音，连续会话结束');
    }
    _manualUsers++;
    _epoch++;
    _cancelTranscribe('设备被手动录音占用，取消在途转写');
    transcript = null;
    _retryAudio = null;
    _resetAudio();
    _diagnosticEvent('录音或媒体播放占用麦克风，暂停唤醒');
    phase = VoiceActivationPhase.paused;
    _notify();
    // 不在 await 后恢复开关，用户在设备关闭期间按「停止」仍然有效。
    try {
      await _closeAudio();
    } catch (_) {
      // 手动录音将自行报告设备错误；唤醒订阅已经取消。
    }
  }

  Future<void> resumeAfterManualRecording() async {
    if (_manualUsers == 0) return;
    _manualUsers--;
    if (_disposed || _manualUsers > 0 || _monitoringReply) return;
    if (_enabled) {
      await _open(enrollment: false);
    } else {
      phase = VoiceActivationPhase.off;
      _notify();
    }
  }

  /// 中止在途转写请求（停止、切后台、设备抢占、离页、离账号都走它）。
  ///
  /// 只发取消信号：结果是否迟到仍由 `_epoch` 判定，两者互补——信号让服务端
  /// 请求尽快结束（不白等 90/120 秒），epoch 保证迟到的字节不会变成草稿。
  void _cancelTranscribe([String? reason]) {
    final signal = _transcribeSignal;
    _transcribeSignal = null;
    if (signal == null || signal.isCancelled) return;
    _diagnosticEvent('取消在途转写');
    signal.cancel(reason ?? '采集已结束');
  }

  void _closeFixedWake() {
    final detector = _fixedWake;
    _fixedWake = null;
    _wakeFrames.clear();
    _decodingWake = false;
    detector?.close();
  }

  Future<void> _closeAudio() {
    _closeFixedWake();
    _watchdog?.cancel();
    _watchdog = null;
    final subscription = _subscription;
    final events = _sourceEvents;
    _subscription = null;
    _sourceEvents = null;
    return _device(() async {
      await events?.cancel();
      await subscription?.cancel();
      await source.stop();
    });
  }

  Future<void> stop() => _stopCapture();

  Future<void> _stopCapture({bool forReply = false}) async {
    speakerNotice = null;
    _onLocalCommand = null;
    _onIgnoredUtterance = null;
    _monitoringReply = false;
    _replySuspended = forReply;
    _epoch++;
    _cancelTranscribe('停止采集，取消在途转写');
    _enabled = false;
    _continuous = false;
    _continuousIdle = false;
    _captureTick = null;
    _captureElapsed = Duration.zero;
    transcript = null;
    _retryAudio = null;
    phase = VoiceActivationPhase.off;
    _inputLevel = 0;
    if (!_disposed) inputLevel.value = 0;
    _resetAudio();
    _diagnosticEvent('监听与录音已停止');
    _notify();
    try {
      await _closeAudio();
    } catch (_) {
      // 本轮回复须确认设备实际关闭；失败交宿主处理，不能冒充已经关麦。
      if (forReply) {
        _replySuspended = false;
        rethrow;
      }
      /* 仍然清掉本地监听与录音 */
    }
  }

  Future<void> _fail(String message) async {
    // 这里只接受本文件固定的提示，不接收原生错误或用户内容。
    // 只有**已经在收音频**的监听丢了才算「采集租约丢失」；首次打开就失败由
    // 调用方在 await 上直接处理，否则页面会把「自己开不出麦」误判成
    // 「别人抢了麦」，连整轮回复一起停掉（§11.30）。
    if (_monitoringReply && _subscription != null) {
      _leaseLossReason = message;
      leaseLossRevision++;
    }
    _diagnosticEvent(message);
    final epoch = _epoch + 1;
    await stop();
    if (_disposed || epoch != _epoch) return;
    error = message;
    phase = VoiceActivationPhase.error;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    // 停止采集是异步的（要串行关设备）；看门狗必须同步取消，否则宿主在
    // 同一个测试/生命周期里销毁控制器后仍会留下 pending timer。
    _watchdog?.cancel();
    _watchdog = null;
    _diagnosticsTimer?.cancel();
    diagnostics.dispose();
    inputLevel.dispose();
    unawaited(stop().then((_) => _device(source.dispose)));
    super.dispose();
  }

  static Uint8List _wav(Uint8List pcm) {
    final bytes = Uint8List(44 + pcm.length);
    final data = ByteData.sublistView(bytes);
    bytes.setRange(0, 4, ascii.encode('RIFF'));
    data.setUint32(4, 36 + pcm.length, Endian.little);
    bytes.setRange(8, 16, ascii.encode('WAVEfmt '));
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, WakeWordMfcc.sampleRate, Endian.little);
    data.setUint32(28, WakeWordMfcc.sampleRate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    bytes.setRange(36, 40, ascii.encode('data'));
    data.setUint32(40, pcm.length, Endian.little);
    bytes.setRange(44, bytes.length, pcm);
    return bytes;
  }
}

/// 普通麦克风录音优先；共享仲裁保证唤醒不与文件录音同时抢占设备。
class WakeAwareVoiceRecorder implements VoiceRecorder {
  WakeAwareVoiceRecorder(this.recorder, this.activation);
  final VoiceRecorder recorder;
  final VoiceActivationController? Function() activation;
  VoiceActivationController? _paused;

  @override
  Future<void> start() async {
    _paused = activation();
    await _paused?.pauseForManualRecording();
    try {
      await recorder.start();
    } catch (_) {
      // 原样向普通录音入口报告错误，同时恢复先前的监听状态。
      await _resume();
      rethrow;
    }
  }

  Future<void> _resume() async {
    final paused = _paused;
    _paused = null;
    await paused?.resumeAfterManualRecording();
  }

  @override
  Future<VoiceRecording> stop() async {
    try {
      return await recorder.stop();
    } finally {
      await _resume();
    }
  }

  @override
  Future<void> cancel() async {
    try {
      await recorder.cancel();
    } finally {
      await _resume();
    }
  }

  @override
  Future<void> dispose() async {
    try {
      await recorder.dispose();
    } finally {
      await _resume();
    }
  }
}
