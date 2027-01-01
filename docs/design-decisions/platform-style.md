# 平台样式层（platform style layer）

原生感是**平台相对**的：同一套内容在 macOS 是侧栏 + 工具栏 + 全局菜单栏，在
Windows 是左栏 + 窗口菜单 + Mica，在 GNOME 是 HeaderBar + 侧栏，在移动端是
（手势开启的）侧边抽屉 + 平台转场。本文件记录「哪些共享、哪些按平台分叉」，
以及承载它的那一层接口。

> 参照的是各平台的原生规范（Apple HIG / Windows Fluent / GNOME HIG /
> Material 3 Adaptive），**不是** webapp，也不把 macOS 当唯一标准。

## 共享 vs 分叉

| 维度 | 共享 | 分叉 |
|---|---|---|
| 视觉 | 品牌色板（`webapp_palette.dart`）、间距/圆角/字号令牌、表面层级 | 系统强调色（只喂焦点/选区）、窗口材质、窗口控制按钮侧 |
| 内容 | 信息架构、页面结构、空态/错误态、卡片与列表项 | — |
| 外壳 | — | 导航形态（侧栏/窄轨/抽屉）、顶部栏、应用菜单、页面转场 |
| 交互 | 点击/悬停/焦点反馈、`SpbVerticalListFocus` 键盘导航 | 光标（原生列表行不改手型）、右键/长按菜单、主修饰键（Cmd/Ctrl）、滚动（桌面鼠标拖拽 + 常驻滚动条） |

**有意不做**：

- **不引入 `macos_ui` / `fluent_ui`**：它们各自维护一整套主题与组件，会与
  `spb_design` 的品牌令牌形成两套真源。改为「平台样式层 + 少量壳层适配」，
  复用已有的 `SpbTheme.lightFor(TargetPlatform)` 可测注入。
- **不把品牌主色平台化**：品牌色仍是身份；系统强调色只影响焦点/选区。
  读不到系统色时与改动前逐像素一致（golden 稳定）。
- **不把 macOS 的设计当通用标准**：侧栏/工具栏/玻璃是 macOS 的答案，不是
  所有平台的答案；各平台取自己那一列。
- **不替换既有 `SpbBreakpoints`（720/1000/1400）**：73 处内容断点继续用它；
  壳层选导航形态用新增的 Material 3 窗口尺寸类。

## 决策记录

| 问题 | 结论 | 依据 |
|---|---|---|
| 移动端要不要底部标签栏 | **不要**；导航统一是**抽屉式侧边栏**，由屏幕边缘手势开启 | 存在个人助理等多个入口，底部标签栏放不下且与对话流抢空间 |
| 视觉 token 是否平台化 | **只读系统强调色**（`SpbSystemAppearance`），品牌主色与表面色仍来自 `spb_design` | 尊重用户系统偏好，同时不丢品牌识别、不破坏 golden |
| 列表-详情三栏布局 | **自建 `SpbListDetailLayout`**，不引 `material_layout` | 避免为一个布局引包；选中态跨 resize 保留、窄屏 push 都要自己控制 |

## 落点

