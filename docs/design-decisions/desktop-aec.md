# 桌面端回声消除（AEC）

### 6.127 桌面端回声消除：用 WebRTC APM 预编译包做「只采集 + 只处理」，数字回环在 CI 守，物理指标待真机

**现状**：桌面端没有回声消除。`record ^7.2.0` 的平台能力表里 echo cancel 只有
Android / iOS / macOS / Web，**Windows 一栏为空**（`speech_record_config.dart` 的
`echoCancel: mobile` 就是被这个限制钉住的）。免手语音靠两道闸绕开外放回声：播报
停播后 600 ms 尾部时间闸 + 播报期口令的头部能量闸（见 §6.121）。两道闸只在
「半双工、播报时不听」成立；连续对话与「边播边听」做不到。

**选型**（对比见提交讨论，结论保留如下）：

| 方案 | 结论 |
|---|---|
| Windows 系统 DSP（`AudioGraph` / `MediaCapture` Default） | 只能消「整机混音」、无法只针对 App 播放，且开关不可控 |
| `flutter_webrtc` / `telosnex_audio` | 参考信号绑死在自己的 mixer / PeerConnection 上，不能「只处理」，整包体积大 |
| **`webrtc-audio-processing` 预编译包（选用）** | 纯 APM（AEC3 + NS + AGC + HPF），无 PeerConnection；BSD-3；每平台约 1 MB；Windows / macOS / Linux / Android / iOS 都有 release |

固定版本 `m159.8154.1.0`（WebRTC M159 分支，包版本 `webrtc-audio-processing-3`），
资产按 sha256 校验后解包；不从源码构建（需 Meson + abseil，多一套不稳定因素）。
上游 API 不稳定，**主版本号变即不兼容**，升级要重新编 facade。

**结构**（本次已落地）：

| 层 | 文件 | 职责 |
|---|---|---|
| C ABI | `apps/spb_desktop/native/aec_facade/aec_facade.h` | 6 个函数：`spb_apm_create/reverse/capture/reset/destroy/version`；单声道 10 ms 帧，采样率 16 kHz（160 样本，生产）或 48 kHz（480 样本，对照 kiarina/labs 的 `aec_engine`） |
| 实现 | `.../aec_facade.cpp` | `BuiltinAudioProcessingBuilder` + `CreateEnvironment`；flags 位控制 AEC / NS(kHigh) / AGC2 / HPF；`ProcessReverseStream` / `ProcessStream`；互斥锁串行 |
| 参考信号自抓 | `.../aec_facade.cpp`（Windows 条件编译段） | `spb_apm_reference_start/stop/running/error`：默认播放端点的 **WASAPI loopback** 线程，抓实际混音 → `spb_apm_downmix_resample_16k`（纯函数，CI 可测）→ 喂 reverse 流；失败按 `SPB_APM_REF_ERR_*`（1..11）报原因，不只报 −1 |
| 延迟实测 | `.../delay_estimator.h` | `spb_apm_delay_estimate`：参考/采集各入 1 秒环，降采样到 2 kHz，0..500 ms 内找归一化互相关峰，报 `delay_ms` + `confidence` |
| 构建 | `.../CMakeLists.txt` | `SPB_APM_ROOT` 指向解包目录；`SPB_APM_VERSION` 注入诊断号；Windows 挂进 `apps/spb_desktop/windows/CMakeLists.txt`，Linux 可独立构建 |
| 验收 | `.../tests/digital_test.cpp` | 数字回环（合成信号，无麦克风/扬声器），阈值即 kiarina 数字验收口径 |
| Dart 契约 | `spb_platform/lib/src/echo_canceller.dart` | `EchoCanceller` 接口 + `NoopEchoCanceller`；`frameSamples` 由采样率派生（默认 16 kHz / 160 样本，与采集流一致） |
| Dart 绑定 | `spb_platform/lib/src/echo_canceller_ffi.dart` | `WebRtcApmEchoCanceller`（`dart:ffi` → `spb_aec_facade.dll`）+ `openDesktopEchoCanceller()`（非 Windows / DLL 缺失返回 null，调用方退回空实现）；`ApmFlags.speechInput` 只开 AEC |
| 采集接线 | `spb_platform/lib/src/echo_pipeline.dart` | `echoCancelledPcmStream`：字节流按 10 ms 重切帧过 AEC；`EchoReferenceSource` 契约（外部参考信号，尚无生产实现）；`RecordPcmAudioSource` 自动接入，拿不到 AEC 即零成本直通 |
| 参考信号接线 | `spb_platform/lib/src/pcm_audio_source.dart` | 没有外部 `farEnd` 时调 `EchoCanceller.startReferenceCapture()`（Windows loopback），失败只记一条日志继续跑 |

