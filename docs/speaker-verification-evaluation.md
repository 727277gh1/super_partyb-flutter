# 声纹分档评测：有声时长与会话隔离

## 目的与范围

本记录描述离线评测脚本如何按**累计 RMS 活动帧时长**构造语音片段，并按不同会话组隔离注册与测试片段，同时保存本轮探索性运行过程和结果。

此评测用于检查声纹 embedding（CAM++ 与 ERes2Net-Base 两轮）在不同片段长度下的分数分布；不是目标设备的认证，也不是阈值校准结论。运行时的 RMS 门控和分档时长已采用相同的 20 ms 帧与活动条件，但 RMS 活动帧只是有声时长的近似，不是神经 VAD。

## 评测实现

工具：[`tools/speaker_eval/eval.py`](../tools/speaker_eval/eval.py)

### 有声时长片段

- 音频转为 16 kHz 单声道后，以 320 samples（20 ms）为一帧计算 RMS。
- 活动条件与运行时声纹前处理一致：`RMS > max(0.0005, peak_RMS × 0.05)`。
- 1 秒和 3 秒片段分别累计 50、150 个活动帧；片段时长不包含未活动帧和边缘上下文。
- 相邻活动帧间隔不超过 1 秒时保留在同一段，间隔超过 1 秒则另起片段。内部短停顿仍保留在送给声纹模型的 PCM 里，但不增加有声时长。
- 活动帧不会在片段间重复使用；每段首尾最多另带一帧上下文供 embedding 使用。

### 会话隔离

- 默认按音频文件的父目录分组为 session；LibriSpeech `dev-clean` 的布局为 `<speaker>/<chapter>/<utterance>.flac`，因此本次将 chapter 目录当作**会话代理**。
- 每位说话人用固定随机种子选一个会话作 enrollment，最多使用其中前三个有效片段求平均向量；其他会话的片段只用于测试。
- 1 秒和 3 秒档使用同一份按 speaker 选出的 enrollment session 划分。若所选注册会话片段不足，或没有其他测试会话，该 speaker 在相应档位跳过，不回退到同会话切分。
- 输出的 target/impostor trial 数量不是独立样本数：同一说话人的多个 chapter、片段及交叉冒认配对存在相关性。

## 数据与环境

- 语料：LibriSpeech `dev-clean`，本机解压目录 `/tmp/LibriSpeech/dev-clean`。
- 实际结构：40 位 speaker、97 个 speaker/chapter 目录。按文件名首段解析 speaker ID；不使用章节目录名当 speaker ID。
- 快速抽样：每个 speaker/session 最多取 5 个有效片段（`MAX_SEG=5`），减少耗时；因此本轮不是全量语料统计。
- 已记录的环境：Python 3.11.2、sherpa-onnx 2.0.4、NumPy 2.4.6、soundfile 0.14.0；
  CAM++ 轮用旧资产 `campplus-cn.onnx`，ERes2Net-Base 轮用 sherpa-onnx release
  `3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx`（39,593,762 字节，SHA256
  `f1ee61be…`，即现仓库资产 `eres2net-base-cn.onnx`）。

### 重跑命令

```bash
cd /home/jim/<gitea-host>/dever/super_partyb-flutter
MAX_SEG=5 timeout 400 ~/.venvs/speaker_eval/bin/python \
  tools/speaker_eval/eval.py score /tmp/LibriSpeech/dev-clean
# 指定其它模型（对比轮）：
MAX_SEG=5 timeout 400 ~/.venvs/speaker_eval/bin/python \
  tools/speaker_eval/eval.py --model /tmp/spk_models/eres2net_base.onnx \
  score /tmp/LibriSpeech/dev-clean
```

无 `MAX_SEG` 时评估所有可用片段，耗时更长。若数据不是 LibriSpeech 的 speaker/chapter 目录布局，应确认其父目录确实代表不重叠会话；平铺文件可用 `--session-by filename`，但这仅把**单个文件**当一个 session，不能把同一次录音拆成多个文件后再误称独立会话。`SPK_BY_DIR=1` 会改为用直接父目录解析 speaker，仅适用于目录确为 speaker 分组的数据。

