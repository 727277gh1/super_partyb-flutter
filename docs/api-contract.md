# 与 Go API 的契约

### 上一发行版 SSE 回归

候选工作树对上一已发布客户端 v0.1.1（公开镜像提交 `d972c8b79428788270daabacf49a928229429e37`）运行 `timeout -k 15s 1200s python3 scripts/foundation/check.py sse`（协作根目录）。由新端真实 stream handler 输出游标后的 message/done 帧，把这些字节送入旧版 SseClient 和 ChatEvent；不以当前客户端替代发行版，不构建或发布安装包。

后端回退对照为 `7232cad8b72f3d9779e2c22cc2df949b58021d7b`（代码基线，不代表线上运行版本）。在同一临时 SQLite 上分别运行旧、新、旧版入队与查询逻辑，重放同一 request_id 只保留原 queued turn。若 schema 或迁移不一致，门禁阻断；必须另行验证迁移或恢复后再放行。

> 本文件由 `AGENTS.md` 拆出（内容等价，仅按主题重排）。认证模型、路由前缀、响应格式、SSE 事件契约、无归属入口、落点存储、分页、
超时兜底、双栈端点选择。**这是客户端与 `super_partyb/apps/go-api` 之间唯一
的书面契约**——改任何一处都要先确认服务端侧的真源。

> 编号（`§6.x` / `§5.x` / `[§7](design-decisions/build-and-release.md)` …）**全局稳定**，跨文件引用已改成相对链接；完整索引见 [`设计决策索引`](design-decisions/README.md)。

---

## 5. 与 Go API 的契约（**最重要**）

### 普通对话附件

真源：`internal/server/workspace_sync.go::ufsUpload`、`chat_stream.go::sendMessage`
与 `chat_file_context.go::prepareFileContext`。

1. `POST /chat/groups/:group_id/workspace-sync/ufs-upload`，multipart 字段为
   `file`、`relative_path`。客户端为每条消息分配独立的 `uploads/{request_id}/`
   目录，避免覆盖同名文件；从响应的 `file.id` 取 UFS 标识，并核对 `group_id`。
2. `POST /users/:user_id/chat/messages` 携带当前 `group_id`、`routing.mode=manual`、
   `file_context:[{"file_id":"..."}]` 和稳定的 `request_id`，沿用当前选择的 Agent。
   一次最多 10 个文件；只有附件时客户端补充 `input="请查看附件。"`，因为服务端
   仍要求非空 input。文件大小、格式及文本索引限制由服务端判定，错误原样反馈。
3. 上传或提交失败保留草稿；未修改草稿的重试复用已上传文件和 request_id。
   当前离线队列仅存文字，因此附件失败不进入该队列，避免重发时静默丢附件。

`user_message.payload.attachments` 按服务端 `user_message_attachments.go` 读取
`name/ufs_file_id/mime_type/size_bytes/note`，用户气泡保留附件并复用 UFS 预览。
仅附件、没有文字的历史消息同样显示；不读取服务器内部的 path/text 字段。

全局快速对话仍走 `/me/quick-capture/attachments` → `/me/quick-capture/enqueue`，
不携带 group_id。免手页开启自动播报时随提交发送 `enable_group_tts: true`，PartyB 在受理到实际目标群时持久开启该群语音回复。省略或传 false 均保留群设置，重试沿用原请求值。Android 外部分享要求全部附件上传成功才投递，失败保留临时页。

### 连续语音决策（V2，仅登录态）

真源：`super_partyb/apps/go-api/internal/server/voice_decision.go` 与
`internal/voice/decision.go`；候选契约文档见该仓 `apps/go-api/docs/voice-contract-proposal.md`。

`POST /api/voice/decisions`，裸 JSON，无 SSE；只产出意图候选，**不**建 turn、
不 enqueue、不发送。身份只来自登录态，API Key 一律 403；正文里的 `user_id`
被忽略。请求必要字段：`session_id`、`utterance_id`、`base_revision`、`draft_text`、
`latest_text`、`allowed_intents`（七类闭集、去重）；可选 `clarification` 携带
`candidate_id/source_utterance_id/base_revision/allowed_replies`。

免手页传 `resolve_action: true` 请求最终动作，`allowed_intents` 排除 `unknown`。
Jev 明确识别单一控制指令时直接返回；听写、低分差、否定、复合或未知意图交由
`voice_edit` 线路的无工具 LLM 判定，并把 Jev 的候选分布与否定/复合/澄清证据
一并传入。最终 `action` 取允许动作或 `clarify`；`send` 沿用客户端发送确认。
`action=edit` 时同一次 LLM 调用必须返回完整 `edit` 对象（字段同草稿改写响应：
关联字段 + `result_text`/`changes`/`warnings`/`model_version`/`policy_version`），
客户端直接整段替换草稿，不再请求 `/api/voice/draft-edits`；缺少 `result_text` 或
超限按 502 `invalid_output` 拒绝。LLM 对语气词、ASR 噪声、残句、重复片段、复合/
否定/引用或无法安全改写的修改要求必须返回 `clarify`，不得返回 `append`。
Jev 最多 5 秒，进入 LLM 后另有 15 秒。
旧请求只接收候选；新版客户端遇到旧服务端省略 `action` 时仍按候选处理，
遇到 `action=edit` 但无 `edit` 时仍走 `/api/voice/draft-edits`。

P2a 页面可见动作快照：请求可带可选 `ui`（仅 `resolve_action: true`），形状为
`{"revision":"ui_…","actions":["reply.play_segment","attachment.remove",…],"entities":{"audio|history|attachment":[{"id":"attachment:1","ordinal":2,"label":"报价.xlsx","enabled":true}]}}`。
客户端只发送当前可见且可用的动作/实体：动作 wire ID 为稳定闭集（如 `reply.play_segment`、
`history.select`、`attachment.remove`、`reply.replay`），实体每类最多 8 个、label 清除
换行并截断至 80 scalar，不发送控件树、文件路径、正文或历史全文。带 `ui` 时服务端
即使 Jev 高分也必须调用一次 `voice_edit` 动作解析（页面口令可能被 Jev 判成
`edit/undo`），响应新增 `action=ui_action` + `ui_action: {action,target_id?,target_type?}`
（目标类型由服务端按动作推导；缺目标、未知/禁用实体、无参动作多给目标或请求无 `ui`
均为 502 `invalid_output`）。客户端执行前按当前新鲜快照的稳定实体 id 再次复核，
过期只提示重新说，不按旧序号误删/误播；服务端不执行页面动作、不记录 label。
本地解析命中的简单口令仍不请求决策。P2b 多候选澄清：服务端可返回
`action=clarify` + `ui_clarification: {action,target_type,candidate_ids}`（`action` 为
需要目标的动作，`target_type` 由服务端推导，`candidate_ids` 为 2–8 个快照中 enabled
实体的 ID）；客户端按新鲜快照按 ID 复核后进入待选（下一句按序号/名称补全），候选
不足或已变化时提示重说。服务端对越界/禁用/重复候选、无 `ui`、非 clarify 夹带等按
502 `invalid_output` 拒绝，且不执行动作。危险动作（如附件移除）由远端推断选中后，
客户端还要求下一句明确说“确认”才执行，“取消”或其它话语放弃待确认；本地显式口令
“移除第二个附件”仍直接执行。灰度顺序为先部署 Go 再发 Flutter（旧服务端会忽略 `ui`，
可能把页面口令退化成草稿改写）；服务端 `/api/metrics` 暴露 `partyb_voice_ui_action_total`、
`partyb_voice_ui_clarification_total`、`partyb_voice_ui_rejected_total` 有界计数器。

响应回传三个关联字段，并含 `decision_id`、完整七类 `candidates`、`margin`、
`concentration`、`negated_or_conditional`、`compound_or_ambiguous`、
`requires_clarification`、`model_version`、`policy_version`。`send` 只是候选，
没有 `send_allowed`；未知辅助枚举映射 `unknown` 并强制澄清。

响应可选 `decision_source`（缺省 `jev`；Jev 失败降级为 `llm_fallback`）与
`fallback_reason`（`jev_timeout`/`jev_upstream`/`jev_invalid_output`）。仅当
`resolve_action: true` 且 Jev timeout/upstream/invalid_output 时进入 LLM 降级：
`candidates` 为空数组、`margin`/`concentration` 为 0、两个辅助证据为 `unknown`，
不得伪造 Jev 分布；降级 LLM 失败时保留原错误类别（如 504 `timeout`）。
客户端 `VoiceDecisionResponse` 在 `llm_fallback` 时允许 Jev 字段缺省，但要求带
`action` 且拒绝非空 `candidates`；旧服务端缺省 `decision_source` 仍按 Jev 严格校验。

三阶段语音判定（服务端已实现，真源见 `super_partyb/apps/go-api/internal/voice/`）：

- 阶段 1 程序规则：响应新增可选 `text_issues[]`（闭集 `empty/fragment/repetition/abnormal_chars`），
  只描述确定性检查结果，不含原文。
- 阶段 2 Jev 分组 Choice：带 `ui` 时服务端把 `ui.actions` 按分组生成 `ui_domain` +
  `ui_action.<group>` Choice，与原有问题在同一次 Ask 并行评估；响应新增可选 `ui_judgment`
  （`matched/domain/action/domain_score/action_score/margin`）。命中无需目标且无风险证据的
  动作时直接返回 `ui_action`（不再调 LLM）；需要目标的动作仍交给 LLM 解析实体。
  请求开启 `allow_question` 时同一次 Ask 额外判断 `utterance_kind` 与 `text_quality`，
  响应带可选 `question_judgment`；仅当判断为 `question`、kind/quality 分数与 margin
  达标、质量不是 `needs_cleanup`、无确定性 `text_issues`、草稿为空且无否定/条件/复合
  风险证据时，直接返回 `action=question` + `auto_submit=true`（原始口述，不改写），
  不调用 LLM；否则继续阶段 3。普通听写不增加这两个 Jev 辅助问题。
- 阶段 3 LLM 兜底：请求新增可选 `allow_question: true`（必须同时 `resolve_action: true`，
  旧客户端不传时行为不变）。开启后 LLM 可返回 `action=question`，响应带
  `question: {text,changes,warnings,auto_submit,model_version,policy_version}`；
  `text` 是结合草稿与 `text_issues` 整合后的正确问题，`auto_submit=true` 表示改动不大、
  客户端可直接提交对话并回显（无需二次请求发送），`false` 表示回显为草稿并提示。
  服务端仍不建 turn、不 enqueue、不发送。Jev 自身 timeout/upstream/invalid_output 且
  `resolve_action=true` 时，LLM 使用不含 Jev 证据的保守降级提示词，响应标记
  `decision_source=llm_fallback` 与固定 `fallback_reason`，不伪造 Jev 字段；
  降级 LLM 失败时保留原 Jev 错误类别（如 504 `timeout`）。
- 客户端同步（已实现）：`VoiceDecisionAction` 已新增 `question`；`spb_models`/`spb_api`
  解析并校验 `decision_source`/`fallback_reason`/`text_issues`/`ui_judgment`/
  `question_judgment`/`question`，`llm_fallback` 允许 Jev 字段缺省但必须带 `action` 且
  `candidates` 为空，`allow_question` 只能与 `resolve_action` 同时开启，
  `ui_judgment.matched=true` 时动作必须仍在请求 `ui.actions` 快照内，未开启
  `allow_question` 却收到 `question` 按 502 `invalid_output` 处理。免手助手页随请求发送
  `allow_question: true`（普通听写/悬浮窗不发送）；收到 `question` 时领域层按 `question.text`
  整段替换草稿并保留撤销与 changes/warnings，页面同步回显；`auto_submit=true` 直接走既有
  提交事务并回显（不要求再说发送口令），`auto_submit=false` 保留草稿并提示警告。旧客户端
  不传 `allow_question` 时不会收到 `question`，其余字段可忽略。

错误体固定为 `{"code": "..."}`：400 `invalid_request`、401 `not_authenticated`、
403 `forbidden`、413 `too_large`、429 `rate_limited`/`busy`（send 档限流 +
每用户 1 个在途）、503 `not_configured`（Jev 未配置或 `TYPESAFE_DISABLED`）、
504 `timeout`（5 秒预算）、499 `canceled`、502 `upstream`/`invalid_output`。
不得回显 provider 原始错误。客户端实现 `packages/spb_api/lib/src/voice_api.dart`
（固定错误映射与关联字段校验）与 `packages/spb_features` 的连续输入页；领域候选/
发送资格在 `packages/spb_domain/lib/src/voice_decision.dart`。

**客户端候选处理（未返回最终动作时）**：页面不再逐句展示可点选的意图候选。
下一句转写先暂存在 `ContinuousVoiceSession`，只有明确动作才写草稿：

- 明确 `append/edit/undo` → 按各自边界执行/拒绝；`edit` 优先用决策响应内联的
  `edit` 结果整段替换，缺失时才走 `/api/voice/draft-edits`；指令只作为改写输入，
  永不进入正文；
- 纯语气词/标点（如「嗯」「呃。」）在客户端直接丢弃，不请求决策也不进草稿；
  与草稿最后一行完全相同的追加不重复写入（提示「与上一句重复，未重复追加」）；