| 层 | 新增/改动 |
|---|---|
| `spb_design` | `SpbPlatformId`、`SpbWindowSizeClass`、`SpbWindowHeightClass`、`SpbPlatformStyle`（`ThemeExtension`，平台矩阵 + `systemAccent` + `chromeSurface`，附 `chromeBackground` / `chromeLabel`）、`SpbTheme.light/dark(systemAccent:, chromeSurface:)`、Windows 用 Fluent 转场（Linux 保持短促淡入）、顶栏几何按平台（`toolbarHeight` 52/48/46、`centerTitle`、桌面 `scrolledUnderElevation: 0`） |
| `spb_ui` | `SpbScrollBehavior`（桌面鼠标拖拽 + 常驻可拖滚动条）、`showSpbContextMenu` + `SpbContextMenuItem`、`SpbPressable.cursor`（默认箭头）、`SpbAppShell` / `SpbSidebar` / `SpbSidebarDestination`（桌面壳）、`SpbRefreshIndicator`（桌面端原样返回 child）、`SpbListDetailLayout`（列表 + 详情两栏，宽并排 / 窄单栏，列表宽度可拖）、`SpbResizeHandle`（分隔线拖拽手柄）、`SpbMobileShell` + `SpbDrawerButton` + `SpbDrawerScope`（移动壳：左缘手势抽屉，复用 `SpbSidebar` 的目的地表）、`showSpbConfirmDialog`（确认弹窗：iOS/macOS 走 Cupertino，其余走 Material） |
| `spb_platform` | `SpbSystemAppearance`（通道 `com.atjog.spb/system_appearance`：`accentColor` + `chromeBackgrounds`（亮/暗两套）→ `SpbSystemChrome`；Linux 强调色走 `gsettings org.gnome.desktop.interface accent-color`，外壳色不提供） |
| 原生 | Windows `flutter_window.cpp`（注册表 `DWM\AccentColor` ABGR→ARGB；外壳色给 Mica 基色 `#F3F3F3`/`#202020`）、macOS `NSColor.controlAccentColor` + `windowBackgroundColor`（按 `.aqua`/`.darkAqua` 解析）、Android `system_accent1_500` + `system_neutral1_50`/`_900`（API 31+）、iOS `UIColor.tintColor` + `secondarySystemBackgroundColor`（按 trait 解析） |
| apps | `MaterialApp.scrollBehavior: const SpbScrollBehavior()`、主题注入 `SpbSystemAppearance.accentColor` 与 `chromeSurfaceFor(brightness)`、启动时与端点探测并发 `probe()`；桌面端另有：`ShellRoute` 壳（`DesktopShell`）、macOS 全局菜单栏（`buildDesktopMenus` + `PlatformMenuBar`）、主窗口几何恢复（`MainWindowGeometryStore` + `restoreMainWindowGeometry`） |

`SpbPlatformStyle` 只回答「这个平台**偏好**什么」，不含分支逻辑也不持有
Widget；壳层读 `navAffordance` / `topBarStyle` / `menuStyle`，滚动与光标读
`scrollbarsAlwaysVisible` / `pointerCursorOnRows`，菜单与快捷键读
`contextMenuOnSecondaryTap` / `shortcutModifier`。

## 平台矩阵

| | macOS | Windows | Linux | Android | iOS |
|---|---|---|---|---|---|
| 导航（宽窗） | sidebar | sidebar | sidebar | drawer | drawer |
| 顶部栏 | toolbar | toolbar | headerBar | appBar | largeTitle |
| 应用菜单 | globalMenuBar | windowMenu | headerBarMenu | overflow | overflow |
| 窗口控制 | left | right | right | none | none |
| 材质 | glass | mica | adwaita | dynamicColor | glass |
| 外壳表面色（P5） | `windowBackgroundColor` | Mica 基色（常量） | 不提供（回退品牌） | `system_neutral1_50/900` | `secondarySystemBackgroundColor` |
| 页面转场 | cupertino | fluent | gnome | predictiveBack | cupertino |
| 滚动条常驻 | 是 | 是 | 是 | 否 | 否 |
| 右键菜单 | 是 | 是 | 是 | 否（长按） | 否（长按） |
| 主修饰键 | Cmd | Ctrl | Ctrl | Ctrl | Cmd |

`pointerCursorOnRows` 全平台 false（原生列表行不改手型光标）。

## 分期与现状

| 阶段 | 内容 | 状态 |
|---|---|---|
| P1 | 平台样式层（`SpbPlatformStyle` / 窗口尺寸类）、滚动行为、上下文菜单、光标、系统强调色（Dart + 四端原生 + Linux gsettings） | 已完成 |
| P2 | 桌面壳（`SpbAppShell` + `SpbSidebar` + `ShellRoute`）、macOS 全局菜单栏、窗口几何恢复、桌面去掉下拉刷新 | 已完成（`SpbTopBar` 与 Win/Linux 可见菜单栏**有意不做**，见下） |
| P3 | 对话三栏用自建 `SpbListDetailLayout` + `SpbResizeHandle`；会话列表宽度可拖并落盘；顶栏几何按平台（主题级，不新造组件） | 已完成 |
| P4 | 移动壳（左缘手势抽屉 `SpbMobileShell`）+ `.adaptive` 开关与确认弹窗（`showSpbConfirmDialog`） | 已完成 |
| P5 | 表面/中性色平台化评审：外壳表面色跟随系统（`chromeSurface`），内容表面保持品牌 | 已完成（完整动态色板与真 Mica 合成**有意不做**，见下） |

## 桌面壳（P2）的取舍