运行脚本的结构与有声时长自测：

```bash
~/.venvs/speaker_eval/bin/python tools/speaker_eval/eval.py selftest
```

## 结果：CAM++（2026-12 首轮，已记录）

运行命令如上，固定 seed 为 `0`，每位 speaker/session 上限为 5 段。日志摘要：

```text
data: 40 speaker groups, 97 session groups (parent-directory proxies)

1s voiced windows: speakers=31, enroll_sessions=31,
  held_out_sessions=57, skipped_speakers=9, enroll_segments=3
target n=285 mean=0.629±0.106
impostor n=8550 mean=0.328±0.118
EER=10.85% @ 0.477
FAR≤1% → threshold 0.605 (FRR=33.0%)
FRR≤3% → threshold 0.398 (FAR=27.0%)
@0.45 FAR=15.5% FRR=8.4%

3s voiced windows: speakers=31, enroll_sessions=31,
  held_out_sessions=57, skipped_speakers=9, enroll_segments=3
target n=285 mean=0.791±0.094
impostor n=8550 mean=0.426±0.111
EER=7.31% @ 0.598
FAR≤1% → threshold 0.684 (FRR=11.9%)
FRR≤3% → threshold 0.531 (FAR=19.2%)
@0.72 FAR=0.3% FRR=16.8%
```

这里 `0.45` 和 `0.72` 是 CAM++ 轮实验阈值在相应档位的观测点；1～<3 秒档 `0.60` 本轮未单独评测。

不足 1 秒的短窗在运行时只做单边（accept-only）判决：相似度达到当档接受门槛就接受，
低于它只记「证据不足」，不当作拒绝；拒绝只在满 1 秒的双向档位发生。上面的 1 秒档
数字正是双向判决下的结果，单边语义下的短窗接受率尚未单独评测。

## 结果：ERes2Net-Base（切换模型后对照）

同一语料、同一 seed 与同一会话划分，命令同上（`--model` 指向 ERes2Net-Base ONNX）：

```text
data: 40 speaker groups, 97 session groups (parent-directory proxies)

1s voiced windows: speakers=31, enroll_sessions=31,
  held_out_sessions=57, skipped_speakers=9, enroll_segments=3
target n=285 mean=0.442±0.142
impostor n=8550 mean=0.114±0.101
EER=9.88% @ 0.249
FAR≤1% → threshold 0.380 (FRR=29.1%)
FRR≤3% → threshold 0.124 (FAR=42.4%)

3s voiced windows: speakers=31, enroll_sessions=31,
  held_out_sessions=57, skipped_speakers=9, enroll_segments=3
target n=285 mean=0.612±0.154
impostor n=8550 mean=0.157±0.107
EER=7.02% @ 0.327
FAR≤1% → threshold 0.458 (FRR=15.1%)
FRR≤3% → threshold 0.247 (FAR=18.2%)
```

对照（同一划分）：

| 档位 | 模型 | EER | FAR≤1% 处 FRR | target 均值 | impostor 均值 |
|---|---|---|---|---|---|
| 1s | CAM++ | 10.85% @0.477 | 33.0% @0.605 | 0.629 | 0.328 |
| 1s | ERes2Net-Base | **9.88%** @0.249 | **29.1%** @0.380 | 0.442 | 0.114 |
| 3s | CAM++ | 7.31% @0.598 | **11.9%** @0.684 | 0.791 | 0.426 |
| 3s | ERes2Net-Base | **7.02%** @0.327 | 15.1% @0.458 | 0.612 | 0.157 |

结论与限制：

1. ERes2Net-Base 的 EER 略低（1s −0.97 pt，3s −0.29 pt），但**分数标度整体下移**
   （target 均值 0.63→0.44 / 0.79→0.61，impostor 0.33→0.11 / 0.43→0.16），旧阈值
   不能沿用；3s 档在 FAR≤1% 的严格点上 ERes2Net-Base 反而略差（FRR 15.1% vs 11.9%）。
