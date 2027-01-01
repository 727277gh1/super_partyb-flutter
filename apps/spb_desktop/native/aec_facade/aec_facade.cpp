#include "aec_facade.h"

#include <algorithm>
#include <atomic>
#include <limits>
#include <cmath>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

#if defined(_WIN32)
// WASAPI loopback（参考信号自抓）。仅 Windows 编；其他平台两个入口返回 -1。
// NOMINMAX 必须先于 windows.h：它的 min/max 宏会把 WebRTC 头文件里的
// `std::numeric_limits<...>::max()` 拆成语法错误（MSVC C2589）。
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <objbase.h>
#endif

#include "api/audio/audio_processing.h"
#include "delay_estimator.h"
#include "api/audio/builtin_audio_processing_builder.h"
#include "api/environment/environment_factory.h"

#ifndef SPB_APM_VERSION
#define SPB_APM_VERSION 0
#endif

namespace {

// APM 原生采样率：采集流是 16 kHz（WakeWordMfcc），48 kHz 作对照/高保真路径。
bool IsSupportedRate(int hz) { return hz == 16000 || hz == 48000; }

struct Engine {
  Engine(int f, int rate)
      : flags(f), sample_rate_hz(rate), samples_per_frame(rate / 100) {
    webrtc::AudioProcessing::Config config;
    config.echo_canceller.enabled = (flags & SPB_AEC_AEC) != 0;
    // AEC3 默认强制内置高通（频域线性相位，约 5 ms 延迟且相位非线性）；
    // 由 HPF 位统一控制，关闭时输出对近端更透明。
    config.echo_canceller.enforce_high_pass_filtering =
        (flags & SPB_AEC_HPF) != 0;
    config.noise_suppression.enabled = (flags & SPB_AEC_NS) != 0;
    config.noise_suppression.level =
        webrtc::AudioProcessing::Config::NoiseSuppression::kHigh;
    config.gain_controller2.enabled = (flags & SPB_AEC_AGC) != 0;
    config.high_pass_filter.enabled = (flags & SPB_AEC_HPF) != 0;

    webrtc::BuiltinAudioProcessingBuilder builder(config);
    apm = builder.Build(webrtc::CreateEnvironment());
    if (!apm) return;
    ok = apm->Initialize() == webrtc::AudioProcessing::kNoError;
  }

  std::mutex mutex;
  const int flags;
  const int sample_rate_hz;
  const int samples_per_frame;  // APM 以 10 ms 为单位：16 kHz→160，48 kHz→480

  // 实测延迟估计（互相关）：参考与采集各自入环，诊断接口按需计算。
  spb_aec::DelayEstimator delay;

  // 参考信号自抓（Windows WASAPI loopback）；见 spb_apm_reference_start。
  std::thread reference_thread;
  std::atomic<bool> reference_running{false};
  std::atomic<bool> reference_stop{false};
  std::atomic<int> reference_error{SPB_APM_REF_OK};
  webrtc::scoped_refptr<webrtc::AudioProcessing> apm;
  bool ok = false;
};

}  // namespace

