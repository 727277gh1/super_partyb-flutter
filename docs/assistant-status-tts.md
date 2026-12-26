# 助手页状态提示（系统 TTS）扩展指南

怎么给助手页加/改一句「系统语音念出来的状态提示」。设计取舍与背景见
[§6.125 §11.41](design-decisions/hands-free-quick-chat.md#1141-助手页固定状态提示的系统语音播报)，
本文只讲操作。

现状：**事件型固定提示**由 `_HandsFreeCue` 驱动（提交成功 / 回复首段到达 / 需要重说 /
忽略 / 暂停 / 转写失败 / 麦克风失败 / 工具步骤失败），**语音动作确认**由
`_cueVoiceAction('固定文案')` 驱动（口令或页面动作真正生效后念一句），
**思考与工具期进展**由 `_cueReplyProgress` 驱动（同一轮限频 3 句 / 间隔 ≥ 8 秒）；
三条路都不允许自由拼内容。

| 事件 | 文案 | 出声位置 |
|---|---|---|
| 提交成功 | `已发送，正在等待回复` | `_onSubmitted` |
| 回复首段到达 | `回复已到达` | `CurrentReplyEvent.firstText`（自动播报回复时**不念**） |
| 需要重说 | `没听清，请再说一次` | `ContinuousCaptureSession.onReentry` |
| 工具步骤失败 | `有一步没成功，仍在继续` | `_onReplySteps`（同一轮只念一次） |
| 思考静默 | `还在处理，请稍等` | 一轮开始后的 8 秒静默计时（有正文或音频即取消） |
| 工具步骤开始 | `正在查看文件` 等 8 条闭集 | `CurrentReplyEvent.steps`（按 `ReplyAction` 分档） |
| 问进度（「做到哪了」） | 当前一步的闭集短句 / `还在处理，请稍等` / `现在没有在处理` | `_consumeLocalCommand` → `_replyProgressCue()` |
| 问口令（「我能做什么」） | `口令清单已打开` | `_onVoiceHelpRequested` |
| 换交付形态（「文字模式」/「通话模式」） | `已切到文字模式`／`已切到语音模式`／`现在就是文字模式`／`现在就是语音模式` | `_switchDeliveryModeByVoice` |

## 1. 代码入口（`packages/spb_features/lib/src/quick_capture/voice_cue_delivery.dart`）

下面这些符号全在 `_VoiceCueDelivery` mixin（`quick_capture_pages.dart` 的 part，
§6.125 §11.48）：它只负责「该不该出声、念哪句固定短句」，通过一组抽象接口读
`_QuickCaptureCore` 的状态；页面侧的调用点仍在 `quick_capture_pages.dart` /
`assistant_page.dart`。

```
enum _HandsFreeCue { ... }        // 事件闭集
_handsFreeCue(cue)                // 触觉 + 系统提示音 + 读屏 announce + _speakCue
_cueVoiceAction('固定文案',        // 语音动作生效的确认：触觉 + 提示音 + announce + _speakCue
    stopsReplyAudio: false)       // stopsReplyAudio 用于刚停掉播报的口令（跳过/停止/不播了）
_cueReplyProgress('固定文案', ...)  // 思考/工具期限频提示：一轮 ≤ 3 句、间隔 ≥ 8 秒
_startReplyCueWindow(round, ...)   // 一轮开始的 8 秒静默计时（有正文/音频不补）
_stopReplyCueWindow()             // 收尾/离页/暂停时收掉计时与冷却
_speakCue(text, {duringPlaybackStop}) // 唯一出声入口：偏好 / 注入 / 播放期 / 外放窗口都在这里判
_stopStatusTts()                  // 停止并关掉外放窗口（各生命周期出口调用）
```

新增一条提示：

1. 事件型（生命周期事件）在 `_HandsFreeCue` 加枚举值，在 `_handsFreeCue` 的 `switch` 补
   分支（触觉 / 提示音 / 读屏文案 / `_speakCue('固定文案')` 四项），在事件发生处调用；
2. 语音动作型（用户说出口令或页面动作生效）在 `_executeVoiceAction` / `_consumeLocalCommand`
   里调 `_cueVoiceAction('固定文案')`；动作未真正执行（目标缺失、已变化、`return` 早退）
   一律不确认；
3. 进展型（思考/工具）在 `_cueReplyProgress('固定文案', ...)` 里念，必须受轮次配额
   （`_replyCueMaxPerRound`）与间隔（`_replyCueMinGap`）约束，新动作档位加到
   `_replyActionCue` 的闭集里，**不要**念工具名、参数、文件名或输出。

改文案只改 `_speakCue` 实参；**读屏那句 `_announceStatus` 同步改**——两条通道并存，
语义必须一致。

## 2. 必须守住的约束

| 约束 | 为什么 |
|---|---|
| 只念**固定短句**，不拼用户输入、回复正文、错误详情、服务端字段 | 系统 TTS 音色/断句不可控；拼动态内容等于扩大隐私外泄面 |
| 新提示必须有对应事件，且幂等、不循环（一次事件只播一次） | 外放会再次被麦克风采到，循环会自己触发自己 |
| 保留 `_speakCue` 的播放期门控（`_handsFreeStage == playing` 不念） | 不与回复音频抢音频焦点；只有 `stopsReplyAudio`（刚停掉播报的跳过/停止/不播了）例外，那时喇叭已被命令停掉 |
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
  当前到 §11.44），`docs/roadmap.md` 补一行。
- 收尾跑 `for f in tools/check_*.sh; do bash "$f"; done` 与 `dart analyze .`。

## 6. 什么时候**不要**走系统 TTS

| 场景 | 该走哪条路 |
|---|---|
| 需要念可变内容（回复正文、草稿、错误原因） | 服务端 TTS 产物（`handsFreeTtsEnabled`）或只显示文字 |
| 只在读屏场景有意义的长说明 | `_announceStatus`（别和读屏抢通道） |
| 高频事件（每次转写到达、波形变化） | 只用触觉 / 系统提示音，出声会变噪声 |
| 平台新能力（语速、音量、音色） | 加在 `SystemTts` 契约上：两侧原生桥（`apps/spb_mobile` 的 `MainActivity.kt` / `AppDelegate.swift`）与 `ProcessSystemTts` 一起改，别在 `spb_features` 里直接碰平台 |
