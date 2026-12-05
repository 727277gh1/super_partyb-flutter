# 本地能力、技能与 PartyB pigo 调用桥接设计

状态：设计提案，尚未实现。本文保存方案比较与推荐路径，不表示 API、事件、技能或本地执行器已经上线。

## 1. 目标与边界

让运行在 PartyB 服务端的 pigo 使用技能，调用指定用户设备上的本地功能，取得实际执行结果后继续任务。例如：读取授权目录中的文本、打开本地报告、播放媒体，以及后续的 Git、编译等本地任务。

三层职责分别为：

- **技能**：描述使用时机、步骤、参数组织和成功判据。
- **能力协议**：定义操作名、版本、参数、结果、授权和调用生命周期。
- **本地执行器**：在设备上调用文件系统、操作系统接口或本地程序。

新增 `SKILL.md` 不会改变执行位置；服务端技能脚本仍在服务端运行，需要通过调用桥接才能触达用户设备。技能描述不授予本地权限。

第一阶段推荐 SPBF 前台执行、指定设备、授权目录中的只读文本访问。后续逐步扩展系统交互和桌面长任务。完整离线 Agent、本地模型推理属于独立能力。

## 2. 已有实现与约束

以下为设计时核对的代码事实，部署状态需单独验证：

| 项目 | 已有事实 | 对方案的影响 |
|---|---|---|
| PartyB | `skills/partyb` 已有技能脚本调用平台 API 的模式 | 可沿用技能脚本入口，新增本地调用 API |
| PartyB | pigo 调用构造显式禁用外部 Plugin；见姊妹仓库 `apps/go-api/internal/chatexec/pigo_invocation.go` | 第一阶段保留隔离设置，通过平台 API 桥接 |
| pi-go | `internal/plugin/manifest.go` 支持 stdio JSON-RPC 外部工具协议 | 可作后续受控适配入口；该协议本身不等于 MCP 网络连接 |
| SPBF | 平台能力在 `spb_platform`，两端 app 负责 DI 装配 | 复用分层，新增能力注册表和执行实现 |
| SPBF | 实时流使用 SSE | 服务端通知走 SSE，领取与回执走 HTTP，不引入 WebSocket |
| 当前链路 | 尚无已接通的设备本地调用闭环 | 需要跨项目新增服务端协议与客户端实现 |

相关入口：

- [SPBF API 契约](../api-contract.md)
- [架构与分层决策](architecture.md)
- [平台集成](platform.md)
- [现有桌面装配](../../apps/spb_desktop/lib/providers.dart)
- [现有平台接口导出](../../packages/spb_platform/lib/spb_platform.dart)

本功能需要 PartyB 新增设备、调用队列与回执 API。原因是当前服务器 pigo 无法直接访问客户端文件和系统接口，仅修改 Flutter 无法建立调用闭环。这是需要单独实施的跨项目功能，不因保存本文而视为已完成或已部署。

## 3. 方案比较

| 方案 | 执行位置与路径 | 适用场景 | 代价与限制 |
|---|---|---|---|
| A：SPBF 内置执行器 | pigo → PartyB → SPBF → 平台接口 | 授权文件访问、打开文件、媒体、剪贴板、相机 | 通常需 App 在线；新增原生能力需更新客户端 |
| B：本地 Companion | pigo → PartyB → 设备常驻服务；SPBF 提供管理界面 | Git、编译、目录处理、桌面长任务 | 增加安装、升级、进程和权限管理 |
| C：本地 MCP Server | 经适配层和 PartyB 中转访问设备 MCP 工具 | 已有 MCP 工具与第三方扩展 | MCP 之外仍需设备绑定、身份、授权和恢复；不能直接假设 pigo Plugin 可用 |
| D：本地运行 pigo | PartyB 将子任务委派给设备上的 pigo | 连续读写、多步编程、本地工具循环 | 需管理本地 Agent、模型连接、会话、预算与任务状态 |

这些方案不是同一层的替代品：A/B 是执行器部署方式，C 是工具适配方式，D 是委派一段完整 Agent 任务。推荐从 A 开始，保留统一能力协议；需要长任务时接 B，需要复用工具生态时在 B 中适配 C。D 在确有本地多步 Agent 需求时另行设计。

## 4. 推荐调用链