- 页面本地可见动作（暂停/结束听写、重播或按序号播放回复语音、回看历史、撤销改写/
  语音追加、移除附件等）在请求决策前由客户端解析；只匹配当前可见且可用的动作，
  疑问/否定/引用/复合句不执行，参数有多个候选时下一句按序号或名称补全；执行后
  不请求决策、口令不进入草稿。复杂指代走上述决策链路，请求携带 `ui` 快照，
  服务端返回 `ui_action` 后客户端按新鲜快照复核并复用同一页面动作执行；
- `unknown`、`requires_clarification`、否定/条件、复合歧义 → 保持原稿，提示「没听懂
  这句，请重新说一次」并恢复听写；重说成功后只应用一次；
- 「跳过这句」是客户端闭集控制（问题存在时才生效），不请求决策，也不构成发送授权；
- `send` 仍需闭集确认短语 + 领域资格（会话/正文版本/恢复轮次绑定的**一次性**授权），
  确认句不进入正文。
  服务端响应仍只有 `requires_clarification` 布尔值，没有自由文本追问字段，客户端因此
  只提示**完整重述**，不伪造具体问题；如需追问文案须先改 Go API 与本契约。

### 语音草稿改写（V2，仅登录态）

`POST /api/voice/draft-edits`，裸 JSON，无 SSE；只返回改写后的草稿文本与差异，
**不**建 turn、不 enqueue、不发送。请求字段：`session_id`、`utterance_id`、
`base_revision`、`original_text`（≤16000 scalar）、`instruction`（≤2000 scalar）。
响应回传三个关联字段，并含 `result_text`、`changes[{from,to}]`、`warnings[]`、
`model_version`、`policy_version`。

服务端复用 `llmconfig` 的 `voice_edit` 阶段快照（runtime catalog 自动生成，
支持热更新）；无工具、无聊天 turn。`result_text` 是**唯一权威**的改写后完整草稿，
客户端按 `original_text`/`base_revision` 校验后整段替换；`changes` 只是模型自报的
辅助展示，客户端会校验其与前后文本是否一致，不一致或为空时由前后文本现算差异；
结果与原文相同视为未改动，不产生可撤销项。`finish_reason` 非空且非 `stop`、拒答、
工具调用、空结果或超限一律 502 `invalid_output`；上游错误只回固定类别。
错误码与决策端点一致，预算为 15 秒（504 `timeout`），取消 499 `canceled`。
客户端 `packages/spb_api/lib/src/voice_api.dart` 的 `VoiceDraftEditApi`；
领域改写/撤销/重录目标在 `packages/spb_domain/lib/src/voice_draft_edit.dart`。

### 连续语音客户端默认与回退

- 连续听写入口默认关闭，结束/离页/提交后停止会话并释放麦克风；后台、锁屏、登出、
  切账号、手动录音或媒体抢占使旧转写与候选失效。桌面另按悬浮页可见性与应用焦点
  处理，不把移动端前台限制照搬。
- 发送偏好按账号保存：`off`（默认）/ `strictConfirmation` /
  `naturalLanguageShadow`，并含声纹过滤开关。保存模式只代表偏好，不恢复已授权
  发送；切账号读取各自默认值。`strictConfirmation` 只在用户显式说闭集确认短语时
  经过领域资格后自动提交；自然语言发送只有 shadow，永不执行。免手页先在设备上匹配整句「发送」「确认」「确认发送」。回退 ASR 后也在客户端消费严格确认短语，跳过意图接口；手动发送模式保留原草稿。
- 声纹过滤未接真实模型：证据 `unknown/notRequested/mismatched` 一律拒绝自动发送，
  不能伪造匹配。Jev 未配置（`TYPESAFE_DISABLED`/空凭证）返回 503
  `not_configured`；`voice_edit` 未绑定返回 503。客户端保留草稿与待解决候选，
  显示固定错误类别，不回显 provider 正文。
- 请求可以真正中止：客户端用 `CancelSignal` 桥到 Dio `CancelToken`，停止连续听写、
  切后台、设备抢占、离页、切账号、手改草稿都会取消在途转写/决策/改写；迟到响应由
  会话 `epoch` 与草稿版本校验丢弃。预算都是显式参数而非默认长超时：转写
  `SpeechApi.transcriptionBudget`（60 秒上限，**不是**延迟承诺）、决策默认 5 秒、
  免手两阶段决策 25 秒（Jev 5 秒 + LLM fallback 15 秒 + 网络余量）、改写 15 秒。
  调用方取消与预算超时是两种不同错误（`请求已取消` / 固定预算提示），都不诱导用户
  反复重说；503 `not_configured`、鉴权类失败同样不提示重说。
- 回退到现有“听写回填 + 手动发送”只需关闭连续听写/发送模式；已发出的 enqueue
  按 `SubmissionAttempt` 原事务处理，受理未知不得换键或清空新草稿。

无头验证覆盖 SPBF 各包与两端测试、`dart analyze .`、仓库守卫及本地 Linux debug/
Android debug 构建（2026-12 重输闭环交付时实测，数字见
[语音实施计划](voice-interaction-implementation-plan.md)）；这些结果不证明真实音频意图
准确率、ASR 漏否定词、声纹精度或真机前后台/锁屏/音频中断行为。发布前仍需真实
Jev/改写线路和真机音频验收。

桌面“生成并填入”仍复用 enqueue，额外传已有可选字段 `client_request_id`（客户端 UUID）。
当前服务端将它映射为 MQ 消息 ID `{user_id}:{client_request_id}`，Worker 创建轮次时
使用 `request_id=mq-{user_id}:{client_request_id}`。客户端通过 `user_message.payload.request_id`
核对归属；SSE 漏帧时用 `GET /me/turns` 列表项内联的 `request_id` 直接认领（命中那轮才取
`GET /chat/turns/:id` 详情；旧服务端列表项无该字段时才回退逐个取详情比对，见 §5.7.3）。
受理响应本身不含 turn_id，字段缺失时不能按正文或最近回复回退匹配。详见 [桌面生成并填入](desktop-generate-and-fill.md)。

### 可视化交付偏好

`GET/PUT /me/preferences` 新增 `spec_json: bool`（自动可视化引导，缺省关）和
只读的 `spec_json_available: bool`（运维急停状态，缺失兼容为可用）。PUT 只发改动项，
`false` 是显式关闭，省略则保留原值。GET 与 PUT 都返回权威值；急停不清空个人选择。
保存后下一轮生效，所有会话共用。Go API 在有群工作区的 pigo 执行链注入 `spec_json`
reminder，Agent 按任务需要生成 `.spec.json`；Flutter 复用现有只读文件预览。

### 持久化可视化 Artifact

服务端发布开关 `VISUALIZATION_PUBLISH_ENABLED` 默认关闭。`spb_models` 已识别
`visualization.published` 并提供手写 DTO；`ChatApi`、`VisualizationItem`、独立恢复消费者与桌面/移动报告卡片均已接入。历史文件预览继续按原路径工作。

客户端使用登录身份，路由前缀为 `/chat/groups/:group_id`，不使用 Agent API Key：

| GET 路径（接在上述前缀后） | 结果 |
|---|---|
| `/visualizations?artifact_key=...&cursor=...&limit=20` | `{items,next_cursor}`，固定 created_at/id 倒序摘要，key 精确匹配，limit 1–100 |
| `/visualizations/:artifact_id` | 最新版本 DTO，仅用于列表/详情刷新 |
| `/visualizations/:artifact_id/revisions/:revision` | 不可变版本的内容 DTO，历史事件必须读取此接口 |
| `/visualization-events?after_global_seq=0&limit=100` | 独立恢复页，limit 1–200 |

跨用户或跨 group 返回 404；版本读取先鉴权再处理 `If-None-Match`，ETag 绑定
content_hash、artifact_id 和 revision，相同内容的新版本也有不同 ETag。
缓存为 `private, no-cache`，客户端缓存键至少包含用户、group、Artifact 和 revision。

SSE envelope 沿用 camelCase（`eventId/groupId/turnId/eventType/globalSeq`），payload
统一为 snake_case：

```json
{"event_version":1,"artifact_id":"viz_...","artifact_key":"sales","revision":2,"profile":"partyb.readonly","schema_version":1,"title":"销售趋势","summary":"金额单位为元"}
```

事件不带 Spec；完整 revision DTO 带以上内容字段（不含 event_version）、group_id、
turn_id、event_id、content_hash、created_at、status、spec，以及可选 data_as_of/sources。
未知 event_version/profile/schema_version 保留摘要并提示不支持，不按 v1 解析。

恢复页 `{items,through_global_seq,next_after_global_seq,has_more}` 中的 items 使用
snake_case envelope（event_id/group_id/turn_id/event_type/seq/global_seq/source/created_at/payload），
不带 user_id；当前登录身份就是读取边界。事件 `source` 取值包括 `user/agent/system/schedule/twin`；
`twin` 表示由孪生（系统代表用户）生成的输入，客户端应区别于真人 `user` 展示，不能当作“最近用户输入”。
`GET /me/turns` 的 `derived_source` 同样支持 `twin`；默认列表与搜索排除孪生轮次，仅在显式传
`source=twin` 时返回。首次请求固定高水位 through_global_seq，
后续页原样携带该参数，after_global_seq 使用上一页的 next_after_global_seq。
客户端只有在成功保存本页事件后才能推进恢复游标；完成后新一轮省略 through 参数。
即使 items 为空也使用服务端返回的水位。409 `cursor_reset_required` 表示水位超出
当前服务端范围，需要从 0 重建缓存；400 `invalid_cursor` 表示参数无效。

Outbox 至少一次投递，SSE、回放和恢复页可能重复或乱序到达；按 eventId 去重、
globalSeq 排序，不能用普通 SSE 游标代替独立恢复水位。服务端目前为单进程 Broker，
多实例实时广播需增加共享总线；持久化恢复接口提供最终补齐。

独立事件集合不受普通 2000 条消息缓冲裁剪影响。水位只在当前 user/group 的内存中保存，
冷启动从零重建；切组/销毁会停止旧恢复实例。回前台、SSE 建连/重连及前台每 30 秒触发对账。
409 清理独立事件集合再重建。报告展开后才读取固定 revision，响应须匹配 group、Artifact、revision、
profile、schema_version 与 published 状态；失败保留摘要并允许重试。未知版本不请求正文。
共享样例副本位于 `packages/spb_features/test/fixtures/readonly-v1.json`，真源为 Go API Readonly v1。
本机 widget 测试不能代替移动真机、桌面窗口和线上断网验收。

### 归档结项站点

`archive_snapshot.site.environment` 明确返回 `staging` 或 `production`；旧服务端或缓存缺失时按未知处理，不根据 URL 推断公开权限。公开入口仅在 ready + staging 时出现，执行前必须确认对话摘要可公开。

`access_url` 由 PartyB 使用对外基址构造：staging 走 `/_staging/ufs_sites/{slug}/`，production 走 `/ufs_sites/{slug}/`。相对路径按 UFS origin 补全；与已配置 UFS 不同源的内网地址及非 HTTP 链接拒绝打开。系统浏览器需要独立的网关登录会话。

归档版本使用独立站点，v1 保留历史 slug，后续为 `g-{group_id}-v{version}`。重新部署返回 202/pending，由 Worker 从既有 manifest 重建；正文和历史版本保持不变。

### 5.1 认证模型

**客户端不解析 JWT、不申请 API Key。**

```
Flutter 客户端 ──(会话凭证 Cookie/OIDC token)──► api-gateway
                                                    │ OIDC 认证
                                                    ▼
                                            注入 X-User-ID
                                                    │
                                                    ▼
                                            Go API (AUTH_MODE=header)
```

- 网关前缀：`/pbw`（webapp）、`/pba`（PartyB API）、`/ufs`（文件服务）
- 客户端 `baseUrl` 只到服务根（如 `https://api.example.com/pba`），具体路径由各 API 方法拼接
- **`X-User-ID` 是网关注入的结果，客户端侧的值只用于拼 URL 路径**（`/users/:user_id/chat/*`），不得当作身份真源
- 开发态直连 Go API 时用 `AuthInterceptor.userHeaderOverride` 手工指定（`AUTH_MODE=header`）；**生产必须为 null**
- **Bearer 必须是 IdP 的 `id_token`（RS256 JWT），不能是 `access_token`**：后者是
  fosite 的不透明串（`ory_at_…`），网关的 JWT / OIDC 两个认证器都要求 compact JWS
  三段式，会直接 401。取值规则只有一处：`OidcTokens.bearerToken`
  （`idToken ?? accessToken`），落盘统一走 `StoredTokens.fromOidcTokens`。
  这是 2026-10 的真实缺陷，详见 [§6.37](design-decisions/auth.md)

配置方式（编译期注入，无运行时文件依赖）：

```bash
flutter build linux --release \
  --dart-define=SPB_API_BASE_URL=https://api.example.com/pba \
  --dart-define=SPB_UFS_BASE_URL=https://api.example.com/ufs \
  --dart-define=SPB_PREFERRED_HOSTS=api-v6.example.com=api.example.com \
  --dart-define=SPB_ENV=prod
```

见 `packages/spb_core/lib/src/env.dart`。

