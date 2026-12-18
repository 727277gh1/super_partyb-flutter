# 助手页状态提示（系统 TTS）扩展指南

怎么给助手页加/改一句「系统语音念出来的状态提示」。设计取舍与背景见
[§6.125 §11.41](design-decisions/hands-free-quick-chat.md#1141-助手页固定状态提示的系统语音播报)，
本文只讲操作。

现状：**三句固定提示**，全部由事件枚举驱动，页面里没有自由调 `speak` 的入口。

| 事件 | 文案 | 出声位置 |
|---|---|---|
| 提交成功 | `已发送，正在等待回复` | `_onSubmitted` |
| 回复首段到达 | `回复已到达` | `CurrentReplyEvent.firstText`（自动播报回复时**不念**） |
| 需要重说 | `没听清，请再说一次` | `ContinuousCaptureSession.onReentry` |

## 1. 代码入口（`packages/spb_features/lib/src/quick_capture/quick_capture_pages.dart`）

```
enum _HandsFreeCue { sent, replyArrived, needsRepeat }   // 事件闭集
_handsFreeCue(cue)     // 触觉 + 系统提示音 + 读屏 announce + _speakCue
_speakCue(text)        // 唯一出声入口：偏好 / 注入 / 播放期 / 外放窗口都在这里判
_stopStatusTts()       // 停止并关掉外放窗口（各生命周期出口调用）
```

新增一条提示：

1. 在 `_HandsFreeCue` 加枚举值；
2. 在 `_handsFreeCue` 的 `switch` 补分支（触觉 / 提示音 / 读屏文案 / `_speakCue('固定文案')` 四项）；
3. 在真正发生该事件的位置调 `_handsFreeCue(...)`。

改文案只改 `_speakCue` 实参；**读屏那句 `_announceStatus` 同步改**——两条通道并存，
语义必须一致。

## 2. 必须守住的约束

| 约束 | 为什么 |
|---|---|
| 只念**固定短句**，不拼用户输入、回复正文、错误详情、服务端字段 | 系统 TTS 音色/断句不可控；拼动态内容等于扩大隐私外泄面 |
| 新提示必须有对应事件，且幂等、不循环（一次事件只播一次） | 外放会再次被麦克风采到，循环会自己触发自己 |
| 保留 `_speakCue` 的播放期门控（`_handsFreeStage == playing` 不念） | 不与回复音频抢音频焦点 |
| 外放窗口 `900 + 110 × 字数` ms 随字数走，**新提示无需改窗口** | 窗口只用于抑制采集，见第 3 节 |
| 提示出现在「用户马上要说话」的阶段（如重输）必须复用现有 `_statusTtsSpeaking` 抑制 | 否则用户接着说的第一句会被提示音吞掉 |

## 3. 采集抑制是通用的（不需要为每条提示改）

三个丢弃点都只看 `_statusTtsSpeaking`，不区分是哪句：

- `_onReplyUtteranceIgnored` —— 回复托管期间不弹「这句没有收」；
- `_onVoiceChanged` —— 单句听写不把提示音写进草稿；
- `_onContinuousVoiceChanged` —— 连续听写丢弃该 utterance（`discardUtterance`）。

因此新提示**自动获得回声抑制**。只有「不需要抑制」的提示（例如只在没开麦时播）
才需要额外分支。

## 4. 需要同步停止的位置

若新提示出现在新的生命周期节点，检查这些出口是否都调了 `_stopStatusTts()`：
`_prepareReplyPlayback`、`_replayVoiceReply`、`_skipReplyPlayback`、
`_stopReplyPlaybackAndListen`、`_pauseReplyLoop`、`_deactivateInputPage`、`dispose`、
`didUpdateWidget`（偏好被关掉）。漏了会出现「页面切走了声音还在响」。

## 5. 测试与文档（仓库要求）

- `packages/spb_features/test/quick_capture/hands_free_quick_chat_test.dart`：
  `_FakeSystemTts` 已就位，参照「开启状态提示语音后只念三句固定文案」加断言；
  新提示要同时断言**外放窗口内的转写不进草稿**（参照「重输时念…」那条）。
- 若新增偏好：改 `VoiceSendPreferences` + `voiceHandsFreeStatusTtsPreferenceKey`，
  同步两端 `voice_providers.dart`、`continuous_voice_settings_card.dart`、两端
  `settings_host_page.dart`（`tools/check_wiring_parity.sh` 会盯）。
- 文档：`docs/design-decisions/hands-free-quick-chat.md` 追加 §11.x（编号递增，
  当前到 §11.41），`docs/roadmap.md` 补一行。
- 收尾跑 `for f in tools/check_*.sh; do bash "$f"; done` 与 `dart analyze .`。

## 6. 什么时候**不要**走系统 TTS

| 场景 | 该走哪条路 |
|---|---|
| 需要念可变内容（回复正文、草稿、错误原因） | 服务端 TTS 产物（`handsFreeTtsEnabled`）或只显示文字 |
| 只在读屏场景有意义的长说明 | `_announceStatus`（别和读屏抢通道） |
| 高频事件（每次转写到达、波形变化） | 只用触觉 / 系统提示音，出声会变噪声 |
| 平台新能力（语速、音量、音色） | 加在 `SystemTts` 契约上：两侧原生桥（`apps/spb_mobile` 的 `MainActivity.kt` / `AppDelegate.swift`）与 `ProcessSystemTts` 一起改，别在 `spb_features` 里直接碰平台 |
