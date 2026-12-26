import 'dart:math' as math;

/// 16 kHz / 20 ms 音频帧的传统 MFCC 特征。无模型、无 Flutter、无音频落盘。
class WakeWordMfcc {
  static const sampleRate = 16000;
  static const frameSamples = 320;
  static const dimensions = 13;
  static const _fftSize = 512;
  static const _filters = 26;

  final _window = List<double>.generate(
    frameSamples,
    (i) => 0.54 - 0.46 * math.cos(2 * math.pi * i / (frameSamples - 1)),
  );
  final _bins = _melBins();
  final _dct = List.generate(
    dimensions,
    (c) => List.generate(
      _filters,
      (m) => math.cos(math.pi * (c + 1) * (m + 0.5) / _filters),
    ),
  );

  static List<int> _melBins() {
    double mel(double hz) => 2595 * math.log(1 + hz / 700) / math.ln10;
    final low = mel(80);
    final high = mel(7600);
    return List.generate(_filters + 2, (i) {
      final hz =
          700 *
          (math.pow(10, (low + (high - low) * i / (_filters + 1)) / 2595) - 1);
      return ((_fftSize + 1) * hz / sampleRate).floor();
    });
  }

  /// 返回未归一化的 13 维倒谱系数（c1..c13）。
  ///
  /// 这些系数只保留频谱形状的绝对值，比较前必须经 [WakeWordFeatures] 做倒谱
  /// 均值归一化与逐帧单位化；直接拿去做余弦比较会随麦克风、系统降噪与噪声漂移。
  List<double> extract(List<double> pcm) {
    if (pcm.length != frameSamples) {
      throw ArgumentError('MFCC requires $frameSamples samples');
    }
    final real = List<double>.filled(_fftSize, 0);
    final imaginary = List<double>.filled(_fftSize, 0);
    for (var i = 0; i < pcm.length; i++) {
      real[i] = (pcm[i] - (i == 0 ? 0 : 0.97 * pcm[i - 1])) * _window[i];
    }
    // Radix-2 FFT，避免每帧 O(N²) DFT 阻塞界面。
    for (int i = 1, j = 0; i < _fftSize; i++) {
      var bit = _fftSize >> 1;
      for (; j & bit != 0; bit >>= 1) {
        j ^= bit;
      }
      j ^= bit;
      if (i < j) {
        final value = real[i];
        real[i] = real[j];
        real[j] = value;
      }
    }
    for (var length = 2; length <= _fftSize; length <<= 1) {
      final angle = -2 * math.pi / length;
      final stepR = math.cos(angle);
      final stepI = math.sin(angle);
      for (var start = 0; start < _fftSize; start += length) {
        var wr = 1.0;
        var wi = 0.0;
        for (var j = 0; j < length ~/ 2; j++) {
          final a = start + j;
          final b = a + length ~/ 2;
          final tr = wr * real[b] - wi * imaginary[b];
          final ti = wr * imaginary[b] + wi * real[b];
          real[b] = real[a] - tr;
          imaginary[b] = imaginary[a] - ti;
          real[a] += tr;
          imaginary[a] += ti;
          final nextR = wr * stepR - wi * stepI;
          wi = wr * stepI + wi * stepR;
          wr = nextR;
        }
      }
    }
    final power = List.generate(
      _fftSize ~/ 2 + 1,
      (i) => real[i] * real[i] + imaginary[i] * imaginary[i],
    );
    final energies = List<double>.filled(_filters, 0);
    for (var m = 0; m < _filters; m++) {
      final left = _bins[m];
      final center = _bins[m + 1];
      final right = _bins[m + 2];
      var sum = 0.0;
      for (var k = left; k < center; k++) {
        sum += power[k] * (k - left) / (center - left);
      }
      for (var k = center; k < right; k++) {
        sum += power[k] * (right - k) / (right - center);
      }
      energies[m] = math.log(math.max(sum, 1e-12));
    }
    // 排除 c0（整体能量），保留 c1..c13 的频谱形状。
    final features = List<double>.filled(dimensions, 0);
    for (var c = 0; c < dimensions; c++) {
      for (var m = 0; m < _filters; m++) {
        features[c] += energies[m] * _dct[c][m];
      }
    }
    return features;
  }
}

/// 倒谱均值归一化（CMVN）与逐帧单位化。
///
/// 逐帧单位化只消掉整体增益，消不掉信道、系统降噪（NS/AEC）与加性噪声造成的
/// 整体倒谱偏移：只用单位化时，24 dB 信噪比的噪声就能把同词距离从 0 抬到 0.32；
/// 先减去整段平均倒谱再单位化，距离回到 0.04 附近。模板与现场必须用同一套
/// 归一化，且只在有声帧上统计，避免停顿把均值拉向静音。
class WakeWordFeatures {
  static List<double> mean(List<List<double>> frames) {
    final mean = List<double>.filled(WakeWordMfcc.dimensions, 0);
    if (frames.isEmpty) return mean;
    for (final frame in frames) {
      for (var c = 0; c < mean.length; c++) {
        mean[c] += frame[c];
      }
    }
    for (var c = 0; c < mean.length; c++) {
      mean[c] /= frames.length;
    }
    return mean;
  }

  /// 减去 [mean] 后单位化；零向量保持为零，余弦代价为 1。
  static List<double> normalizeFrame(List<double> frame, List<double> mean) {
    final out = List<double>.filled(frame.length, 0);
    var norm = 0.0;
    for (var c = 0; c < frame.length; c++) {
      final value = frame[c] - mean[c];
      out[c] = value;
      norm += value * value;
    }
    norm = math.sqrt(norm);
    if (norm > 1e-12) {
      for (var c = 0; c < out.length; c++) {
        out[c] /= norm;
      }
    }
    return out;
  }

