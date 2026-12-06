import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:spb_domain/spb_domain.dart';

import 'voice_activation_diagnostics.dart';
import 'voice_recorder.dart';

export 'voice_activation_diagnostics.dart';

/// PCM16 little-endian、16 kHz、单声道；可注入文件流或假设备做无头验证。
abstract interface class PcmAudioSource {
  Future<Stream<Uint8List>> start();
  Future<void> stop();
  Future<void> dispose();
}

/// 可选的设备事件通道，文件流和现有假设备无需实现。
enum PcmAudioSourceEvent { interrupted, stopped, unsupportedFormat }

abstract interface class PcmAudioEventSource {
  Stream<PcmAudioSourceEvent> get events;
}

class RecordPcmAudioSource implements PcmAudioSource, PcmAudioEventSource {
  AudioRecorder? _recorder;
  StreamSubscription<RecordState>? _states;
  final _events = StreamController<PcmAudioSourceEvent>.broadcast();

  @override
  Stream<PcmAudioSourceEvent> get events => _events.stream;

  @override
  Future<Stream<Uint8List>> start() async {
    final recorder = _recorder ??= AudioRecorder();
    if (!await recorder.hasPermission()) {
      throw const VoicePermissionDeniedException();
    }
    await _states?.cancel();
    _states = recorder.onStateChanged().listen((state) {
      if (state == RecordState.pause) {
        _events.add(PcmAudioSourceEvent.interrupted);
      } else if (state == RecordState.stop) {
        _events.add(PcmAudioSourceEvent.stopped);
      }
    }, onError: (Object _) => _events.add(PcmAudioSourceEvent.stopped));
    await recorder.setOnConfigChanged((config) {
      if (config.sampleRate != WakeWordMfcc.sampleRate ||
          config.numChannels != 1) {
        _events.add(PcmAudioSourceEvent.unsupportedFormat);
      }
    });
    return recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: WakeWordMfcc.sampleRate,
        numChannels: 1,
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
      ),
    );
  }

  @override
  Future<void> stop() async {
    await _states?.cancel();
    _states = null;
    await _recorder?.setOnConfigChanged(null);
    await _recorder?.stop();
  }

  @override
  Future<void> dispose() async {
    await _states?.cancel();
    _states = null;
    await _recorder?.dispose();
    await _events.close();
  }
}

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

/// 模板匹配与指令录音的本机生命周期。网络和持久化由 app 注入。
/// 默认关闭，重启不自动打开麦克风；停止/登出令旧 ASR 结果失效。
class VoiceActivationController extends ChangeNotifier {
  VoiceActivationController({
    required this.source,
    required this.loadTemplates,
    required this.saveTemplates,
    required this.transcribe,
    required this.onWake,
    this.foregroundOnly = false,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  final PcmAudioSource source;
  final Future<String?> Function() loadTemplates;
  final Future<void> Function(String) saveTemplates;
  final Future<String> Function(VoiceRecording) transcribe;
  final Future<void> Function() onWake;

  /// 移动端只在前台监听；宿主推送可见状态，恢复前台不会自动重开麦克风。
  final bool foregroundOnly;
  bool _foreground = true;
  bool get foreground => _foreground;

  Future<void> setForeground(bool value) async {
    if (_disposed || _foreground == value) return;
    _foreground = value;
    if (!value) {
      _diagnosticEvent('应用进入后台，停止采集');
      await stop();
    } else {
      _notify();
    }
  }

  final _mfcc = WakeWordMfcc();
  final _templates = <WakeWordTemplate>[];
  List<WakeWordTemplate> get templates => List.unmodifiable(_templates);
  VoiceActivationPhase phase = VoiceActivationPhase.off;
  String? error;
  String? transcript;
  int transcriptRevision = 0;
  double threshold = 0.06;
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
  BytesBuilder _command = BytesBuilder(copy: false);
  Uint8List? _retryAudio;
  WakeWordMatcher? _matcher;
  int _frames = 0;
  int _silence = 0;
  int _speechFrames = 0;
  int _candidateHits = 0;
  int _cooldown = 0;
  double _noiseFloor = 0.002;

  // 噪声估计不能把轻声反复吞入并无限抬高门槛；最终仍须通过 DTW。
  double get _energyThreshold =>
      math.max(0.008, math.min(0.012, _noiseFloor * 3));

  final ValueNotifier<VoiceActivationDiagnostics> diagnostics = ValueNotifier(
    const VoiceActivationDiagnostics(),
  );
  Timer? _diagnosticsTimer;
  final _diagnosticEvents = Queue<String>();
  int _packets = 0;
  int _emptyPackets = 0;
  int _validFrames = 0;
  int _zeroFrames = 0;
  int _wakes = 0;
  double _rms = 0;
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
      threshold: threshold,
      packets: _packets,
      emptyPackets: _emptyPackets,
      validFrames: _validFrames,
      zeroFrames: _zeroFrames,
      rms: _rms,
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
      events: List.unmodifiable(_diagnosticEvents),
    );
  }

