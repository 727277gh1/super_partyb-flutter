// Windows 真机（runner）验收：Dart FFI → spb_aec_facade.dll 的 ABI 与数字回环。
//
// 只有 Windows 且拿得到 DLL 目录时才跑（`SPB_AEC_FACADE_DIR` 指向产物目录，
// 例如 `apps/spb_desktop/build/windows/x64/runner/Release`）。Linux CI 上
// 整组跳过——那边的 ABI/算法证据在 C++ 侧（`aec-facade` job）。
//
// 见 docs/design-decisions/desktop-aec.md §6.127。这是数字回环（合成信号），
// 不代表物理声学效果。
//
// 两条口径（与 C++ 的 digital_test.cpp 一致，改一边要改另一边）：
// 1. 测试信号必须**宽带**：AEC3 的自适应滤波在窄带调性信号上条件数极差
//    （实测纯谐波 9–12 dB，白噪 74 dB）。
// 2. 指标一律用**能量比**：AEC3 的分析/合成滤波器组对宽带信号引入相位失真，
//    波形相关会掉到 0.6 左右而能量几乎不变。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

const int _rate = kEchoSampleRateHz; // 16 kHz：与生产采集流一致
const int _seconds = 18;
const int _echoDelayMs = 80;
const double _echoGain = 0.5;

double _db(double ratio) => 10 * math.log(math.max(ratio, 1e-9)) / math.ln10;

/// 语音样宽带声：白噪 → 150 Hz 高通 + 4 kHz 低通 → 4 Hz 平滑音节包络。
/// 确定性 LCG 底噪，跨平台逐位一致（不依赖 `Random` 的实现细节）。
Int16List _speechLike(int seed, int samples) {
  final out = Int16List(samples);
  // 一阶低通/高通系数：k = 1 - exp(-2π·fc/fs)。别写魔数——写成 1-0.0195
  // 会让高通变成 0.98（几乎不减），信号只剩量化噪声（RMS 58 而不是 3600）。
  final kHi = 1 - math.exp(-2 * math.pi * 4000 / _rate);
  final kLo = 1 - math.exp(-2 * math.pi * 150 / _rate);
  var lpHi = 0.0, lpLo = 0.0;
  var state = seed * 7919 + 1;
  for (var i = 0; i < samples; i++) {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    final w = state / 0x3fffffff - 1.0; // [-1, 1)
    lpHi += kHi * (w - lpHi);
    lpLo += kLo * (lpHi - lpLo);
    final t = i / _rate;
    final env = 0.35 + 0.65 * math.pow(math.sin(math.pi * 4 * t), 2);
    final v = (lpHi - lpLo) * env * 16000.0;
    out[i] = v.clamp(-32768.0, 32767.0).round();
  }
  return out;
}

String? _facadeDir() {
  if (!Platform.isWindows) return null;
  final dir = Platform.environment['SPB_AEC_FACADE_DIR'];
  if (dir == null || dir.isEmpty) return null;
  if (!File('$dir\\spb_aec_facade.dll').existsSync()) return null;
  return dir;
}

