# 待办与里程碑

> 本文件由 `AGENTS.md` 拆出（内容等价，仅按主题重排）。M0 / M1+ 的完成情况与仍缺的项。勾选状态是**事实记录**，不是计划。

> 编号（`§6.x` / `§5.x` / `[§7](design-decisions/build-and-release.md)` …）**全局稳定**，跨文件引用已改成相对链接；完整索引见 [`设计决策索引`](design-decisions/README.md)。

---

## 10. 待办与里程碑

### M0：骨架验证（**已完成**）

- [x] 工作区搭建（Pub Workspaces + melos）
- [x] 分层骨架（9 packages + 2 apps）
- [x] `dart analyze` 全绿
- [x] Linux release 构建成功（26 MB，自包含）
- [x] 核心代码：错误类型 / 日志 / 契约模型 / SSE 客户端 / 事件归约
- [x] ~~多窗口可行性~~ → `window_manager` **做不到**；改用「主窗口临时变身」（见 [§6.5](design-decisions/architecture.md)）
- [x] 托盘 + 全局快捷键（`bootstrap.dart` 已接 `window_manager`/`tray_manager`/`hotkey_manager`）
- [x] **OIDC 登录打通**（桌面端 RFC 8252 §7.3 loopback 授权码流程，见 `docs/rfc8252-loopback-signin.md`；粘贴导入为降级路径）
- [x] 剪贴板文件读取的原生实现（Linux/Windows/macOS 三平台 `clipboard_files` channel，见 [§6.8](design-decisions/architecture.md)）

### M1+：功能实现（**大部分已完成**）