```mermaid
sequenceDiagram
    participant P as 服务端 pigo
    participant S as 技能桥接脚本
    participant B as PartyB 调用中转
    participant F as SPBF
    participant L as 本机能力
    P->>S: 使用技能并传入参数
    S->>B: 创建调用，指定设备
    B-->>F: SSE 通知存在待执行调用
    F->>B: 领取调用，获取执行租约
    F->>L: 校验授权并执行
    L-->>F: 返回实际结果
    F->>B: HTTP 提交结果
    S->>B: 等待或查询调用结果
    B-->>S: 返回结构化结果
    S-->>P: 工具结果
    P->>P: 根据结果继续任务
```

设备主动连接 PartyB，不需要在用户电脑开放公网端口。SSE 只作唤醒通知，服务端持久化记录是调用状态真源。重连后主动查询，不能仅凭收到一个事件就执行。

短操作由技能脚本有界等待；长操作返回 `job_id`，后续查询进度和结果，不占住一次 pigo 工具调用直到超时。首版离线设备直接返回不可用，不积压等待未来上线自动执行的系统交互操作。

## 5. 能力与设备协议草案

下列操作名、字段和命令仅为设计示例。实施时在 PartyB 定义权威契约，再同步 SPBF；本文不提前指定正式路由或事件常量。

### 5.1 设备与能力发现

设备注册和在线会话与当前登录用户绑定，服务端从可信认证上下文确定用户，不能相信请求体自报的 `user_id`。`device_id` 是标识，不是凭证。切账号、登出或撤销设备授权后，旧连接、旧租约和在途回执均需失效。

设备上报：

- 设备标识、用户可读名称、平台、客户端版本及在线状态。
- 能力名、主版本、参数和结果结构、大小与执行时间限制。
- 是否需要前台、是否需要交互、是否可取消，以及当前授权状态。

能力发现经过权限过滤；上报某能力不代表调用方已获授权。服务端准入与本地执行前均检查权限。不兼容的主版本明确拒绝。

候选能力：

```text
local.files.list@1
local.files.read_text@1
local.system.open_file@1
```

移动端只上报实际可用能力。首版仅在前台领取和启动调用，不承诺 SSE 在锁屏或系统挂起时可达。桌面后台执行根据能力策略另行开放。

### 5.2 调用结构示例

```json
{
  "invocation_id": "inv_example_01",
  "device_id": "dev_desktop_01",
  "group_id": "grp_example",
  "turn_id": "turn_example",
  "capability": "local.files.read_text",
  "version": 1,
  "arguments": {
    "root_id": "workspace",
    "relative_path": "reports/today.md"
  }
}
```

服务端从认证和运行中的 turn 校验调用归属，生成或核对稳定的调用编号、deadline 和参数摘要。目标设备创建后固定，不因失败自动换设备；多设备有歧义时让用户选择。

`root_id` 对应本机用户授权的目录。执行器负责相对路径解析、越界与符号链接处理、大小限制，以及平台目录授权生命周期；不直接把模型给出的任意绝对路径当作访问许可。

结果示例：

```json
{
  "invocation_id": "inv_example_01",
  "status": "succeeded",
  "result": {
    "text": "报告正文示例",
    "truncated": false
  }
}
```

### 5.3 状态与故障语义

| 状态 | 含义 |
|---|---|
| `pending` | 已创建，尚未领取 |
| `claimed` | 已绑定领取租约，尚未确认开始 |
| `running` | 本地已开始执行 |
| `succeeded` | 已取得成功结果并保存回执 |
| `failed` | 明确失败，附结构化错误 |
| `rejected` | 授权或用户拒绝，未执行 |
| `expired` | 超过启动或等待期限，未执行 |
| `canceled` | 已确认执行未发生或已停止；保留已知部分副作用 |
| `unknown` | 可能已执行，但无法确认结果 |

`pending` 领取需事务认领，租约绑定设备会话与执行代次。迟到的旧代次回执不得覆盖新状态。租约只解决并发所有权，不能保证系统副作用恰好执行一次。

同一调用重试必须复用 `invocation_id` 且参数不变，参数变化需新建调用；客户端在产生副作用前持久化执行意图，完成后持久化回执。重复投递返回已有结果，不直接重跑。若进程在副作用发生与记录结果之间崩溃，对不可核验操作标为 `unknown`，不自动重试。

