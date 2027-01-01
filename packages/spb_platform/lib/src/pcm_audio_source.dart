/// 语音采集的 PCM 流抽象与 `record` 插件实现。
///
/// 从 `voice_activation.dart` 拆出（源文件棘轮，见 tools/check_lib_file_size.sh）：
/// 这里只负责「打开设备 → 给出 16 kHz PCM16 字节流」，以及采集侧的 AEC 接线。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';

import 'echo_canceller.dart';
import 'echo_canceller_ffi.dart';
import 'echo_pipeline.dart';
import 'speech_record_config.dart';
import 'voice_recorder.dart' show VoicePermissionDeniedException;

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

/// 可选的听写入口；与注册/唤醒共用同一采集配置。
abstract interface class DictationPcmAudioSource implements PcmAudioSource {
  Future<Stream<Uint8List>> startDictation();
}

/// AEC 运行时状态（诊断用）：有没有实现、版本、参考信号在不在抓。
///
/// 诊断面板要能回答三个问题：AEC 到底启用了没有、跑的是哪个版本、
/// 参考信号从哪来（自抓 loopback 还是根本没有）。
class EchoRuntimeState {
  const EchoRuntimeState({
    required this.available,
    this.version = 0,
    this.referenceSelfCapture = false,
    this.referenceErrorCode = 0,
  });

  /// 拿到实现（Windows + DLL 加载成功）。false = 采集链路是直通。
  final bool available;

  /// facade 版本诊断号（`spb_apm_version()`，如 159000）；0 = 未知。
  final int version;

  /// 参考信号自抓（WASAPI loopback）是否启动成功。
  final bool referenceSelfCapture;

  /// 自抓失败原因码（0 = 没失败）；见 [echoReferenceErrorLabel]。
  final int referenceErrorCode;
}

/// 能报告 AEC 运行时状态的采集源（诊断用）。
abstract interface class EchoRuntimeReporter {
  EchoRuntimeState readEchoRuntimeState();
}

/// 能报告实测 render→capture 延迟的采集源（诊断用）。
abstract interface class EchoDelayReporter {
  /// 实测延迟；没接 AEC、样本不足或没有明显峰时为 null。
  EchoDelayEstimate? readEchoDelayEstimate();
}

/// 可选的输入设备信息，文件流和假设备无需实现。
abstract interface class PcmAudioInputInfo {
  /// 本次采集选中的输入设备名称；null 表示系统默认输入。
  String? get inputDeviceLabel;
}

class RecordPcmAudioSource
    implements
        DictationPcmAudioSource,
        PcmAudioEventSource,
        PcmAudioInputInfo,
        EchoDelayReporter,
        EchoRuntimeReporter {
  /// [canceller] 为空时**自动**在 Windows 上尝试打开 AEC（[openDesktopEchoCanceller]）：
  /// 拿不到（非 Windows / DLL 缺失）就是零成本直通，采集链路照旧。
  /// [farEnd] 是参考信号来源；没有它时 AEC 只做透传类处理（当前没有生产实现）。
  RecordPcmAudioSource({
    EchoCanceller? canceller,
    this.farEnd,
    this.echoDelayMs = 0,
    bool enableEchoCancellation = true,
  }) : _canceller =
           canceller ??
           (enableEchoCancellation ? openDesktopEchoCanceller() : null);

  final EchoCanceller? _canceller;

  /// 参考信号（正在播放的 PCM）。null = 没有参考信号。
  final Stream<Int16List>? farEnd;

  /// render→capture 的估计延迟（毫秒），传给 AEC。
  final int echoDelayMs;

  bool _referenceSelfCapture = false;

  AudioRecorder? _recorder;
  StreamSubscription<RecordState>? _states;
  final _events = StreamController<PcmAudioSourceEvent>.broadcast();
  String? _inputDeviceLabel;

  @override
  Stream<PcmAudioSourceEvent> get events => _events.stream;

  @override
  String? get inputDeviceLabel => _inputDeviceLabel;

  // 注册、唤醒、指令与连续听写共用同一条未降噪的 PCM 流（见 speechRecordConfig）。
  @override
  Future<Stream<Uint8List>> start() => _start();

  @override
  Future<Stream<Uint8List>> startDictation() => _start();

  Future<Stream<Uint8List>> _start() async {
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
    final device = await preferredSpeechInputDevice(recorder);
    _inputDeviceLabel = device?.label;
    final stream = await recorder.startStream(
      speechRecordConfig(encoder: AudioEncoder.pcm16bits, device: device),
    );
    final canceller = _canceller;
    if (canceller == null) return stream;
    // 没有外部参考信号来源时，让实现自己抓（Windows：WASAPI loopback 默认
    // 播放端点）。起不来就照常跑——AEC3 看不到参考等于只做透传，比崩了好。
    if (farEnd == null) {
      _referenceSelfCapture = canceller.startReferenceCapture();
      if (!_referenceSelfCapture) {
        SpbLog.info('参考信号自抓不可用，AEC 无参考输入');
      }
    }
    // 采集侧接线：16 kHz PCM16 字节流按 10 ms 帧过 AEC（见 echo_pipeline.dart）。
    return echoCancelledPcmStream(
      stream,
      canceller: canceller,
      farEnd: farEnd,
      delayMs: echoDelayMs,
    );
  }

  @override
  EchoRuntimeState readEchoRuntimeState() {
    final canceller = _canceller;
    if (canceller == null) return const EchoRuntimeState(available: false);
    // version == 0 是空实现（Noop）：有对象但没有真实现，同样算不可用。
    final available = canceller.version > 0;
    return EchoRuntimeState(
      available: available,
      version: canceller.version,
      referenceSelfCapture: available && _referenceSelfCapture,
      referenceErrorCode: available && !_referenceSelfCapture
          ? canceller.referenceErrorCode
          : kEchoRefOk,
    );
  }

  @override
  EchoDelayEstimate? readEchoDelayEstimate() {
    final canceller = _canceller;
    if (canceller == null) return null;
    try {
      return canceller.delayEstimate();
    } catch (_) {
      // 诊断不该让采集崩：读不到就当作没有。
      return null;
    }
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
    if (_referenceSelfCapture) {
      _referenceSelfCapture = false;
      _canceller?.stopReferenceCapture();
    }
    _canceller?.dispose();
  }
}