- [x] 连续语音交互：会话状态、自动续录、草稿版本、暂停/撤销与两端装配，复用现有 SpeechApi。**本地实现与无头验证完成，真机待验**；见[语音实施计划](voice-interaction-implementation-plan.md)。
- [x] 语音意图与改写：复用后端 Jev 和统一 LLM 配置接入客户端，含严格语音发送的独立门控与去重。**本地实现与无头验证完成，真实模型线路与真机待验**；见[§6.123](design-decisions/voice-interaction-decision.md)。
- [x] 无法识别后的语音重输：取消逐句候选选择，本句先暂存、`unknown` 后客户端反馈并恢复听写、明确跳过、未解决时统一提交门控；客户端闭环已实现（六次独立提交 + 页面级旅程测试），**真实 Jev/改写线路、真实音频与真机行为待验**，见[§6.124 §7](design-decisions/voice-agent-tools.md#7-无法识别后的语音重输已实现待真实验收)。
- [ ] 音频与说话人优化：对照现有 Whisper `vad_filter=true`，评估独立 VAD 和服务端声纹 shadow 模式；A1/A2 未实施，不阻塞连续草稿交互，见[语音实施计划](voice-interaction-implementation-plan.md)。
- [x] 免手回复首段语音到达即开播：无缺口前缀增量追加，看门狗/超时不打断已播前缀；本地实现与无头验证完成（`9236ea6`），**真实 TTS 首段时延与音序待真机验**，见 [§6.125 §11.22](design-decisions/hands-free-quick-chat.md#1122-首段语音到达即开播超时不打断已播前缀)。
- [x] 个人助手页三段式布局：固定顶栏 / 只滚对话 / 固定输入区，紧凑播放器停靠，TTS 偏好移回设置，历史回看与统一反馈；widget 五尺寸与旅程测试通过，**桌面宽窗/深色/读屏与真机验收待做**，见 [§6.125 §11.31](design-decisions/hands-free-quick-chat.md#1131-个人助手页三段式布局与控件归位)。
- [x] 个人助手页附件与桌面键盘路径：输入区回形针 + 可移除附件 chip（拖入可见、超限强制展开），桌面端进入即聚焦且 `Enter` 提交；widget 测试通过，**真机文件选择/拖入观感与桌面宽窗待验收**，见 [§6.125 §11.32](design-decisions/hands-free-quick-chat.md#1132-助手页附件入口与桌面键盘路径)。
- [x] 助手页语音坞折叠与真实输入波形：默认单行语音坞 + 按需浮动编辑，go-api `question`/改写 diff 自动展开，发送/清空自动收回；平台 `inputLevel` 真实电平驱动波形，转写/关麦/播报时静止；字号收敛到 `bodyLarge`/`bodyMedium`/`listMeta`。quick_capture 与平台语音测试通过，**真机波形观感、宽窗与读屏待验收**，见 [§6.125 §11.39](design-decisions/hands-free-quick-chat.md#1139-助手页语音坞折叠与真实输入波形)。
- [x] 助手头像短反应与只读配置：顶栏字母头像（48 dp 目标、极矮屏隐藏）在跳过/算了/停止/发送/出错生效后播有限反应，监听时状态环消费真实 `inputLevel`；点击只读弹层仅展示安全字段，不渲染 `provider_config`/`env`/`content_md`，未绑定助手显示自动路由；桌面与移动宿主注入 `AgentsApi.getAgent`。widget 测试通过，**真机触感/动效观感与读屏待验收**，见 [§6.125 §11.40](design-decisions/hands-free-quick-chat.md#1140-助手头像短反应与只读配置弹层)。
- [x] 改写失败与重说/跳过解卡：`discardFailed()` 放弃失败改写要求，重说/跳过/放弃改写都一并解除门控；失败无 diff 时也给可见的「放弃改写」按钮；domain 与 quick_capture 自动化通过，见 [§6.125 §11.33](design-decisions/hands-free-quick-chat.md#1133-改写失败与重说跳过不再互相卡住)。
- [x] 改写合并为一次 LLM 调用并抑制噪声累加：`resolve_action` 在 `edit` 时内联返回完整改写草稿，客户端整段替换；提示词与 Jev 证据阻止噪声/指令被 `append`；客户端校验/现算 diff，过滤纯语气词与重复句；两端自动化通过，见 [§6.125 §11.34](design-decisions/hands-free-quick-chat.md#1134-改写合并为一次-llm-调用并抑制噪声累加)。
- [x] 助手页固定状态提示的系统语音播报：`spb_platform` 新增 `SystemTts`（移动端通道 / 桌面进程），偏好 `handsFreeStatusTtsEnabled` 默认关闭，只念三句固定提示并抑制外放窗口内的转写；平台、features、两端装配测试通过，**真机引擎/中文语音包/音频焦点与窗口时长待验收**，见 [§6.125 §11.41](design-decisions/hands-free-quick-chat.md#1141-助手页固定状态提示的系统语音播报)。
- [x] 用户孪生（Twin）客户端页面（[#136](https://<gitea-host>/dever/super_partyb-flutter/issues/136)）：模型/API/领域规则/四标签页（探索·画像·关注·委托）与两端装配已完成，`available=false` 只读降级、写失败回滚、无 SSE 手动刷新；自动化通过，**真机与人工交互验收待做**，见[用户孪生实施计划](user-twin-implementation-plan.md)与 [§5.2.4](api-contract.md)。
- [x] 助手页反馈图标化与头像拟人反应：`Hint` 支持图标/短标签（助手页显示短标签，完整文案保留语义与 tooltip），头像 reaction 扩到回复到达/需要重说/重试/重录；错误与发送门控保持全文；自动化通过，**真机观感/读屏待验收**，见 [§6.125 §11.42](design-decisions/hands-free-quick-chat.md#1142-助手页反馈图标化与头像拟人反应)。
- [x] 助手页免手闭环：回复期新增离线口令「不播了」（只撤本轮自动播报），语音口令与页面动作生效后统一给触觉/提示音/固定短句确认（`_cueVoiceAction`），等待期提示与顶栏补上可说口令；自动化通过，**真机 token 序列、外放误触与音频焦点待验收**，见 [§6.125 §11.43](design-decisions/hands-free-quick-chat.md#1143-助手页免手闭环回复期补口令与语音动作的听觉确认)。
- [x] 助手页思考/工具期固定短句提示：`CurrentReplyEvent.steps` 驱动按动作分档的固定短句，思考 8 秒静默才补一句「还在处理」，一轮最多 3 句且间隔 ≥ 8 秒，失败只提示一次；服务端 `narration` 仍只覆盖思考段（无工具 feed），自动化通过，**真机节奏与听感待验收**，见 [§6.125 §11.44](design-decisions/hands-free-quick-chat.md#1144-思考与工具调用期的固定短句提示)。
- [x] 助手页两种交付形态：`AssistantDeliveryMode { voice, text }`，语音模式为通话式（大头像 + 主状态 + 当前一步 + 详情按需展开，静音降级时正文自动可读），口令说明改为「可用口令」弹层，切形态不动会话与草稿；自动化通过，**真机首屏与小屏观感待验收**，形态按账号持久化（`VoiceSendPreferences.handsFreeDeliveryMode`）。见 [§6.125 §11.46](design-decisions/hands-free-quick-chat.md#1146-助手页的两种交付形态语音通话式与文字对话式)。
- [x] 语音口令补「做到哪了 / 我能做什么 / 文字模式 / 通话模式」四条（整句音节匹配，音节全部取自模型 `tokens.txt`），头像按思考·执行·回答分轻重并播一次有限脉冲；自动化通过，**新口令的真机命中率与误触率待验收**，见 [§6.125 §11.47](design-decisions/hands-free-quick-chat.md#1147-语音口令补问进度--问口令--换交付形态头像分出思考执行回答)。
- [x] 声音交付抽成 `_VoiceCueDelivery` mixin（`voice_cue_delivery.dart`）：事件型提示、动作确认、思考/工具期限频进展与系统 TTS 外放窗口集中在一处，宿主状态用抽象成员声明，行为未变，见 [§6.125 §11.48](design-decisions/hands-free-quick-chat.md#1148-把声音交付从-_quickcapturecore-抽成-_voicecuedelivery-mixin)。
- [x] 助手页通话形态可用性收敛（[§11.50](design-decisions/hands-free-quick-chat.md)）：采集开关与结束听写移到底部控制条（compact 收进主区滚动）、等待期播报关麦按钮改「已关麦」、详情自动展开后本轮不再自动收起、语音大头像不再点开配置（入口移到「更多 → 助手信息」）、主状态与次行去重、横屏两栏/矮屏缩头像/预览只留回复；自动化通过，**真机拇指可达性、横屏与读屏待验收**。
- [x] 助手页主区居中、头像四档与预览去标记（[§11.50.1](design-decisions/hands-free-quick-chat.md)）：详情未展开时主区在视口里垂直居中（原先 390×844 上留 309px 空白）、头像按 48/64/72/96 四档取值且首字母随圆径缩放、收起态预览去 Markdown 标记不再露字面 `**`；quick_capture 408 项与双端测试通过，**真机竖屏观感待验收**。
- [x] 移动端耳机麦克风优先与桌面输入说明：开麦前用 `listInputDevices` 按 有线 → USB → 蓝牙 LE → 蓝牙 SCO/HFP 选设备（`pickHeadsetInputDevice`），无耳机/枚举失败回退系统默认；Android 仅蓝牙耳机切 `modeInCommunication`；诊断报告记录最近一次选中的耳机名称；Windows/Linux 不指定设备并补文档说明默认输入与插拔后重开；自动化通过，**真机耳机/内置麦对照待验收**，见 [§6.121](design-decisions/platform.md) 与[唤醒排查](voice-wake-troubleshooting.md)。
- [x] 声纹筛选诊断：开启「优先听本人」后记录最近一次相似度/阈值/有声时长与通过/拒绝（失败只记固定类别，如全静音、提取失败、超时），报告新增「最近一次声纹」行；连续重复的同一诊断事件合并计数；自动化通过，真机分数对照待验收，见 [§6.121](design-decisions/platform.md) 与[唤醒排查](voice-wake-troubleshooting.md)。
- [ ] 免手语音真机验收：真实音频意图准确率/否定词漏识别、后台/锁屏/耳机/来电/麦克风抢占、免手完成率与操作次数；状态提示系统语音的真机可用性随本项验收，不把无头测试或调试构建当作通过。

- [x] 工作概览首页：桌面和移动端按[低保真交互原型](prototypes/work-overview/README.md)接入待确认、任务与交付物的实际接口，见 [§6.120](design-decisions/architecture.md)。
- [ ] 工作概览真人验收：在桌面和手机各计时查找待确认事项、异常任务和交付物预览。
- [x] 普通对话附件上传（Android/桌面共享输入栏），Android 系统分享与选中文字快速对话、发送后返回来源；本地实现与自动化验证，平台范围及真机验收见 [§6.113](design-decisions/chat.md)。尚未发布。
- [x] Android 快捷设置「PartyB 快速对话」磁贴：复制文字后呼出、通过登录/解锁后在前台读取一次、发送后返回原应用；真机验收待完成，见 [§6.113](design-decisions/chat.md)。

- [x] PWA / SPBF 站内通知对齐（[#120](https://<gitea-host>/dever/super_partyb-flutter/issues/120)）：桌面/移动应用级接入、共享通知中心/前台提示、完成与失败通知、持久版本判重、跨端已读与 Go 契约样本；实现已落地；真机侧由 [#90](https://<gitea-host>/dever/super_partyb-flutter/issues/90) 验收（Windows / macOS / Linux / Android 全部通过），发布验收仍独立跟踪。
- [x] 系统通知真机验收（[#90](https://<gitea-host>/dever/super_partyb-flutter/issues/90)）：Windows / macOS / Linux / Android **全部通过**（toast 弹出与点击回调、状态栏白剪影与冷启动、锁屏 ≥20 分钟与重启后恢复）；iOS 按 #111 的 no-doing 收窄，改由 webapp/PWA 的 Web Push 覆盖（见 [§6.109](design-decisions/runtime-and-ops.md)）。
- [x] 启动后 20 分钟 RSS 66.9 → 253.4MB「无解释爬坡」（[#96](https://<gitea-host>/dever/super_partyb-flutter/issues/96)）：真机复核确认常驻两百多 MB、无单调上升 → **工作集口径**而非泄漏；观测补强（启动基线 / 峰值时刻 / 同步在途字节）保留，见 [内存审计 §4.5](memory-audit.md)。
- [x] Android 通知栏一直为空（release 包）：资源压缩把只被 Dart 字符串引用的 `ic_notification` 删了，`show()` 抛 `invalid_icon` 后静默降级；修法 `res/raw/keep.xml` + 产物级守卫，已在本地 release 产物验证（见 [§6.114](design-decisions/build-and-release.md)）。
- [x] 桌面端点通知落回对话列表而不是那个 group：`showWindow` 的「切到默认页」导航晚于 payload 落位，把它顶掉；修法 = 新增 `revealWindow`（只提前台不换路由）+ 两端落位守卫（见 [§6.117](design-decisions/platform.md)）；本地自动化回归通过，桌面真机点击待复核。


- [x] OIDC 登录（自实现 PKCE + loopback，非 `flutter_appauth`）
- [x] 账号安全入口（Passkey / 双因素）：设置页跳系统浏览器打开 IdP `/dashboard/security`，客户端不做 WebAuthn ceremony（见 [§6.103](design-decisions/auth.md)；原生 passkey 评估见 id-provider#40）
- [x] 两端切账号身份与离线缓存归属失效（[issue #103](https://<gitea-host>/dever/super_partyb-flutter/issues/103)，见 [§6.90](design-decisions/auth.md)；本地修复与自动化回归）
- [x] 对话列表刷新竞态、SSE 删除后复活及归档快照丢失（[issue #104](https://<gitea-host>/dever/super_partyb-flutter/issues/104)；本地修复与自动化回归）
- [x] 页面可用性修复（[issue #105](https://<gitea-host>/dever/super_partyb-flutter/issues/105)）：聊天顶部操作分行、同步设置草稿离开保护、首屏同步入口、桌面表单限宽、侧栏换行与触控/语义补齐；本地自动化及离屏截图验证通过，真机待复核。登录非主路径折叠为 #98 的部分完成。
- [x] 对话卡片待确认计数、任务失败/阻塞摘要与当前任务名称（[issue #106](https://<gitea-host>/dever/super_partyb-flutter/issues/106)）：两端复用全局查询与列表快照，进入/返回及手动刷新时更新；完整性边界、刷新行为和大字号布局已通过本地自动化及离屏检查，真机待复核。
- [x] 桌面对话列表限宽单列、三层摘要与状态降噪，两端常显管理菜单：本地交互/布局回归及离屏检查通过，真实窗口操作待复核。
- [x] 对话列表 + SSE 实时流（cursor 续接 / 切 group 复用连接 / 加载更早历史）
- [x] 流式回复空 ID 导致多轮正文滚动消失：已复现并修复，自动化回归通过（[issue #100](https://<gitea-host>/dever/super_partyb-flutter/issues/100)，见 [§6.85](design-decisions/chat.md)；Windows release 待设备复核）
- [x] 长对话性能评审：追底动画去重、Markdown 完成时保留解析状态、稳定链接回调、行索引缓存与图片缓存修复（见 [§6.47](design-decisions/performance.md)；本地回归通过，Windows release 待设备复核）
- [x] 已读长短消息往返滚动时总高度变化：补充按行身份保存的布局高度缓存，历史前插复用、窗口与字号变化重测（见 [§6.47 第十节](design-decisions/performance.md)；本地回归通过，Windows 实机流畅度待验证）
- [x] 上翻加载历史保持阅读位置，分页在途切组隔离旧响应（[issue #100](https://<gitea-host>/dever/super_partyb-flutter/issues/100)，见 [§6.85](design-decisions/chat.md)；本地回归通过，Windows release 待设备复核）
- [x] 对话列表卡片化 + 列数跟随宽度（移动端一列、桌面端并排 2~4 列）
- [x] SSE 传输层单测（issue #41，含测出的 UTF-8 分片损坏修复，见 [§6.22](design-decisions/testing.md)）
- [x] 消息发送 + 无归属入口（悬浮窗）
- [x] 失败 turn 重发（`ErrorItem` → 重新投递，见 [§6.14](design-decisions/chat.md)）
- [x] 首 token之前的分发进度条（[issue #114](https://<gitea-host>/dever/super_partyb-flutter/issues/114) 阶段 2，服务端见 super_partyb#181）：`dispatch_stage` 只认本端 rid、不进缓冲/游标、500ms 门槛、root 收尾即收起，见 [§6.106](design-decisions/chat.md)；本地自动化回归通过，**已真机验收**（123 开关已开、用户实测看到进度；`9ab3b54` 补了「帧到没到」的诊断日志，判读见 [§6.106.1](design-decisions/chat.md)）
- [x] 事件契约目录对拍 + 契约漂移可见出口（[issue #116](https://<gitea-host>/dever/super_partyb-flutter/issues/116) / [#117](https://<gitea-host>/dever/super_partyb-flutter/issues/117) / [#118](https://<gitea-host>/dever/super_partyb-flutter/issues/118)）：vendored `event-catalog.json` + 语义对拍（类别闭集 / timeline 全覆盖 / 控制类闭环）、未知类型不再静默（一行「未知事件」+ 每类型一次 warn），顺带修掉 `habit_pattern_recalibrated` 被丢弃的真 bug，见 [§6.107](design-decisions/chat.md)；「18 → ≤7 渲染器合并」按票面数据不成立，保持按类型分派
- [x] `error` 事件按服务端 `code` 出表现（[issue #115](https://<gitea-host>/dever/super_partyb-flutter/issues/115)，服务端 P0 见 super_partyb#182）：`code` 闭集镜像 + vendored 对拍（`tools/sync_error_codes.sh`）、正文只取 `message`、`detail` 折叠进「技术详情」、`retryable` 决定「重发」，见 [§6.105](design-decisions/chat.md)；本地自动化回归通过（含 `error_banner` golden 未变），123 真实 OOM / 限流事件待复现复核
- [x] 发送的乐观回显（请求在飞时「发送中」，issue #52，见 [§6.50](design-decisions/chat.md)）
- [x] 对话内搜索（搜已加载时间线，见 [§6.15](design-decisions/chat.md)）+ 窄屏 AppBar 溢出修复（issue #31）
- [x] 跳到会话内某一轮：`/chat/{groupId}?turn={turnId}` 深链（搜索命中 / 待确认收件箱 / 习惯执行历史 / 我的轮次四处入口都带上锚点，落位 + 高亮 + 「回到最新」，见 [§6.92](design-decisions/chat.md)）：本地自动化回归通过，真机跳变观感待复核；越界自动补页（[#108](https://<gitea-host>/dever/super_partyb-flutter/issues/108)）已做；OS 层深链按 [#109](https://<gitea-host>/dever/super_partyb-flutter/issues/109) **定案不做**（`status/not-doing`：无分享入口，且「点通知落到 group」已覆盖落地需求）
- [x] 轮次导航刻度条（会话右侧竖置刻度：常驻横杠 + hover 显示各轮问题前 24 字 + 刻度列可滚 + 点击跳转；触屏改开 48dp 列表弹层、窄屏走「更多」菜单，见 [§6.94](design-decisions/chat.md)）：本地自动化回归通过（含面板淡入淡出 / 横杠伸缩的动效用例与「减少动效」降级）；hover 观感、触控板手感与真机触屏点按待复核
- [x] spec 看板：Table、六类 Chart、响应式 Stack/Grid、状态快照取值（见 [§6.9.4](design-decisions/runtime-and-ops.md)；本地回归与 golden 通过，设备效果待验收）
- [x] 交付物同步（单向拉取 + 双向回传与冲突物化）
- [x] groupsync 待确认同步项（单文件超体积 / 单目录超数量或总量 / 短时突增 → 服务端挂起不上传，客户端原本完全没有出口）：`spb_models` 契约 + `spb_api` 两个端点 + `spb_domain` 跨 group 聚合（4 路并发、单 group 失败隔离）+ 设置页「交付物同步」标签的 `WorkspaceSyncReviewsSection`（同步 / 忽略，无 SSE 故 15 秒轮询），见 [契约 §5.2 附](api-contract.md#workspace-sync-待确认项groupsync-挂起队列)；本地自动化回归通过，123 上真实触发一次挂起待复核；文件面板内的第三处挂载（[#122](https://<gitea-host>/dever/super_partyb-flutter/issues/122)）与 `sync_state` 行标记（[#123](https://<gitea-host>/dever/super_partyb-flutter/issues/123)）按定案 `status/not-doing`（理由与重评估触发见该契约段）
- [x] 自动同步（启动后一次 / 周期 N 分钟，默认关闭；仅桌面端装配，见 [§6.42](design-decisions/sync.md)）
- [x] 进对话时按需同步（默认关闭；判定命中只提示、不静默下载，见 [§6.43](design-decisions/sync.md)）
- [x] 设置页（目录 / 范围 / 媒体开关 / 单文件上限 / 本地清理）
- [x] 导出诊断日志（issue #40 第一层：环形缓冲 + 环境信息 + 脱敏，见 [§6.20](design-decisions/runtime-and-ops.md)）
- [x] 本地文件日志 + 会话标记（[§6.57](design-decisions/runtime-and-ops.md)：`FileLogSink` / `MultiLogSink`，能区分「崩了」与「被关了」，日志与 `sync.db` 同根）+ 默认同步目录可见标记（「默认，可修改」）
- [x] 悬浮窗进入失败时回滚窗口属性（[§6.57](design-decisions/runtime-and-ops.md)：只回滚真的改过的、逆序、失败仍导航）
- [x] Windows「定位/打开交付物」落在默认视图（issue #97）：路径归一化 + `SHOpenFolderAndSelectItems` 原生定位，见 [§6.75](design-decisions/platform.md)（FFI 真机行为待 Windows 实测）
- [x] 同步目录未选择时的默认值（[§6.57](design-decisions/runtime-and-ops.md)：`~/Documents/Super PartyB` → 应用数据目录，仅桌面端）
- [x] 工具调用折叠 + 「动态」面板 + 流式进度条（展示层批卡、诊断→动态并两端可见、底部状态条报工具进度）
- [x] 对话等待提示统一为轮次状态栏：阶段互斥、工具/时长详情按需展开、重复转圈移除（本地回归与两端接线验证通过，真机待复核）
- [x] 全局错误兜底（issue #45：三道防线 + 静默 catch 守卫，见 [§6.24](design-decisions/testing.md)）
- [x] 移动端首页去掉底部标签栏 + 入口按频率分档（[§6.115](design-decisions/architecture.md)）：新建改 FAB ＋、快速输入/习惯/记忆/设置收进 `≡` 菜单，路由扁平化；两端接线由 `check_wiring_parity.sh` 守
- [x] 用户记忆页（`/memories`，[§6.116](design-decisions/runtime-and-ops.md)）：`spb_models` 契约 + `MemoryApi` + 两端独立页（筛选/分桶/编辑/归档/恢复），对齐 webapp；不做手动新建
- [x] 记忆页「加载更多」（[#121](https://<gitea-host>/dever/super_partyb-flutter/issues/121)）：前置 super_partyb#191 已把过滤下推 SQL（`23b61b69`，`ORDER BY` 补稳定 tiebreak），客户端每页 100、底部哨兵 + 「加载更多」双触发，`items.length == limit` 作「还有下一页」；归档/恢复时回退 offset 并按 id 去重（判据与坑见 [§6.116](design-decisions/runtime-and-ops.md)）
- [x] 工程卫生批量（issue #47：`.gitattributes` / Dependabot / action pin / 三项严格模式 / release notes 由 `git log` 生成 / `tools/` 清单守卫，见 [§6.26](design-decisions/testing.md)）
- [x] 移动端：BFF `/chat/miniapp/*` 接入
- [ ] 移动端 OIDC 登录闭环（IdP 侧已于 2026-11-06 注册 `partyb://oidc/callback`，剩真机回跳验证，见 `docs/mobile-oidc-deeplink.md` §3）
- [x] 微信 OpenSDK 唤起小程序（方案 B）：`spb_platform` 契约 + fluwx 桥接 + 登录页接入，服务端零改动（待开放平台 appid 与真机，见 issue #92）
- [x] App 内「微信一键登录」：小程序会话 → 标准 OIDC 授权码（客户端编排 + 服务端兑换端点 + URL Scheme 生成均已上线，剩真机验证，见 `docs/wechat-one-click-login.md`、id-provider#10、flutter#80）
- [x] 移动端 claimed HTTPS 回调（Android App Links）：`autoVerify` 过滤器（双栈两域名）+ `OidcCallbackUri.matches` 双形态 + manifest/plist 漂移守卫测试。**2026-11 默认已切到 claimed HTTPS**（`OidcCallbackUri.preferredRedirectUri`：issuer 为 https 时用 `<issuer>/app/callback`，否则退回 scheme；两个环境的 `redirectUris` 均已注册，网关 `assetlinks.json` 已补 dever 域名），剩真机验证 `pm get-app-links` 为 verified（见 `docs/mobile-oidc-deeplink.md` §2.3、`design-decisions/auth.md` §6.91）
- [x] CI 流水线（`.github/workflows/ci.yml`：quality / build-linux / build-android / build-windows）
- [x] 发布流水线（`.github/workflows/release.yml`：tag 触发四端出包 → GitHub Release）
- [x] Windows 出包（GitHub Actions `windows-2022`，见 `docs/windows-release.md`）
- [x] macOS 出包（GitHub Actions `macos-14`，ad-hoc 签名 + 通用二进制，**仅 tag 触发**）
- [x] 两端 App 装配文件按功能拆分：路由表留在 `router.dart`，页面宿主移至 `pages/`，provider 定义移至 `providers/` 并保留原 export 入口（[目录说明](development.md#app-装配代码入口)）；接线守卫覆盖拆分后的宿主。静态分析、全部仓库守卫及两端全部测试通过；聊天宿主与快速输入状态机的职责拆分待后续处理
- [x] 快速输入草稿改写职责提取（[§11.28.1](design-decisions/hands-free-quick-chat.md#11281-草稿改写请求独立管理)）：`VoiceDraftEditController` 管理请求、取消和 busy 所有权，`VoiceDraftEditPanel` 独立展示；快速输入完整回归、相关 domain 与两端宿主接线测试通过。采集、回复播放、附件及提交协调仍待继续拆分
- [x] 回复播放轮次与监听恢复提取（[§11.28.2](design-decisions/hands-free-quick-chat.md#11282-回复轮次与恢复监听独立管理)）：`ReplyPlaybackController` 持有轮次、监听意愿、租约和异步收尾锁，旧回调不能阻塞或释放新轮次收尾；快速输入、助手页、媒体预览与两端接线回归通过，真实设备验收待完成
- [x] 当前回复会话完整迁出页面（[§11.28.3](design-decisions/hands-free-quick-chat.md#11283-当前回复会话完整迁出页面)）：`CurrentReplySession` 接管等待任务、正文/音频、看门狗、取消代次和播报标记，页面只处理展示衔接与资格；快速输入、助手页、媒体预览及两端接线回归通过，真实设备验收待完成
- [x] 快速输入窗与助手页共用 `CaptureAttachments` 和 `CaptureAttachmentList`。导入期间阻止发送，清空草稿后忽略旧批次的文件读取结果。
- [x] `CaptureSubmission` 接管快速输入的请求认领、附件准备、上传进度和入队前复核。重试受理未知的请求时保留后来编辑的草稿。缺少来源的附件计入失败项，自动提交可单独补传。
- [x] `VoiceDecisionFlow` 管理语音决策、重说和重录目标。跳过重录后下一句按正常听写处理，保留原稿。回归覆盖取消后的迟到响应、独立发送授权和助手页跳过操作。
- [x] 快速输入提取连续采集会话，停止时撤销仍在初始化或释放旧流的开麦请求，隔离旧启动回调与新会话。
- [x] 快速输入在语音决策期间更换附件或跨帧切换账号后，旧确认失效，保留草稿供重新确认。
- [x] `ChatMessageEchoes` 管理本地回显、群忙排队与续跑合并，切组或销毁时取消计时器。离线队列立即重试成功只写一次回显。
- [x] `TurnStaleWatch` 管理轮次超时与运行时参数。实时活动只续期对应轮次，本地回显和历史翻页保留已有期限。
- [x] `TimelineHistory` 管理首屏、离线回落、向前翻页和重连补页，共用聚焦代次与历史边界。切组时取消旧的重试任务。
- [x] 对话流由 `ChatStreamConnection` 管理 SSE 订阅与首次建连。回填期间列表页复用连接请求，切组或销毁后丢弃旧缓存和建连回调。
- [x] 对话页独立展示组件与时间线视口提取（[§6.126](design-decisions/chat.md#6126-对话页展示组件与时间线视口提取2026-12)）：用量/TTS/离线/锚点/菜单/连接/提示组件迁至 `conversation_widgets.dart`，滚动、锚点补页、上翻分页、轮次导航、行定位与展示行缓存归 `ConversationTimelineController`；对话页 18 个测试文件、静态分析与仓库守卫通过
- [x] 设置页拆分即时保存与同步草稿。`InstantSettingsCards` 管理主题和生物识别，`SyncSettingsEditor` 按提交快照判断未保存改动，并丢弃旧目录的迟到统计。`SyncSettingsSection` 保留同步操作、清理确认与跨标签状态。设置页、同步区块和两端路由回归通过。
- [x] 对话列表的分页、离线缓存、SSE 增量和轮次对账由 `GroupListController` 统一管理。`GroupListTile` 承载单行展示与操作菜单，页面保留筛选、布局和导航。列表竞态、管理操作、可访问性及两端路由回归通过。
- [x] 两端聊天宿主通过 `ChatHostSession` 管理聚焦、订阅、初始快照、交付物与待确认变更。桌面端订阅 Gate 决策，移动端按需刷新独立弹层。两端保留各自的 provider 装配和路由。
- [x] `ChatStreamController` 将用量基线、重连对账与增量交给 `GroupUsageTracker`，将裁剪统计、整段替换记录与诊断采样交给 `TimelineDiagnosticsTracker`。回归覆盖快速切回原对话与切组后统计归零。
- [x] `ChatApi` 保留原有实例方法与导入入口。分组、消息、快速输入和交付物上传按端点族拆分，复用 `ChatHttp` 的状态码校验、异常映射和文件传输。`spb_api` 全包回归通过。
- [x] 测试文件拆分（issue #48）：11 个 >1000 行 → 34 个，全部 < 1500 行（见 [§6.27](design-decisions/testing.md)）
- [x] 源码文件长度门禁：`tools/check_lib_file_size.sh`（+ selftest，接入 CI）——`lib/` 单文件 ≤ 1500 行，`*.g.dart` 生成物除外，13 个存量文件登记棘轮不得增长；拆完即从清单删除（过期条目会报错）
- [x] `EventReducer` 按事件族拆分：`event_reducer.dart` 1825 → 481 行 + 4 个同库 part（累加器 / 消息与终态 / 工具调用 / 卡片与合并助手），`reduce` 单函数 949 行 → 单趟分发；`event_types_consistency_test` 改为读整个库（根 + `part`）
- [x] 工作概览页拆分：`work_overview_page.dart` 1948 → 1041 行，详情页与卡片组件迁到同库 part；助手页弹层/提示组件迁到 `assistant_sheets.dart`（`assistant_page.dart` 3160 → 2284 行）
- [x] `ChatStreamController` 拆分：`dispatch_progress_reporter.dart` 接管 `dispatch_stage` 的在飞 rid 门 / 累积器 / 异常限流 / 进度流；同库 part `chat_stream_buffer_ops.dart` 接管增量尾部合并与按整轮裁剪（1797 → 1459 行）
- [x] 助手视图拆分：`assistant_view.dart` 1596 → 1211 行，波形 / 播报按钮 / 等待卡 / 预览纯文本助手迁到同库 part `assistant_view_widgets.dart`
- [x] 对话页三处拆分：`conversation_page.dart` 2984 → 2242 行（参数表与展示小组件迁到同库 part）；`apps/spb_mobile/lib/pages/chat/chat_host_page.dart` 1622 → 1494 行（底部弹层迁到同库 part，移出棘轮）
- [x] 桌面适配器与桌面对话页拆分：`apps/spb_desktop/lib/bootstrap.dart` 1621 → 1490 行（窗口几何恢复/落盘 → `shell/window_geometry_keeper.dart`，键名映射 → `shell/hotkey_key_names.dart`）；`apps/spb_desktop/lib/pages/chat/chat_host_page.dart` 2078 → 1830 行（三栏布局 / 会话切换 / 可收起侧栏迁到同库 part）
- [x] 会话列表页与头像绘制拆分：`group_list_page.dart` 1612 → 1143 行（页面声明 + 分组条目 + 离线提示条迁到同库 part）；`assistant_avatar_painter.dart` 1735 → 1480 行（规格表与纯绘制助手迁到同库 part）
- [x] 文件长度拆分收尾（13 → 5）：可整块搬的存量文件已全部处理完。剩下 5 个（`quick_capture_pages.dart` 4396 / `voice_activation.dart` 2462 / `assistant_page.dart` 2284 / `conversation_page.dart` 2242 / 桌面 `chat_host_page.dart` 1830）主体都是单个巨型 State/Controller 类，**作为接受的历史债务留在棘轮里不再排期拆分**；棘轮只保证不再增长，需要改该文件时再先拆相关部分
- [x] SSE 端到端（issue #48）：纯 Dart `dart:io HttpServer`，13 条（见 [§6.27](design-decisions/testing.md)）
- [x] 零调用者端点契约测试（issue #49）：31 条真实 `HttpServer`，并修掉 `groupConfirmations` 缺 `/api` 的真实缺陷（见 [§6.28](design-decisions/chat.md)）
- [x] 双栈端点运行中降级/升级（issue #50）：连续 3 次连接层失败降级、冷却 5 分钟后重探升级（见 §5.1.1）
- [x] 助手页在 ASR 等待期间显示耗时，支持取消本句、保留草稿并立即重说。暂停听写会取消在途请求并关麦（[§11.24.2](design-decisions/hands-free-quick-chat.md#11242-等待-asr-时可以取消本句)）。真实弱网和设备操作待验收
- [x] 免手页改为助手页（[§11.24](design-decisions/hands-free-quick-chat.md)）：身份顶栏（agent 名取服务端判定的轮次，提交前不猜落点）、采集统一麦克风族图标、回复按 Markdown 渲染、旧轮次进同一条对话流、播报改为五态扬声器图标；`agentNameOf` 两端 router 从 `agentNamesProvider` 注入。真机观感待按 §11.13 手工清单验收
- [x] 列表页入口改为「个人助手」并直达 `/hands-free`（[§11.25](design-decisions/hands-free-quick-chat.md)）：`≡` 菜单/宽屏图标与工作概览按钮文案改名，两端 router 从 `/overlay` 改指助手页；`/overlay` 与 `Alt+Space`、托盘、系统分享仍保留。真机观感与未授权麦克风提示待验收
- [x] 助手页三块割裂 UI 收进对话（[§11.26](design-decisions/hands-free-quick-chat.md)）：草稿改为用户气泡、提示改为带图标的提示条、等待回复改为助手侧的「正在想…」卡片（原底部进度条移除）。真机观感待验收
- [x] 助手页按钮收口（[§11.27](design-decisions/hands-free-quick-chat.md)）：固定条只剩「发送」，采集开关上移顶栏、「暂停/继续」贴草稿、「跳过这句，继续听」跟住门控提示；22 条状态文案不再念按钮名。真机可辨性待验收
- [x] 助手页从快速输入窗拆出（[§11.28](design-decisions/hands-free-quick-chat.md)）：`AssistantPage` 独立成页，`handsFree` 从构造参数降级为状态 getter，共用状态机收进 `_QuickCaptureCore`；附件/填充/贴合高度仍留在 core，留作下一步
- [x] 助手页历史改读 group 的 turn（[§11.29](design-decisions/hands-free-quick-chat.md)）：删掉页面自攒的 6 条回复环，内容源换成 `groupTimeline` + `EventReducer`；入口改叫「更早的对话（N）」，历史轮无语音待补
- [x] 全程监听第一步（[§11.30](design-decisions/hands-free-quick-chat.md)）：回复轮次不关麦，只跑离线口令（跳过/停止/算了），删掉「播完不再听」与半双工续听状态；回前台自动恢复监听见 §11.49，第 3 步的开关语义与状态文案仍待做，真机 TTS 误触发待验
- [x] 助手页从后台回前台自动恢复监听（[§11.49](design-decisions/hands-free-quick-chat.md#1149-助手页从后台回前台自动恢复监听)）：助手页在用户未主动暂停/结束听写时回前台重新开麦，覆盖/关闭返回与暂停/结束后的返回仍不擅自开麦；features 与移动端接线测试通过，真机前后台与锁屏验收待做
- [x] 助手页本地可见语音动作 Phase 1（[§11.35](design-decisions/hands-free-quick-chat.md#1135-助手页本地可见语音动作)）：`spb_domain/voice_action.dart` 闭集动作/实体快照与保守解析、多候选待澄清；助手页接入音频跳段、历史回看、附件移除、撤销改写/追加、暂停监听等，本地执行不请求决策，并用「本地识别/远端识别」提示动作与目标。Go API 与群组 agent 未改；真机语音与复杂指代（Phase 2）待验收
- [x] 页面可见语音动作 Phase 2a（[§11.36](design-decisions/hands-free-quick-chat.md#1136-页面可见语音动作-phase-2a服务端从快照选动作)）：决策请求可选 `ui` 快照，服务端带快照走 LLM `ui_action` 并做动作/实体校验；客户端稳定实体 id、按新鲜快照复核后复用本地执行。Go API 契约扩展已完成，P2b 候选澄清/确认与真机复杂指代验收待做
- [x] 页面可见语音动作 Phase 2b（[§11.37](design-decisions/hands-free-quick-chat.md#1137-页面可见语音动作-phase-2b多候选澄清与危险动作确认)）：服务端 `ui_clarification` 候选校验与返回、客户端新鲜快照待选、远端附件移除二次确认（本地显式口令不变）。Go API 与 Flutter 客户端闭环已完成；真机复杂指代验收待做
- [x] 页面可见语音动作 Phase 2c（[§11.38](design-decisions/hands-free-quick-chat.md#1138-页面可见语音动作灰度与指标)）：Go 服务端新增 `/api/metrics` 页面动作/澄清/拒绝有界计数器并明确「先 Go 后 Flutter」灰度顺序；本地与无头验证通过，真机复杂指代验收待做
- [ ] iOS 出包（需 Apple Developer 账号 $99/年 + 签名证书，无法 ad-hoc 凑合）

### UI/UX 精致化（2026-12）

- [x] T1–T8：主题与卡片边界、暗色 golden、组件主题、共享 hover/焦点反馈、列表骨架屏、settings 共享组件迁移及 features 图标层级已分别提交；详细判据。
- [x] T9：列表入场与语音状态切换已接入 `SpbDuration` / `SpbMotion` 并补 reduceMotion 断言；与全仓回归修复一并提交于 `0553bc70`（`spb_features` 全量 2200 项通过）。
- [x] T10：新增 `SpbSpinner`（减少动效 → 静态图标，不调度帧）与 `SpbSkeletonList`（有界/无界高度两种布局）；24 处页面级首屏转圈改骨架占位、56 处转圈换 `SpbSpinner`（仅剩 `turn_status` / `dispatch_progress` 两处自带状态图标的分支未动）；详细判据。
- [x] T11：新增 `SpbStatusColors`（success/warning/info 明暗两套，对比度钉住）与 `SpbStatusPill` / `SpbCountBadge`（6 处手写胶囊收敛）、`SpbIconSize`（32 处图标字面量令牌化）+ `check_icon_size.sh` 守卫；消掉 `HintKind.warn` 在两处不同色的矛盾。
- [x] P0 组件主题补全：BottomSheet / Switch / Checkbox / Radio / Slider / SegmentedButton / Menu（MenuAnchor + PopupMenuButton）/ ExpansionTile / 桌面短促淡入页面切换 + 交互叠色与桌面 InkRipple，页面零改动；判据与 golden 审阅。
- [x] P1 字体完善：`SpbType.numeric` 等宽数字（计时/进度/播放位置/阈值/未读数）、`SpbType.label` / `SpbType.rowTitle` 令牌与 55 处迁移、CJK 行盒 `leadingDistribution: even`；判据与 golden 审阅已完成；**Windows 上 w500 字重是否可用待真机核对**。
- [x] P2 清扫与守卫：动画时长改 `SpbDuration`（4 处）+ 功能性等待就地豁免（6 处）；新增 `check_duration_literals.sh` 与 `check_icon_tooltip.sh` 两条守卫及自测并登记 `tools/README.md`。
- [x] P3（第一处）通知中心页三态与排版收口：`EmptyState` / `ErrorBanner` / `SpbType.numeric` 未读数 / `listMeta` 时间戳 + 320dp×2 倍字号用例。
- [x] P3（其余）超宽屏阅读宽度 `SpbContentFrame`（仅 ≥1400dp 生效，840dp 居中，落地 9 个页面）+ 登录 / 锁屏 / 扫码 / 搜索 / 记忆 / 孪生 / 习惯执行记录补 320dp×2 倍字号用例（`lock_page` 顺带改可滚）。
- [x] 相对时间文案收口：5 份 `_relativeTime` 私有实现合并到 `spb_core` 的 `relativeTimeLabel`（阈值统一 30 天、数字与单位统一带空格、兜底按 `date` / `age` 分流、未来时间按日期）。