- **侧栏是壳层，不是页面**：`ShellRoute` 把侧栏摆在路由页面外层，页面切换时
  常驻；登录 / 悬浮输入（`/overlay`）/ 快捷键速查（`/shortcuts`）不放进该
  ShellRoute，因此天然没有侧栏。个人助手（`/hands-free`）在壳内（侧栏有
  「个人助手」目的地）；它同时是免手悬浮窗的页面，420×640 的悬浮形态（窄于
  主窗最小宽 860）由 `DesktopShell` 隐藏侧栏，主窗内则常驻。
  **不能**塞进 `MaterialApp.builder`：那里在 Navigator 外层，没有 `Overlay`
  祖先，窄轨的 `Tooltip` 会直接抛异常。
- **目的地表与移动抽屉同一份真源**（`spb_features` 的
  `spbTopLevelDestinations`）：id / 文案 / 图标 / 路由 / 分组只写一次，两端
  不会出现「工作台 vs 小程序」或一端缺工作概览。桌面侧栏同样按组分层（会话 /
  工作 / 助手 / 其他），待确认一项带计数角标（与列表 AppBar 同口径）。选中判定
  入参是完整 `Uri`（`/?view=work` 高亮工作概览，而不是对话）；搜索**不在**侧栏
  目的地表里——它是列表 / 工作概览 AppBar 的常驻动作。数字快捷键按目的地 id
  显式映射（`desktopNavShortcutKeys`），重排/新增目的地不改既有键位。
- **窄窗折叠成图标窄轨**（`SpbSidebar.collapsedWidth = 64`）而不是抽屉：桌面
  没有「从边缘滑出」的手势预期，改抽屉要给 20 个页面的 AppBar 加汉堡按钮。
  移动端的手势抽屉是另一套壳（P4）。
- **内容区的 `MediaQuery.size` 扣掉侧栏**：页面按窗口宽判分档，侧栏占掉的宽度
  不属于页面可用宽度（不扣会让页面在窄内容区里按宽屏排版）。
- **会话切换列的阈值从 1000 降到 800（内容宽）**：加侧栏后默认主窗口 1180
  的内容宽是 955，沿用 1000 会把切换列默认隐藏，比加侧栏之前更差。
- **菜单栏只做 macOS**：macOS 应用必须有系统菜单栏，`PlatformMenuBar` 会
  整体替换主菜单，故「编辑」菜单用 `onSelectedIntent` 重挂标准文本意图
  （撤销/重做/剪切/拷贝/粘贴/全选），否则 Cmd+C/V 会随 nib 菜单一起消失。
  Windows / Linux 有意不做可见菜单栏（那是 web 观感），入口是侧栏 + 快捷键
  （`Ctrl+1..9,0` 按 id 显式映射到目的地，`F1` 快捷键速查）。
  ⚠️ macOS 菜单栏**未在真机验证**：首次 macOS 打包后需确认输入框里
  Cmd+C/V/X/Z/A 与中文输入法正常；若回归，最小回退是删掉 `desktop_menus.dart`
  并移除 `PlatformMenuBar`（保留 nib 原生菜单）。
- **不新造 `SpbTopBar` 组件，顶栏改在主题层分叉**（P3）：各页 AppBar 仍承载
  页面动作，改的是 `appBarTheme`——桌面工具栏比 M3 的 56 矮（macOS 52 /
  Windows 48 / GNOME 46）、macOS 与 GNOME 标题居中（Windows Fluent 左对齐）、
  桌面关掉 `scrolledUnderElevation`（滚动染色是 M3 语言，在桌面像一条突然出现
  的分隔带）。移动端保持 M3 默认。这样 20 个页面的 AppBar 一处不改就换了语法，
  也不会造出一个只被两页用到的组件。
- **窗口几何恢复**：尺寸夹进 `[WindowSpec.min, 最大工作区]`；位置只有在**标题栏**
  与某个显示器工作区有足够重叠（≥120×20）时才恢复并夹回该工作区，否则丢弃并
  居中——拔掉副屏后窗口不能开在屏幕外。悬浮输入模式下的尺寸/位置不记录（那是
  「悬浮形态」而不是用户摆好的主窗口）。
- **桌面端不做下拉刷新**：`SpbRefreshIndicator` 在桌面端原样返回 child；刷新
  入口是 AppBar 的显式刷新按钮（`group-list-refresh`）。

## 对话三栏（P3）的取舍