void main() {
  final dir = _facadeDir();

  test('FFI 数字回环：ERLE / 近端增益 / 双讲回声改善', () {
    final libraryPath = '$dir\\spb_aec_facade.dll';
    // 依赖 DLL（webrtc-audio-processing-3-2.dll）靠 PATH 解析：error 126 通常
    // 不是 facade 缺失，而是产物目录没进 PATH。把提示写进失败信息，免得下次又查。
    late final int version;
    try {
      version = WebRtcApmEchoCanceller.versionOf(libraryPath: libraryPath);
    } on ArgumentError catch (e) {
      fail('加载 facade 失败（126 = 依赖 DLL 不在 PATH，见 §6.127）：$e');
    }
    expect(version, greaterThan(0));

    const total = _rate * _seconds;
    const delay = _rate * _echoDelayMs ~/ 1000;
    final far = _speechLike(1, total);
    final near = _speechLike(2, total);
    final mic = Int16List(total);
    final out = Int16List(total);
    final frame = Int16List(kEchoFrameSamples);
    final outFrame = Int16List(kEchoFrameSamples);

    double energy(Int16List a, Int32List range) {
      var s = 0.0;
      for (var i = range[0]; i < range[1]; i++) {
        s += a[i] * a[i];
      }
      return s;
    }

    // 每个场景开**独立实例**：reset() 走 AudioProcessing::Initialize()，清理不
    // 彻底（复用与独立实例的双讲近端增益差约 2 dB），别让场景互相污染。
    void run({required bool withFar, required bool withNear}) {
      final canceller = WebRtcApmEchoCanceller.open(
        flags: ApmFlags.speechInput,
        libraryPath: libraryPath,
      );
      try {
        for (var i = 0; i < total; i++) {
          final echo = withFar && i >= delay ? far[i - delay] * _echoGain : 0.0;
          mic[i] = (echo + (withNear ? near[i] : 0.0)).round();
        }
        for (var i = 0; i < total; i += kEchoFrameSamples) {
          frame.setRange(0, kEchoFrameSamples, far, i);
          if (withFar) canceller.reverse(frame);
          frame.setRange(0, kEchoFrameSamples, mic, i);
          canceller.capture(frame, outFrame, delayMs: _echoDelayMs);
          out.setRange(i, i + kEchoFrameSamples, outFrame);
        }
      } finally {
        canceller.dispose();
      }
    }

    const from = total - _rate * 3;
    final range = Int32List.fromList([from, total]);

    // 1. far-only：只有延迟 80 ms、增益 0.5 的回声。
    run(withFar: true, withNear: false);
    final erle = -_db(energy(out, range) / energy(mic, range));
    expect(erle, greaterThanOrEqualTo(15.0), reason: 'far-only ERLE 不足');

    // 2. near-only：只有近端（无播放），输出能量应与输入同量级。
    run(withFar: false, withNear: true);
    final nearGain = _db(energy(out, range) / energy(mic, range));
    expect(nearGain.abs(), lessThanOrEqualTo(3.0), reason: 'near-only 能量增益越界');

    // 3. double-talk：近端 + 回声同时在。近端不能被当回声吃掉（能量口径），
    //    且残余回声要比输入回声低至少 6 dB。
    run(withFar: true, withNear: true);
    final dtNearGain = _db(energy(out, range) / energy(near, range));
    // 门槛 -8 dB 而不是 kiarina 的 -6 dB：合成宽带双讲下 AEC3 的残余回声抑制
    // 会吃掉几 dB 近端（实测 -4.4 ~ -7.1 随实例复用/信号细节波动）。这里守
    // 「近端不被整段吃掉」，强判据是下面的回声改善。
    expect(dtNearGain, greaterThanOrEqualTo(-8.0), reason: '双讲近端被抑制');

    // 残余回声：把 out 投影到 80 ms 前的 far 上，系数 b 即残余回声比例。
    var sEcho = 0.0, sEchoOut = 0.0;
    for (var i = from; i < total; i++) {
      final e = i >= delay ? far[i - delay] * _echoGain : 0.0;
      sEcho += e * e;
      sEchoOut += e * out[i];
    }
    final b = sEcho > 0 ? sEchoOut / sEcho : 0.0;
    final echoImprovement = -20 * math.log(math.max(b.abs(), 1e-9)) / math.ln10;
    expect(echoImprovement, greaterThanOrEqualTo(6.0), reason: '双讲回声改善不足');
  }, skip: dir == null ? '需要 Windows + SPB_AEC_FACADE_DIR（指向产物目录）' : false);

  test('参考信号自抓：符号存在且失败时只是返回 false，不抛', () {
    final canceller = WebRtcApmEchoCanceller.open(
      libraryPath: '$dir\\spb_aec_facade.dll',
    );
    try {
      // CI runner 没有音频端点 → 预期 false；真机有声卡时可能 true。
      // 这里只守「不崩、可重入、stop 幂等」，并要求失败时报出原因码。
      final started = canceller.startReferenceCapture();
      final code = canceller.referenceErrorCode;
      canceller.stopReferenceCapture();
      canceller.stopReferenceCapture();
      // ignore: avoid_print
      print(
        'reference self-capture started=$started code=$code '
        '(${echoReferenceErrorLabel(code)})',
      );
      if (started) {
        expect(code, kEchoRefOk);
      } else {
        expect(code, inInclusiveRange(kEchoRefErrHandle, kEchoRefErrStart));
        expect(echoReferenceErrorLabel(code), isNot(contains('未知')));
      }
    } finally {
      canceller.dispose();
    }
  }, skip: dir == null ? '需要 Windows + SPB_AEC_FACADE_DIR（指向产物目录）' : false);
}
