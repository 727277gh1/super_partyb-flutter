/// Windows 真实实现：`dart:ffi` → `spb_aec_facade.dll`（WebRTC APM 的 C facade）。
///
/// 见 `docs/design-decisions/desktop-aec.md` §6.127。facade 与运行库
/// （`spb_aec_facade.dll` + `webrtc-audio-processing-3-2.dll`）由
/// `apps/spb_desktop/windows/CMakeLists.txt` 装进产物目录。
///
/// ## 为什么必须走 FFI 而不是插件
///
/// 上游 `webrtc-audio-processing` 只导出 C++ 类（`webrtc::scoped_refptr` / absl
/// 类型），Dart 调不了；facade 把 ABI 收成 6 个 C 函数，帧为单声道 10 ms
/// （采样率 16 kHz / 48 kHz 两档，见 `aec_facade.h`）。
///
/// ## 非 Windows 上不可用（有意）
///
/// `DynamicLibrary.open('spb_aec_facade.dll')` 在 Linux/macOS/移动端抛错。
/// 库句柄按需打开（[open] 里 try/catch），工厂 [openDesktopEchoCanceller] 失败
/// 返回 null 让调用方退回 [NoopEchoCanceller]；Linux 单测覆盖的正是这条降级路径。
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:spb_core/spb_core.dart';

import 'echo_canceller.dart';

/// 处理配置位掩码，与 `aec_facade.h` 的 `SPB_AEC_*` 一致。
abstract final class ApmFlags {
  static const int aec = 1 << 0;
  static const int noiseSuppression = 1 << 1;
  static const int autoGain = 1 << 2;
  static const int highPassFilter = 1 << 3;

  /// 语音输入默认：只开 AEC。
  ///
  /// **不**开 [highPassFilter]：AEC3 默认强制的频域高通是线性相位滤波，会给
  /// 输出引入约 5 ms 延迟与非线性相位（near-only 波形相关掉到负值），而对
  /// ASR 没有收益。见 §6.127 的实测。
  static const int speechInput = aec;
}

/// `spb_aec_facade.dll` 的 FFI 绑定（可注入库名以便测试）。
class WebRtcApmEchoCanceller implements EchoCanceller {
  WebRtcApmEchoCanceller._(
    this._reverseFn,
    this._captureFn,
    this._resetFn,
    this._referenceStartFn,
    this._referenceStopFn,
    this._referenceErrorFn,
    this._delayEstimateFn,
    this._destroyFn,
    this._handle,
    this.sampleRateHz, {
    required this.version,
  }) : frameSamples = sampleRateHz ~/ 100,
       _input = calloc<Int16>(sampleRateHz ~/ 100),
       _output = calloc<Int16>(sampleRateHz ~/ 100);

  final _ReverseNative _reverseFn;
  final _CaptureNative _captureFn;
  final _ResetNative _resetFn;
  final _ReferenceStartNative _referenceStartFn;
  final _ReferenceStopNative _referenceStopFn;
  final _ReferenceErrorNative _referenceErrorFn;
  final _DelayEstimateNative _delayEstimateFn;
  final _DestroyNative _destroyFn;
  final Pointer<Void> _handle;

  /// 实例的采样率（16 kHz 或 48 kHz）。
  final int sampleRateHz;

  @override
  final int version;

  @override
  final int frameSamples;

  final Pointer<Int16> _input;
  final Pointer<Int16> _output;
  bool _disposed = false;