2. 本轮据此把应用阈值从 CAM++ 的 0.45/0.60/0.72 换到 ERes2Net-Base 的
   0.20（<1s 单边只接受）/ 0.40（1–<3s）/ 0.50（≥3s）：取同一划分上近似同等的
   FAR/FRR 工作点（0.5s 档 0.20 → FAR 12.3%/FRR 21.8%；2s 档 0.40 → FAR 1.7%/FRR 11.6%；
   3s 档 0.50 → FAR 0.4%/FRR 20.4%）。这仍是**探索性**取值，未用目标设备校准。
3. 两轮都是英文朗读语音 + 目录代理会话，不能替代中文短口令与目标设备采集（见下节限制）。
4. **注册自检门槛同步重标**（ERes2Net-Base，同会话、同一划分）：0.5 s 唤醒片段两两相似度
   均值 0.312±0.135（p10 0.138），3 s 自然句对 3×0.5 s 参考均值 0.617±0.146（p10 0.429），
   0.5 s 片段对参考均值 0.416±0.116（p10 0.260）。沿用 CAM++ 的 0.35/0.40/0.40 会把
   60% / 5.7% / 43% 的同会话注册标为「偏低」，因此改为：唤醒间 0.18（约 12% 触发）、
   自然句↔唤醒 0.30（约 2%）、最小↔参考 0.25（约 9%）。同样只是探索性取值。

## 结果：3D-Speaker 测试集（中文、多设备，ERes2Net-Base）

语料：3D-Speaker `test.tar.gz`（1.12 GB，MD5 `45972606…`），240 位说话人、18,782 条
16 kHz 单声道 WAV、4,037 个录音段落；每条约 3 s 的中文口语短句照稿朗读，每段由 3 台
设备同时录下（PC、iPad、iPhone、Android、录音笔、麦克风阵列、指向性麦克风、手机）。
`Seg-id` 作会话代理，注册与测试排除同一 `Seg-id`。命令：

```bash
cd tools/speaker_eval
MAX_SEG=3 ~/.venvs/speaker_eval/bin/python eval.py --durations 1 score /tmp/3dsp/test \
  --layout 3dspeaker --info-csv /tmp/3dsp/files/test_utt2info.csv
# 跨设备：注册只用 PC，测试只用手机/平板
MAX_SEG=2 ~/.venvs/speaker_eval/bin/python eval.py --durations 1 score /tmp/3dsp/test \
  --layout 3dspeaker --info-csv /tmp/3dsp/files/test_utt2info.csv \
  --device-enroll PC --device-test ANDROID,IPHONE,IPAD,PHONE --enroll-segments 2
```

| 条件 | target 均值 | impostor 均值 | EER | @0.20 | @0.30 | @0.40 | @0.50 |
|---|---|---|---|---|---|---|---|
| 1 s，全部设备混用（239 人） | 0.400±0.137 | 0.061±0.097 | 7.87% @0.203 | FAR 8.2% / FRR 7.6% | 1.5% / 23.3% | 0.2% / **48.9%** | 0.0% / 76.0% |
| 3 s，全部设备混用（68 人） | 0.555±0.128 | 0.101±0.107 | 4.34% @0.302 | 16.9% / 0.6% | — | 0.8% / 12.3% | 0.1% / **29.5%** |
| 1 s，注册 PC → 测试手机/平板（147 人） | 0.308±0.129 | 0.065±0.095 | 14.29% @0.164 | 8.4% / 21.1% | — | 0.1% / 76.1% | 0.0% / 93.3% |

### 与 CAM++ 的同条件对照

用 `--model` 指定旧资产 `campplus-cn.onnx`（SHA256 `e6af4d4c…`），其余划分、seed 完全相同：

| 条件 | 模型 | target / impostor 均值 | EER | FAR≤1% 处 FRR |
|---|---|---|---|---|
| 1 s，全部设备混用 | CAM++ | 0.456 / 0.141 | 10.36% @0.283 | 40.4% @0.433 |
| 1 s，全部设备混用 | **ERes2Net-Base** | 0.400 / 0.061 | **7.87%** @0.203 | **28.4%** @0.323 |
| 3 s，全部设备混用 | CAM++ | 0.562 / 0.207 | 7.63% @0.379 | 25.5% @0.490 |
| 3 s，全部设备混用 | **ERes2Net-Base** | 0.555 / 0.101 | **4.34%** @0.302 | **10.9%** @0.386 |
| 1 s，PC 注册 → 手机/平板验证 | CAM++ | 0.286 / 0.140 | 27.24% @0.201 | 80.8% @0.402 |
| 1 s，PC 注册 → 手机/平板验证 | **ERes2Net-Base** | 0.308 / 0.065 | **14.29%** @0.164 | 51.2% @0.317 |

