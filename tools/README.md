# 仓库工具

以下命令均在仓库根目录执行。新增脚本在本清单登记，修改守卫时运行对应的
`*_selftest.sh`（如有）；自测脚本不逐个列出，用 `ls tools/` 查看全量。

## 守卫

| 脚本 | 查什么 |
|---|---|
| `tools/check_layering.sh` | 分层规则 |
| `tools/check_format.sh` | dart format 门禁 |
| `tools/check_analysis_options.sh` | analysis_options 接线 |
| `tools/check_test_support_sync.sh` | 重复的测试辅助文件一致 |
| `tools/check_test_file_size.sh` | 单个测试文件 ≤ 1500 行（§6.27；存量 4 个文件走棘轮不得增长） |
| `tools/check_lib_file_size.sh` | 单个 `lib/` 源文件 ≤ 1500 行（`*.g.dart` 生成物除外；存量 5 个文件走棘轮不得增长——它们是**接受的历史债务**，只在需要改该文件时才顺手拆，不排期清零） |
| `tools/check_workflow_steps.sh` | workflow step 未被注释吞掉 |
| `tools/check_wiring_parity.sh` | 两端接线一致（扫描 `router.dart` 与 `lib/pages/` 下的宿主） |
| `tools/check_unused_deps.sh` | 零 import 依赖 |
| `tools/check_silent_catches.sh` | 静默吞异常 |
| `tools/check_type_tokens.sh` | 字号必须来自 `SpbType` 令牌（禁止裸 `fontSize`、禁止无理由的 `labelSmall`）；小字文字样式不得叠加透明度（alpha 守卫，§6.118.3） |
| `tools/check_icon_size.sh` | 图标尺寸必须来自 `SpbIconSize` 令牌（禁止裸 `size: 18`，需就地豁免注释；§6.127 T11） |
| `tools/check_duration_literals.sh` | UI 层 `Duration(milliseconds: N)` 必须来自 `SpbDuration` 令牌；功能性等待（防抖/轮询/超时）需就地豁免注释（§6.141） |
| `tools/check_fade_in_scope.sh` | 对话页行根不得包 `SpbFadeIn`（§6.148 回滚原因：破坏重绘边界与选区注册；列表页/搜索页仍可用） |
| `tools/check_hairline.sh` | 1px 装饰性描边 / 分隔线必须走 `SpbLine.hairline`（0.5 alpha）；控件边界与数据标记需就地豁免注释（§6.121） |
| `tools/check_icon_tooltip.sh` | `IconButton` 必须有 `tooltip` 或 `semanticLabel`（否则只有图标；§6.141） |
| `tools/check_overlay_animation.sh` | `PopupMenuButton` 必须传 `popUpAnimationStyle`、`showModalBottomSheet` / `ModalBottomSheetRoute` 必须传 `sheetAnimationStyle`（否则退回框架默认时长；需豁免时写注释；§6.153） |
| `tools/check_dollar_paren.sh` | 插值里 `$x(` 误写（分析器抓不到，issue #62） |
| `tools/check_codegen.sh` | 生成物漂移 |
| `tools/check_build_defines.sh` | 发布构建传 `--dart-define` |
| `tools/check_agents_refs.sh` | 文档标识符引用与本清单的 Shell 脚本覆盖 |
| `tools/check_agents_numbers.sh` | 文档数字漂移 |
| `tools/check_agents_size.sh` | AGENTS.md 体积与设计决策索引完整性 |
| `tools/check_android_signing.sh` | Android 调试签名接线：仓库内密钥在位、Gradle 覆盖 debug、指纹未变、产物实际证书一致 |
| `tools/check_android_notification_icon.sh` | Android 通知小图标 `ic_notification` 未被 release 的资源压缩删掉（`res/raw/keep.xml` + 可选产物 `resources.arsc` 校验，见 §6.114） |
| `tools/check_platform_style.sh` | 平台样式通道 `com.atjog.spb/system_appearance` 的通道名/方法名（`accentColor`、`chromeBackgrounds`）与返回键在 Dart 与四端原生代码间逐字一致（写错 = 静默回退） |
| `tools/check_xml_comments.sh` | XML 注释不得含 `--`（XML 规范禁止；本机不构建 Android/iOS 时看不出来，CI 会红在资源打包） |

```bash
for f in tools/check_*.sh; do bash "$f" || break; done
```

## 其他工具

| 脚本 | 用途 |
|---|---|
| `tools/coverage.sh` | 覆盖率采集与汇总 |
| `tools/bundle_linux_deps.sh` | Linux 分发依赖打包 |
| `tools/gen_brand_assets.py` | 品牌图标生成（含 Android 通知白剪影 `ic_notification`；`--only notification` 只重生成这 5 张） |
| `tools/build_windows_installer.ps1` | Inno Setup 安装包构建 |
| `tools/reverse_verify_issue50.sh` | 双栈降级变异验证 |
| `tools/sync-to-github.sh` | 导出干净仓库并推送 GitHub |
| `tools/sync_error_codes.sh` | 刷新 vendored 的 `error` code 闭集（服务端 `docs/error-codes.json`）|
| `tools/sync_webapp_colors.sh` | 刷新 webapp 色彩真源（`apps/webapp/src/app/globals.css` → `spb_design` 的 `SpbWebappPalette` 与 vendored fixture，§6.129）|
| `tools/sync_event_catalog.sh` | 刷新 vendored 的事件契约目录（服务端 `docs/event-catalog.json`，流程见 `packages/spb_models/fixtures/README.md`）|
| `tools/sync_notification_contract.sh` | 同步 Go 通知 DTO/类型样本，PWA 与 SPBF 共用行为对拍 |
| `tools/scrub-history.sh` | 开源前清理历史中的真实标识；只重写历史，用法见脚本头 |
| `tools/voice_eval.dart` | 连续语音离线评测（V0 基线）：读取标注与预测，报意图 precision/recall、unknown 比例、发送误发/漏发、risk-coverage 与零误发 95% 上界，按 speaker/device/policy 分组。只输出统计与假案例 ID，不输出正文；不调用 provider。`--self-test` 用合成样例 `tools/voice_eval_cases.json` 验证口径。契约仍为候选提案 |
| `tools/speaker_eval/asr_denoise_eval.py` | 降噪对 ASR 的影响：以干净音频转写为伪参照计算 CER，对比加噪 / 降噪开关（默认 SenseVoice，服务端同款）；结果见 [`docs/speaker-verification-evaluation.md`](../docs/speaker-verification-evaluation.md) |
| `tools/speaker_eval/eval.py` | 离线声纹评测（默认 ERes2Net-Base，`--model` 可换模型；`--layout 3dspeaker` 支持按设备分开注册/测试；`--noise-dir/--snr-db/--reverb-dir` 加噪或加混响；`--denoise` 走 GTCRN 降噪；`--max-speakers N` 子采样）：按 20 ms RMS 活动帧累计有声时长生成片段，按会话目录组隔离 enrollment/test（LibriSpeech chapter 仅作 session 代理），报告 EER、FAR/FRR；仅开发用，不保存用户音频；流程与结果见 [`docs/speaker-verification-evaluation.md`](../docs/speaker-verification-evaluation.md) |