- **两栏交给 `SpbListDetailLayout`**：宽窗（内容宽 ≥ 800）列表与时间线并排，
  窄窗只留一栏（有选中项 → 详情，否则列表）。断点取 800 而不是
  `SpbBreakpoints.medium`（1000），理由与 P2 的会话切换列一致：桌面壳侧栏
  常驻后默认窗口 1180 的内容宽只有 955。
- **窄窗不保留列表挂载**（不用 `Offstage`）：保留能省下「返回列表」的滚动
  位置，代价是一进详情就为列表取数（issue #16 的同一类浪费）。选中项由路由
  持有（当前 `groupId`），不是布局内部状态，故来回拖窗口跨断点时选中态不会
  重置——`spb_list_detail_layout_test.dart` 钉住这条。
- **拖拽期间的宽度由布局自己累积**：指针事件比帧快，若每次都用
  `widget.listWidth + dx` 算，调用方还没重建的那几帧位移会被吞掉（实测拖 40
  只走了 20）。按下时记起点、内部累积、松手交回 `listWidth`。
- **会话列表宽度可拖并落盘**（默认 200，夹 180–360，prefs `chat.switcherWidth`），
  与右侧详情侧栏（默认 320，夹 240–480）是两块独立面板：一个切对话，一个看
  交付物 / 待办 / 诊断。两处共用 `SpbResizeHandle`（只报告原始 `dx`，谁变宽
  由调用方定）。
- **窄窗换对话走「列表页 → 推入详情页」**：桌面壳的侧栏有「对话」目的地，
  窄窗里它是唯一的列表入口；不在详情页里再塞一列。

## 移动壳（P4）的取舍

- **抽屉，不是底部标签栏**：顶层入口有十个（对话 / 待确认 / 我的轮次 / 工作概览 /
  工作台 / 习惯 / 记忆 / 用户孪生 / 个人助手 / 设置），按会话 / 工作 / 助手 /
  其他四组分层，标签栏放不下，而首页是一条长对话流，底部标签会长期占掉拇指区。
  原生做法是抽屉。搜索**不在**抽屉里：它是列表 / 工作概览 AppBar 的常驻动作
  （同屏两个「搜索」是重复）；待确认一项带计数角标。
- **抽屉内容复用 `SpbSidebar`，目的地表与桌面侧栏同一份真源**：两端共用
  `spb_features` 的 `spbTopLevelDestinations`（id / 文案 / 图标 / 路由 / 分组
  只写一次），差别只在壳的语法（桌面常驻一列、移动从边缘滑出）与移动端整屏页
  的 `push` 语义。工作概览（原在列表 AppBar 的 leading，让位给汉堡）与个人助手
  （原在 `≡` 溢出菜单）两端都在表里。
- **抽屉底部「扫一扫」是动作不是目的地**：移动端有相机能力（`QrScanner`）时
  在 `SpbMobileShell.footer` 放一行「扫一扫」；不进 `spbTopLevelDestinations`
  （不参与选中高亮与键盘顺序），点按先收抽屉再开相机，扫到登录码 `push` 确认页
  并回到原页。桌面无相机实现且无抽屉，不渲染；设置页入口保留。
- **抽屉替换 `≡` 溢出菜单**：移动端列表页不再传 works / habits / memories /
  twin / assistant / settings 这些回调，AppBar 只剩「待确认 / 搜索」+ FAB 新建，
  leading 给汉堡；`check_wiring_parity.sh` 的单端豁免已按此登记。
- **壳挂在 `ShellRoute` 上，不用 `Scaffold.drawer`**：抽屉要长在每个页面的
  Scaffold 上，而那些 Scaffold 都在 `spb_features`（与桌面共用）；套一层
  Scaffold 后内层 AppBar 的 `Scaffold.of` 仍拿不到外层抽屉。自建壳只加一个
  `SpbDrawerButton`（列表页与工作概览首页的 leading，助手页在
  `AssistantHeader` 里），推入页保持返回键——原生语义就是「根页汉堡、
  子页返回」。
- **手势用 `Listener` 而不是 `GestureDetector`**：左缘 20dp 的命中条若用
  GestureDetector 盖在内容上，会把这一条里的**点按**一起吞掉（Stack 命中即止）
  ——AppBar 返回键正好在左缘。Listener 不参与竞技场、不拦命中，只有「从边缘
  开始的水平位移」才开抽屉；同一套逻辑也处理从抽屉面板向左拖关闭。