**在中文多设备语料上 ERes2Net-Base 明显优于 CAM++**：1 s 档 EER 低 2.5 个百分点，
3 s 档低 3.3 个百分点，跨设备条件低 13 个百分点；差异主要来自 impostor 分布
（均值 0.14 → 0.06），本人分数两者接近。这与 LibriSpeech 英文上「两者接近、
3 s 严格点 CAM++ 略好」的结论不同——选择 ERes2Net-Base 的依据应是本表，而不是英文结果。
CAM++ 原阈值 `0.45 / 0.60 / 0.72` 在本集上同样偏严（1 s 处 `0.40` 已拒绝 31.5% 本人语音）。

解读：

1. **中文口语上 impostor 分布比英文更集中**（均值 0.06 vs 0.11），冒认更容易压住；
   代价是本人分数也更低，`0.40`（1～<3 s 档）在 1 s 处拒绝掉一半本人语音，
   `0.50`（≥3 s 档）拒绝约三成——两档都偏严。按本表，1 s 处 `0.25`（FAR 3.7% / FRR 14.0%）
   或 `0.30` 更接近可用工作点；≥3 s 档 `0.40`（FAR 0.8% / FRR 12.3%）明显优于 `0.50`。
   **应用阈值已据此调整**：1～<3 s 档 `0.40 → 0.30`，≥3 s 档 `0.50 → 0.40`；`<1 s` 单边
   档保持 `0.20`。短于 1 秒的口令、目标设备与蓝牙路由仍未经自采校准。
2. **换设备注册/验证的损失很大**：PC 注册、手机验证时 target 均值从 0.40 掉到 0.31，
   EER 翻倍到 14.3%，`0.20` 的单边门槛也会拒绝两成本人语音。这支持现有「参考带输入
   设备标签、换设备提示重注册」的做法，也意味着不能把某一台设备上标定的阈值直接
   套到耳机 / 蓝牙路由。
3. 3 s 档只有 68 人满足「注册会话 3 个 3 s 片段」，样本偏少；每条音频约 2.9 s，
   有声帧常不足 150，所以 3 s 档结论只能作方向参考。
4. 该集没有 1 s 以内的短口令，`<1 s` 单边档仍需自采评测；录音为安静环境照稿朗读，
   不含噪音与旁人干扰。

## 结果：噪声与混响退化（3D-Speaker + RIRS_NOISES，ERes2Net-Base）

目的：检验按干净语音标定的阈值在退化条件下是否仍可用。对每条音频独立随机施加退化，
划分、seed 与干净轮相同。噪声取 OpenSLR 28 `pointsource_noises`，按「有声帧语音功率 /
噪声功率」定 SNR；混响与 `real_rirs_isotropic_noises` 的房间脉冲响应卷积（模拟远场）。
命令：

```bash
cd tools/speaker_eval
MAX_SEG=3 ~/.venvs/speaker_eval/bin/python eval.py --durations 1 score /tmp/3dsp/test \
  --layout 3dspeaker --info-csv /tmp/3dsp/files/test_utt2info.csv \
  --noise-dir /tmp/rirs/RIRS_NOISES/pointsource_noises --snr-db 10   # 或 --reverb-dir /tmp/rirs/RIRS_NOISES/real_rirs_isotropic_noises
```