  void _publishDiagnostics() {
    if (!_disposed) diagnostics.value = diagnosticSnapshot();
  }

  void _diagnosticEvent(String message) {
    _diagnosticEvents.add('${_now().toIso8601String()} $message');
    if (_diagnosticEvents.length > 16) _diagnosticEvents.removeFirst();
  }

  /// 只在待机时重置，不改变指令录音的终点判断或打开新的麦克风。
  void resetNoiseEstimate() {
    if (phase != VoiceActivationPhase.listening) return;
    _noiseFloor = 0.002;
    _candidateHits = _speechFrames = _silence = 0;
    _matcher?.reset();
    _distance = _bestDistance = null;
    _decision = '噪声估计已重置，等待唤醒词';
    _diagnosticEvent('用户重置噪声估计');
    _publishDiagnostics();
  }

  String get status => switch (phase) {
    VoiceActivationPhase.off => '唤醒监听已关闭',
    VoiceActivationPhase.starting => '正在打开麦克风…',
    VoiceActivationPhase.enrolling => '请只说一遍唤醒词，然后停顿',
    VoiceActivationPhase.listening => '正在监听唤醒词',
    VoiceActivationPhase.recording => '已唤醒，请说出指令；停顿后自动转写',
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
        final value = jsonDecode(raw);
        if (value is! List || value.length > 5) throw const FormatException();
        final parsed = value
            .map(
              (v) => WakeWordTemplate.fromJson(
                Map<String, dynamic>.from(v as Map),
              ),
            )
            .toList();
        _templates.addAll(parsed);
      }
    } catch (_) {
      // 将损坏模板转成设置页可操作的提示，不打印用户的本地语音特征。
      if (!_disposed) error = '无法读取唤醒模板，请清除后重新录制';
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
        _templates.length >= 5) {
      return;
    }
    await stop();
    await _open(enrollment: true);
  }

  Future<void> setEnabled(bool value) async {
    if (!value) return stop();
    await initialize();
    if (_disposed ||
        !_foreground ||
        busy ||
        _editingTemplates ||
        _templates.length < 3) {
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
    threshold = value.clamp(0.02, 0.14);
    _candidateHits = 0;
    _diagnosticEvent('调整 DTW 阈值');
    _notify();
  }

  Future<void> clearTemplates() async {
    if (_disposed || _editingTemplates) return;
    _editingTemplates = true;
    try {
      await stop();
      await saveTemplates('[]');
      if (_disposed) return;
      _templates.clear();
      error = null;
    } catch (_) {
      // 保留旧模板并在设置页提示失败。
      if (!_disposed) error = '删除模板失败，请重试';
    } finally {
      _editingTemplates = false;
      _notify();
    }
  }

  Future<void> _open({required bool enrollment}) async {
    if (_disposed || !_foreground) return;
    final epoch = ++_epoch;
    phase = VoiceActivationPhase.starting;
    error = null;
    transcript = null;
    _retryAudio = null;
    _resetAudio();
    _packets = _emptyPackets = _validFrames = _zeroFrames = _wakes = 0;
    _lastAudio = null;
    _rms = 0;
    _speech = false;
    _bestDistance = null;
    _decision = '等待有效音频帧';
    _diagnosticEvent(enrollment ? '开始录制模板' : '开始监听');
    _matcher = WakeWordMatcher(List.of(_templates));
    _notify();
    try {
      await _device(() async {
        if (_disposed || epoch != _epoch) return;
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
              unawaited(_fail(message));
            },
            onError: (Object _) {
              if (!_disposed && epoch == _epoch) {
                unawaited(_fail('无法读取麦克风状态，请重新开启监听'));
              }
            },
          );
        }
        final stream = await source.start();
        if (_disposed || epoch != _epoch) {
          await source.stop();
          return;
        }
        phase = enrollment
            ? VoiceActivationPhase.enrolling
            : VoiceActivationPhase.listening;
        final openedAt = _now();
        _subscription = stream.listen(
          (bytes) {
            if (!_disposed && epoch == _epoch) _accept(bytes);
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
      if (epoch == _epoch) await _fail('无法打开麦克风，请检查设备和录音系统依赖');
    }
  }

  void _resetAudio() {
    _pending = [];
    _preRoll.clear();
    _enrollment.clear();
    _command = BytesBuilder(copy: false);
    _frames = _silence = _speechFrames = _candidateHits = _cooldown = 0;
    _noiseFloor = 0.002;
    _distance = null;
  }

  void _accept(Uint8List bytes) {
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
    if (phase != VoiceActivationPhase.listening &&
        phase != VoiceActivationPhase.enrolling &&
        phase != VoiceActivationPhase.recording) {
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
    for (final v in pcm) {
      energy += v * v;
    }
    final rms = math.sqrt(energy / pcm.length);
    final speech = rms > _energyThreshold;
    _rms = rms;
    _speech = speech;
    if (energy == 0) _zeroFrames++;
    if (!speech) _noiseFloor = 0.98 * _noiseFloor + 0.02 * math.min(rms, 0.012);
    _frames++;
    if (phase == VoiceActivationPhase.recording) {
      _command.add(raw);
      if (speech) {
        _speechFrames++;
        _silence = 0;
      } else {
        _silence++;
      }
      if ((_speechFrames >= 10 && _silence >= 60) || _frames >= 3000) {
        unawaited(finishRecording());
      } else if (_speechFrames < 10 && _frames >= 400) {
        _returnToListening('未听到完整指令，请重新说唤醒词');
      }
      return;
    }
    if (phase == VoiceActivationPhase.enrolling) {
      if (speech || _enrollment.isNotEmpty) {
        _enrollment.add(_mfcc.extract(pcm));
        if (speech) {
          _silence = 0;
          _speechFrames++;
        } else {
          _silence++;
        }
      }
      if (_silence >= 25 && _enrollment.isNotEmpty) {
        unawaited(_saveEnrollment());
      } else if (_enrollment.length >= 175 || _frames >= 400) {
        unawaited(_fail('录制未完成：请在安静环境中说一遍 0.4～3 秒的唤醒词，然后停顿'));
      }
      return;
    }
    _preRoll.addLast(raw);
    if (_preRoll.length > 10) _preRoll.removeFirst();
    if (_cooldown > 0) {
      _cooldown--;
      _decision = '唤醒冷却中';
      return;
    }
    if (speech) {
      _speechFrames++;
      _silence = 0;
    } else if (++_silence >= 25) {
      _speechFrames = 0;
    }
    final match = _matcher!.add(_mfcc.extract(pcm), threshold: threshold);
    final distance = _matcher!.lastDistance;
    _distance = distance.isFinite ? distance : null;
    if (speech && distance.isFinite) {
      _bestDistance = math.min(_bestDistance ?? double.infinity, distance);
    }
    _candidateHits = speech && match != null ? _candidateHits + 1 : 0;
    _decision = !speech
        ? (energy == 0 ? '输入为全零帧，请检查麦克风或系统隐私开关' : '声音未超过能量门槛')
        : match == null
        ? (distance.isFinite ? '模板距离未通过阈值' : '等待完整短语的有效匹配路径')
        : '模板已匹配，正在确认';
    // 强匹配可在短语的唯一终点确认；普通匹配需连续两个 20 ms 帧。
    // 两者都要求本段已有至少 200 ms 有声，保留能量与时长防误触发。
    final strong = match != null && match.distance <= threshold * 0.5;
    if (!speech || _speechFrames < 10 || (!strong && _candidateHits < 2)) {
      return;
    }
    _wakes++;
    _decision = '已唤醒';
    _diagnosticEvent('模板匹配确认，开始指令录音');
    phase = VoiceActivationPhase.recording;
    _command = BytesBuilder(copy: false);
    // 保留 200 ms 缓存，覆盖匹配延迟期间已说出的指令开头。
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

  Future<void> _saveEnrollment() async {
    final epoch = _epoch;
    final features = _enrollment.take(_enrollment.length - _silence).toList();
    if (_speechFrames < 15 || features.length < 20 || features.length > 150) {
      await _fail('唤醒词太短或太长，请录制 0.4～3 秒的短语');
      return;
    }
    _editingTemplates = true;
    phase = VoiceActivationPhase.starting;
    _notify();
    final next = [..._templates, WakeWordTemplate(features)];
    try {
      // 先关闭采集再持久化，录制按钮不会留下后台录音。
      await _closeAudio();
      if (_disposed || epoch != _epoch) return;
      await saveTemplates(jsonEncode(next.map((t) => t.toJson()).toList()));
      if (_disposed) return;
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
      _notify();
    }
  }

  Future<void> finishRecording() async {
    if (phase != VoiceActivationPhase.recording) return;
    if (_speechFrames < 5) {
      _returnToListening('指令太短，请重新说唤醒词');
      return;
    }
    _retryAudio = _wav(_command.takeBytes());
    await retryTranscription();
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
    error = null;
    _diagnosticEvent('开始指令转写');
    _notify();
    try {
      final text = (await transcribe(
        VoiceRecording(
          bytes: audio,
          filename: 'voice.wav',
          contentType: 'audio/wav',
        ),
      )).trim();
      if (_disposed || epoch != _epoch) return;
      if (text.isEmpty) throw const FormatException();
      transcript = text;
      transcriptRevision++;
      _retryAudio = null;
      phase = VoiceActivationPhase.review;
      _diagnosticEvent('转写完成，等待草稿消费');
      _notify();
    } catch (_) {
      // 音频留在有界内存中供重试，错误在语音面板内展示。
      if (_disposed || epoch != _epoch) return;
      error = '转写失败，请检查网络和服务端语音配置后重试，或取消录音';
      phase = VoiceActivationPhase.error;
      _diagnosticEvent('指令转写失败，等待重试或取消');
      _notify();
    }
  }

  bool get canRetry =>
      _retryAudio != null && phase == VoiceActivationPhase.error;

  /// 草稿已消费后再恢复监听，避免页面尚未显示时被下一次唤醒覆盖。
  void acknowledgeTranscript(int revision) {
    if (revision != transcriptRevision ||
        phase != VoiceActivationPhase.review) {
      return;
    }
    transcript = null;
    _returnToListening();
  }

  void cancelRecording() {
    if (phase == VoiceActivationPhase.recording || canRetry) {
      _returnToListening('录音已取消');
    }
  }

  void _returnToListening([String? message]) {
    _command = BytesBuilder(copy: false);
    _retryAudio = null;
    _matcher?.reset();
    _preRoll.clear();
    _cooldown = 75;
    _frames = _silence = _speechFrames = _candidateHits = 0;
    phase = _enabled
        ? VoiceActivationPhase.listening
        : VoiceActivationPhase.off;
    error = message;
    _diagnosticEvent(_enabled ? '返回唤醒监听，进入冷却' : '返回关闭状态');
    _notify();
  }

  Future<void> pauseForManualRecording() async {
    if (_disposed) return;
    _manualUsers++;
    _epoch++;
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
    if (_disposed || _manualUsers > 0) return;
    if (_enabled) {
      await _open(enrollment: false);
    } else {
      phase = VoiceActivationPhase.off;
      _notify();
    }
  }

  Future<void> _closeAudio() {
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

  Future<void> stop() async {
    _epoch++;
    _enabled = false;
    transcript = null;
    _retryAudio = null;
    phase = VoiceActivationPhase.off;
    _resetAudio();
    _diagnosticEvent('监听与录音已停止');
    _notify();
    try {
      await _closeAudio();
    } catch (_) {
      /* 仍然清掉本地监听与录音 */
    }
  }

  Future<void> _fail(String message) async {
    // 这里只接受本文件固定的提示，不接收原生错误或用户内容。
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
    _diagnosticsTimer?.cancel();
    diagnostics.dispose();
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
