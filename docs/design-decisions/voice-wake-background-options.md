# 后台 / 息屏语音入口评估

结论：**当前不做后台常驻麦克风监听**。已落地三条低风险入口（静态快捷方式、桌面
小组件、回前台自动恢复监听）；耳机媒体键不做；麦克风前台服务只在产品接受常驻
通知、Play 类型申报和「重启后需重新点一次」三个前提后再评估。

本文只记录事实、限制与验收点，不含用户音频、模板或转写内容。

## 1. 现状

| 能力 | 状态 |
|---|---|
| 前台唤醒（本地 MFCC/DTW） | 已实现，见 [§6.121](platform.md#6121-桌面录音模板唤醒本地-mfccdtw后端-asr-回填草稿) |
| 快捷设置磁贴（下拉通知栏进快速输入） | 已实现（`QuickCaptureTileService`） |
| 分享 / 选中文字进快速输入 | 已实现（`QuickCaptureActivity`，独立临时任务） |
| **静态快捷方式（长按图标「语音输入」）** | **已实现**：`partyb://voice/command` → 主 Activity → `startVoiceCommand()` |
| **回前台自动恢复监听（默认关）** | **已实现**：偏好 `voice.resume_on_foreground.v1.{userId}` |
| 桌面小组件（点击进快速输入） | **已实现**：`VoiceCommandWidgetProvider`（2×1，整块可点，同一深链） |
| 后台 / 息屏常驻监听 | 未做，本评估建议暂不做 |
| 耳机媒体键 | 未做，建议不做 |
| 系统级热词（`HotwordDetector`） | 不可用（见 §3） |

## 2. 平台硬约束（已核实）

- **移动端只在前台监听**：`hidden` / `paused` / `detached` 立即停止并释放麦克风，
  回到 `resumed` 不会自动开麦（除非用户开启上面的偏好）。锁屏属于 `paused`。
- **麦克风前台服务不能随意启动**：`RECORD_AUDIO` 属 while-in-use 权限，Android 14 起
  不能在后台创建 `microphone` 类型前台服务；`BOOT_COMPLETED` 启动麦克风前台服务
  自 Android 14 起被禁止，Android 15 又扩到 `dataSync`/`camera`/`mediaPlayback` 等。
  「用户点击 widget / 通知 / 磁贴」属于**明确豁免**，可以在后台启动此类服务。
  来源：[FGS 后台启动限制](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start)、
  [FGS 类型要求](https://developer.android.com/about/versions/14/changes/fgs-types-required)、
  [Android 15 行为变更](https://developer.android.com/about/versions/15/behavior-changes-15)。
- **系统级热词对第三方关闭**：`AlwaysOnHotwordDetector` 自 Android 12 起为 `@SystemApi`，
  新入口 `HotwordDetector` 需 `MANAGE_HOTWORD_DETECTION`，仅系统预装或当前默认助理可用。
  来源：[AOSP Android 12 说明](https://source.android.com/docs/setup/about/android-12-release)。
- **媒体键需要 MediaSession + 前台服务**：Android 8 起系统只投给最近活跃的
  MediaSession，无活跃会话时经 `MediaButtonReceiver` 重启服务——即仍需
  `mediaPlayback` 前台服务与常驻通知，并会抢占其他音乐 App 的播放/暂停键。
  来源：[Responding to media buttons](https://developer.android.com/media/legacy/media-buttons)。
- **PendingIntent 后台启动收紧**：Android 14 起发送方默认不再传递后台启动特权，
  需 `setPendingIntentBackgroundActivityStartMode()` 显式 opt-in；桌面点击 widget
  由可见的启动器发出，本来就在允许范围（这也是小组件点击的标准写法）。受阻的是
  「通知 → 中间 Activity → 再启动」那类跳板。来源：[Activity security](https://developer.android.com/guide/components/activities/secure-bal)。
- **Play 前台服务申报**：Android 14+ 需在 Play Console 申报每个前台服务类型并提交
  演示视频；`TYPE_MICROPHONE` 归类为 *Background audio access*，要求视频体现
  「用户主动发起录音」。常驻唤醒词监听是否被接受属政策裁量，不能当既定。
  来源：[Play FGS 类型说明](https://support.google.com/googleplay/android-developer/answer/13392821)。
- **OEM 清理**：MIUI/HyperOS 默认关闭自启动并激进杀后台服务，Samsung 有 sleeping
  apps 清单。前台服务只提升优先级，不保证存活。
- **Android 17 前瞻**：后台音频播放/AudioFocus/音量变更要求可见 Activity 或非
  `shortService` 前台服务（[Background audio hardening](https://developer.android.com/about/versions/17/changes/bg-audio)）。
  本应用已有 TTS/媒体播放，若将来引入前台服务需一并核算。

## 3. 方案对比

| 方案 | 息屏可喊 | 成本 | 阻塞与风险 | 结论 |
|---|---|---|---|---|
| 静态快捷方式 | 否 | 0.5–1 天 | 仅 API 25+ 有长按菜单；部分厂商桌面隐藏 | **已做** |
| 回前台自动恢复监听 | 否 | 0.5 天 | 需默认关 + 文案说明；只在 `resumed` 生效 | **已做** |
| 桌面小组件（点击进快速输入） | 否 | 0.5–1 天（`AppWidgetProvider` + layout + info XML，复用同一深链） | 厂商桌面差异、冷启动首帧延迟、需真机验收 | **已做** |
| 小组件/磁贴点击 → 麦克风前台服务 | 是 | 5–8 天 + 审核 | 常驻通知、Play 类型申报与演示视频、重启后不能自启、OEM 清理、耗电、隐私披露 | 仅在三个前提都被接受后评估 |
| 常驻通知（无前台服务） | 否 | 1.5–2 天 | 进程死即消失、重启不恢复、可被划掉 → 假入口 | 不做 |
| 耳机媒体键 | 否（同样需前台服务） | 3–5 天 | 需 MediaSession + `mediaPlayback` 前台服务、抢占音乐键、OEM 行为不一 | 不做 |
| 系统级热词 | — | — | 第三方不可用（`@SystemApi`） | 排除 |

小组件是「减少点击」而非「后台监听」：它不启动麦克风、不常驻、没有服务或唤醒
锁，`updatePeriodMillis` 固定为 0（周期刷新只会白白唤醒设备）。真正呼吸式的息屏
监听仍属于下节的麦克风前台服务方案，与小组件无关。

## 4. 若要评估麦克风前台服务（决策清单）

先回答三个产品问题，任一为否即不进入实现：

1. 是否接受**常驻通知**（Android 13+ 需 `POST_NOTIFICATIONS`，用户可划掉）？
2. 是否接受**重启或进程被杀后必须由用户再点一次**（`BOOT_COMPLETED` 已被禁止）？
3. 是否接受 Play **类型申报 + 演示视频**，并承担一次审核拒绝的可能？

实现与验收要点（任一缺失都不应上线）：

- 清单：`FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MICROPHONE` + `RECORD_AUDIO`，
  服务声明 `android:foregroundServiceType="microphone"`；缺一个在 Android 14+
  是运行时硬崩，不是优雅报错。
- 只能由**用户可见的交互**启动（widget / 通知 / 磁贴 / 前台开关）；不得由
  `BOOT_COMPLETED`、后台定时任务或推送在后台拉起。
- 通知文案需说明「正在使用麦克风」，且与系统麦克风指示器一致；停止入口一键可达。
- 采集与上传边界不变：待机音频不上传、不落盘；诊断仍只记元数据。
- 电量与发热实测：息屏监听 8 小时的电量占比、锁屏后语音是否仍可触发。
- 真机矩阵：MIUI/HyperOS、ColorOS、One UI、原生 Android 各一台，记录被清理
  后是否静默失效（必须有可见状态，不能假装还在监听）。
- 失败路径：服务被杀、通知被划掉、权限被撤、蓝牙/来电中断，都要落到明确的
  `error`/`off` 状态并提示重新开启，不允许停留在「看起来在监听」。

## 5. 本地验证

```bash
(cd packages/spb_platform && flutter test test/voice_activation_test.dart)
(cd packages/spb_features && flutter test test/settings/voice_activation_test.dart)
(cd apps/spb_mobile && flutter test test/voice_activation_wiring_test.dart \
  test/auth_deeplink_test.dart test/android_shortcut_test.dart)
```

快捷方式与小组件的断言覆盖多处一致性：`res/xml/shortcuts.xml` 的 `android:data`、
manifest 的 intent-filter（scheme/host/path）与 `android.app.shortcuts` 元数据、
Dart `VoiceCommandUri`；小组件另加 manifest receiver 与 `android.appwidget.provider`
元数据、`initialLayout` 与 Kotlin `R.layout` 一致、`setOnClickPendingIntent` 挂的 id
在布局里真实存在、`updatePeriodMillis="0"`。任一处漂移都是静默失败（点了没反应 /
选择器里没有 / 加进去是空白），故由测试守卫。

无头测试不能证明厂商桌面是否展示快捷键、小组件是否在桌面稳定渲染、冷启动首帧
体验、锁屏后监听是否存活，这些必须真机验收。