extern "C" {

void* spb_apm_create(int flags, int sample_rate_hz) {
  if (!IsSupportedRate(sample_rate_hz)) return nullptr;
  try {
    std::unique_ptr<Engine> engine(new Engine(flags, sample_rate_hz));
    if (!engine->ok) return nullptr;
    return engine.release();
  } catch (...) {
    return nullptr;
  }
}

int spb_apm_reverse(void* handle, const int16_t* pcm, int samples) {
  if (!handle || !pcm) return -1;
  auto& e = *static_cast<Engine*>(handle);
  if (samples != e.samples_per_frame) return -1;
  std::lock_guard<std::mutex> lock(e.mutex);
  if ((e.flags & SPB_AEC_AEC) == 0) return 0;
  if (e.sample_rate_hz == 16000) e.delay.PushReference(pcm, samples);
  const webrtc::StreamConfig stream(e.sample_rate_hz, /*num_channels=*/1);
  // 原地处理：reverse 方向的 16 bit 接口不改动输入，但 API 要求提供 dest。
  return e.apm->ProcessReverseStream(pcm, stream, stream,
                                     const_cast<int16_t*>(pcm));
}

int spb_apm_capture(void* handle,
                    const int16_t* pcm,
                    int16_t* out,
                    int samples,
                    int delay_ms) {
  if (!handle || !pcm || !out) return -1;
  if (delay_ms < 0 || delay_ms > 1000) return -1;
  auto& e = *static_cast<Engine*>(handle);
  if (samples != e.samples_per_frame) return -1;
  std::lock_guard<std::mutex> lock(e.mutex);
  if ((e.flags & SPB_AEC_AEC) == 0) {
    std::copy(pcm, pcm + samples, out);
    return 0;
  }
  if (e.sample_rate_hz == 16000) e.delay.PushCapture(pcm, samples);
  const webrtc::StreamConfig stream(e.sample_rate_hz, /*num_channels=*/1);
  e.apm->set_stream_delay_ms(delay_ms);
  return e.apm->ProcessStream(pcm, stream, stream, out);
}

int spb_apm_delay_estimate(void* handle, int* delay_ms, double* confidence) {
  if (!handle || !delay_ms || !confidence) return -1;
  auto& e = *static_cast<Engine*>(handle);
  std::lock_guard<std::mutex> lock(e.mutex);
  return e.delay.Estimate(delay_ms, confidence) ? 0 : -1;
}

// 交错 float → 16 kHz 单声道 int16。面积平均降采样（见头文件）。
int spb_apm_downmix_resample_16k(const float* src,
                                 int frames,
                                 int channels,
                                 int sample_rate_hz,
                                 int16_t* out,
                                 int out_capacity) {
  if (!src || !out || frames < 0 || out_capacity < 0) return -1;
  if (channels < 1 || channels > 8) return -1;
  if (sample_rate_hz < 16000 || sample_rate_hz > 192000) return -1;
  if (frames == 0) return 0;

  std::vector<double> mono(static_cast<size_t>(frames));
  const double scale = 1.0 / channels;
  for (int i = 0; i < frames; ++i) {
    double acc = 0;
    for (int c = 0; c < channels; ++c) {
      acc += static_cast<double>(src[static_cast<size_t>(i) * channels + c]);
    }
    mono[static_cast<size_t>(i)] = acc * scale;
  }

  constexpr int kOutRate = 16000;
  const double step = static_cast<double>(sample_rate_hz) / kOutRate;
  const int out_count =
      std::min(out_capacity, static_cast<int>(frames / step));
  for (int j = 0; j < out_count; ++j) {
    const double start = j * step;
    const double end = start + step;
    const int i0 = static_cast<int>(std::floor(start));
    const int i1 = static_cast<int>(std::ceil(end));
    double acc = 0, wsum = 0;
    for (int i = i0; i < i1; ++i) {
      if (i < 0 || i >= frames) continue;
      const double w =
          std::min(end, static_cast<double>(i + 1)) -
          std::max(start, static_cast<double>(i));
      if (w <= 0) continue;
      acc += mono[static_cast<size_t>(i)] * w;
      wsum += w;
    }
    const double v = wsum > 0 ? acc / wsum : 0.0;
    out[j] = static_cast<int16_t>(
        std::clamp(std::lround(v * 32767.0), -32768L, 32767L));
  }
  return out_count;
}

void spb_apm_reset(void* handle) {
  if (!handle) return;
  auto& e = *static_cast<Engine*>(handle);
  std::lock_guard<std::mutex> lock(e.mutex);
  e.apm->Initialize();
}

}  // extern "C"（C++ 辅助：模板与匿名命名空间不能有 C linkage，MSVC C2894）