- **左缘归谁：系统返回手势优先**。左缘手势不是随时都能开抽屉的——两处会抢
  这条边，抢输的表现是用户以为「滑一下开菜单」，实际发生的是**返回 / 退出**
  （实测缺陷：推入页上滑一次同时开抽屉又退一页；Android 手势导航下根页滑一
  次直接退出应用）。故两个闸门：
  - `MediaQuery.systemGestureInsets.left > 0`（Android 手势导航）：那条边上的
    触摸**根本到不了 Flutter**（系统当成返回）。不认这条手势，入口是汉堡按钮
    （Material 的做法：`NavigationDrawer` 由导航图标打开）；三键导航
    （insets 为 0）下边缘仍是我们的，手势照常可用。
  - 壳内导航栈能返回时（`/search`、`/chat/:id` 等推入页）：左缘是 iOS 的
    Cupertino 交互式返回，滑出来本就该是「回上一页」。栈深由
    `SpbShellStackObserver`（挂在 `ShellRoute(observers: …)` 上）观测——壳在
    内层 Navigator **之外**，`ModalRoute.of(context)` 问不到那个栈。
  - 该值以**取值函数**传入（`childCanPop: () => stack.canPop`）而不是 bool：
    栈深在内层 Navigator 构建时才更新，壳的 build 早于它，传 bool 会永远慢
    一拍（刚推入的那一页仍被当成根页）。
- **关闭时卸载抽屉子树**：抽屉里只有导航项（无状态、无请求），卸载后读屏与
  `find.text` 不会看见一个不可见的入口，也不用为它维护滚动位置。
- **沉浸页不在壳内**：登录 / 锁屏 / 扫码确认 / 无归属输入窗（`/overlay`）
  留在 ShellRoute 之外（整屏一次性页面）。个人助手（`/hands-free`）是抽屉
  目的地，在壳内，进入即自动开麦；抽屉里用 `push`，返回回到进入前那一页。
- **开关一律 `SwitchListTile.adaptive`**：iOS/macOS 上是系统外观（该版本 Flutter
  自绘 Cupertino 外观，widget 树里没有 `CupertinoSwitch`，故用源码扫描守卫
  `adaptive_controls_test.dart` 钉住）。
- **确认弹窗分叉到 `showSpbConfirmDialog`**：`AlertDialog.adaptive` 只换外壳，
  按钮仍是 Material 的——排布与语气才是用户一眼认出「这不是 iOS」的地方，故
  连动作一起分叉（`CupertinoDialogAction`，破坏性动作标红）。含输入框 / 列表的
  复杂对话框**不**走它（Cupertino 弹窗的窄栏放不下输入控件），仍留 Material 弹层。

## 表面/中性色（P5）的取舍

**结论：外壳跟系统，内容跟品牌。**

- **接受：外壳表面色（`chromeSurface`）**。侧栏（桌面）与抽屉（移动，同一个
  `SpbSidebar`）读平台自己的窗口/外壳底色：macOS `windowBackgroundColor`、
  iOS `secondarySystemBackgroundColor`、Android 12+ `system_neutral1_50/900`
  （Material You 由壁纸派生的中性色）、Windows 的 Mica 基色（`#F3F3F3` /
  `#202020`）。这是原生 app 最容易被一眼认出的「系统感」位置，而改动面只有
  一个组件——内容区表面一个都不动。
- **拒绝：内容表面跟随动态色（完整 Material You 调色板）**。三条理由：
  ① 色板是 webapp 真源（`webapp_palette.dart` 由脚本生成，`webapp_palette_test`
  守漂移），换成壁纸派生的中性色阶等于多端截图不一致；
  ② `surface_contrast_test` 守的 `surface` / `surfaceContainerLow` tonal 差
  只有 1.05–1.08，动态色阶不保证落在这条线上，且要重新校验所有文字对；
  ③ 品牌识别靠的正是这套中性偏青的底，全盘动态色会把它冲掉（与 P1「只读
  系统强调色、不覆盖品牌主色」同源）。
- **拒绝：真 Mica 合成（Windows）**。真 Mica 要窗口开透明客户区 +
  `DWMWA_SYSTEMBACKDROP_TYPE`（`flutter_acrylic` 那一路），本机没有 Windows
  工具链可验证，做错的表现是「整窗变黑」，代价远大于收益。给的基色正是关闭
  透明效果时的 Mica 底色。