| 条件 | 1 s：本人均值 | EER | @0.30 FAR / FRR | 3 s：本人均值 | EER | @0.40 FAR / FRR |
|---|---|---|---|---|---|---|
| 干净 | 0.400 | 7.87% | 1.5% / 23.3% | 0.555 | 4.34% | 0.8% / 12.3% |
| 噪声 20 dB | 0.377 | 9.00% | 1.4% / 27.9% | — | — | — |
| 噪声 10 dB | 0.337 | 11.64% | 1.3% / 38.8% | 0.498 | 5.17% | 0.5% / 21.4% |
| 噪声 5 dB | 0.309 | 14.62% | 1.4% / 47.1% | — | — | — |
| 混响（远场） | 0.300 | 18.81% | 2.7% / 49.6% | 0.433 | 12.06% | 1.3% / 40.9% |

解读：

1. **加性噪声主要表现为「本人被拒」而不是「他人被接受」**：噪声从干净到 5 dB，他人分布
   几乎不动（均值 0.06），本人均值从 0.40 降到 0.31，`0.30` 处 FRR 从 23% 升到 47%，
   FAR 保持 1.3%～1.5%。也就是说在嘈杂环境下功能表现为「反复提示再说一次」，安全侧不变。
2. **混响比噪声更伤**：1 s 档 EER 升到 18.8%，`0.30` 处 FRR 50%、FAR 也升到 2.7%；
   3 s 档 `0.40` 处 FRR 41%。远场（手机放在桌上、外放）条件下不宜依赖声纹过滤，
   应提示用户使用耳机麦克风或靠近设备。
3. 退化轮 3 s 档的合格说话人数比干净轮多（噪声填满停顿后更多片段凑满 150 个活动帧），
   3 s 各行的样本不完全相同，只作方向比较。
4. 噪声会让 RMS 活动帧判定把部分噪声帧算作有声，这是「有声时长」在嘈杂环境下偏乐观的
   已知局限；运行时能量闸与噪声估计是相对值，无需随声纹模型重标。
5. 本轮**不调整阈值**：噪声下放宽阈值会同步抬高安静环境的 FAR，而噪声造成的损失主要是
   可用性而非安全性。若真机实测显示嘈杂环境误拒过多，可考虑按噪声估计自适应放宽中档阈值，
   并单独评估其对 FAR 的影响。

## 结果：应用层降噪候选（GTCRN）对照

背景：应用此前没有任何应用层降噪，只依赖系统 NS/AEC 开关。候选方案是
sherpa-onnx `OfflineSpeechDenoiser` 的 GTCRN（`gtcrn_simple.onnx`，536 KB，本机
RTF 0.048），与声纹模型共用同一运行时，理论上可直接进客户端。评测脚本加
`--denoise` 与 `--max-speakers 120`，顺序与客户端设计一致：**能量判定/裁剪用原始
PCM，降噪只作用于裁出的窗口**（降噪会整体改写电平，不能拿它做能量闸）。

子集：3D-Speaker 前 120 位说话人（1 s 档，`MAX_SEG=3`），开/关降噪用同一子集：

| 条件 | 关：EER | 开：EER | 关 @0.30 FAR / FRR | 开 @0.30 FAR / FRR |
|---|---|---|---|---|
| 干净 | 7.19% | **10.95%** | 1.3% / 21.6% | 4.2% / 20.6% |
| 噪声 10 dB | 11.68% | **16.10%** | 1.2% / 37.7% | 5.8% / 31.6% |
| 噪声 5 dB | 13.70% | 未跑 | 1.3% / 45.4% | 未跑 |
| 混响（远场） | 18.29% | **27.36%** | 2.2% / 50.1% | 8.2% / 50.5% |

结论：

1. **通用降噪器不能插在声纹分支前面**。干净语音上 EER 从 7.2% 恶化到 11.0%，
   `0.20` 单边档的 FAR 从 7.0% 升到 17.2%；噪声 10 dB 下 EER 从 11.7% 升到 16.1%；
   混响下从 18.3% 升到 27.4%。原因一致：降噪抹掉了与噪声频谱重叠的说话人线索，
   把不同说话人往同一个「干净语音」流形上推，他人分数上升（均值 0.06 → 0.12 量级）。
2. 噪声下它确实降低了 FRR（37.7% → 31.6%），但代价是 FAR 从 1.2% 升到 5.8%——
   对「优先听本人」这种安全侧优先的功能是不划算的交换。
