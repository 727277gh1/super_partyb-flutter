/// 桌面端回声消除（AEC）契约与空实现。
///
/// 见 `docs/design-decisions/desktop-aec.md` §6.127。当前只有 Windows 有真实
/// 实现（[WebRtcApmEchoCanceller]，见 `echo_canceller_ffi.dart`），底层是
/// WebRTC APM 预编译包 + 一层 C facade（`apps/spb_desktop/native/aec_facade`）。
///
/// ## 为什么是「只采集 + 只处理」
///
/// 不做成「播放器 + 采集」一体引擎（`telosnex_audio` / `flutter_webrtc` 的形态）：
/// 播放已经统一在 `media_kit`（见 `media_playback.dart`），AEC 只需要两个入口——
/// 喂参考信号、处理采集帧。参考信号必须是**实际提交给 DAC 的 PCM**（不是「已入队」），
/// 否则 AEC3 收敛不了（kiarina 的 Windows 实测物理 ERLE 只有 7.6–11.2 dB）。
///
/// ## 帧约束
///
/// 单声道、10 ms 帧，样本数 = 采样率 / 100。默认 [kEchoSampleRateHz] 16 kHz
/// （160 样本）——与采集流（`WakeWordMfcc.sampleRate`）一致，采集路径不需要
/// 重采样；APM 原生支持 16 kHz 与 48 kHz 两档。帧长不对直接抛 [ArgumentError]
/// （不静默截断：错帧长会让 AEC3 的延迟估计整体偏掉）。
library;

import 'dart:typed_data';

/// 生产采样率：与 `WakeWordMfcc.sampleRate` 一致（16 kHz）。
const int kEchoSampleRateHz = 16000;

/// 每帧样本数：16 kHz 的 10 ms。
const int kEchoFrameSamples = kEchoSampleRateHz ~/ 100;

/// 参考信号 → 采集帧的估计延迟上限（与 C facade 的校验一致，毫秒）。
const int kEchoMaxDelayMs = 1000;

/// 实测的 render→capture 延迟（参考与采集互相关的峰）。
///
/// **不是** WebRTC `GetStatistics()` 的 delay 字段——m159 实测那只是回显
/// `set_stream_delay_ms` 的提示值。这里是自己算的，只在真机/数字回环里有值。
class EchoDelayEstimate {
  const EchoDelayEstimate({required this.delayMs, required this.confidence});

  /// 互相关峰位置（毫秒，0.5 ms 分辨率取整）。
  final int delayMs;

  /// 归一化相关峰 0..1；低于 0.2 不出值。
  final double confidence;

  @override
  String toString() => '$delayMs ms（置信度 ${confidence.toStringAsFixed(2)}）';
}

/// 回声消除器：喂参考信号 + 处理采集帧。
///
/// 实现必须**串行**调用（C facade 内部有互斥锁，但 Dart 侧也不要并发）。
abstract interface class EchoCanceller {
  /// 每帧样本数（10 ms）。调用方据此切帧。
  int get frameSamples;

  /// 实现版本诊断号（facade 的 `spb_apm_version()`，如 159000）；空实现为 0。
  int get version;

  /// 喂一帧**正在播放**的 PCM（参考信号）。[frame] 长度必须是 [frameSamples]。
  void reverse(Int16List frame);

  /// 处理一帧采集 PCM：把结果写进 [output]（长度同 [frame]）。
  ///
  /// [delayMs] 是 render→capture 的估计延迟（0–[kEchoMaxDelayMs]）。
  /// 未开启回声消除时原样拷贝。
  void capture(Int16List frame, Int16List output, {required int delayMs});

  /// 让实现自己抓参考信号（Windows：默认播放端点的 WASAPI loopback）。
  ///
  /// 返回是否启动成功：不支持（非 Windows）或起不来（无播放端点 / 不支持的
  /// 混音格式）都返回 false，调用方继续用外部参考或干脆不用参考。
  /// 启动后不需要再调 [reverse]（内部线程在喂）。
  bool startReferenceCapture();