创建调用响应丢失时，技能脚本必须用相同编号查询或重放，不能换编号再次提交。错误区分设备离线、能力不支持、权限拒绝、参数错误和结果未知；不对所有错误统一重试。

取消和超时需要向本地传播，但停止等待不等于撤销副作用。未开始的调用可过期；运行中的调用超时或失联后，依据可验证的执行事实判定结果，无法确认时进入 `unknown`。turn 结束、取消或会话切换后不得再启动旧调用；无法中断的在途操作保留真实结果供审计，不能注入不相关的新 turn。

## 6. 技能包装

推荐增加独立平台技能，例如以下拟议目录；不直接修改 `curated-skills` 子模块的导出物：

```text
skills/local-workspace/
├── SKILL.md
└── scripts/
    └── local.py
```

技能正文示意：

```markdown
---
name: local-workspace
description: 用户要求读取指定设备上的项目文件或打开本地报告时使用。
---

1. 查询用户在线设备及可用能力。
2. 确定目标设备；有歧义时让用户选择。
3. 使用设备已授权的目录和能力版本。
4. 通过桥接脚本创建调用并等待或查询结果。
5. 只有收到 succeeded 回执才能报告成功。
6. 对离线、拒绝和结果未知如实说明，不自动切换设备或重做副作用。
```

拟议脚本入口：

```bash
python3 {baseDir}/scripts/local.py call \
  --device dev_desktop_01 \
  --capability local.files.read_text \
  --args '{"root_id":"workspace","relative_path":"reports/today.md"}'
```

脚本统一负责协议、幂等编号、deadline、有界等待及 JSON 输出；多个业务技能可以复用桥接代码，避免各自实现重试。平台调用凭证经现有受控注入机制使用，需要新增最小权限 scope，不能假定既有 API Key 自动扩权，也不能把设备凭证暴露给模型。

增加流程通常只需新增或调整技能；增加系统操作需要新增执行器能力。模型发现技能不保证每次自动选中，验收需同时覆盖显式技能调用和自然语言触发。

## 7. 实现归属

| 项目或层 | 计划职责 |
|---|---|
| PartyB `apps/go-api/` | 设备归属、权限准入、调用持久化、领取租约、结果、取消、限流与事件 |
| PartyB 平台技能 `skills/` | 技能说明、通用桥接脚本、参数与结果处理 |
| SPBF `spb_models` | 手写设备、能力、调用与结果模型 |
| SPBF `spb_api` | 设备会话、能力注册、领取、回执及查询接口 |
| SPBF `spb_domain` | 调用调度、状态机、deadline 与取消规则 |
| SPBF `spb_data` | 本地执行记录、回执持久化与恢复 |
| SPBF `spb_platform` | 能力注册表、系统权限和真实平台实现 |
| SPBF `spb_features` | 设备设置、目录授权、执行状态和交互确认 |
| SPBF 两端 `apps/*` | DI、路由与生命周期装配 |
| pi-go | 首版沿用现有技能和 bash 调用，不需要启用 Plugin；专用工具适配后续评估 |

API 和 SSE 变更需登记 PartyB 的权威事件目录与投递语义，更新 SPBF [API 契约](../api-contract.md)、模型和消费逻辑。服务端 pigo 保持现有 bwrap 隔离，通过受控平台 API 调用，不能为直连用户设备放开任意网络访问。

## 8. 数据、交互与执行边界

本地执行不意味着数据始终留在本机。`read_text` 回传内容会进入服务端，并可能进入模型上下文；目录授权和能力说明需明确这一点。结果有大小上限，敏感内容不写普通日志。

服务端 pigo 无法读取设备上的本地路径。小文本按需返回；需要远端继续分析的大文件，经用户授权上传 UFS，再返回受控文件引用。流式传输、限制大小，不把大文件整体放入工具输出。

打开文件、媒体播放和外部输入等交互能力需要前台及设备上下文，遵守已有播放器、录音和唤醒协调机制。它们的成功含义按能力定义，例如“系统接受打开请求”不等于“用户已阅读文件”。

首版提供能力白名单，后续命令执行先支持命名任务或程序及参数约束。若需要通用 shell，把它作为单独授权的桌面能力，明确工作目录、权限、资源限制和取消语义，不能隐含继承现有文件读取授权。

