# 对话与流式

> 本文件由 `AGENTS.md` 拆出（内容等价，仅按主题重排）。对话时间线的正确性核心：无归属入口、失败重发、对话内搜索、定位键所有权、
流式归约合并、缓冲裁剪、乐观回显、用量读数、归属提示。

> 编号（`§6.x` / `§5.x` / `[§7](build-and-release.md)` …）**全局稳定**，跨文件引用已改成相对链接；完整索引见 [`设计决策索引`](README.md)。

---

### 6.7 无归属入口：两端统一走 enqueue

无归属入口（没有对话 UI 的入口）**两端只有一条路径**，走 `OverlayQuickCapturePage`：

| | `OverlayQuickCapturePage` |
|---|---|
| 端点 | `POST /me/quick-capture/enqueue`（附件先经 `POST /me/quick-capture/attachments` 上传） |
| 附件 | ✅ |
| 返回 | **异步**投递，只有受理结果，**无 `group_id`** |
| 路由 | `/overlay`（桌面端 `Alt+Space` / 移动端 AppBar） |
| 落点 | `router_preferences`（worker 消费后写） |

**为什么删掉了同步端点那条路径**：`ChatApi.quickCapture`（同步返回归属
`group_id`、**无附件**）是 enqueue 的**功能子集**，却单独占一条客户端路由。
两端都已删除该路由（桌面端 commit `1866b14`；移动端见
`apps/spb_mobile/lib/router.dart` 中 `SpbRoutes` 的文档与 `providers.dart` 里
`quickCaptureEnqueueUseCaseProvider` 的说明）。

⚠️ `spb_features` 里仍保留 `QuickCapturePage` 组件（走同步端点、展示服务端
归属判定结果、由 `onQueued` 交出导航目标），但**当前无生产调用点**，只被自身
测试覆盖。这是**有意保留**而非遗漏：将来若需要「提交后立即导航」的场景
（enqueue 拿不到 `groupId`，做不到），再把它接回去。

**附件只能走 enqueue**：附件的「落用户级暂存区 → 建 turn 时搬进 workspace」
这条链路只存在于 MQ 渠道（`mq-server` 的通用入站口）。

**提交链路**（客户端**不得**持有 mq-server 的 `api_token`，那是服务级凭据）：

```
Flutter → POST /me/quick-capture/attachments  → PartyB Go API → mq-server /api/v1/inbound/uploads
Flutter → POST /me/quick-capture/enqueue      → PartyB Go API → mq-server /api/v1/inbound/enqueue
                                                   ↑ 服务级 Bearer 在这里注入
```

**两个安全约束**（改动时不要绕过）：

1. **身份取自网关注入的 session**，请求体里的 `user_id`/`group_id`/`agent_id` 一律忽略。
2. **附件只接受文件名，不接受 URL**——消费侧会带服务级 Bearer 去下载它，
   允许客户端指定 URL 就是个 SSRF 面。

**enqueue 提交后不导航**：投递是异步的，本页拿不到 `groupId`。结果由主窗口订阅 SSE 呈现。

### 6.14 失败 turn 的重发（`ErrorItem` → 重新投递）

`error` 事件是**回合终态**（`event_reducer.dart` 把它登记进 `terminalTurnIds`）：
服务端执行失败后本轮不会再产出任何内容。此前客户端只在时间线渲染一条错误条
——用户唯一的出路是手动重打一遍，而那会变成一个**新 turn**，与失败那轮并列。

webapp 早有这个入口（`ChatMessageList.tsx` 的 `handleRetryTurn`），客户端此前没有。

#### 链路

| 层 | 改动 |
|---|---|
| `spb_ui` | `ErrorBanner` 新增可选 `onRetry` / `retryLabel`（为 null 时不渲染按钮，同 `ErrorState`） |
| `spb_domain` | `UserMessageItem.agentId`（本地回显独有） |
| `spb_features` | `ConversationPage.onRetryTurn` + `_handleRetryTurn`（防重复点击） |
| `apps/*` | 注入 `onRetryTurn`，走 `controller.send(groupId:, agentId:, routingMode: 'manual')` |

#### 四个易写错的点

1. **必须换一个新的 `request_id`。** 沿用失败那轮的 id 会命中服务端
   `(user_id, request_id)` 幂等去重，直接返回**那个已失败的 turn**，等于什么都没做
   （webapp 的注释专门记了这一点）。故装配层**不传** `requestId`，由服务端生成。
2. **`routingMode: 'manual'`**：锁定原 group，不再跑归属判定——否则可能再触发一次
   归属歧义确认（而那正是用户刚失败的那一轮的前置步骤）。
3. **按 `turnId` 找原输入，不能取「最后一条用户消息」**：用户在失败后又发了几条时，
   后者找到的是别人的输入。找不到原输入时**不发请求**（按钮静默无反应）——拿别的
   文本去发会把「重发」变成「乱发一条」。
4. **`agentId` 在权威帧到达后仍要保留**：服务端 `user_message` 事件不带 `agent_id`
   （那是客户端回显独有的键），归约器原位替换时从旧项继承。否则用户看到的输入框还
   选着某 agent，重发却换了人。

#### 有意不做：`session_expired` 的串行 restore

webapp 在 `errorType === 'session_expired'` 时先逐个 `restoreChatSession` 再重发。
客户端不做，因为**服务端不产出 `errorType`**：客户端拿到的 `error` 事件 payload
只有 `message`/`error`，没有类型字段。没有这个信号就无法区分「会话失效」与普通
执行失败——按 webapp 那样无条件 restore 会引入一个无用的往返。

同理，**`ErrorItem.isRecoverable` 归约层恒为 true**（`error` payload 没有可判定的
分类字段），由调用方按需置 false。

#### 相关：`createTurn` 的请求体契约（同批修复）

`ChatApi.createTurn`（`POST /chat/groups/:group_id/turns`）此前发的是
`{input, agent_id, request_id}` 并解析成 `ChatTurn`——**字段名与响应形状双双不符**：

| 项 | Go 期望 | 此前发的 |
|---|---|---|
| 文本键 | `inputText`（`binding:"required"`） | `input` → 400 |
| 幂等键 | `requestId`（camelCase） | `request_id` |
| 响应 | `{status, groupId, turnId}` 平铺 | 解析成 `ChatTurn`（得到全空对象） |

该方法此前**无生产调用者**，故缺陷未暴露。现已修正为 `CreateTurnResult` 并补
真 server 断言（`chat_api_schedule_test.dart` 的 `createTurn 请求体字段名`）。

⚠️ **重发走的是消息流而不是本端点**：`CreateTurnRequest` 没有 `agent_id` 字段
（服务端按 group 的 active session 决定），且 webapp 也因同样理由弃用了它。
本端点保留给「已知 group 且要绕过前置链」的脚本化场景。

### 6.15 对话内搜索（搜已加载的时间线，**非**服务端检索）

客户端此前只有**全局搜索页**（`SearchPage`：`GET /me/turns/search`，只搜用户输入、
跨对话）。issue #31 的排查过程中补上了**对话内搜索**：搜当前已加载的时间线，
**含 agent 回复**。

#### 为什么是本地的、而不是新加一个服务端端点

时间线本就全在内存里（`_items`，归约结果）。补一个服务端端点要做：
新 SQL（`chat_events` 全文）、新分页契约、新事件类型同步——而**已加载的部分**
用户本来就能用 `Ctrl+F` 式的本地查找回答。两端的分工是明确的：

| 面板 | 数据面 | 语义 |
|---|---|---|
| 全局搜索页 | 服务端（跨 group、仅用户输入） | 「我在哪儿说过这件事」 |
| 对话内搜索 | **本地已加载的时间线** | 「这段对话里 agent 说的那句在哪」 |

⚠️ **本地搜索有边界，必须告知用户**：只搜**已加载**的（分页加载的历史不在内）。
故面板顶部在 `upperHistoryUnloaded` 为真时显示「仅搜索已加载部分，上方还有更早历史」
——不告知会让用户把「没搜到」误读成「不存在」。
（⚠️ 参数名是 `upperHistoryUnloaded`，**不是** `hasMore`：后者是 controller 里
「是否还有更早历史」的字段，语义不同——见 `ConversationSearchResult` 文档。）

#### 分层归属

| 层 | 内容 | 为什么在这一层 |
|---|---|---|
| `spb_domain` | `conversation_search.dart`：`searchConversationItems(items, query)` → `ConversationSearchResult`（命中项 + 摘要 + 是否截断） | 匹配/摘要/排序是**正确性核心**，须能无头单测 |
| `spb_ui` | `HighlightedText`（命中片段高亮） | 无业务语义的展示组件 |
| `spb_features` | `conversation_search_sheet.dart`（面板）+ `ConversationPage` 的 `_openSearch` / `_scrollToItem` | 需要页面的 `ScrollController` 与 `_items` |

#### 四个易写错的点

1. **查询词按字面量匹配，不做正则**。用户输入 `(`、`*`、`[` 等元字符时，
   `RegExp` 会抛 `FormatException`。`search_page.dart` 曾有同样的高亮需求，
   也踩过这个坑——`HighlightedText` 用 `indexOf` 循环而非 `split`/`replaceAll`。
2. **高亮保留原文大小写**。查询 `todo` 命中 `TODO` 时，高亮的 span 文本必须是
   `TODO`（原文），不是 `todo`。服务端 `LIKE` 也是大小写不敏感的——两端语义一致。
3. **命中后要滚回时间线**。搜索面板是**弹层**（`showModalBottomSheet`），点击
   命中项要 `Navigator.pop` 关闭它**再**滚动——在弹层还开着时滚动，用户看不到
   效果，会以为「点了没反应」。
4. **摘要要截断且居中命中处**。一条几千字的回复若从头截，命中词可能落在第 3000
   字（摘要里看不到）。`searchConversationItems` 内部以命中位置为中心取窗口
   （产出 `ConversationSearchHit.snippet`），两端都加省略号。

#### 有意不做

- **不搜交付物文件名 / 工具调用参数**：前者是 UFS 数据面（另一条路径，面板已
  有），后者是工具入参与输出（服务端事件里的 `tool_args` / `output`）——它们是过程
  信息，看的地方是「动态」面板（[§6.54](ui.md)），不是对话内搜索。
- **不做「高亮全部 + 上/下跳转」**（浏览器 `Ctrl+F` 那种）：需要维护「当前第几个
  命中」的游标与循环跳转，属独立交互；当前只做「列出命中 + 点一条滚过去」。
- **不做正则 / 模糊 / 拼音**：与全局搜索页的 `LIKE` 语义保持一致（AGENTS.md [§6.2](architecture.md)
  的契约同步取向）。

### 6.18 `_rowKeys` 的注册与回收（issue #39）

时间线搜索定位用 `GlobalKey`（变高列表无法自己算偏移量），其注册 + 回收抽在
`spb_features` 的 `RowLocateRegistry`（`packages/spb_features/lib/src/chat/row_locate_registry.dart`）。

**此前只有注册（`putIfAbsent`）、从不回收**：时间线只保留最近 2000 条事件，
旧项被裁掉后键仍在 Map 里；跨 group 切换（State 复用）持续累积，且旧
`GlobalKey` 会让对应 Element 无法回收。

#### 三条互相拉扯的约束

| 做错的方向 | 后果 |
|---|---|
| 注册少了 | 搜索命中后找不到键 → 退化成「请向上滚动」，而目标在屏幕上 |
| 回收少了（修复前的状态） | 跨 group 累积，Element 无法回收 |
| **回收多了** | 仍在渲染的行的键被删 → 下一帧生成新键，`KeyedSubtree` 卸载重挂，**滚动位置丢失** |

故 `recycle(liveIds)` **只删不在时间线上的 id**，绝不 `clear()` 重建。

#### 「一行占哪些 id」是领域层口径

`locateIdsOf(row)` / `locateIdsOfAll(rows)`（`spb_domain` 的 `agent_file_batch.dart`）
是唯一口径，页面用它**同时**做注册与回收——两处若各写一份，回收会漏算
**批量卡的非首成员**（批内 5 个文件共用同一张卡、同一个定位点），把仍在渲染的
行的键删掉。

`RowLocateRegistry` 与 `locateIdsOf` 都是纯函数/纯逻辑，故可在无 widget 环境逐条
断言（`row_locate_registry_test.dart` 17 条、`agent_file_batch_test.dart` 新增 5 条）。

#### ⚠️ 键的**所有权**必须与「成员定位入口」分开（一次真实事故）

上面那句「批内 5 个文件共用同一张卡、同一个定位点」曾被实现成「把同一个
`GlobalKey` 实例写给每个成员」。那是错的，用户报障是
**「对话内容一滚动就会丢失，然后继续滚动又出现」**。

| 表 | 内容 | 用途 |
|---|---|---|
| `_owned` | 行主键（`ids.first`）→ `GlobalKey` | **真正挂在 widget 上的键**，一行一个，绝不共享 |
| `_aliases` | 成员 id → 行主键**名** | 只供 `operator []` 查（批内任一成员都要能定位到那张卡） |

**为什么「共享键实例」会渲染空白**：一旦**同一段文件被拆成多行**，多行就会拿到
同一个 `GlobalKey` → Flutter 抛 `Multiple widgets used the same GlobalKey` →
**后出现的那几行渲染为空白**（滚走再滚回来又重建出来）。而 `recycle` 拦不住
——它按 id 是否在时间线上过滤，那些 id 确实还在。

拆分是真实会发生的，有两条路径：

1. **缓冲区裁剪**（`ChatStreamController._trimBuffer`，上限 `maxBufferEvents`=2000）
   从头部丢最旧事件，边界可能落在批量卡中间：7 个文件剩 4 个，不足
   `FILE_BATCH_MIN_COUNT`（5）→ 退回 4 个 `SingleItemRow`；
2. **翻页拼接**：`loadOlder` 前插的一页与缓冲区头部同 turn 同秒时会**合并**成
   批量卡；页边界若切在批中间，头部那段先以「不足阈值」落单，补上更早那一页后
   又并回批量卡。用户「滚上去、再滚下来」就能让它在两种形态间反复翻转。

故 `keyFor` 里**只有 `ids.first` 能成为键的所有者**，其余 id 只登记别名；且
`keyFor` 会把「上一帧还是主键、现在变成别名」的那个 id 从 `_owned` 里摘掉
（否则 `operator []` 按「主键优先」返回悬空键）。

#### 两个易写错的点（写测试时踩过）

1. **纯逻辑测试抓不到它**。`row_locate_registry_test.dart` 自己构造拆分状态，能
   钉住「各行拿到不同的键」，但钉不住「页面真的这样用它」。故另加页面级用例
   `conversation_page_row_keys_test.dart`（真实控制器 + 真实 `_trimBuffer`）。
2. **页面级用例必须分两阶段推事件，中间真正 `pump` 一次**。缺陷只在「页面已经
   为批量卡建好键、随后该卡被拆散」时触发；若把 2003 条一次推完再 pump，页面
   首次构建看到的**已经**是 4 个落单行，撞键根本不发生——用例会在**修复前的
   代码上变绿**（实测踩过）。

那条用例用 `executor_started`（诊断事件，进缓冲区但不产对话项、也不产
`executionStatus`）当填充物：既让裁剪逻辑与真实场景一致，又只渲染 4 行，
耗时 ~1s。换成 `user_message` 会让时间线真有 2000 行（`pumpAndSettle` 十几秒），
换成 `queue_state` 会挂出转圈的「排队中」条（`pumpAndSettle` 永不静止）。

### 6.23 流式归约合并（issue #44）——**并纠正 issue 里的一个错误方案**

#### 问题（实测）

流式回复是逐 token 增量（`message` 的 `transient: true`）。一个长回复产生几百条
事件，而 `_emit` 原来**每条**都 `EventReducer.reduce(_buffer)` 全量重算（缓冲区
上限 2000 条）并重建整个 items 列表。

```
单次归约（2000 条）: 1767 µs
300 条增量 × 全量归约: 640 ms   ← 全在 UI 线程
```

> ⚠️ **§6.48 之后，「300 条增量」不会再是 300 条缓冲事件**：紧邻同类增量在
> 入缓冲前就合并成 1 条了。故本节的「640 ms → 19 ms」现在实际是「19 ms → 几乎
> 免费」——归约只在**批次**上跑一次，输入也从 300 条降回 1 条。这里的数字保留
> 作为「合并**前**」的历史基线，`_emit` 的 `Timer` 合并仍然必要（它管的是
> 多个**不同**事件的批处理，与增量合并是两层）。

#### ⚠️ issue 建议的 `scheduleMicrotask` **不成立**（实测）

issue 原文建议用 `scheduleMicrotask` 合并，并给出理由「microtask 在同一事件循环
轮次结束前执行」。但**投递粒度**决定了这行不通：

| 调度方式 | 5 条同步增量的归约次数（实测） |
|---|---|
| `scheduleMicrotask` | **5**（完全没合并） |
| `Timer(Duration.zero, ...)` | **1** |

原因：broadcast stream 把 N 次同步 `add` 投递成 **N 个独立 microtask**（每次只投
一个事件，实测 `listener(0)` → 一个 microtask → `listener(1)` → …）。从 listener
里排的 microtask 排在「下一个事件」之前，于是每条都夹一次归约。

只有事件循环**任务**（Timer）能跨过整批。故实现用 `Timer(Duration.zero, ...)`。
延迟代价只是一个事件循环轮次（实测顺序 `microtask → timer → delayed(zero)`），
远小于一帧。

#### 三个设计要点

1. **`touchedTurnIds` 必须是 `Set`**，不能只留最后一个。一批里可能含**多个
   turn** 的事件（turn A 的尾部 + turn B 的开头）。只留最后一个会让另一个 turn
   的看门狗计时器不被重排 → 它会按**原**到期时刻被判 stale（误报）。
2. **`_reductionDirty` 脏标记 + 同步兜底**。归约被推迟后，`snapshot` /
   `gateDecisionsSnapshot` 等同步读不能拿到旧缓存。置脏后 `_reduction` getter
   现场重算（有专门用例钉住「push 后不 await 直接读就是新内容」）。
3. **dispose / switchGroup 丢弃挂起的合并**。`dispose` 取消计时器（
   `hasPendingEmit` 断言）；`switchGroup` 清 `_pendingTouchedTurnIds`——后者是
   fail-safe 路径（清与不清在现有断言下不可观测），已在代码里注明。

#### 效果

```
300 条增量 × 全量归约(2000): 640 ms   →   19 ms（合并后只归约 1 次）
```

#### 测试（`chat_stream_controller_emit_test.dart`，12 条）

- 一批 5/10/300 条增量 → **只推送 1 次** items（修复前是 5/10/300 次）；
- 分两批推 → 各自归约一次（不跨批错误合并）；
- 合并**不得丢内容**：5 段增量仍拼成完整文本；
- 同步读不得拿到过期结果（缓存置脏后现场重算）；
- 一批里两个 turn 都有增量时，**两个**计时器都被重排；只触及一个时不误续期旁边那个；
- 调度方式的**证据测试**：钉住「broadcast 同步 add 是每事件一个 microtask」这一
  事实，避免将来有人「优化」回 microtask 又退回每条一归约；
- dispose 取消挂起计时器；switchGroup 丢弃挂起的 touched。

#### 反向验证（逐条实测）

| 改坏 | 失败用例数 |
|---|---|
| 去掉合并（每次立刻归约） | 3 |
| 去掉脏标记兜底 | 6 |
| `touchedTurnIds` 改成只留最后一个 | 1 |
| dispose 不取消挂起的计时器 | 1 |
| switchGroup 不丢弃挂起的 touched | **0（fail-safe，诚实记录）** |

#### 对既有测试的影响（两处适配，非放宽断言）

归约延迟到事件循环任务后，测试需要显式跑该任务：

| 文件 | 适配 |
|---|---|
| `chat_stream_controller_stale_test.dart` | 新增 `drain(async)`：`flushMicrotasks` + `elapse(Duration.zero)` + `flushMicrotasks`。`fake_async` 里零延迟 Timer 必须 `elapse` 才跑 |
| `conversation_page_*_test.dart`（6 个，共享 `test/support/conversation_page_harness.dart`） | `pushEvent` 在 `runAsync` 内多等一个真实轮次 |

⚠️ **`conversation_page_harness.dart` 的坑**：控制器的帧订阅是在
`startController` 的 `runAsync` 里注册的，故 `_emit` 的 Timer 落在**真实时区**
——`tester.pumpAndSettle()` **永远跑不到它**（实测 `pump(5ms)` 也不触发，只有
`runAsync` 内真实等待才行）。这是「测试环境与生产时区不一致」的又一实例。

#### 关于 `_displayRows()`（issue 的「备选」方案）：**本轮不改**

实测 `groupFileEventsForDisplay` 的成本：

| items | 成本 |
|---|---|
| 200 | 245 µs |
| 1000 | 511 µs |
| 2000 | 1007 µs |

即满缓冲区下一次 build 约 1 ms。合并把一次突发的 build 次数从 300 降到 1，
总成本已从「640 ms」降到「19 ms + 1 ms」——**备选方案要解决的那个「每次 build
重算」已被主修大幅摊薄**，单独缓存它收益不足（且需在 `_onItems` 里同步维护，
多一处可忘的地方，与 `_displayRows` 现有注释里的取舍一致）。

### 6.28 零调用者端点的契约测试——**并查出第二个同类缺陷**（issue #49）

issue #49 的出发点是 §6.14 记录的先例：`createTurn` 因为**零生产调用者**，
字段名与响应形状双双写错却长期潜伏。本轮给同类的零调用者端点补契约测试，
**过程中查出了 `groupConfirmations` 的路径缺陷**。

#### 一、查出的真实缺陷：`groupConfirmations` 缺 `/api` 前缀

| | 客户端拼的 | 服务端注册的 |
|---|---|---|
| `groupConfirmations` | `/chat/groups/:id/confirmations` ❌ | `/api/chat/groups/:group_id/confirmations` |
| `listConfirmations` | `/chat/confirmations` ✅ | `/chat/confirmations`（无 `/api`）|

两者**前缀不同**，容易看错：

- `/chat/confirmations`（**无** `/api`）：`router.go:138` 的
  `confirmRG := chatRG.Group("/confirmations")`，挂在 `chatRG := r.Group("/chat")` 下；
- `/api/chat/groups/:group_id/confirmations`（**有** `/api`）：
  `ext_routes.go:40` 的 `registerConfirmRoutes(api.Group("/chat/groups/:group_id/confirmations"), db)`，
  而 `registerExtRoutes` 的唯一调用点是 `router.go:170` 的
  `registerExtRoutes(apiv1, ...)`，`apiv1 := r.Group("/api")`。