  /// 打开 facade 并创建实例。失败抛 [StateError] / [ArgumentError]。
  ///
  /// [libraryPath] 默认 `spb_aec_facade.dll`（产物目录里，exe 旁边）。
  /// [sampleRateHz] 只接受 16000 / 48000（APM 原生采样率）。
  static WebRtcApmEchoCanceller open({
    int flags = ApmFlags.speechInput,
    int sampleRateHz = kEchoSampleRateHz,
    String libraryPath = 'spb_aec_facade.dll',
  }) {
    if (sampleRateHz != 16000 && sampleRateHz != 48000) {
      throw ArgumentError.value(
        sampleRateHz,
        'sampleRateHz',
        '只支持 16000/48000',
      );
    }
    final lib = DynamicLibrary.open(libraryPath);
    final create = lib
        .lookupFunction<
          Pointer<Void> Function(Int32, Int32),
          Pointer<Void> Function(int, int)
        >('spb_apm_create');
    final handle = create(flags, sampleRateHz);
    if (handle == nullptr) {
      throw StateError('spb_apm_create 失败（flags=$flags, rate=$sampleRateHz）');
    }
    return WebRtcApmEchoCanceller._(
      lib.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Int16>, Int32),
        int Function(Pointer<Void>, Pointer<Int16>, int)
      >('spb_apm_reverse'),
      lib.lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Int16>,
          Pointer<Int16>,
          Int32,
          Int32,
        ),
        int Function(Pointer<Void>, Pointer<Int16>, Pointer<Int16>, int, int)
      >('spb_apm_capture'),
      lib.lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('spb_apm_reset'),
      lib.lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('spb_apm_reference_start'),
      lib.lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('spb_apm_reference_stop'),
      lib.lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('spb_apm_reference_error'),
      lib.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Int32>, Pointer<Double>),
        int Function(Pointer<Void>, Pointer<Int32>, Pointer<Double>)
      >('spb_apm_delay_estimate'),
      lib.lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('spb_apm_destroy'),
      handle,
      sampleRateHz,
      version: lib.lookupFunction<Int32 Function(), int Function()>(
        'spb_apm_version',
      )(),
    );
  }

  /// 上游版本诊断号（`里程碑 * 1000`，如 159000）。仅用于日志/诊断。
  static int versionOf({String libraryPath = 'spb_aec_facade.dll'}) {
    final lib = DynamicLibrary.open(libraryPath);
    final fn = lib.lookupFunction<Int32 Function(), int Function()>(
      'spb_apm_version',
    );
    return fn();
  }

  void _checkAlive() {
    if (_disposed) throw StateError('EchoCanceller 已 dispose');
  }

  @override
  void reverse(Int16List frame) {
    _checkAlive();
    checkEchoFrame(frame, frameSamples);
    _input.asTypedList(frameSamples).setAll(0, frame);
    final rc = _reverseFn(_handle, _input, frameSamples);
    if (rc != 0) throw StateError('spb_apm_reverse 失败：$rc');
  }

  @override
  void capture(Int16List frame, Int16List output, {required int delayMs}) {
    _checkAlive();
    checkEchoFrame(frame, frameSamples);
    checkEchoFrame(output, frameSamples);
    checkEchoDelay(delayMs);
    _input.asTypedList(frameSamples).setAll(0, frame);
    final rc = _captureFn(_handle, _input, _output, frameSamples, delayMs);
    if (rc != 0) throw StateError('spb_apm_capture 失败：$rc');
    output.setAll(0, _output.asTypedList(frameSamples));
  }

  @override
  bool startReferenceCapture() {
    _checkAlive();
    return _referenceStartFn(_handle) == 0;
  }

  @override
  int get referenceErrorCode => _referenceErrorFn(_handle);

  @override
  void stopReferenceCapture() {
    if (_disposed) return;
    _referenceStopFn(_handle);
  }

  @override
  EchoDelayEstimate? delayEstimate() {
    _checkAlive();
    final ms = calloc<Int32>();
    final conf = calloc<Double>();
    try {
      final rc = _delayEstimateFn(_handle, ms, conf);
      if (rc != 0) return null;
      return EchoDelayEstimate(delayMs: ms.value, confidence: conf.value);
    } finally {
      calloc.free(ms);
      calloc.free(conf);
    }
  }

  @override
  void reset() {
    _checkAlive();
    _resetFn(_handle);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _destroyFn(_handle);
    calloc.free(_input);
    calloc.free(_output);
  }
}

typedef _ReverseNative = int Function(Pointer<Void>, Pointer<Int16>, int);
typedef _CaptureNative = int Function(
  Pointer<Void>,
  Pointer<Int16>,
  Pointer<Int16>,
  int,
  int,
);
typedef _ResetNative = void Function(Pointer<Void>);
typedef _ReferenceStartNative = int Function(Pointer<Void>);
typedef _ReferenceStopNative = void Function(Pointer<Void>);
typedef _ReferenceErrorNative = int Function(Pointer<Void>);
typedef _DelayEstimateNative = int Function(
  Pointer<Void>,
  Pointer<Int32>,
  Pointer<Double>,
);
typedef _DestroyNative = void Function(Pointer<Void>);

/// 打开桌面端回声消除器；不可用时返回 null（调用方退回 [NoopEchoCanceller]）。
///
/// 只在 Windows 尝试加载：其他平台的 `DynamicLibrary.open` 必抛，没必要试。
/// 加载失败（DLL 缺失 / 预编译包未打进产物）记一条 warn 后返回 null——
/// 缺 AEC 是功能降级，不能让采集链路崩。
EchoCanceller? openDesktopEchoCanceller({
  int flags = ApmFlags.speechInput,
  int sampleRateHz = kEchoSampleRateHz,
  String libraryPath = 'spb_aec_facade.dll',
}) {
  if (!Platform.isWindows) return null;
  try {
    return WebRtcApmEchoCanceller.open(
      flags: flags,
      sampleRateHz: sampleRateHz,
      libraryPath: libraryPath,
    );
  } catch (e) {
    SpbLog.warn('回声消除不可用，退回空实现', {'library': libraryPath, 'error': '$e'});
    return null;
  }
}
