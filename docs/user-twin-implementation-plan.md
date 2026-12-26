# 用户孪生（Twin）客户端实施计划

状态：**P0–P4 已实现并有自动化验证（2026-12，issue #136）；真机/交互验收未做**。
契约见 [api-contract.md §5.2.4](api-contract.md)，服务端真源在
`super_partyb/apps/go-api/internal/twin/` 与 `internal/server/twin_http.go`。

已落地：`spb_models` 的 twin 契约与偏好两字段、`spb_api` 的 `TwinApi`、
`spb_domain` 的筛选/门控/表单校验/错误文案、`spb_features` 的四标签页
（探索 / 画像 / 关注 / 委托），以及两端 provider / `/twin` 路由 / 设置页
`onOpenTwin` 入口。自动化证据见 §4 各切片与 §5 门禁命令；**未做**：真机与
人工交互验收（`available` 开关的实际观感、小屏布局、日期选择器交互）。

## 1. 现状

| 面 | 状态 |
|---|---|
| 服务端 | `/me/twin/*` 16 个 REST 端点 + `/me/preferences` 的 `twin_push_enabled` / `twin_push_available` 已实现；首版**无 SSE** |
| Webapp | 设置页三张卡：`TwinExplorationPanel`（收件箱 + 决策）、`TwinPanel`（开关 / 推送 / 软偏好 / watch / 画像 / 经历）、`TwinDelegationPanel`（委托 + 审计） |
| Flutter | 无。`packages/spb_models/lib/src/user_preferences.dart` 也没有 `twin_push_enabled` 字段 |

## 2. 契约要点（客户端必须照做的部分）

全文见 [api-contract.md §5.2.4](api-contract.md)，这里只列会写错的地方：

1. **前缀是 `/me/twin/*`，不是 `/api/me/twin/*`**。同 `/me/preferences`（`chat_api.dart`
   已记录过这个坑）。路由组带 `denyAPIKeys`：API Key 403。
2. **可用性由服务端下发**：`available`（探索，随 `TWIN_EXPLORATION_ENABLED`，默认关）、
   `send_enabled`（委托发送）、`twin_push_available`。客户端不得自行推断；
   `available=false` 时保留卡片、只读空态 + 说明，拨开关不假装成功。
3. **错误体是 `{"error":"…"}`**，`message` 恒为 `HTTP 4xx`；要展示文案必须从 body
   提取（同 `GroupSettingsUseCase` 的 `_errorDetail`）。
4. **`limit` 非正整数是 400**（不是静默回落），客户端不传非法值。
5. **`expires_at` 对委托必填**且必须晚于当前时间（RFC3339 或服务端 ISO 都接受）；
   对 watch 可省略（缺省 30 天）。watch 的 `cadence_seconds` 被服务端夹到
   60–86400（缺省 3600）——客户端先校验再提交，不把夹取当校验。
6. **写操作幂等**：`DELETE` 画像项/经历/委托重放 200；`POST watch` 对同 topic 的
   活跃 watch 回既有项并带 `existing=true`（UI 要提示「已存在」而不是新增一行）。
7. **`decision=continue` 只在 `trial_ready` 时带 `target_group_id`**；服务端会向该
   群入队一条 system 交接消息。`dismiss` 不带。
8. **枚举宽容未知值**：探索 9 态、画像 `kind` 4 值、审计 `outcome` 5 值。未知值
   保留原字符串 + 显示兜底文案，不做 `switch` 穷尽断言（否则服务端加状态即崩）。
9. **`trigger_config` / `conditions` / `detail_json` 是透传 JSON**：只读已知子字段
   （如 `stop.expires_at`、`cadence.initial_seconds`），不解析内部 ID，不渲染
   `detail_json` 原文。
10. **无 SSE**：首版拉取 + 手动刷新（对应 webapp 的 refresh 按钮），**不**做定时
    轮询、不接 SSE、不接推送事件。

## 3. 分层落点