故客户端的 `groupConfirmations` **必然 404**。它此前无生产调用者，缺陷潜伏。

⚠️ **webapp 的 `listGroupConfirmations` 也拼同一个错路径**
（`group-chat.ts:1569`）——那是上游的既有缺陷，不在本仓库修复范围。客户端按
**服务端真实路由表**拼，不照抄 webapp 的 bug（否则两边一起错、更难发现）。

#### 二、为什么用真实 `HttpServer` 而不是 `DioAdapter`

**这是本轮最关键的方法论**：`DioAdapter` **测不出路径缺陷**——它按测试注册的
路由匹配，测试注册什么就匹配什么。只有真实 server 的 `req.uri.path` 才能断言
「客户端到底请求了哪个路径」。

故新文件 `chat_api_contract_test.dart` 用 `dart:io HttpServer` + 一个记录
`req.uri.path` 的小 `Recorder`（与 [§6.27](testing.md) 的端到端测试同一取向）。

#### 三、覆盖的端点（31 条）

| group | 端点 | 断言要点 |
|---|---|---|
| group CRUD | `listGroups` / `getGroup` / `createGroup` / `patchGroup` / `deleteGroup` / `archiveGroup` / `unarchiveGroup` | 路径；`groupToDict` 的 snake_case；**`patchGroup` 只发显式传入的键**（服务端用指针字段三态区分「未提交」与「清空」，多发键会强制覆盖）；空串=清空必须真的发键 |
| timeline | `groupTimeline` | 路径；`eventToDict` 的 snake_case；**游标优先 `next_before_global_seq` 而非 `next_cursor`**；空页 |
| turns | `listTurns` / `getTurn` / `cancelTurn` | 路径；`turnToDict`；`cancelTurn` 是 POST 不是 DELETE |
| confirmations | `listConfirmations` / `listConfirmationsTyped` / `groupConfirmations` | **两套前缀不同**（见上表）；`{items: [...]}` 解析 |
| sendMessage | `POST /users/:uid/chat/messages` | 平铺响应（**不是** `{turn: {...}}`）；**无归属入口不得发 `group_id`**（否则绕过服务端分类链，§5.5）；`feedback_recorded` 回执；`deduped` |

#### 四、决策表（issue #49 的验收标准）

issue 要求逐项给出结论。实际核实后：**除了新查出的 `groupConfirmations`，其余
零调用者方法都已有契约测试**（在 `agents_api_test` / `habit_api_test` /
`ufs_api_test` / `miniapp_api_test` 里），故本轮只需补缺的那几个。

| 方法 | 结论 | 依据 |
|---|---|---|
| `createTurn` | ✅ 补测试（已 3 条，本轮 +2） | §6.14 已明确「保留给脚本化场景」 |
| `listTurns` | ✅ **本轮补测试**（此前 0 条） | 路径正确（`/chat/groups/:id/turns`，`chat.go:39`），但响应形状未验 |
| `groupConfirmations` | ✅ **本轮补测试 + 修缺陷** | 见上（缺 `/api`） |
| `listConfirmations` | ✅ **本轮补测试**（此前 0 条） | 路径正确，但 `{items}` 解析与 typed 版未验 |
| `getAgent` / `listGroupSessions` | ✅ 已有测试，**保留** | `agents_api_test.dart:225/262`；路径核实正确 |
| `getHabit` | ✅ 已有测试，**保留** | `habit_api_test.dart:146`；`/api/habits/:id` 核实正确 |
| `getFile` | ✅ 已有测试，**保留** | `ufs_api_test.dart:354/365` |
| `getArtifact` | ✅ 已有测试，**保留** | `miniapp_api_test.dart:546/565` |

**为什么不全删**：issue 的路线 B（删掉）适用于「确认客户端永远不做」的方法。
但上述几个的路径经核实**全部正确**且已有测试——删掉反而是损失能力（单对象读取
在将来「已知 id 要刷新一条」的场景有用）。真正的「有意不做」是 [§6.9](runtime-and-ops.md) 的**端点族**
（管理面），不是这些单个读方法。

#### 五、覆盖率

| | 前 | 后 |
|---|---|---|
| `chat_api.dart` | 66.9% | **85.8%**（350/408）|
| `spb_api` 整包 | 82.6% | **87.8%**（1303/1484）|
| `spb_api` 用例数 | 386 | **430** |

#### 六、反向验证（逐条实测）

| 改动 | 结果 |
|---|---|
| `groupConfirmations` 去掉 `/api`（原缺陷） | **2 条失败** |
| `listTurns` 路径 `turn` 少个 `s` | **1 条失败** |
| `createTurn` 发 `input` 而非 `inputText`（§6.14 原缺陷） | **1 条失败** |
| `listGroups` 路径加 `/api` + `cancelTurn` 改 `_delete` | **2 条失败** |
| `patchGroup` 无条件发全部键（破坏 PATCH 语义） | **1 条失败** |
| `sendMessage` 无条件发 `group_id`（绕过分类链） | **1 条失败** |

#### 七、一个易踩的断言细节

`ChatTurn.fromJson` 把 `created_at` 做了 **`.toLocal()`**（与 `spb_models`
其余模型一致）。故断言时间不能写 `expect(t.createdAt, DateTime.utc(...))`
——本机是 UTC+8，实际得到 `16:09:10`。要写 `expect(t.createdAt.toUtc(), DateTime.utc(...))`。

---

### 6.28.1 归属反馈「点了没反应」：两个叠加的缺陷（2026-10）

用户报障「归属反馈卡点了没反应」。查下来是**两个独立缺陷叠加**，且都属
§6.28 同一类「零契约测试 + 错误断言把 bug 固化成预期」。

#### 缺陷一：请求体键名错（`correct` vs `reply`）——请求根本到不了 CAS

客户端发 `{'correct': bool}`，而服务端 `feedback_resolve.go` 的入参结构只有：

```go
type resolveFeedbackRequest struct {
    Reply   string `json:"reply"`
    Index   int    `json:"index"`
    GroupID string `json:"group_id"`
}
```

`ShouldBindJSON` **静默忽略未知字段**，于是 `Reply` 留空 →
`composeFeedbackReply` 返回 `""` → `400 {"error":"reply is required"}`。

实测（真实路由 + 临时探针）：

```
{"correct": true}  → 400 {"error":"reply is required"}
{"reply": "准确"}   → 200 {"resolved":true,"turn_id":"t1"}
```

修法：`ChatApi.resolveFeedback` 改发 `{'reply': correct ? '准确' : '不准确'}`。
两个词都落在 `confirmtext` 的肯定/否定词表里（端点会先 `Canonicalize`），
合成出的回执是 `反馈#<token>#正确`。文案选「准确」而非「正确」是为了与
卡片按钮 label（`FeedbackRequestCard.defaultOptions`）一致。

#### 缺陷二：置灰只依赖服务端旁路事件 —— 修完键名仍可能「没反应」

卡片 `resolved` 此前**只**看 `routing_feedback` 事件（`event_reducer.dart:542`）。
而回执是**一次性 CAS**，且该事件是旁路事件：

| 场景 | 结果 |
|---|---|
| SSE 断线 / 回放窗口被穿透 | 事件永不到达 → 卡片永久显示「这次归属准确吗？」且按钮可点 |
| 用户重试 | 第二次必然 404（CAS 已消费） |

用户看到的就是「点了没反应」，且越点越坏。

修法（三处协同）：

| 位置 | 改动 |
|---|---|
| `ConversationPage.onResolveFeedback` | 签名 `void` → **`Future<void>`**。确认卡可以 fire-and-forget（服务端会在同一 turn 内回 `confirmation_resolved` 收敛），反馈没有这条回路，必须把结果交回来 |
| `ConversationPage._handleResolveFeedback` | 成功才 `_submittedFeedback.add(token)`（乐观置灰）；失败 `_showMessage` 且**保留可点** |
| 渲染 | `resolved: item.resolved \|\| _submittedFeedback.contains(item.token)`——事件到达后权威接管，永不到达时也不退化 |
| 两端 router | 去掉 `.catchError(debugPrint)`，让异常上抛给页面 |

**404 的文案单独处理**：服务端把「已过期 / 已消费 / 非本人」三者**统一返回
404**（避免存在性探针，`interactive_request.go:120`）。写成「提交失败」会让
用户反复重试一个永远不会成功的请求，故提示「这条反馈已失效，无法再作答」。

#### 为什么修复前测试全绿（三处假绿）

| 既有测试 | 它断言了什么 | 漏了什么 |
|---|---|---|
| `spb_api` 全包 | **零条** `resolveFeedback` 用例 | 路径与请求体从未被验过 |
| `apps/spb_desktop/test/router_chat_test.dart` | `containsPair('correct', true)` | 断言的正是**错误键名**，把 bug 固化成了预期 |
| `apps/spb_mobile/test/router_chat_test.dart` | `containsPair('correct', false)` | 同上 |
| `conversation_page_timeline_test.dart` | 「点击回调收到 token 与 bool」 | 只测回调被调用，不看卡片后续状态 |

#### 本轮补的用例（共 11 条）

| 层 | 用例 |
|---|---|
| `spb_api` 契约（真实 `HttpServer`） | 肯定回执 `reply='准确'` 且**不含** `correct` 键；否定回执 `reply='不准确'`；token 原样进路径；404 抛 `HttpError` |
| `spb_features` | 提交成功后**本地置灰**（显示「已反馈」、按钮 `onPressed == null`）；提交失败提示且**保留可点**；404 提示「已失效」而非「提交失败」 |
| 两端 router | 断言改为 `containsPair('reply', …)` + 显式断言不含 `correct` |

#### 反向验证（实测）

| 改坏 | 结果 |
|---|---|
| 请求体改回 `{'correct': bool}` | `spb_api` 契约 **2 条失败** |
| 去掉 `_submittedFeedback` 乐观置灰 | 「提交成功后本地置灰」**1 条失败** |
| 失败也置灰 | 「失败时保留可点」**1 条失败** |

#### 与 TTL 的关系（**别再往那个方向修**）

`AttributionFeedbackTTL` 已是 **24h**（`domain.go:35`，按 kind 分派见
`InteractiveRequestTTLForKind`），生产实测 `expires_at - created_at = 24.0h`，
2026-10-18 起生效。用户报障时 34 条请求、0 条标注——**在请求根本发不出去
的情况下，TTL 多长都拿不到数据**。

「事件不超时、等归档后自然不能改」这个提案**不成立**，三条硬依据：

1. **`pending` 行的存在本身就是「待答」语义**。`LatestPendingAttributionFeedback`
   取「本 group 最近一条 pending」作隐式锚点（IM 纯文本路径）。永不超时 = 三个月前
   的请求仍可能被一句无关短回复命中。代码为此已单独加了
   `ImplicitAttributionFeedbackWindow = 2h`，但那只是**查询侧**的窄窗。
2. **归档拦不住回执**。`requireOwnedGroup` 的 SQL 是 `WHERE id = ? AND user_id = ?`
   ——**不校验 status**，且 `feedback_resolve.go` 的 handler 根本没调它（只有
   `currentUser` + token 直查）。要做到「归档即失效」得新增一道 status 校验。
3. **`pending` 堆积会污染去重闸**。`CountPendingInteractiveRequestsByGroup`
   的语义是「同 group 不重复问」，永久 pending 会让该 group 的后续反馈永久被堵。

注意三者是**不同的量**，不该合并：`chat_events` 保留（永久，eventretention
白名单明确保 `routing_feedback_request`）/ 回执窗口（24h）/ 隐式锚点窗口（2h）。

#### 6.28.2 TTL 的实质优化：不改数值，改它的三个实现缺陷（2026-10）

上一节论证了「24h 这个数值不该动」。用户随后要求「优化 TTL」——正确的解读是
**优化 TTL 的实现**，而不是调那个数字。实测（bcc，36 行 `chat_confirmations`）
确认了三个真实缺陷，全部与数值无关：

| # | 缺陷 | 后果 |
|---|---|---|
| 1 | `HasPendingChatConfirmation` **不按 kind 过滤** | 一条 pending 的归属反馈会让该 group 在**24 小时**内建不出任何确认卡，且完全静默 |
| 2 | TTL 是**编译期常量** | 调一个数字要重新构建 + 部署整个 `go-api`；`domain.go` 注释自己早就预留了「如需运维按部署调谐，再升级到 runtimeconfig」 |
| 3 | 客户端**无从知道卡片已失效** | 请求事件 payload 不带 `expires_at`，而回执过期后服务端统一 404 → 用户点一张早已过期的卡，「点了没反应」 |

##### 缺陷 1：确认卡被反馈静默吞掉

`HasPendingChatConfirmation`（`internal/repo/sqlite/schedules.go`）是
`EnsureConfirmationCard` 的**去重闸**：有 pending 就不建新卡。而归属反馈与确认卡
**共用 `chat_confirmations` 表**，只是 kind 不同。

历史上两者 TTL 都是 10 分钟，不过滤 kind 也无大碍。24h 之后：

```
Turn A 完成 → 发归属反馈 → 一行 pending 挂 24h
Turn B 需要用户确认 → 去重闸看到 pending → 跳过
                    → 不发 confirmation_required → 用户永远看不到卡
```

两个 kind 的 pending 语义**本来就不同**：确认卡 pending = 「有一个 turn 卡在那里
等人拍板」（阻塞、必须处理）；反馈 pending = 「有个可选问卷还没填」（不答无害）。
拿后者去堵前者是**语义错位**，不只是过滤漏项。

修法：SQL 加 `AND kind <> ?`（参数 `domain.KindAttributionFeedback`）。

⚠️ 当前生产 `ARBITER_MODE` 未设置（默认 shadow → `commitConfirm` 不建卡），故
这个缺陷是**潜伏态**——一旦切 `enforce` 立刻生效。而它**没有任何日志**：
`skip, group already has pending` 看起来就像一次正常去重。

##### 缺陷 2：TTL 改为可热调（runtimeconfig）

只让**归属反馈**可覆盖，确认卡保持编译期常量——后者的寿命不是产品选择而是结构
约束（它挂在 pending turn 上，turn 的墙钟预算就是上限；调大只会让「卡还在但 turn
已经死了」变得可能）。

| 层 | 改动 |
|---|---|
| `runtimeconfig.Snapshot` | 新增 `AttributionFeedbackTTL`（`runtime.attribution_feedback_ttl_seconds`） |
| `runtimeconfig.apply` | `>= 0` 才写入——**0 是合法值**（「不覆盖，用 domain 默认」） |
| `domain.InteractiveRequestTTLForKindWithOverride` | 新函数；`override <= 0` 回落到 `InteractiveRequestTTLForKind` |
| `chatgate.IssueInteractiveRequest` | 新增 `feedbackTTLOverride time.Duration` 参数 |
| `chatpipeline.Pipeline.attributionFeedbackTTL()` | 从 `runtimeCfg.Current()` 读 |
| `runtimeCatalog` + `envValueForKey` | 登记（**漏任一处即静默失效**，见 [§6.26](testing.md) 的三处登记规则） |

⚠️ **`envValueForKey` 必须返回 domain 默认的 24h，不能走 default 分支的 0**：
页面把 0 展示给管理员会被读成「功能关闭」。这与 `runtime.gate_timeout_seconds`
曾经踩过的坑同型——**守卫精确抓到了这一处**（`TestRuntimeCatalogEnvValueResolvable`
在只加了 catalog、没加 `envValueForKey` 时立刻 FAIL）。

⚠️ **`0` 的语义是「不覆盖」而不是「立即过期」**：`Snapshot` 的零值就是 0，故
「没配这个参数」时走的就是这条路径。方向写反会让所有反馈请求在签发的同一秒失效，
现场表现是「卡片点一下就说过期」，**比不配置更糟**。

##### 缺陷 3：把有效期下发给客户端

`GET /api/chat/turn-runtime` 新增 `attribution_feedback_ttl_seconds`。客户端用
「事件 `createdAt` + TTL」自行判定失效并**置灰为「已失效」**，把 404 从主路径
降为兼容路径（旧事件 / 时钟偏差）。

| 层 | 改动 |
|---|---|
| `server/chat_runtime.go` | 响应新增字段；下发**生效值**（含管理员覆盖），不是编译期常量 |
| `spb_models.TurnRuntime` | `attributionFeedbackTTLSeconds` + `attributionFeedbackTTL`（上限 7 天，`null` = 未下发） |
| `spb_domain.FeedbackRequestItem.isExpired({ttl, now})` | 纯判据，`now` 可注入便于固定时钟 |
| `spb_domain.ChatStreamController` | 与 `_turnTimeout` 同批记下（同一次 HTTP 往返） |
| `spb_features.FeedbackRequestCard` | 新增 `expired` 参数 |
| `spb_features.ConversationPage` | `expired: item.isExpired(ttl: _feedbackTTL)` |

⚠️ **`expired` 不能折进 `resolved`**。若合并，过期卡片的标题会写成「已反馈」
——用户**没答过**，那是在说一件没发生的事。与 §5.4「没有终态事件就不写已中断」
同一取向。故卡片是三态：`已反馈` / `已失效` / `这次归属准确吗？`（图标也分开：
`task_alt` / `timer_off_outlined` / `rule`）。

⚠️ **`ttl == null` 时 `isExpired` 恒 false**（旧版后端）：把「未下发」当成
「立即过期」会让所有卡片一次性变灰，比不判定更糟。同 `TurnRuntime.clientTurnTimeout`
对 0 的处理取向。

⚠️ **`canResolve` 有意不包含有效期判定**：它拿不到 TTL。若把 TTL 折进去，就得给
getter 加参数、改所有调用点——那是一次接口变更，不是「顺手修个 bug」。故判据分成
两个：`canResolve`（token + resolved）与 `isExpired(ttl:)`，调用方两者都看。

##### 数据依据（bcc 实测，2026-10-21）

| 观测 | 值 | 说明 |
|---|---|---|
| `chat_confirmations` 总行数 | 36 | 全部是 `attribution_feedback`（无确认卡，因 Arbiter 是 shadow） |
| 按 TTL 分组 | `0.2h`×30 expired / `24.0h`×3 expired + 1 pending + **2 resolved** | 24h 生效后回执率从 **0/30** 变成 **2/6** |
| 两条 resolved 的作答耗时 | **1.8 分钟**、**13.6 分钟** | 后者超过原 10min TTL，直接佐证 24h 的必要性 |
| 单 group 一天内请求数 | 23（`fd648ced`） | 全 expired（10min 时代的产物） |
| 表占用 | 28 KB | 清理**不是**当前瓶颈，故本轮**未**加保留期 janitor |

⚠️ 第 3 行是本轮**没有**调数值的依据：数据证明 24h 是对的。故「优化 TTL」落到
实现上——修复 3 个会让它**静默失效**的缺陷，而不是再猜一个数字。

##### 新增用例（Go 7 条 + Flutter 12 条）

| 文件 | 条数 | 钉住 |
|---|---|---|
| `internal/repo/sqlite/has_pending_confirmation_test.go` | 3 | 反馈 pending **不**堵确认卡；真确认卡仍拦；已过期不算待处理 |
| `internal/chatgate/interactive_request_ttl_test.go` | +2 | 覆盖值只作用于归属反馈（确认卡仍 10min）；**0 = 回落默认**（不是立即过期） |
| `internal/server/chat_runtime_test.go` | +1 | 下发 domain 默认 24h（**不是 0**）；覆盖后下发覆盖值 |
| `packages/spb_models/test/turn_runtime_test.dart` | +6 | 解析 / 未下发为 null / 0 与负数 / 7 天截断 / 恰好 7 天 / 字符串数字 |
| `packages/spb_domain/test/feedback_request_item_test.dart` | 10 | `isExpired` 六态（超/未超/恰好/ttl=null/已 resolved/时钟偏差）+ `canResolve` 四态 |
| `packages/spb_features/test/chat/conversation_page_timeline_test.dart` | +2 | 过期置灰为「已失效」且**不**显示「已反馈」；TTL 未下发时保持可点 |

##### 反向验证（逐条实测）

| 改坏 | 结果 |
|---|---|
| `HasPendingChatConfirmation` 去掉 `AND kind <> ?` | 1 条失败（`归属反馈的 pending 行不应让确认卡去重闸返回 true`） |
| `InteractiveRequestTTLForKindWithOverride` 忽略 override | 1 条失败（实际 86400s，期望 5400s） |
| override 误用到所有 kind | 1 条失败（确认卡 5400s，期望 600s） |
| `override > 0` 改成 `>= 0` | 1 条失败（0 时实际 600s，期望 86400s） |
| 页面 `expired: item.isExpired(...)` → `false` | 1 条失败（找不到「已失效」） |
| `isExpired` 里 `ttl == null` 改成 `return true` | **5 条失败**（全部卡片变灰） |

⚠️ 最后一项的反向验证**踩了一次自己的坑**：用 `git checkout` 还原时把
`conversation_item.dart` 的**新增代码整段冲掉了**（那是未提交的工作区改动）。
反向验证若用 `git checkout` 还原，必须确认该文件**没有未提交的新增内容**
——本轮改用 `cp` 备份/还原。

### 6.48 「多轮之后查看大块正文时向下滚动丢内容」（2026-10）

**症状**（用户报障）：聊了几轮（其中有一条很长的回复），回头翻到那条长回复的
中间继续往下滚——**那一大块正文消失了**，时间线直接跳到别的内容。

#### 根因：不是渲染问题，是**数据被裁掉了**

服务端每产出一个 token 就发一条 `transient: true` 的增量事件
（`chatexec/pigo_core.go` 的 `handleUpdate` → `flushEventTransient`，只广播
不落库）。一个长回复能产出**上千条**，而 `ChatStreamController` 的缓冲区上限
是 `maxBufferEvents = 2000`，超了就从**头部逐条**丢。

而 `EventReducer.reduce` 是**全量重算**（每次 emit 都从缓冲区重跑一遍）——
丢头部等于把归约的输入掐掉一截。三个用户可见的后果：

| 现象 | 机制 |
|---|---|
| 整轮对话消失 | 丢的那一段里含 `user_message` / `start`，该轮从 `items` 里彻底不见 |
| 回复开头被截掉 | 只丢了它的前几百条增量 |
| 气泡先塌成十几像素再一个字一个字重新长出来 | item 的 `id` 取自**首条幸存增量**的 eventId → `ValueKey(item.id)` 每来一条事件就变一次 → `AssistantMessageBubble` 的 Element 销毁重建 → `gpt_markdown` 的增量解析状态（`_engine`）全丢 → 回到「从头揭示」 |