- **拒绝：Linux 读外壳色**。GNOME 没有查窗口底色的公开接口（`gsettings` 只给
  主题名，颜色在 GTK 主题 CSS 里），解析 CSS 太脆；Linux 保持品牌表面色。
- **为什么亮/暗两套一起读**：应用设置里可以强制主题亮度，那时系统外观与主题
  不一致；只读「当前那一个」会让深色主题配浅灰侧栏。故通道返回
  `{light, dark}`，Dart 侧按 `Brightness` 取。
- **对比度**：系统外壳色不保证与品牌 `onSurfaceVariant` 达 AA——macOS 浅色
  `#ECECEC` 与 `#547078` 只有 4.49:1。故有外壳色时未选中标签压深 40%
  （→7.27:1），选中行底色改成「强调色 16% 叠在外壳色上」（原生侧栏的选区
  就是强调色染的，品牌 `secondaryContainer` 叠在 `#ECECEC` 上几乎看不见）。
  四端典型取值下的对比度由 `platform_style_test` 逐条钉住 ≥4.5:1。
- **读不到就逐像素不变**：`chromeSurface == null`（Linux、旧版 Android、
  通道失败、测试环境）时 `chromeBackground` 回退 `surfaceContainerLow`、
  `chromeLabel` 回退 `onSurfaceVariant`、选中行回退 `secondaryContainer`——
  与 P5 之前完全一致，golden 不受影响。

## 验收与边界

- 可执行验证：`packages/spb_design/test/platform_style_test.dart`（矩阵、
  尺寸类、扩展注入、强调色只改 `focusColor`）、
  `packages/spb_ui/test/spb_platform_behavior_test.dart`（滚动行为、上下文
  菜单、光标）、`packages/spb_ui/test/spb_shell_test.dart`（壳层、窄轨折叠、
  内容区宽度扣减、下拉刷新的桌面分支）、
  `packages/spb_ui/test/spb_list_detail_layout_test.dart`（宽窄两态、
  未选中占位、跨断点选中态保留、拖拽夹取与落盘回调、手柄光标与悬停）、
  `packages/spb_platform/test/system_appearance_test.dart`（通道解析与失败
  降级）、`apps/spb_desktop/test/desktop_shell_test.dart`（侧栏选中映射、
  菜单表、窗口几何校验与 JSON 容错）、
  `apps/spb_desktop/test/router_work_overview_test.dart`（会话列表宽度拖拽
  夹取与落盘）、`packages/spb_ui/test/spb_mobile_shell_test.dart`（手势开合、
  不吞点按、返回键先关抽屉、关闭不构建、**系统手势区与可返回页不认左缘手势**）、
  `packages/spb_ui/test/spb_dialogs_test.dart`（Material / Cupertino 两态与
  取消语义）、`apps/spb_mobile/test/mobile_shell_test.dart`（目的地映射、
  抽屉导航、沉浸页无壳、**根页左缘开抽屉 / 推入页左缘留给返回手势**——在真实
  router 上验证 `SpbShellStackObserver` 的接线）、
  `packages/spb_features/test/settings/adaptive_controls_test.dart`（开关必须
  adaptive 的源码守卫）、`packages/spb_design/test/platform_style_test.dart`
  的「外壳表面色（chromeSurface）」组（透传、回退、四端典型取值下 ≥4.5:1、
  内容表面色板不变）、`packages/spb_ui/test/spb_shell_test.dart` 的侧栏底色
  两态、`packages/spb_platform/test/system_appearance_test.dart` 的
  `chromeBackgrounds` 解析与降级、`tools/check_platform_style.sh`（通道名/方法名/
  返回键在 Dart 与四端原生之间逐字一致——本机编译不了四端原生，拼写错误只能靠
  这条守卫拦）。
- 原生四端（Windows/macOS/Android/iOS）的强调色与外壳色探测**未在本机编译验证**
  （Linux 开发机没有对应工具链）：通道名与 Dart 侧逐字一致，失败一律降级为
  null 回退品牌主色，不影响启动。真机/CI 打包时需各自确认一次。
- 表面/中性色的平台读取已在 P5 落地（外壳色）；内容表面跟随动态色与真 Mica
  合成**有意不做**，依据见上「表面/中性色（P5）的取舍」。