依赖方向遵守 AGENTS §3：`spb_models` → `spb_api` → `spb_domain` → `spb_features` → `apps`。

### 3.1 `spb_models`：`lib/src/twin.dart`（新，`spb_models.dart` 导出）

手写契约（§6.2，禁 codegen），全部 snake_case 直读，缺字段回落默认值：

| 类 | 关键字段 |
|---|---|
| `TwinSettings` | `available` / `enabled` / `dailyLimit` / `activeLimit` |
| `TwinEvidence` | `id` / `kind` / `title?` / `text?` / `url?` / `at?` / `unavailable?` |
| `TwinVariant` | `id` / `status` / `agentName?` / `resultSummary?` / `tokenUsed` / `error?` / 时间戳 |
| `TwinExploration` | `id` / `question` / `reason` / `deliverable` / `status` / `topicKey` / `agentName?` / `explorationGroupId?` / `handedOffGroupId?` / `stepCount` / `tokenUsed` / `budgetLimit` / `lastError?` / `evidence[]` / `variants[]` / 时间戳 |
| `TwinDecisionResult` | `id` / `status` / `handedOffGroupId?` / `handedOffTurnId?` / `decisionFeedbackId?` |
| `TwinProfileItem` | `id` / `kind` / `topicKey?` / `value` / `confidence` / `evidenceQuote` / `sourceTurnId?` / `evidenceCount` / 时间戳 |
| `TwinEpisode` | `id` / `situation` / `choice` / `reason?` / `outcome?` / `occurredAt` / `evidenceQuote` / `sourceTurnId?` / `confidence` |
| `TwinWatch` | `id` / `explorationId` / `topicKey` / `groupId` / `agentId?` / `triggerType` / `triggerConfig`(Map) / `nextFireAt?` / `status` / `existing` |
| `TwinDelegation` | `id` / `domain` / `action` / `channel` / `conditions`(Map?) / `scopeGroupId?` / `expiresAt` / `status` / `basisRef` / `version` / 时间戳 |
| `TwinDelegationPage` | `items` / `available` / `sendEnabled` / `disclosure?`(`version`/`text`) |
| `TwinAuditEntry` | `id` / `delegationId?` / `disclosureVersion` / `domain` / `action` / `channel` / `targetRef?` / `outcome` / `reason?` / 时间戳 |
| `AutonomyPreference` | `id` / `scope`(`type`/`groupId?`) / `subject`(`workKind`/`targetKey`) / `dimension` / `direction` / `strength` / `status` / `evidenceCount` / `updatedAt` |

同文件或独立文件给出**状态闭集常量**（`kTwinStatusProposed` 等），供页面与校验共用；
未知值不报错。数值字段容错：`confidence` / `strength` 允许 int 与 double。

### 3.2 `spb_models`：`user_preferences.dart`（改）

新增 `twinPushEnabled`（默认 false，缺省关）与 `twinPushAvailable`（默认 **true**，
与 `goalDiscoveryAvailable` 同取向：响应缺失时按可用处理，避免加载中闪「已停用」）。
解析 `json['twin_push_enabled'] == true` / `json['twin_push_available'] != false`。

### 3.3 `spb_api`：`lib/src/twin_api.dart`（新，`spb_api.dart` 导出）

16 个方法一一对应端点，风格照 `memory_api.dart`（`Dio` + `unwrapItems` +
`_toSpbError`，类文档写明端点表、`/me` 前缀与错误体提取）。方法名建议：
`getSettings` / `setEnabled` / `listExplorations` / `getExploration` /
`decideExploration` / `createWatch` / `listWatches` / `archiveWatch` /
`listProfileItems` / `archiveProfileItem` / `listEpisodes` / `archiveEpisode` /
`listDelegations` / `createDelegation` / `revokeDelegation` / `listAudit`，
外加 `listAutonomyPreferences`（`/me/autonomy/preferences`，只读）。

`chat_api.dart` 的 `updatePreferences` 增可选 `bool? twinPushEnabled`（只提交该键）。