  /// 停止自抓参考信号（幂等）。
  void stopReferenceCapture();

  /// 参考信号自抓失败原因码（0 = 没失败）。只报「失败」不够——无声卡、
  /// 混音格式不认识、COM 起不来要能分开，见 [echoReferenceErrorLabel]。
  int get referenceErrorCode;

  /// 实测 render→capture 延迟（互相关）；样本不足或没有明显峰返回 null。
  EchoDelayEstimate? delayEstimate();

  /// 重置自适应状态（切换输出设备 / 播放路径变化后调用）。
  void reset();

  /// 释放原生资源；之后不可再用。
  void dispose();
}

/// 空实现：原样拷贝。非 Windows 平台、DLL 缺失或功能未启用时使用。
///
/// 与 `NoopDesktopCapabilities` 同一取向——上层不写 `if (Platform.isWindows)`。
/// 参考信号自抓失败原因码（与 facade 的 `SPB_APM_REF_ERR_*` 一一对应）。
const int kEchoRefOk = 0;
const int kEchoRefErrHandle = 1;
const int kEchoRefErrNoAec = 2;
const int kEchoRefErrUnsupported = 3;
const int kEchoRefErrCom = 4;
const int kEchoRefErrNoEndpoint = 5;
const int kEchoRefErrActivate = 6;
const int kEchoRefErrMixFormat = 7;
const int kEchoRefErrFormat = 8;
const int kEchoRefErrInit = 9;
const int kEchoRefErrService = 10;
const int kEchoRefErrStart = 11;

/// 原因码 → 中文说明（诊断面板用；不认识的码原样带出，不猜）。
String echoReferenceErrorLabel(int code) => switch (code) {
  kEchoRefOk => '无',
  kEchoRefErrHandle => '无效句柄',
  kEchoRefErrNoAec => '未启用 AEC，没有参考信号可喂',
  kEchoRefErrUnsupported => '仅 Windows 支持自抓',
  kEchoRefErrCom => 'COM 初始化失败',
  kEchoRefErrNoEndpoint => '没有默认播放端点（无声卡）',
  kEchoRefErrActivate => '激活音频客户端失败',
  kEchoRefErrMixFormat => '取混音格式失败',
  kEchoRefErrFormat => '混音格式不支持（只认 32-bit float / 16-bit PCM）',
  kEchoRefErrInit => '初始化 loopback 失败',
  kEchoRefErrService => '取采集服务失败',
  kEchoRefErrStart => '启动 loopback 失败',
  _ => '未知原因（$code）',
};

class NoopEchoCanceller implements EchoCanceller {
  const NoopEchoCanceller({this.frameSamples = kEchoFrameSamples});

  @override
  final int frameSamples;

  @override
  int get version => 0;

  @override
  void reverse(Int16List frame) {
    checkEchoFrame(frame, frameSamples);
  }

  @override
  void capture(Int16List frame, Int16List output, {required int delayMs}) {
    checkEchoFrame(frame, frameSamples);
    checkEchoFrame(output, frameSamples);
    checkEchoDelay(delayMs);
    output.setAll(0, frame);
  }

  @override
  int get referenceErrorCode => kEchoRefErrUnsupported;

  @override
  bool startReferenceCapture() => false;

  @override
  void stopReferenceCapture() {}

  @override
  EchoDelayEstimate? delayEstimate() => null;

  @override
  void reset() {}

  @override
  void dispose() {}
}

/// 校验帧长；不对直接抛 [ArgumentError]。
void checkEchoFrame(Int16List frame, int frameSamples) {
  if (frame.length != frameSamples) {
    throw ArgumentError.value(
      frame.length,
      'frame.length',
      'AEC 帧必须是 $frameSamples 个样本（10 ms 帧）',
    );
  }
}

/// 校验延迟估计范围。
void checkEchoDelay(int delayMs) {
  if (delayMs < 0 || delayMs > kEchoMaxDelayMs) {
    throw ArgumentError.value(delayMs, 'delayMs', '必须在 0..$kEchoMaxDelayMs');
  }
}