复现实测（`spb_features` 的 scratch 用例，修复前）：一条已完结的 120 段大正文
（高度 4379.9），用户滚到 `pixels≈1886`（它中间），随后另一轮推 2100 条增量
→ 缓冲撞破 2000 → `大正文高度=-2.0`（已不在树上）、
`归约结果里还有大正文: false`。

#### 修法两道（缺一不可）

**① 紧邻同类增量在入缓冲前合并**（`_coalesceIntoTail`）。

合并条件**全部**满足才并（任一不满足就退回独立入缓冲）：

| 条件 | 为什么 |
|---|---|
| 两条都是 `isIncremental`（`transient` + `{message, thought}`） | 权威帧要**替换**而非追加，合并会篡改语义 |
| `turnId` / `eventType` / `sessionId` / `agentId` 相同 | 跨轮或跨段落合并会把两段文本拼到一起 |
| 两条 payload **都恰好一个键**，键名相同且 ∈ `{text, content, message}`，值为 `String` | 多键 payload（未来服务端可能加 `index` / `role`）合并会丢字段 → **安全降级为不合并** |
| 缓冲尾就是这两条（中间无其他事件） | 合并只对「紧邻」成立 |

合并后保留**首条**的 `eventId` / `seq` / `globalSeq` / `createdAt` / `transient`
等全部元数据，只把文本拼在 payload 里。

⚠️ **保留首条 id 是刻意的**：归约层的增量分支本来就把文本**追加**到
`currentAssistantIdx`，故合并与不合并的归约输出**逐字相同**（有用例钉住）；
而 item 的 `id` 由首条增量决定（空 eventId 的本地标识见 §6.85）→ **流式全程不变** → 没有
`ValueKey` 抖动、没有 Element 重建、没有 `gpt_markdown` 重新揭示。

一个 2600 条增量的回复现在只占 **1 个槽位**（修复前必然触发裁剪）。

**② 裁剪改为按轮整段丢弃**（`_turnBoundaryAtOrAfter`）。

从 `excess` 往后找第一个 `turnId` 与前一条不同的位置——那里是一轮的起点，从
它开始丢就完整丢掉了前面若干轮。**绝不切在一轮中间**。

- 向后找（而不是「就近取整」）：只会多丢、不会少丢，缓冲一定回到上限以下
  （硬保证）。
- 整个缓冲区属于同一轮时没有边界可切 → 退回逐条丢头部 + `SpbLog.warn`
  （**诚实降级**：按轮丢就等于全丢，比逐条丢更糟）。合并让这条路径变罕见
  （需要单轮 >2000 条**落库**事件）。
- 降级期间的 warn **只记一次**（`_singleTurnTrimWarned`）：单轮超限时每条新
  事件都会触发一次裁剪，每条都 warn 会一秒刷满 500 条的诊断环形缓冲
  （[§6.20](runtime-and-ops.md)），把真正的异常扫掉。

#### ⚠️ 被否决的方案：丢掉终态轮次的残留增量

考虑过「`done` 之后把该轮的 transient 增量从缓冲区里剔掉」——能进一步省槽位，
但**会改变 item id**（从首条增量的 eventId 变成权威帧的 eventId），于是轮次
结束的那一刻会 remount 一次气泡，把「塌掉再重新长」的症状重新引进来。故不做。

#### ⚠️ 已知边界（修复前就存在，本轮未动）

- **`loadOlder` 在上限处是空操作**：`_buffer.insertAll(0, page)` 之后
  `_trimBuffer()` 从头部丢——刚插进去的那页会被原样丢掉，用户看到「翻页转了
  一圈什么都没变」。修它要改翻页语义（「前插时临时提高上限」还是「翻页时暂停
  裁剪」需要产品决定），故只记录不改。
- **`_oldestLoadedGlobalSeq` 不随裁剪抬高**（既有且刻意）：否则被裁掉的事件
  会被重新拉回来再裁掉，形成抖动。
- **单轮超长时仍会截断头部**：合并只消灭「每个 token 一条事件」这个主因；
  若单轮真有 >2000 条**落库**事件（例如上万次工具调用），逐条丢头部仍会
  截断它。这是上限本身的取舍（§6.23 实测 2000 条一次归约要 1767 µs）。

#### 测试（domain 6 条 + page 2 条）

| 层 | 用例 | 钉住 |
|---|---|---|
| `spb_domain` | 2100 条增量只占 1 个槽位，且正文完整、item id 恒定 | 合并生效 + `id == inc_0` + 总长度等于全部拼接 |
| 同上 | 合并后的归约结果与「逐条独立事件」逐字相同 | 合并是**纯优化**，不得改变输出 |
| 同上 | 不同 turn / 不同事件类型 / 中间夹其他事件时不合并 | 逐条断言 `bufferedEventIds`（比总数更不容易算错） |
| 同上 | 按轮裁剪：整轮丢弃，绝不切在一轮中间 | 每轮 **137** 条（与 2000 不对齐）→ 按轮丢与逐条丢必然分道 |
| 同上 | 整个缓冲区属于同一轮时退回逐条丢头部 | 单轮降级路径 |
| 同上 | 真实事件序列：14 轮对话全部保留 | `user_message`→`start`→N 增量→权威帧→`done`，修复前只剩 `turn_4..turn_13` |
| `spb_features` | 用户正读着一大块正文时，后续流式增量不得把它挤掉 | 用户滚到中间 → 另一轮流式 2100 条 → 大正文**仍在**（数据层 + widget 层都断） |
| 同上 | 单轮流式 2100 条增量：item id 恒定、正文从第一段开始 | 修复前 `id == inc_100`、正文从「段100。」开始 |

#### ⚠️ 反向验证踩到的坑（写这类用例时必看）

**「每轮 100 条」让按轮裁剪的用例假绿。** 最初写 25 轮 × 100 条 = 2500 条
（超出 500），断言 `ids.first == 'e500'`。但 500 恰好是 100 的倍数——**逐条丢
头部 500 条**与**按轮丢 5 轮（500 条）**得到完全相同的结果。反向验证时把
`_turnBoundaryAtOrAfter` 改成 `null`（退回逐条丢），用例**仍然全绿**。

修法：每轮取 **137** 条（与 2000 上限不对齐）。20 × 137 = 2740 → 按轮丢 6 次
= 822 条（剩 1918，`ids.first == 'e822'`），而逐条丢会剩 2000 条
（`ids.first == 'e740'`）——两种实现必然分道。

这与 [§6.17](testing.md) / [§6.33](build-and-release.md) / [§6.43](sync.md) 是同一类教训：**一个会在错误实现上变绿的用例，
比没有用例更危险**。

#### 连带调整的既有用例（不是放宽断言）

| 文件 | 调整 | 为什么 |
|---|---|---|
| `chat_stream_controller_emit_test.dart` | 填充事件的 `turnId` 改为互不相同 | 2000 条同轮事件会被合并成 1 条，`bufferedEventCount == 2000` 的前置断言不成立 |
| 同上 | 新增断言「300 条增量只占 1 个槽位」 | 直接钉住合并 |
| `conversation_page_row_keys_test.dart`（§6.18） | 填充事件的 `turnId` 统一为 `turn_batch` | 该用例要构造「批量卡被裁剪拆散」——**整个缓冲区属于一轮**才走单轮降级路径（文件头新增一节说明为什么现在仍能构造出这个场景） |
| `chat_stream_controller_history_test.dart` 的 `pushMany` | 每条 `heartbeat` 用不同 `turnId` | 同轮会被按轮裁剪整段丢掉，且降级路径每条记 warn（实测刷上百行） |

### 6.50 发送的乐观回显与 pending（「发送中」）生命周期（2026-11，issue #52）

**症状**：点「发送」后到服务端响应落地之间，时间线上**什么都没有**。网络慢时
用户看到的就是「点了没反应」，于是重复点、或以为丢了又重打一遍。

`.send()` 原本是 `await _api.sendMessage(...)` 之后才注入回显——即「乐观」二字
只覆盖了「不等 SSE」，并没有覆盖「不等 HTTP 响应」。本轮把回显提前到**请求发出
之前**，并给它一个显式的 `pending` 状态。

#### 三段生命周期（`ChatStreamController.send`）

| 阶段 | 动作 | UI |
|---|---|---|
| 请求在飞 | `injectLocalUserMessage(pending: true)`，**同步**注入 | 正文半透明 + 「发送中…」+ 无复制入口 |
| 响应成功 | `_settleLocalEcho(echoId, …)` **原位转正**（关 pending、落真 turnId） | 正常气泡 + 复制入口 |
| 响应失败 / 入队 | `_removeLocalEcho(echoId)` | 气泡消失（入队时「待发送」条是另一个 UI，issue #30） |
| 权威 `user_message` 帧 | 归约层按 **turnId** 原位合并（id 换成服务端 eventId） | 不变（不产生第二个气泡） |

事件仍是 `transient: true` 且不调 `recordEventId`——**乐观回显绝不能推进 SSE
游标**，否则重连以它为 cursor 请求回放会跳过其后的权威帧（§5.4）。

#### 六个不得违反的点

**1. turnId 为空也必须转正（原缺陷）。** `SendMessageResult.turnId` 可为空：
反馈回执（`feedback_recorded`）**不建 turn**，此后不会再有权威帧。若
`_settleLocalEcho` 在 `turnId.isEmpty` 时提前 return，那条气泡会**永久**显示
「发送中」。故转正分两档：turnId 非空则换上真 turnId（可被权威帧去重）；为空则
**只关 pending**、保持无 turnId（此时无权威帧可去重，宁可不合并也不要永久转圈）。

**2. `echoId` 是精确定位键，必须唯一。** 它此前只是「本地项」的标记，现在被
`_settleLocalEcho` / `_removeLocalEcho` 用作 `indexWhere(eventId == …)` 的
定位条件。`'local-<microseconds>'` 在同一微秒内两次注入会**撞车**（outbox 批量
投递路径真实会发生），于是转正命中错误的回显。故加 `_echoSeq` 单调计数。

**3. 找不到回显时**不重新注入**。`_settleLocalEcho` 里 `idx < 0` 意味着缓冲
已不含它（切 group 清空）。此时重新注入会把旧对话的消息塞进**当前**（另一个）
对话的时间线；服务端权威帧自会把它渲染回来。

**4. pending 期间隐藏复制入口。** 内容此时可能被 outbox 改写或被失败移除，
复制只对已定稿内容有意义。同理透明度只降 alpha（0.6）、**不改写文本**——
「重发」是按文本找原输入的（§6.14）。

**5. 失败与入队都要移除回显。** 入队不是「成功」，它有自己的「待发送」条；
两边都留着就是同一条消息出现两次。

**6. 只有 `send()` 用 pending。** 两处**有意**不带：

| 路径 | 为什么不带 |
|---|---|
| `QuickCaptureUseCase.submit(echoInto:)` | 无归属入口在拿到归属 `group_id` **之前**不知道该注入哪个控制器，注入天然发生在响应之后 |
| outbox 投递成功回调 `_injectEcho` | 消息早已落库（turnId 是真的），没有「在飞」窗口 |

回填/离线缓存路径同理不会误显示：`pending` 只在客户端注入时写入，服务端事件
不带该键，归约按 `ev.payload?['pending'] == true` 解析（**只认字面 true**，
字符串 `'true'` 落回 false——宁可不显示，也不要一条已落地的消息永远转圈）。

#### 测试

| 层 | 文件 | 钉住 |
|---|---|---|
| `spb_domain` | `chat_stream_controller_send_pending_test.dart`（10 条） | 在飞渲染 / 原位转正不新增第二条 / 权威帧合并后 id 换成服务端 / turnId 为空也关 pending / 失败移除（可重试则同时入队并抛 `MessageQueuedError`）/ 不推游标 / 同微秒 id 不撞 / 在飞期间切 group 不串场 / dispose 后响应到达不抛 |
| `spb_domain` | `event_reducer_test.dart` 的 `pending 键只认字面 true` | 四种 payload 形态的解析 |
| `spb_features` | `item_widgets_test.dart`（3 条） | 「发送中」+ 无复制入口 / 常态反之 / alpha 0.6↔1.0 且文本不改写 |
| `spb_features` | `conversation_page_send_test.dart`（1 条） | **页面逐条把 `item.pending` 传给气泡**（pending 与已落地并存时各只显示一次） |

测试夹具 `_HangAdapter`（同文件内）挂起 POST、由测试手动放行。两个必须知道
的细节：

- **`waitForRequest()` 必须轮询而不是只等一个轮次**：dio 的拦截器链要走
  **三个**事件循环任务才调到 `fetch`（实测第 1、2 轮 `calls == 0`）。等一次就
  `resolve` 会作用在空队列上（`removeLast` 抛 `RangeError`），看起来像控制器
  有 bug，实为测试时序写错。
- **`sse.push` 之后必须转一个轮次再 `flushEmit()`**：broadcast 流的投递是异步
  的，同步归约看到的是**旧缓冲**（表现为「权威帧没合并」的假缺陷）。

#### 反向验证（8 项逐条实测）

| 改坏 | 失败用例数 |
|---|---|
| `_settleLocalEcho` 在 `turnId.isEmpty` 时提前 return | 1 |
| `echoId` 去掉 `_echoSeq` 后缀 | 1 |
| 失败分支不调 `_removeLocalEcho` | 2 |
| `_removeLocalEcho` 的 `removeWhere` 条件永假 | 2 |
| `send()` 注入时不带 `pending: true` | 3 |
| 归约层 `== true` 改成 `!= null` | 1 |
| 页面把 `pending` 写死 `false` | 1 |
| 气泡无条件渲染复制按钮 | 1 |

⚠️ **最后一轮反向验证抓到了用例自己的假绿**：「同微秒」那条在重构时把最直接的
`expect(id1, isNot(id2))` 删掉了，只留下间接断言（「send 的转正不影响先注入的两
条」）——而 id 碰撞时间接断言**照样绿**（send 自己的回显 id 不受影响，转正命中的
是第一条而非第三条，「两条 pending 都还在」仍然成立）。补回直接断言后破坏才变红。
这是 [§6.17](testing.md) / [§6.33](build-and-release.md) / [§6.43](sync.md) / §6.48 同一类教训：**优化用例时删掉的直接断言，往往
正是唯一有效的那条**。

#### 有意不做

- **不给 quick capture 加 pending**：见上表，那条路径拿不到归属就无处注入。
- **pending 不做超时提示**：§5.8 的看门狗计的是「turn 起跑后无进展」，而 pending
  窗口在拿到响应的那一刻结束——给它单独一条计时器会把「服务端慢但正在处理」也
  判成异常。真断线时表现是「发送中」一直转，与 §5.8 的 stale 提示是两条独立信号。
- **失败后不把文本回填输入框**：composer 的 `_submit` 先 `clear()` 是既有语义
  （见 `message_composer.dart`），本轮只保证「幽灵气泡不留」。
- **不在 pending 气泡上放「取消发送」**：取消一个在飞的 HTTP 请求需要 cancel
  token 贯通到 `ChatApi`，且服务端可能已经收下——那会产生「UI 说取消了、turn
  却建出来了」的更坏状态。
- **不持久化 pending 项**：它是「这一刻的在飞状态」，重启后既没有对应的请求在
  跑，也无从判断服务端是否已收到（与 [§6.43](sync.md)「不持久化探测结果」同一取向）。
  真正需要跨重启不丢的是**离线队列**（issue #30），那是另一条路径。

### 6.56 group 用量（token 消耗）展示：REST 权威 + SSE 增量 + 重连对账（2026-11，对齐 Go `4a05176c` / `20874489`）

上游把「这段对话花了多少 token」做成了两个面：turn 收尾发一条 `token_usage`
业务事件（持久化、可回放），加一个聚合端点
`GET /chat/groups/:id/usage-summary`。客户端据此在对话页顶部读数区拆出两行：
**Token 消耗（账单）**与**上下文窗口（水位）**——后者是既有 `context_update`
的展示，本轮补前者。

#### 语义约束（全部有上游代码依据，勿凭直觉改）

| 约束 | 依据 |
|---|---|
| `token_usage` 是持久化业务事件，**不进** timeline 渲染白名单，但带合法 `eventId` → 走通用 buffer/cursor 路径，SSE 游标照常推进 | Go broker：`EventTokenUsage` 未列入 `timelineVisible`；webapp 同样不渲染它 |
| `cached_tokens` 是 input 的子集，只括注（「输入 100（缓存 20）」）**不参与加总** | 加总即双计；webapp 同口径 |
| 总量以 REST `usage-summary` 为**权威**；SSE 到达时本地增量累加 `totals`；`by_agent` 不做本地合并（解析但暂不渲染） | webapp `use-workbench-state`：本地只给「顶部一行合计」，明细等下次 REST |
| `first_at` 提示「统计自 X 起（更早的会话无记录）」；usage 缺席不发零值事件 | Go `omitempty`：`calls==0` 时 `totals` 字段缺省、`first_at`/`last_at` 可能缺字段 |
| `calls` 增量 = **+1**（事件条数），不用 payload `calls`（那是对话框到当前值，不是增量） | 后端 `COUNT(*)`；webapp `usage + 1` 同型 |
| `total_tokens` 缺失按 0 处理 | Go 零值省略 |

#### 数据流

```
进入对话 / 切对话        → GET usage-summary（unawaited，失败静默）→ baseline
SSE token_usage 到达      → 只在 _onFrame 实时路径增量（_backfill/loadOlder 不加，REST 基线已含）
SSE 重连（connected）     → _loadUsageSummaryQuietly() 再对一次账（成功才覆盖，失败保留本地读数）
切对话                    → _resetUsageSummary（防串场）
```

三个易写错处：

1. **重连对账必须跳过「全局模式」**（`ensureConnected()` 建的列表页连接，
   `groupId == null`）：否则每次全局重连都为当前未打开的对话发一次账单请求。
   与 `refreshUsageSummary()`（页面主动刷新，要求非空 group）语义区分。
2. **基线落点带归属校验**（`_disposed || _groupId != groupId`）：切对话后晚到的
   响应不得写进新 group 的读数（竞态有专门测试，用 `_UsageGate` 拦截器门控）。
3. **本地增量只补 `firstAt`（不覆盖）与 `lastAt`（只前进）**：事件时间是真实的，
   REST 的 `first_at` 也是真实的，两者应一致；覆盖会丢「统计起点」。

#### 读数区 UI（2026-11 压缩：默认收起为一行）

`_UsageBar`（`conversation_page.dart`）渲染条件
`(_contextUsage?.hasData) || (_usageSummary?.hasData)`——只有上下文也渲染，
只有账单也渲染，两者并存时同一条 bar。**初版把「Token 消耗 / 输入输出明细 /
上下文水位」纵向堆三行，用户报「左上角统计占太多纵向空间」**——它是读数，
不该比正文更占地方。现改为：

- **收起态（默认）**：一行。`Wrap` 并排「Token 消耗 150 · 请求 3 次」与
  「上下文 50K / 200K」chip；320dp 放不下时 Wrap 自动折到第二行（行内折行，
  不是 RenderFlex overflow——**勿改回单行 Row**，突变验证过会炸）；
- **明细行（输入 / 缓存 / 输出）只在点按展开时渲染**，右侧小箭头（上下三角）
  提示可展开；整条 bar 可点（`InkWell`），无明细可展开时不吞手势；
- `first_at` Tooltip 挂在**明细行**上（收起时看不到统计起点，展开才有——
  可接受：它是低频核实信息）。

| key | 位置 | 内容 |
|---|---|---|
| `conversation-usage-tokens` | 收起态 chip | 「Token 消耗 150 · 请求 3 次」 |
| `conversation-usage-breakdown` | 展开态 | 「输入 100（缓存 20） · 输出 50」；cached=0 不括注 |
| `conversation-context-usage-tokens` / `-cost` | 收起态 chip | 上下文水位 / 费用（Go 不发射，实际不渲染） |
| `conversation-context-usage` | 整条 bar | 渲染条件与视觉基调（surfaceContainer）不变 |

大数字 K 缩写（`formatTokenCount`：60K / 131.3K）；`by_agent` 明细暂不渲染
（数据已解析，留待 UI 需要）。

> ⚠️ 测试连锁影响：凡断言明细文案（`输入 … · 输出 …`）与 `first_at`
> Tooltip 的用例，必须先 `tester.tap(bar)` 展开再断言——收起态下它们不在树上。
> 总量 chip（`conversation-usage-tokens`）不受影响，收起态即可见、SSE 增量
> 即时刷新。

#### 测试与两个实测教训

| 层 | 文件 | 覆盖 |
|---|---|---|
| models | `group_usage_test.dart`（+471 全包） | `incrementedByEvent` / `deltaFromEventPayload` / `burnedTokens` / `plus` / omitempty 容错 |
| api | `chat_api_contract_test.dart`（+41） | 真实 `HttpServer` 契约：路径无 `/api` 前缀、全 snake_case |
| domain | `chat_stream_controller_usage_test.dart`（13 条） | 基线拉取 / SSE 增量 / **重连对账** / 全局模式跳过 / 切对话重置 / 竞态丢弃 |
| features | `conversation_page_usage_test.dart`（13 条） | 渲染 / **默认收起·点开见明细·再点收起** / cached 括注 / K 缩写 / first_at Tooltip（展开态）/ 320dp 窄屏 / `wireUsageSummary: false` 不渲染 |
| 两端 router | `router_chat_test.dart` 各 +1 | 接线断言（见下） |

**教训 1：`http_mock_adapter` 的 handler 计数不可信。** 注册 `onGet(path, handler)`
时 handler 可能在**注册阶段**就被 adapter 内部触发（`RequestHandling.onRoute`），
「handler 内 `requests++`」数出来的是注册次数。domain 层的请求计数改用
`_UsageProbe extends Interceptor`，在**真实请求路径**（`onRequest`）计数并即时
resolve 响应。

**教训 2：router 层只能守「流接上了」，守不了「读数渲染出来」。**
`chatStreamControllerProvider` 是 `autoDispose.family`，进路由时控制器会被换过
一次（`_focus` 在异步间隙里先 `read`、`build` 里的 `watch` 才建立住），于是
**首次**基线响应总是落在一个已 dispose 的控制器上、被归属校验丢弃（实测：
`DBG usage ok` 后紧跟 `DBG dropped disposed=true`）。稳定断言渲染需要 harness
提供控制器注入点，目前没有。故 router 用例断言
`tester.widget<ConversationPage>(...).usageSummary != null`（漏接则读数永远不出现，
反向验证：删掉 `usageSummary: controller.usageSummary` → 两端各 1 条失败）；
渲染与增量语义由 features 层的 harness 用例覆盖（`wireUsageSummary` 开关 +
`settleBaseline` 用 `tester.runAsync` 真实等待 unawaited 基线）。