### 3.4 `spb_domain`：`lib/src/twin.dart`（新，纯 Dart，无 Flutter）

只放能纯单测的规则，不放 UI：

- `TwinExplorationFilter`（`all` / `pending` / `running` / `done`）与状态→分组映射，
  未知状态归 `all` 可见；
- 状态→中文文案映射（含未知值兜底）；
- `canContinueTrial(TwinExploration)`：`trial_ready` 才需要选目标群；
- 表单校验：`validateWatchInput`（cadence 60–86400 或空、目标群必选）、
  `validateDelegationInput`（`domain`/`action`/`channel` 小写短标识 ≤64 且非通配、
  `basisRef` 1–200、`expiresAt` 必须未来、`conditions` ≤20 键且可 JSON 编码）、
  与 Go `normalizeDelegationField` / `normalizeConditions` 同口径；
- 错误文案提取（`error` / `message` 兜底），与 `GroupSettingsUseCase` 同源。

### 3.5 `spb_features`：`lib/src/twin/`（新）

页面只收回调、不碰 HTTP（同 `MemoryPage` / `HabitsPage` 的取向）：

| 文件 | 内容 |
|---|---|
| `twin_page.dart` | 整页骨架：Tab 或分段（探索 / 画像与经历 / 关注 / 委托与审计）+ 顶部可用性横幅 + 手动刷新 |
| `twin_exploration_panel.dart` | 筛选 chip（带计数）+ 列表 + 详情（问题/理由/交付物/证据/变体/用量）+ 继续/忽略 |
| `twin_profile_panel.dart` | 画像项列表（按 kind 筛选、归档）+ 经历列表（归档） |
| `twin_watch_panel.dart` | watch 列表（cadence/expires/next_fire_at/状态/归档）+ 新建表单 |
| `twin_delegation_panel.dart` | 委托列表（撤销）+ 新建表单（含 disclosure 文案）+ 审计列表 |
| `twin_settings_card.dart` | 探索开关 + 结果推送开关 + 预算展示 + 软偏好只读列表 |

文案硬编码中文（§6.12）。字号走 `SpbType` 令牌（`check_type_tokens.sh`），小字不叠
透明度（§6.118.3）。写操作失败**保留**原状态并显示错误，不做本地假删。

### 3.6 `apps/*`（两端都要接）

- `providers/api_providers.dart`（或同层新文件）：`twinApiProvider`；
- `pages/twin/twin_host_page.dart`：把 `TwinApi` 翻成页面回调，错误翻译在宿主；
- `routing/route_paths.dart`：`static const twin = '/twin'`（与 `habits`/`memories`
  同挂载层级，理由同它们：对话衍生的管理视图）；
- `router.dart`：注册 `/twin` → `TwinHostPage`；
- `SettingsPage`：新增 `onOpenTwin` 回调 + 入口卡片（与 `onOpenMyTurns` /
  `onOpenNoticeCenter` 同分工：页面只收集意图，不导航）。两端构造点必须同时传
  （`check_wiring_parity.sh` 会比对具名参数集合，缺一端即红）。

## 4. 切片顺序与每片验收

**P0 契约 + 模型 + API（无 UI）**

- `spb_models/lib/src/twin.dart` + `user_preferences.dart` 两字段；
- `spb_api/lib/src/twin_api.dart` + `updatePreferences(twinPushEnabled:)`；
- 测试：模型解析（含缺字段、未知枚举、int/double 容错、`conditions`/`trigger_config`
  为 null 或对象）、`twin_api_test` 逐端点断言**路径与查询串**（重点断言 `/me/twin/…`
  而非 `/api/me/…`、`limit` 只在传入时出现、DELETE 幂等不报错）、偏好两字段读写。
- 验收：`(cd packages/spb_models && dart test)`、`(cd packages/spb_api && dart test)`、
  `dart analyze .`。

**P1 领域规则**