namespace {

// 把 16 kHz 单声道参考帧按引擎帧长切片喂进 reverse 流。
void FeedReference(Engine& e, const int16_t* pcm, int samples) {
  int offset = 0;
  while (offset + e.samples_per_frame <= samples) {
    std::lock_guard<std::mutex> lock(e.mutex);
    if ((e.flags & SPB_AEC_AEC) != 0) {
      if (e.sample_rate_hz == 16000) {
        e.delay.PushReference(pcm + offset, e.samples_per_frame);
      }
      const webrtc::StreamConfig stream(e.sample_rate_hz, /*num_channels=*/1);
      const int16_t* frame = pcm + offset;
      e.apm->ProcessReverseStream(frame, stream, stream,
                                  const_cast<int16_t*>(frame));
    }
    offset += e.samples_per_frame;
  }
}

#if defined(_WIN32)

template <typename T>
void Release(T*& p) {
  if (p) {
    p->Release();
    p = nullptr;
  }
}

// 默认播放端点的 WASAPI loopback 抓取循环（在独立线程里跑）。
int RunLoopback(Engine& e) {
  if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {
    e.reference_error.store(SPB_APM_REF_ERR_COM);
    return -1;
  }
  struct ComScope {
    ~ComScope() { CoUninitialize(); }
  } com_scope;

  IMMDeviceEnumerator* enumerator = nullptr;
  IMMDevice* device = nullptr;
  IAudioClient* client = nullptr;
  IAudioCaptureClient* capture = nullptr;
  int rc = -1;
  int error = SPB_APM_REF_OK;
  WAVEFORMATEX* mix = nullptr;

  do {
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                reinterpret_cast<void**>(&enumerator)))) {
      error = SPB_APM_REF_ERR_COM;
      break;
    }
    if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole,
                                                   &device))) {
      error = SPB_APM_REF_ERR_NO_ENDPOINT;
      break;
    }
    if (FAILED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                reinterpret_cast<void**>(&client)))) {
      error = SPB_APM_REF_ERR_ACTIVATE;
      break;
    }
    if (FAILED(client->GetMixFormat(&mix)) || !mix) {
      error = SPB_APM_REF_ERR_MIX_FORMAT;
      break;
    }

    const bool is_float = mix->wFormatTag == WAVE_FORMAT_IEEE_FLOAT ||
                          (mix->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
                           mix->wBitsPerSample == 32);
    if (!is_float && !(mix->wFormatTag == WAVE_FORMAT_PCM &&
                       mix->wBitsPerSample == 16)) {
      error = SPB_APM_REF_ERR_FORMAT;
      break;  // 只认 32f / 16 PCM，其余不猜
    }
    if (FAILED(client->Initialize(AUDCLNT_SHAREMODE_SHARED,
                                  AUDCLNT_STREAMFLAGS_LOOPBACK, 0, 0, mix,
                                  nullptr))) {
      error = SPB_APM_REF_ERR_INIT;
      break;
    }
    if (FAILED(client->GetService(__uuidof(IAudioCaptureClient),
                                  reinterpret_cast<void**>(&capture)))) {
      error = SPB_APM_REF_ERR_SERVICE;
      break;
    }
    if (FAILED(client->Start())) {
      error = SPB_APM_REF_ERR_START;
      break;
    }
    rc = 0;

    const int channels = mix->nChannels;
    const int rate = static_cast<int>(mix->nSamplesPerSec);
    std::vector<float> interleaved;
    std::vector<int16_t> mono16;
    while (!e.reference_stop.load()) {
      ::Sleep(10);
      UINT32 packet = 0;
      while (SUCCEEDED(capture->GetNextPacketSize(&packet)) && packet > 0) {
        BYTE* data = nullptr;
        UINT32 frames = 0;
        DWORD flags = 0;
        if (FAILED(capture->GetBuffer(&data, &frames, &flags, nullptr,
                                      nullptr))) {
          break;
        }
        if (frames > 0) {
          const int total = static_cast<int>(frames) * channels;
          interleaved.resize(static_cast<size_t>(total));
          if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
            std::fill(interleaved.begin(), interleaved.end(), 0.0f);
          } else if (is_float) {
            std::copy_n(reinterpret_cast<const float*>(data), total,
                        interleaved.begin());
          } else {
            const int16_t* src = reinterpret_cast<const int16_t*>(data);
            for (int i = 0; i < total; ++i) {
              interleaved[static_cast<size_t>(i)] = src[i] / 32768.0f;
            }
          }
          mono16.resize(static_cast<size_t>(frames) * 2 + 8);
          const int n = spb_apm_downmix_resample_16k(
              interleaved.data(), static_cast<int>(frames), channels, rate,
              mono16.data(), static_cast<int>(mono16.size()));
          if (n > 0) FeedReference(e, mono16.data(), n);
        }
        capture->ReleaseBuffer(frames);
      }
    }
    client->Stop();
  } while (false);

  if (mix) CoTaskMemFree(mix);
  Release(capture);
  Release(client);
  Release(device);
  Release(enumerator);
  e.reference_error.store(error);
  return rc;
}

#endif  // _WIN32

}  // namespace

extern "C" {

int spb_apm_reference_start(void* handle) {
  if (!handle) return -1;
  auto& e = *static_cast<Engine*>(handle);
  if (e.reference_running.load()) return 0;  // 幂等
#if defined(_WIN32)
  if ((e.flags & SPB_AEC_AEC) == 0) {
    e.reference_error.store(SPB_APM_REF_ERR_NO_AEC);
    return -1;  // 没开 AEC 就没参考信号可喂
  }
  e.reference_error.store(SPB_APM_REF_OK);
  e.reference_stop.store(false);
  e.reference_running.store(true);
  // 先同步探一次设备：拿不到端点时立刻返回失败，而不是「启动成功但永远没数据」。
  e.reference_thread = std::thread([&e]() {
    const int rc = RunLoopback(e);
    if (rc != 0) e.reference_running.store(false);
  });
  // 给线程一点时间初始化 COM/设备；失败会在下面被观测到。
  ::Sleep(120);
  if (!e.reference_running.load()) {
    e.reference_stop.store(true);
    if (e.reference_thread.joinable()) e.reference_thread.join();
    return -1;
  }
  return 0;
#else
  e.reference_error.store(SPB_APM_REF_ERR_UNSUPPORTED);
  return -1;
#endif
}

void spb_apm_reference_stop(void* handle) {
  if (!handle) return;
  auto& e = *static_cast<Engine*>(handle);
  e.reference_stop.store(true);
  if (e.reference_thread.joinable()) e.reference_thread.join();
  e.reference_running.store(false);
}

int spb_apm_reference_running(void* handle) {
  if (!handle) return 0;
  auto& e = *static_cast<Engine*>(handle);
  return e.reference_running.load() ? 1 : 0;
}

int spb_apm_reference_error(void* handle) {
  if (!handle) return SPB_APM_REF_ERR_HANDLE;
  auto& e = *static_cast<Engine*>(handle);
  return e.reference_error.load();
}

void spb_apm_destroy(void* handle) {
  if (!handle) return;
  spb_apm_reference_stop(handle);
  delete static_cast<Engine*>(handle);
}

int spb_apm_version(void) { return SPB_APM_VERSION; }

}  // extern "C"
