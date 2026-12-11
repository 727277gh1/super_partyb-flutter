# 声纹分档评测：有声时长与会话隔离

## 目的与范围

本记录描述离线评测脚本如何按**累计 RMS 活动帧时长**构造语音片段，并按不同会话组隔离注册与测试片段，同时保存本轮探索性运行过程和结果。

此评测用于检查 CAM++ embedding 在不同片段长度下的分数分布；不是目标设备的认证，也不是阈值校准结论。运行时的 RMS 门控和分档时长已采用相同的 20 ms 帧与活动条件，但 RMS 活动帧只是有声时长的近似，不是神经 VAD。

## 评测实现

工具：[`tools/speaker_eval/eval.py`](../tools/speaker_eval/eval.py)

### 有声时长片段

- 音频转为 16 kHz 单声道后，以 320 samples（20 ms）为一帧计算 RMS。
- 活动条件与运行时声纹前处理一致：`RMS > max(0.0005, peak_RMS × 0.05)`。
- 1 秒和 3 秒片段分别累计 50、150 个活动帧；片段时长不包含未活动帧和边缘上下文。
- 相邻活动帧间隔不超过 1 秒时保留在同一段，间隔超过 1 秒则另起片段。内部短停顿仍保留在送给 CAM++ 的 PCM 里，但不增加有声时长。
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
- 已记录的环境：Python 3.11.2、sherpa-onnx 2.0.4、NumPy 2.4.6、soundfile 0.14.0；使用仓库自带 `campplus-cn.onnx`。

### 重跑命令

```bash
cd /home/jim/git.atjog.com/dever/super_partyb-flutter
MAX_SEG=5 timeout 400 ~/.venvs/speaker_eval/bin/python \
  tools/speaker_eval/eval.py score /tmp/LibriSpeech/dev-clean
```

无 `MAX_SEG` 时评估所有可用片段，耗时更长。若数据不是 LibriSpeech 的 speaker/chapter 目录布局，应确认其父目录确实代表不重叠会话；平铺文件可用 `--session-by filename`，但这仅把**单个文件**当一个 session，不能把同一次录音拆成多个文件后再误称独立会话。`SPK_BY_DIR=1` 会改为用直接父目录解析 speaker，仅适用于目录确为 speaker 分组的数据。

运行脚本的结构与有声时长自测：

```bash
~/.venvs/speaker_eval/bin/python tools/speaker_eval/eval.py selftest
```

## 本轮结果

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

这里 `0.45` 和 `0.72` 是当前实验阈值在相应档位的观测点；本次评测**没有**用结果重新挑选生产阈值。当前应用另有 1～<3 秒档 `0.60`，本轮只有 1 秒和 3 秒片段评测，不能据此宣称 `0.60` 已经校准。

## 解释与限制

1. 本次修正了先前一次探索运行的错误 speaker 分组：LibriSpeech 的父目录是 chapter，不是 speaker。上述 40 speaker / 97 chapter 结果取代错误分组的数字；旧数字不应继续引用。
2. Chapter 是目录结构代理，不是语料明确提供的 session 元数据；不能证明其代表不同日期、设备或采集条件。评测只保证算法上注册和测试来自不同 chapter 组。
3. `dev-clean` 同一数据集内部随机分组不等于独立校准集与独立最终测试集。没有做置信区间、按 speaker bootstrap、设备/噪声分层或多随机种子敏感性分析；trial 很多不能消除相关性。
4. RMS 活动门会把周期噪声或其他非语音能量算作活动帧；测试集是干净朗读语音，不覆盖目标设备噪声、旁人、电视、回放或短中文命令。
5. CAM++ 输入窗口带有内部停顿和上下文帧，代表“累计活动帧达到时长的窗口”，不代表自然口语中严格恰好 1/3 秒的无停顿片段。
6. 本结果仅供算法开发比较，不代表真实产品 FAR/FRR 或身份认证能力；声纹没有活体检测。未据此改动阈值。发布前需用独立 speaker/session 校准集、留出的最终测试集和目标设备采集重新评估。

## 软件验证

本次代码变更验证记录：

- `flutter test test/local_speaker_test.dart test/speaker_registration_test.dart`（在 `packages/spb_platform` 目录）：5 项通过。
- `dart analyze --fatal-infos .`：通过。
- `tools/speaker_eval/eval.py selftest`、Python `py_compile`：通过。
- 全部 `tools/check_*.sh`：通过。
- `git diff --check`：通过。

自动化与脚本自测验证的是实现和流程，不验证真实麦克风、声纹准确率或产品安全性。