#### 5.1.1 双栈端点选择（IPv6 源站优先，启动探测 + 运行中降级/升级）

`SPB_API_BASE_URL` / `SPB_UFS_BASE_URL` 是**编译期默认值**，它们必须
「一定可达」（通常是双栈 CDN 域名）。若另有一个**仅 IPv6** 的源站域名，
用 `SPB_PREFERRED_HOSTS` 声明别名表，客户端**启动时探测一次**：

```
SPB_PREFERRED_HOSTS="api.example.com=api-v6.example.com"
```

| 项 | 行为 |
|---|---|
| 格式 | `编译期域名=首选域名`，多对用 `;` 或 `,` 分隔；也接受 JSON 对象（`{"a":"b"}`） |
| 留空（默认） | **完全不探测**，`SpbEndpoints.current` 恒等于编译期值（零开销） |
| 可达 | 把 api/ufs 里 host == 编译期域名的部分换成首选域名（`Uri.replace(host:)` 保留 scheme/port/path） |
| 不可达 / 超时 / 抛异常 | 保持编译期默认值 |
| 探测方式 | **真 TCP 连接**（`Socket.connect`，默认超时 1.5s）。不能只查 `NetworkInterface.list(type: IPv6)`——后者识别不出「有 IPv6 地址但路由黑洞」 |

**为什么默认用安全域名、运行期才「升级」**：配置写错或源站挂掉的最坏结果
是退回 CDN，而不是连不上；且零 CI 配置也能跑（不配 `SPB_PREFERRED_HOSTS`
即透传）。

**为什么是启动时探一次、而不是逐请求 failover**：客户端有 socket，可以
直接 TCP 探测并记下结论，整个会话摊销一次；小程序没有 socket（只能发
HTTP），才需要逐请求 failover + 断路器 + 环形日志（见
`super_partyb/docs/miniapp-dualstack-failover-design.md`）。故**不要**把
小程序那套搬过来——那是另一层需求，不是这里的缺失。

**本机制不覆盖 `SPB_OIDC_ISSUER`（登录端点）**：别名表只重写 `SpbEndpoints`
里 API / UFS 两个基地址（`SpbEndpoints` 根本没有 issuer 字段）。issuer 是 OIDC
的身份命名空间（写进 token 的 `iss`、发现文档、回调白名单），**只能有一个**；
若它指向的域名在当前网络不通，登录直接失败，不会退回 API 的 host。因此部署时
要把 issuer 放在一个**本身就双栈**的域名上（A+AAAA），而不是靠客户端探测兜底。

**实现位置**（改之前先读）：

| 层 | 内容 |
|---|---|
| `spb_core` `endpoints.dart` | `SpbEndpoints`（`current` / `changes` / `resolveAndUpdate` / `resolveEndpoints` / `downgrade` / `reprobeForUpgrade`）、`EndpointGuard`、`parsePreferredHosts`、`defaultEndpointProbe`、`resolveEndpointsAtStartup`（**启动用包装，吞异常**） |
| 两端 `main.dart` | `Future.wait([bootstrap…, resolveEndpointsAtStartup()])`——探测与桌面能力/深链监听**并发**，延迟被隐藏；随后记 `chosenHost` / `probeOutcome` |
| 消费点 | 一律读 `SpbEndpoints.current`（**不要**再直接读 `SpbEnv.apiBaseUrl`）；两端的 `dioProvider` / `ufsDioProvider` / `sseClientProvider` / UFS 预览 URL / 诊断报告均如此。Dio 侧经 `EndpointRewriteInterceptor` **逐请求**读取，故降级无需重建实例 |

#### 运行中降级 / 升级（issue #50，**不对称迟滞**）

启动探测只解决「开机时有没有 IPv6」。用户带着笔记本在「有 IPv6 的 WiFi」与
「只有 IPv4 的热点」之间移动时，升级后的源站域名会变成**黑洞**——连接超时、
SSE 反复重连失败，而客户端此前只能重启。故补一条运行中通路：

| 方向 | 触发条件 | 动作 |
|---|---|---|
| **降级**（快） | 连续 **3** 次**连接层**失败（`EndpointGuard.failureThreshold`） | 立即把基地址退回编译期值，结论记为 `EndpointProbeOutcome.downgraded` |
| **升级**（慢） | 处于 `downgraded` / `kept` 态，且距上次切换/探测 ≥ **5 分钟**，且重探成功 | 基地址回到 preferred 域名 |
| 成功响应 | 任意一次 | 清零连续失败计数；未升级时按冷却期触发一次重探 |

**为什么降级不做探测、升级才做**：降级的触发信号本身就是「连不上」，再探一次
只是把用户等待延长一个超时；而退回编译期地址（双栈 CDN）的代价极小。反过来，
**错误升级 = 彻底连不上**，必须拿到「preferred 真的可达」的证据。

**为什么只数连接层失败**：`badResponse`（4xx/5xx）恰恰说明 host 是通的，把它
计入会让「服务端一次 500」把用户从源站踢回 CDN。判定用 `DioExceptionType`
而非错误文本（见 `classifyDioFailure`）。

**为什么用请求失败作信号而不是 `connectivity_plus`**：与 `outbox` 同一取向
——「有默认路由」不等于「服务端可达」；且移动端 WiFi↔蜂窝切换时系统事件
未必及时。

**实现要点（改之前必读）**：

| 位置 | 作用 | 易写错处 |
|---|---|---|
| `spb_core` `endpoints.dart` `EndpointGuard` | 计数 + 冷却 + 重探仲裁（纯逻辑，可无头单测） | `recordSuccess` 也要触发重探（否则启动即 `kept` 的场景永远升不上去）；且必须有**独立于切换时刻**的探测节流 `_lastProbeAt`，否则 `kept` 态下每个请求都探一次 |
| 同上 `SpbEndpoints.reprobeForUpgrade` | 重探，**只在升级成功时写回** | 不能复用 `resolveAndUpdate`——它探测失败会写 `kept`，把 `downgraded` 盖掉，恢复循环静默终止 |
| 同上 `SpbEndpoints.changes` | broadcast 流，**基地址真的变了**才发 | 别改成 `kept → downgraded` 也发：地址没变，重建连接无意义 |
| `spb_api` `EndpointHealthInterceptor` | 把 Dio 成败喂给 guard | **必须排在错误映射拦截器之前**——dio 在某拦截器 `reject()` 后不再调下游 `onError`，排在后面则连接失败永不计数 |
| `spb_api` `EndpointRewriteInterceptor` | 每次请求重读 `SpbEndpoints.current` | **不要**改成「降级时 invalidate `dioProvider`」：Dio 与 SseClient 的身份被 `ChatStreamController` 持有，而 `ChatHostSession` 在聚焦时绑定控制器，重建可能让已打开的时间线**静默冻结** |
| `spb_api` `SseClient.switchBaseUrl` | 换 host 并重建连接 | 必须**清游标**（`_lastEventId = null`）：源站与 CDN 可能是不同后端实例，旧 eventId 回放会跳事件；且 `_closedByUser` 时不得复活连接 |
| `SseClient.resume()` | 手动重连 | 顺带修正：**必须重置 `_retryCount`**，否则退避耗尽后手动重连只能赌一次 |

**诊断可见性**：`EndpointProbeOutcome.downgraded` 与 `kept` 的基地址相同但语义
不同（前者「本来在源站，因网络变化退回」，后者「从来就没通过」）。诊断报告
另带 `endpoint_consecutive_failures` / `endpoint_upgrade_pending`——`downgraded`
且**无**挂起重探，说明恢复循环断了（真正的异常）。

**已知边界**（有意不做）：不持久化上次结论、**不切 OIDC issuer**（授权走系统
浏览器协议栈，token 交换走 CDN 也通）、探测端口仍取自编译期 host（别名表只
换 host，不能表达「不同端口」）。

#### 5.1.2 App 扫码登录（浏览器出码 → 手机 App 确认）

**这条链路是客户端直连 IdP，不走网关的 `/pba` / `/ufs`。**

| 方法 | 路径 | 认证 |
|---|---|---|
| GET | `{issuer}/api/v1/qr-login/sessions/{scene}/preview` | `Authorization: Bearer <IdP 会话 token>` |
| POST | `{issuer}/api/v1/qr-login/sessions/{scene}/confirm` | 同上 |
| POST | `{issuer}/api/v1/qr-login/sessions/{scene}/deny` | 同上 |

- 端点根由 **issuer 推导**（`QrLoginClient.endpointBase`），**不硬编码域名**：
  dever / bcc 各环境 issuer 不同，写死会静默打到错误环境；
- 深链两种形态都要认（`QrLoginUri`）：`partyb://qrlogin?scene=<scene>` 与
  `https://<host>/idp/qr/<scene>`。前者是浏览器「在本机 App 中打开」，
  后者是二维码内容本身（系统相机扫码 → App Links 接管）；
- **App 不接收、不解析、不存储任何 token**：登录态由浏览器与 IdP 之间流转，
  App 只回答「确认 / 不是本人」；
- `poll_secret` 只属于发起轮询的那台浏览器，App 全程不接触它。

安全要点与完整状态机见 id-provider 的 `go/docs/qr-login.md`；服务端实现在
`id-provider/go/internal/qrlogin`。

### 5.2 路由前缀（易踩坑）

Go API 有**四套**前缀，**不是** `/api/chat`：

| 前缀 | 内容 | 注册位置 |
|---|---|---|
| `/api/*` | CRUD：agents / habits / memories / api-keys / skills / router-preferences | `internal/server/ext_routes.go` |
| `/chat/*` | 聊天：groups / turns / confirmations / feedback / **workspace-sync** | `internal/server/chat.go`、`chat_ext.go` |
| `/users/:user_id/chat/*` | 用户消息流 + **SSE** | `internal/server/chat_stream.go` |
| `/me/*` | 跨 group 用户级端点：turns / habits / preferences | `internal/server/router.go` |

> ⚠️ `/api/*` 下**并非全部**都有客户端实现：`api-keys` / `variables` /
> `skills` / `router-preferences` 属管理面，客户端**有意不做**，见
> [§6.9](design-decisions/runtime-and-ops.md)。
>
> `memories` 曾被列进这张表，2026-11 已接入（`/memories` 页）：`requireScope`
> 只约束 API Key 分支，登录态（网关注入 `X-User-ID`）不受限，故它属**用户面**。
> 判据与契约坑见 [§6.116](design-decisions/runtime-and-ops.md)。

### 5.2.1 语音输入转写

移动端与桌面端由本地麦克风录制完整 WAV，用户停止录音后上传；PartyB 服务端从 Cloudflare 凭证仓库解析 `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID`，调用 Workers AI `@cf/openai/whisper-large-v3-turbo`。音频不落 PartyB 数据库或 UFS，服务端仅返回文本供客户端回填草稿，用户仍需主动发送。

| 方法 | 路径 | 请求 | 成功响应 |
|---|---|---|---|
| POST | `/api/speech/transcriptions` | `multipart/form-data`，文件字段 `audio`；最大 12 MiB，支持 WAV/AAC/FLAC/MP4/MP3/OGG/WebM | `{"text":"识别出的文本"}` |

该路由要求登录态，并按个人凭证优先、共享凭证回退解析 Cloudflare 配置；客户端不接触 Cloudflare Token。缺少配置返回 503，上游失败返回 502，非法音频返回 400。未识别到语音返回 **HTTP 422**、`{"code":"no_speech","error":"没有识别到语音，请重说"}`，服务端记 WARN `reason=no_speech`；客户端将其归一为空转写，兼容旧服务端 `200 {"text":""}`。普通输入提示没听清；连续听写保留草稿、消费该句后继续监听，不执行意图决策或重复转写同一段音频。

网络暂时性错误最多重试一次，退避 2 秒，两次尝试共享服务端 55 秒预算（客户端总预算 60 秒）；HTTP 错误、响应格式错误、取消及预算耗尽不重试。上传前对本地 PCM16 单声道 WAV 保守裁剪首尾静音，各保留 200ms 上下文，保留内部停顿并重写 WAV 长度；未知编码与全静音不做猜测裁剪。客户端录音最多 5 分钟，完整音频单次转写，不按字节切割。

### 5.2.2 用户问题 / 支持工单

用户问题入口使用用户级路由；客户端不传 user id，Go API 从网关注入的登录身份确定工单归属。PartyB 经独立 source 凭据调用 service-ops HTTP，service-ops 是工单真源，PartyB 不保留本地工单投影。用户在 group 对话中描述问题，由当前 turn 判断是否调用平台技能建单，Webapp 提供对话和已有工单入口；Flutter 设置页的“我的工单”支持查看、补充、确认解决与重开。