- `spb_domain/lib/src/twin.dart` + 测试（分组/文案/未知状态/两类表单校验边界：
  cadence 59/60/86400/86401、`expires_at` 过去/未来、`basisRef` 0/200/201、
  通配 `*`/`all`/`全部`、`conditions` 21 键、非法 JSON）。

**P2 页面骨架 + 开关与推送（最小可用）**

- `TwinPage` + `TwinSettingsCard`：探索开关、推送开关、预算、软偏好只读；
- `available=false` 时只读空态；拨动失败回滚并显示错误；
- 两端装配（provider / 路由 / 设置入口 / 宿主页）；
- 测试：widget 测试覆盖「可用 / 不可用 / 拨动失败回滚 / 推送不可用置灰」四态；
  两端 router 测试各一条进入 `/twin` 的用例。

**P3 探索收件箱与决策**

- 筛选 chip 计数、列表、详情（证据 / 变体 / 用量）、`continue`（`trial_ready` 需选
  目标群，用现有活跃群列表）/ `dismiss`；
- 测试：决策请求体只在 `trial_ready + continue` 时带 `target_group_id`；写后刷新
  列表与详情；失败不假删。

**P4 画像 / 经历 / 关注 / 委托 + 审计**

- 画像项与经历的归档（二次确认）、watch 新建（含 `existing=true` 提示）、委托
  新建与撤销（`send_enabled=false` 时表单置灰并说明）、审计列表；
- 测试：表单校验与领域层同口径；`available=false` 时委托表单与撤销按钮禁用；
  时间显示统一本地时区且对缺失值显示 `—`。

每片独立提交，提交信息用 Conventional Commits（`feat(models): …`、
`feat(api): …`、`feat(features): …`），scope 用包名。

## 5. 门禁

```bash
dart analyze .
dart format .
(cd packages/spb_models && dart test)
(cd packages/spb_api && dart test)
(cd packages/spb_domain && dart test)
(cd packages/spb_features && flutter test)
(cd apps/spb_desktop && flutter test)
(cd apps/spb_mobile && flutter test)
(set -e; for f in tools/check_*.sh; do bash "$f"; done)
```

重点相关守卫：`check_layering.sh`（模型/API/领域不得 import Flutter）、
`check_wiring_parity.sh`（两端 `SettingsPage` 具名参数一致）、`check_type_tokens.sh`、
`check_silent_catches.sh`、`check_dollar_paren.sh`、`check_agents_refs.sh`（改
`api-contract.md` 后重跑）、`check_agents_size.sh`。

## 6. 有意不做

| 不做 | 依据 |
|---|---|
| SSE / 轮询 / 推送事件 | 服务端首版无 SSE；轮询会白烧配额，刷新按钮 + 进入页面拉取即可 |
| 编辑软偏好 | 服务端把它当投影视图（来源是对话反馈与使用信号），webapp 也只读 |
| 客户端自算 `available` / 预算 | 部署开关与自适应日限只在服务端，自算必然漂移 |
| 展示 `detail_json` / 内部 ID | 审计与证据只渲染已结构化的字段 |
| 在设置页内嵌三张卡 | 体量与 `memory` / `habits` 相当；独立页 + 设置入口更符合现有信息架构（webapp 内嵌是因为它没有二级设置页） |
| 自动工作（`/me/autonomy/*` 反馈提交） | 与孪生探索是不同授权域；本计划只读 `/me/autonomy/preferences` |

## 7. 待确认（实施前需问服务端 / 产品）

1. `TwinExplorationPanel` 的 `continue` 在 `proposed` 状态下是否需要选目标群
   （Go 只在 `trial_ready` 时用到 `target_group_id`，webapp 也只在 `trial_ready` 传）；
2. 画像项 `kind` 的中文文案是否由服务端下发（当前 webapp 在前端 i18n；Flutter 侧
   需硬编码 4 个词，若服务端要统一则应改为下发 `label`）；
3. 是否需要把 `twin_exploration` 群从对话列表里隐藏（服务端已在通知/重试推送里
   跳过；客户端列表当前不区分 `groupKind`）——这是独立议题，不在本计划内。