### 6.58 归属提示重构：`routing_selected` 合并进气泡，无聊原因零空间（2026-11）

**症状**：每条发出的消息下面都跟着一行「归属： fixed_reuse」。对话内发送的常态
（group 合法、原样复用）是**零信息量**的，却每个 turn 占一整行，把正文挤出视野。

#### 语义前提（全部有 Go 写端依据）

`routing_selected` payload 的三个字段（`pipeline_events.go`）：
`group_decision_reason`（原因）、`selected_group_id`（目标对话）、
`group_switched`（静默切换标记，Go 注释原文「用户未必知道消息跑到了别的对话」）。

两个关键维度**互相独立**，不能互推：

| 维度 | 说明 |
|---|---|
| reason 是否「无聊」 | `fixed_reuse` / `classify_reuse` 等 8 个复用类值 = 就落在当前（或既有）对话，零信息量；`create_new` / `fixed_new` 等 5 个新建类值 = 建了新对话 |
| 是否切换 | `classify_reuse`（复用了**另一条**相似对话）也可能伴随 `group_switched=true`——reason 无聊 ≠ 没切换 |

> 值表逐字对齐 Go 写端（`pipeline_routing.go` / `pipeline_classify.go` /
> `pipeline_events.go` 兜底），见 `routing_attribution.dart` 的文档注释，勿凭猜测增删。

#### 设计：三层分工

| 层 | 职责 |
|---|---|
| `spb_models` | `ChatEvent.routingSwitched` 访问器（读 `group_switched`） |
| `spb_domain` | ① `routing_attribution.dart`：`isRoutineRoutingReason`（8 值）+ `routingAttributionNotice`（**新建 > 切换**判定序，未知原因 fail-open 原样透传为徽标文案）；② reducer 把 `routing_selected` **合并进同 turn 的 `UserMessageItem`**（`routingReason`/`routingSwitched` 两字段，与 `agent_id` 继承同一模式），**`item.id` 不变**（不换 EventId，避免流式期间 `ValueKey` 抖动重挂） |
| `spb_features` | `UserMessageBubble` 内联徽标（labelSmall + 图标，tertiary 强调、Tooltip 带完整解释 + 原始 reason code） |

渲染决策：`routingAttributionNotice(reason, switched)` 返回 null（无聊 + 未切换）→
气泡零额外空间；否则徽标。**不另占时间线行**。

#### 三个易写错的点

1. **合并失败时的孤儿回退必须看 `switched`**：同 turn 用户气泡不在缓冲里时
   （空文本消息被跳过 / 缓冲裁剪边界），无聊孤儿**整条丢弃**，但「reason 无聊 +
   `switched=true`」的孤儿**必须保留**（静默切换是有信息量的）——故
   `RoutingNoticeItem` 带 `switched` 字段。⚠️ 页面层**不得**再判一次
   `isRoutineRoutingReason` 过滤：页面看不到 `switched`，会把这类行误杀
   （变异测试抓到：页面二次过滤 → 该场景 0 条用例失败，行为却错了）。
   **归约层是唯一守门员**。
2. **新建优先于切换**：`fixed_new` 必然伴随 `group_switched=true`，徽标应显示
   「已新建对话」（发生了什么）而非「已切换对话」（怎么发生的）。
3. **回退行 `_RoutingNotice` 文案与徽标共用同一映射**：旧文案「归属：
   `create_new`」改为「已新建对话」，未知原因仍原样透传（fail-open）。

#### 测试

| 文件 | 条数 | 钉住 |
|---|---|---|
| `spb_domain/test/routing_attribution_test.dart` | 13 | 全量 reason 表 / 优先级序 / 未知原因透传 / tooltip 内容 |
| `spb_domain/test/event_reducer_routing_test.dart` | 12 | 合并（id 不变 / agentId 继承 / 权威帧覆盖后仍保留）/ 孤儿三态 / 乱序边界（routing 先到 → 回退独立行，生产不可达：服务端同事务 user_message 在前 + 控制器按 globalSeq 排序） |
| `spb_features/test/chat/user_message_bubble_routing_test.dart` | 8 | 徽标渲染四态 / pending 隐藏 / Tooltip message 区分复制按钮的「复制」Tooltip |
| `spb_features/test/chat/conversation_page_routing_test.dart` | 5 | SSE → 归约 → 渲染端到端：fixed_reuse 全时间线零元素 / 徽标文案 / 孤儿回退 |

反向验证（逐条实测，`cp` 备份还原）：

| 改坏 | 失败 |
|---|---|
| 还原「一律产独立行」旧行为 | domain **7** + features 3 |
| 新建集合漏 `fixed_new` | **2** |
| 徽标对一切非 null reason 显示（不判无聊） | **4** |
| 合并丢 `agentId` 继承 | **1** |
| 页面二次过滤无聊孤儿 | **0**（⚠️ 假绿教训见上：这条变异暴露的是**页面实现错**而非用例缺——已改实现并补 `switched` 字段说明） |

#### 有意不做

- **不动 `routing_feedback_request`**（归属反馈卡）：那是另一条机制（用户评分），与本徽标无关。

### 6.64 时间线「数据面」快照：把「回复少了一大块」判成数据丢还是像素丢（2026-11）

#### 症状

用户报「有些对话会出现回复的大块内容消失」。此前只能猜：可能是 §6.48 的缓冲
裁剪、§6.18 / §6.50 的行路由、或 §6.51 的绘制层——三者修法完全不同，而现场
信息只有一句自然语言描述。

#### 判据（本次定死，排障按此分层）

| 现象 | 层 |
|---|---|
| 滚走再滚回**不会**恢复；对话内搜索（`searchConversationItems`）**搜不到**那段 | **数据层**（归约 `items` 里就没有） |
| 滚走再滚回**会**恢复；搜索**能**命中 | **渲染层**（§6.51 那一类） |
| 重开对话 / 换设备都没有 | **服务端**（落库或回放侧） |

第一条判据靠搜索：搜索是**对归约结果**做的，像素丢了但数据在 → 能搜到。

#### 根因（信息缺口，不是代码缺陷）

缓冲与裁剪状态全在 `ChatStreamController` 内存里，而导出报告只有「运行环境 +
最近 500 条日志」（§6.20 / §6.57）。裁剪日志本身按 30s 节流（不节流会一秒刷满
环形缓冲，见 `_recordTrim`），于是**「到底裁过没有」在报告里看不见**——报障时
无法区分「内容在客户端就没了」与「内容在、只是没画出来」。

#### 修法

1. 值对象 `TimelineDiagnostics`（`packages/spb_domain/lib/src/timeline_diagnostics.dart`）：
   缓冲条数 / 对话项数 / 助手正文总字符 / 逐轮字符（降序）/ 已加载 globalSeq 区间 /
   裁剪次数与最近一次丢留 / 是否来自缓存 / 缺口修复次数 / 游标是否存在。
   **只有数字与 id，没有正文**——报告会被贴进公开 issue。
2. **两档采集**（关键取舍）：缓冲满了之后每来一条事件就裁一次，而一次全量归约
   是 1767 µs（§6.23）——每次都采就把刚消灭的 O(n²) 请回来了。故拆开：

   | 字段 | 频率 | 代价 |
   |---|---|---|
   | 计数 / 区间（`withTrimStats`） | **每次裁剪** | O(1) |
   | 正文字符 / 逐轮明细 | 首次裁剪 + 每 30s + 每轮 `done` + 回填 + 缺口修复 | 一次归约 |

   代价是 `assistant_chars` 可能比实际值**偏大**（此后又裁掉了几轮），文档与报告
   都写明「判断是否被裁以 `trim_count` 为准，字符数只看量级」。
3. `TimelineProbe`（进程级静态）持有最近一份：导出发生在设置页，`ChatStreamController`
   是 `autoDispose.family`，此刻通常已 dispose；改成长驻只为供数据要多一条长连接
   的寿命（移动端耗电/流量），不划算。
4. 报告：`buildDiagnosticsReport(timeline:)` 渲染 `## 时间线快照`，**放在日志之前**
   （报障要回答的第一个问题是「正文在客户端就没了吗」，答案不该埋在 500 条日志里）；
   `exportDiagnosticsReport` 默认读探针。整段仍过 `redactSecrets`，且行内换行转义
   （与日志同口径）。无快照时整个小节省略——空节会被读成「采集挂了」。

#### 一个实测踩到的坑（已修）

`_backfill` 里写快照时读了一次归约，但缓冲被整段换掉后**没有置脏** → 读到的是
上一个对话的归约结果（现象：回填后快照的助手字符数恒为 0）。故把「缓冲变更 ⇒
归约失效」提到每个变更点（`_appendEvent` / `_backfill` / `_fallbackToCache` /
`loadOlder`），不再依赖后面的 `_emit()` 置脏。

#### 反向验证（`cp` 备份还原，逐条实测）

| 改坏 | 失败 |
|---|---|
| 去掉 `_patchProbeTrimStats()`（裁剪不再补计数） | **1**（`按整轮裁剪时计数逐次累加`） |
| 去掉 `_backfill` 里的 `_reductionDirty = true` | **1**（`回填完成即落一份快照`） |

#### 测试

| 文件 | 条数 | 钉住 |
|---|---|---|
| `spb_domain/test/timeline_diagnostics_test.dart` | 9 | 字段口径 / 报告小节 / 逐轮截断 / 探针覆盖与清空 |
| `spb_domain/test/chat_stream_controller_diagnostics_test.dart` | 8 | `done` 自动落快照 / 只含数字与 id / 裁剪计数与降级 / 日志节流 / 换 group 清零 / 回填基线 |
| `spb_core/test/logger_test.dart` | 5 | 小节位置在日志之前 / 无快照省略 / 换行转义 / 脱敏 |
| `spb_platform/test/diagnostics_export_test.dart` | 3 | 探针 → 报告 / 无快照省略 / 显式覆盖 |

#### 有意不做

- **不采正文或摘要**进快照（哪怕截断）：报告是公开的。
- **不在 build 路径算快照**：`timelineDiagnostics()` 是一次全量归约，只在上述低频点调。

### 6.65 断线回放缺口探测：服务端 500 条窗口外**静默**不回放（2026-11）

#### 症状

断线 / 切后台 / 换网络回来后，中间一段回复**永久**缺失（不刷新就一直在），
重开对话才恢复。与 §6.64 的数据层判据一致：搜索也搜不到。

#### 根因（服务端契约如此，本仓库不能改）

`../super_partyb/apps/go-api/internal/server/chat_stream.go`：

- `userStreamReplayLimit = 500`，`replayUserEvents` 按 **user 级**取最近 500 条
  **落库**事件，再在里面定位 cursor；
- cursor 不在窗口内 → `start < 0` → 返回 `nil` → **不回放、不报错、不发结束标记**。
  于是「超窗」与「真的没有新事件」在客户端**完全同形**；
- 回放后 `Flush()` 直接进 live 循环，**回放与实时之间没有分隔**（客户端无法从流本身
  判断「回放到此为止」）。

而客户端 `_backfill` 只在 `start` / `switchGroup` 调用，**重连不触发**，也没有
`globalSeq` 缺口检测——`spb_api` 里写的「超窗 → timeline 整段回填」在此之前
**只是注释，没有实现**（文档承诺 ≠ 实现，这次按实现补齐）。

#### 修法：探测式（服务端一行不改）

1. `SseState.connected` 的转移上 `_scheduleReplayGapProbe()`：延迟
   `replayGapProbeDelay`（默认 2s，让回放先到）；跳过 `_disposed` / `_groupId == null`
   （全局模式没有可回填的对象）/ 游标为空（首次连接）。
2. 探针拉 `groupTimeline(groupId, limit: 1)` 拿服务端该 group 的最新 `globalSeq`，
   与本地 `_maxBufferedGlobalSeq` 比。
3. **基线必须是「发请求之前」的值**（`atProbe = localMax`），响应到达后再等
   `replayGapSettle`（默认 600ms）复读一次：
   - 复读后 ≥ `serverMax` → 回放/实时已追上，**不回填**（这就是「探测跑在 SSE 前面」
     的正常情况）；
   - 复读后仍在动但还没追上 → 回放仍在推进，**重排**（最多 2 次）；
   - 复读后与基线相同且仍落后 → **判定缺口**：warn（带 `local_max_global_seq` /
     `server_max_global_seq` / `repairs`）+ `_backfill` + `_emit`，`_replayGapRepairs++`。
4. `_gapProbeTimer` 在 dispose / 换 group 时取消（不留指向已释放对象的计时器）。

#### 为什么不能「等流里出现缺口」

transient 事件 `globalSeq = 0`（不落库），回放与实时混在同一条流里，事件之间没有
连续序号保证——**流本身提供不了「中间少了」的信号**。只能另发一次 REST 问服务端
「你最新到哪了」。

#### 代价（明说）

判定缺口后走 `_backfill` 会**重建缓冲**：丢弃 `loadOlder` 拉回的更早页，滚动位置
可能跳一下。理由：缺口 > 500 条时内存里那 2000 条事件已不可信，数据正确性优先于
「不跳」。

#### 反向验证（`cp` 备份还原，逐条实测）

| 改坏 | 失败 |
|---|---|
| 去掉 `_onFrame` 里的 `_scheduleReplayGapProbe()` | **4**（`真缺口 → 整段回填` 等） |
| 基线改成「探测返回后再读一次」（真实踩过） | **1**（`回放仍在推进但一次追不上 → 重排`：实测直接跳到回填） |

#### 测试

`spb_domain/test/chat_stream_controller_gap_probe_test.dart`（8 条）：首次连接不探测 /
服务端无更新不回填 / 真缺口 → 整段回填 / 探测跑在 SSE 前面 / 重排后追上 /
本地无落库事件不探测 / 全局模式不探测 / dispose 取消挂起探测。

⚠️ 写这些用例时踩到 `http_mock_adapter` 的一个坑：`onGet(route, handler)` 的
`handler` **在注册时就被执行一次**（它只负责把响应存到 matcher 上），每次请求执行
的是它构造出的 `mockResponse`。故计数/副作用必须写进 `replyCallback` 的 data 回调里，
否则会得到「注册即计一次、页永远取第 0 页」——**那种错会让「回填根本没发生」的用例
也变绿**。

#### 与 §6.51 的边界（避免过度宣称）

本条修的是**数据层**（缺的那段本来没进归约结果）。§6.51 的绘制层取舍
（`addRepaintBoundaries: false`）**仍待设备复核**——「软件渲染下测试通过」不能
用来宣称设备 GPU 故障已修。两层判据见 §6.64 的表。

---

### 6.66 选 Agent 改为**纯本地**（对齐 webapp），不再每次点选都调 `/sessions/switch`（2026-11）

#### 问题：两个端对「换 agent」的语义不一致

webapp 自 `a1f9bcad`（2026-08-10）起把选择器改成纯本地：点选只写
`agentByGroup[groupId]`，服务端动作发生在**下一条消息**——请求体里的 `agent_id`
让 Go 的入队事务走 `ReplaceBinding`（`internal/chat/pipeline_events.go`：
`ReplaceBinding: req.AgentID != ""` → `chatbinding.Ensure`：归档该 group 的其余
owner 绑定、写一条新绑定，`session_id` 留 NULL 由 pigo 首轮自产）。

> 后续变更（2026-11-06）：服务端不再留 NULL，而是**继承旧 owner 的 `session_id`**
> （`chatbinding.Ensure` / `Bind(ResetKeepSession)`），即换 agent 只换归属与人设、
> 不断开对话。下文「上下文会断开」的描述仅适用于该日期之前的行为。
>
> 后续变更（2026-11-09）：未指定 agent、平台自动匹配把消息改派给另一个 agent 时
> 也**不再断开上下文**——服务端回退借用当前会话（turn metadata `session_fallback`，
> 归属保持粘性不建行）。客户端无感，无需任何改动。

Flutter 侧则是在点选时立刻 `POST /chat/groups/:gid/sessions/switch`，并为它加了
一个「上下文会断开」的确认弹窗。同一个服务端语义，两个客户端表现不同：webapp 的
断开会**静默**发生在下一条消息，Flutter 的断开发生在点选那一刻并要求点确认。

「两个端做同一件事有两种规则」比任何一种单独规则都糟——用户换来端用就会以为
「这个客户端出问题了」。故本轮以 webapp 为准对齐（webapp 是功能最全的参考端）。

#### 改成什么

| 动作 | 现在的客户端行为 | 服务端 |
|---|---|---|
| 点选 agent | 只写本地 `AgentChoiceStore`（键 = groupId），**不发请求、不弹确认**；AppBar 标签立刻跟着变 | 什么都不发生 |
| 点选「自动路由」 | 同上，但写 `AgentChoiceAuto`（不是清成 null——三态，见下）；标签变「自动路由」 | 什么都不发生 |
| 发消息 | `agent_id` = **有效值**（标签上那个）+ `routing.mode=manual`；有效值为 null 时不带 `agent_id`、`mode=auto` | 入队事务里重绑（见上） |
| 「清空上下文」 | **输入栏的独立按钮**（`MessageComposer.onNewSession`）：先弹确认框，确认后调 `/sessions/switch`（`force_new_session: true`），成功弹「已清空上下文」 | 立即归档 + 新绑定，`session_id` 置空 |

判据落在两处：

- 选人与清空是**两个组件**：`AgentSwitcher` 只做纯本地的选择（`selectAgent`，
  可传 null，菜单里没有任何会发请求的项）；「清空上下文」在
  `MessageComposer.onNewSession`。**不能合并**——合并后清空会退化成只改本地值，
  旧会话根本没被归档。
- 两端 router 的三态在**应用级** store 里：`AgentChoiceAuto` / `AgentChoiceAgent(id)` /
  没有条目，由 `AgentChoiceStore.choiceFor(groupId)` 合并成 `_effectiveAgentId`：
  显式自动 → null；具体 agent → 该 id；没有条目 → 服务端绑定。AppBar 标签、菜单勾选、
  发送的 `agent_id`、开新会话 **四者同源**，否则会「标签写 A、发出去的是自动路由」。
  类型与语义在 `packages/spb_domain/lib/src/agent_choice.dart`（纯 Dart，可单测）。

> 为什么必须三态：webapp 的 `agentByGroup[groupId]` 就是 `undefined | null | string`
> ——`undefined`（未选）与 `null`（显式自动路由）**发出去的请求不一样**吗？
> 两者都不带 `agent_id`、都是 `mode=auto`，但标签/勾选不同：前者该显示「沿用绑定」，
> 后者该显示「自动路由」。Flutter 若用一个 `String?` 兼两者，点完「自动路由」标签
> 会回落到 `active_session` 的绑定，而消息实际按 auto 发出——界面在撒谎。

#### 代价（明说）

1. **上下文在换 agent 时不断开**（2026-11-06 起）。服务端顶替 owner 绑定时
   继承旧 `session_id`，pigo 用 `-r` 续接同一段对话，只换人设。故菜单/搜索弹层
   顶部那行说明是「选择后随下一条消息生效（沿用当前对话上下文）」，只有
   「同 Agent 开新会话」入口才会真正断开。这是 webapp 既有的事实行为；客户端
   不做单方面的二次确认——点选本身没有产生任何不可逆动作。

   ⚠️ 正因为顶部写着「沿用当前对话上下文」，**破坏性**入口必须自己把代价说清。
   2026-11 起这个责任从「菜单项标签」移到了「输入栏按钮 + 确认框」：按钮叫
   「清空上下文」，确认框正文写明「文件、交付物与任务清单都会保留；AI 将不再
   记得之前的对话内容」。标签只能塞一句短语，确认框能写两句完整的话。
2. **建议卡的 agent 标注从「一次性」变成「持久」**。两者现在共用同一个本地值
   （webapp 同样如此：`FollowUpSuggestCard` 写的也是 `agentByGroup[groupId]`）。
   副作用是点过一次建议卡之后，后续消息仍由该 agent 回答——直到用户改选或换对话。
3. ~~**选择在换对话时清空**~~（2026-11 已改）。上一版把选择放在页面 State 的字段里，
   换对话 `didUpdateWidget` 清空、返回列表则随 State 销毁一起丢。代价不只是样式：
   重进对话后回落成服务端绑定值 → AppBar 显示某个具体 agent，而下一条消息按
   `manual` + 那个人发出——**用户选的「自动」被静默改成「手动指定某人」**。
   现改为应用级 `AgentChoiceStore`（`groupId → AgentChoice`，容量 256、按最久未写
   淘汰、不参与 `resetAll`），与 webapp 的 `agentByGroup[groupId]` 同构：离开会话
   再回来选择仍在；换对话天然不串味（键不同），且不再需要任何显式清除点。
   回归：`apps/spb_desktop/test/router_chat_test.dart`「选『自动』后返回列表再进来」、
   `apps/spb_mobile/test/router_list_test.dart`「对话页选 Agent…」（切走再切回）。

#### 三端统一：命名、位置、确认框（2026-11）

同一个动作在三个客户端上曾有三套说法，且只有 Flutter 把它藏在 agent 菜单里：

| 端 | 改动前 | 改动后 |
|---|---|---|
| webapp | 输入栏按钮「新对话」、无确认 | 输入栏按钮「清空上下文」+ 确认框 + 成功 toast |
| 小程序 | **没有这个能力**（只能新建 group） | 补上：同一位置、同一文案、同一确认框 |
| Flutter | agent 菜单里的「同 Agent 开新会话（清空上下文）」、无确认 | 输入栏按钮「清空上下文」+ 确认框 + SnackBar |

三条判据：

1. **命名用「清空上下文」，不用「新对话/新会话」**。它保留 group（标题、交付物
   目录、任务清单、工作区文件全在），只清 pigo 的 session。而「新对话」会被读成
   「新建一个对话」——小程序 tab 栏中间那个「新建」确实是建 group，用户已经建立
   了这个预期。名字必须说清「留下什么、失去什么」。
2. **位置在输入栏，不在 AppBar/菜单**。webapp 一直就在输入栏；AppBar 在窄屏没有
   余量（issue #31 实测 320dp 溢出）。菜单项还有个结构性限制：它只能「点了立刻
   执行」，既不能确认也不能提示。
3. **先确认、后提示**。这是本端唯一不可撤销的动作，且用户对它的预期最容易错位
   （以为新建了 group，结果旧消息还在、只是模型不记得了）。确认框正文必须写明
   保留什么、失去什么；完成后给一句「已清空上下文」，否则用户会怀疑没生效。