| 方法 | 路径 | 请求 | 成功响应 |
|---|---|---|---|
| POST | `/me/support/cases` | 已退役的直接提交入口 | HTTP 410，`group_turn_required`；引导用户进入 group 对话 |
| GET | `/me/support/cases` | 无 | `{"items":[工单对象...]}`，最多 100 条，按创建时间倒序 |
| GET | `/me/support/cases/:case_ref` | 无 | 本人工单详情及 assistant 摘要 |
| GET | `/me/support/cases/:case_ref/messages` | `after_id`，默认 0 | `messages/count/next_after_id`，每页最多 50 条公开消息 |
| POST | `/me/support/cases/:case_ref/messages` | `{"request_id":"...","body":"..."}` | 首次 201，幂等重放 200；补充人工工单保留 `handed_off`，返回 `case_ref/status/message_id/duplicate` |
| POST | `/me/support/cases/:case_ref/reopen` | 同上，body 可空 | 仅 `closed` 和 `resolved` 可重开，其余状态首次请求返回 409；相同幂等约定 |
| POST | `/me/support/cases/:case_ref/resolution` | `{"verdict":"resolved","answer_revision":"..."}`，verdict 也可为 `not_resolved`；从详情的 assistant 原样传回答复版本，缺失或过期返回 409 | HTTP 200 + `case_ref/status/assistant` |

工单对象使用 snake_case：`case_ref`、`subject`、`description`、`status`（`open` / `waiting_user` / `resolved` / `closed`）、`created_at`、`updated_at`，并可带 `incident_status` 和 `assistant`（`state/answer/auto_close_at/closed_at/closed_reason`）。客户端宽容未知状态。建单回执由发起的 group turn 向用户返回。

消息包含 `id/kind/author_type/body/created_at`，只返回用户可见消息，不含内部记录、审计或应用身份。`after_id` 是非负的排他 ID 游标；`next_after_id=0` 表示本页已到末尾。补充正文必须非空、UTF-8 且不超过 8192 字节；重开可空。`request_id` 最多 128 字符，相同操作失败重试须保持 request_id 和正文不变；同 ID 改正文返回 409。补充、重开及未解决反馈会在事务内撤销旧执行租约并产生新一代调度任务。

只有 `waiting_user` 且 `assistant.state=answered` 时可确认解决或反馈尚未解决。跨用户读取返回 404；无效输入返回 400 `invalid_support_request`，状态冲突返回 409 `support_case_state_conflict`，上游失败返回 502，服务未配置返回 503 `support_unavailable`。客户端不得将失败显示为已提交。

`support_case_reply` 本阶段只支持持久站内通知，data 为 `case_ref/message_id`，不携带回复正文；相同事件重投保留首次内容和已读状态。Flutter 跳转 `/settings?case_ref=...`，Webapp 跳转支持工单页。此类型不触发操作系统通知、Web Push、小程序或 IM 推送。样本与 PWA 共用 `packages/spb_models/fixtures/notification-contract.json`。服务端真源为 `internal/server/support_cases.go`、`internal/support` 和 `internal/notices`。

### 5.2.3 本地能力设备调用（PartyB pigo ↔ SPBF）

真源：`super_partyb/apps/go-api/docs/local-capability-device-call-protocol.md`；实现位于 Go API 的 `local_capability_devices.go` / `local_capability_calls.go`。本节为 Flutter 镜像契约，服务端字段、scope 和状态变更以 Go 实现为准。能力仅有 `system.open_url`、`app.open_settings`、`app.open_search`；不是通用 shell、HTTP 客户端、应用启动器或文件接口。

**身份分层**：用户登录态只管理设备；调用技能只用 `X-API-Key`；设备轮询只用 `X-Local-Capability-Credential`。不要在同一设备请求里混入 Cookie、Bearer、`X-User-ID` 或 API Key。设备 ID 只是标识。客户端每次动作仍需向用户展示具体参数并逐次确认，长期 grants 不代替单次确认；设备只在前台主动领取，不承诺后台唤醒。

#### 设备注册与撤销（登录态）

| 方法 | 路径 | 认证 / 作用 |
|---|---|---|
| POST | `/me/local-capability/devices` | 当前用户登录态；`Idempotency-Key` + `{"name":"…","platform":"linux|macos|windows|android|ios"}`；首次 201 返回 device DTO 与一次性 `spbd1_` credential，幂等重放 200 不重发 credential |
| GET | `/me/local-capability/devices` | 当前用户设备列表，不含 credential/hash |
| POST | `/me/local-capability/devices/:device_id/credential` | 轮换凭据；立即使旧凭据失效，返回新的一次性凭据 |
| DELETE | `/me/local-capability/devices/:device_id` | 撤销设备并使凭据失效；pending/claimed 调用变 canceled，confirmed 调用变 unknown |

credential 只保存在客户端安全存储；丢失时走显式轮换。API Key 不可管理设备。客户端身份 DTO 的 `userId` 来自登录会话，不能信任服务端 payload 里的用户字段。

#### 技能创建 / 查询 / 取消（专属 API Key）

| 方法 | 路径 | Scope | 语义 |
|---|---|---|---|
| POST | `/open/local-capabilities/calls` | `local_capabilities:write` | `Idempotency-Key` 为 16–128 可见 ASCII；body 含 `device_id/group_id/turn_id/capability/args`；新建 201，完全相同重放 200，相同键异 payload 409 |
| GET | `/open/local-capabilities/calls/:call_id?wait_ms=0..20000` | `local_capabilities:read` | 按 key owner 隔离，返回持久状态 / result / 原 `turn_id`；最多等待 20 秒 |
| POST | `/open/local-capabilities/calls/:call_id/cancel` | `local_capabilities:write` | pending/claimed 可取消；confirmed 及终态 409，不声称撤销已派发副作用 |

服务端 owner 只从已验证 API Key 获取；目标设备必须仍属该 owner。`turn_id` 必须是同一 owner/group 的 running **direct app turn**（`source=direct` 且 channel 为空）；bridge / IM 群聊来源禁止创建，返回 404。无有效设备 / turn 不泄露归属，亦返回 404。新签发的自动执行 Key 有 `local_capabilities:read_write`；scope 不会通过自愈静默添加到存量 Key。路径 egress 只放行 `/open/local-capabilities/calls` 及其子路径，不能据此放开其它 `/open/*`。

参数是闭集：`system.open_url` 只接受无 userinfo 的绝对 HTTPS `url`，最多 2048 UTF-8 bytes；`app.open_settings` 的 args 必须为空；`app.open_search` 只接受 trim 后 1–200 字符的 `query`。请求 body ≤8 KiB，args ≤4 KiB，回执 message ≤512 字符；调用存续 5 分钟，每用户最多 20 个未终结调用。设备 args 以 AES-GCM 加密存储，数据库和普通日志不落明文 URL/query。

#### 设备领取 / 决策 / 回执（设备凭据）

| 方法 | 路径 | Body / 返回 |
|---|---|---|
| POST | `/api/local-capabilities/device/calls/claim` | 仅 `X-Local-Capability-Credential`；`{"limit":1..10}`，默认 5；返回 `{"calls":[device DTO...]}` |
| GET | `/api/local-capabilities/device/calls/:call_id` | 同设备恢复状态与完整 args；其它设备不可读 |
| POST | `/api/local-capabilities/device/calls/:call_id/decision` | `{"lease_id":"…","decision":"accepted|rejected","message":"…"}` |
| POST | `/api/local-capabilities/device/calls/:call_id/receipt` | `{"lease_id":"…","status":"done|failed|unknown","message":"…"}`；同一 lease 同回执幂等 |

设备 DTO 的 snake_case 字段包括 `id/device_id/group_id/turn_id/capability/args/status/lease_id/lease_expires_at/expires_at/claim_count/created_at`，可含 `decision/result`。lease 45 秒、最多不超过调用 expiry。未确认 claimed lease 到期后可重新领取；confirmed 不重投，无法判定副作用时转 unknown；相同 lease 的迟到 done/failed 可以收敛 unknown。客户端执行前先持久化 executing；崩溃恢复只能上报 unknown，不重放动作。设备或 turn 撤权/终态会把未确认调用取消、已确认调用设 unknown。

**SSE 即时领取通知**：新调用与 `local_capability_available` 事件在同一事务落库，提交后立即经现有 `/users/:user_id/chat/stream` 向 owner 广播。事件为 durable、`timeline=false`，信封关联原 user/group/turn，payload 仅含 camelCase `callId/deviceId`；不包含 args、URL、query、lease 或 credential。幂等创建重放不重复产生事件。客户端按当前 user/device 过滤，跨聚焦 group 收到即用设备凭据 claim，不能从事件直接执行。启动、恢复前台、SSE 重连立即补查持久状态；30 秒检查作为断线/漏通知兜底，并补传失败回执。用户确认异步排队、同 call 去重，暂停或撤销后旧确认失效；后台不领取、不承诺唤醒。SSE 游标可回放通知，执行幂等仍由 lease 与本地账本保证。

状态闭集为 `pending/claimed/confirmed/rejected/done/failed/unknown/expired/canceled`。只有 `done` 是设备本地 handler 的成功回执，不等于用户完成后续网页/搜索行为；`pending/claimed/confirmed` 不是成功；`unknown` 表示副作用可能已发生，不得自动重试。拒绝为 rejected。客户端 GET 使用原 call_id 查询，状态 DTO 带原 turn_id；SSE 只通知设备领取，技能继续依赖当前命令输出读取持久状态并返回当前 pigo turn。

错误：400 参数/结构错误；401 设备 credential 或 Key 无效；403 缺 scope；404 不存在或归属不符；409 幂等 / 状态冲突；429 速率或未终结调用上限；503 通用服务失败。失败时不得绕过 scope 或改用任意 API。模型是否选择技能并非确定性保证，当前链路也不支持 bridge/IM 群聊触发。

### 5.2.4 用户孪生（Twin，仅登录态）

真源：`super_partyb/apps/go-api/internal/server/twin_http.go`（挂载 `router.go` 的 `/me` 组，带 `denyAPIKeys`）与 `internal/twin/`。API Key 一律 403，未登录 401；**首版无 SSE**，探索收件箱靠 REST 拉取/手动刷新，客户端不轮询后台。Webapp 面板在 `apps/webapp/src/components/features/settings/TwinPanel.tsx`、`TwinExplorationPanel.tsx`、`TwinDelegationPanel.tsx`，API 封装 `apps/webapp/src/lib/api/twin.ts`。

| 方法 | 路径 | 请求 / 查询 | 成功响应 |
|---|---|---|---|
| GET | `/me/twin/settings` | 无 | `available/enabled/profile_available/profile_enabled/match_user_groups_enabled/daily_limit/active_limit` |
| PUT | `/me/twin/settings` | `{"enabled":true}`（必填） | 同上；`available=false` 时开=true 返回 503 `孪生探索未启用` |
| PUT | `/me/twin/profile/settings` | `{"enabled":true}`（必填） | 同上；画像授权独立于探索开关，`profile_available=false` 返回 503 |
| PUT | `/me/twin/group-matching/settings` | `{"enabled":true}`（必填） | 同上；默认 false 只复用 `twin_exploration` 群，true 后允许按主题匹配用户普通群；`available=false` 返回 503 |
| GET | `/me/twin/explorations` | `status`、`limit`（缺省 50） | `{items:[探索对象], available}` |
| GET | `/me/twin/explorations/:id` | 无 | 探索对象（含 `evidence[]`、`variants[]`） |
| POST | `/me/twin/explorations/:id/decision` | `{"decision":"continue\|dismiss","target_group_id":""}` | `id/status/handed_off_group_id/handed_off_turn_id/decision_feedback_id` |
| POST | `/me/twin/explorations/:id/watch` | `target_group_id`（必填）、`cadence_seconds`、`expires_at` | 关注对象；同 topic 已有活跃项时回既有项并带 `existing=true` |
| GET | `/me/twin/watch` | 无 | `{items:[关注对象]}` |
| DELETE | `/me/twin/watch/:id` | 无 | `{"status":"archived","item":…}` |
| GET | `/me/twin/profile/items` | `kind`、`status`（缺省 active）、`limit`（缺省 100、上限 200） | `{items:[画像项]}` |
| DELETE | `/me/twin/profile/items/:id` | 无 | `{"status":"archived"}`（幂等，归档） |
| GET | `/me/twin/profile/episodes` | `status`（缺省 active）、`limit`（缺省 50、上限 200） | `{items:[经历]}` |
| DELETE | `/me/twin/profile/episodes/:id` | 无 | 同上（幂等，归档） |
| GET | `/me/twin/delegations` | `status`、`limit` | `{items, available, send_enabled, disclosure?}` |
| POST | `/me/twin/delegations` | `domain/action/channel/expires_at/basis_ref` 必填，`conditions?`、`scope_group_id?` | 委托对象 |
| DELETE | `/me/twin/delegations/:id` | 无 | 委托对象（已撤销重放 200，幂等） |
| GET | `/me/twin/audit` | `limit` | `{items:[审计项]}` |

**门控**：`available` 由部署开关 `TWIN_EXPLORATION_ENABLED` 决定（默认关），委托另有 `TWIN_DELEGATION_ENABLED` / `TWIN_DELEGATION_SEND_ENABLED`；三者都随响应下发，**客户端不得自己推断可用性**。`available=false` 时页面只读展示空态与说明，不隐藏整块设置（旧客户端/旧服务端混跑时不假装成功）。

