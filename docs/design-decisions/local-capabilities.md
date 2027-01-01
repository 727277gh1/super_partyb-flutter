# 本地能力、技能与 PartyB pigo 调用桥接设计

状态（2026-12）：首批闭集桥接已在 PartyB Go API、`skills/partyb` 和 Flutter 桌面/移动客户端接线；本地自动化测试覆盖协议组件与模拟设备流程。**未部署，且没有 Linux/macOS/Windows/Android/iOS GUI 真机验收证据**。Go API 契约真源为姊妹仓 `super_partyb/apps/go-api/docs/local-capability-device-call-protocol.md`，Flutter 镜像为[API 契约](../api-contract.md) §5.2.3。本文件早期能力盘点与设计讨论反映实现前基线，当前实现状态、边界和真机矩阵见[§11](#11-当前实现状态与平台验收矩阵)；不得把早期“尚未接通”描述当成当前状态。

编号：§6.122 本地能力桥接（实现及安全边界）；索引见[设计决策索引](README.md)。两端协议以 Go API 真源为准。

## 1. 目标与范围

让 PartyB 服务端的 pigo 在用户授权后，调用指定用户设备上的本地能力，并把实际结果返回给当前 turn。调用入口采用 **PartyB 中配置的技能**：技能描述何时调用、使用哪些结构化参数，并通过 PartyB 平台 API 创建设备指令；SPBF 负责领取、校验、向用户确认、执行与回执。技能配置本身不提供设备通道，也不授予本机权限。

**首批已实现的端到端能力闭集**是：打开经严格校验的 `https` 网页、打开 SPBF 搜索页并预填查询词、打开设置页（只导航）。这些动作验证「对话 → 技能 → 设备 → 原 turn」调用闭环；授权目录有界只读文本仍是后续候选，不属于首批。客户端须在前台主动领取；不承诺移动端后台唤醒。

职责分层：

- **技能**描述何时调用、参数组织和成功判据；技能本身不授予权限。LLM 是否选择技能受提示内容和模型决策影响；若产品要求确定性触发，需另加服务端明确的工具/路由规则。
- **能力协议**承载调用归属、授权、结果和生命周期；由 PartyB 服务端契约确定。
- **本地执行器**在 SPBF 或后续 Companion 中执行，并在执行时重新校验能力和授权。

通用 shell、任意应用启动、写入/删除、本地模型和离线 Agent 不属于首批。

SPBF 内部操作（如打开设置页、返回、重录）已由客户端的**有限语音命令闭集**调用现有导航和业务用例，详见[语音输入设计 §6.121](platform.md#6121-桌面录音模板唤醒本地-mfccdtw后端-asr-回填草稿)；这不属于服务端 pigo→设备桥接。语音指令仍由后端 ASR 转写，只是命令分派在客户端完成；听写内容不作为命令，只有显式进入命令模式后唯一命中的指令才执行，「发送」与敏感操作不开放。

## 2. 已核实事实与项目边界

| 范围 | 已核实事实 | 设计影响 |
|---|---|---|
| PartyB 技能 | `skills/partyb` 已有通过平台 API 调用服务端功能的脚本模式 | 可评估复用技能脚本作为首阶段入口 |
| pigo 隔离 | pigo 调用显式使用 `--no-plugins`；见姊妹仓库 `apps/go-api/internal/chatexec/pigo_invocation.go` | 本地能力桥接不应以解除插件隔离为前提 |
| pigo 出网 | 平台出口由 `EgressPlatformEndpoint` 等规则控制；服务端请求使用受控身份上下文。审计头等字段是否注入取决于配置；见姊妹仓库 `apps/go-api/internal/chatexec/pigo_egress_proxy.go` | 新 API 路由和认证方式须由 PartyB 实现方核对出口规则，不能假设技能脚本天然可访问 |
| SPBF 分层 | 平台能力在 `spb_platform`，两端 app 负责装配；实时流使用 SSE | 可复用现有分层；通知可以用 SSE，但调用状态须有可查询的服务端真源 |
| 当前契约 | PartyB Go API 已实现持久调用、设备凭据认证与回执查询；Flutter 镜像见 `docs/api-contract.md` §5.2.3 | Go API 为字段、认证、scope 与状态真源；本地实现状态见 §11 |
| 移动端能力 | `NoopDesktopCapabilities` 表示当前桌面专属接口在移动端可为空 | 不据此推断移动端不支持其他本地能力；逐项核实平台实现 |

### 2.1 跨项目依赖

本方案依赖 PartyB 服务端参与设备绑定、调用中转和结果回执；仅修改 Flutter 无法让服务端 pigo 获得设备执行结果。当前 Go API 已形成正式契约并在代码中实现，Flutter 客户端按该契约镜像；字段、认证、scope 和状态以服务端文档为准。仍需通过本地自动化验收和逐平台 GUI 验收验证实现，不代表已部署生产。

### 2.2 SPBF 客户端本地能力盘点

以下按 Flutter app、`spb_platform`、原生宿主和当前真实调用点盘点。**本表是实现前能力基线，描述平台现有业务能力，不表示全部能力都对本地技能开放**；当前三项首批能力的生产代码接线见 §11。桌面/移动列标为“待实机核验”的行为仍不得仅凭插件依赖视为 GUI 真机通过。表中“数据方向”描述能力自身可能读取或送出的数据，而非 PartyB 本地能力桥接已经发生。

| 能力面 | Desktop（Linux/macOS/Windows） | Mobile（Android/iOS） | 权限与生命周期 | 数据方向 | 分类与当前状态 |
|---|---|---|---|---|---|
| 应用内导航：设置页 | 有现成设置路由及 app 导航回调；桌面端快速输入会切路由，草稿可能需用户确认 | 有现成设置路由；从快速输入页 push，返回时保留草稿 | 需 app 已启动且在前台；不需系统权限 | 只改变当前 UI，不读出或回传设置值 | **可桥接候选**：固定 `app.open_settings` 导航；没有接入本地能力执行器 |
| 应用内导航：搜索页 | 搜索路由及页面已存在；页面不接收预填 query 参数 | 搜索路由及页面已存在；页面不接收预填 query 参数 | 前台导航，不需系统权限 | 导航本身不回传数据；用户提交搜索后由 `SearchPage` 调用 PartyB `searchMyTurns`，结果是服务端消息命中，不是本地索引 | **可桥接候选但需 query 接线**：`app.open_search` 只能表达导航/预填；搜索结果回传 LLM 是另一项数据访问能力 |
| 打开外部 HTTPS URL | 已有 `spawnSystemOpen` 分派至 Linux `xdg-open`、macOS `open`、Windows `rundll32`；`SystemUrlOpener` 再拒绝非 HTTPS，但未注入生产 app | 多个现有页面通过 `url_launcher` 以 external application 启动；没有供本地能力使用的统一移动 handler | 前台、由系统外部程序处理；不能证明浏览器实际呈现网页；应逐次显示 URL 并确认 | 只把 URL 交系统，不读取网页内容；URL query 可能含敏感值，日志不得记录完整 URL | **首批可桥接候选**：客户端固定 HTTPS 校验；当前只有桌面适配器组件，移动 URL 能力是页面内调用，不是桥接接线 |
| 桌面窗口、托盘、快捷键、开机自启 | 桌面实现提供主窗口/隐藏/显示、托盘、全局 `Alt+Space` 与 `Alt+Shift+Space`、自启配置、关窗隐藏及退出；托盘/快捷键可因桌面环境占用或插件失败不可用；“设置/悬浮窗”是单个原生窗口的不同路由/形态，不是独立 OS 窗口 | 不提供桌面 `DesktopCapabilities`（注入 `NoopDesktopCapabilities`）；Android 有桌面小组件与快捷设置 tile 作为前台入口 | 桌面须 app/宿主存活，热键可能冲突；自启/窗口策略是用户偏好；Android widget/tile 只唤起 app | 控制窗口状态；不返回本地内容 | **需新增窄化的显式 UX 接线**；不得让模型静默改变自启、关窗策略、快捷键或退出应用 |
| 文件选择、附件与拖放 | 文件选择及 `desktop_drop`；悬浮输入支持附件；用户提交后内容上传服务端 | Android/iOS 文件选择器可选附件；`desktop_drop` 不支持，注入空实现 | 系统选择器由用户发起并选择文件；app 前台；文件读取可能失败/文件可能变化 | 本机文件内容经聊天提交上传；不是只在本地处理 | **已有用户主动输入功能，不可作为远程任意文件读取**；如需桥接必须有单独 picker 确认与内容回传范围 |
| 剪贴板文本/文件 | Flutter 文本剪贴板；Windows、macOS、Linux 有原生读取剪贴板文件通道，文件内容读入后可作为附件上传 | Android QuickCapture 专用入口可在登录/解锁后、页面获得焦点时读取一次**文本**剪贴板；不通过 URI 隐式取文件；iOS 未见自定义剪贴板文件通道；Flutter 文本复制可用 | 依系统剪贴板策略；移动端读需明确入口和焦点；桌面剪贴板读取可能读出用户当前私有文件 | 读取是本地数据采集；提交附件/文本时会发往服务端；复制则写本地剪贴板 | **默认不开放给技能**：尤其不得在后台读取、覆盖剪贴板或静默回传内容 |
| 目录授权、文件打开/定位、交付物同步 | 有用户启动的目录选择器；`openFile`、`revealPath` 只对应用管理/已下载路径由 UI 调用；桌面同步目录由用户选择 | 没有通用目录选择器/`openFile`/`revealPath`；同步文件位于 app 私有支持目录，交付物落地到固定目录 | 目录选择需用户系统对话框；app 沙箱/系统文件管理器限制因 OS 不同；需要路径授权、撤销及链接/路径穿越防护 | 同步/下载是服务端 → 本地；打开文件可能把内容交给系统默认程序；当前没有任意路径给技能的 API | **有界扩展候选而非首批**：需设计用户选择范围、目录凭据和真实 OS 权限后单独评审 |
| 媒体预览、播放与下载 | 对应用管理的 UFS/Agent 文件提供下载、预览和媒体播放/外部打开；不是扫描任意磁盘 | 有 app 下载与预览路径；保存到 app 私有支持目录；部分外部 URL 用 `url_launcher` | 由用户进入预览/下载操作；媒体播放受 app 前台与系统音频焦点影响 | 内容从 UFS/PartyB 下载到本地；预览可读取文件；不构成可泛化的本地文件访问 | **已有面向应用文件的业务动作**；不可据此扩大为技能任意读/写/删文件 |
| 诊断报告导出与本地状态 | 桌面可由用户打开保存对话框导出诊断文本；两端使用应用本地 SQLite/preferences 与缓存，令牌走 secure storage | 诊断另存为当前 unsupported；有 app 私有数据库/偏好、Android Keystore/iOS Keychain 令牌存储 | 导出由用户点选并选择目标；本地数据库/secure storage 受 OS app sandbox 保护 | 导出报告写本地文件；诊断文本可能含版本、环境和日志；状态/令牌不得暴露给技能 | **仅保留 app 内/用户发起操作**；没有受支持的远程读取本地存储接口 |
| OS 通知与后台任务 | 可显示本地系统通知；不提供常驻的本地调用后台 worker | Android/iOS 可显示本地通知并需受 OS 权限/设置控制；Android `WorkManager` 约 15 分钟周期轮询通知，不是 FCM；iOS 没有该后台调度器 | 通知呈现受权限和系统策略控制；Android 周期任务非准时；iOS 后台受系统冻结/终止 | 通知正文/状态来自服务端 notice；worker 只查通知，不处理本地能力命令 | **不等于设备执行通道**：不可承诺后台唤醒/执行；首批只支持 app 前台在线 |
| 语音/麦克风与本地语音命令 | 麦克风录音、唤醒模板匹配；显式语音命令闭集可本地分派设置/返回/重录/取消 | 有同类入口，但唤醒监听只在前台；系统麦克风权限、前后台和音频中断限制生效；Android widget 可请求进入命令模式 | 录音需用户授权/显式开启；移动后台会停止采集；重启默认不自动开麦，自动恢复需用户选择 | 音频由客户端上传 `/api/speech/transcriptions` 做 ASR；转写正文回客户端；不是离线完整语音识别，也不是 PartyB 技能本地调用 | **不作为远程技能入口**；本地命令只触发有限 app UI 操作，发送消息与敏感操作不开放 |
| 相机扫码与生物识别 | app 注入 `NoopQrScanner` / `UnsupportedBiometricGate`；不提供 | app 为 Android/iOS 接入二维码相机与本机认证；扫码用于登录码流程，生物识别用于 app 解锁 | 相机/生物识别受权限、设备硬件与用户生物凭据影响；必须前台并经系统 UI | QR 文本送认证流程；生物识别仅返回成功/失败状态，不导出模板/图像 | **认证专用且不可委托技能**：不能由模型代用户扫码/批准权限/解锁 |
| Android 外部分享与快捷入口 | 没有同等系统 share receiver；桌面拖放/快捷键是不同入口 | Android 原生 `QuickCaptureActivity` 接受文本、文件分享和选中文字；有桌面小组件与 Quick Settings tile；iOS Runner 未见自定义 share extension/receiver | 都由用户从系统 UI 明确触发；文件以限额方式复制到临时缓存；不是后台被动监听 | 接收的文本/文件成为草稿，需用户检查并显式提交才会送出 | **已有用户主动入口，不是技能控制面**；不得静默提交/读取外部 app 内容 |

当前最适合通过受限闭集桥接验证的是固定 HTTPS 外开与两个应用内导航；搜索 query 预填仍要新增导航参数。用户已主动触发的文件选择、分享、剪贴板、相机、麦克风、诊断导出和媒体操作都有独立的数据/权限语义，不能仅因 app 已有 UI 或插件而被视为可供模型调用。桌面能力不自动推导为 Android/iOS 支持；移动端前台、系统授权与 app sandbox 是独立限制。

## 3. 方案比较与当前建议

| 方案 | 主要执行位置 | 适用情形 | 主要成本 |
|---|---|---|---|
| A：SPBF 执行器 | 用户 App 内 | 文件选择、受限读取、打开文件等短任务 | 受 App 生命周期和平台能力限制 |
| B：Companion | 独立本地服务 | 桌面长任务、Git、编译、需要 App 退出后继续的工作 | 安装、升级、进程和权限管理 |
| C：MCP 适配 | 本地 MCP Server，经受控桥接调用 | 已有 MCP 工具需要复用 | MCP 不代替设备绑定、用户授权和恢复语义 |
| D：本地 Agent | 用户设备运行完整 Agent | 多步本地编程或需持续本地推理 | 会话、模型、预算和工具权限均需另行管理 |

这些选项处在不同层次，不必一次选定。当前建议仍是 **A：SPBF 前台执行器**，但端到端第一片不是文件读取，而是「确认后打开 `https` 网页 + 应用内搜索/设置导航」：动作可见、结果简单，不把本地正文送进模型。设备调用闭环稳定后，再评估授权目录有界只读文本；只有出现明确的长任务或工具生态需求时再比较 B/C/D，不预先引入 MQ、工作流平台或 MCP Tasks。

## 4. 候选调用闭环

PartyB 中配置的技能是对话入口与参数组织层，不是设备执行器。技能脚本通过受控 `/open` API，以注入的当前 group/turn 与专属 API Key 创建调用；服务端持久化并校验 owner、目标设备和 direct running turn。SPBF 客户端前台主动领取，在严格校验、逐次用户确认后执行固定 handler，再提交持久回执；技能有界查询同一 call_id，取得包含原 turn_id 的状态并返回当前 pigo turn。代码路径已实现；生产部署与 GUI 真机可用性未在本轮声称。

```mermaid
sequenceDiagram
    participant U as 用户
    participant P as pigo / 当前 turn
    participant S as PartyB 技能
    participant B as PartyB API
    participant F as SPBF 客户端
    participant L as 本机能力
    U->>P: 「打开这个网站」
    P->>S: 选择已配置技能并给出结构化参数
    S->>B: 为当前用户/turn 创建设备调用
    B-->>F: 已有用户 SSE 通知 callId/deviceId（不含动作参数）
    F->>B: 立即领取（恢复/30 秒检查兜底）
    B-->>F: 返回结构化指令
    F->>F: 校验用户、设备、授权、参数并展示确认
    U->>F: 确认 / 拒绝
    F->>L: 执行白名单 handler
    L-->>F: 明确结果或未知结果
    F->>B: 回执
    S->>B: 等待/查询同一调用结果
    B-->>S: 结构化结果
    S-->>P: 返回当前 turn
    P-->>U: 根据实际结果回复
```

PartyB 中配置技能只让 pigo 有机会选择该技能；**不保证模型每次都选中**。若「打开网站」等指令必须稳定触发，需由 PartyB 明确提供工具调用/路由规则，不能把确定性寄托在技能描述上。技能通过受控平台 API 发起调用，不直接连接用户设备；服务端按可信用户、turn 和已绑定设备创建指令。客户端主动领取避免公网入站；现通过已有用户 SSE 发送 `local_capability_available` 持久通知，收到即领取；启动、恢复前台与 SSE 重连立即补查，30 秒检查兜底。事件不能替代可恢复的调用状态。

技能等待设备结果时必须有有限等待与可查询状态。用户拒绝、设备离线、超时、明确失败、结果未知都要分别表达；不能把「已创建指令」说成「本机已执行」。执行结果回到原 turn 的可见范围须在服务端契约中定义；共享群聊若不能满足发起人与其他成员之间的隐私预期，应禁用该能力。

创建、领取、确认、回执与状态查询的正式字段和幂等语义见 Go API 契约及 Flutter §5.2.3；调用关联可信 user、目标 device、direct running turn、能力和参数。幂等键与 payload 摘要由服务端协议固定，payload 冲突不得复用调用。

### 4.1 客户端内核（实现前快照）

> 以下表格与风险清单记录原始内核阶段的状态，已被 §11 当前实现状态取代；其中“尚无生产接线 / 内存账本 / 缺确认 UI”等句子不得作为当前事实引用。保留本节仅用于追溯实现前的安全盘点。

`spb_models` / `spb_domain` 中已有可单测的纯 Dart 组件，但**尚不是生产执行链**：没有 app 实例化 executor，也没有服务端请求通道。

| 位置 | 职责 |
|---|---|
| `packages/spb_models/lib/src/local_capability.dart` | 能力闭集 `LocalCapability`、指令 `LocalCapabilityCommand`、五态回执 `LocalCapabilityResult`（`done` / `failed` / `rejected` / `expired` / `unknown`） |
| `packages/spb_domain/lib/src/local_capability_policy.dart` | 授权集合 `LocalCapabilityGrants`（默认空授权）与参数校验：`https` 限定、拒 userinfo／空白／控制字符／超长，搜索词去空白并限长 |
| `packages/spb_domain/lib/src/local_capability_ledger.dart` | 有界去重账本：重复投递重放原结论、并发重投标记在途、过期不执行 |
| `packages/spb_domain/lib/src/local_capability_intake.dart` | 指令入口：载荷进、回执出。未知能力/缺归属时带指令标识回 `rejected`（否则服务端只能一直重投），连标识都没有才丢弃 |
| `packages/spb_platform/lib/src/local_url_opener.dart` | `system.open_url` 的桌面 handler：复用 `spawnSystemOpen` 的三平台分派，并再拒一次非 `https`；尚无 app 装配或移动端统一 handler |
| `packages/spb_data/lib/src/local_capability_grants_store.dart` | 授权偏好存储：逐项开关、未知标识忽略、`revokeAll`；当前单一全局 key、没有账号/设备命名空间，且无 app/logout 接线 |
| `packages/spb_domain/lib/src/local_capability_executor.dart` | 执行器：归属核对 → 账本 → 校验 → 动作，动作只由宿主注入的 `openUrl` / `openSettings` / `openSearch` 承担 |

首批闭集只有三条，都是候选动作（实际尚未接通桥接）：

| 能力标识 | 参数 | 现有 UI / handler 状态 |
|---|---|---|
| `system.open_url` | `url`：仅 `https`、无 userinfo | 桌面有 unit-tested `SystemUrlOpener`，无生产接线；移动既有页面各自使用 `url_launcher`，无通用 handler |
| `app.open_settings` | 无 | 桌面与移动路由均存在；无 executor callback |
| `app.open_search` | `query`：可选，去空白、限长 | 两端搜索页存在但未接参数预填；搜索本身调用服务端并显示服务端返回的命中，不回传给此能力 |

当前测试验证了部分局部策略，不代表下面风险均已解决：

- 未知能力标识解析为 null，intake 可凭命令标识拒绝，不做模糊匹配；可执行集合由客户端代码固定。
- 当命令与当前用户/设备归属字段均存在且不匹配时，executor 会拒绝；缺失设备身份目前存在失败开放边界（见下列问题）。
- 账本会在当前进程内重放已保存结论并阻止重复执行；`unknown` 的产品/重试语义仍需和服务端契约核对。
- 当前 `app.open_search` 仅可表示导航意图；UI query 预填尚未接线，不读取或回传搜索结果。若要让 LLM 根据 SPBF 搜索结果继续推理，必须新增独立只读查询能力，定义返回字段、数据范围、结果大小和会话可见性。

盘点确认的后续安全修复门槛（不是本节声称已修复的内容）：

1. **生产调用链缺失**：没有服务端 transport、app 生产接线或 handler 调用方；现有组件不可能由对话触发。
2. **确认流程缺失**：没有逐条确认 UI 或授权设置 UI；持久授权 store 尚未接入 app。
3. **设备校验可放过缺失身份**：只有命令 `device_id` 与当前 `deviceId` 都非空时才比较；任一缺失会跳过设备归属比较。`device_id`、`turn_id`、期限不是严格必需。
4. **参数与期限解析宽松**：非法日期可能变成空期限；非 map `args` 变为空 map；多余参数可能忽略；当前时钟恰好等于 `expires_at` 时仍可执行。
5. **账本不提供持久幂等**：只用 command ID，内容不同的同 ID 命令也会命中原记录；进程内容量有限，重启或淘汰后旧命令可能重新执行。
6. **授权存储不隔离也未生效**：偏好 key 为全局 `local_capability_grants`，没有用户/设备 namespace；app 没有实例化 store，登出/切账号未调用 `revokeAll`；异步读改写并发可能让旧值覆盖新授权或撤销。
7. **执行结论超过平台证据**：系统 open 返回 true 只表示系统分派已发起，不能证明浏览器已显示网页；当前成功文案过强。`spawnSystemOpen` 还可能把完整 URL（含 query）写入日志，并把 spawn 异常折成 `false`，与 executor 的 `unknown` 语义不一致。
8. **能力有路由但缺真实 handler**：桌面 opener 是组件而非 app 装配；移动有若干页面级 `url_launcher` 调用，但未统一为受校验 handler；搜索 query 预填没有路由参数接线。

## 5. 必须满足的安全与数据约束

以下是首批实现必须持续满足的安全与数据不变量；具体哪些已有代码与测试证据、哪些仍需 GUI 验收，见 §11。

1. **多重归属校验**：服务端从可信认证上下文确定用户，校验设备和 turn 归属；设备标识不是凭证。本地执行器在执行前重查当前账号、设备会话、能力状态和本地授权。
2. **授权可撤销**：仅访问用户明确授权的目录和能力。登出、切账号、撤销设备或目录授权后，必须阻止尚未开始的旧调用；具体在途任务语义由契约明确。
3. **路径范围受限**：模型不能用任意绝对路径绕过授权目录。须防止路径穿越，并按目标平台验证符号链接、别名和重解析点等行为；字符串前缀检查不构成充分防护。
4. **本地内容是不可信数据**：读取内容可能含有指令，也可能进入服务端和模型上下文。提示词分隔不能替代权限控制；能力白名单、调用限额和敏感日志处理须由服务端与客户端共同设计。
5. **群聊可见性是开工前置问题**：本地结果可能进入当前 turn 或群聊历史。现有方案尚未证明结果可只对发起人可见。实现前须明确谁能看到请求、结果和生成内容；若不能满足用户预期的隐私边界，不应在该场景读取敏感内容。
6. **结果未知不得冒充成功**：应能区分成功、明确失败、用户拒绝、过期/取消以及结果未知等语义。遇到未知结果时不盲目重跑有副作用的操作；具体状态、错误码和重试策略由服务端契约定义。
7. **最小化数据与网络权限**：结果应有界；普通日志不记录敏感正文。维持 pigo 现有沙箱和插件隔离；新增服务端路由按实际需要加入出口允许范围，不授予 pigo 任意用户端点访问权。

## 6. 分发与安全信誉

服务端下发指令、本机执行、结果回传，这个形状与远程控制工具一致；安全产品按行为判定，不按意图判定。所以“会不会被当成恶意软件”是设计约束，不是公关问题。

### 6.1 已观察到的先例

下表是同一形态的现实案例，不是假想：

| 现象 | 触发形状 | 来源 |
|---|---|---|
| Codex 的 Windows 二进制被 Defender 判为 Trojan:Win32/Bearfoos.A!ml | 未签名 CLI，频繁读写文件 | [codex#3207](https://github.com/openai/codex/issues/3207) |
| Codex 的 computer-use 辅助程序被判 Trojan:Win32/ClickFix.DE!MTB | 独立 helper、未签名（Get-AuthenticodeSignature 无结果） | [OpenAI 社区](https://community.openai.com/t/windows-defender-flags-codex-computer-use-helper-as-trojan-win32-clickfix-de-mtb/1385584) |
| Claude Code / Cursor / Codex 常态化触发为人类攻击者写的 EDR 规则 | 解密凭据、枚举凭据库、用系统工具下载、写启动项 | [The Hacker News](https://thehackernews.com/2026/07/ai-coding-agents-found-triggering.html)、[DEV](https://dev.to/zira125/your-coding-agent-is-tripping-edr-alarms-and-the-rules-are-right-3nm2) |
| 一个 Electron Agent 的误报被按根因归档 | 内层未签名二进制、包内脚本启发式、自家 PowerShell spawn 形态、证书信誉门槛、macOS 端点代理 | [orca#23999](https://github.com/stablyai/orca/issues/23999) |
| Windows 11 Smart App Control 直接拦截、SmartScreen 报 unknown publisher、Intune 标记 | 无签名，或签名信誉不足 | 同上 |
| 应用内 relay.js 被判 HEUR:Trojan-Downloader | 包内脚本形态 | [orca#20966](https://github.com/stablyai/orca/issues/20966) |

可读的结论是：命中它的通常不是“读了文件”，而是“未签名二进制 + 子进程 + 编码或拼接的命令行 + 包内脚本 + 后台常驻”这几样叠加。

### 6.2 必须避免的形状

1. **不在已签名主进程之外另起未签名 helper**。这是上表里出现频率最高的根因；确有需要时（§6.5），helper 必须一并签名、公证与发布。
2. **不构造隐藏窗口 + 编码命令行**，也不把多段命令拼成字符串交给 shell；参数以结构化方式传入。
3. **不把可执行脚本放进会被脚本启发式扫到的包内路径**。
4. **首阶段不做常驻守护进程、不做开机自启**。“daemon”在端点安全语境里本身就是被盯的对象。
5. **不做与服务端业务无关的隐藏外连**，也不绕过既有网关与认证。

### 6.3 签名是持续运营，不是一次性动作

- 签名能降低启发式与信誉风险，**但不能推翻签名库或行为判定**；行为分类器命中后，签名本身不构成豁免。
- **EV 证书已不再即时获得 SmartScreen 信誉**，与 OV 一样需要自然积累；不必为“立刻免提示”付溢价。
- **每次重新构建都是新哈希、新的机器学习评估**，所以误报要按版本重复提交（通常需要几个工作日）；企业环境另可申请厂商允许列表。
- macOS 侧需要 Developer ID 签名 + 公证 + hardened runtime；macOS 15 起二进制换位置也会重新触发 Gatekeeper 提示。

### 6.4 让授权记录在操作系统上

- macOS 用系统选择器（NSOpenPanel）取得目录访问，并以 security-scoped bookmark 持久化：这样“哪个目录被授权”由系统记录，而不是应用自报。
- Windows 没有等价机制，只能由应用侧明确展示授权目录、可随时撤销，并在每次有副作用操作前复述具体范围。
- **保留用户可见的执行历史**：何时、哪台设备、哪个目录、属于哪个 turn。这是最直接的“非恶意软件”信号，也是误报申诉时的证据。

### 6.5 换语言不会更安全

- Rust 不降低判定：**未签名 Rust 二进制本身就是已知的机器学习误报类别**（Bearfoos、Wacatac 一类命中在多个项目里重复出现）；Rust 官方论坛与社区都记录了大量同类误报。
- 反过来，已有研究把“改写 Rust 代码”当作规避签名检测的手段——签名层面更难命中，行为与机器学习层面反而更容易被怀疑。
- Rust 的真实价值在别处：低层文件语义（拒绝符号链接与重解析点）、极小可审计体积、内存安全。若将来确实需要“App 退出后仍运行 / 严格路径语义 / 独立隔离”，再评估由已签名 App 调用的 Rust 组件，而不是新增常驻服务。
- 结论：**语言按工程需要选，安全边界靠签名、形状、可见性与授权**。

### 6.6 误报处置属于发布流程

- 每个 release 向 Microsoft 提交误报并跟踪；企业客户另走过去允许列表流程。
- 维护公开说明页与产物哈希清单，便于用户与安全团队核对。
- 出现批量误报时先暂停灰度、定位是哪一个形状，**不要把“让用户自己加白名单”当作解决方案**。

### 6.7 与阶段的关系

- 阶段 1 只在“前台、已签名、无独立 helper”的前提下验证；这一条不成立就不进入阶段 2。
- 若将来做“手机控制电脑”，注意 App Store 对远程桌面类应用的约束（用户自有主机 + 本地/LAN 网络）；当前架构不是那个形态，MVP 不应套用该叙事。

## 7. 环境发现与 Agent 上下文（后续设计）

客户端可在连接、能力变化或授权变化时上报必要的结构化能力状态；PartyB 可按需向本轮 pigo 提供精简摘要。普通聊天不需要每次重新扫描或上传完整软件清单。能力快照只是计划依据，执行时仍须重新检查依赖、授权和前后台状态。

采集应采用字段白名单，不上传环境变量、凭据、无关路径或完整软件清单。设备名、目录标签和错误文本按不可信数据处理；摘要由服务端固定模板生成，不把客户端自由文本拼成运行指令。字段、更新时机、摘要预算和过期策略均待契约与产品需要确定。

## 8. 实现阶段与验收

目标是完成对话端到端闭环。当前代码与验收状态如下；自动测试不替代真实设备操作，未部署状态不等同生产可用。

| 阶段 | 交付 | 当前状态 |
|---|---|---|
| 0：冻结首批范围与调用边界 | 三项能力闭集、可信 owner、direct running turn、逐次确认、前台主动领取 | 已落实；bridge/IM 群聊 fail closed |
| 1：定义 PartyB 权威契约 | 设备注册/轮换/撤销、调用创建/claim/decision/receipt/query/cancel、幂等与期限 | 已落实于 Go API；Flutter `docs/api-contract.md` §5.2.3 镜像，fixture 覆盖 DTO |
| 2：服务端与技能接通 | 持久调用、技能受控 API、同一 call 状态查询返回原 turn | 代码已接通；本地 Go 集成测试覆盖，生产未部署 |
| 3：客户端接线 | 持久凭据/账本、逐次确认 UI、授权撤销、桌面/移动 handler 与 API | 代码已接线；模拟器/自动化证据不能代表真机 GUI 验收 |
| 4：联调验收 | 状态机、超时/恢复/拒绝/隔离/恶意参数与守卫 | 本地自动验收按当前任务执行；各 OS GUI 矩阵见 §11，当前未执行 |
| 5：扩展能力 | 文件授权、Companion、MCP 或本地 Agent | 未开始；不属于首批闭集 |

当前不是“仅有假通道”：Flutter 使用设备专属 credential、持久账本和客户端 coordinator；客户端 handler 依赖注入并在系统派发/导航前逐次确认。异常执行结果可能为 unknown，不自动重跑。执行完成状态只说明固定 handler 的有限结果，不代表网页加载、搜索结果或设置值发生变化。

## 9. 原始待决问题与当前决策

以下是早期设计问题的记录，首批闭集已有决策；状态以本表和 §11 为准。

| 问题 | 当前决策 / 状态 |
|---|---|
| 是否批准 PartyB 新增设备、调用和回执契约 | 已落地于 Go API；以姊妹仓协议文档为真源 |
| PartyB 技能是模型自选，还是需增加确定性工具/路由触发 | 当前由技能供模型选择，不保证确定性触发；未新增路由器 |
| 一个用户有多台在线设备时的目标选择与优先级 | 技能必须使用用户指定/已注册客户端提供的 `device_id`，不猜测或跨设备广播 |
| 请求、结果和生成内容在群聊中的可见范围 | 只接受 `source=direct` 且 channel 为空的客户端 turn；bridge / IM 群聊禁用 |
| 设备绑定、认证 scope、路由和出口允许范围 | 用户登录态管理设备；技能用 API Key + `local_capabilities` scope；设备用独立 credential；pigo egress 只放调用 API 前缀 |
| 每次调用/每 turn 的授权提示与限额 | grants 默认全关、按用户持久化；每次动作仍需完整参数确认；调用有效期、并发上限见 Go 契约 |
| 哪些平台能力可前台执行、后台语义如何处理 | 五个平台均只承诺前台主动领取；GUI 实机矩阵尚未执行，见 §11 |
| 离线、取消、幂等、结果未知、保留期限与错误类别 | 已由 Go 契约定义；`unknown` 不重试，pending/claimed/confirmed 不报告成功 |
| 是否复用现有确认卡 | 本地能力采用专用确认 dialog；不复用聊天待确认动作卡 |
| 是否需要 Companion、MQ、MCP 或持久化工作流 | 首批不引入；超出三项固定能力时另行评审 |

## 10. 方案参考

以下只作为架构参考，不意味着已选型、接入或验证：

- [GitHub self-hosted runners](https://docs.github.com/en/actions/reference/runners/self-hosted-runners)：设备主动出站领取任务的模式。
- [NATS JetStream acknowledgement](https://docs.nats.io/learn/jetstream/delivery-and-acknowledgment) 与 [Temporal 架构](https://docs.temporal.io/encyclopedia/architecture/how-temporal-works)：队列重投与持久化工作流；均不替代本地副作用幂等。
- [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) 与 [Cloudflare connectivity options](https://developers.cloudflare.com/cloudflare-one/networks/connectivity-options)：私网或隧道连接；网络可达不等于用户授权。
- [MCP Streamable HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports/streamable-http) 与 [Chrome Native Messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)：可作为后续工具适配/本地桥接参考，不构成首阶段依赖。

进展写 issue，状态写 [roadmap](../roadmap.md)。PartyB 契约以服务端真源为准，本仓库据此更新 [API 契约](../api-contract.md) 和客户端模型。

## 11. 当前实现状态与平台验收矩阵

### 当前代码路径

- PartyB `skills/partyb` 提供受限 `local-capability` 创建与 `local-capability-status` 查询；当前 turn/group 来自运行环境注入，设备 ID 必须由调用者提供，脚本只访问固定 API 路径。
- Go API 管理用户设备凭据，并持久化调用、租约、决策和回执；owner 来自已验证 API Key。创建只接受同 owner 的 running direct turn，bridge / IM 来源 fail closed。设备恢复要求相同 user/device；原 turn 状态通过 API Key 查询返回；调用创建与仅含 `callId/deviceId` 的 `local_capability_available` 事件原子落库，提交后立即广播至 owner 的已有 SSE，游标可回放。
- Flutter API 客户端把管理 session 与 device credential 请求分开；设备凭据进安全存储，执行账本按 user/device/call 隔离并持久化。协调器订阅已有用户 SSE、按 user/device 过滤且跨聚焦 group 立即领取，校验指纹与 lease、要求单次确认，执行前持久化 executing；崩溃后收敛 unknown，不再次触发 handler。启动、前台恢复、SSE 重连立即补查，30 秒恢复检查兜底并补传回执；确认异步串行展示、同 call 去重，暂停或撤销后迟到确认不执行。
- grants 按用户命名空间持久化，默认空；撤权更新即时 policy，并在会话撤销时清凭据/授权。设置页只控制长期 grants，不能代替每次动作 dialog。
- 桌面 URL handler 调用系统 opener；移动 URL handler 走 external application。搜索仅导航并预填 query，不自动提交或读取结果；设置只导航，不修改设置值。`done` 仅表示本地 handler 有限完成，不能证明浏览器展示网页或用户完成后续行为。
- Go API 文件字段与状态是规范；Flutter `docs/api-contract.md` §5.2.3、`packages/spb_models/fixtures/local-capability-call-contract.json` 与模型测试是镜像和回归样本。fixture 不含凭据。

### GUI / 真机验收矩阵

下列项目均标记为**未执行**；widget/unit/integration 测试、静态分析、模拟器外的代码审查都不能替代真实 GUI 操作。此任务不部署、不访问生产。真机验收完成后，应记录 OS 版本、设备/桌面环境、app build、所用测试账号及每项结果；只使用无敏感信息的示例 HTTPS URL，不记录 credential 或完整私密 query。

| 平台 | `system.open_url` | `app.open_settings` | `app.open_search` | 前台确认/拒绝/撤权/离线行为 | GUI 状态 |
|---|---|---|---|---|---|
| Linux Desktop | 系统默认浏览器派发、异常/取消表现 | 设置路由到达 | query 预填且不自动搜索 | pending、拒绝无 handler、撤权后停止领取 | 未执行 |
| macOS Desktop | 系统默认浏览器派发、异常/取消表现 | 设置路由到达 | query 预填且不自动搜索 | pending、拒绝无 handler、撤权后停止领取 | 未执行 |
| Windows Desktop | `rundll32` 默认浏览器派发、异常/取消表现 | 设置路由到达 | query 预填且不自动搜索 | pending、拒绝无 handler、撤权后停止领取 | 未执行 |
| Android | external browser 派发及返回 app | 前台设置路由 | query 预填且不自动搜索 | 仅前台主动领取；后台不承诺唤醒；撤权后凭据失效 | 未执行 |
| iOS | external browser 派发及返回 app | 前台设置路由 | query 预填且不自动搜索 | 仅前台主动领取；系统后台冻结时不得误报成功 | 未执行 |

SSE 追加验收：开启能力后分别停留在设置、对话列表与另一个 group，创建目标设备调用应立即展示确认；其它设备不响应。断线期间创建后重连、恢复前台后均应立即补查；重复/回放通知不重复 handler，后台不领取，拒绝/撤销后的旧确认不执行。当前自动测试覆盖即时通知、原子提交与回放、用户/设备过滤、突发合并、重连补传和两端 runtime 生命周期，真实 GUI 时延仍未验收。

通用人工步骤：在隔离测试环境以新设备注册开始，先验证 grants 默认关闭；逐项授权后，对每项能力分别测试确认与拒绝，确保拒绝不调用 handler；制造设备离线/请求等待超时并确认仍为非成功状态；恢复前台后使用同一 call 查询；验证已确认调用不会重新执行、执行中断报告 unknown；撤销设备后验证旧 credential 不可再 claim。另用两个用户和两个设备确认目标隔离，并确保 bridge/IM 群聊不能创建本地调用。发生系统派发异常时可能已有副作用，结果必须允许 unknown，不能为“验证重试”而重复执行真实敏感 URL。