## 9. 实施阶段与验收

| 阶段 | 交付范围 | 核心验收 |
|---|---|---|
| 1：只读闭环 | 设备绑定、前台执行、授权目录、读取有界文本、技能脚本 | pigo 得到实际设备文件内容；离线、拒绝、超时有明确结果 |
| 2：系统交互 | 打开文件、媒体等能力，授权和进度界面 | 不重复执行；前后台、账号切换、设备撤销和交互取消正确 |
| 3：桌面 Companion | 独立本地服务、命名任务、长任务进度和取消 | App 退出策略明确；任务可恢复，资源有界 |
| 4：生态扩展 | 按需适配 MCP 或本地 pigo 委派 | 复用设备授权和调用协议；每种新增工具的权限和结果语义明确 |

第一阶段至少验证：跨用户和跨设备隔离；双客户端重复领取；创建请求或回执丢失后的去重；执行中崩溃的 `unknown` 处理；路径越界与符号链接；超大内容；断线重连；退出登录和切账号；turn 取消后不再启动调用。真实文件访问和系统交互须在目标平台验证。

实施前细化项：设备注册与撤销 API、授权粒度、租约和 deadline 默认值、结果保留期限、SSE 的投递与恢复契约。进展另记 issue；本文维护设计与取舍。

## 10. Tavily 外部方案调研补充

检索方式：使用 `tavily-search` 搜索，并以项目官方文档和官方仓库为主要依据。下表区分资料中已描述的机制与针对 PartyB 的设计判断；没有安装、接入或验证这些外部组件。方案属于不同层级，可以组合，不应把连接、调度、工具协议和执行器视为互斥替代项。

### 10.1 新增方向与成熟架构参考

| 方向 | 官方资料描述的机制 | 对 PartyB/SPBF 的适用判断 |
|---|---|---|
| 设备主动拉取的 Runner | GitHub self-hosted runner 主动连接服务端领取任务，要求出站 HTTPS；见 [R1] | Companion 或 SPBF 可采用 HTTP 长轮询领取；SSE 可选作低延迟通知，不承担任务唯一投递。无需对设备开放入站端口 |
| Broker 工作队列 | NATS JetStream 支持 durable consumer、pull、显式 ACK 与未确认重投；见 [R2] | 适合设备较多、需要背压和离线可恢复任务的场景。候选是评估现有 `mq-server`，不能因已有 MQ 就假设其协议和语义满足要求，也不预设新增 NATS |
| 持久化工作流 | Temporal 服务记录历史、调度任务，Worker 拉取并执行 Activity；见 [R3] | 适合跨设备、多步骤、长时间等待用户或进程恢复的流程。首版文件读取不需要引入 Temporal；未来可将设备调用作为工作流 Activity |
| 私有网络直达本地服务 | Tailscale Serve 将本地服务提供给 tailnet，访问受网络策略约束；见 [R4] | 适合少量自有或受管理电脑的 PoC，可把本地 HTTP/MCP 服务通过私网接到服务端桥接。安装组网客户端与多租户设备管理是额外成本 |
| 反向隧道 | Cloudflare Tunnel 的 connector 发起出站连接，将远端访问代理到本地服务；见 [R5] | 可替代自研连接层，设备仍需运行执行器；还需访问控制、设备映射、回执和幂等，隧道本身不提供这些业务语义 |
| 浏览器扩展与 Native Messaging | Chrome 扩展可经注册的 native host 的 stdin/stdout 通信；Playwright MCP 扩展可连接现有浏览器标签页；见 [R6][R7] | 适合本地浏览器、登录态和页面自动化。可作为 Companion 的一类能力提供方；通用文件和命令操作仍需要 native host 或其他本地执行器 |
| OpenClaw Node Host 模式 | 模型与路由在 Gateway，命令在 Node Host 执行，设备接入与能力扩展分别管理；见 [R8] | 与 A/B 的拓扑相近，属于可借鉴的完整实现参考，不是另一种传输协议。可借鉴设备配对、能力声明与本地权限控制；其 WebSocket 连接不直接照搬到 SPBF |

Runner 和队列的核心收益是设备自行按可用性取任务，形成背压。长期离线可恢复只适用于明确允许延迟执行的任务；打开文件、粘贴、播放等交互调用继续使用短 deadline，不能上线后突然补做。

