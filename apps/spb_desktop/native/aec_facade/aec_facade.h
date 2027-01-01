// WebRTC APM (Audio Processing Module) 的 C facade。
//
// 上游 `webrtc-audio-processing` 只暴露 C++ 类（scoped_refptr / absl 类型），
// 不能直接从 dart:ffi 调用；这里收成一组 C 函数，由 Dart FFI 绑定。
// 处理约束：单声道 / 10 ms 帧，采样率 16000 或 48000（APM 原生支持）。
// 16 kHz 是生产配置（采集流 16 kHz，帧长 160 样本）；48 kHz 是 kiarina/labs
// aec_engine 的形态，保留作对照。
//
// 见 docs/design-decisions/desktop-aec.md §6.127（桌面端回声消除）。
#ifndef SPB_AEC_FACADE_H_
#define SPB_AEC_FACADE_H_

#include <stdint.h>

#if defined(_WIN32)
#if defined(SPB_AEC_FACADE_BUILD)
#define SPB_AEC_API __declspec(dllexport)
#else
#define SPB_AEC_API __declspec(dllimport)
#endif
#else
#define SPB_AEC_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// 处理配置位掩码。
enum {
  SPB_AEC_AEC = 1 << 0,   // 回声消除（AEC3）
  SPB_AEC_NS = 1 << 1,    // 噪声抑制（kHigh）
  SPB_AEC_AGC = 1 << 2,   // 自动增益（AGC2）
  SPB_AEC_HPF = 1 << 3,   // 高通滤波
};

// 创建实例；失败返回 NULL。sample_rate_hz 只接受 16000 / 48000，
// 帧长 samples = sample_rate_hz / 100。所有调用必须串行（内部有互斥锁）。
SPB_AEC_API void* spb_apm_create(int flags, int sample_rate_hz);

// 喂参考信号：实际正在播放的 PCM（不是"已入队"）。samples 必须为帧长。
SPB_AEC_API int spb_apm_reverse(void* handle, const int16_t* pcm, int samples);

// 处理采集帧。delay_ms 为 render→capture 的估计延迟（0–1000）。
// 关闭 AEC 时原样拷贝。samples 必须为帧长。
SPB_AEC_API int spb_apm_capture(void* handle,
                                const int16_t* pcm,
                                int16_t* out,
                                int samples,
                                int delay_ms);

// 重置自适应状态（切换设备或播放路径变化后调用）。
SPB_AEC_API void spb_apm_reset(void* handle);

// 参考信号自抓（Windows：默认播放端点的 WASAPI loopback；其他平台返回 -1）。
//
// 启动后由内部线程持续抓取实际正在播放的混音、转成 16 kHz 单声道后喂进
// reverse 流——调用方不必再自己喂参考信号。返回 0 成功，负值失败
// （原因见 spb_apm_reference_error）。start 可重复调用（幂等）。
SPB_AEC_API int spb_apm_reference_start(void* handle);
SPB_AEC_API void spb_apm_reference_stop(void* handle);
// 1 = 正在抓取（诊断用）。
SPB_AEC_API int spb_apm_reference_running(void* handle);

// 参考信号自抓失败原因码（诊断用）：0 = 没失败（或正在抓取）。
// 只报「失败」不够——无声卡、混音格式不认识、COM 起不来要能分开。
enum {
  SPB_APM_REF_OK = 0,
  SPB_APM_REF_ERR_HANDLE = 1,       // 无效句柄
  SPB_APM_REF_ERR_NO_AEC = 2,       // 未启用 AEC，没参考信号可喂
  SPB_APM_REF_ERR_UNSUPPORTED = 3,  // 非 Windows
  SPB_APM_REF_ERR_COM = 4,          // CoInitializeEx 失败
  SPB_APM_REF_ERR_NO_ENDPOINT = 5,  // 没有默认播放端点（无声卡）
  SPB_APM_REF_ERR_ACTIVATE = 6,     // 激活 IAudioClient 失败
  SPB_APM_REF_ERR_MIX_FORMAT = 7,   // 取混音格式失败
  SPB_APM_REF_ERR_FORMAT = 8,       // 混音格式不支持（只认 32f / 16 PCM）
  SPB_APM_REF_ERR_INIT = 9,         // IAudioClient::Initialize 失败
  SPB_APM_REF_ERR_SERVICE = 10,     // GetService(IAudioCaptureClient) 失败
  SPB_APM_REF_ERR_START = 11,       // IAudioClient::Start 失败
};
SPB_AEC_API int spb_apm_reference_error(void* handle);

// 实测 render→capture 延迟（诊断用）：参考信号与采集信号做互相关求峰。
//
// **不是** `AudioProcessing::GetStatistics()` 的 delay 字段——m159 实测那个
// 字段只是把 `set_stream_delay_ms` 的提示值回显（提示 80 报 64、提示 0 报 0），
// `delay_median_ms` / `delay_stddev_ms` 即使跑 30 s 也一直为空。这里自己算：
// 取最近 1 秒的参考与采集（降采样到 2 kHz），在 0..500 ms 内找归一化互相关峰。
//
// 返回 0 成功（*delay_ms / *confidence 已写入；confidence 为相关峰绝对值 0..1）；
// 返回 -1 表示样本不足或没有明显峰（此时两个输出参数不动）。
SPB_AEC_API int spb_apm_delay_estimate(void* handle, int* delay_ms,
                                       double* confidence);

// 纯函数：交错 float PCM → 16 kHz 单声道 int16（loopback 与测试共用）。
//
// channels 1..8，sample_rate_hz >= 16000（低于 16 kHz 直接拒绝：上采样没有
// 抗镜像处理，宁可报错也不喂假参考）。按面积平均（boxcar）降采样，对 48 kHz
// 即 3:1 均值，兼作抗混叠。返回写入 out 的样本数，出错返回负值。
SPB_AEC_API int spb_apm_downmix_resample_16k(const float* src, int frames,
                                             int channels, int sample_rate_hz,
                                             int16_t* out, int out_capacity);

SPB_AEC_API void spb_apm_destroy(void* handle);

// 返回上游 WebRTC 里程碑号 * 1000 + 包版本，例如 159000；仅用于诊断。
SPB_AEC_API int spb_apm_version(void);

#ifdef __cplusplus
}
#endif

#endif  // SPB_AEC_FACADE_H_
