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
| `tools/check_workflow_steps.sh` | workflow step 未被注释吞掉 |
| `tools/check_wiring_parity.sh` | 两端接线一致（扫描 `router.dart` 与 `lib/pages/` 下的宿主） |
| `tools/check_unused_deps.sh` | 零 import 依赖 |
| `tools/check_silent_catches.sh` | 静默吞异常 |
| `tools/check_type_tokens.sh` | 字号必须来自 `SpbType` 令牌（禁止裸 `fontSize`、禁止无理由的 `labelSmall`）；小字文字样式不得叠加透明度（alpha 守卫，§6.118.3） |
| `tools/check_dollar_paren.sh` | 插值里 `$x(` 误写（分析器抓不到，issue #62） |
| `tools/check_codegen.sh` | 生成物漂移 |
| `tools/check_build_defines.sh` | 发布构建传 `--dart-define` |
| `tools/check_agents_refs.sh` | 文档标识符引用与本清单的 Shell 脚本覆盖 |
| `tools/check_agents_numbers.sh` | 文档数字漂移 |
| `tools/check_agents_size.sh` | AGENTS.md 体积与设计决策索引完整性 |
| `tools/check_android_signing.sh` | Android 调试签名接线：仓库内密钥在位、Gradle 覆盖 debug、指纹未变、产物实际证书一致 |
| `tools/check_android_notification_icon.sh` | Android 通知小图标 `ic_notification` 未被 release 的资源压缩删掉（`res/raw/keep.xml` + 可选产物 `resources.arsc` 校验，见 §6.114） |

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
| `tools/sync_event_catalog.sh` | 刷新 vendored 的事件契约目录（服务端 `docs/event-catalog.json`，流程见 `packages/spb_models/fixtures/README.md`）|
| `tools/sync_notification_contract.sh` | 同步 Go 通知 DTO/类型样本，PWA 与 SPBF 共用行为对拍 |
| `tools/scrub-history.sh` | 开源前清理历史中的真实标识；只重写历史，用法见脚本头 |
| `tools/voice_eval.dart` | 连续语音离线评测（V0 基线）：读取标注与预测，报意图 precision/recall、unknown 比例、发送误发/漏发、risk-coverage 与零误发 95% 上界，按 speaker/device/policy 分组。只输出统计与假案例 ID，不输出正文；不调用 provider。`--self-test` 用合成样例 `tools/voice_eval_cases.json` 验证口径。契约仍为候选提案 |
| `tools/speaker_eval/eval.py` | CAM++ 离线声纹评测：按 20 ms RMS 活动帧累计有声时长生成片段，按会话目录组隔离 enrollment/test（LibriSpeech chapter 仅作 session 代理），报告 EER、FAR/FRR；仅开发用，不保存用户音频；流程与结果见 [`docs/speaker-verification-evaluation.md`](../docs/speaker-verification-evaluation.md) |