3. 因此**没有把降噪整合进客户端**。若将来要做噪声鲁棒性，方向应是
   「按噪声估计自适应放宽阈值」或换噪声鲁棒更强的 embedding 模型，而不是前端降噪。
4. 由此还得到一个反向推论：**系统 NS 有同样风险**。移动端注册与验证都开 NS 所以
   一致，但桌面端注册时 NS 关、连续听写时 NS 开，这条不一致现在更值得实测。

## 结果：降噪对 ASR 的影响（SenseVoice int8）

动机：降噪的合理位置是 **ASR 分支**（声纹分支必须用原始音频，见上一节）。客户端上传给
ASR 的是完整录音（含静音），声纹校验另用裁掉首尾静音后的片段，两者可以走不同的前处理。
服务端 ASR 是 `cmd/sherpa-asr` 的 SenseVoice int8（`model.int8.onnx` + `tokens.txt`），
代理层不做增强。

方法：`tools/speaker_eval/asr_denoise_eval.py`，3D-Speaker 120 条音频（按 id 随机抽样），
以**干净音频的转写为伪参照**计算 CER（相对干净条件的退化，不是绝对准确率）：

| 条件 | 不降噪 CER | 加 GTCRN 后 CER |
|---|---|---|
| 干净 | 0%（参照） | **34.3%** |
| 噪声 20 dB | 18.0% | 40.9% |
| 噪声 10 dB | 28.6% | 51.0% |
| 噪声 5 dB | 37.3% | 57.4% |

（paraformer-zh-small 上同方向：干净 +39.3%，噪声 10 dB 32.7% → 56.5%。）

GTCRN 确实在按预期工作：语音段能量 −5.8 dB、纯噪声能量 −14.5 dB，净 SNR 约 +8.7 dB；
但 ASR 反而全面变差，包括干净语音——增强伪影与过度衰减对下游 ASR 的伤害大于去噪收益。
这与声纹分支的结论一致，也印证了文献里「前端增强不保证下游任务受益」。

结论：**客户端不加降噪**（声纹、ASR 两条路径都不加）。噪声下 ASR 变差是真实问题
（20 dB 已 18% CER），但解法是更强的 ASR 模型或与服务端 ASR 训练一致的增强方案，
不是客户端外挂 GTCRN。移动端已有的系统 NS 作用于同一条流，其效果仍待真机 A/B。

## 解释与限制

1. 本次修正了先前一次探索运行的错误 speaker 分组：LibriSpeech 的父目录是 chapter，不是 speaker。上述 40 speaker / 97 chapter 结果取代错误分组的数字；旧数字不应继续引用。
2. Chapter 是目录结构代理，不是语料明确提供的 session 元数据；不能证明其代表不同日期、设备或采集条件。评测只保证算法上注册和测试来自不同 chapter 组。
3. `dev-clean` 同一数据集内部随机分组不等于独立校准集与独立最终测试集。没有做置信区间、按 speaker bootstrap、设备/噪声分层或多随机种子敏感性分析；trial 很多不能消除相关性。
4. RMS 活动门会把周期噪声或其他非语音能量算作活动帧；测试集是干净朗读语音，不覆盖目标设备噪声、旁人、电视、回放或短中文命令。
5. 声纹模型输入窗口带有内部停顿和上下文帧，代表“累计活动帧达到时长的窗口”，不代表自然口语中严格恰好 1/3 秒的无停顿片段。
6. 本结果仅供算法开发比较，不代表真实产品 FAR/FRR 或身份认证能力；声纹没有活体检测。未据此改动阈值。发布前需用独立 speaker/session 校准集、留出的最终测试集和目标设备采集重新评估。

## 软件验证

本次代码变更验证记录：

- `flutter test test/local_speaker_test.dart test/speaker_registration_test.dart`（在 `packages/spb_platform` 目录）：5 项通过。
- `dart analyze --fatal-infos .`：通过。
- `tools/speaker_eval/eval.py selftest`、Python `py_compile`：通过。
- 全部 `tools/check_*.sh`：通过。
- `git diff --check`：通过。

自动化与脚本自测验证的是实现和流程，不验证真实麦克风、声纹准确率或产品安全性。