**字段口径**：全部 snake_case。探索状态闭集 `proposed/admitted/running/trial_ready/accepted/handed_off/dismissed/expired/failed`；探索对象带 `theme_key`（大主题）、`intent_key`（具体意图）、`score`（Jev 评分，0 表示旧记录未评分，`<0.65` 可由客户端标为低优先级）和可选 `angle`（`advance/diverge/explore`，旧记录为空）；`evidence[].kind` 与画像项 `kind` 闭集 `style/preference/value/trait`；审计 `outcome` 闭集 `allowed/draft/sent/failed/denied`。客户端宽容未知枚举（保留原值、显示兜底文案）。`trigger_config`、`conditions`、`detail_json` 是服务端透传的原始 JSON，客户端只按已知子字段渲染，不解析内部 ID。

**写入校验**：`decision=continue` 仅在 `trial_ready` 时携带 `target_group_id`，服务端会向该群入队一条 system 来源的交接消息（正文由服务端生成，不作为用户原话进入画像）。关注 `cadence_seconds` 被服务端夹到 60–86400（缺省 3600），`expires_at` 缺省 30 天；委托 `expires_at` 必填且必须晚于当前时间，`basis_ref` 1–200 字符，`domain`/`action`/`channel` 为小写短标识（≤64，禁空白，拒绝 `*`/`all`/`any`/`everything` 等通配），`conditions` 最多 20 键。目标群/作用域群不属当前用户或非 active 返回 404。

**探索群**：`metadata.kind=twin_exploration` 的群是孪生自建的隔离探索群，会出现在 `/chat/groups` 列表（客户端应展示「孪生探索」标识），但**不能**作为 watch / 委托作用域 / 交接的目标群（目标群选择需排除它）。

**推送开关**：走 `/me/preferences` 的 `twin_push_enabled`（缺省关）+ `twin_push_available`（随 `TWIN_EXPLORATION_ENABLED` 下发），**不在** `/me/twin/*`。客户端偏好模型须同时解析这两个字段，并只在 `twin_push_available=true` 时可写。

**错误**：400 无效入参（`limit` 非正整数同样 400）、404 记录不存在或归属不符、409 冲突、503 能力未启用、403 API Key 不可访问。错误体仍是 `{"error":"…"}`，展示前须从 body 提取（`message` 恒为 `HTTP 4xx`）。

### 5.3 响应格式


Go API 返回**裸 JSON**（如 `{items: [...]}`），**不是** Python 时代的 `{success, data, error}` 包装。

- 列表端点 → `{items: [...]}`，客户端用 `unwrapItems()` 适配
- 单对象端点 → 直接返回对象
- 错误 → `{error: "..."}` + 非 2xx 状态码

**字段命名不统一是既有事实**，不要试图纠正：

| 端点 | 命名风格 |
|---|---|
| `GET /chat/groups` | **snake_case**（`user_id` / `created_at` / `active_session`） |
| SSE 事件 | **camelCase**（`eventId` / `eventType` / `globalSeq`） |
| `POST /chat/groups/:gid/sessions/*`（**请求体**） | **两套都收**：`bindJSONCompat` 把 camelCase 补成 snake_case 别名（嵌套数组元素由 `BindSessionItem.UnmarshalJSON` 兼容）。同一请求里**只能发一种** —— 两键并存时服务端取哪个取决于 Go map 遍历顺序 |

各自照抄服务端，映射在 `spb_models` 里做。**新增端点一律 snake_case**（服务端 tag 与全仓 REST 约定）；
`sessions/*` 两套都收是历史兼容，不是新约定——不要据此推理其他端点也收 camelCase。

#### 5.3.1 `POST /users/:uid/chat/messages` 的三种终态

同一个端点，服务端可能**建 turn**、**命中已有 turn**，或**什么都不建**。三者都可能是 2xx，
客户端必须按 `status` / 布尔字段区分，不能只看「有没有 `turn_id`」：

| 终态 | HTTP | 关键字段 | 客户端该做什么 |
|---|---|---|---|
| 新建 turn | 201 | `turn_id`、`status: "queued"` | 乐观回显转正（落 `turn_id`） |
| 幂等命中 | 201 | 同上 + `deduped: true` | 同上（服务端已按 `(user_id, request_id)` 去重） |
| 归属反馈回执 | 200 | `turn_id: ""`、`status: "feedback_recorded"` | 不建 turn、**不会**有后续轮次：回显保留原文但关掉「发送中」 |
| **群忙缓冲** | **202** | `turn_id: ""`、`status: "deferred"`、`deferred: true`、`inbox_message_id` | 回显**保持「发送中」**，等续跑那一轮吸收（见下） |

群忙缓冲（super_partyb#168 的服务端行为）：群正忙时输入进 `chat_inbox_messages(pending)`，
当前 turn 终态后由服务端**逐条续跑**建轮——**缓冲 ≠ 合并**，顺序保持。

续跑出来的那一轮，其 `user_message` 事件 payload 里带**同一个** `inbox_message_id`
（真源 `chat/inbox.go` 的 `UserMessageExtra`）。客户端据此：

- 把排队中的乐观回显**原位吸收**进该轮（先改成本地事件的 `turn_id`，归约再按 `turnId`
  与权威帧合并）——否则时间线上会出现两条（去重是按 `turnId` 的，而排队中的回显没有）；
- **不要按文本相似度对齐**：用户连发两条一样的「继续」是常态；
- 超时（默认 10 分钟）只关「发送中」，**不删气泡、不放弃吸收**（服务端把 group 归档后
  会把缓冲标 `superseded`，那一轮永远不会来）。

2026-11-23 补充：`user_message.payload.request_id` 为可选字符串，用于把 HTTP 请求与 SSE/历史中的权威帧精确关联；旧事件可能没有该字段，仍可用响应 `turn_id` 对账。手动批量 flush 还带 `inbox_message_ids: string[]`，单条消费同时保留 `inbox_message_id`，客户端应忽略未知可选字段。inbox 的私有 turn 上下文不在响应契约内（不对外暴露字段名，避免被当成契约）。

撤回与 flush/自动消费在同一 SQLite writer 顺序上竞争；已撤回消息不能重新执行，相同 request_id 重试返回 409 `inbox_conflict`。取消当前 turn 后，其余 pending 由服务端恢复任务续跑；要取消缓冲输入应调用 `undo`。

#### 5.3.2 发送被准入拒绝时的响应体（409 / 429）

准入检查在入队前拒绝时不建 turn，响应体同时给**诊断串**与**面向用户文案**：

```json
{"error":"create turn: workspace disk quota exceeded: group=… size=625029458 limit=524288000",
 "code":"workspace_quota_exceeded",
 "message":"群工作区已用 596 MB，超过 500 MB 上限，请清理工作区文件后再发送",
 "used_bytes":625029458,"limit_bytes":524288000}
```

| 字段 | 用途 | 客户端该做什么 |
|---|---|---|
| `code` | 稳定业务码（`workspace_quota_exceeded` / `queued_quota_exceeded` / `group_archived` / …） | 分支处置（重试 / 去恢复 / 去清理） |
| `message` | **面向用户的一句话**，带具体数字 | **优先展示**（`HttpError.serverMessage`）；为空才回落本地文案表 |
| `error` | 诊断串（含 group/用量等内部值） | 只进日志，**不要展示** |
| `used_bytes` / `limit_bytes` | 配额事实（字节），仅工作区超限时给 | 可选：做进度条/“清理”入口 |

与 `error` 事件同一分工（见 5.4.2）：正文文案唯一来源是服务端 `message`，客户端不抄文案表。

实现：`spb_api` 的 `SendMessageResult.deferred` / `inboxMessageId`，
`ChatMessageEchoes` 的 `accepted` / `absorb`。若 SSE 先到，收到 202 时按 `inbox_message_id` 查找已入缓冲的权威帧。切组和销毁时取消计时器，原气泡已移除时忽略迟到的登记。

### 5.4 SSE 事件契约

**真源**：`super_partyb/apps/go-api/internal/chatbus/broker.go` 的 `Event*` 常量。
**镜像**：`packages/spb_models/lib/src/event_types.dart` 的 `EventTypes`。

⚠️ **新增/改名事件必须两边同步**，否则客户端静默丢弃。

端点：`GET /users/:user_id/chat/stream?cursor=<eventId>`

格式（`internal/server/chat_stream.go`）：

```
event: <type>
data: <json>

: heartbeat          ← 每 3s 一次（防 CDN 15s 超时返回 524）
```

**关键机制：**

| 机制 | 说明 |
|---|---|
| `cursor` 回放 | 传最后收到的 `eventId`，服务端回放其后**落库**的事件，上限 **500** 条 |
| 超出窗口 | 返回空 → 客户端从最新 timeline 页分页补到已有历史边界（返回空与「没有事件」不可区分，最大 globalSeq 相等也不能排除中间缺页，见 [§6.65](design-decisions/chat.md)） |
| 心跳 | `: heartbeat` 注释行，**不进业务事件流**，仅用于连接存活检测 |
| 去重 | 服务端用 `seen` 按 eventId 去重（订阅→快照重叠窗口） |

**`transient` 是渲染正确性的关键**（`chatbus.Event.Transient`）：

| 事件形态 | `transient` | 客户端处理 |
|---|---|---|
| 流式增量（message/thought） | `true` | **追加**到当前段落 |
| 权威帧（段级完整文本） | `false` | **替换**当前段落 |
| 工具执行开始（`tool_call` 的 `{id,name,status:"running"}`） | `true` | **就地更新**该 `(turnId, call_id)` 那一行，**不得新开行**（2026-11-18 起不落库，回放时没有它） |
| 状态变更通知（goal_updated 等） | `true` | 真源在业务表，事件只提示「数据过期」 |
| 分发阶段进度（`dispatch_stage`，**默认不发**） | `true` | 首 token前的等待分段（见 §5.4.1） |

⚠️ **快照可能晚于段落边界到达**（2026-11-18，客户端实测缺陷）：pigo 的 toolCalls
增量帧**先于**本轮 `message_end` 到达（`handleUpdate` → `emitToolCall`），而
`tool_call` 在客户端是段落边界。若实现把「替换目标」记在「当前段落」上，边界一闭合就
记不住了，快照只好另开一段——**同一段文本渲染两次**（思考块最明显；刷新后消失，因为
增量不落库，回放时只剩快照那一份）。

正确做法：增量段落要单独记一份「本段流式文本尚未被快照接管」的索引，它**不被段落
边界清掉**，只被快照消费（`EventReducer._adoptPending`）；webapp 侧对应
`mergeTurnSegment` 的「回找最近一个 streaming 段」。判据只认「索引 + 同 turn」，
**不比较文本**：增量可能被限流丢帧而短一截，快照才是段内完整文本。历史回放没有
增量，永远不会命中这条路径，故多轮思考的权威帧仍各自成段、不会互相覆盖。

#### 用户取消时的正文快照 `message_interrupted`

`source=agent`、`transient=false`，payload 为 `{content: string, reason: "cancelled"}`。
仅保存用户取消时尚未被权威帧确认的当前正文段；空正文不发，同一 turn 最多一条，
顺序在 `done(status=cancelled)` 之前。已完成的普通 `message` 段保持原样。

客户端用此快照接管同 turn 待确认的正文增量（不比较文本），关闭流式状态并显示
“已中断”；没有待确认段时独立成段，历史和 SSE 回放同样显示。该事件不属于完整回复，
不进入普通回复拼接、TTS、IM 推送或已完成进度摘要。超时、额度拒绝及进程崩溃不适用。
保存范围是执行器已解析的文本；执行器未在取消宽限期内返回时无法保证保留。

#### 5.4.0.1 `tool_result` 的输出预览（`output`）

**真源**：`pi-go/internal/runtime/headless.go`（wire）→
`super_partyb/apps/go-api/internal/chatexec/pigo_core.go`（透传）。

2026-11-18 之前 `tool_execution_end` 只透 `toolCallId/toolName/isError`，三端客户端
**都已写好**读取分支（`ChatEvent.toolOutput` 读 `output`→`result`→`content`、webapp
`turns.ts` 同理）却永远读不到——详情页因此显示占位文案，而真相是「从来没保存过」。

| payload 键 | 含义 |
|---|---|
| `id` / `name` | 调用标识（与 `tool_call` 同键，客户端按 `(turnId, call_id)` 合并） |
| `status` | `completed` / `failed` |
| `error` | 仅失败时为 `true` |
| `output` | **文本预览**，≤4KB，head+tail 截断，截断处带 `[truncated N bytes]` 标记；凭证形态已被服务端替换为 `[REDACTED]` |
| `bytes` | **原始**文本长度（不是预览长度）；同时是服务端日志的虚拟字段 |
| `truncated` | 预览被截过（`true` 时才出现） |

三条约束：

1. **只取 text 块**：image 块的 `data` 是 base64，一次截图能把事件撑到 MB 级，故不进事件流；
2. **空输出不产生字段**：客户端按「字段缺失」走占位文案，空串会渲染成空框；
3. **失败也带 output**：stderr 是唯一能解释「为什么失败」的东西；
4. **写库前已打码**（`internal/secretmask`，与会话摘要同一份规则）：厂商 token
   前缀、JWT、`Bearer`、PEM 私钥块、DSN 口令、`KEY=value` 里像密钥的键，都被替换成
   `[REDACTED]`。客户端**不需要**再做一次，也**不要**把 `[REDACTED]` 当异常展示——
   它是刻意为之，`bytes` 仍是原始长度；