上游只导出 C++ 类（`webrtc::scoped_refptr` / `absl` 类型），**不能直接 `dart:ffi`**，
所以必须这层 C facade；facade 与该 DLL 须同族 MSVC、同 CRT（`/MD`）、C++20，
由 `flutter build windows` 的 CMake 一起编，产物与 `webrtc-audio-processing-3.dll`
一起进 `Release/`（VC++ 运行库沿用 CI 现有拷贝步骤）。

**参考信号是成败关键**：AEC3 的 `ProcessReverseStream` 必须吃「实际提交给 DAC 的
PCM」，不是「已入队」。kiarina 的 Windows 实测（真实扬声器/麦克风）只有
11.18 / 7.59 dB 物理 ERLE、双讲 1.29 dB，参考相关仅 0.04–0.12——数字回环 61 dB
但物理不达标，主因是参考对齐与设备非线性，**不是** AEC3 本身。故：
`delay_ms` 由播放路径的真实 render→capture 延迟给出（`IAudioClock` 或等效），
播放设备/路径变化后调 `spb_apm_reset`。

**本次选了 WASAPI loopback（抓默认播放端点的混音）**，而不是改播放栈去 tap
`ReleaseBuffer` 前的 PCM：`media_kit`（libmpv）不暴露 PCM，换播放栈是另一个量级
的改动，且要先解码 TTS 音频（服务端产物是文件，不是裸 PCM）。代价是已知的：
loopback 的延迟不可控（含端点缓冲），且抓到的是**整机混音**（别的 App 的声音也会
进参考信号）——AEC3 会自己估延迟，但收敛慢、残余更多。若真机实测物理 ERLE 不达标，
下一步就是改播放栈（kiarina 的做法）而不是继续调 loopback 参数。

纯函数部分（float 交错 → 16 kHz 单声道 int16，面积平均降采样）在 CI 有测试：
48 kHz 立体声 1 kHz 正弦 → 长度 16000、峰值 8075（双声道平均后 0.25 幅度）、
过零 1999 次；44.1 kHz 折算 16000；8 kHz / 0 声道 / 空指针一律拒绝。设备 I/O 那层
（COM + `IAudioClient` + loopback 标志）只由 `aec-facade-windows` 编译验证，**运行时
没有声卡可测**。

**数字回环验证（本次实测，Linux x86_64，APM m159，AEC-only 配置，18 s 场景评最后 3 s）**：

| 场景 | 指标 | 16 kHz（生产） | 48 kHz | 阈值 |
|---|---|---|---|---|
| far-only | ERLE | 77.46 dB | 72.05 dB | ≥ 15 dB |
| near-only | 能量增益 | 0.00 dB | −0.67 dB | ±3 dB |
| double-talk | 近端增益 / 回声改善 | −5.53 dB / 30.27 dB | −6.80 dB / 41.42 dB | ≥ −8 dB / ≥ 6 dB |
| 全开（AEC+NS+AGC+HPF） | far-only ERLE | 71.11 dB | 71.47 dB | 仅验证链路可跑 |

16 kHz 是生产配置（采集流就是 16 kHz，采集路径不重采样）；APM 原生支持 16 kHz，
两档跑同一组阈值。Windows runner（MSVC 构建）同口径通过。

实测得到的三条硬事实（写进测试注释，避免以后被当 bug 修）：

1. **测试信号必须宽带**：AEC3 的自适应滤波在窄带调性信号上条件数极差——同一份库
   实测纯谐波 9–12 dB、白噪 74 dB、谐波+足够底噪 38–51 dB。真实语音的擦音/瞬态
   是宽带的，故信号用「白噪 → 150 Hz 高通 + 4 kHz 低通 → 4 Hz 平滑包络」。
   另外包络必须平滑：硬门控的脉冲会被滤波器组抹开。