确认框与在途禁用都在 `MessageComposer` 里（拥有按钮的那个组件），不放在两个
router：它是 UI 决策，放两处就变成两份实现、两份测试。

一处**有意**保留的不对称：webapp 画布（`WorkbenchGroupCanvas`）里的草稿节点也有
一个「清空后发送」模式，它**不**弹确认框——那里模式是用户在图节点上显式选的，且与
「发送」合并成一个动作，再确认一次就是双重确认。它与输入栏那个独立按钮不是同一个
入口，别为了「统一」给它加确认框。

#### 有意**不**做的（避免下轮又提）

- **不接 Tool Agent**（webapp 的 `agent_type=tool_agent` + `tool-agent:<name>` 虚拟
  ID）：Go 的 `switchAgent` 结构体没有 `agent_type` 字段，`chatbinding.Bind` 还会
  `GetAgent` 校验 id 存在 → 虚拟 ID 必然 404。属 §6.9 一族，前置是服务端先支持。
  补一条证据：Go 的 `sendChatToAgentRequest.AgentType`（`server/chat_stream.go:151`）
  赋值后**从未使用**——webapp 那条路径在 Go 后端根本没有接线，对齐它等于对齐一个 bug。

#### 已补：自动路由（2026-11-06）

上一版把「自动路由」判成「有意不做」，理由是「用户要换回绑定，直接在列表里选它
即可」。**这个理由站不住**：选回绑定 agent ≠ 自动路由——前者带 `agent_id` →
`mode=manual`，`resolveGroupAgent` 第 1 步直接返回它，`auto_agent` 永不参与；
后者不带 `agent_id` → `mode=auto`，服务端按消息内容匹配（可能换人）。webapp 的
首项「自动路由（AI 选择）」、小程序 `work-detail` 抽屉的 `selectedAgentId: null`
都是这个语义，故本轮补齐：菜单/弹层首行加「自动路由」，它是**唯一**能把选择清
回去的入口（`AgentChoice` 三态见上表下方）。

同时修掉一个由此暴露的**既有缺陷**：`onSend` 原本发的是原始本地值
（那次改动前的「页面局部选择」），而标签显示的是 `_effectiveAgentId`。新打开一个已有绑定的
对话（本地值仍为 null）时，标签写着「写作助手」，消息却以 `mode=auto` 发出——
服务端 `auto_agent` 可能换个人回答，而那个 agent 没有绑定行 → 拿不到 `session_id`
（见 super_partyb AGENTS.md「自动路由的代价」）。现在发的一律是有效值：
**标签写谁就发给谁**。

#### 测试

- `packages/spb_features/test/chat/agent_switcher_test.dart`：点选**不弹确认框**、
  直接回调；选当前项无回调；点「自动路由」回调 `selectAgent(null)`（小列表与搜索
  弹层两条路径都测）；菜单里**没有** `agent-new-session` 项。
- `packages/spb_features/test/chat/message_composer_test.dart`：未接线不显示入口；
  点按钮先弹确认（不直接执行）；取消 → 零请求；确认 → 执行一次；在途禁用且完成后复位。
- `apps/spb_desktop/test/router_chat_test.dart` / `apps/spb_mobile/test/router_list_test.dart`：
  点选后 `hit` 为空（无 HTTP）+ 标签变成所选 agent；再走输入栏的「清空上下文」
  按钮 + 确认框时，`sessions/switch` 的 body 是 `agentId`（camelCase，**不是**
  `agent_id`，写错 400「agentId 不能为空」）+ `force_new_session: true` + 刚选中
  的 agent（桌面端还断言取消确认 = 零请求）；桌面端额外点「自动路由」后标签回到
  「自动路由」，且下一条消息的 body **不带** `agent_id`、`routing.mode=auto`
  （「标签写谁就发给谁」的回归防线）。

### 6.85 让「对话中途丢块、滚动才回来」在 release 包里可判定：两个探针（2026-11）

#### 现象与三条已记录成因

用户报障（与 §6.18 的原话几乎逐字相同）：**对话过程中某一块内容消失，继续滚动
（或滚回去）才重新出现**。

本仓库已有三条成因记录，但它们都缺一个共同前提——**报障现场是 release 包**：

| 成因 | 章节 | 现场能查到的证据 |
|---|---|---|
| 行主键重复 → 同帧两行共用一个 `GlobalKey` → 后出现的那行渲染为空白 | [§6.18](chat.md) | ❌ **没有**：Flutter 的 `Multiple widgets used the same GlobalKey` 由 `BuildOwner._debugVerifyGlobalKeyReservation` 在 **debug** 下用 `assert` 校验，release 里根本不跑 |
| 缓冲区裁剪丢头部（按轮 / 单轮降级逐条） | [§6.48](chat.md) | ✅ `trim_count` / `last_trim_dropped` |
| 长正文整行绘制层（`RepaintBoundary` / raster cache） | [§6.51](ui.md) | ❌ 没有（且该规避本身未经设备复核） |

还有第四条**一直没被记进报告**的通道：缺口修复走
`_backfill(replaceBuffer: true)`，是把缓冲**整段换成最新一页**并把翻页下界重置成
这一页的最小 `globalSeq`。于是用户此前 `loadOlder` 翻出来的更早历史**直接从时间线
上消失**，直到他滚到顶部再翻一页才被拉回来——观感正是「丢了一大块，滚动才出现」。
修复前的日志只有 `对话历史回填完成 count=N`，看不出「这次替换扔掉了多少已加载的
历史」，两者在报告里**完全同形**。

#### 决定：先让现场可判定，不猜病因

本轮**不做**任何「修复」，只加两个观测点，都挂在低频节点（行集合重算 / 回填），
不进每帧路径：

**探针 A：行主键唯一性（`ConversationPage._checkRowKeyOwners`）**

- 判据：本次行集合里 `locateIdsOf(row).first` 必须唯一。不唯一时
  `RowLocateRegistry.keyFor` **必然**把同一个 `GlobalKey` 实例发给两行。
- 位置：`_displayRows()`（行集合只在那里变化；`identical(_items, …)` 命中缓存时
  直接返回，故不是每帧一次）。用 `_ownerScratch` 复用一个 `Set`，避免每次重算
  分配。
- 输出：`SpbLog.warn('时间线行主键重复…', {duplicate_owners, rows, note})`，**每个
  页面实例只报一次**（否则会刷满 500 条环形缓冲，把真异常扫掉——与 §6.48 的裁剪
  日志节流同一教训）；另有 `PerfProbe.rowKeyOwnerCollisions` 计数供测试断言。
- 只查**主键**、不查别名：别名（批量卡的非首成员）本来就允许跨行出现（它只是
  查询入口，不复制键实例）。纯函数 `duplicateRowOwners`（`spb_domain`）承载这条
  口径，可在无 widget 环境断言。

**探针 B：整段替换的丢弃量（`TimelineDiagnostics.lastReplaceDropped`）**

- 在换掉缓冲**之前**量：`缓冲里 globalSeq < 新页最小值` 的条数 = 「已加载、但会被
  这一页丢掉的更早历史」；同时记下替换前后的翻页下界
  （`lastReplaceOldestBefore/After`）。
- 日志分级：**丢了（>0）→ warn**（这是用户能感知的「内容消失」）；没丢 → info
  （每次重连都会走一次替换，全 warn 会把真异常淹没）。字段名
  `dropped_loaded_events` / `oldest_before` / `oldest_after` / `before_events`。
- 报告：`## 时间线快照` 新增一行
  `整段替换: 最近一次丢弃已加载历史 N 条（翻页下界 A → B，须重新向上翻页才能取回）`
  ——三种情形（未触发 / 触发但没丢 / 丢了一段）分开写，避免「0 次」被误读成「没
  发生」。

#### 报障时怎么读（判据表）

| 现场读数 | 结论 |
|---|---|
| `duplicate_owners` 非空 | §6.18 那类：**键撞车**（后出现的那行是空白，高度保留） |
| `dropped_loaded_events > 0` 且时间点对得上 | 缺口修复整段替换**扔掉了已翻页历史**：滚到顶部会拉回来（数据层，非渲染层） |
| `trim_count` 涨过 | 缓冲区裁剪（按轮 / 单轮逐条降级），见 §6.48 |
| 三者都干净、且是长正文 | 落在 §6.51 那条未复核的绘制层猜测上——此时才有理由去做真机 A/B |

#### 覆盖

- `packages/spb_domain/test/agent_file_batch_test.dart`（新增 group，5 条）：
  `duplicateRowOwners` 正常不报 / 真重复报出 / 去重保序 / **别名重叠不算重复** /
  空集合。
- `packages/spb_domain/test/chat_stream_controller_gap_probe_test.dart`（新增 2 条）：
  整段替换丢掉已加载历史 → `lastReplaceDropped=21`、`oldest 100→900`、warn 字段齐全；
  没丢 → `lastReplaceDropped=0`、日志降级为 info。
- `packages/spb_features/test/chat/conversation_page_row_keys_test.dart`：批卡被裁剪
  拆散（真实页面 + 真实 `_trimBuffer`）后 `rowKeyOwnerCollisions == 0` 且无
  「行主键重复」warn——**防止探针误报把病因指错**。

#### 反向验证（每个判据都能红）

- 把 `duplicateRowOwners` 改成「查全部 id」→「别名重叠不算重复」用例立刻红；
- 把 `replaceDropped` 写成常量 0 → gap-probe 的新用例红（既断言值，也断言 warn 级别）；
- 把 `_checkRowKeyOwners` 从 `_displayRows()` 里删掉 → 页面用例的
  `rowKeyOwnerCollisions` 断言仍绿（它本来就是 0）——**这条用例只能证明「不误报」，
  不能证明「接上了」**。当时误以为按 `eventId` 建项就能保证主键唯一；后续现场
  证据确认增量帧的空 ID 会打破此前提，见下文。

#### 未验证

- **修复后的 Windows release 交互**：本机无 Windows（[§9](../development.md)），
  仍需在故障设备上验证多轮生成后的往返滚动。
- §6.51 的绘制层规避**仍未被设备复核**（见该节末段），本轮不据此宣称修好。

#### 2026-11-09 现场闭环：空 eventId 的流式回复共用行 Key（issue #100）

Windows release 报告中，缓冲为 462/2000、裁剪与缺口修复均为 0，却在 22:12:28
记录了 `时间线行主键重复 ... duplicate_owners=`。这里的空值是重复的空字符串，
不是「没有查出重复」。用户同时确认回复消失后后续内容会顶上来。

Go 真源 `chatexec/pigo_core.go:flushEventTransient` 不分配 ID，
`chat/turn_worker.go:emit` 的 transient 分支只设时间并广播，在分配 ID / seq
之前返回。因此增量帧确实是 `eventId=""`、`seq=0`、`globalSeq=0`。
归约器原来直接把空 `eventId` 赋给 `AssistantMessageItem.id` / `ThoughtItem.id`；
正文的权威帧再通过 `copyWith` 保留这个 ID。多轮回复共用 `GlobalKey`，组件被
重新挂到别的行，造成正文消失与行高塌陷；按 id 的气泡缓存也无法区分这些回复。

修复在归约层：已有事件 ID 原样保留；空 ID 的文本段落以首帧的 group、turn、
事件类型、seq、微秒时间生成本地标识，同一组元数据下的新段增加序号。编号只在
**新建段落**时发生，追加 token、缓冲合并、权威帧与 done 都保留段落身份。
本地标识不写回 `ChatEvent`，不参与游标和持久化。主键告警也改为明确显示
`<empty>`，避免空字符串在报告里看起来像缺失字段。

验证：`event_reducer_identity_test.dart` 覆盖跨轮、正文/思考、同轮工具前后分段、
同时间戳、前插历史和游标隔离；`conversation_page_row_keys_test.dart` 用真实形态
的空 ID 增量经过控制器合并、权威帧收尾，再从末尾上翻三条长回复。修改前纯单测
5 条失败，页面测试复现相同告警和 `Multiple widgets used the same GlobalKey`；
修改后通过。此前的通用测试夹具自动补上了非空 ID，因此绕过了生产故障条件。

#### 2026-11-10 补充：向上翻页保持阅读位置（issue #100）

Key 冲突会造成行高塌陷，但旧历史前插后的跳动另有原因：单向 `ListView.builder`
只保留原 `pixels`，插入旧页会把当前消息整体推下去。变高行的 `maxScrollExtent`
是惰性估算，不能用请求前后的高度差补偿，也不能在请求完成时抢回用户已改变的位置。

时间线改用带固定 `center` 的 `CustomScrollView`：旧页倒序向上布局，新消息向下
布局，两段仍是惰性 `SliverList`，保留 1.5 屏预建与有界 keep-alive。翻页判断使用
`extentBefore`，兼容加载旧页后的负偏移。若页边界工具/文件聚合改变了分界行，
根据仍可见、成员未变的行的实际位置重定原点，在下一帧布局前校正，不中断手势。
折叠减少了屏幕上方内容时允许保留空隙，优先保持正在阅读的消息位置。

页面分页状态和控制器请求均按上下文隔离：切组、重新回填后的旧响应不能写进新
时间线，也不能解除新请求的并发保护或把新对话标为已到最早。

`conversation_page_history_scroll_test.dart` 验证连续两页不同高度历史的首帧位置、
等待期间继续阅读及 SSE、拖动中返回、批量卡合并与切组竞态；控制器测试覆盖同组
重新进入和跨组切换的过期分页。

**2026-11-13 现场复核通过**：原报障设备（Windows release）确认症状消失——多轮
生成后上下滚动不再出现整块内容消失，向上翻页也不再把人从正在读的消息上推开。
判据不是「看起来好了」，而是现场那次报告曾经有的两个读数：`duplicate_owners=`
（§6.85 的键冲突）与 `整段替换丢弃已加载历史`（翻页下界被抬高）**都不再出现**，
且时间线行高不再塌陷。

### 6.86 切对话先闪上一个对话的内容：清缓冲没作废归约缓存、也没推「已清空」（2026-11）

#### 现象

从 A 对话点进 B（或新建一个 group 后进入）：打开后**先看到 A 的时间线**，
停留一会儿（一次 timeline 请求往返，弱网可达数秒）才换成 B 的内容。

#### 根因：`switchGroup` / `start` 只清缓冲，没做另外两件事

`ChatStreamController` 的切组入口是：

```dart
_groupId = groupId;
_buffer.clear();          // ← 只做了这一件事
// …若干状态复位…
await _backfill(groupId);  // ← 一次网络往返，期间没有任何推送
_emit();                   // ← 回填返回后才推
```

清缓冲本身是对了，但归约结果**是缓存的**（`_cachedReduction`，只有 `_emit()`
会置脏），而页面有两条取数路径，两条都拿到旧数据：

| 路径 | 清缓冲后、回填返回前会发生什么 |
|---|---|
| `ConversationPage.initState` 读 `controller.snapshot`（切组后**新挂载**的页面） | `_reduction` 因 `_reductionDirty == false` 直接返回**上一个 group 的归约结果** |
| 已挂载页面靠 `controller.items` 流 `setState` | 流不推 → 收不到「已清空」，屏幕上的旧时间线一直留着 |

于是「旧内容 → 旧内容 → 新内容」，中间那段窗口就是 `await _backfill` 的时长。

#### 修法：清缓冲时同时置脏 + 推一次空时间线

`_clearTimelineAndEmit()`（`chat_stream_controller.dart`）在 `start` / `switchGroup`
里取代裸 `_buffer.clear()`：

- `_buffer.clear()`；
- `_reductionDirty = true`（**先于** `_emit()`：`_emit` 在
  `_itemsController.isClosed` 时早退，控制器已关闭时至少要让 `snapshot` 不再返回
  旧归约）；
- **原本有内容**才 `_emit()`，让页面立刻拿到空时间线；回填返回后再推真实内容。

「原本有内容才推」的理由：冷启动（缓冲本来就空）推一帧空列表没有信息量，反而会把
「首帧即含回填历史」变成「首帧空、次帧满」——`core_test` 的
`start() 回填后推送 items（issue #3）` 钉的就是后者，故该判据保留。

#### 代价（明说）

切到**非空**对话时会先闪一帧空态提示（`emptyHint`）再出内容。这与「首次进入该
对话」的首帧表现一致（首次进入同样是先空后满），且远优于把**别人的消息**显示在
当前对话里。要彻底消掉这一帧，需要给控制器加「回填在途」状态并在页面渲染加载态
（页面 + 契约改动），不在本次范围。

不是页面层能单独修的问题：`ConversationPage` 拿到的 `controller` 实例在切组时
**不变**（SSE 是 user 级订阅，切组不重连），页面无法自行判断「这次 emit 前的
旧 items 属于上一个 group」。修在控制器对两端（桌面 / 移动）同时生效。

#### 覆盖

- `packages/spb_domain/test/chat_stream_controller_core_test.dart`（新增 1 条）：
  `回填在途期间不得把上一个 group 的时间线留在页面上（切组先清屏）`。用带
  `delay: 100ms` 的 timeline mock 制造在途窗口，断言三件事：
  1. `switchGroup` 的**同步段**跑完后 `c.snapshot` 立刻为空（钉住「缓存置脏」）；
  2. 在途期间 `items` 流推的是**空时间线**（钉住「真的通知了页面」）；
  3. `await` 完成后 snapshot 落到新 group 的内容（证明清屏没有吃掉回填结果）。

#### 反向验证

把 `_clearTimelineAndEmit()` 换回裸 `_buffer.clear()` → 上述用例第 1 条断言立刻红
（`Expected: empty / Actual: [Instance of 'AssistantMessageItem']`，已实测）；只置脏
不 emit → 第 2 条红（流没推）；置脏+emit 但无条件 emit → `start() 回填后推送 items`
用例红（首帧被空列表占位）。三条一起钉住这次修法的边界。

#### 未验证

- **真机**：本机无 `DISPLAY`（[§9](../development.md)），结论来自 domain 单测 +
  `flutter test`，没有在真实弱网下观察「空态那一帧」的实际时长与观感。
- 未做：回填在途的加载态（见「代价」）。

### 6.92 跳到会话内某一轮：`/chat/{groupId}?turn={turnId}` 深链（2026-11）

对齐 webapp / 小程序的 `?turn=` 深链（`super_partyb` 提交 `ef899781` 与 `61ed75ab`）。
**Go API 一行没改**：这是纯客户端路由 + 落位问题，服务端早已给出 `turn_id`。

#### 要解决的三件事

| 入口 | 缺陷 |
|---|---|
| 全局搜索命中（`SearchPage.onOpenHit`） | 只有 `hit.groupId` 被用到，`hit.turnId` 被丢掉 |
| 待确认收件箱（`onOpenGroup(groupId, turnId)`） | 同上 |
| 习惯执行历史 / 我的轮次（`onOpenTurn(groupId, turnId)`） | 同上（桌面端「我的轮次」仍弹详情对话框，见 §6.10） |

点一条命中只切换对话、落到末尾，用户还得自己找那一条。

#### 锚点键用 `turnId`，不用「第 N 轮」

`GET /chat/groups/:gid/turns` 是 `ORDER BY created_at DESC LIMIT ?` 且**无游标**，
枚举不出全量轮次：序号每来一轮就整体后移，且 `?turn=3` 的含义随加载范围漂移。
故 URL 里放的是服务端的 `turn_id`（`chatid.NewID()` = `uuid4().hex`），与 webapp 逐字相同。

#### 作用域：已加载区间 + **有界**自动补页（#108）