  /// 整段减均值后逐帧单位化（模板录制与当前语音段匹配共用）。
  static List<List<double>> normalize(List<List<double>> frames) {
    final center = mean(frames);
    return [for (final frame in frames) normalizeFrame(frame, center)];
  }
}

/// 只保存特征，不保存唤醒词原始录音。版本随前端参数变更而升级。
class WakeWordTemplate {
  WakeWordTemplate(List<List<double>> frames)
    : frames = List.unmodifiable(frames.map(List<double>.unmodifiable)) {
    if (frames.length < 20 ||
        frames.length > 150 ||
        frames.any(
          (f) =>
              f.length != WakeWordMfcc.dimensions ||
              f.any((v) => !v.isFinite || v.abs() > 1.001),
        )) {
      throw const FormatException('唤醒词需为 0.4～3 秒的有效录音');
    }
  }

  final List<List<double>> frames;

  /// 版本 2：特征改为「整段 CMVN + 单位化」。版本 1 模板与新特征不可比，
  /// 读取时直接拒绝并要求重录，避免静默失配。
  Map<String, Object> toJson() => {'version': 2, 'frames': frames};

  factory WakeWordTemplate.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 2 || json['frames'] is! List) {
      throw const FormatException('唤醒模板版本不支持，请重新录制');
    }
    final rows = json['frames'] as List;
    if (rows.length < 20 || rows.length > 150) {
      throw const FormatException('唤醒模板长度无效');
    }
    return WakeWordTemplate(
      rows.map((row) {
        if (row is! List ||
            row.length != WakeWordMfcc.dimensions ||
            row.any((v) => v is! num)) {
          throw const FormatException('唤醒模板格式无效');
        }
        return row.map((v) => (v as num).toDouble()).toList();
      }).toList(),
    );
  }
}

class WakeWordMatch {
  const WakeWordMatch({required this.distance, required this.endFrame});
  final double distance;
  final int endFrame;
}

/// 在线子序列 DTW，允许唤醒词前有静音或其他话语。
/// 每个新音频帧只推进一列，计算与内存只随模板总长度增长。
class WakeWordMatcher {
  WakeWordMatcher(List<WakeWordTemplate> templates)
    : _states = templates.map(_TemplateDtw.new).toList();

  final List<_TemplateDtw> _states;
  int _frameCount = 0;

  /// 当前帧的最小归一化距离；无满足时长限制的路径时为 infinity。
  /// 距离不是概率，不含任何模板特征，可用于本地诊断。
  double lastDistance = double.infinity;

  void reset() {
    _frameCount = 0;
    lastDistance = double.infinity;
    for (final state in _states) {
      state.reset();
    }
  }

  WakeWordMatch? add(List<double> features, {required double threshold}) {
    _frameCount++;
    var best = double.infinity;
    for (final state in _states) {
      best = math.min(best, state.add(features, _frameCount));
    }
    lastDistance = best;
    // 每帧已经计算完距离，不能只在 100 ms 栅格上取结果：短模板的
    // 最佳终点可能只有一帧，丢掉后再要求连续命中会永远无法唤醒。
    return best <= threshold
        ? WakeWordMatch(distance: best, endFrame: _frameCount)
        : null;
  }
}

class _TemplateDtw {
  _TemplateDtw(this.template) {
    reset();
  }
  final WakeWordTemplate template;
  late List<double> _costs;
  late List<int> _starts;
  late List<int> _lengths;

  void reset() {
    final size = template.frames.length + 1;
    _costs = List<double>.filled(size, double.infinity)..[0] = 0;
    _starts = List<int>.filled(size, 0);
    _lengths = List<int>.filled(size, 0);
  }

  double add(List<double> features, int frame) {
    final n = template.frames.length;
    final costs = List<double>.filled(n + 1, double.infinity)..[0] = 0;
    final starts = List<int>.filled(n + 1, frame);
    final lengths = List<int>.filled(n + 1, 0);
    final maxSpan = n * 1.7;
    for (var i = 1; i <= n; i++) {
      // 三个前驱里取「仍满足时长上限」的最小代价。旧实现先选定最优前驱再
      // 检查时长，超时会丢弃整个单元，即使次优前驱仍然合法。
      var cost = double.infinity;
      var start = frame;
      var length = 0;
      void consider(double candidate, int candidateStart, int candidateLength) {
        if (candidate == double.infinity) return;
        if (frame - candidateStart > maxSpan) return;
        if (candidate >= cost) return;
        cost = candidate;
        start = candidateStart;
        length = candidateLength;
      }

      consider(_costs[i - 1], _starts[i - 1], _lengths[i - 1]);
      consider(_costs[i], _starts[i], _lengths[i]);
      consider(costs[i - 1], starts[i - 1], lengths[i - 1]);
      if (cost == double.infinity) continue;
      var dot = 0.0;
      for (var c = 0; c < WakeWordMfcc.dimensions; c++) {
        dot += template.frames[i - 1][c] * features[c];
      }
      costs[i] = cost + (1 - dot).clamp(0.0, 2.0);
      starts[i] = start;
      lengths[i] = length + 1;
    }
    _costs = costs;
    _starts = starts;
    _lengths = lengths;
    final duration = frame - starts[n];
    if (duration < n * 0.6 || duration > maxSpan) return double.infinity;
    return costs[n] / math.max(1, lengths[n]);
  }
}