5. **`tool_call` 的 `arguments` 同样已打码**（`{"password": …}` 这类按键名整体打掉；
   非法 JSON 参数会退化成字符串）。所以工具卡里显示的「原始命令」可能含 `[REDACTED]`，
   这是预期，不要当数据损坏。

客户端不需要任何改动（读取分支早就在），只需注意：`output` 缺失有三种成因——
事件早于 2026-11-18、结果被分页窗口甩出去、结果只有图片块——详情页统一显示
「（无工具输出记录）」，**不得**说成「加载中」（历史快照里不可能还在跑）。

#### 5.4.1 `dispatch_stage`：首 token之前的分发进度（issue #86 / #181 / #114）

**真源**：`super_partyb/apps/go-api/internal/dispatch/{wire.go,stages.go}`。
**镜像**：`packages/spb_domain/lib/src/dispatch_stage.dart`（`DispatchStageFrame` /
`DispatchStageTracker` / `DispatchStageLabels`）。

**服务端默认关闭**：按 `SPB_DISPATCH_EVENTS=1` 才发（无消费方时开着只是徒增扇出）。
关闭时客户端**零行为变化**——这条流永远不会有值，进度条不出现，也没有额外请求。

payload 分三种形态，靠 `phase` 区分（同一个事件类型发多条帧）：

| 形态 | `phase` | 键 |
|---|---|---|
| 段开始 | `start` | `request_id` `name` `start_ms` [`budget_ms`] |
| 段结束 | `end` | 上述 + `end_ms` `status` [`reason`] |
| root 开始 | `start` + `name=dispatch` | 同上（root 刻意不带 `budget_ms`） |
| root 收尾 | `end` + `name=dispatch` | 上述 + `elapsed_ms` [`unattributed_ms`] [`critical`] [`dropped`] |

**全部 Transient**（不落库、不回放、无有效 eventId），`group_id` / `turn_id` 恒为空
——它发生在建 turn、定 group **之前**。故：

- **归因只认 `request_id`**：SSE 是 user 级订阅，别的设备 / 小程序 BFF / habit 续跑
  的分发帧都会出现在同一条连接上。客户端只认自己 `send()` 生成的 rid（
  `ChatStreamController._inFlightRequestIds`），其余一律丢。
- **不进缓冲、不推游标**：`_onFrame` 显式分流 + `return`。放进缓冲会让归约白算
  一遍（对它没有 case），推进游标会让断线回放以「不存在的 eventId」定位。
- **`status ∈ ok|skip|deadline|error`**；`skip` 表示该段因预算/开关没跑（不是 0ms 跑完）。
- **`start`/`end` 必须配对**才有意义（「现在在做什么」= 最后一条未收尾的 `start`）；
  同名段可重复（编码重试），迟到/缺失 `start` 的 `end` 记 orphan 但不改当前段。

**段名闭集**（`DispatchStageLabels` 与 `dispatch.KnownStages()` 对拍）：
`classify.prepare` / `classify.gate` / `classify.llm` / `feedback.judge` / `enqueue` /
`reminder.prepare(/<n>)` / `router.auto_agent` / `router.query_encode` /
`embedding.encode`。**未知段名兜底「正在处理」**，服务端新增段不会让进度条变空白。

**客户端的用法**：`ChatStreamController.dispatchProgress` → `DispatchProgressBar`
（输入框之上的细条）。它只回答「现在在做什么 + 已等待多久」，
**过了 500ms 才显示**（生产 root median 6ms / p90 27ms，按「有帧就出条」等于每次
发送都闪一条）；`root` 收尾帧或请求返回即收起，等待交回
`TurnStatusStrip`（队列/执行）。

**它不是权威状态**：断线就没了，重连也不补齐（Transient 无回放语义）。故不参与任何
终态判断——「这一轮结束没有」仍只看时间线。

`routing_selected.stages` 是同一批段的**落库投影**（历史回看用），两者不可互相替代：
帧是实时的、无 turn；投影是持久的、挂在 turn 上。

**「同一 turn 全部 `message` 事件拼接即完整回复」**（`final_message` 已废弃，迁移 0010 清空历史）。归约实现见 `packages/spb_domain/lib/src/event_reducer.dart`。

#### 5.4.1b 本客户端不认识的事件类型（契约漂移的出口）

**真源**：服务端目录 `super_partyb/apps/go-api/docs/event-catalog.json`
（vendored 在 `packages/spb_models/fixtures/`，刷新脚本 `tools/sync_event_catalog.sh`，
流程见同目录 `README.md`）。

分流是**按类型**的（17 个 `ConversationItem` 渲染器），类别（7 值闭集）只用于对拍与
未来统计（服务端自己就把 62 条里的 50 条归为 `event`）。于是「服务端新增了时间线事件」
在客户端只有两种结局：

| 情形 | 出口 |
|---|---|
| 不认识 ∧ **落库** ∧ 不像控制事件 | 一行弱化文本「未知事件：`<type>`（×N）（客户端可能需要升级）」，按 `(turnId, eventType)` 合并计数、**不透传 payload** |
| 增量帧 / 服务端标 `diagnostic` / 登记在 `EventTypes.diagnosticOnly` | 静默（只记日志） |

判据实现是 `EventTypes.shouldSurfaceUnknown`，理由见
[§6.107](design-decisions/chat.md)（控制类若也渲染，每次执行都会多几行噪声——
比静默丢帧更糟）。日志侧每个未知类型只 `warn` 一次（上限 32 个类型），故
logs-collector 里它是**一条带类型名的信号**而不是一片噪声。

**对服务端的期待**：新增时间线事件时把它写进目录的 `timeline: true`——本仓的
`test/event_catalog_test.dart` 会在下次同步时红，带上类型名。

`skills_skipped` 是 pigo 技能加载失败的非致命诊断，payload 为
`{count, skills:[{name,path,reason}], truncated?}`。服务端收到后按诊断开关落库、
不广播；历史回放也不进入对话时间线，不改变 turn 终态。`count` 为明细截断前的
条数，明细经凭证打码，最多保留 128 条、每字段 2048 字符；截断时标记 `truncated`。
没有该事件不表示所有预期技能已加载。

#### 5.4.1c `follow_up_suggested` 与正文的**顺序**（2026-11-18 起）

**真源**：`super_partyb/apps/go-api/internal/chatexec/pigo_followup.go`（注入约定）+
`internal/chatgate/followup_suggest.go`（wire format）。背景与现场见 super_partyb
`apps/go-api/docs/2026-11-18-followup-suggest-ordering.md`。

服务端把「后续提问建议」改成 **正文之前**发布（旧约定「正文先写、建议最后」在 tool-loop
里不可执行，会让模型把正文重写一遍，同一 turn 落两份完整答案）。后果对客户端是**一条
硬约束**：

> `follow_up_suggested` 的 `seq` 可能**小于**同 turn 的正文 `message` 帧。
> 建议卡永远属于 turn 尾部，**不能按 `seq` 就地渲染**。

本仓实现：`EventReducer._pinFollowUpsToTurnEnd`——同一 turn 内非建议项保持原相对顺序，
建议项整体后移到该 turn 末尾（不删内容、重放幂等）。webapp / 小程序是 FAB + Sheet
（不内联在时间线里），不受影响；**新增内联渲染方时必须做同样的钉尾处理**。

#### 5.4.2 `error` 事件的 payload（`code` 闭集 + `message`/`detail` 分工）

**真源**：`super_partyb/apps/go-api/internal/chatbus/error_payload.go` 的
`ErrorPayload`（唯一构造入口）与 `ErrorCodes()`；导出清单
`apps/go-api/docs/error-codes.json`（`{code, default_message, retryable}`）。
**镜像**：`packages/spb_domain/lib/src/error_code.dart` 的 `ErrorCodes`，
fixture 在 `packages/spb_domain/test/fixtures/error_codes.json`
（`bash tools/sync_error_codes.sh` 刷新，`test/error_code_test.dart` 对拍）。

```json
{
  "code": "upstream_rate_limited",
  "message": "模型服务限流，稍后重试",
  "content": "模型服务限流，稍后重试",
  "detail": "transport: upstream 429"
}
```

| 键 | 语义 | 客户端怎么用 |
|---|---|---|
| `code` | 闭集错误码（服务端保证恒有；未知值归一 `internal_error`） | 分派**表现**（图标 / 分类徽标 / 是否给「重发」）；未知 code 一律 fail-open |
| `message` | **一句话人话**（空则服务端回落该 code 的兜底句） | 正文，唯一文案来源。**客户端不抄文案表** |
| `content` | 过渡期兼容键，**逐字等于 `message`** | 旧消费者；三端迁到 `message` 后服务端删除 |
| `detail` | 原始诊断串（`transport: upstream 429` / `responses invoke: …`） | **不进正文**：含英文诊断、路径、命令 → 只在「技术详情」展开/详情页展示 |

闭集（11 个，顺序即清单顺序）：`oom_kill` / `upstream_rate_limited` /
`upstream_error` / `timeout_inactivity` / `timeout_hard` / `turn_stalled` /
`turn_interrupted` / `quota_exceeded` / `quota_unavailable` /
`workspace_quota_exceeded` / `internal_error`。配额错误带来的停止会通过
`error` 事件说明 `period`/`metric`、`used` 与 `limit`；token 按 UTC 日/月累计，缓存 token 已归一到 input 子集，不能再加一次。
达到额度的 turn 状态为 `cancelled`；用量账本结算失败状态为 `failed`。

`turn_interrupted` 是**重启回填**专用：服务端进程退出（部署重启 / 崩溃 / 被强杀）
会把在跑的 turn 一起带走，启动后为遗留的 `running` turn 补发一条
`{"code":"turn_interrupted","message":"…","backfilled":true,"turn_status":"failed"}`，
紧接一条 `done`。它是今天唯一覆盖「turn 变 `failed` 却没有任何终态事件」这条
路径的 code（super_partyb#184），生产已实测出现（2026-11-16，3 例）。

`retryable` 的真源是服务端 `chatbus.Retryable(code)`：限流 / 上游错误 / 两档超时 /
挂死 / 重启中断 / `quota_unavailable` → true；`quota_exceeded`、
`workspace_quota_exceeded`、`oom_kill` 与 `internal_error` → false（同样输入 + 同样上限必然再崩、
兜底码提示找管理员）。客户端镜像它，**未知 code 走 fail-open**
（`ErrorCodeTraits.failOpen`：可重发、无徽标、通用图标）——历史事件
（#182 之前只写 `content`）与未来服务端先发的新 code 都走这一格，绝不因客户端
没跟上而收掉「重发」。

新增错误语义一律**复用 `error` + 新 code**，不新增事件类型：小程序的渲染层是
fail-closed 白名单，新类型要等微信审核才可见（`super_partyb#183` 同一判据）。

> 两个**不要**：① 不要把 `session_handoff_stage` / `session_handoff_bridge` 当错误
> 渲染（前者是进度、后者 `failed` 是降级，用户照样拿到回复，红字会误导成
> 「换 agent 失败」）；② 不要按 `error_type` / `friendly_message` 这类 Python 时代
> 的遗留键分派（Go 从不写，读到的永远是死分支）。
>
> 归约输出：`ErrorItem` 带 `message` / `code` / `detail` / `isRecoverable`
> （`isRecoverable` 由 `ErrorCodes.traits(code).retryable` 派生，见
> `event_reducer.dart` 的 `EventTypes.error` 分支）。

**cursor 只记录落库事件的 ID**——Transient 事件无有效 ID（`globalSeq` 为 0），用它作游标会跳过其后的权威帧。
增量帧的 `eventId` 为空、`seq` 也为 0，**不能直接用作列表 Key**；归约层为正文与
思考段落生成稳定的本地展示标识，不写回事件，也不用于 SSE 游标（见 §6.85）。

**`schedule_created` 已进时间线**（`EventTypes.timelineVisible` + 归约器显式 case + `ConversationScheduleCreatedNotice`）。

它与 `goal_gate_stopped` 是**一对**：前者说「即将继续」，后者说「已停止」。用户
看到界面静止时需要知道是「它过一会儿会自己接着跑」还是「它已经停了」——只渲染
其中一个都会让人误判当前状态。

payload 只有 `{schedule_id, reason, status, delay_seconds, source,
auto_turn_count, max_auto_turns}`（唯一产出点 `chatgate/goal_gate.go`），
**没有绝对时间**（`scheduled_at` / `next_run_at` / `run_at` 一个都不发）。这是
有意的：绝对时刻在 cursor 回放 / 历史回填时会变成过期信息，而相对秒数在回放时
仍可读（「当时说 30 秒后继续」）。故客户端文案是「将在 30 秒后自动继续
（第 2/5 轮）」，`delay_seconds` 缺失时退化为「已排入下一轮自动继续」，
**不编造秒数**。

**#123 新增字段（2026-11-14）**：`schedule_created` payload 增加布尔
`timeout_resume`（true = 本轮是「带断点进度的超时续跑」，输入已含上一轮进度摘要，
不是从头重来）；`goal_gate_decision` payload 在超时轮增加
`timeout_resume` / `task_timeout_streak` / `task_timeout_max`（`source` 取
`task_timeout`）；`goal_gate_stopped`
的 `reason` 可能取新值 `task_timeout`（任务级超时熔断）。全部是**加法**，旧客户端
按未知键忽略即可。

