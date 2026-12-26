# 语音连续交互实施计划

状态：**V0–V3b 代码切片已完成；§6.124 §7 的「无法识别后语音重输」客户端闭环已有实现与历史无头测试记录（2026-12）；语音接口已接线，真实 Jev/改写模型线路、真实音频与真机端到端仍未验收，未部署、不构成发布声明**。设计依据为 [§6.123](design-decisions/voice-interaction-decision.md)，重输方案见 [§6.124 §7](design-decisions/voice-agent-tools.md#7-无法识别后的语音重输已实现待真实验收)。本文保留任务边界与验收口径，实际能力以「当前交付状态」和代码为准。

**当前修复进度**：TTS 分段已改为原生播放列表连续播放（§9.13）；迟到语音动作及发送确认已增加客户端快照/代次拦截，真实前台与页面资格、资源回收及再唤醒/失败恢复已接通，TTS 分页/文件状态与完整性、原页文字降级、自动播报取消控制及最近回复重播、有条件半双工续听和小屏交互均已接通（§9、§6.125 §11.5–§11.13）。最终双端假网络旅程、指定回归、全仓分析、守卫与 Android 调试构建已通过；真实模型、真实音频与真机验收仍待完成（§9.12）。审查基线为 `8a4205f`，下文历史记录与本轮证据分别保存。

**后续交互方案（客户端已落地）**：以 [§6.124 §7「无法识别后的语音重输」](design-decisions/voice-agent-tools.md#7-无法识别后的语音重输已实现待真实验收) 替代逐句候选选择。现在页面先把本句暂存、按动作边界执行，`unknown` 时客户端反馈并恢复听写等待重说，跳过是独立的闭集控制；保留未完成输入的提交门控，跳过后仍须新的发送授权。切片顺序与逐项提交、自动化结果、回退方式和真机待验项见[§7.6–§7.7](design-decisions/voice-agent-tools.md#77-实施结果2026-12)。现有决策接口无自由文本追问字段，所以只用固定的完整重述提示。简短听觉播报**本轮未实现**（见[§7.6](design-decisions/voice-agent-tools.md#76-本轮实施边界2026-12)）。下文 V1/V2/V3 中「逐句候选采纳/丢弃」的描述保留为历史切片记录，页面已不再使用该候选面板。

### 当前交付状态（2026-12）

| 能力 | 实现状态 | 默认与回退 |
|---|---|---|
| 连续听写 | `ContinuousVoiceSession` + `spb_platform` 会话级采集；暂停/继续/结束/撤销上一句；处理期只显示“正在转写” | 入口按钮默认关闭；结束、离页或提交后释放麦克风并停止会话 |
| Jev 决策 | Go `POST /api/voice/decisions` + `VoiceDecisionApi`；七类意图、固定预算/错误/脱敏。页面把本句暂存后再请求，`unknown` 不再登记为待点选候选 | 未配置 TypeSafe 时 503 `not_configured`；`unknown` 保留原稿并提示重说，采集恢复后可直接重说；未解决时阻止提交 |
| 草稿改写 | Go `POST /api/voice/draft-edits` + `VoiceDraftEditApi` + diff/撤销/可恢复重录；修改指令只作为改写输入，不入正文 | `voice_edit` stage 未绑定 503；改写成功只回显差异，必须重新取得发送授权 |
| 无法识别后的重输 | `VoiceReentrySession` 只保留一个有界待恢复问题 + 「跳过这句」闭集控制；重说成功/明确跳过才关闭问题 | 未解决时按钮、Enter 与语音共用门控；跳过不删正文、不撤销操作、不授权发送；手改草稿/切账号/离页使旧上下文失效 |
| 请求取消与故障分类 | 已有 `CancelSignal` → Dio `CancelToken` 及固定故障分类；决策/改写新增请求快照与代次校验 | 手改/结束/换号/会话重建后旧成功、失败和收尾无权影响新请求；真实前台及页面代次已接通 |
| 发送事务 | `SubmissionAttempt` 固定账号/版本/请求键/正文/附件；受理未知不换键 | 失败保留草稿；同事务重试复用原键、原正文和已上传附件 |
| 严格语音确认 | `matchStrictVoiceSend` + `authorizeVoiceSend` 已接决策和提交事务；旧确认须先通过请求快照校验 | 发送模式默认 `off`；新稿必须新确认，后台/遮挡后旧授权与旧 canEnqueue 不恢复 |
| 自然语言发送 | `NaturalLanguageSendGate` 仅有 shadow 统计 | 永远 `enforced:false`，无执行入口；校准证据与显式开关同时齐全才允许未来评估 |
| 声纹过滤 | 仅证据接口与拒绝逻辑 | 未接真实模型；开启时 `unknown/notRequested/mismatched` 一律拒绝自动发送，绝不伪造 matched |
| 免手页入口与取消 | 大字页首次进入自动开麦，首次及留页再唤醒均接管已有录音/结果；Jev `cancel` 结束本次输入并保留草稿 | 唤醒落点按账号默认关闭；同页再唤醒不叠页，客户端验收见 §9.6，真实线路待验收 |
| 群回复自动播放 | `cb1269f` 接入同请求 reply TTS 等待和媒体播放，偏好按账号默认关闭 | 依赖群 TTS；分页/文件生命周期及分段完整性修复见 §9.7，明确重播见 §9.9，有条件续听见 §9.10 |
| 免手页临时亮屏 | `8a4205f` 接入前台屏幕常亮；本项补齐路由遮挡及异步开启在途时释放 | 不等于后台音频或后台采集，功耗与系统策略待真机验收 |

移动端后台/锁屏、登出/切账号、手动录音/媒体抢占与桌面麦克风租约丢失已有停止或暂停
采集的路径；迟到动作已有客户端校验，真实前台与页面资格修复及本次自动化证据见 §9.5。
这些结果不能代替后台/锁屏的真机验收。
回前台默认不自动开麦，不能复用旧发送确认。偏好按账号保存；切换账号读取各自默认值。
临时分享 engine 不装配语音控制器、决策或发送事务。

使用与排障：

- 在设置页打开连续听写并授予麦克风权限；进入悬浮输入窗后点“连续听写”，状态行只在可说话时显示监听。处理期间按钮/提交会禁用，避免把上一句旧稿或半句结果发出去。
- 没听懂时不会再弹候选：页面提示「没听懂这句，请重新说一次」并恢复听写，直接重说即可；如果不想再说，说「跳过这句」只关掉这个问题，草稿与已生效操作都不变。草稿有效时也可手动改稿，未完成的那句随即作废。
- 修改歧义或需要澄清时，按固定文案要求**完整重述**这次修改要求（服务端暂不返回自由文本追问，客户端不会伪造具体问题）。改写后可撤销；重录只替换明确目标，失败保留原文。
- 503 `not_configured` 表示服务端 Jev 或 `voice_edit` stage 未配置，联系管理员检查凭证/stage 绑定；429 检查是否已有语音请求在途；504/499 保留草稿重试，受理未知时重试会复用原请求键。
- 后台/锁屏/来电/手动录音会停止连续会话且不自动续录；回前台重新手动开启。若麦克风被其他应用占用，先结束占用再开启，不要靠重复点按恢复。

**历史无头验证（2026-12 较早轮次实测，本次未重跑）**：`spb_models` 554、`spb_api` 722、`spb_domain` 1654 项 `dart test` 通过；`spb_platform` 401、`spb_features` 1894、`spb_desktop` 298、`spb_mobile` 267 项 `flutter test` 通过；`dart analyze .` 无问题；`tools/check_*.sh` 全部通过；`flutter build linux --debug` 与 `flutter build apk --debug` 成功（产物仅用于验证，未暂存、未发布）。此前一轮 Go 侧 `go test`/`go build` 也通过，但本轮 Go 代码**一行未改**。这些结果不能替代真机交互、麦克风前后台、耳机/来电或功耗测试。

**仍待真实条件的发布前提**：至少使用真实 Jev/改写凭证与真实中文音频验证意图准确率、ASR 漏否定词/提前收句风险、改写线路结构；在 Android 真机与目标桌面验证权限、锁屏/前后台、音频中断、通话/媒体抢占、悬浮窗关闭重建和麦克风租约；完成风险-覆盖校准与回退演练。未满足前保持连续听写默认关闭、发送默认 `off`，自然语言发送保持 shadow。

以下 §1–§8 保留原始分阶段设计和实现前基线，不将其中「当前未接入」「拟新增」等
历史描述视为新的现状结论；语音端点与提交事务已接线，最新缺陷和当前下一步见 §9。

## 1. 第一版交付目标

用户显式进入连续语音模式后，可以完成：

```text
说正文 → ASR → UI 回显
  → 继续说补充内容，或说修改要求
  → Jev 判断意图 → 必要时 LLM 修改 → UI 回显差异
  → 说出明确发送指令 → 策略校验 → 复用 enqueue
```

不使用发送倒计时。空闲超时只结束本轮采集并保留草稿，但**必须先把采集端点参数从「一次性短命令」改成会话级**：当前是 1.2 秒静音收句、8 秒无语音结束、60 秒硬上限、能量阈值上限 0.012（见 §2.1）。不改这些参数，30 秒空闲永远不会先到，嘈杂环境还会退化成每轮固定录满 60 秒。后台、锁屏、登出和账号切换沿用现有停止边界，但通话/媒体/手动录音抢占麦克风时必须作为「采集租约丢失」事件通知会话，不能像现在那样静默把相位打回关闭。旧听写和一次性命令模式保持可用，连续模式单独开启；普通听写中出现「发送」仍按正文处理。

第一版采用一句一处理的串行模式：处理期间显示「正在转写 / 判断 / 修改」，完成后自动显示「正在听」。不承诺处理期间的话被录入；页面必须明确显示何时可以说话。若实测这种等待无法满足体验，再单独评估有界缓冲或流式 ASR。

V1 没有决策模型，默认行为是「转写一律追加到草稿 + 可见撤销」。V2 引入判断后，`unknown` 必须保留为可见的待解决候选，提供采纳、丢弃和重试入口；候选未解决时阻止自动发送。V2 不再承诺每句自动追加，但不能静默丢掉普通口述。

第一版不依赖端侧声纹、完整本地 ASR、向量数据库或多人语音分离。语音确认先复用服务端 ASR + 本地严格完整文本匹配，无需用户额外录制控制词模板。文本命中只说明转写结果符合规则；ASR 漏掉否定词后，Jev 重读同一文本也无法恢复原话，不能把二者一致当作独立音频证据。自动发送发布前须以真实音频评测这项剩余风险。

## 2. 已核对的复用入口

| 现有入口 | 可复用内容 | 限制 |
|---|---|---|
| Flutter `packages/spb_platform/lib/src/voice_activation.dart` | PCM、20 ms 帧、能量门控、内存 WAV、ASR 重试、epoch、麦克风互斥与前后台处理 | 端点参数是为一次性短命令调的（详见 §2.1）；命令路径每轮重新 `_open()` 且不回填 pre-roll；`transcribing/review` 丢弃音频帧；消费草稿后回到唤醒或关闭，不会自动录下一句；抢占后不通知会话 |
| Flutter `packages/spb_features/lib/src/quick_capture/overlay_quick_capture_page.dart` | 草稿、附件、返回保护、一次性命令与现有提交入口 | `acknowledgeTranscript()` 是采集结果消费，不是发送授权；`_canSubmit` 尚未覆盖判断、改写和待解决候选，接入时必须改为领域会话统一提供资格 |
| Flutter `packages/spb_features/lib/src/quick_capture/voice_command.dart` | 闭集匹配与歧义处理的结构 | 现有归一化删除问号、引号、括号和空白并剥离客套语，不能直接用于自动发送；原命令只有设置/返回/重录/取消 |
| Flutter 两端 `lib/providers.dart` | 按账号装配、SpeechApi、生命周期 | 两端接线需同步；当前控制器的转写回调只返回 `String` |
| Go `apps/go-api/internal/server/speech.go` | 上传限制、凭证解析、Whisper 调用 | 已设置 `vad_filter=true`、中文、关闭前文条件；目前返回值只有 `text`，没有独立 VAD 片段或声纹结果 |
| Go `apps/go-api/internal/typesafe/{types,client}.go` | **TypeSafe System One / Jev 已有客户端**；`Choice`、`Noul`、多问题同一次 `Ask`、模型版本、概率分布 | `ChoiceAnswer.Confidence` 是分布集中度；默认 `Timeout` 60 秒、5xx 2 次、429 4 次、退避 300 ms 起，但重试等待 `select` 在 ctx 上，交互链传更短的 ctx 即可把最坏延迟钉住；代码存在不等于线上凭证或线路可用 |
| Go `apps/go-api/internal/chatpipeline/classify_feedback_judge.go` | 有待答上下文时才判断、独立超时与失败降级的模式 | 不复用类别、阈值、TTL 或业务提交动作；其错误原因拼入 `err.Error()`，上游错误可能携带响应正文，不能照搬为无正文诊断 |
| Go `apps/go-api/internal/llmconfig/manager.go` | 统一 provider、凭证引用、stage 绑定及热更新 | 新语音改写 stage 需正式登记；不新增独立的凭证或 `.env` 配置真源 |
| Go `apps/go-api/internal/llm/embedding_client.go` | 已有文本向量调用与批处理 | 文本向量不是说话人嵌入；不恢复已删除的 group embedding 路由 |
| Go `apps/go-api/internal/chatgate/arbiter.go` | 纯决策与最终校验分离、shadow/enforce 的设计经验 | 不调用续跑/建确认卡/调度 turn 的业务方法来修改草稿 |
| Go `apps/go-api/internal/server/quick_capture_enqueue.go` | **后端幂等入口已具备**：`userID:client_request_id` 作 MQ 消息 id，消费侧 request_id 恒为 `mq-<msgID>`，`ackIfExistingTerminal` 对 completed/cancelled/failed 直接 ack、queued/running 照常 drain | 调用方必须固定合法键；换键会成为新请求，同键修改正文或附件不能表达新提交，也没有载荷一致性校验保证 |
| Flutter `packages/spb_domain/lib/src/quick_capture_enqueue_usecase.dart` | 普通悬浮输入实际走的附件上传与 enqueue 编排；已有 `requireAllAttachments` | **当前未传 `clientRequestId`，也不保存上传结果供重试复用**；默认允许部分附件失败后继续投递；不能直接宣称已有自动发送事务 |
| Flutter `packages/spb_domain/lib/src/quick_capture_reply_task.dart` | “生成并填入”已传 `client_request_id`，重试复用同一键；SSE + 轮次对账恢复 | 不是普通悬浮输入提交路径；`run()` 等待期间不允许第二次 run；10 分钟回复超时与「已受理」是两个状态 |
| `api-gateway` `configs/gateway.yaml` 的 `pba` 路由 | 客户端 baseUrl 已含 `/pba`，新 `/api/voice/*` 自动可达 | 网关 `timeout: 60s` 是 ASR 的实际上限；新区块若只落在默认写档限流，模型调用配额形同虚设 |

这些 Go 路径是只读核对到的实现入口，尚未作修改。后续后端任务需在 `super_partyb/apps/go-api/` 单独开发、测试与提交；当前 Flutter 项目边界不因本计划而放宽。

### 2.1 已核对的现状数字

以下取值来自代码而非估算，实现时不要按「默认值」假设：

- 采集帧 20 ms（320 samples @16 kHz）。命令模式收句 = 至少 200 ms 有声 + 1.2 秒静音（60 帧）；无语音 8 秒（400 帧）就结束；全长硬上限 60 秒（3000 帧）；能量阈值 `clamp(noiseFloor*3, 0.008, 0.012)`，噪声地板上限 0.012 —— 底噪高于它时 `speech` 恒真，`_silence` 被反复置零，无法累积静音。
- pre-roll 只有 200 ms（10 帧），且只在唤醒分支收集；命令/连续路径不回填，`_preRoll` 在命令模式下是空的。
- 客户端 `SpeechApi`：send 90 秒 / receive 120 秒且**没有 CancelToken**；服务端 `http.Client` 110 秒；网关 `/pba` 60 秒；Cloudflare 音频上限 12 MiB。连续模式的感知延迟主要由 ASR 决定。
- 服务端转写只取 `result.text`（`vad_filter=true`、`language=zh`、`condition_on_previous_text=false`、固定 `initial_prompt`），不返回 no-speech 或词级证据。
- `/me/quick-capture*` 属限流 send 档（1 rps / burst 5），其余写操作是 write 档（burst 20）；`/api/voice/*` 若只挂在 `/api` 组会落到 write 档。
- 新 `llm.stage.<name>` 在 `internal/llmconfig/manager.go` 的 `StageNames` 登记；`internal/server/runtime_settings.go` 的 catalog 已遍历该列表生成配置项，无需再独立登记。需要中文展示名时同步补 `llmStageLabel`，并核对 stage 参数的实际消费。
- 当前 `VoiceActivationPhase` 没有判断、改写或提交状态，`voice.busy` 也不覆盖这些阶段；连续模式不能继续以它作为完整发送资格。

## 3. 模块与职责

| 层 | 拟新增或调整 | 职责 |
|---|---|---|
| `spb_domain` | 连续语音会话归约器、草稿操作历史、候选与发送事务 | 纯 Dart；统一提供 `canListen/canSubmit/hasUnresolvedCandidate` 等资格，覆盖判断、改写、澄清、重录与提交；不依赖 `spb_platform` 的枚举 |
| `spb_platform` | 复用采集控制器，增加会话级采集接口 | 会话内保持采集流常开、只重置缓冲；命令/连续路径回填 pre-roll，但不回填处理期间丢弃的音频；暴露会话级端点参数；把通话/媒体/手动录音抢占转成「租约丢失」事件。不调用 LLM、不执行发送 |
| `spb_models` | 意图/改写 DTO、证据状态与模型版本 | 手写契约；未知枚举、缺字段和非法分数安全降级 |
| `spb_api` | 决策/改写请求、取消与超时预算 | 复用登录态 Dio，客户端不携带模型供应商密钥；ASR 也要有可取消的交互预算，不能沿用 90/120 秒默认值 |
| `spb_features` | 连续模式 UI、回显、差异、暂停、重试与撤销 | 接收状态并触发用例；所有发送仍走同一提交入口 |
| `apps/spb_mobile` / `apps/spb_desktop` | 偏好与依赖装配 | 两端一致，移动端保持前台限制 |
| Go API | 无副作用语音意图与改写适配、声纹实验适配 | 登录态隔离、模型复用、预算、取消、大小限制和无正文观测；决策响应**不返回可执行的 `send`**；新区块要显式登记限流档位 |

模块名称在编码时按已有结构确定，不为每个动作都新建一个服务。新增行为放在连续模式会话里，避免把全部 UI/草稿逻辑塞入 `VoiceActivationController`。领域会话是业务资格的唯一来源，采集相位仅描述设备状态；两者的适配只有一处，放在符合依赖方向的 platform/features 或 app 装配层。按钮、Enter 和语音发送共用领域资格，不能分别依赖 `voice.busy` 或页面布尔值。

## 4. 任务拆分与依赖

### V0：契约、基线与评测骨架

交付：

- 确定首批意图：`append/edit/send/rerecord/cancel/undo/unknown`；补充 `undo` 支持语音撤销修改。
- 固定语义：`cancel` 结束本轮交互并保留草稿；`undo` 回退最近一次仍可撤销的草稿操作。`rerecord` 优先替换当前待解决的转写候选；否则只针对仍处于草稿历史顶端的最近一次语音追加。进入重录时保留原文，下一句作为替换正文，成功后才提交新版本；失败或取消保留原文。无明确目标、目标后有手动编辑或改写时要求澄清，不猜测范围。整稿替换必须是明确修改要求。
- 区分空草稿的初次听写与已有草稿的控制输入；孤立的「可以了」没有待答上下文时不等于发送。待答对象须有候选 ID、来源 `utteranceId`、基础版本和允许的答复；澄清答复不能沿用为发送授权。
- 为现有 ASR 测量端点等待、上传、转写耗时；记录当前 `vad_filter=true` 基线。
- 用人工编写的文本案例和假接口建立离线评测，真实音频另由用户显式同意录制；训练/校准/测试按说话人和设备拆分。
- 定义候选接口及 JSON 示例，标注为提案，不把未落地路径登记成现有 API。

退出条件：纯客户端可实现部分与必须使用服务端凭证、模型的部分已经分开；现有语音行为有回归基线。Jev、改写模型和声纹模型的实际可用性分别核验，不根据客户端代码推断部署状态。

### V1：客户端连续交互骨架（依赖 V0，不依赖新后端）

交付：

- 显式开启、按账号隔离的连续模式；默认关闭。
- 单采集流与串行请求；每轮有 `sessionId/utteranceId`，草稿有递增 `draftRevision`。领域会话区分采集、转写、判断、改写、待解决候选和提交阶段，统一约束采集与发送。
- 回显后无需重新说唤醒词即可录下一句；当前普通听写与一次性命令入口语义不变。
- 有界撤销历史，建议先以 10 版和独立总字符预算双重限制；记录操作 ID、来源 `utteranceId`、修改前后版本及变更范围，支持明确目标的重录。具体预算实现时确定。
- 打字、撤销、附件增删、离页、切账号都更新相应内容/会话版本，使旧结果和旧发送许可失效。
- UI 显示正在听、转写中、修改中、暂停、重试及已发送；暂停和停止一键可达。
- 空闲超时按会话计算（先取 30 秒），只计真正处于采集态的时间；网络处理中不计时，不显示发送倒计时。超时后暂停采集并保留草稿，一键恢复。前提是会话级端点参数已经改好：控制器的 8 秒无语音结束会先于 30 秒触发。

退出条件：假 ASR 能稳定跑多轮追加与撤销；手动修改期间的旧 ASR 结果不覆盖新内容；切后台、来电/设备中断、手动录音租约争抢仍能正确停止。

### V2：Jev 意图判断与 LLM 改写（依赖 V0；客户端接入依赖 V1）

交付：

- 候选 `POST /api/voice/decisions`：复用现有 TypeSafe 客户端，新增语音领域适配，不复制归属反馈判定器。
- 一次 `Ask` 携带共享状态和多个问题：主意图 `Choice`、是否有否定/条件/未来发送、是否存在组合动作或歧义。避免每个问题单独网络调用。
- 状态只包含当前草稿、最新一句、最近必要操作和可执行动作；初次输入不携带整份聊天历史。草稿与用户话语作为待分析数据，不能覆盖动作规则。
- 保留每个选项的概率、top1/top2 margin、分布集中度、实际模型版本和策略版本；模型未知类别、非法概率、缺字段、超时统一进入 `unknown`。
- 模型未知类别、非法概率、缺字段和超时保留为待解决候选，不修改现有草稿；候选未解决时阻止自动发送。可恢复监听以接收澄清，答复绑定明确候选；多个未解决对象不能按“最新一句”猜测，数量与文本总量须有上限，达到上限暂停采集并提示处理。采纳、丢弃、重试和替代均显式更新候选状态并使旧许可失效。
- 分数不简单平均或相乘。Jev 的集中度不等于正确率；语音业务单独校准，不复用反馈业务的 `0.7`。
- 改写复用统一 LLM 配置入口，拟增加 `voice_edit` stage；服务端接收原文和修改要求，不建 group、不建 turn、不 enqueue、不调用工具。Jev 的 `Choice/Noul/Score` 不生成自由文本修改指令；改写请求使用关联的原始口述，组合动作无法安全分离时先澄清。
- 客户端本地计算 diff，模型返回的 `changes` 仅作辅助；用户可撤销。修改接口返回 `base_revision`，过期响应不得自动覆盖。服务端校验结束原因、结构和长度，拒绝 `finish_reason=length`、拒答、工具调用、空结果或不完整响应，保留原稿；不能只调用 `ExtractContent()` 就视为成功。
- 「改正式一点然后发送」只有修改要求可明确分离时才先改写回显，否则澄清；完成后重新获得对新版本的发送授权，同一结果不能同时生成新正文并发送。

建议预算作为初始实验参数：Jev 总预算 5 秒，改写总预算 15 秒；允许取消。重试必须包含在总预算内，不让默认 60 秒客户端或 429 退避拉长交互。超时保留当前草稿与本句候选，可重试或先显式解决候选再手动发送。这些是拟定预算，实际延迟需测量。

退出条件：追加、修改、撤销与澄清可语音循环；Jev/LLM 失败不丢草稿、不触发发送；修改不污染真实对话。后端接口落地后再同步 `docs/api-contract.md` 和客户端手写 DTO。

### A1：音频质量与 VAD 对照（可与 V1/V2 并行）

交付：

- 客户端检查格式、长度、全零及削波等元数据；低能量仅提示，不直接判定非本人。
- 服务端对比现有 Whisper 内置 `vad_filter=true` 与独立 VAD；记录截断、空录音及 ASR 质量变化。
- 先观察结果，不默认裁剪有效语音；确需裁剪时保留前后边界并验证短词、否定词和数字不丢失。
- 服务器新增模型运行方式单独评估，遵守宿主二进制与隔离边界；本计划不安装 Docker、不部署服务。

退出条件：新增 VAD 有明确收益且不增加轻声、短语、否定词的漏检；否则保留现有过滤，不为增加模型而增加模型。

### A2：服务端说话人验证实验（依赖 A1 与独立声纹注册设计）

交付：

- 对比至少一个专用 speaker embedding 模型；不使用文本 embedding 或 MFCC 均值画像替代声纹。
- 独立注册流程，多段不同内容；明确同意、删除、账号隔离、模板加密和备份清理后才持久化模板。
- 返回 `match/non_match/uncertain/not_enrolled/unavailable`；无注册、故障或短语太短都不能伪装为匹配。
- 先以 shadow 模式输出元数据，保留原 ASR/草稿行为；不自动把新录音吸收到注册模板。
- 评测本人/旁人/电视/回放、不同设备、感冒/轻声、短控制词与轮流说话。重叠语音第一版不尝试分离后自动发送。

退出条件：独立测试集报告误接纳、误拒绝、不确定率与延迟，按时长和设备分组；先确定使用范围，再接入执行策略。未知说话人候选不直接进入执行队列，提供可见的重录或确认入口。

### V3a：发送事务与资格闭环（依赖 V1/V2，先于免点击发送）

交付：

- 连续模式下，按钮、Enter 和语音共用领域发送资格；无在途 ASR/判断/改写、无待解决候选或重录目标、无既有未决提交时才可创建发送事务。手动路径可先通过可见操作解决候选，不能静默忽略。
- 一个动作只认领一次；认领与停止下一句采集在同一状态转换内完成，再进入附件准备与提交，避免自动续录使 `_canSubmit` 拒绝发送，或下一句与提交交错。
- 为实际的 `QuickCaptureEnqueueUseCase`、页面提交回调及两端接线增加稳定的 `client_request_id` 传递，不能把 `QuickCaptureReplyTask` 的实现当作这条链路已经具备的能力。
- 创建 `SubmissionAttempt`，固定请求 ID、账号/会话、草稿及附件版本、正文和附件来源快照；保存成功上传的附件 ID。enqueue 前冻结最终正文与附件 ID 集合；同一事务重试复用原键和相同载荷，不重新上传已成功附件。修改内容属于新事务，不能复用旧键掩盖载荷变化。
- 自动语音提交要求附件全部成功，复用 `requireAllAttachments`；有失败时不 enqueue，保留草稿、成功上传结果及失败项，允许重试。手动提交既有的部分失败语义保留，但不能据此缩减自动授权的附件集合。
- 异步读文件/上传后，在真正调用 enqueue 前复核前台、账号、会话、版本和附件集合；失效则停止未发出的提交。请求发出后，取消、超时和离页不能撤销服务端受理，旧结果也不能清空另一个账号或新版本的草稿。
- 提交结果区分「已确认受理」「确定未提交」「受理结果未知」。上传阶段失败且尚未 enqueue 可确认为未提交；enqueue 发出后的网络超时、响应丢失或无法判定的服务端错误按未知处理，不直接标为未投递。`delivered` 布尔值不足以表达此状态，需扩展结果与 UI。
- 未知状态保留草稿和事务，阻止重复创建同一逻辑发送。允许使用原键及原载荷重试，或按请求 ID 对账；未查到 turn 不证明未受理。页面重建和重新开启语音不能把未决事务变成新请求；账号切换时隔离保留，已发出的结果按原账号归档。已确认受理才清理对应草稿并显示“已受理”，不能用 turn 执行成功代替入队受理。
- 复用 `_handleSubmit` 对应的业务校验与提交用例；生成并填入模式继续使用独立生成语义，不把语音“发送”隐式转换成生成请求。该模式的语音控制另行定义，首版不开放免点击提交。

退出条件：以假上传/入队接口验证按钮与语音共用资格、载荷冻结、账号/版本失效、部分附件失败、受理响应丢失及同键重试；V3b 不能绕过此交付。

### V3b：语音发送闭环（依赖 V3a；声纹策略启用时依赖 A2）

交付：

- 仅在连续模式、当前版本已回显且领域资格允许时识别明确发送授权。普通正文录音、重录的替换正文中不扫描局部关键词提前发送。
- 对 ASR 原始完整文本使用独立的严格匹配器，先检查否定、条件、疑问、引用及额外正文，再按受控规则处理句末标点；不复用会删除问号/引号/括号并剥离客套语的 `normalizeVoiceText()`。例如 `发送？`、`“发送”` 均不构成授权。缺少这些符号也不证明原音频无疑问或引用，仍须音频评测。
- 语音确认首版只开放经评测的闭集命令。自然语言发送先 shadow；后续 enforce 必须通过校准后的 Jev 候选，并满足至少一项本地准入：单独评审的完整语句白名单/确定性规则，或经音频评测的整句控制模板；所有路径均须通过原始完整文本的否定及歧义检查。未建立本地规则或模板的表达只提示候选，不能仅凭 Jev 分数发送；基于同一 ASR 文本的规则与 Jev 不算独立音频证据。
- 授权绑定账号、会话、当前草稿和附件版本；用户、模型或候选状态改动后必须重新授权，再按 V3a 原子认领并复核。明确无归属投递，不能称为发到当前对话。
- 开启声纹过滤的模式里，`uncertain/unavailable/not_enrolled` 阻止自动发送并保留手动入口。未开启声纹时不能把其缺失标记为“已验证本人”。

退出条件：明确语音确认可以免点击发送，组合修改指令和否定语句的测试不得误发；真实音频评测另覆盖否定词漏识别、疑问/引用标点缺失、停顿造成的提前收句，剩余风险达到发布门槛才开放。自然语言发送先 shadow 后显式试用，不能按未校准分数默认开放。

### V4：向量与端侧优化（按瓶颈决定，不阻塞第一版）

- 只有当 Jev 调用量、成本或延迟成为瓶颈时，再比较“规则 + Jev”和“规则 + 向量候选 + Jev”。
- 意图原型预先编码，模型版本变化失效缓存；用户文本向量不落诊断日志。多一次 embedding 请求可能增加延迟，需计入端到端对照。
- 验证负例和否定表达的误召回；没有收益就不接向量层，不为少量意图建向量数据库。
- 声纹端侧迁移对比包体、初始化、内存、耗电、各 ABI 和模型许可；本地 KWS、完整 ASR、多人分离分别评估，不混成一次升级。

## 5. 候选契约的公共要求

以下路径和字段均待后端审定：

| 能力 | 候选接口/策略 | 兼容要求 |
|---|---|---|
| 现有转写 | `/api/speech/transcriptions` 继续支持 `{text}` | 不破坏普通录音与旧客户端 |
| 新音频证据 | 可在新分析接口返回质量/VAD/声纹状态，或为原转写新增可选字段 | 先决定只上传一次的处理方式，避免验证与转写重复上传同一音频；未返回证据必须显式表示未知 |
| 意图 | `/api/voice/decisions` | 校验合法类别、有限数值、概率范围及分布结构；`send` 仅为候选，不返回可执行授权；`unknown` 保留为待解决候选并阻止自动发送，澄清关联候选 ID 与基础版本 |
| 改写 | `/api/voice/draft-edits` | 纯草稿转换，`base_revision` 原样关联；客户端只认当前版本；适配层拒绝截断、拒答、工具调用及结构异常，不能把非空正文直接当成功 |
| 声纹注册/删除 | 具体路由待定 | 使用登录态身份，不能相信请求正文传入的账号；删除覆盖实际模板与缓存 |

会话标识仅用于请求关联，不代替身份认证。请求包含长度限制和明确取消语义，服务端从现有可信身份入口确定用户。模型供应商凭证留在服务端；改写和决策接口有配额与并发限制。无新增 WebSocket，第一版使用普通 HTTP；需推送时遵守现有 SSE 约束。

诊断只包含阶段、耗时、固定错误类别、模型/策略版本和必要分类统计；不记录音频、转写、草稿、模型正文或声纹向量。TypeSafe 客户端会把上游错误响应片段放进 error，LLM 客户端也可能在 HTTP/解析错误中携带正文；语音适配层须映射为固定错误码，不向日志、诊断事件或客户端透传 `err.Error()`、响应片段及模型原始输出。已有服务端日志与新诊断的字段边界分别核对，不能声称现有全链路日志已经匿名化。

## 6. 验收与回归矩阵

| 场景 | 必须满足 |
|---|---|
| 初次正文、两次追加 | 内容顺序正确、只消费一次，不因含“发送”一词执行 |
| “不要发送”“发送之前先改一下” | 完整语句后判断，不提前投递 |
| “改正式一点然后发送” | 可分离的修改先回显，等待新的授权；无法分离时澄清 |
| `发送？`、`“发送”`、否定词漏识别、停顿提前收句 | 原始文本疑问/引用不授权；音频误识别风险单独评测，文本规则与 Jev 一致不算独立证据 |
| “三点”追加后说“改成四点”，判断超时，再说“发送” | 保留候选并阻止自动发送，不能把旧的“三点”直接投递 |
| 判断/改写期间按 Enter，或语音发送与自动续录交错 | 所有入口共用领域资格；发送只认领一次并暂停下一句采集 |
| LLM 返回前用户打字、撤销或增删附件 | 旧结果不覆盖，不沿用旧发送许可 |
| “取消”“重录”“撤销修改” | 语义独立；重录有明确操作目标，成功替换前保留原文，后续手动编辑不能被旧快照覆盖 |
| 空闲、后台、锁屏、账号切换、音频中断 | 终止会话或暂停，旧结果不再执行，已存在草稿按原边界保留 |
| Jev 超时、缺字段、NaN/非法分数、未知类别 | `resolve_action` 时可走 LLM 保守降级；降级失败或未开启则显示可恢复状态，草稿不丢，不发送；降级不得伪造 Jev 证据 |
| 改写为空、超限、`finish_reason=length`、拒答、工具调用、结构异常或提示注入 | 保留原稿，不提交截断正文或执行模型描述的动作 |
| Jev/LLM 的错误响应包含输入回显 | 日志、事件和客户端只得到固定错误类别，不含响应正文 |
| 空录音、轻声、噪声、短否定词 | 能区分质量不足与无语音，不凭音量判为非本人 |
| 未注册/声纹不确定/验证服务故障 | 不冒充已通过验证；开启过滤时阻止自动发送 |
| 重复识别、重复消费、入队成功但响应丢失、页面重建后重试 | 进入受理未知状态并保留事务；原键、原正文和原附件 ID 重试，不重复投递，不凭未查到 turn 判断失败 |
| 自动提交时部分附件失败、上传后账号/版本变化 | 未 enqueue 时停止，保留草稿及上传状态；不能缩减附件继续自动发送 |
| 请求发出后切账号或编辑新草稿 | 不声称已撤销；原事务按原账号处理，不清空新草稿 |
| 桌面/移动不同入口 | 无隐式切换成连续模式；临时分享 engine 保持原能力边界 |

客户端执行受影响的 domain/platform/features/mobile/desktop 测试及接线守卫；API 用契约样例验证兼容和错误分支。后端修改运行相关包与 `go test ./...`，使用假 Jev/LLM/声纹适配器验证，无需把真实正文送往外部模型才能通过 CI。

真机评估独立列出 Android、桌面设备、耳机/内置麦克风、近远距离、权限和来电场景；无头测试不证明误唤醒、声纹精度或省电效果。

## 7. 指标、发布与回退

- 交互：每条有效消息操作次数、完成率、暂停/重录率，ASR/Jev/改写及总流程的 p50/p95；等待时间造成的漏说单独统计。
- 意图：各类 precision/recall、`unknown` 比例、发送错误率和 risk-coverage；Jev/提示词版本改变后重新校准。
- 声纹：误接纳率、误拒绝率、不确定率，按设备、噪声和有效语音时长分组。
- 零次误发不代表安全概率为零；独立样本且观测零次错误时，95% 错误率上界可粗略用 `3/N` 估计。上线前明确目标与所需样本量，不能用几百条普通句子证明极低误发率。
- 回退：连续模式、远端改写、声纹过滤和自然语言自动发送独立开关；关闭后回到现有听写 + 手动发送，不丢草稿。
- 顺序：离线/假接口 → 模型可用性验证 → 真机显式试用 → shadow 校准 → 有条件 enforce。声纹异常不静默关闭已启用的过滤并继续自动发送。

## 8. 建议提交顺序与当前下一步

建议拆为可独立审查的交付：

1. V0：契约提案与评测用例；A1 基线记录。
2. V1：纯状态归约与版本测试，再接采集续录，再接 UI 和两端装配。
3. V2：后端 Jev/改写适配与契约测试，再同步客户端 DTO/API、差异回显和撤销。
4. A1/A2：VAD 对照和说话人 shadow 实验独立推进，不阻塞草稿交互。
5. V3a：先完成实际提交路径的稳定请求键、不可变载荷、受理未知状态和统一资格；再做 V3b 严格语音确认。自然语言发送建立本地准入规则并完成音频校准后才开放。
6. V4：依据端到端数据决定是否引入向量候选、本地 KWS 和端侧声纹。

V0–V3b 的代码与当时无头验收已完成，§6.124 §7 的重输流程也已在客户端落地（提交 `d7ef491`、`d5add50`、`f8c79a6`、`bf7465a`、`0f7932b` 与历史交付记录提交）。本次审查另发现发送/会话/TTS/布局缺陷，后续先按 §9 修复并实现已选定的使用优化，再做真实线路、真实音频和真机验证。既有测试未覆盖的新问题不能视为已通过；未通过发布前提时保持既有默认开关，不把连续模式、严格语音确认或自然语言发送标记为可发布。

回退：重输闭环全在 Flutter 仓库内，`git revert` 上述提交即可回到候选面板行为；页面注入 `voiceDecide`/`voiceEdit`/`voiceSendSettings` 均为可选，缺省时退回 V1 直接追加与手动提交，服务端与数据库无需变更。

## 9. 免手页修复与使用优化实施范围

### 9.1 本次状态与提交顺序

**本轮客户端修复与使用优化已完成，最终双端自动化和调试构建通过，真实模型及设备验收待执行。** 设计、缺陷触发条件与自动化/真机
矩阵统一见 [§6.125 §11](design-decisions/hands-free-quick-chat.md#11-客户端缺陷修复与使用优化方案)。
在 Flutter 仓库内依次交付，每项完成其独立验收后立即 Git 提交，并记录实际提交哈希与
命令结果；不把多个任务积累到最后一次提交，不 push、不提交构建产物或其他工作区改动。

| 交付物 | 行为边界 | 验收入口与退出条件 | 当前状态 |
|---|---|---|---|
| 缺陷与优化方案 | 本文、免手页设计、Agent 工具边界及索引同步；不提前标记业务修复完成 | 文档引用/索引和体积守卫通过，差异检查通过 | 已提交 `1a050f9` |
| 过期语音动作拦截 | 草稿、账号、输入会话、句子及请求代次检查；旧成功/失败/收尾都无副作用 | features 发送/决策/改写及 domain 版本/事务测试新增迟到场景并通过；新稿必须重新确认 | 已实现，验收记录见 §9.4 |
| 真实前台与页面资格 | 不能使用恒真提交前台回调；后台、遮挡/离页、账号变化收回旧资格和资源 | mobile 生产接线 + features 生命周期测试通过；后台迟到结果无 enqueue/自动播放，亮屏按生命周期释放 | 已实现，验收记录见 §9.5 |
| 再次唤醒与失败恢复 | 双端已在免手页时接管本句；暂停关麦只提示点击恢复，失败保稿，受理未知复用原事务 | 双端入口/连续接线、platform 采集及 features 提交测试通过，不叠页、不丢首句、不将取消当正文 | 已实现，验收记录见 §9.6 |
| TTS 完整性与文件状态 | 本轮完整分页、有界游标、按最新生命周期筛选分段；失败可播部分明确标记 | domain TTS/回复任务测试覆盖跨页、修改/删除、晚到分段、隔离、取消/超时并通过 | 已实现，验收记录见 §9.7 |
| 文字回复与自动播报控制 | 自动播报关闭仍可原页阅读；停止等待不撤回消息，迟到音频不自动出声 | domain 组合等待 + features 免手页测试通过，无第二次 enqueue，正文不抢占草稿，附件警告保留 | 已实现，验收记录见 §9.8 |
| 最近回复语音重播 | 监听可用时按整句闭集执行，从第一段重播当前页面最近音频；不重新合成/发送，不全局劫持正文 | 命令匹配、免手页和媒体预览测试覆盖两段重播、无音频、否定/引用/疑问、明确重播与偏好分离并通过 | 已实现，验收记录见 §9.9 |
| 半双工有条件续听 | 出声前暂停输入，最后一段完成后仅恢复仍有效的本次会话；用户暂停/结束、后台、换号或抢占后不擅自开麦 | platform 媒体仲裁 + features 完整旅程通过，重复完成通知不重复开麦，普通媒体行为不回退 | 已实现，验收记录见 §9.10 |
| 小屏与实际交互状态 | 横屏、键盘、大字体、长文及播放区均可达，关闭/重播/恢复入口清晰 | features 布局与普通输入回归通过：360×640、640×360、viewInsets、大字体无异常，按钮可执行 | 已实现，验收记录见 §9.11 |
| 双端完整回归与交付记录 | 真实装配配假网络跑完整旅程；更新每项最终实现状态、提交与验证证据 | domain/platform/features/双端相关测试、静态分析、全部适用守卫及 Android 调试构建通过，真机未验项明确列出 | 已完成，验收记录见 §9.12 |

### 9.2 执行与记录规则

- 回归测试断言修复后的正确行为，不将断言已知错误的临时探针当作验收通过。
- 命令从对应包运行，设置 `timeout`；Flutter 用现有依赖的 `--no-pub`，纯 Dart 包保持
  无 Flutter 依赖。测试、分析或构建失败需定位处理，不扩大为无关重构。
- 每项提交前核对差异、只暂存本项文件、检查机密与 `git diff --cached --check`，遵守
  Conventional Commits，不跳过 hooks；提交后记录 `git log -1` 与工作区状态。
- 全部业务任务完成后再汇总相关 domain/platform/features/mobile/desktop 测试、
  `dart analyze .`、`tools/check_*.sh` 与 Android arm64 调试 APK 构建的实际结果。
  文档整理轮次只运行文档验收；每次代码修复记录当次的实际验证，不复用旧统计。

### 9.3 真机验收与明确不做的内容

真实条件至少覆盖：中文 ASR/Jev/改写/TTS 完整旅程、再次唤醒、耳机/扬声器重播分段
顺序、播放回声、来电与设备抢占、前台/后台和锁屏、横屏/系统大字体、亮屏功耗与 OEM
策略。记录设备/系统、场景、观察结果和未完成项；没有设备或真实线路时如实写待验收，
调试构建不能代替交互证据，平台政策判断也不能写成保证。

本轮不做后台 TTS/麦克风、熄屏连续唤醒、播放中语音打断、全双工/回声消除、跨页面或
重启后的历史重播库、状态/草稿的新增语音合成，以及持久输入动作/Agent 工具协议。
保留群 TTS 生成前提与现有默认偏好；重播现有音频不改变群设置，也不新增合成请求。
不修改 Go API、不部署、不发布、不 push、不改 AGENTS.md。

### 9.4 迟到动作拦截验收记录

本项根因与实现见 §6.125 §11.5。本次在对应包实际执行：

- features：`timeout 240 flutter test --no-pub test/quick_capture/continuous_voice_send_test.dart test/quick_capture/continuous_voice_decision_test.dart test/quick_capture/continuous_voice_edit_test.dart` → **51 pass，0 fail，All tests passed**。
- domain：`timeout 180 dart test test/voice_send_policy_test.dart test/continuous_voice_session_test.dart test/voice_submission_attempt_test.dart` → **44 pass，0 fail，All tests passed**；领域代码未修改。

新增回归覆盖旧确认不能发送手改后的新稿、相同草稿停止重开仍需要新确认、账号 getter
先变化但无新事件时迟到成功/失败不能跨账号、旧控制动作/改写不能消费新转写，以及
旧 finally 不能解除新请求的 busy。保留并通过既有严格闭集、未完成输入门控、附件/
受理未知事务与一次投递测试。超长修改指令仍能退出处理态并接收下一句。

此项提交标题为 `fix(features): 丢弃过期语音动作与发送确认`，哈希由任务完成记录保存，
避免在提交内容内自引。其余任务继续保持待执行；这些是假设备/假网络的自动化结果，
未做真实 Jev/改写/音频或真机验收；真实前台装配在后续 §9.5 单独验证。

### 9.5 真实前台及页面资源验收记录

根因与实现见 §6.125 §11.6；提交标题为
`fix(mobile): 按真实前台状态限制免手发送与播放`，哈希由任务完成记录保存，避免自引。
本次在对应包实际执行：

- mobile：`timeout 240 flutter test --no-pub test/voice_submission_wiring_test.dart test/voice_activation_test.dart test/continuous_voice_wiring_test.dart test/production_overrides_test.dart` → **20 pass，0 fail，All tests passed**。
- features：`timeout 240 flutter test --no-pub test/quick_capture/hands_free_quick_chat_test.dart test/quick_capture/continuous_voice_send_test.dart` → **33 pass，0 fail，All tests passed**。
- features 同两文件加 `test/chat/agent_media_preview_test.dart` → **37 pass，0 fail，All tests passed**，核对普通媒体预览原有行为。
- desktop：`timeout 240 flutter test --no-pub test/production_overrides_test.dart` → **8 pass，0 fail，All tests passed**，包含生产路由真实生命周期用例。
- 修改的 14 个 Dart 文件 `dart analyze` → **No issues found!**；格式检查、`git diff --check` 及文档引用/体积/索引、双端接线、分层、静默 catch 守卫通过。

移动端测试使用生产路由、语音 provider、取消桥和提交用例，替换音源及网络端点，验证
hidden/paused 期间旧确认及返回前台后的迟到结果不能 enqueue，只有新一轮确认才能发送。
`inactive` 保留之前状态，后台经 inactive 不提前恢复。共享页面覆盖路由遮挡/返回、
后台、卸载时的采集/播放回收、亮屏开启尚未完成时最终关闭、旧 canEnqueue 永久失效、
TTS 进度/成功及下载迟到隔离、换账号后不复活旧音频。路由切换期间控制器停止通知
延后至 build 结束，生产装配回归验证无 build 期标脏异常。

本项只验证客户端假设备/假网络流程，没有真实模型、音频、真机或调试构建结果；OEM
窗口隐藏/锁屏、来电/耳机抢占和亮屏功耗仍须真实验收。再次唤醒在后续 §9.6 单独验证；
回复完整性、文字降级、重播和有条件续听保持待实现。

### 9.6 留页再唤醒及失败恢复验收记录

根因与实现见 §6.125 §11.7；提交标题为 `fix(features): 修复免手页再唤醒与失败恢复`，
哈希由任务完成记录保存，避免自引。本次在对应包实际执行：

- mobile：`timeout 240 flutter test --no-pub test/voice_activation_test.dart test/continuous_voice_wiring_test.dart` → **10 pass，0 fail，All tests passed**。
- desktop：`timeout 240 flutter test --no-pub test/desktop_integration_test.dart test/voice_activation_wiring_test.dart test/continuous_voice_wiring_test.dart` → **51 pass，0 fail，All tests passed**。
- features：`timeout 240 flutter test --no-pub test/quick_capture/hands_free_quick_chat_test.dart test/quick_capture/voice_submission_test.dart` → **38 pass，0 fail，All tests passed**。
- platform：`timeout 240 flutter test --no-pub test/continuous_voice_capture_test.dart` → **11 pass，0 fail，All tests passed**。
- features 两文件加既有 `continuous_voice_send_test.dart`、`continuous_voice_decision_test.dart`、`continuous_voice_edit_test.dart`，以 `timeout 60 flutter test --no-pub` 执行 → **89 pass，0 fail，All tests passed**，核对旧动作/发送确认保护。
- 修改的 16 个 Dart 文件 `dart analyze` → **No issues found!**；格式检查、差异检查、文档引用/体积/索引、双端接线、分层、静默 catch 与测试辅助同步守卫通过。

双端测试使用真实宿主/生产路由及决策取消桥，注入唤醒采集/结果相位和假 Jev，核对
同页 controller、草稿、接管意图消费及取消路径。共享页用例覆盖 recording/transcribing/
review × cancel/edit 六种接管，已有采集流不重开、重复通知不重复决策；platform 用
合成 PCM 验证实际流接管、暂停、恢复失败及显式重开。另一个页面用例实际投喂 PCM，
验证快速失败/成功的 ASR 相位不会漏登记句子，显式重试使用相同录音、只交 Jev 一次。
提交测试覆盖返回失败/抛错后的保稿保附件、无自动重发，以及现稿修改后仍以原事务/
原正文重试、冻结附件不重读、旧成功不清新稿。

本项不修改 Go API、严格发送或自动播报默认偏好，没有真实 ASR/Jev/改写/TTS、真机或
新调试构建证据。真实唤醒、权限/设备抢占、耳机/来电/OEM 恢复仍待设备验收；TTS
完整性、原页文字降级、重播、半双工续听及小屏布局仍待各自任务。

### 9.7 TTS 分页、分段完整性与文件状态验收记录

根因、当前服务端 stream/message 差异及保守完整性判据见 §6.125 §11.8。
提交标题为 `fix(domain): 完整收集本轮 TTS 分段与文件状态`，哈希由任务完成记录保存。
本次在 `packages/spb_domain` 实际执行：

- `timeout 180 dart test test/quick_capture_tts_task_test.dart test/quick_capture_reply_task_test.dart test/tts_audio_path_test.dart` → **49 pass，0 fail，All tests passed**。
- `timeout 180 dart analyze lib/src/quick_capture_tts_task.dart lib/src/quick_capture_voice_reply.dart` → **No issues found!**；测试文件单独分析同样无问题。
- 三个修改的 Dart 文件格式检查通过；差异检查及文档引用/体积、分层与静默 catch 守卫通过。

永久回归断言 `beforeGlobalSeq` 和每页 limit=500，跨两页/最新页只有其他轮次仍读到
本轮起点；重复游标、50 页上限不交付残缺尾段。覆盖缺首段、晚到文件、无段数和
message 拆块不能仅凭 `parts: 1` 冒充完整回复；跨页修改、无 UFS id 删除、全部删除、
后续轮次删除本轮路径，以及读取新删除页后挂起超时不能回退旧快照。隔离账号/群/
轮次/路径，排除 transient、narration、filesummary 与普通文件。失败使用
`completed_parts` 等待可见部分并标记 partial，零段失败/完成均不伪造音频。

取消/超时覆盖群配置、第一页、下一页、轮询等待及迟到成功/错误；取消后重新运行
不会受旧读取影响。组合回复测试确认完整/部分状态和正文一起传递，正文到 TTS 的
同步进度回调取消及 TTS 在途取消不再交付音频、不再次 enqueue。保留原列表接口。
这些是客户端假网络单测，不构成真实 TTS/UFS 同步、音频播放或真机验收；本项不改
Go API、页面播放、文字降级、重播、半双工及布局。

### 9.8 原页文字回复与自动播报取消验收记录

实现与边界见 §6.125 §11.9；提交标题为
`feat(features): 展示免手回复正文并控制自动播报`，哈希由任务完成记录保存。
本次实际执行：

- `packages/spb_domain`：`timeout 180 dart test test/quick_capture_reply_task_test.dart test/quick_capture_tts_task_test.dart test/quick_capture_voice_reply_test.dart` → **50 pass，0 fail，All tests passed**。
- `packages/spb_features`：`timeout 240 flutter test --no-pub test/quick_capture/hands_free_quick_chat_test.dart` → **40 pass，0 fail，All tests passed**。
- 修改的 Dart 文件分析无问题，格式检查无改动；文档引用/体积/数字、分层、静默 catch、双端接线和差异检查通过。

新组合任务测试断言完整正文先于挂起的 TTS 读取交付；群未开、合成失败、部分成功、
超时和完整成功均保留同请求正文。本地取消不调用 enqueue/cancelTurn，取消发生在正文
回调、TTS 在途或正文尚未取得时，迟到结果均不复活等待。features 覆盖自动播报关闭
仍留页、先显示正文、草稿与附件失败警告保留；等待中关再开偏好不追认播放；播放或
下载中关闭后释放资源、保留正文及音频可用性；停止等待使迟到正文/进度/音频失效。
新发送、切账号以及后台/路由覆盖/关闭后的迟到正文与音频均不绑定当前页面。

最近回复的按钮/语音重播、半双工续听和布局属于后续任务；这些假网络及假播放器测试
不替代真实 ASR/Jev/TTS/UFS、耳机来电或真机体验验证。

### 9.9 最近回复语音与按钮重播验收记录

实现和边界见 §6.125 §11.10；独立提交标题为
`feat(features): 支持语音重播最近一次回复`，哈希由任务完成记录保存。
本次在 `packages/spb_features` 实际执行：

- `timeout 240 flutter test --no-pub test/quick_capture/hands_free_playback_command_test.dart test/quick_capture/hands_free_quick_chat_test.dart test/chat/agent_media_preview_test.dart` → **52 pass，0 fail，All tests passed**。
- `timeout 180 flutter test --no-pub test/quick_capture/voice_command_test.dart test/quick_capture/overlay_voice_command_test.dart` → **29 pass，0 fail，All tests passed**。
- 6 个修改的 Dart 文件分析无问题，格式检查无改动；文档引用/体积/数字、分层、静默 catch 与差异检查通过。

永久测试覆盖两段队列从第二段回首段零位、连续重复重播、旧段下载迟到不能抢回队列、
控制器卸载/失去资格不继续播放。页面覆盖关闭自动播报后按钮和语音仍可明确重播，
宿主再唤醒保留最近音频，指令不进草稿、不调用 Jev、只 watch 一次且不重复发送。
无音频、下载不可用只提示并保留正文/草稿；普通输入页将重播短语当正文。
严格匹配测试覆盖否定、引用、疑问、条件、组合句及普通正文不执行，原命令闭集回归通过。

没有真实音频/真机证据。本项不实现播放前暂停输入或播放后条件续听，也不扩展服务端
意图、跨重启历史音频库或重新合成能力。


### 9.10 半双工与有条件续听验收记录

实现与边界见 §6.125 §11.11；独立提交标题为
`feat(features): 衔接免手回复播放与下一轮采集`，哈希由任务完成记录保存。
本次在对应包实际执行：

- platform：`timeout 240 flutter test --no-pub test/media_playback_coordinator_test.dart test/continuous_voice_capture_test.dart test/voice_activation_test.dart` → **55 pass，0 fail，All tests passed**。
- features：`timeout 240 flutter test --no-pub test/quick_capture/hands_free_voice_reply_journey_test.dart test/quick_capture/hands_free_quick_chat_test.dart test/chat/agent_media_preview_test.dart` → **75 pass，0 fail，All tests passed**。

旅程 fixture 使用实际 `VoiceActivationController`、`MediaPlaybackCoordinator` 和共享页面，
在采集开流及媒体 open 时记录重叠，验证发送→等待→两段播放→续听→语音重播→再续听。
覆盖等待/播放时的暂停、结束、后台/返回、路由覆盖、换账号和设备抢占均不恢复；旧完成
通知不影响新会话、重复完成不重复开流；自动播报关闭仍阅读并续听，明确重播同规则。
关麦失败不投递；下载、播放器停止/播放和恢复设备失败保留可执行恢复入口，不循环开麦。
平台测试验证中间片段释放不自动采集、最终许可只消费一次，普通媒体与手动录音仍撤权。
用户暂停/结束后仍可明确按钮重播，但播完保持关麦。
既有再唤醒先到转写、正文、事务及普通媒体回归通过。

补充双端装配回归：在 mobile、desktop 分别执行
`timeout 240 flutter test --no-pub test/continuous_voice_wiring_test.dart`，分别 **2 pass**、
**3 pass**，均无失败。10 个修改的 Dart 文件分析 **No issues found**，格式无改动；
文档引用/体积/数字、接线一致性、分层、静默 catch、测试辅助同步及差异检查通过。

这些是客户端假设备/假网络证据，没有真实音频、真机、来电/耳机、回声消除或功耗验收。
布局及最终双端完整回归仍由后续任务处理，本项没有构建、部署或发布。

### 9.11 小屏与实际交互状态验收记录

实现见 §6.125 §11.12；独立提交标题为 `fix(features): 适配免手页小屏与实际交互状态`。
在 `packages/spb_features` 实际执行：

- `timeout 240 flutter test --no-pub test/quick_capture/hands_free_layout_test.dart test/quick_capture/hands_free_quick_chat_test.dart` → **52 pass，0 fail，All tests passed**。
- `timeout 240 flutter test --no-pub test/quick_capture/overlay_quick_capture_page_test.dart` → **27 pass，0 fail，All tests passed**；指定文件存在，包含普通输入全屏/贴合布局、按钮贴底与返回确认。

新增 8 个布局行为测试，无 golden。360×640、640×360、键盘 viewInsets（280 / 120）、
2–3 倍字体、长草稿与长正文/两段 TTS 均检查 `tester.takeException()` 为空；按实际
可见区域点击编辑并确认聚焦，按钮尺寸至少 48dp、滚动后可命中并执行关闭确认、发送、
重播、暂停、结束及失败后恢复。覆盖最终段播放完成后续听和用户结束后重播完成保持
关麦；停止本地等待后迟到回复不复活、不重新发送，贴合高度宿主也无无界 flex。

上述为假网络/假音源/假播放器的客户端行为证据；没有真实 ASR/Jev/TTS、真机输入法、
旋转/缩放、来电/耳机及功耗证据。最终双端完整回归与调试构建结果见 §9.12。

### 9.12 双端旅程回归与交付记录

本轮任务 `tmxdlh099a`；独立提交标题为 `test(features): 验证免手回复与重播完整流程`。
最终提交自身的哈希由提交后 `git log -10 --format='%h %s'` 的任务回执记录，避免自引。
十项客户端任务按以下顺序独立提交：

| 任务 | 实际提交 | 交付结果 |
|---|---|---|
| `tmxdlh0991` | `1a050f9` | 缺陷、方案与验收范围 |
| `tmxdlh0992` | `2a84b8f` | 过期语音动作及确认失效 |
| `tmxdlh0993` | `e0f1fea` | 真实前台、页面资格与资源 |
| `tmxdlh0994` | `3567f63` | 再唤醒、恢复及原事务重试 |
| `tmxdlh0995` | `9de528b` | TTS 分页、生命周期与完整性 |
| `tmxdlh0996` | `70806c5` | 原页正文与播报取消控制 |
| `tmxdlh0997` | `62c2548` | 最近回复语音及按钮重播 |
| `tmxdlh0998` | `270902b` | 半双工、有条件续听 |
| `tmxdlh0999` | `a45e5f9` | 小屏布局及实际交互状态 |
| `tmxdlh099a` | 本节所在提交（以上述标题定位） | 双端旅程、浮条遮挡修复、调试构建与记录 |

双端各新增 4 个真实装配旅程，通过各自 `test/continuous_voice_wiring_test.dart` 注册。
保留生产 App、路由、控制器、偏好、提交事务、回复收集、UFS 缓存与媒体仲裁；替换网络、
音源和播放器。从 `onWake()` 开始，直接注入转写状态，再通过真实决策/改写接线与页面
消费，验证“周三开会 → 改成周四 → 明确点发送 → 同请求正文/两段 TTS → 结束续听 →
说重播最近回复”。假音频文件含不同分段标记，断言重播从首段开始，不增加 enqueue、
Jev 或回复查询。未知受理重试验证原键、原正文及附件列表，旧续听意愿不会被重试复活，
须明确点“开始听”。后台回来不自动开麦，换账号撤销旧资源及偏好，关闭页后迟到的
网络/播放结果不产生新发送、播放或采集；所有播放器和音源最终释放。

真实装配另发现全局麦克风浮条遮挡免手页“关闭”；双端按路由隐藏该页上的全局浮条，
保留页面自身的状态与停止入口，其余页面继续显示浮条。旅程使用命中测试及实际点击
关闭，避免被全局停止按钮截获。页面/领域、平台 PCM 及既有双端接线套件共同覆盖取消、
严格发送、迟到确认、改写、附件、受理未知和资源抢占，未修改 Go API、七类意图或 SSE 契约。

本轮实际命令与结果如下。每条命令均由对应的 `timeout` 包裹，在表中目录运行，
日志保存在本机 `/tmp/spbf-099a-{features,domain,platform,mobile,desktop,analyze,guards,build}.log`。
这些是相关套件回归，不是全部仓库测试。

| 目录 | 命令（timeout 秒数） | 实际结果 |
|---|---|---|
| `packages/spb_features` | `flutter test --no-pub test/quick_capture test/settings test/chat/agent_media_preview_test.dart`（600） | **435 pass，0 fail** |
| `packages/spb_domain` | `dart test test/quick_capture_reply_task_test.dart test/quick_capture_tts_task_test.dart test/quick_capture_voice_reply_test.dart test/voice_send_policy_test.dart test/voice_submission_attempt_test.dart`（300） | **80 pass，0 fail** |
| `packages/spb_platform` | `flutter test --no-pub test`（600） | **410 pass，0 fail** |
| `apps/spb_mobile` | `flutter test --no-pub test/voice_activation_test.dart test/voice_activation_wiring_test.dart test/voice_submission_wiring_test.dart test/continuous_voice_wiring_test.dart test/production_overrides_test.dart test/router_settings_test.dart`（360） | **51 pass，0 fail** |
| `apps/spb_desktop` | `flutter test --no-pub test/desktop_integration_test.dart test/voice_activation_wiring_test.dart test/continuous_voice_wiring_test.dart test/production_overrides_test.dart test/router_settings_test.dart`（360） | **95 pass，0 fail** |
| 仓库根 | `dart analyze .`（300 上限，实测完成于 30 秒内） | **No issues found!** |
| 仓库根 | `bash -c 'set -e; for f in tools/check_*.sh; do bash "$f"; done'`（600） | **27 个脚本全部通过**，含 selftest |
| 仓库根 | `git diff --check`、暂存后的 `git diff --cached --check`（60） | 无差异格式错误；构建产物未入暂存 |
| `apps/spb_mobile` | `flutter build apk --debug --target-platform android-arm64 --no-pub`（900） | **退出码 0**，assembleDebug 30.5 秒 |

Android APK 位于 `apps/spb_mobile/build/app/outputs/flutter-apk/app-debug.apk`，
实际大小 **242480420 bytes**，SHA-256 为
`79d9b1ffa59a969f8898ee34eddae5f084daf44105e25ef0dcf805c173c02a4d`。
首次构建被执行器 2 GiB 内存限制终止；确认无遗留构建进程后，使用执行器支持的
`# pi:no-sandbox` 重跑成功。KGP 迁移警告仍存在但不阻断本次构建；不改依赖或锁文件。
此前探测失败与历史构建不计入通过数字，最终日志均显示各套件 `All tests passed!`。

真机与真实线路验收尚未执行，按以下步骤另行记录设备、系统、构建、观察结果和延迟：

1. 在 Android 真机及目标桌面，核对默认严格发送、免手唤醒落点和自动播报均关闭。
   显式授权麦克风并开启所需偏好；使用真实唤醒词、中文 ASR/Jev/改写线路重复上述旅程。
   明确发送先用可见按钮，再单独开启严格确认验证整句语音；否定、引用、疑问和手改后
   迟到确认不得发送，声纹未知不得显示已匹配。
2. 使用已开启群 TTS 的长回复，检查正文先显示、片段顺序完整、末段结束才续听、重播从
   首段开始；关闭自动播报后仍可读正文，重开只影响下一轮。群未开启、下载失败、部分
   合成或等待超时分别核对状态；播放时说话不应回采为草稿或命令。
3. 分别在 ASR、改写、发送和回复等待期间断网，验证保稿及原键原载荷重试；停止等待
   不撤回消息。先关闭、切后台/锁屏或切账号，再恢复网络，旧结果不得出声或取得发送
   资格；恢复前台后须明确开启采集。
4. 检查竖屏/横屏、系统输入法、大字体和桌面缩放；关闭、发送、停止等待、重播及恢复
   均可达，关闭时草稿/待处理语音确认可取消。播放中切耳机、来电及其他媒体/录音抢占，
   核实释放设备且不擅自续听；页面活跃与退出后分别观察亮屏、OEM 策略和功耗。

真实音频、回声、耳机/来电、系统输入法、OEM 和功耗不能由上述假设备测试或 debug APK
证明。已交付的是**群回复 TTS 播放、最近回复重播和条件续听**；短状态合成播报、草稿回读
尚未实现，持久 `input_session`/输入动作/SSE 动作/Agent 草稿工具仍是提案。
无后台采播、全双工或播放中语音打断能力声明。未部署、未发布、未 push；APK 保持在 Git 外。

### 9.13 TTS 分段无缝播放（原生播放列表）验收记录

接缝根因：分段之间执行 `stop()` → 下载 → `open()` 下一段，每次都要重新初始化解码器，
再叠加取文件延迟，听感就是「说完一句、停半拍、再起一句」。此项只改客户端播放方式，
不改 Go API、分段数量、服务端合成与缓存策略。

实现：`MediaPlayback` 增加 `supportsPlaylist/openPlaylist/appendToPlaylist/playlistIndex/jump`，
`MediaKitPlayback` 用 `Player.open(Playlist([...]))` + `Player.add(Media(...))`（mpv
`loadfile append`）；`AgentMediaPreview` 在 TTS 分段队列上改为单一列表播放——首段打开列表，
后续段下载完成即追加，段间由解码器直接接续（mpv 默认 `gapless-audio=weak`，同编码同采样率
的 mpv3 分段满足条件）。段序号跟随原生 `playlist-index`，「第 n / m 段」、缓存回收窗口与
上一段/下一段按钮改为列表内 `jump`；晚到分段仍走追加，追加发生在列表播完之后才跳到新段。
普通单段音频与视频保持原有单文件打开。

「只播了第一段」的现场判据（后续补充）：原生列表模式下段号标签会追加
「· 已加载 n」，落后于总段数即表示后续分段还没下载/追加成功；
`MediaPlaybackTrace`（进程级静态，与 `TimelineProbe` 同一取舍——导出时播放页已卸载）
记录最近 12 次跃迁的 `queue` / `appended` / `index` / `playlist` / `outcome`，
**不含路径、文件名或原生错误正文**，由 `exportDiagnosticsReport` 渲染成
`## 媒体播放` 小节放在日志之前。移动端没有导出入口（`saveDiagnostics` 走 Noop），
故现场只能看标签与错误文案。

本次在仓库根实际执行：

- `(cd packages/spb_features && flutter test)` → **2017 pass**；
  `(cd packages/spb_platform && flutter test)` → **410 pass**；
  `(cd apps/spb_desktop && flutter test)` → **311 pass**；
  `(cd apps/spb_mobile && flutter test)` → **281 pass**。
- `dart analyze .` → **No issues found!**；`tools/check_*.sh` 全部通过；`dart format` 无改动。
- 新增回归 `packages/spb_features/test/chat/agent_media_playlist_test.dart`：断言首段只
  `openPlaylist` 一次、后续段走 `appendToPlaylist`、段间无 `stop/open`、段序号跟随列表、
  播完只结束一次、列表内跳段不重新下载。

未验证：真实设备上 mpv 的实际接缝听感、不同编码（wav/不同采样率）下 gapless 是否退化为
普通切换、以及追加失败时的逐段退回路径。mp3 编码器 padding（每段约 20–30 ms）仍存在，
本项只消除 stop/open 与取文件造成的可感知停顿。