2. **指标用能量比，不用波形相关**：AEC3 的分析/合成滤波器组对宽带信号引入相位
   失真（near-only 波形相关只有 0.6 左右，能量却几乎不变）；AEC3 默认强制的内置
   高通（`enforce_high_pass_filtering`）还会把它推到负值。幅度谱平坦（≥ 80 Hz 约
   −0.5 dB），故判质量看能量。facade 用 `SPB_AEC_HPF` 位同时控制
   `high_pass_filter.enabled` 与 `enforce_high_pass_filtering`，默认关闭。
3. **每个场景用独立实例**：`spb_apm_reset` 走 `AudioProcessing::Initialize()`，
   清理不彻底（复用与独立实例的双讲近端增益差约 2 dB）。双讲近端增益在合成宽带
   双讲下本就只有 −4 ~ −7 dB（残余回声抑制会吃掉几 dB 近端），故阈值取 −8 dB，
   强判据是回声改善。

**验证边界**：CI 只能守「编译通过 + 数字指标」；物理 ERLE / 双讲 / 真实 TTS 对齐
必须真机（§9），本机（Linux LXC）没有 Windows 也没有声卡，**Windows 构建与物理指标
均未验证**。首次真机验收要记录：far-only ERLE、双讲近端增益、`delay_ms` 估计误差、
与 600 ms 时间闸共存时的行为。

**怎么用 GitHub 的 Windows 环境（本机没有 MSVC）**：

| job | 跑什么 | 墙钟 | 守什么 |
|---|---|---|---|
| `aec-facade`（ubuntu-24.04） | 下载 Linux 包 → cmake → ctest | 约 1 min | 数字回环指标 |
| `aec-facade-windows`（windows-2022） | 下载 Windows 包 → MSVC cmake → `dumpbin /dependents` → ctest | 约 1–2 min | MSVC 编译、预编译包 ABI/CRT 匹配、数字回环 |
| `build-windows`（windows-2022） | 下载包 → `SPB_APM_ROOT` → `flutter build windows` → 拷 VC++ 运行库 → 上传 artifact | 约 9 min | facade 与 APM DLL 真进 `Release/` |

- 触发：push 到分支开 PR（`pull_request`）、或 `gh workflow run ci.yml --ref <分支>`
  （`workflow_dispatch`）。
- 两个 Windows job 用同一份包与 sha256（`windows_x86_64.zip`，
  `4edac27a…f0956`），升级时三处同改：版本号、sha256、`SPB_APM_VERSION`。
- 数字回环**不需要声卡**，所以 Windows runner 能直接跑；`dumpbin /dependents`
  打印 facade 与测试 exe 的依赖，用来确认没有漏 VC++ 运行库、也没拉进 libwebrtc 整包。
- 迭代顺序：先让 `aec-facade-windows` 绿（1 分钟回路）再碰 `build-windows`；
  后者有门禁 `Verify AEC DLLs in bundle`：`Release/` 必须同时有
  `spb_aec_facade.dll` 与 `webrtc-audio-processing-3-2.dll`。
  首次接入时真实踩到：`SPB_APM_RUNTIME_LIBS` 在 `add_subdirectory` 的子目录
  作用域里设，父目录看不到，`install(FILES ...)` 拿到空列表，两个 aec job 与
  `build-windows` 全绿而产物缺 APM DLL——故变量必须进 CACHE。
- 预编译包只有 Release 构建（`/MD`、`_ITERATOR_DEBUG_LEVEL=0`），facade 在
  MSVC 下强制同一套 CRT，Debug/Profile 配置也不改——否则跨边界传 C++ 对象会崩。
- `SPB_APM_ROOT` 未设置时 `windows/CMakeLists.txt` 只警告不构建 facade（功能降级，
  不阻断既有产物）；CI 两个 job 都必须拿到包。