**`goal_gate_replan`（2026-11-20）**：同一任务累计占用轮次达阈值时，本轮被换成
「先诊断规划」的诊断轮。payload `{task_id, rounds, threshold}`，可选
`{max_rounds_per_task, reason, task_title}`。**落库事件**（`timeline: true`）。
本仓渲染为居中窄条提示（`GoalGateReplanItem` → `ConversationGoalGateReplanNotice`，
key `goal-gate-replan-notice`），文案「任务「<标题>」已占用 N 轮仍未完成，本轮先
诊断规划是否合理。」；缺标题/缺轮次时退化为「当前任务…多轮」，**不兜底成 0 轮**。
与 `goal_gate_stopped` 是相反结论（还在跑 vs 已停），故用不同组件与图标。

**任务重试端点（#123 解封入口）**：`POST /chat/goals/:goal_id/tasks/:task_id/retry`，
body 可选 `{"error_reason": "..."}`（人工备注）。仅 `blocked` / `error_stopped`
任务可调（其余 409 `task_not_blocked`）；成功返回 `{task, progress}`，效果 =
任务回 `pending` + 清 goal_gate 超时连击 + 恢复因 `task_timeout` 暂停的 gate。

⚠️ **`executor_started` / `executor_completed` / `gate_evaluated` /
`gate_completed` / `gate_error` 是 `Diagnostic: true` 事件，设计上不进时间线**
（`chatbus.Event.Diagnostic`）。它们默认只落库不广播（由运行时配置
`runtime.diagnostics_*` 控制），语义是「服务端内部排障」而非用户可读的对话内容
——**不要把它们当成缺失的渲染分支去补**。

### 5.5 无归属入口（**桌面端悬浮窗的核心语义**）

`POST /users/:user_id/chat/messages` 的 `group_id` **可省略**。省略时服务端跑完整分类链判定归属，响应里的 `group_id` 是判定结果。

这与 MQ inbound（微信 iLink）**语义完全相同**：都是「没有对话 UI 的入口」。

桌面端 `Alt+Space` 悬浮输入窗**必须不带 `group_id`**，提交后按响应里的 `group_id` 导航到对应对话。

```dart
// ✅ 正确：不带 group_id，由服务端判定归属
final r = await api.sendMessage(userId, input: text);
navigateTo(r.groupId);

// ❌ 错误：带上「上次落点」会绕过分类链
await api.sendMessage(userId, input: text, groupId: lastGroupId);
```

### 5.6 落点存储（**不要写 `chat_access_entries`**）

记录「上次落点的 group」必须存 `router_preferences` 的 `user.desktop_last_group_id`。

⚠️ **`chat_access_entries` 有第二个消费者**：`RecentOutboundChannel`（按 `last_used_at DESC` 取一条）决定 agent.file 推到哪个 IM 渠道。插一行 `channel='desktop'` 会让钉钉用户的文件推送落到 mq-server 的 default 分支（iLink），**把文件推给不相关的微信**。

### 5.7 分页

两套约定，客户端必须都支持：

| 类型 | 参数 | 响应 | 用例 |
|---|---|---|---|
| offset | `?limit=&offset=` | `{items: [...]}` | `GET /chat/groups` |
| 游标 | `?before_global_seq=` | `{items: [...], next_cursor}` | `GET /chat/groups/:id/timeline` |

timeline 还有**旧游标** `before_time` + `before_seq`（兼容保留）。**客户端一律用新游标** `before_global_seq`——两套混用会导致分页错乱（见 `chat.go` 中 `groupTimeline` 的注释）。

排序与分页**必须用 `globalSeq`**，而非 `seq`（per-turn，每 turn 从 1 重来）或 `createdAt`（仅毫秒精度）。

#### 5.7.1 待确认收件箱的 `total`（`GET /chat/confirmations`）

响应是 `{items: [...], total: N}`（真源：Go `internal/server/global_confirmations.go`）。
`total` 与 `items` 来自同一次查询、同一套过滤（`status` / 未过期 / 排除归属反馈 / 本人），
因此 `total > items.length` 就确定「还有没返回的」。

- **有 `total` 时给确定数字**：概览页 hero 写「N 项待确认」，不再用「满页 = 至少 50 项」推测。
- **旧服务端不返回 `total`**（`ConfirmationsPage.total == null`）：`PendingConfirmationSummary.isApproximate`
  退回窗口推断，文案回到「至少 N 项」/ 徽标 `+`。两种形态都要能渲染，不得把 null 当 0。
- 端点仍**无 `offset`/游标**：单页仍是最近 N 条（客户端 `ChatApi.kConfirmationsRequestLimit`）。
  按 group 的计数（`byGroup`）永远是窗口内的下界，不能冒充该工作的全部待确认数。

#### 5.7.2 工作概览聚合（`GET /me/overview`）

真源：Go `internal/server/me_overview.go`（挂在 `router.go` 的 `/me` 组下）。一次请求给出
概览首页的**权威计数**与 `generated_at`，不再由客户端在窗口内拼（`/chat/groups` 一页 30 个、
`/me/turns` 最近 30 天最多 200 条、待确认一页 50 条）。

```json
{
  "generated_at": "2026-12-30T10:00:00Z",
  "attention": {
    "total": 4,
    "counts": {"confirmation": 2, "failed_turn": 1, "task_issue": 1},
    "items": [{"kind": "failed_turn", "group_id": "g2", "group_title": "…", "turn_id": "t9", "created_at": "…"}],
    "truncated": false
  },
  "works": {"total": 12, "active": 3, "with_issues": 2},
  "completed_turns": {"days": 7, "count": 14, "previous": 12, "delta": 2}
}
```

口径（与客户端窗口内合成一致，降级时才不会漂移）：

| 字段 | 含义 |
|---|---|
| `works.total` | 用户 `status='active'` 的全部 group（不受分页限制） |
| `works.active` | 其中有 `pending/queued/running` 轮次的 group 数 |
| `works.with_issues` | 失败轮次 ∪ 任务异常（去重）的 group 数 |
| `attention.counts` | 待确认（pending、未过期、排除归属反馈）、最近一轮**终态**为 `failed` 的 group、当前 goal 有 `error_stopped/blocked` 任务的 group（**不含**已有失败轮次的 group） |
| `attention.total` | `confirmation + failed_turn + task_issue` |
| `completed_turns` | 最近 7 天完成的轮次（按 `COALESCE(ended_at, created_at)`、排除孪生轮次）与上一个 7 天对比 |

- `attention.items` 是**指针**（`kind` + `group_id` + `confirmation_id`/`turn_id`），按紧急度排序：
  失败轮次 > 待确认（时间倒序）> 任务异常；最多 20 条，`truncated=true` 时 `total` 仍是真实总数。
  列表行的富信息（goal 进度、确认正文）仍来自 `/chat/groups` 与 `/chat/confirmations`。
- 概览页的「待你处理」**以 `attention.items` 为主源**（服务端排序、窗口外的事项也在内），
  窗口数据只补富信息；`truncated` 时补一行「还有 N 件未列出」。无 overview 时退回窗口内合成。
- 同一工作只占一行：有失败轮次时它的任务异常不再计入（`counts.task_issue` 已是去重后的数）。
- **404 归一成 `null`**（`OverviewApi.meOverview`）：旧服务端没有这个端点，客户端退回窗口内合成，
  文案回到「至少 N」且不显示「数据截至」——不得把缺失当 0。
- 响应缺 `attention`/`works`/`completed_turns` 或缺可解析的 `generated_at` → `ParseError`（不编造时间）。
  有 `generated_at` 时口径行写「计数由服务端汇总 · 数据截至 x」；无则保留「统计范围 最近 30 天 · 最多 200 条」。
- 交付物计数（`works` 的本地副本数）仍由客户端本地库统计，本端点不包含。

#### 5.7.3 列表内联 group 标题（**禁止客户端 N+1 补标题**）

列表响应里出现 group 引用时，**服务端必须同时内联标题**（真源：
`queries.BatchChatGroupTitles`，`internal/db/queries/chat_group_titles_manual.go`）。
当前已内联的字段：

| 端点 | group 引用字段 | 标题字段 |
|---|---|---|
| `GET /api/memories` | `sourceGroupId` | `sourceGroupTitle` |
| `GET /chat/confirmations` | `group_id` | `group_title` |
| `GET /api/habits/runs` | `delivery_group_id` | `delivery_group_title` |
| `GET /me/turns` | `group_id` | `group_title`（同时内联 `request_id`，见下） |
| `GET /me/overview` | `attention.items[].group_id` | `group_title` |

- 标题查不到（无来源 / 群已删 / 旧服务端缺字段）时是**空串**，不是缺键也不是 null；
  客户端退化为展示 `groupId`，不得因此报错或让列表失败。
- **客户端不得逐条 `GET /chat/groups/:id` 补标题**：那会把列表渲染挂在 N 个请求上
  （Flutter 记忆页曾因此阻塞首屏 4–11s，且判重在 await 之前导致同群重复请求 6 次）。
  标题是展示增强，不是列表的前置条件。
- 新列表端点若返回 group 引用却没内联标题，按契约缺陷处理（补字段 + 在
  `super_partyb/apps/go-api/internal/server/group_title_inline_test.go` 同款断言）。

同一条原则适用于**列表项内联的关联键**：`GET /me/turns` 的列表项内联
`request_id`（幂等键 `mq-${userId}:${clientRequestId}`，空串 = 未带幂等键）。
webapp 助理页的快速捕获走 mq-server 异步落库，只能靠它认领自己那轮；没有这个字段
就只能对每个候选 turn 逐个 `GET /chat/turns/:id` 比对（实测最多 12 次/轮、1.5s 一轮）。
字段缺失（旧服务端）时客户端退回详情比对，不得假定它一定存在。

### 5.8 超时兜底（**客户端看门狗，派生信号不改归约**）

流式标记（`isStreaming`）只有两条清除路径：`done` 与 `start`。一旦 `done` 丢失
（turn worker 崩溃、长断线、回放窗口被打穿），UI 会**永久**停在流式态：光标
不停闪、取消按钮永久可点（点下去得到 409 `turn not cancellable`）。

客户端因此维护一条「距最后一条事件」的看门狗，把**长时间无进展**的 turn 集合
推给 UI。阈值**不硬编码**，从 `GET /api/chat/turn-runtime` 的
`client_turn_timeout_seconds` 取（服务端可配，生产 600s）；解析失败/为 0 时退化
为 `TurnRuntime.fallback`（5 分钟，对齐 Go env 默认值）。

| 位置 | 职责 |
|---|---|
| `spb_models` `turn_runtime.dart` | 契约 + 阈值防御（`0`/负数 → 不可用，上限 24h） |
| `spb_api` `ChatApi.turnRuntime()` | 只读拉取 |
| `spb_domain` `EventReducer.inFlightTurnIds` | 纯查询：哪些 turn 仍在进行中（**流式标记**判据，实时路径） |
| `spb_domain` `EventReducer.lastTurnRunState` / `lastTurnMayBeRunning` / `lastRunningTurnId` | 纯查询：**结构推断**判据（回填路径，见下方「B1b 的修法」） |
| `spb_domain` `ReductionResult.terminalTurnIds` | 归约时记录的终态 turn（`done` / `error` 不产出 item，只能这样派生） |
| `spb_domain` `ChatStreamController` | per-turn 一次性计时器 + `staleTurnIds` 流 |
| `spb_features` `conversation_page.dart` | 停光标 + `TurnStatusStrip` 的 stalled 状态 |

#### 不改归约结果（**别退回「强制封段」**）

曾经的设计是给 `reduce` 加 `sealedTurnIds` 强制封段，被否决，两个真实缺陷：

1. **重复气泡**：封段后 `isStreaming=false`，若 turn 仍在跑、增量帧恢复到达，
   归约器从头重建 `currentAssistantIdx` 会**新建**一个 `AssistantMessageItem`
   ——一个 turn 两个气泡；
2. **撒谎**：`_sealStreaming` 会把未配对工具调用写成 `isComplete: true,
   output: '(无输出)'`，而 turn 仍在后台跑时这属编造。

故 `reduce` 签名不变，stale 只是**派生提示信号**。webapp 的做法同型（不动
timeline，只派生 lifecycle）。

#### 三条不得违反的不变式

1. **取消按钮保持可点**。stale 只说明客户端没再收到进展，turn 可能真在跑，而
   取消是用户此时唯一的出路。禁用会让用户彻底失去出路。
2. **计时器必须在控制器、不能放页面**。`turn_activity` 是「执行器还活着」的
   直接证据，但它**不进 `items`**（走 activities 通道）。页面只看得见 items，
   据此计时会把「只有工具心跳、尚无正文」的长 turn 误判成卡死——而这恰是
   `turn_activity` 存在的意义。
3. **心跳（SSE 注释帧）不续期**。`_onFrame` 对 `frame.isComment` 提前 return；
   若让心跳续期，「worker 崩溃但连接正常」这一主场景下兜底永不触发。

#### 两个实现细节（易写错）