Broker ACK 表示消息消费进度，不能替代本地副作用记录或 PartyB 的业务结果。即使 Broker 提供消息级去重，打开程序、写文件等外部副作用仍需处理重复与 `unknown`。Temporal Activity 的重试同样要求幂等或显式禁用不安全的自动重试。

### 10.2 MCP 的边界与版本选择

官方 MCP Streamable HTTP 定义了 HTTP JSON-RPC 与请求相关的 SSE 响应；工具通常由 MCP client 调用 MCP server。把 SPBF 作为远程 MCP client，并不会自动允许服务端任意调用客户端本机工具。`sampling`、`elicitation`、`roots` 也不能直接当作通用设备命令通道；见 [R9][R10]。

若使用 MCP，推荐由本地 Companion 承载 MCP Server，PartyB 的受控桥接层充当 MCP client；通过设备中转或私网连接访问。继续保留 pigo 的 Plugin 隔离设置，不能把 MCP 接入与解除 `--no-plugins` 混为一件事。

检索结果同时存在 `2025-11-25` Tasks、draft transport 和独立 Tasks Extension 文档。不同版本的服务端交互与任务接口存在差异，不能混用片段，也不能假设所有 MCP SDK 已实现 Tasks。正式选型应锁定协议和 SDK 版本，验证能力协商；基础调用协议不依赖尚未验证的 Tasks 支持。长任务可先使用本文的 `job_id` 查询接口，再做 MCP Tasks 适配；见 [R9][R11]。

### 10.3 对推荐方案的修订

推荐仍是统一能力协议加 SPBF 执行器，但将连接与执行进一步解耦：

1. **产品主路径**：PartyB 持久化调用，SPBF 前台通过 HTTP 领取、回传；SSE 用于通知。允许无 SSE 时通过有界查询恢复，保留原有实时流约定。
2. **桌面扩展路径**：Companion 采用 Runner 拉取模型，提供命名任务和长任务；队列决定取任务时机，本地记录决定操作是否可以重试。
3. **浏览器专项**：通过 Playwright MCP 扩展或自有扩展适配现有浏览器，仍走统一设备授权和调用结果模型。Chrome Native Messaging 是另一种本地桥接机制，不代表 Playwright 扩展必然使用它。
4. **少量自有设备验证**：可评估 Tailscale Serve 或反向隧道，减少连接开发；正式多用户产品仍需设备和能力权限层。Tailscale Funnel 与 Serve 的可达范围不同，不能互换使用。
5. **复杂流程出现后**：再评估现有 MQ 的投递语义或 Temporal，避免为一次文件读取提前引入整套工作流平台。

私网或隧道的网络许可不等于用户能力授权。若服务端需要访问设备端点，调用应经过绑定设备的受控代理；pigo 不直接获得任意用户端点的网络访问权，也不放宽现有 bwrap 与出口限制。

这些扩展共用技能调用入口：技能继续描述业务流程，通过桥接脚本使用稳定能力名；执行器可以是 SPBF、Companion、浏览器适配器或 MCP 工具提供方。更换连接或调度机制不要求重写全部技能。

### 10.4 官方来源