**Dart 侧（采集链路已接，参考信号未接）**：`spb_platform` 有 `EchoCanceller` 契约、
`NoopEchoCanceller` 与 `WebRtcApmEchoCanceller`（FFI）；`openDesktopEchoCanceller()`
在非 Windows 或 DLL 缺失时返回 null，上层退回空实现（缺 AEC 是降级不是崩溃）。
`RecordPcmAudioSource` 构造时自动尝试打开 AEC，拿不到就原样返回采集流（零成本直通），
拿到就套 `echoCancelledPcmStream`（10 ms 重切帧）。`build-windows` 里有 `Dart FFI smoke`：
用 `SPB_AEC_FACADE_DIR` 指向**打包产物目录**，在 Windows 上跑
`echo_canceller_windows_test.dart`（真 DLL：version 非零、far-only ERLE ≥ 15 dB、
near-only 增益 ±3 dB）；Linux 上该文件整组跳过（证据在 C++ 侧）。

**延迟怎么测（`spb_apm_delay_estimate`）**：`AudioProcessing::GetStatistics()` 的
delay 字段**不能用**——m159 实测它只是把 `set_stream_delay_ms` 的提示值回显（提示
80 报 64、提示 0 报 0、不设报 12），`delay_median_ms` / `delay_stddev_ms` 跑 30 s
也一直为空，`erle_db` 恒 0.18 而实测 ERLE 是 80 dB。故自己算互相关：参考与采集
各入 1 秒环（按喂进来的顺序），降采样到 2 kHz，在 0..500 ms 内找归一化峰，报
`delay_ms` + `confidence`（< 0.2 不出值）。数字回环注入 0/40/80/150/300 ms 全部
估到**同值、置信度 1.00**；`aec-facade` 断言 80 ± 8 ms，Windows 上再由 Dart FFI
断言一次。诊断面板一行：`实测播报→采集延迟：80 ms（互相关置信度 0.90）`。

**诊断面板能看到什么**（`voice_activation_settings.dart` 直接渲染 `report`）：

| 状态 | 面板行 | 来源 |
|---|---|---|
| AEC 是否启用 + facade 版本 + 参考信号来源 | `桌面端回声消除：WebRTC APM 已启用（facade 159000）；参考信号：WASAPI loopback 自抓` / `未抓到（无参考，等于透传）` / `不可用（采集直通，退回时间闸与能量闸）` | `RecordPcmAudioSource.readEchoRuntimeState()`（`EchoRuntimeReporter`） |
| 实测延迟 + 置信度 | `实测播报→采集延迟：80 ms（互相关置信度 0.90）` | `EchoDelayReporter` |
| 自抓失败原因 | `参考信号：未抓到（无参考，等于透传；原因：没有默认播放端点（无声卡））` | `EchoRuntimeState.referenceErrorCode` ← `spb_apm_reference_error`（12 个码，`echoReferenceErrorLabel` 逐个给中文） |
| 系统 AEC 标签 | 移动端仍是 Android/iOS 的 probe 结果；桌面端启用时是 `AecStatus.desktopApm`，**不再**显示「未请求系统 AEC」 | `probeSpeechAec()` + `_open` 覆盖 |

没有采集源上报时（测试假设备）这三行都不出现，不写「未知」占位。

**`delay_ms` 提示值仍是 0（有意）**：数字回环里 hint=0 也有 77 dB ERLE，AEC3 自己
能收敛；而 loopback 架构下这个提示的理论值其实是 `L_mic − L_loop`（采集交帧延迟
减 loopback 抓取延迟），可能为负，ABI 只收 0..1000。等真机拿到 `delay_estimate`
的中位数再决定要不要回填。

**尚未接的部分**（缺了它 AEC 还不起作用，别把「接线完成」当成「回声已消」）：

1. **真机验收**：物理 ERLE / 双讲 / 与 600 ms 时间闸共存行为——本机没有声卡也没有
   Windows，一行都没验过。loopback 的延迟与整机混音代价只有在真机上才知道有多大。
2. **两道闸是否放行**：AEC 起效后，600 ms 尾部时间闸与播报期头部能量闸应能放宽，
   但放宽多少必须由真机数据决定（现在保持原样，行为零变化）。
3. **自抓状态进诊断**：loopback 起不来时只有一条 `SpbLog.info`，诊断面板还看不到。