- **per-turn 计时器，不是一个共享的**：共享的话，别的 turn 的活动会把本 turn
  的到期时刻也推后——已卡死的 turn 会因「旁边那个还在跑」而永不被判 stale。
  `TurnStaleWatch.noteActivity` 在实时帧到达时撤销该轮计时，合并归约后由
  `sync` 补齐计时器。回填和本地回显保留其他轮次原有的到期时刻。
- **`inFlightTurnIds` 必须包含未完成的 `ToolCallItem`**：长工具（构建/下载/
  检索）期间既无正文也无思考，只有一条 `tool_call`。

#### 边界（**有意不做**）

- **stale 不是终态**：不写库、不改 `items`、不禁用取消。文案只说「可能仍在
  后台运行，或已中断」——不写「已中断」（没有终态事件就没有证据）、不写
  「正在重试」（客户端不跟踪重试）。
- **stale 提示不触发 timeline 重载**。重新聚焦会清空缓冲、丢失本地乐观回显，且
  解决不了「服务端根本没发 `done`」这一主因。
- **B1b（相邻独立缺口）**：~~重开对话时服务端仍在跑 → 回填只有权威帧、无流式
  项 → 既不显示流式态也不武装看门狗（**既有行为**）。修它需把
  `inFlightTurnIds` 换成 webapp 的「最后一个 turn 有 agent 事件且无终态」，
  影响面更大，留单独一轮。~~ → **已修复**（issue #9）。修法**不是**改
  `inFlightTurnIds`，而是与它平行新增结构推断查询（见下）。

#### B1b 的修法（issue #9，**不改 `reduce` 签名**）

B1b 的判据不能是「流式标记」，因为 `done` **不产出任何 item**——实测一个已完成的
turn 与一个回填出来仍在跑的 turn，归约结果**完全一致**
（都是 `[UserMessageItem, AssistantMessageItem(isStreaming:false)]`）。故终态必须
在遍历事件时顺手记录，作为 `ReductionResult.terminalTurnIds` 派生出来（与
`activities` / `executionStatus` 同一「附加字段」取向，`reduce` 只收事件、签名不变）。

在此之上新增纯查询（与 `inFlightTurnIds` 平行）：

| 查询 | 判据 | 用途 |
|---|---|---|
| `EventReducer.lastTurnRunState(items, {terminalTurnIds})` | 最后一个非空 turnId（跳过 `router` 伪 turn）→ 终态 / agent 侧项 / 仅用户项 / 无 | 四态 `idle` / `preparing` / `streaming` / `terminal`（对齐 webapp `deriveStreamLifecycle`） |
| `EventReducer.lastTurnMayBeRunning(...)` | 上者为 `streaming` 或 `preparing` | 看门狗「是否需要兜底」 |
| `EventReducer.lastRunningTurnId(...)` | 上者为真时的那个 turnId | 武装**那一个**计时器 |

`TurnStaleWatch` 在启动和到期复核时都使用
「`inFlightTurnIds` ∪ `lastRunningTurnId`」，故实时路径（B1）与回填路径（B1b）
共用同一条看门狗。

**为什么只取「最后一个 turn」**：同 group 的 turn 排队串行执行，取最后一个即可回答
「现在是不是还在跑」；若遍历所有 turn，一个很久以前丢过 `done` 的 turn 会把当前对话
**永远**判成运行中。

**为什么 `preparing` 也算**：它是「用户消息已落库、agent 还没产出」的排队/起跑空窗期，
服务端可能已崩且永远不会发 `done`——恰是最需要兜底的情形。

**调用方注意**：`lastTurnRunState` 等查询的 `terminalTurnIds` 参数**不可省**（生产路径）。
省略时终态信息丢失，会把所有历史 turn 判成可能在跑（有一条测试专门钉住这个陷阱）。

### workspace-sync 待确认项（groupsync 挂起队列）

真源：`super_partyb/apps/go-api/internal/server/workspace_sync_reviews.go` 与
`internal/workers/groupsync/control.go`（`SyncReview` / `evaluateHoldsLocked`）。

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/chat/groups/:group_id/workspace-sync/reviews` | 列出本 group 被挂起的文件集合，恒 200 |
| POST | `/chat/groups/:group_id/workspace-sync/reviews/resolve` | 请求体 `{id, revision, action}`，`action ∈ {sync, ignore}` |

⚠️ 前缀是 **`/chat`**（`router.go` 的 `r.Group("/chat")` → `chat_ext.go` 的
`registerWorkspaceSyncRoutes`），**不是** `/api/chat`——与确认卡族
（`/api/chat/groups/:gid/confirmations/*`）分属两棵树，不要「统一」。

**响应是 `{enabled, items}`，不是裸列表**：

- `enabled: false` = 服务端 groupsync worker 未启用 / 未就绪（此时端点仍 200 且 items 为空）。
  **必须**与「已启用但当前没有待确认项」区分：前者不该展示入口，后者应保持轮询。
- `items[]` 字段：`id`、`path`、`directory`、`reason`、`file_count`、`total_bytes`、
  `samples`（最多 5 条，目录级挂起时给出）、`revision`。**不含 `group_id`**——
  客户端按查询的 group 填。

**挂起原因与阈值**（阈值全在服务端 config，客户端**不复制**这些数字）：

| reason | 触发 | 默认环境变量 |
|---|---|---|
| `file_too_large` | 单文件体积 | `GROUPSYNC_MAX_FILE_SIZE_BYTES`（10 MiB） |
| `too_many_files` | 单目录待传数 | `GROUPSYNC_MAX_BATCH_FILES`（500） |
| `file_burst` | 窗口内新增数 | `GROUPSYNC_MAX_BURST_FILES`（200） |
| `batch_too_large` | 单目录累计字节 | `GROUPSYNC_MAX_BATCH_BYTES`（100 MiB） |

未知 `reason` 必须**保留该项**（退化为「需要人工确认后才会同步」），否则服务端
新增原因就会让文件静默卡住。

**挂起期间文件不会进 UFS**，因此下行同步也永远拉不到——这是「交付物少了文件」
的根因之一，UI 必须能展示并处理它。

**`revision` 是乐观锁，不是版本号**：它是这批文件快照的 SHA256（key + size + mtime +
generation）。resolve 返回 **409**（`ErrReviewChanged`）表示集合已变（用户查看期间
agent 又写了文件），客户端应**刷新列表让用户重新决定**，不能重试旧列表。其余错误码：
400（`action` 非法或缺字段）、503（文件同步未启用 / worker 未就绪，重试无用）。

**`ignore` 的语义是「写进基线」，不是删除**：文件仍在 workspace，之后即使内容再变也要
等下一条新改动才重新进入候选（服务端只对「当前快照」放行）。

**有一条失效通知，但不是数据通道**：`todo.changed`（`FormDelta`，`Persist: false`，
信封 `{user_id, group_id}`，**无 turn**）。新挂起项出现（`op: created`）与拍板完成
（`op: resolved`）、文件删除导致挂起项自动消失（`op: removed`）时由
`workers/groupsync/control.go:notifyTodoChanged` 广播。
payload 只保证 `op`，其余键（`review_id`/`path`/`reason`/`turn_id`）客户端必须能缺失。

`local-files.sync_state` 的 `synced` 必须有有效上传快照支持；历史基线和忽略的
未上传版本为 `unsynced`（仍可有 `sync_included: true`）。**SPBF 有意不读该字段**
（[#123](https://<gitea-host>/dever/super_partyb-flutter/issues/123) 定案
`status/not-doing`）：它**没有事件**（`todo.changed` 只保证 `op`），只在
`GET .../workspace-sync/local-files` 里逐文件返回；「拍板后传没传」由「待办项消失 +
文件随后出现在 UFS 清单」间接回答。重评估触发：出现「点了同步长时间没下文」的实际投诉，
或服务端把上传进度 / `sync_state` 事件化。

- 它**只表示「你手上的清单过期了」**：客户端收到后重拉 GET，**不得**从事件推导
  列表或计数；断线丢失只是晚一轮轮询。
- 群级通知（`user_id` + `group_id`），与本文件其它 turn 级事件不同，**不能**当
  断线续传游标（不落库，用它做 `Last-Event-ID` 会回放查空、丢掉窗口内的事件）。
- webapp 与 SPBF 都已接入：`ChatStreamController` 按事件类型把它挡在缓冲与游标
  之外，推到 `todoChanges` 通道（`TodoChange`：`op` 未知不丢、可选键缺失照常
  送达、`matchesGroup` / `matchesAnyGroup` 提供「缺失即保守刷新」判据）；两端
  `todoChangesProvider` 用 `ensureConnected()` 复用同一条 user 级 SSE，设置页的
  待确认同步项区块收到即合并重拉（400ms 窗口），**15 秒轮询保留作兜底**——事件
  Transient，丢了只是晚一轮。

客户端落点：`spb_models`（`WorkspaceSyncReview` / `WorkspaceSyncReviewsPage`）→
`spb_api`（`listWorkspaceSyncReviews` / `resolveWorkspaceSyncReview`）→
`spb_domain`（`collectWorkspaceSyncReviews`，跨 group 聚合，4 路并发、单 group 失败
不影响其余项；`TodoChange` 是 `todo.changed` 的归一化载荷，只是失效通知；
`SyncTodoFeed` / `sync_todo.dart` 是单 group 的取数与待办纯逻辑）→ `spb_features`
（两个消费面，各自注入数据与动作：`WorkspaceSyncReviewsSection` 住设置页
「交付物同步」标签（跨 group 范围），`WorkspaceSyncTodoSection` 住对话页待办面板
的「工作区待处理」分区（本 group），无待确认项时整块不渲染）。

**有意不做**（[#122](https://<gitea-host>/dever/super_partyb-flutter/issues/122)，
`status/not-doing`）：交付物（文件）面板内**不再**增挂第三处待确认卡。数据、动作、
计数、`todo.changed` 失效通知已齐，两处落点只是同一份 `SyncTodoFeed` 的视图；
挂起项**不在** UFS 里（服务端挂起期间不上传），塞进文件清单会让「有/没有」出现第二种
解释，且 `409 → stale`、动作失败提示、「显示更多」会长出第二套实现。重评估触发：出现
「打开交付物面板发现文件没出现、不知道去哪看」实测反馈；或 webapp 把 `WorkspaceSyncReviews`
从文件面板移走。

待办徽标**不合并计数**：确认卡阻塞对话、同步事项不阻塞，相加会虚报「有多少事
在等我」，故显示 `3+1`（判据见 `spb_domain/src/sync_todo.dart` 的
`todoBadgeLabel`，与 webapp 同一套）。

### 独立额度服务拒绝（2026-11）

启用远程额度后，准入沿用裸 JSON 错误结构：`quota_exceeded`（HTTP 429，用户或 Group 的任一资源超限）、`quota_no_entitlement`（HTTP 429，无可用权益）、`quota_account_disabled`（HTTP 403，额度账户或 IdP 用户停用）。直接准入响应可带 `reason_code`、`scope`、`metric`、`period`、`used`、`limit`；客户端不能再一律提示“等待本群日额度重置”。远程服务不可用或采集 revision 未追平沿用 `token_quota_unavailable`（HTTP 503）。

执行中的 turn 沿用 SSE `error.code=quota_exceeded`，额外携带 `reason_code`、`scope`、`metric`，展示服务端 message；不新增 SSE 事件类型。周期检查发现停用/超额会取消当前 turn，`quota_unavailable` 表示暂时无法核验。

## 站内通知契约（PWA / SPBF 共用）

真源：`super_partyb/apps/go-api/internal/notices/store.go` 与 `internal/notify/matrix.go`。

| 操作 | 契约 |
|---|---|
| `GET /me/notices?limit=200` | `{notices, unread}`；按 `updated_at DESC, id DESC`，最多 200 条；已读与未读均返回 |
| `GET /me/notices/unread-count` | `{unread}`，仅作角标；数量不变不能证明内容未变 |
| `POST /me/notices/read` | `{ids:[...]}` 或 `{all:true}`；`{updated, missing?}`；404 表示记录失效，重新刷新 |

DTO 保持 snake_case：`id, kind, severity, title, body, data, group_id, created_at, updated_at, read_at`。
`kind` 未知仍展示；深链取 `data.group_id`，其次 `group_id`，路径段必须转义。
服务端复用 ID 时更新 `updated_at` 并清空 `read_at`，故客户端按 ID + 版本判重。
确认卡 `data.expires_at` 仅表示卡片失效，不能用来删除历史通知。
展示/关闭/导航不自动已读；显式 ack 的唯一真源是服务端 `read_at`。
平台机制与实现边界见 §6.99，通知接口不改变聊天 SSE 契约。

维护时运行：

```bash
# 在 super_partyb/apps/go-api
UPDATE_NOTIFICATION_CONTRACT=1 go test ./internal/notices -run TestClientNotificationContract
# 在 super_partyb-flutter
bash tools/sync_notification_contract.sh
(cd packages/spb_models && dart test test/notification_contract_test.dart)
# 在 super_partyb/apps/webapp
pnpm exec vitest run src/lib/notices.test.ts
```

Go 测试由真实 DTO/能力矩阵生成 `docs/notification-contract.json`，PWA 直接读取，
SPBF 的 `packages/spb_models/fixtures/notification-contract.json` 为离线 CI 副本。
新增通知类型只改服务端类型/文案，客户端无需再增加专用发通知分支。