- [R1：GitHub self-hosted runners reference](https://docs.github.com/en/actions/reference/runners/self-hosted-runners)——主动连接与出站 HTTPS 要求；仅借鉴 Runner 模式，不建议把普通客户端操作提交给公开仓库 CI。
- [R2：NATS JetStream delivery and acknowledgment](https://docs.nats.io/learn/jetstream/delivery-and-acknowledgment)——显式确认、未确认重投及至少一次投递。
- [R3：Temporal — How Temporal works](https://docs.temporal.io/encyclopedia/architecture/how-temporal-works)——持久化历史、Task Queue 与 Worker 执行职责。
- [R4：Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve)——tailnet 内服务代理；[Serve 示例](https://tailscale.com/docs/reference/examples/serve)。
- [R5：Cloudflare connectivity options](https://developers.cloudflare.com/cloudflare-one/networks/connectivity-options)——Tunnel 的出站 connector 与适用范围。
- [R6：Chrome Native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)——扩展、native host 与权限；普通网页和 content script 不能直接调用 native messaging。
- [R7：Microsoft Playwright MCP](https://github.com/microsoft/playwright-mcp)——本地浏览器模式和连接现有浏览器的扩展；[浏览器连接文档源](https://github.com/microsoft/playwright.dev/blob/main/mcp/configuration/browser-extension.mdx)。
- [R8：OpenClaw Node Host](https://docs.openclaw.ai/nodes/node-host.md)——Gateway 与 Node 执行分离；[Node pairing](https://docs.openclaw.ai/gateway/pairing)——设备接入和能力范围审批。
- [R9：MCP draft Streamable HTTP](https://modelcontextprotocol.io/specification/draft/basic/transports/streamable-http)——草案中的连接及请求相关交互语义，不作为已锁定的实现版本。
- [R10：MCP SEP-2260](https://modelcontextprotocol.io/seps/2260-Require-Server-requests-to-be-associated-with-Client-requests)——服务端交互应关联客户端请求，不能据此推导任意设备调用。
- [R11：MCP 2025-11-25 Tasks](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/tasks) 与 [Tasks Extension 2026-07-28](https://tasks.extensions.modelcontextprotocol.io/specification/2026-07-28/tasks)——任务查询、延迟取结果及版本演进，实施前验证所选 SDK 支持。

## 11. 终端环境、能力快照与 Agent 上下文

本节保存环境差异处理、设备上报和上下文注入策略，均为待实现设计。客户端环境上报与模型请求上下文是两条独立链路：SPBF 按连接和变化更新环境，PartyB 保存快照，在需要本地能力的任务中生成精简摘要。每次聊天或模型请求都不要求客户端重新探测、上传完整环境。

### 11.1 环境差异由能力实现吸收

技能优先声明所需能力及版本，而非假定用户安装了某个 Python、Shell 或固定路径的程序。例如 `local.spreadsheet.read@1` 可以由不同平台的原生组件、工具包或 MCP 适配器实现，但必须满足同一参数、结果及限制契约。

| 功能类型 | 环境处理方式 |
|---|---|
| 文件选择、通知、媒体等系统能力 | SPBF 平台适配器随客户端发布 |
| 常用文档和数据处理 | 提供匹配 OS/架构的工具包，按需附带运行时 |
| Python/Node 脚本扩展 | 使用工具包独立环境和锁定依赖，避免改动用户全局环境 |
| Git、编译器、Office 等已有软件 | 检测版本及实际可调用性，满足要求后启用；项目指定工具链优先 |
| 临时生成代码 | 单独授权运行环境、目录、网络与资源范围，当前平台无法满足时明确不可用 |

工具包 manifest 计划声明版本、平台、架构、运行时、依赖和所需能力权限，由本地工具管理器处理安装、升级与回滚。技能不各自猜测命令路径或自动安装全局依赖。新增业务流程可以复用现有能力；增加原生系统操作通常需要更新客户端或执行器，增加脚本工具可以在受支持的 Companion 中安装工具包。

环境不满足时，可提示安装组件、选择其他设备，或在用户同意传输数据的前提下转服务端处理。不能静默换设备或自动上传本地文件。

### 11.2 结构化快照

环境采集由 `spb_platform` 实现，两端 app 负责装配；PartyB 从可信登录上下文确定快照归属。以下字段为草案：

```json
{
  "device_id": "dev_01",
  "revision": 18,
  "platform": "windows",
  "arch": "x64",
  "foreground": true,
  "capabilities": [
    {
      "name": "local.files.read_text",
      "version": 1,
      "state": "ready",
      "limits": {"max_bytes": 262144}
    },
    {
      "name": "local.git.status",
      "version": 1,
      "state": "needs_authorization"
    }
  ],
  "roots": [
    {"id": "project", "label": "当前项目", "access": ["read"]}
  ]
}
```

将“平台支持”“依赖就绪”“权限已授予”“当前可执行”分别判定，输出结构化状态及原因。软件存在不等于可调用，上报了能力也不等于当前允许执行。模型通常不需要知道工具安装的绝对路径，具体路径留在本地执行器。

快照版本绑定设备注册及当前会话代次，服务端记录接收时间并拒绝旧代次或乱序更新，不能只比较客户端时间。能力快照与连接活跃状态分开维护：快照新不表示在线，心跳正常也不表示能力仍就绪。首版版本不一致时重传完整快照，暂不要求增量补丁。

### 11.3 上报与请求携带策略

| 时机或请求 | 携带内容 |
|---|---|
| 首次注册、App 连接或重连 | 完整能力快照；后续可优化为版本对账 |
| 工具、权限、授权目录或能力限制变化 | 更新快照，首版可重传全量；即时状态如前后台可单独更新 |
| 心跳 | 设备会话、快照版本、活跃状态等少量字段，不重新扫描全部环境 |
| 发送聊天消息 | 来源 `device_id`；需要时指定执行设备，不附完整环境 |
| 普通业务 API | 无需额外携带设备环境 |
| 本地能力调用 | 指定设备、能力版本、参数和调用编号；本地执行前重新检查 |

聊天中的设备标识应校验归属。来源设备和执行设备分别保存：用户可以在手机发消息，明确指定电脑执行。执行目标一旦用于创建调用就固定，多设备歧义按 §5 处理。

### 11.4 PartyB 向 pigo 提供上下文

PartyB 根据认证用户、来源设备、用户选择的执行设备和最新已知快照，构造有长度预算的结构化摘要。只注入与本轮有关的能力、授权根标识、限制、状态、快照版本与新鲜度，不把完整软件列表放入上下文。

```text
<client_environment>
来源设备：dev_01
执行设备：dev_01
平台：Windows x64
快照：revision=18；近期在线；当前在前台
可用：local.files.read_text@1；root_id=project；只读；上限 256 KiB
尚未就绪：local.git.status@1；需要项目目录授权
此信息用于计划；执行以当前授权校验和调用回执为准。
</client_environment>
```

| 任务阶段 | 上下文策略 |
|---|---|
| 普通聊天 | 不附完整环境；通过精简的技能或查询入口说明本地能力可查询，避免发现能力依赖模型先猜中设备信息 |
| 涉及本地任务 | 注入当前执行设备摘要；设备不明确时先查询并选择 |
| 同一任务后续工具步骤 | 保留一次 run 的摘要，不逐轮累加；需要实时状态时查询 |
| 新一轮任务或显式切换执行设备 | 重新生成摘要；运行中的已创建调用不随之改派 |

已有 pigo `--append-reminder` 可以承载结构化 `frequency: always` 提醒。这里的 `always` 表示同一份简短约定在一次 run 的每次模型请求中可见，会消耗 token，不表示 SPBF 每次上传环境，也不表示快照实时刷新。设备摘要仍需新增构造及接线，当前没有该功能。

reminder 作为运行时上下文注入，不追加成长期聊天消息；历史工具结果可能仍保留旧状态，需要依靠版本和时间区分。模型的每次请求若要使用这些信息，仍需在该次请求上下文中包含对应摘要或工具结果，只是无需再次向客户端采集。

### 11.5 按需查询与执行校验

可提供以下拟议桥接入口，首版由技能脚本调用平台 API，无需启用 pigo Plugin：

```text
devices.list
devices.describe
capabilities.describe
local.invoke
```

查询按当前用户权限过滤，用于了解其他设备、详细参数结构、版本、限制和缺失依赖。默认不注入所有设备的全部描述。对需要实时状态的查询，若设备未响应，应返回带时间的最后已知状态及不可确认原因，不能把历史快照表述为刚刚探测成功。

执行前，服务端检查设备会话、权限与调用归属，本地执行器再检查依赖、目录权限、前后台和参数。权限撤销应立即阻止新执行，不以摘要仍显示可用为由继续。账号切换、登出和设备撤销时，失效旧快照访问、旧会话与旧租约。

### 11.6 数据边界与验收补充

采用字段白名单采集，不上传环境变量、凭据、完整软件清单和无关文件路径。设备名、目录标签、错误文本等均按不可信数据处理，限制长度并编码；摘要由 PartyB 固定模板生成，不能将客户端任意文本拼成运行指令。能力描述不授予权限，也不能覆盖用户选择。

新增验收应覆盖：不同 OS/架构使用同一能力契约；缺依赖与缺授权的区别；连接及变化上报、普通请求不重复携带全量环境；乱序和旧会话更新；过期快照与在线状态分离；普通聊天与本地任务的注入预算；手机发起电脑执行；查询和执行间撤权；同一 run 的陈旧摘要不能绕过实时校验；账号切换后的上下文隔离。
