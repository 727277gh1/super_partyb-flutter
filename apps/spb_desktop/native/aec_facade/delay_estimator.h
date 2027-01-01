// 参考/采集互相关的延迟估计（16 kHz 单声道），给 facade 的诊断接口用。
//
// 为什么不读 `AudioProcessing::GetStatistics()` 的 delay 字段：m159 实测它只是
// 把 `set_stream_delay_ms` 的提示值回显（提示 80 报 64、提示 0 报 0），
// `delay_median_ms` / `delay_stddev_ms` 跑 30 s 也一直为空。要拿真值只能自己算。
//
// 口径：两个环形缓冲各自按「喂进来的顺序」写入（16 kHz / 1 秒窗）。取最近
// 0.5 秒的采集与最近 1 秒的参考，降采样到 2 kHz（÷8），在 0..500 ms 内找
// 归一化互相关峰。峰位置 = 参考到采集的延迟（采样点换算成毫秒），峰高 =
// confidence（0..1）。真实链路里两侧的到达时刻带抖动，所以只报「峰 + 置信度」，
// 不假装精确到毫秒。
//
// 见 docs/design-decisions/desktop-aec.md §6.127。
#ifndef SPB_AEC_DELAY_ESTIMATOR_H_
#define SPB_AEC_DELAY_ESTIMATOR_H_

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace spb_aec {

class DelayEstimator {
 public:
  static constexpr int kRate = 16000;
  static constexpr int kRingSamples = kRate;     // 1 秒窗
  static constexpr int kDecim = 8;               // → 2 kHz
  static constexpr int kMaxLagMs = 500;
  static constexpr int kMinSamples = kRate / 2;  // 至少半秒才敢估

  void PushReference(const int16_t* pcm, int n) {
    Push(ref_, ref_write_, ref_total_, pcm, n);
  }

  void PushCapture(const int16_t* pcm, int n) {
    Push(cap_, cap_write_, cap_total_, pcm, n);
  }

  bool Estimate(int* delay_ms, double* confidence) const {
    if (ref_total_ < kMinSamples || cap_total_ < kMinSamples) return false;
    std::vector<double> ref = Decimate(ref_, ref_write_);
    std::vector<double> cap = Decimate(cap_, cap_write_);
    const int n = static_cast<int>(cap.size());
    // 一个降采样样本 = kDecim 个原始样本 = kDecim*1000/kRate ms（此处 0.5 ms）。
    const int max_lag = std::min(kMaxLagMs * kRate / (kDecim * 1000), n / 2);
    const int win = n / 2;  // 用最近 0.5 秒的采集做匹配

    double best = 0;
    int best_lag = 0;
    for (int lag = 0; lag <= max_lag; ++lag) {
      double s_cap = 0, s_ref = 0, s_cross = 0;
      for (int i = 0; i < win; ++i) {
        const int ci = n - win + i;
        const int ri = ci - lag;
        if (ri < 0) continue;
        const double c = cap[static_cast<size_t>(ci)];
        const double r = ref[static_cast<size_t>(ri)];
        s_cap += c * c;
        s_ref += r * r;
        s_cross += c * r;
      }
      const double denom = std::sqrt(s_cap * s_ref);
      if (denom <= 0) continue;
      const double r = std::abs(s_cross / denom);
      if (r > best) {
        best = r;
        best_lag = lag;
      }
    }
    if (best < 0.2) return false;  // 没有明显峰，不报假数
    *delay_ms = best_lag * kDecim * 1000 / kRate;  // 每格 0.5 ms，取整到 ms
    *confidence = best;
    return true;
  }

 private:
  static void Push(std::vector<int16_t>& ring,
                   int& write,
                   int& total,
                   const int16_t* pcm,
                   int n) {
    if (!pcm || n <= 0) return;
    const int size = static_cast<int>(ring.size());
    for (int i = 0; i < n; ++i) {
      ring[static_cast<size_t>(write)] = pcm[i];
      write = (write + 1) % size;
    }
    total += n;
  }

  /// 环形缓冲 → 按时间顺序的降采样块均值（÷kDecim）。
  static std::vector<double> Decimate(const std::vector<int16_t>& ring,
                                      int write) {
    const int size = static_cast<int>(ring.size());
    const int blocks = size / kDecim;
    std::vector<double> out(static_cast<size_t>(blocks), 0.0);
    for (int b = 0; b < blocks; ++b) {
      double acc = 0;
      for (int k = 0; k < kDecim; ++k) {
        const int idx = (write + b * kDecim + k) % size;
        acc += ring[static_cast<size_t>(idx)];
      }
      out[static_cast<size_t>(b)] = acc / kDecim;
    }
    return out;
  }

  std::vector<int16_t> ref_ = std::vector<int16_t>(kRingSamples, 0);
  std::vector<int16_t> cap_ = std::vector<int16_t>(kRingSamples, 0);
  int ref_write_ = 0;
  int cap_write_ = 0;
  int ref_total_ = 0;
  int cap_total_ = 0;
};

}  // namespace spb_aec

#endif  // SPB_AEC_DELAY_ESTIMATOR_H_