v1 只定位已加载区间，越界就给一句「不在已加载范围内，先向上翻」。2026-11 起改为
**有界自动补页**（[issue #108](https://git.atjog.com/dever/super_partyb-flutter/issues/108)）：
目标轮更早时自动向上拉页（每页 50），命中后落位。上限由
`ConversationPage.anchorBackfillPages` 控制（默认 5 页 = 250 轮，`0` = 关闭补页，
退回 v1 行为）——深链不得把整个历史拖下来。

三个**放弃条件**（满足即停，不下「不存在」结论）：

| 条件 | 为什么 |
|---|---|
| `_following == false`（用户接管了视口） | 用户已经在自己翻，再替他补页并拽走视口 = 抢滚动位置 |
| `_reachedOldest` / 补页返回空 | 到顶了，目标轮确实不在服务端历史里 |
| 预算耗尽 | 见上，有界 |

失败/中止只记日志，**不**升格成「该轮不存在」——那是两件不同的事。

补页与落位**解耦**：补页期间不落位；命中后由下一次 `_resolveAnchor` 统一落位。
这避免了「补页插入新行」与「首屏滚到底 / 搬分界行」在同一帧抢滚动位置。

`_anchorPending` 贯穿**整个定位链**（含补页）：只护住「一次落位」不够——items 连推
会并行起若干条定位链、各发一页请求。另加 `_scheduleAnchorRetry`（post-frame 兜底
重试）：items 可能在占位窗口内发布，被防重入挡掉后整条链会半路卡死，而 URL 里的
`?turn=` 还在。

补页预算耗尽仍未命中 → **一次** SnackBar（按锚点值去重）+ 升格为常驻提示卡
（`conversation-anchor-notice`，「回到最新」的 `notice` 槽位，点它 = 放弃锚点）。
只给会消失的 SnackBar 是不够的：锚点值还在 URL 里、用户还被钉在底部，而恢复跟随的
按钮上没有任何文字说明为什么他在这儿（issue #87 回归的教训）。

目标轮即最后一轮 ≡ 跟随最新：不进锚点态、不高亮、不钉住滚动。

#### 落位原语：搬 `CustomScrollView.center`，不是 `ensureVisible`

时间线是两向 `CustomScrollView(center: _timelineCenterKey)`：分界之前的行在
`reverse: true` 的 Sliver 里向上生长。远处历史行的 `GlobalKey.currentContext` 是
**null**（`SliverList` 只构建视口附近项），`Scrollable.ensureVisible` 够不着；估算
未构建行高是本文件明确拒绝的做法（见 §6.47 的布局高度缓存）。

故未构建时走 `_recenterOnOwner`：把固定分界行搬到目标行（目标行随即成为「较新」
那一段的 index 0），再按**真实几何** `getOffsetToReveal` 贴顶。

⚠️ **搬分界行不等于目标行会被构建**（本次踩到）：搬完分界行只改了两条 Sliver 的
内容，滚动偏移还是旧值——若视口原本停在旧的 `maxScrollExtent`（如 4197），新布局
把 pixels 夹到新的 max（≈3600），视口仍在内容深处，刚成为 index 0 的目标行在**分界
处**、离视口很远，于是它根本没被构建，`currentContext` 仍是 null，`getOffsetToReveal`
无从下手。表现是「点了深链没反应」，**且没有任何异常**。修法是两步：先
`jumpTo(minScrollExtent)` 把分界处移进视口（让目标行落地成真实几何），等一帧，再
按真实几何精调。第一次跳到的位置已是「分界贴顶」，与终态只差一个 `origin` 偏移，
故不闪。

#### 高亮：画装饰，不改布局

被锚定的那一轮的所有行（用户消息 + 回复 + 工具卡）都加一层
`DecoratedBox`（主色底 `α .06` + 2px 描边）。它**不能改变行高**：行高会经
`TimelineRowMeasure` 记进 `TimelineExtentCache`，供两向滚动的分界与位置补偿使用，
「亮/不亮」导致的行高变化会让缓存值失效、滚动位置漂移。故只画背景与**内**描边。

高亮键按**行**唯一（`turn-highlight-<行主键>`），不按轮次：同一轮的多行是
`SliverList` 的兄弟节点，兄弟间重复键会直接抛 `Duplicate keys found`。

高亮生命周期**跟状态走**（`_anchoredTurnId`），不用小程序那样的 3 秒计时器——
本端有 `_following` 这个真状态可用。退出锚点态的四个口子：

| 触发 | 位置 |
|---|---|
| 点「回到最新」 | `_backToLatest()` |
| 锚点值本身就是最后一轮 | `_resolveAnchor()` 的 `followingLatest` 分支 |
| 用户**自己**滚回底部 | `_setFollowing(true)`（滚动监听里唯一写 `_following` 的入口） |
| 换锚点值 / 换对话 | `_maybeResolveAnchor()` / `didUpdateWidget` 的重置段 |

「用户自己滚回底部」那条容易漏：锚点态的含义是「你被送到了历史里的某一轮」，
滚到底就不再在那一轮了；不清就会挂着一个无用的「回到最新」，且下一次新事件到达
时还高亮着用户已经离开的那段内容。清它时同样把该值记进 `_anchorHandled`——URL 里
的 `?turn=` 还在，不记就会在下一批 items 到达时**又**把用户拽回那一轮。

#### 地址栏里的 `?turn=` **不**清理

与 webapp 一致：深链应当刷新可重现。代价是「回到最新」之后 URL 仍指向旧轮次，故
`_backToLatest()` 把该值记进 `_anchorHandled`（而不是清 null）——否则下一批 items
到达时会重建锚点判定，把用户从底部再拽回那一轮。

#### 归一化：不按 hex 写死

`normalizeTurnAnchor` = `trim` → 小写 → 去连字符（兼容 `8-4-4-4-12` uuid 写法）→
形态校验（`[0-9a-z_]{0,64}`），非法值返回 null（当没传，不抛）。

**刻意不写成「32 位 hex 否则 null」**：那会把任何未预料到的 id 形态变成**完全静默**
的失效（返回 null ⇒ 页面什么都不做 ⇒ 用户看到「点了没反应」）。webapp 卡 hex 是因为
它要把锚点拼进 CSS 选择器（注入面），本端没有那个面。

#### 覆盖

- `packages/spb_domain/test/turn_anchor_test.dart`（12 条）：归一化（含拒绝非法形态、
  接受非 hex 合法形态）、`findTurnIndex` / `turnAnchorItemId`（跳过空 id 与发送中回显）、
  `isLatestTurn`（无归属项不干扰、越界为 false）。
- `packages/spb_features/test/chat/conversation_page_anchor_test.dart`（8 条）：命中历史轮次
  （贴顶 + 高亮 + 视口逐像素不动 + 「回到最新」）、用户自己滚回底部（退出锚点态、
  不被下一批 items 拽回）、越界（一条提示、停在底部、不补跳）、即最后一轮（不高亮、
  仍跟随）、换锚点值 / 切对话（重新定位 / 全部清掉）、**补页 3 层命中**（断言请求的
  游标序列与最终几何）、**预算耗尽**（只提示一次 → 常驻卡 → 点掉后恢复跟随）、
  **补页期间用户自己滚走**（只发一页就停手）。
  ⚠️ 夹具必须按真实顺序推 `start` → `user_message` → `message` → `done`：少推
  `start`，下一轮的 `message` 会被当成同一段的权威帧**原地替换**上一轮回复，历史就
  没真正堆起来（本次踩到，夹具只剩 11 个 item 而断言仍绿）。
- `apps/spb_desktop/test/router_chat_test.dart` / `apps/spb_mobile/test/router_chat_test.dart`
  各 3 条：`SpbRoutes.chat` 的 URL 形态（无锚点时逐字不变、非法值退化）、深链把
  `anchorTurnId` 真的传进 `ConversationPage`、非法值当没传。

#### 有意不做

| 不做 | 原因 |
|---|---|
| ~~轮次导航面板（上一轮 / 下一轮）~~ | **已翻转**：刻度条版本已实现，见 [§6.94](#694-轮次导航刻度条右侧竖置齿轮2026-11) |
| 无界的「一直往前拉直到找到」 | 有界见「作用域」；一次深链拖下整个历史既慢又抢滚动条 |
| 清理 URL 的 `?turn=` | 见上，与 webapp 同取舍 |
| OS 层深链（`partyb://chat/<gid>?turn=`） | 需 dispatcher + 冷启动暂存 + 门禁（auth.md §6.71），桌面端还要协议注册与单实例转发；见 [issue #109](https://git.atjog.com/dever/super_partyb-flutter/issues/109) |

#### 未验证

- **真机**：本机无 `DISPLAY`、无真机（[§9](../development.md)）。widget test 能证明
  状态机与落位参数（含「搬分界行」两步法的最终几何），**不能**证明真机上那次跳变的
  观感（两帧之间的中间位置是否可见）。长列表上的首帧观感待真机复核。

### 6.94 轮次导航刻度条：右侧竖置「齿轮」（2026-11）

#### 症状 / 需求

会话一长，回看某一轮只有两条路：向上滚（不知道要滚多久），或去「我的最近轮次」
（跨对话、离开当前上下文）。webapp 有 `ChatTurnNav`（工具条按钮 + 弹出列表）；
本端此前**有意不做**（[§6.92](#692-跳到会话内某一轮chatgroupidturnturnid-深链2026-11) 的
「有意不做」表：无 UI 载体则纯死代码）。

现在翻转：做一个**常驻但极窄**的刻度条，把「这个对话有几轮、我在哪、后面还有多少」
变成一眼可见的事实。

#### 形态（用户给的原型，逐条落地）

| 状态 | 表现 |
|---|---|
| 常驻 | 时间线右侧一列横杠，**一轮一根**；当前轮那根更长（13px vs 8px）、更亮（primary） |
| 鼠标悬停刻度列 | 横杠微微一长（「这列是活的」），左侧淡入 + 滑出面板，逐行「序号 + 该轮问题摘要（前 24 字）」；当前轮整行高亮 + 左侧 3px 主色标记 |
| 滚动刻度列 | 刻度列**自己**滚（固定步距 7px），不带动正文；激活格自动滚进视野 |
| 点击 | 横杠或面板行 → 跳到那一轮（复用深链的锚点状态机） |
| 窄屏 | 宽度 < `SpbBreakpoints.compact`（720）不出现 |

#### 四个关键取舍

**① 叠在时间线上，而不是 `Row(时间线, 刻度条)`**

后者会让时间线变窄 → 每行重新折行 → 整份 Markdown 重排。而 hover 展开面板若也
走这条路，悬停一次就是一次整窗重排——远程桌面的软件光栅下正是
[§6.74](performance.md) / issue #110 那一类「切换/悬停就卡」。故刻度条用
`Positioned` 叠在右侧 `SpbSpacing.pagePadding`（16px）里，宽度也只取 16：
**时间线的布局在 hover 前后逐像素不变**。

**② 默认只画横杠，摘要只在 hover 时出现**

常驻摘要列表要么占正文宽度、要么塞满屏幕，而它 99% 的时间没人看（webapp 同样把
它做成弹出列表）。横杠的密度优势才是导航条的价值。

**③ 刻度列自身可滚，而不是压缩到铺满**

压缩到铺满在 200 轮时每格 < 3px：既点不中，也表达不出「这一段很长」。固定步距
（7px）保住了可点性与层次感，代价是「看不到全局」——由「激活格自动滚进视野」
补上。

**④ 激活格 = 视口顶部那一轮**

- 贴底：最后一轮（「我在最新」比「顶部恰好是上一轮的最后几行」更符合直觉）；
- 其余：视口顶部那一行所属轮次，用 `GlobalKey` 的**真实几何**判定——变高列表
  按行高累加会偏出几屏（`TimelineExtentCache` 对未测量行按 120 兜底）。

##### 「齿轮不跟着滚动换格」的两个成因（2026-11 修，都是静默的）

第一版的注释写着「锚点态 → 就是被跳到的轮」，实现里它排在**第一优先级**；再加
滚动监听里的两条 early return。合起来让激活格基本不动——用户看到的就是「滚动条
怎么滚，横杠都停在那一条」。两处缺陷都**不会让任何组件测试变红**：

| # | 成因 | 为什么会漏 | 修法 |
|---|---|---|---|
| 1 | 刷新高亮的那行写在 `_onScroll` **末尾**，而它前面有两条 `return`：用户朝上滚（`ScrollDirection.forward`，为「零容差脱离跟随」）与自动滚动（`isAutomatic`，跟随动画 / 跳转 / 搜索定位） | 这两条恰好覆盖「回看更早的轮次」与「程序把我送到某处」两个主场景；组件测试只测几何算得对不对，测不到「谁没被调用」 | 实体拆进 `_onScrollBody`，刷新放进 `_onScroll` 的 `try/finally`——它只关心「位置变了」，与所有分支无关 |
| 2 | 锚点态（点过刻度 / 深链）把高亮钉在被跳的那一轮，之后用户再怎么滚都不动 | 「用户被显式送到那里」听着合理，实际含义是「刻度条从此不再回答我在哪」，而那是它唯一的用途 | 高亮**只**看视口（贴底 → 最后一轮，其余 → 顶部那一轮）；锚点只管「挡住自动滚到底」与「回到最新」出口。跳转是**贴顶落位**，落位后顶部就是目标轮，高亮自然对得上；`_jumpToTurn` 还会先写一次目标值给出即时反馈 |

顺带一个防御：几何暂时读不到（刚改布局 / 行还没构建）时**保持上一个结论**而不是
把它设成 null，否则会闪一下「没有任何格高亮」。

反证（`conversation_page_turn_rail_test.dart` 末尾三条）：跟随最新 → 高亮最后一轮
（覆盖成因 1 的自动滚动半边）、上滚 4 屏 → 高亮离开最后一轮且落在 `entries` 中间、
点第 0 格跳过去再下滚 3 屏 → 高亮不再等于第 0 格。**去掉修复后这三条全红**，
其余七条仍绿。

#### 数据口径（`spb_domain/turn_rail.dart`，纯逻辑）

- **旧 → 新**，与消息流同序（`groupItemsByTurn` 是「最新在前」，那是给待办/工具
  面板用的，用途相反故不共用）；
- 标签取该轮**最后一条**用户消息（服务端重发时即最完整那份），折叠空白后按
  **码位**截断（不切碎代理对），无用户消息的轮次给 `（无输入）`；
- `turnId` 归一后为 null 的项（无归属确认卡、乐观回显）**不进目录**——占一格会
  得到「点进去什么都不发生」的死格，与 [isLatestTurn] 同口径；
- 序号 `index` **只用于显示**：翻页会整体后移，跳转键必须是 `turnId`。

#### 与深链的关系：共用一套状态机

点击 `_jumpToTurn` 复用 `_anchoredTurnId` / `_following` / `_scrollToTurn`，于是
跳转后同样出现「回到最新」出口、同样钉住视口不被流式新增拽走；点**最后一格**
等价于 `TurnAnchorOutcome.followingLatest`（恢复跟随、不进锚点态）。差别只有两点：
目标一定在已加载范围内（刻度条就是它的投影，不需要补页），以及顺手把
`_anchorHandled` 记成它，免得地址栏旧 `?turn=` 在下一批 items 到达时把用户拽回去。

#### 移动端形态：为什么不是「把刻度条调窄」

第一版只按**宽度**决定显示（`>= SpbBreakpoints.compact`），这留了个半坏状态：
平板 / 折叠屏展开 / 横屏手机（>= 720dp 但是纯触屏）会拿到一条刻度条，横杠能点，
但 hover 面板**永远不会出现**——用户看不到各轮摘要，也数不出共有几轮。

三条判据说明为什么不能靠调参解决，只能换形态：

| # | 判据 | 后果 |
|---|---|---|
| 1 | Material 最小可点区域 48×48dp（`kMinInteractiveDimension`），手指没有像素级拾取能力 | 7px 步距**点不中**；撑到 48dp，40 轮要 1920dp，屏幕装不下 |
| 2 | 刻度条一半的价值在「悬停读摘要」 | 触屏没有 hover：要么常驻摘要（吃掉正文宽度），要么先点开（已退化成按钮 + 列表） |
| 3 | Android 手势导航 / iOS 边缘返回都占左右边缘 ~20dp | 一条常驻、要 tap 的右侧竖条会与系统手势抢 |

故分成两条路径，共用同一份数据（`TurnRailEntry`）与同一条落位路径
（`_jumpToTurn`），口径不可能漂：

| 场景 | 入口 | 形态 |
|---|---|---|
| 鼠标 + 宽屏 | 刻度条常驻 | hover 预览（26px 行）+ 点击直跳 |
| **触屏 + 宽屏**（平板 / 折叠屏展开） | 刻度条仍在，但**摸**一下改成打开列表 | `showTurnListSheet`：48px 行高、全部轮次、可滚动、可滑动关闭 |
| 窄屏（< 720，两端都是） | AppBar「更多」→ `menu-conversation-turns` | 同一个列表弹层 |

- **判据用 `TapDownDetails.kind`，不做平台嗅探**：判定依据是「这一次输入的设备」
  而不是「这台机器有没有触屏」。平板接上鼠标后行为自动回到桌面语义，不必重启也
  不必维护一份设备能力探针（后者没有可靠的跨平台 API）。
  覆盖 `touch` / `stylus` / `invertedStylus`，`null`（还没点过任何一格）按非触摸
  处理——鼠标用户点第一下就该直跳。
- **弹层只回传 `turnId`，不自己跳**：它在 `showModalBottomSheet` 的另一个
  context 里，拿不到页面的锚点状态机。回传后由页面 `await` 再调 `_jumpToTurn`，
  于是「刻度条跳的」与「列表跳的」必然是同一套落位 + 高亮 + 「回到最新」。
- **入口挂在既有溢出菜单末尾**（`menu-conversation-turns`，与
  `menu-conversation-search` 同构），**不新增 `ConversationPage` 具名参数**：
  `tools/check_wiring_parity.sh` 要求「页面参数」两端一致，加一个参数就得两端各接
  一次，而这份数据本来就在页面内部（`_railEntries()`）。
- 门槛与刻度条一致（`>= 2` 轮）：只有一轮时列表点了也毫无变化，不如不摆。
  顺带把 `_OverflowMenu` 的渲染条件放宽为「有调用方条目 **或** 有轮次列表」，
  于是窄窗口的桌面端也能用到它（此前宽度 < 720 且 `overflowItems == null` 时，
  刻度条与溢出菜单同时消失，会话内跳轮彻底不可达）。

#### 动效：三处微过渡，和三条约束

初版是**零动画**，理由是软件光栅 + 整窗 present 下 alpha 混合太贵（§6.74 /
issue #110）。这个结论现在收窄——它成立的是「连续/整窗」动效，不是所有动效：

| 动效 | 触发 | 手段 | 时长 | 曲线 |
|---|---|---|---|---|
| 面板淡入 + 从右滑出 12px | 指针进入刻度列 | `FadeTransition` + `SlideTransition`（纯合成，不重排） | 150ms（`SpbDuration.fast`） | `Easing.standardDecelerate` |
| 面板淡出（反向收回） | 指针离开 | 同一个 controller 反向 | 80ms（`SpbDuration.instant`） | `Easing.standardAccelerate` |
| 横杠伸缩（8 → 11，激活 13 恒定） | 悬停；激活轮变化时换格 | `AnimatedContainer`（只重排 16×7 的格子） | 80ms | `Easing.standardDecelerate` |

##### 参数出处（这一节的意义：别再拍脑袋调数）

| 参数 | 取值 | 依据 |
|---|---|---|
| 入场 150ms | = `md.sys.motion.duration.short3` | [M3 easing & duration tokens](https://m3.material.io/styles/motion/easing-and-duration/tokens-specs)：short1/2/3/4 = 50/100/150/200ms，「小而实用的过渡」；Flutter SDK 里就是 `Durations.short3` |
| 入场曲线 `decelerate` | `Cubic(0.0, 0.0, 0.0, 1.0)` | M3 easing token `Easing.standardDecelerate`（同一页的 easing 表；Flutter 有现成常量，别手写） |
| 退出 80ms | = 入场 × 0.53 | M3：「退出过渡应比**进入**更快」，且退出用 `accelerate`；常见做法把退出压到入场的 50%~60%（80/150 = 53%） |
| 退出曲线 `accelerate` | `Cubic(0.3, 0.0, 1.0, 1.0)` | M3 easing token `Easing.standardAccelerate` |
| hover 反馈 80ms（比入场快） | < 150ms | [Atlassian motion](https://atlassian.design/foundations/motion)：hover/press 属 50–150ms 的 interactions（示例里列表行 hover 50ms），并明确「一天触发几十次的动效压在 150ms 内」 |
| 滑出 12px | = `SpbSpacing.sm` | M3：屏幕内出现的容器用「淡入 + 从 95% 轻微放大」；锚定在右侧浮层用「从关联组件的方向滑出」更自然，幅度折算成 ≈ 一个间距令牌 |

> 为什么入场不用 `Curves.easeOutCubic`（第一版就是它）：它不是 M3 令牌，控制点是
> `(0.215, 0.61, 0.355, 1.0)`，尾段停在 0.355 而不是 1.0 一侧，看起来像「没走完
> 就停了」的迟疑。换成令牌曲线后，观感与「同一套 M3 界面」一致。

这四个常量由 `turn_rail_test.dart` 的一条**参数守卫**用例钉住：入场必须等于
`Durations.short3`、hover 反馈必须快于入场、退出必须落在入场的 50%~60%。改数就得
改测试，改测试就得解释——与 `tools/` 的守卫同一思路。

代价为什么可忽略：这些帧的脏矩形是 264×300 的面板或 16×7 的格子，不是整窗
Markdown；150ms ≈ 9 帧，而 §6.74 记的整窗重绘单帧就是 20–40ms。同时三条约束
把「顺手加动效」挡住：

1. **不做尺寸动画**（`AnimatedSize` / 面板高度过渡）：面板宽度恒定 264（浮层不
   挤正文）、高度撑满可用高度；尺寸过渡才会带动时间线重排；
2. **不做循环动画**（呼吸、脉冲、常驻发光）：那会让远程桌面**持续**整窗 present，
   正是 issue #110 的成因；
3. **`MediaQuery.disableAnimations` 时全部时长归零**，且面板收起后**立即**从树上
   移除（不等 `dismissed` 回调）——否则会留下一个不可见但 264px 宽的命中区。

两个实现细节值得记下来（都踩过）：

- **入场必须用显式 `AnimationController`，不能用 `AnimatedOpacity`**：
  `ImplicitlyAnimatedWidget` 首次挂载直接取目标值、不播动画。而面板是「指针进来
  才挂上」的（收起时不在树上，否则它会占着那 264px 命中区），于是 `AnimatedOpacity`
  的入场永远是**闪现**——看起来像没做动效。显式 controller 从 0 `forward()`
  才有中间帧；用例 `面板是渐变淡入，不是闪现` 就是钉这一点的。
- **进出不对称**（150ms 进 / 80ms 出 + decelerate/accelerate 两种曲线）：离场越快
  越好，此时用户注意力已经移走；M3 对退出还额外要求「用加速曲线」，所以两条路径
  用的不是同一条 `Curve`（`CurvedAnimation(curve:, reverseCurve:)`）。

另外两处「静态」的展示优化，与动效无关但同属「让它读得出自己在哪」：面板顶部的
`第 3 / 12 轮` 标题（264px 里挤一行，换掉「数行数定位自己」），以及当前行左侧
3px 主色标记（浅色主题里 `primaryContainer` 与 hover 底色接近，竖标记才是确定性
信号）。

#### 有意不做

| 不做 | 原因 |
|---|---|
| 长按刻度出面板（触屏） | 面板本身是为 26px 行高档设计的，触屏上仍点不准；触屏要的是 48dp 列表 |
| 上一轮 / 下一轮按钮 | webapp 的面板也没有；刻度条已经能点任意轮，按钮只是多两个要维护的快捷键语义 |
| 缩略图 / 时间轴预览（悬停显示该轮首行截图） | 需要进 layout 采样，代价与 `allowSnapshotting` 那一类整页光栅同量级（§6.74） |
| 键盘可达性（`Ctrl+↑/↓` 逐轮跳） | 需要与既有快捷键表统一设计；先留作后续 issue |
| golden | 交互态（hover / 激活 / 滚动位置）不稳定，属 [§6.13](testing.md) 明确排除的那一类 |

#### 验证

- `packages/spb_domain/test/turn_rail_test.dart`（14 条）：顺序、标签口径、占位、
  无归属剔除、写法归一、`maxChars` 只影响标签、折叠空白、等于上限不加省略号、
  代理对不切碎、三种行形态取到轮次；
- `packages/spb_features/test/chat/turn_rail_test.dart`（7 条）：常驻只画横杠且
  面板不存在、激活格更宽、hover 浮出面板与序号、点横杠/点行回调收到**归一化
  turnId**、40 轮时刻度列可滚且激活格被滚进视野、空列表不占位；
- `packages/spb_features/test/chat/conversation_page_turn_rail_test.dart`（10 条）：
  宽度门槛（两轮以上 + ≥720 才出现）、窄屏不出现、点刻度**真的贴顶落位**并给出
  「回到最新」、点最后一格回到跟随最新；**以及三条「激活格跟随」回归**
  （跟随最新 = 最后一轮、上滚 4 屏切到中间某格、点第 0 格再下滚不再钉死）；
  去掉修复后这三条全红，其余七条仍绿——这正是「组件测试抓不到」的证据；
- `turn_rail_test.dart` 另有 1 条**参数守卫**（入场 = `Durations.short3`、hover 反馈
  快于入场、退出落在入场的 50%~60%）与 5 条动效/展示用例：第一帧未完成（真的在渐变）、
  离开后先淡出再从树上移除且收起期间不拦点击、悬停时非激活横杠变宽而激活格不变、
  面板标题给出「第几 / 共几轮」、`disableAnimations` 下单帧到位并立即移除；
- `packages/spb_features/test/chat/turn_list_sheet_test.dart`（4 条）：行高 = 48dp、
  序号 + 摘要、回传的是 `turnId` 而非序号、40 轮时当前轮被滚进视野、当前轮整行高亮；
- `conversation_page_turn_rail_test.dart` 另两条：窄屏「更多」里出现轮次列表且选中
  即跳转、只有一轮时不摆该项；**触屏**点刻度打开列表（而不是盲跳）、鼠标点刻度直跳；
- ⚠️ 顺带修掉一个**被本改动暴露**的脆弱夹具：`conversation_page_history_scroll_test.dart`
  原先用「任意带 controller 的 `ScrollView`」定位时间线，刻度条的 `ListView` 一上线
  就变成 `Too many elements`（报错点在滚动位置，看起来像几何算错）。已改为
  `find.byType(CustomScrollView)`。

#### 未验证

- **真机 / 远程桌面**：本机无 `DISPLAY`（[§9](../development.md)）。hover 的观感、
  刻度列在触控板惯性滚动下的手感、以及「叠层不重排」在 60Hz 屏幕上的实际收益，
  都需要真机采样（`SPB_FRAME_TIMING=true` 看 >32ms 慢帧）。

### 6.105 `error` 事件按服务端 `code` 出表现：闭集镜像 + fail-open，文案只在服务端（2026-11）

**现象**：生产里唯一一条 `error` 事件的 payload 是 `{"content":"transport: upstream 429"}`，
客户端读 `error ?? detail ?? message` → 全部落空 → 时间线渲染成「未知错误」。真实原因
（上游限流）躺在 payload 里没人看见。

**根因不是「客户端漏读一个键」**，是这条事件的 payload **从来没有契约**：文档与
`chatbus/delivery.go` 的日志投影声明 `{code, message}`，而所有生产者只写 `content`，
`grep '"code"'` 在 Go 侧零命中。于是「读空」是必然，不是意外（super_partyb#182）。

**服务端修法**（`d5974fd4` + `f3ebb3f4`，不属本仓库）：`chatbus.ErrorPayload` 成为唯一
构造入口，`code` 闭集 7 值、未知归一 `internal_error`、空 `message` 回落该 code 的兜底句、
过渡期 `content` 逐字等于 `message`、原始诊断串挪进 `detail`；`docs/error-codes.json`
（`{code, default_message, retryable}`）由测试生成并对拍。

**客户端这边的四条判据**：

1. **正文只用服务端的 `message`**。客户端不抄一份文案表——两份必然漂移，而且漂移的方向
   永远是「服务端改了话术、客户端还在说旧的」。`code` 只决定**表现**（图标 / 分类徽标 /
   是否给「重发」）。
2. **`code` 是 String 镜像，不是 Dart enum**。移动端无法强制升级，服务端会先发新 code；
   enum 会让新值落到兜底枚举值或抛异常。故 `ErrorCodes.traits(String?)` 对未知值返回
   `ErrorCodeTraits.failOpen`。
3. **fail-open 的取值必须等于「今天的行为」**：`retryable: true`、无徽标、通用图标。
   把「重发」按钮收掉是**负向**行为变化（用户以为功能坏了），而多渲染一次的代价只是
   「按了也没用」；徽标猜错类别（把限流说成内存不足）会让人去调小任务，比不给类别更糟。
   历史事件（#182 之前只有 `content`）与未来服务端先发的新 code 都走这一格。
4. **`retryable` 镜像服务端 `chatbus.Retryable`**，不自己判断：限流 / 上游错误 / 两档超时 /
   挂死 / 重启中断 → true；`oom_kill` 与 `internal_error` → false（同样输入 + 同样上限必然再崩；
   兜底码提示找管理员）。`ErrorItem.isRecoverable` 由此派生（此前恒 true，归约层无从判断）。
5. **闭集随后端演进**：2026-11-16 生产实测出现 `turn_interrupted`（重启回填，3 例），
   而客户端闭集还停在 7 个 → 那些事件走 fail-open（通用图标、无徽标）。同步一次 fixture 才发现，
   说明「vendored 夹具」只能保证**同步那一刻**一致，**同步频率**才是真约束：每次服务端改
   `chatbus/error_payload.go` 的闭集，这里必须跑一次 `tools/sync_error_codes.sh` 并补 traits。

**`detail` 的位置**：它是执行器原样给的诊断（`transport: upstream 429`、含工作区路径的命令串）。
对话页红卡里**默认折叠**在「技术详情」里（可选中复制），详情面板直接展开——那本来就是排障面。
一旦默认展示，用户就会把它当成「界面上要读的正文」，而它是英文的、无法本地化。

**闭集怎么不漂**：`docs/error-codes.json` 的副本 vendored 到
`packages/spb_domain/test/fixtures/error_codes.json`（`tools/sync_error_codes.sh` 刷新，
**不联网**——本仓库 CI 在 GitHub Actions，到不了 `git.atjog.com`），
`test/error_code_test.dart` 断言「集合相等 + 顺序相等 + 逐条 `retryable` 相等」。
顺序也断言，是因为顺序不同的 diff 无法审查（到底加了一个 code 还是全部重排）。

#### 反向验证

- `event_reducer_test.dart`：`code=oom_kill` → `isRecoverable == false`；
  `code=upstream_rate_limited` → `true`；无 code / 未知 code → `true`（fail-open）。
  把 `ErrorCodes.traits(...)` 换回 `isRecoverable: true` 后第一条立刻红。
- `chat_event_test.dart`：`message` 与 `detail` 不互串（否则正文会出现英文诊断串）；
  两个访问器都按 `eventType` 门禁（`code` / `detail` 是通用键名）。
- `error_code_test.dart`：改 fixture 任一 `retryable` 或删/加一个 code，对拍立即红。
- `error_code_display_test.dart`：闭集内每个 code 的图标都不得落进 `generic`
  （否则新 code 与「未知 code」长得一样，且没有任何测试会红）。
- `spb_ui_test.dart`：`detail` 默认不可见、点「技术详情」后可见；`category` 为 null 时不渲染徽标。
- golden `error_banner_light/dark.png` **未变**：新增三个可选子项都用
  `mainAxisSize: MainAxisSize.min` + 条件渲染，缺省时与原来逐像素一致
  （第一版漏了 `mainAxisSize`，Column 默认撑满可用高度，golden 立刻红——这正是它该拦的）。

#### 边界（有意不做）

- **不新增事件类型**：新错误语义一律复用 `error` + 新 `code`。小程序的渲染层是 fail-closed
  白名单（`normalize.ts` 的 `classifyRenderType` 默认 `skip`），新类型要等微信审核才可见。
- **不把 `session_handoff_stage` / `session_handoff_bridge` 当错误渲染**：前者是进度
  （性质同 `dispatch_stage`），后者 `failed` 是降级（用户照样拿到回复），红字会误导成
  「换 agent 失败」。
- **不按 `error_type` / `friendly_message` 分派**：Python 时代的遗留键，Go 从不写，
  读到的永远是死分支（webapp 侧曾有一条 `session_expired` → restore 的重试分支因此
  从未触发，已由服务端复核结论否掉补进闭集）。

### 6.106 首 token之前的空窗：`dispatch_stage` 进度条 + 500ms 门槛 + 只认本端 rid（2026-11）

**现象**：点了发送，几百毫秒到几秒里界面只有一条「发送中」气泡。这段时间服务端在判
归属、挑 Agent、入队——与「回答」无关，但用户看不出它是活着还是卡了。

**量化**（123，7 天，39 次 pipeline root）：median **6ms**、p90 **27ms**、max
**3711ms**；两次长尾的 `unattributed_ms` 是 **3147ms** / **1047ms**，而
`routing_selected.auto_agent.elapsed_ms` 分别 3675 / 1589——残差全在 Agent 匹配的
Jev 仲裁里（`chatrouter/router_agent_compare.go` 的 `CompareJevTop1`，零埋点；
super_partyb#181 因此补了 `router.auto_agent` 段）。

**四个判据**：

1. **门槛 500ms，不是「有帧就出条」**。p90 只有 27ms——按帧出现，99% 的发送都会闪
   一条 30ms 的进度条。那是噪声不是信息（同 §6.13「只给稳定的东西加视觉元素」）。
   门槛判定抽成 `shouldShowDispatchProgress(progress, now:)` 纯函数（`now` 由调用方
   注入），能在无引擎的 CI 里覆盖「刚发出 / 恰好 500ms / 已收尾」三种边界。
2. **归因只认本端 rid**。SSE 是 user 级订阅，同一连接上会有别的设备、小程序 BFF、
   habit/schedule 续跑的分发帧。服务端已用 `dispatch.Attributable` 滤掉「没有
   `request_id`」的帧，但它**无法知道**哪个 rid 是本端发的——不按 rid 过滤的后果不是
   「少一条进度」，而是「显示另一台设备正在做什么」。用 rid 而不是 group/turn：
   分发帧产生时 group 还没定。
3. **显式分流 + return，不进缓冲不推游标**。`dispatch_stage` 是 Transient（
   `Event{Transient: true}`，无有效 eventId）且没有 turn/group：走通用路径会让归约
   白算一遍（对它没有 case）并推进游标（断线回放以不存在的 eventId 定位）。
4. **收起时机紧跟「等待换人」**：root 收尾帧（`phase=end & name=dispatch`）到达即推
   null——那一刻 turn 已建，接下来由 `TurnStatusStrip`（队列/执行）负责；两条同时
   显示会让用户以为有两次等待。`send()` 出口（成功 / 失败 / 群忙 202）同样撤销：
   deferred 没有 turn，也就没有后续可展示。

**组件行为**（`dispatch_progress.dart`）：自带计时器——门槛未到就一次性定时到门槛，
过了门槛每秒刷新「已等待 N 秒」；进度为 null 时立刻取消（页面空转不占 timer）。
文案取 `dispatchProgressText`：当前段中文名 → 没有当前段时退回 root 的「正在分发」。
**不能**显示空串：只到达 root `start` 是最常见的形态（`hasProgress` 不含
`rootStarted`，webapp 侧同样单独处理），显示 del「正在分发」是诚实的。

**为什么客户端自己算时长**：分发帧发生在 turn 建立之前，服务端没有 `elapsed_ms` 可给
（root 收尾帧才有，那时条已收起）。

#### 反向验证

- `chat_stream_controller_dispatch_test.dart`（10 条）：本端帧出快照、只有 root 时也有
  快照、别的 rid 一律不展示、缺 `request_id` 丢弃、root 收尾即推 null、`send` 返回后
  迟到帧不再复活、群忙 202 收起、切 group 清空、断线清空、**不产出对话项且游标零推进**。
  把 `_inFlightRequestIds` 判断删掉，第三条立刻红；把 `return` 换成「继续走通用路径」，
  最后一条立刻红。
- `dispatch_stage_test.dart`：门槛三边界（499ms 不显示 / 恰好 500ms 显示 / 收尾不显示）；
  服务端 `dispatch.KnownStages()` 的 9 个段名**逐个**必须有自己的文案（落进「正在处理」
  就红）——`router.auto_agent` 当初正是漏登记的那一个。
- `dispatch_progress_test.dart`（12 条）：未过门槛不占位、到门槛自动出现（不依赖父层
  重建）、按秒刷新、未知段兜底、`null` 不占位、页面里条在输入框之上、流推送实时更新。

#### 已验证（2026-11-17，issue #114 关闭）

- **服务端开关已开**：123 的 `.env` 有 `SPB_DISPATCH_EVENTS`（unit 经
  `EnvironmentFiles` 消费），`dispatch slow stage profile` 实测 root 2086 / 2669ms、
  `reminder.prepare` 2576 / 3816ms——远超 500ms 门槛。
- **真机看到条**：用户侧实测「已发送 → 首 token」窗口内进度可见，故本票关闭。

#### 未验证

- **条的淡入/消失是否需要动效**：本机无 `DISPLAY`（[§9](../development.md)），
  观感类判断只能实机采样；这不影响功能正确性，重开阈值是「用户反馈闪烁/跳变」。
- **500ms 门槛是否偏早/偏晚**：服务端 root 中位 6ms / p90 27ms，长尾到 2.7s，
  当前取值让绝大多数轮次不显示条。若出现「该显示时没显示」再按真实分布调整。


#### 6.106.1 「进度条没出现」怎么查（客户端自留痕）

`dispatch_stage` 是 **Transient**：不落库（`chat_events` 里永远没有）、服务端
**不打日志**（`publish` 闭包只做 `broker.Publish`）、也不回放。所以从服务端侧
**无法证明帧发没发**——2026-11-17 排查真实一轮（root 2669ms / `reminder.prepare`
3816ms，远超 500ms 门槛却看不到条）时就撞在这面墙上：日志里只有
`dispatch slow stage profile`，帧本身零痕迹。

修法是在客户端留痕，三条、都限流（否则别的设备的分发帧会刷满日志）：

| 位置 | 级别 | 频率 | 回答什么问题 |
|---|---|---|---|
| 首个可归因帧（rid ∈ 在飞集合） | **info** | 每 rid 一次（上限 32） | 「帧到客户端了吗、段名/相位对不对」 |
| rid 不属于本端 | **warn** | 每 rid 一次（上限 8） | 「帧到了但没归因」——rid 生成时机 / 幂等键不一致会让本端帧也落进这一格 |
| 缺 `request_id` | **warn** | 一次/空 rid | 「帧形状不对」（契约破坏） |

级别必须 info/warn 而不是 debug：`SpbLog` 默认 `minLevel=info`，**release 里
debug 根本不落**，用 debug 等于没写。字段只放 `request_id` / `name` / `phase` /
`in_flight` —— 没有正文，可直接贴 issue（§6.20 安全红线）。

判读口诀：**服务端有 `dispatch slow stage profile` 而客户端没有「收到首个可归因帧」
→ 查客户端 build（是否包含本阶段代码）与 SSE 是否连着；有「不属于本端」→ 查 rid。**


### 6.107 事件目录对拍（vendored fixture）与契约漂移的两条可见出口（2026-11）

**问题不是「事件没统一」，而是「漂移两侧都看不见」**：本仓的事件分流是按类型
`switch` + `default:` 兜底，于是「服务端新增时间线事件」的后果不是报错，而是静默
丢帧；`EventTypes.timelineVisible` 这类集合是否与实现一致，也只有当有人手工写测试
盯着。这套形状在本仓历史上已经吞过两次真事件（`agent.file.*` 2927 条、
`goal_gate_stopped`）。

**修法一：把服务端目录 vendored 进来，只让测试读。**

- 真源 `super_partyb/apps/go-api/docs/event-catalog.json`（62 entries / 60 类型 / 7 类别 /
  5 动作），副本在 `packages/spb_models/fixtures/`，由 `tools/sync_event_catalog.sh`
  刷新（`cp`，不改写），流程与三条纪律写在 `fixtures/README.md`（issue #118 合入）。
- **生产代码不 import 它**，也不做 codegen（§6.2 禁 `build_runner`）：类型常量与类别
  仍是手写镜像，由 `test/event_catalog_test.dart` 对拍。
- 为什么不用 `sha256` 锁死：CI 在 GitHub Actions 到不了 `git.atjog.com`（§8），
  `sha256` 只能锁「上次同步的那份」，同步一次改一次常量，收益为零。断言改为**语义等价**：
  类别闭集（集合 + 顺序）、`timeline:true` 全部可渲染、`timeline:false` 的类型要么本仓认识
  要么登记在 `EventTypes.diagnosticOnly`。

**这一步当场抓到第一个真 bug**：`habit_pattern_recalibrated` 服务端有产出点、webapp 已渲染
（`chat-timeline.ts` 的 `formatHabitPatternRecalibrationSummary`）、目录写着
`consumers: ["webapp","miniapp","flutter"]`，而本仓**没有 case**——事件落到 `default:`
静默丢弃。顺带发现 `timelineVisible` 比实现少 6 个类型（集合说不可见、实现却有分支）。

**修法二：未知类型的运行时出口（不是渲染一切）。**

判据是三条件**合取**（`EventTypes.shouldSurfaceUnknown`）：不认识 ∧ 落库 ∧ 不像控制事件
（没被服务端标 `diagnostic`，也不在 `diagnosticOnly` 的 12 个登记里）。

为什么不能只判「不认识」：服务端**每次执行都会发** `executor_startup` / `retry_push_done` /
`session_rotated` 这类控制事件，它们本仓没有渲染分支（也不该有）。只按 `isKnown` 判断会让
每一次对话都多出几行「未知事件」——那比静默丢帧更糟，因为用户会以为客户端坏了。

可见出口的形式：一行**弱化**文本「未知事件：`<type>`（×N）（客户端可能需要升级）」，
按 `(turnId, eventType)` 合并计数（评价心跳类不会刷屏），**不透传 payload**
（可能含工作区路径 / stderr / session id，见 §6.105 同一条取舍）。

**日志侧**：`ChatStreamController` 把「未知事件类型」从逐事件 `debug` 改成
**每个类型一次 `warn`**（上限 32 个类型）。逐事件的 debug 有两个毛病：量随事件数线性涨，
且生产默认不输出等于「没说过」。改完之后服务端新增事件在 LC 里是**一条带类型名的信号**。

#### 反向验证

- 把 `shouldSurfaceUnknown` 的三个条件拆成「只看 `!all.contains`」→
  `event_reducer_contract_drift_test.dart` 里「登记在 diagnosticOnly 的控制类不产出项」立刻红。
- 删掉 `unknownSeenEventIds` 去重 → 「同一条事件被重放不虚增计数」立刻红。
- 把 `habit_pattern_recalibrated` 的 case 删掉 → `event_catalog_test.dart` 的
  「目录里每个 `timeline:true` 的类型都能进时间线渲染」立刻红（附类型名）。
- 在 fixture 的 `categories` 里加一个类别而不改 `EventCategory.all` → 类别对拍红。

#### 未验证 / 尚未做

- **真机观感**：本机无 `DISPLAY`（`docs/development.md`）。这一行的视觉权重（是否该更弱、
  是否该合并到诊断面板）需要实机采样。
- **类别维度只到闭集，没有 per-type 映射**：#117 的「18 → ≤7 渲染器合并」被数据否掉
  （服务端 62 条里 50 条都是 `event` 类别、本仓 17 个渲染项里 11 个落 `event`），
  故按类型的渲染分派**保持不变**；类别目前只用于对拍与未来的分流统计。

### 6.108 交付物预览：先换一次性 ticket，再交给浏览器（2026-11）

#### 问题：App 已登录 ≠ 浏览器已登录

`external` 类交付物原本直接拼 UFS 的 `/ufs/preview.html?file_id=…` 打开。该路径在
网关认证之后，而认证靠**浏览器侧**的 host-only `idp_access_token` cookie
（`docs/api-contract.md` §5.2 已写明「系统浏览器需要独立的网关登录会话」）——客户端
用的是 Bearer/header。于是用户明明在 App 里已登录，点一次预览仍要在浏览器里再登一次。
`/_staging/ufs_sites/{slug}/`（PartyB 的 staging `access_url`）在网关上也是
`skip_auth: false, auth_mode: browser`，症状相同。

#### 决策：用 UFS 的一次性预览会话换匿名入口

`POST /api/files/{file_id}/preview-sessions`（**要认证**，走 App 凭证）→
`{url: <PREVIEW_PUBLIC_BASE_URL>/preview/entry?t=ufs_preview_…, expires_at}`；
浏览器打开壳页 → 兑换 → host-only `ufs_preview_session` cookie（`Path=/preview/s/{id}/`、
`SameSite=Strict`）→ 后续资源同源带上。客户端只做「建会话 → 打开」，**不拼预览域 URL**
（host 是部署知识）。

- **只有 HTML/XHTML/SVG 会签发**（`isPreviewableHTMLMime`，否则 **415**）。图片/文本在
  客户端内联渲染，不需要 ticket；其余类型按通道走媒体签名 URL 或旧预览页（见下节
  「external 不是一条通道」）→ **415 与 403/5xx/网络一样回落旧预览页**，回落是「这条链
  不适用」而不是失败。旧预览页会给出服务端原始结论，比客户端一句泛化错误更好诊断。
- **ticket 默认 2 分钟**（`PREVIEW_TICKET_TTL`），必须点击瞬间现取、**绝不缓存**；
  会话 15 分钟、**空闲 5 分钟**（`PREVIEW_IDLE_TTL`，空闲超时后刷新得 410）。
- 资源闭包 = **入口父目录整棵子树**（`buildResourceClosure`），故同目录/子目录相对引用的
  多文件 HTML 应用可直接预览，客户端不需要起本地 server。

#### 客户端渲染边界（谁渲染哪一类）

| kind | 谁渲染 | 实现 |
|---|---|---|
| `text` | **客户端**（spec 卡 / map 卡 / markdown / 纯文本） | `resolveTextPreview` + `AgentFileTextBody` |
| `image` | **客户端** `Image.memory`（解码上限 1024dp×DPR，§6.74） | `_ImagePayload` |
| `external` · `htmlSession`（HTML / XHTML / **SVG**） | **浏览器**（ticket → 系统浏览器） | 两端 `_openAgentFileExternal` |
| `external` · `mediaAccess`（图片 / **音视频** / **PDF**） | **浏览器或系统播放器**（媒体签名 URL） | 同上 |
| `external` · `legacyPreviewPage`（Office / 压缩包 / 未知） | **浏览器**（旧预览页，需浏览器侧登录） | 同上 |

`external` 为什么分三档见下节。

「客户端不做渲染」只适用于 `external` 这一类，而且不是取舍而是渲染器成本：Flutter 没有
HTML/CSS/JS 引擎，内嵌要 CEF 类运行时（Linux 桌面无官方实现：`webview_flutter` 无 Linux、
`flutter_inappwebview` 明确不支持 Linux），自写子集渲染器等于写浏览器——CSS 覆盖不足时
用户看到的是「排版坏掉的应用」，比开一个浏览器窗口更差。

#### external 不是一条通道，而是三条（对齐小程序 `preview_mode`，2026-11）

小程序把预览判型放在**服务端**（`super_partyb/apps/go-api/internal/server/miniapp_artifacts.go`
的 `previewMode()`），客户端只做分发：`webview` → 预览会话；`image`/`audio`/`video` →
短时效签名 URL（原生组件带不了 `Authorization`）；`document`/`download` → 下载后用系统
查看器。时间线的 `AgentFileItem` **没有** `preview_mode` 字段，故判据镜像到本仓库的
`resolveExternalPreviewChannel`（`packages/spb_domain/lib/src/file_preview.dart`），两端
装配层按它分派：

| 通道 | 覆盖 | 用什么 URL | 为什么 |
|---|---|---|---|
| `htmlSession` | HTML / XHTML / SVG | `POST /api/files/{id}/preview-sessions` → ticket | 主动内容必须隔离源；且 Flutter 没有 HTML 引擎 |
| `mediaAccess` | 图片 / 音视频 / PDF | `POST /api/files/{id}/media-access` → `/ufs/media/s/<token>` | 浏览器与系统播放器带不了 `Authorization`；UFS 只给**交互式会话**铸这种 URL（`X-Auth-Context`，service/agent 403，super_partyb#162） |
| `legacyPreviewPage` | Office / 压缩包 / 未知 | `/ufs/preview.html?file_id=…` | UFS `isMediaMime` **不放行** Office（会 415），只能回旧预览页 |

**顺手修掉的一个真 bug：SVG 曾被判成 `image`。** `_imageExtensions` 里有 `.svg`，于是
`Image.memory` 去解码 SVG——它没有解码器（框架不带 svg 解码器；仓库里的
`flutter_svg` 只是经 `flutter_math_fork`（`GptMarkdown` 的公式渲染）进来的**传递**
依赖，没有任何包直接声明它——真要用得先新增直接依赖并改 lockfile），用户得到的是
「图片加载失败」。小程序的处置
更彻底（`preview.ts` 的 `isSvgFile` 分支）：SVG 是可携带脚本的主动内容，`<image>` /
`previewImage` 也不支持 `image/svg+xml`，故一律送独立预览域。这里同取：SVG 归
`external · htmlSession`（UFS 的 `isPreviewableHTMLMime` 本就含 `image/svg+xml`）。
另加一条扩展名兜底——服务端常把 `.html`/`.svg` 报成 `text/plain`，若按 mime 走 `text`
分支，用户看到的是源码而不是页面。

**仍然做不到的**（不属本方案，别当缺口）：紧邻「下载」的系统应用打开路径（`document` →
下载后 `openDocument`）在桌面端**已有**（`_openAgentFile` → `_ensureAgentFileLocal`），
移动端没有（Android/iOS 未实现 `getSaveLocation`，也没有「用系统查看器打开本地文件」的
插件），故移动端 Office 文档只能留在旧预览页（浏览器可能要求登录一次）。

#### 明确不做（同样是决策）

- **不在客户端起本地预览 server**：`file://` 是 opaque origin（ES modules 被 CORS 拦、
  相对 `fetch`/`localStorage`/Service Worker 全不可用），本地跑必须 HTTP，而那会把**不可信
  的生产代码**放到能访问本机全部 loopback 端口的 origin 上（PartyB `AUTH_MODE=header` 只信
  `X-User-ID`）。离线是另一条独立需求，另立项。
- **不放宽 `/ufs/*` 认证**：把 `preview.html` 加进 `skip_auth` 等于 `file_id` 可枚举即
  匿名可读。
- **整站（UFS Sites）点票**：`CreateSession(user, fileID)` 没有 site 维度，staging 站点点票
  不存在；要做是给 UFS 扩展现有 ticket 机制（跨仓库、单独立项）。

#### 部署前提（缺一条 ticket 链就是死的）

1. `UFS_PREVIEW_ENABLED=true`、`UFS_PREVIEW_PUBLIC_BASE_URL` 指向**公网可达**的预览域；
2. AGW 有该预览域的 host 路由 → 预览服务端口，且 `skip_auth: true`（预览服务自己按
   ticket/session 鉴权，「不能经过网关 OIDC 认证」）；
3. `UFS_PREVIEW_ALLOWED_HOSTS` 含该域（否则预览服务直接 404「预览资源不存在」）。
   `EntryAutoRedeem` 默认 false → 壳页会多一个「打开预览」按钮，要免点就
   `UFS_PREVIEW_ENTRY_AUTO_REDEEM=true`。

实测口径（2026-11-17，123）：预览服务 `127.0.0.1:8083`、`PUBLIC_BASE_URL=https://dever-preview.atjog.com`、
`ALLOWED_HOSTS` 含该域，但 123 的 `gateway.yaml` 当时**只有 `tbcc-preview` / `tbcc6-preview`
的 host 路由**，`dever-preview` 落进带认证的默认路由 → 直接 `401`。仓库 `configs/gateway.yaml`
与 123 的配置都补了 `ufs_html_preview_dever` 后该域名才回 200 壳页。

#### 已知限制（CSP 由 UFS 定，客户端只承受）

- `connect-src` **不含 `'self'`**（`SessionHeaders`）：生成的 app 里 `fetch`/XHR 同源 JSON
  会被拦，只放行 `cdn.jsdelivr.net`；
- `img-src 'self' data:`、`font-src 'self' data: + jsdelivr/gstatic`；
- `frame-src 'none'` + `frame-ancestors 'none'`：不能 iframe 内嵌进 App；
- 无 SPA fallback、无目录索引（`GetResource` 精确匹配相对路径），绝对路径 `/x.js` 也 404。

#### 反向验证

- `packages/spb_api/test/ufs_api_test.dart` 的 `UFS preview-session` 组：把 URL 改成客户端
  拼装 → 「解析 url 与 expires_at（URL 原样取自服务端）」红；把 415 分支改成抛错 →
  「415：抛 HttpError(415)」红。
- 删掉两端的回落分支 → 415/403 场景会直接给用户报失败（`_agentFilePreviewUrl` 的
  `catch` 是唯一退回旧预览页的位置）。
- 网关漏 host 路由 → 壳页 401（见上，`curl -I` 可直接复现）。

#### 反向验证（通道分派）

- `packages/spb_domain/test/file_preview_test.dart` 的 `resolveExternalPreviewChannel` 组：
  Office 文档被改成 `mediaAccess` → 「Office 文档不能走 mediaAccess」红（UFS 会 415）；
  `.svg` 被改回 `image` → 「image/svg+xml 归 external」红。
- `packages/spb_api/test/ufs_api_test.dart` 的 `UFS media-access` 组：把 415 当失败抛错 →
  对应用例红；body 不带 `variant` → 「POST + body 带 variant」红（服务端还要按变体取流）。
- 两端 `_agentFilePreviewUrl` 的 `catch` 是唯一退回旧预览页的位置，删掉即 415/403 变用户可见失败。

#### 未验证

- 真机观感（本机无 `DISPLAY`）：壳页多一步「打开预览」是否被用户当成故障。
- 媒体签名 URL 在移动端的外部打开器里是否都能连贯播放（`UFS_MEDIA_TTL=30m`，刷新即 404）。
- PDF 内联渲染仍不做（需 pdfium 类插件，Linux 支持与体积另评）——现在走浏览器，已不需登录。

### 6.110 交付物预览改用独立页面（不是对话框）（2026-11）

#### 问题：对话框把「怎么退出去」变成了要猜的事

预览原本是 `showDialog`。语义上它也是一层 `ModalRoute`——系统返回键同样会 pop 它、
对话不会被退掉。但用户看到的界面里**没有返回入口**：只有右上角 ✕ 和点遮罩。于是
真实反馈是「按返回会不会把对话也退了？」——用户要么不敢按，要么按了落到列表/退出
对话去找退路。另两处代价是尺寸上限（`maxWidth: 900 / maxHeight: 720`：长文本、大
spec、`DataTable` 全在小窗里内滚）与 modal 遮罩（把聊天压暗，既读不痛快也不能顺手
看上下文）。

#### 决策：一份实现、一层页面、三个同源出口

`showAgentFilePreview` 改成向 **root Navigator** push 一层 `MaterialPageRoute`
（`RouteSettings(name: 'agent-file-preview')`），页面是 `Scaffold` + `AppBar`：

| 出口 | 实现 | 结果 |
|---|---|---|
| 系统返回键 | Android/iOS 的 pop 路由消息 | `Navigator.pop` |
| AppBar 返回箭头 | `BackButton` | 同上 |
| 右上角 ✕ | `IconButton` → `maybePop` | 同上 |

三者都**只弹这一层**：对话路由原样留在下面，关预览不会连带退对话。

- **为什么压在 root Navigator**：移动端对话是 `StatefulShellRoute` 的 tab 分支，页面
  若压进分支栈会与「返回对话 tab」的语义缠在一起（tab 切走再切回时还留着预览页）。
  root 层是唯一的「整屏临时面」位置——与 `SpbRoutes.overlay`（无归属输入窗）、
  `login` / `lock` 同一条理由。
- **为什么两端都用页面（不做对称例外）**：桌面没有返回键，但 ✕ 与 AppBar 返回同源，
  多一层转场换来「不被 720px 卡住、内容占满窗口」。§6.10 记录的是**面板族**的有意
  不对称，不是这类「同一件事的两种容器」——换容器就两端一起换，否则判据要分叉。
- **正文仍限宽 980**：桌面最大化窗口下不让正文/图片被拉成一行 2000px（可读行宽），
  窄屏时该上限自然不生效。

#### 代价与边界（诚实记录）

- 桌面端多一次页面转场；预览时看不到对话——与对话框时代等价（多窗口 §6.5 做不到）。
- 图片仍走 `InteractiveViewer` + 解码上限（§6.74 的 `cacheWidth`），页面只是给了它
  更大的可用面积。
- `external` 类**不是**这个页面能解决的：它照旧跳系统浏览器（通道见 §6.108）。
- 预览页不参与 go_router 路由表（`MaterialPageRoute` 直接压 Navigator），故没有可
  分享的 URL；需要「预览某文件」的深链是另一件事，别顺手把它塞进路由表。

#### 反向验证

- `packages/spb_features/test/chat/agent_file_preview_test.dart` 的「返回语义」组三条：
  系统返回键 / AppBar 返回箭头 / 右上角 ✕ 各弹一次后都必须满足「预览页没了，宿主页
  还在」（`find.text('open')`）。改回 `showDialog` 或压进分支栈 → 宿主路由断言即红；
  用 `PopScope(canPop: false)` 拦返回 → 系统返回键那条红。
- 未注入能力时不 push（`hasAny` 假 → 找不到 `agent-file-preview-page`）：改成
  「先 push 再判空」会让「点了没反应」的框重新出现。

#### 修：返回请求落到宿主时，宿主拒退（2026-11 真机回归）

**症状**：真机（移动端）预览完按返回，**退回了对话列表，对话也没了**。而组件级
的「返回语义」三条全绿。

**根因**：预览压在 root Navigator，对话在**分支 Navigator**（`StatefulShellRoute`
的 tab 栈）。系统返回在 go_router 里先试「当前分支 navigator」
（`GoRouterDelegate._findCurrentNavigators`），只靠「shell 之上压了 pageless
route 就 break」这条**实现细节**兜住。判据一旦不成立，被问到的就是**对话页**：
`maybePop` 弹掉对话、预览仍在 root 栈顶——再按一次退预览，落地就是列表。

一句话：把「只弹一层」寄托在框架/路由库的内部优先级上，是错的。组件级用例的
宿主与预览页在**同一个** navigator，永远看不到这类缺陷。

**决策**：判据换成「谁在栈顶」，两侧各一道。

| 侧 | 实现 | 作用 |
|---|---|---|
| 预览页 | 三个出口共用 `_dismiss` | 先验 `ModalRoute.isCurrent`：不在栈顶就什么都不做（退场动画期间重复点、上面又压了别的路由都不会误弹下层） |
| 宿主页 | `AgentFilePreviewHostGuard`（对话页 / 轮次详情面板） | 预览开着时 `canPop: false`，把这次返回**转给预览自己**关自己；没有预览时完全透明 |

登记表 `_previewDismissers` 是 **LIFO 栈**（预览理论上可叠层），层数变化经
**微任务**推给守卫——注册发生在预览页 `initState`（push 首帧）、注销在 `dispose`
（树已锁），同步通知会让宿主的 `ValueListenableBuilder` 在 build 期间被标脏而抛断言；
微任务仍早于任何返回请求（那是独立的平台消息回合）。

**反向验证**（都在装配层，走**真实 router**，宿主与预览页分属两层 navigator）：

- `apps/spb_mobile/test/router_agent_file_preview_test.dart`：AppBar 返回 / 系统返回 /
  **直接对分支 navigator 发 pop**（= 判据失效时 go_router 的行为）→ 都必须「预览没了、
  对话还在」。第三条把守卫改成 `canPop: true` 即红（实测）——它就是本次回归的现场。
- 同文件另两条守「守卫不吃返回」：预览关掉后返回仍照常退对话；以及「用例结束时预览
  还开着」的拆卸路径（层数回不到 0 会让返回永久失效）。
- `apps/spb_desktop/test/router_agent_file_preview_test.dart`：桌面无分支栈，守
  AppBar 返回 / 系统返回 / ✕ 三条仍只弹一层（守卫在单 navigator 下是空操作）。

#### 后续（2026-11）：图片两段式 + 预览域可达性预检

页面本身只是容器，两处体验问题在容器之外：

- **图片先出形、后出清晰**：`AgentFilePreviewCallbacks.loadThumbnail` 与原图**并行**
  发起（`GET /api/files/{id}/thumbnails/256`），小图回来就把形状铺上、底部一条
  `LinearProgressIndicator` 表示原图还在路上，原图到位后**整块替换**。小图失败
  （未注入、非图片、服务端没开缩略图、请求出错）一律静默退化为原来的转圈——
  占位是增强，不能让「本该能看原图」的文件变成一条报错。它也**不计入** `hasAny`：
  只配了小图不能让预览入口出现（那样点开必然空白）。
- **开页前探一次预览域**：ticket / 媒体签名 URL 的 host 是服务端下发的部署知识
  （`UFS_PREVIEW_PUBLIC_BASE_URL` / `UFS_MEDIA_PUBLIC_BASE_URL`），客户端没有备用
  域名，也没有「换一个」的余地。不探测的话，域名不可达时用户只会在浏览器里看到
  一张死页面，而 `openInBrowser` 仍返回 true、客户端一无所知。故 `_agentFilePreviewUrl`
  对 `htmlSession` / `mediaAccess` 两条通道用 `spb_core` 的 `probeUrl`
  （与端点选择同一个 TCP 判据、同一个 1.5s 超时）探一次；不通就回落旧预览页
  （它挂在已被启动探测选中的 `ufsBaseUrl` 上）。`legacyPreviewPage` 不探——它本来
  就在那个 host 上。探测函数自身抛错**放行**（增强不是门禁）。

反向验证：`packages/spb_core/test/probe_url_test.dart`（端口默认值 / false 透传 /
非 http(s) 放行 / 抛错放行）；`agent_file_preview_test.dart` 的「图片两段式」两条
（把占位当最终图 → 「原图没到不能把占位当最终图」红；小图失败不静默 → 「small
取不到仍出原图」红）。

#### 未验证

- 真机观感（本机无 `DISPLAY`）：移动端 AppBar 返回箭头与系统返回手势（edge swipe）
  是否都被用户当成「关掉这一页、对话还在」。

#### 入口覆盖：交付物弹层 / 侧栏也接预览（2026-11）

预览页早就存在，但**入口只有时间线**那几处：`AgentFileCard`、`AgentFileBatchCard`、
用户消息的附件气泡、轮次详情面板的卡片。全都是 SSE 归约出的 `AgentFileItem`。

「按对话浏览产出」的 `GroupDeliverablesPanel`（移动端底部弹层 / 桌面端对话侧栏 tab）
一直**没有**预览，只有「下载 / 用默认程序打开 / 在文件管理器中定位」——而移动端连
这几项都没有，只有下载。结果是：想在手机上看一眼 agent 刚才产出的报告，得先下载、
再去系统文件管理器里找。面板恰恰是最方便浏览产出的入口，这个缺口很刺眼。

**为什么之前没接**：面板早于预览页（§6.108 / §6.110）成形，它拿的是 `UfsFileEntry`
（UFS 全量清单），不是 `AgentFileItem`（事件归约）。两者是不同身份空间，没人做过
映射，所以「加一个预览按钮」看着简单，实际要先决定**映射哪些字段**。

**接法**（`group_deliverables_panel.dart` 的 `_agentFileItemOf`）：只搬预览用得到的
四项——`ufsFileId`（取数）、`relativePath` + `fileName`（判型）、`mimeType`（判型 +
三条外部通道）、`sizeBytes`（视频「要不要压缩版」的阈值）。`createdAt` 预览页不读
（标题栏只有名字/体积/类型），故用 UFS 的 `updatedAt` 兜底、再退 epoch——**不取
`DateTime.now()`**，那会让同一个文件两次预览产生不同的渲染输入，测试也就没法断言。

**能力只有一份**：两端各自把 `AgentFilePreviewCallbacks` 的构造抽成
`_agentFilePreviewCallbacks()`，时间线卡片与交付物面板共用。各自内联一份的后果不是
编译错误，而是「时间线里能预览、交付物面板里点预览没反应」这类只在真机上才看得出
的差异（与 `tools/check_wiring_parity.sh` 守的接线一致同一类问题）。

**单击语义（唯一改到既有行为的地方）**：

| 行状态 | 改动前 | 改动后 |
|---|---|---|
| 已下载 / 已同步（有本地副本） | 单击 → 打开本地副本 | 不变（肌肉记忆不破） |
| 未下载（没本地副本） | 无 `onTap`，「点了没反应」 | 单击 → 预览 |

预览图标（`deliverable-preview-<相对路径>`）始终另给一个显式入口，两个动作各自可见，
不靠单击语义猜。未注入 `onPreview` 时与改动前**逐字一致**（`hasAny` 假 → 不渲染图标、
单击回落到仅打开本地副本）。

**守卫放在面板自己身上**（`AgentFilePreviewHostGuard` 包在 `GroupDeliverablesPanel`
的 `build` 里，而不是各调用点）：移动端弹层是分支 navigator 上的 `PopupRoute`，桌面端
侧栏是对话页 route 的子节点——两处都必须被覆盖，而放在调用点就漏一个。`PopScope`
只对它所在 `ModalRoute` 生效，故内层面板包守卫在两边都对；无预览时完全透明。

**反向验证**：

- `packages/spb_features/test/chat/group_deliverables_panel_test.dart` 的「预览」组五条：
  点图标开页并渲染出内容、未注入无图标、无副本时单击退化为预览、有副本时单击仍是
  打开（**不**额外弹预览）、软删条目无入口。
- `apps/spb_mobile/test/router_deliverables_preview_test.dart` 四条：弹层里开预览并渲染
  出正文、系统返回只关预览（弹层与对话都在）、**直接对弹层所在 navigator 发 pop**
  （= 判据失效时 go_router 的行为）时由面板守卫转给预览、预览关掉后返回恢复「关弹层」。
  第三条把守卫改成 `canPop: true` 即红（实测）——它就是面板这一层的新现场。
- `apps/spb_desktop/test/router_deliverables_preview_test.dart` 三条：侧栏里开预览、系统
  返回只关预览（侧栏内容与对话都在）、预览关掉后返回退回列表。


## 6.113 普通对话附件与全局快速对话（2026-11）

普通对话输入栏在 Android 与桌面端均提供「添加文件」；上传到当前 group workspace，
随后通过 `file_context` 引用，保留当前 Agent。全部文件成功上传才提交消息，失败保留
草稿，原样重试复用文件标识和幂等键。用户气泡展示服务端回传的附件并可打开预览。
服务端大小与类型限制仍适用，见 API 契约。

快速对话的目标是「从当前流程呼出，发送后回到当前流程」。列表里的按钮仅为应用内入口，
不能替代系统集成。本次 Android 接入：

- 系统分享菜单接收文字、链接、单个或多个文件；系统截图后通过分享菜单传入截图。
- 支持 `ACTION_PROCESS_TEXT` 的应用在选中文字菜单中显示「PartyB 快速对话」。
- Android 快捷设置提供「PartyB 快速对话」磁贴。首次在系统快捷设置的「编辑」中
  添加；之后复制文字、下拉点磁贴，即可预填快速对话。磁贴先解锁设备，再打开独立
  临时任务；发送成功或退出时移除临时任务，回到先前应用。
  Android 14+ 用 `startActivityAndCollapse(PendingIntent)`，旧版本用 Intent 重载。
- 剪贴板读取分两步：启动时仅识别磁贴入口，Flutter 绘制并通过登录/应用锁守卫后
  发出读取请求；原生侧等窗口获得输入焦点再读取一次，避免 Android 10+ 拒绝后台
  访问，以及首帧与焦点互等。切回前台不重读、不覆盖草稿，也不会自动发送。
  只取首项文字，不读取 URI 指向的文件；空、非文字、超过 20 万字符或读取失败时
  给出提示并允许手动输入。没有后台剪贴板监听。
- `QuickCaptureActivity` 使用独立临时 Activity，复用 Flutter 快速输入页面与 enqueue 链路。
  发送成功或确认丢弃后调用 `finish()` 返回来源；失败留在原页。应用内入口则弹出当前路由。
- 临时 engine 不启动通知与离线队列；登录/解锁沿用主应用认证守卫，OIDC 回调转交临时
  engine，避免授权码被两个 engine 竞争消费。登录后仍回到分享草稿。
- 外部 content URI 在后台线程流式复制到专用缓存，再交给 Flutter；最多 10 个文件、
  单文件 50 MiB、合计 100 MiB，临时页销毁后清理，意外退出残留下次导入清理。
  原始文件名与缓存路径分离；不能依赖 IO 版 XFile 的构造参数 name。

桌面端继续使用已有 Alt+Space/托盘悬浮窗及退出还原逻辑；本次未新增桌面系统右键菜单。
Android 屏幕内容通过用户主动分享截图进入，不包含 AccessibilityService、默认助手或
MediaProjection 的直接屏幕抓取，也不申请系统悬浮窗权限。

本地自动化覆盖上传/发送失败重试、绑定当前 group、同名文件、分享预填、全部附件成功
才发送、成功关闭、草稿返回确认、登录与锁屏重定向。Android 调试 APK 仅供编译验证；
正式产物仍由 GitHub Actions 构建发布。真机验收应从浏览器选中文字、相册分享多图、
系统截图分享分别进入，验证成功后回到各自来源，并覆盖未登录/锁定、取消与上传失败。
磁贴另验 Android 13 及以下与 Android 14+：主应用关闭/后台、系统锁屏、应用锁定时
复制并呼出；确认先解锁再预填，发送或取消返回原应用，空剪贴板可手动输入。
