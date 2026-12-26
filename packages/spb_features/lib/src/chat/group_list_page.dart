import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

import 'group_management.dart';
import 'group_list_controller.dart';
import 'group_list_tile.dart';
import 'group_turn_labels.dart';
import 'work_overview_page.dart';

/// 新建对话时使用的**默认占位标题**。
///
/// 建对话不需要用户输入标题（见 [GroupListPage.onCreateGroup] 的说明），
/// 故这里给一个固定占位，用户在对话设置里可随时改名。
///
/// 选「新对话」而非服务端的「新对话组」：后者是 `createGroup` 的**服务端**
/// 兜底文案，而这里是我们主动发的值——两端（本页与 webapp）展示的都是用户
/// 主动看到的那个词，保持一致即可。
const String defaultGroupTitle = '新对话';

enum _GroupFilter {
  all('全部'),
  confirmation('待确认'),
  turnFailed('最近一轮失败'),
  failed('任务失败'),
  blocked('任务阻塞');

  const _GroupFilter(this.label);
  final String label;
}

/// 卡片之间（横向与纵向）的间距。
///
/// 用 [SpbSpacing.md]（12）而不是更小的值：卡片之间靠**间距**表达分组，
/// 不靠分隔线——间距太密时多列布局看起来像一张大表而不是一组卡片。
const double _cardGap = SpbSpacing.md;

/// 列表左右留白（卡片不再贴边）。
///
/// 与纵向按 [SpbSpacing.sm] 不同：左右要留出「卡片是浮在页面上」的余量，
/// 贴边会让卡片与窗口边框糊在一起。
const double _pageGutter = SpbSpacing.md;

/// 单张卡片的最小宽度（决定**最多能并几列**）。
///
/// 320 的依据：卡片标题行是「归档徽标 + 标题 + 相对时间」三段并排，
/// 再窄就会重演 §6.62 那类「内容被挤到 0 宽」的失败（`ListTile.trailing`
/// 的先例）；同时 320 ≈ 移动端最小逻辑宽度，即「一列时刚好占满」。
const double _minCardWidth = 320;

/// 并排列数的上限。
///
/// 不设上限时 4K 窗口会排出 12 列、每张卡片只有 300 宽且一眼读不完
/// ——卡片数是「扫读密度」，不是「像素利用率」。4 列在 1920 宽下每张约
/// 460，仍属舒适阅读宽度。
const int _maxColumns = 4;

/// 桌面列表限制阅读宽度，避免标题与操作区分散到超宽窗口两端。
const double _desktopListMaxWidth = 1120;

/// 对话列表页（offset 分页）。
///
/// ## 分页约定：offset 而非游标
///
/// `GET /chat/groups` 用 `?limit=&offset=`（与 timeline 的
/// `before_global_seq` 游标**不同**——两套约定并存是既有事实，见 AGENTS.md §5.7）。
///
/// 用 offset 分页时「加载更多」必须**去重**：offset 分页在列表变动时会产生
/// 重复项（服务端在两次请求之间新增/删除对话会移动窗口）。故 [GroupListController.loadMore] 按
/// [ChatGroup.id] 去重，否则 Flutter 的列表会出现重复 Key 崩溃。
///
/// ## 滚动触发加载
///
/// 不用「加载更多」按钮：桌面端滚到底是自然动作，加按钮反而多一步。
/// 用 [ScrollController] 监听接近底部时预加载（提前一屏），避免用户看到白屏等待。
///
/// ## 布局（§6.84 / §6.89）
///
/// 桌面使用限宽单列，统一标题、摘要和元信息的阅读顺序；移动端保持卡片布局。
/// 两端均用 ListView.builder 懒构建，行高随内容与系统字号增长。
class GroupListPage extends StatefulWidget {
  const GroupListPage({
    super.key,
    required this.api,
    this.isActive = true,
    this.onOpenGroup,
    this.onOpenGroupWithList,
    this.onGroupAction,
    this.onSearch,
    this.onOpenWorks,
    this.onOpenHabits,
    this.onOpenMemories,
    this.onOpenAssistant,
    this.onOpenSettings,
    this.onCreateGroup,
    this.createInFab = false,
    this.pendingConfirmationCount = 0,
    this.pendingConfirmations,
    this.pendingConfirmationsUnavailable = false,
    this.onRefreshConfirmations,
    this.onOpenConfirmations,
    this.groupUpdates,
    this.cache,
    this.userId,
    this.onSaveSnapshot,
    this.onOpenSnapshotSite,
    this.groupFileSummary,
    this.agentNameOf,
    this.pageSize = 30,
    this.showWorkOverview = false,
    this.onOpenWorkOverview,
    this.onOpenConversationList,
    this.onOpenWorkDetail,
    this.onOpenOverviewConfirmations,
    this.overviewGoalUpdates,
    this.turnController,
    this.onOpenTurn,
  });

  final ChatApi api;
  final bool showWorkOverview;
  final VoidCallback? onOpenWorkOverview;
  final VoidCallback? onOpenConversationList;
  final OpenWorkDetail? onOpenWorkDetail;
  final ValueChanged<ChatConfirmation?>? onOpenOverviewConfirmations;
  final Stream<GoalUpdate>? overviewGoalUpdates;
  final ChatStreamController? turnController;
  final void Function(String groupId, String turnId)? onOpenTurn;

  /// 路由可见性由宿主判断；子路由/tab 保留本页时，回来要重新取快照。
  final bool isActive;

  /// group 变更通知流（`group_updated`，Transient）。
  ///
  /// ## 为什么列表页需要它
  ///
  /// 列表原来只在挂载时拉一次、下拉时刷新，于是**别人建的对话不会出现**。
  /// 服务端已把建组/改名/归档/删除都广播成 `group_updated`，但那些入口大多
  /// 不经过本页：chatpipeline 静默建组、habit 建独立组、miniapp 建 work、
  /// 以及另一端（另一台设备）的任意操作。
  ///
  /// 为 null 时不订阅——保持本页在未注入时是**纯拉取列表**（同
  /// [onOpenGroup] 等可选参数的取向），也让页面单测不必造一条假流。
  final Stream<GroupUpdate>? groupUpdates;

  /// 点击某个对话时的回调。
  final void Function(ChatGroup group)? onOpenGroup;
  final void Function(ChatGroup group, List<ChatGroup> loaded)?
  onOpenGroupWithList;

  /// 新建对话：入参是标题，返回值是服务端创建的**权威** [ChatGroup]。
  ///
  /// ## 入口载体由 [createInFab] 决定
  ///
  /// 桌面端放在 AppBar（标题栏是平台惯例，窗口也没有「拇指可达」概念）；
  /// 移动端放在 FAB（拇指可达，且把窄屏 AppBar 的图标位让给「搜索」这类
  /// 与当前列表直接相关的动作）。
  ///
  /// 标题由本页给**默认占位**（[defaultGroupTitle]），用户不需要输入——点
  /// 「新建对话」即建即进，之后再在对话设置里改名。这是 webapp 的既有取向
  /// （`use-workbench-state.ts` 的 `createGroup(title?)` 也是可选的）。
  ///
  /// ## 为什么页面不自己调 `ChatApi.createGroup`
  ///
  /// 与 [onGroupAction] 同一理由：页面只收集意图，请求与错误翻译归调用方。
  /// 页面拿返回值做两件事——插到列表最前、交给 [onOpenGroup] 导航进该对话。
  ///
  /// 为 null 时**不展示**新建入口：入口存在但点了没反应，比没有入口更糟。
  final Future<ChatGroup> Function(String title)? onCreateGroup;

  /// 新建入口是否渲染成 **FAB**（而不是 AppBar 图标）。
  ///
  /// ## 为什么是显式参数而不是读 `SpbTheme.isDesktopPlatform`
  ///
  /// 平台判据在 `flutter test` 里恒为 android（`defaultTargetPlatform`），
  /// 桌面端 router 的用例读到的就是「非桌面」——于是桌面入口的载体在测试里
  /// 与真实运行不一致，且**断言不会红**（§6.88.3 记过同一类假绿）。
  /// 由装配层声明（`apps/*/router.dart` 传 true/false）就没有这个问题：
  /// 测试跑的就是用户会看到的那个分支。
  ///
  /// 默认 `false`（桌面端 / 只读用法）：AppBar 图标。
  final bool createInFab;

  /// 执行管理动作（改名/归档/取消归档/删除）。
  ///
  /// ## 为什么页面不自己调 `ChatApi`
  ///
  /// 本页只做**渲染与交互**（见 `chat.dart` 的分层说明）。动作的执行、错误
  /// 翻译、以及「删除后要不要跳走」这类决策都属于调用方。页面只负责：收集
  /// 用户意图（菜单 + 对话框）→ 交给回调 → 按返回的权威结果更新本地列表。
  ///
  /// 返回 [GroupActionRejected] 表示服务端明确拒绝（页面提示原因）；
  /// 抛出异常表示网络/解析失败（页面同样提示）。
  ///
  /// 为 null 时**不展示任何管理入口**（保持「只读列表」用法，如首页预览）。
  final Future<GroupActionResult> Function(ChatGroup group, GroupAction action)?
  onGroupAction;

  /// 打开搜索页。
  ///
  /// 为 null 时**不展示**搜索按钮——入口存在但点了没反应比没有入口更糟。
  /// 页面不做路由，由调用方决定跳转方式（同 [onOpenGroup]）。
  final VoidCallback? onSearch;

  /// 打开工作台（小程序 BFF 的工作列表）。
  ///
  /// 为 null 时**不展示**入口。**两端均已接线**（`apps/spb_desktop/lib/router.dart`
  /// 与 `apps/spb_mobile/lib/router.dart` 都传了 `onOpenWorks`）。
  final VoidCallback? onOpenWorks;

  /// 打开习惯管理页。
  ///
  /// 与 [onOpenWorks] 同为可选入口（不注入则不显示）：移动端与桌面端都支持
  /// 习惯，但测试与只读用法不需要它。
  final VoidCallback? onOpenHabits;

  /// 打开记忆页（用户记忆：对话里学到的事实 / 偏好 / 目标 / 状态）。
  ///
  /// 与 [onOpenHabits] 并列：两者都是**对话的衍生视图**（一条来自对话提取、
  /// 一条驱动对话后续行为），故放在同一层菜单里，从列表进而不是从设置进。
  ///
  /// 为 null 时不展示（保持「只读列表」用法，与其余可选入口一致）。
  final VoidCallback? onOpenMemories;

  /// 打开**无归属**快速输入入口（悬浮窗）。
  ///
  /// ## 为什么挂在列表页
  ///
  /// 「没有对话 UI 的入口」在列表页是最自然的落点（没有聚焦的对话可发）。
  ///
  /// ## 挂在溢出菜单，不是 FAB
  ///
  /// FAB 让给了「新建对话」（`+`）：那是本页**最高频**的动作，应在拇指可达处；
  /// 个人助手是低频入口（真正的重度使用走桌面快捷键 / 移动端系统分享，
  /// 见 §6.113）。移动端没有底部标签栏之后，`≡` 菜单是唯一能同时承载
  /// 工作台 / 习惯 / 记忆 / 个人助手 / 设置的位置。
  ///
  /// ## 为什么直达 `/hands-free`（曾经指向 `/overlay`）
  ///
  /// 本入口的语义是「跟助手对话」，而助手页（§11.24）就是独立整屏的对话页：
  /// 顶栏身份 + 对话流 + 播报图标，进入后自动开麦。旧的 `/overlay` 是**带附件的
  /// 快速输入窗**（桌面端还会把窗口缩成 720 宽置顶悬浮窗），从列表进它还要再点
  /// 「开始免手对话」才到助手页——多一层、且两个页面长得不一样。
  ///
  /// 快速输入窗本身**仍有入口**：桌面 `Alt+Space` 与托盘「快速输入」、移动端
  /// 系统分享/快捷磁贴（`/overlay`），故这一改不丢失带附件的链路。
  ///
  /// 为 null 时不展示（保持「只读列表」用法，与其余可选入口一致）。
  final VoidCallback? onOpenAssistant;

  /// 打开**设置页**（两个标签：通用 = 外观 / 个人偏好 / 桌面集成 / 账号；
  /// 交付物同步 = 目录 / 范围 / 过滤 / 自动同步 / 立即同步 / 回传）。
  ///
  /// ## 为什么要在这里给入口
  ///
  /// 桌面端在托盘之外曾**没有任何** UI 入口能到 `/settings`（托盘的
  /// 「交付物同步…」只直达同步标签），列表 AppBar 只有新建/待确认/搜索/
  /// 工作台/习惯。于是外观、个人偏好、本地清理这些配置在界面上不可达
  ///
  /// ## 为什么挂在列表 AppBar 而不是托盘
  ///
  /// 「设置」是用户**主动找**的东西，位置应当符合平台惯例：桌面端各应用都把
  /// 它放在主界面标题栏（托盘菜单是辅助入口，不是主入口）。故托盘也补了一项
  /// 作为兜底，但主入口在这里。
  ///
  /// 为 null 时不展示（保持「只读列表」用法，与其余可选入口一致）。
  final VoidCallback? onOpenSettings;

  /// 跨 group 的待确认数量（角标）。> 0 时显示角标。
  final int pendingConfirmationCount;

  /// 跨对话待确认索引；null 表示尚未取得有效结果，不展示虚假零值。
  final PendingConfirmationSummary? pendingConfirmations;
  final bool pendingConfirmationsUnavailable;
  final VoidCallback? onRefreshConfirmations;

  /// 打开待确认收件箱页。
  ///
  /// 为 null 时不展示入口（但 [pendingConfirmationCount] 仍可驱动角标）。
  final VoidCallback? onOpenConfirmations;

  /// 对话列表缓存（issue #26 切片 A）。
  ///
  /// ## 为什么是可选参数（而不是必需）
  ///
  /// 与 [groupUpdates] 等可选参数同一取向：为 null 时页面**既不写缓存也不回落**
  /// ——保持「纯拉取列表」的用法，也让页面单测不必造一个库。
  ///
  /// ## 为什么还需要 [userId]
  ///
  /// 缓存按用户隔离（见 `CachedGroups.userId` 的说明：换账号必须不串号）。
  /// 页面不解析身份（那是 `currentUserIdProvider` 的职责），故由调用方传入。
  /// 两者**同时**有效才启用缓存——只给 cache 不给 userId 时无法定位行，故同样
  /// 视为未启用（静默降级，不报错）。
  final GroupCacheStore? cache;

  /// 当前用户 id（缓存的行归属）。见 [cache]。
  final String? userId;

  /// 在系统浏览器中打开快照站点（staging / production）。
  ///
  /// ## 为什么是回调而不是页面拼 URL
  ///
  /// URL 拼接留在装配层：页面不掌握「服务部署在哪」这个知识（同
  /// `AgentFilePreviewCallbacks.openExternal` 的取向）。且 `access_url` 可能
  /// 是**相对路径**（后端未配置 `ARCHIVE_SNAPSHOT_SITE_BASE_URL` 时），
  /// 需要按当前 origin 补全——那是 app 层的端点知识。
  ///
  /// 返回 false = 未能发起（浏览器打不开、无 URL），页面据此给反馈。
  final Future<bool> Function(ArchiveSnapshot snapshot)? onOpenSnapshotSite;

  /// 保存快照下载的字节（文件名 + 内容）。
  ///
  /// ## 为什么是回调而不是页面自己写文件
  ///
  /// 落盘方式按平台不同（桌面端 `File.writeAsBytes`、移动端走分享面板或
  /// 系统文件选择器），且页面（`spb_features`）不依赖 `dart:io`——与
  /// `AgentFilePreviewCallbacks` 同一取向：IO 能力由装配层注入。
  ///
  /// ## 未注入时的降级
  ///
  /// 提示「已下载但未配置保存入口」，**不静默丢弃**——否则用户会以为点击
  /// 没生效，反复点。
  final Future<void> Function(String fileName, List<int> bytes)? onSaveSnapshot;

  /// 查询某个对话的**本地已同步交付物统计**（文件数/体积/最近同步时间）。
  ///
  /// ## 为什么是回调而不是页面查状态库
  ///
  /// 数据来自交付物同步的状态库（`SyncStateStore`，在 `spb_data`），查询需要
  /// 先拿「同步目录绑定 + 两个状态键的状态」——那是装配层的知识（两端目录
  /// 来源不同：桌面端用户自选、移动端固定沙箱）。页面只依赖一个同步函数，
  /// 与 [onSaveSnapshot] 同一取向。
  ///
  /// ## 为什么是同步函数（不返回 Future）
  ///
  /// 与 [ResolveLocalDeliverable]（`group_deliverables_panel.dart`）同一约定：
  /// 卡片在 `build` 期间逐行调用，返回 Future 会逼页面为每行维护「正在查询」
  /// 中间态。装配层 watch 一个已加载好的快照（见两端
  /// `groupFileSummariesProvider`），状态变化时页面自然重建。
  ///
  /// 返回 null = 该对话没有可展示的本地交付物（从未同步 / 机器产物过滤后为
  /// 空），卡片**不渲染**文件条——与纯函数 [groupFileSummaryOf] 的空语义一致。
  ///
  /// 为 null 时（未注入）同样不渲染文件条：保持「纯拉取列表」用法。
  final GroupFileSummary? Function(String groupId)? groupFileSummary;

  /// `agent_id` → 展示名（`GET /api/agents` 的 `name`）。
  ///
  /// ## 为什么需要注入（列表接口没有名字）
  ///
  /// `GET /chat/groups` 的 `active_session` 只有 `agent_id`（Go `groupToDict`
  /// 明确只写 id/session_id/role/joined_at），**没有** `agent_name`——而卡片
  /// 上直接显示 id 相当于把内部标识暴露给用户。名称只能由 agent 注册表
  /// （`/api/agents`）映射，而列表页不掌握注册表，故与 [groupFileSummary]
  /// 同一取向：装配层算好、以同步查表函数注入。
  ///
  /// 与 webapp `ChatMessageList` 的 `agentNames`（id → name 映射）做法一致。
  ///
  /// ## 返回 null 或空串时回退显示 id
  ///
  /// `/api/agents` 只返回 **active** agent（服务端 `ListAgents` 已过滤），
  /// 已归档/已删除 agent 不在列表里。回退 id 是诚实兜底（宁可显示 id 也不
  /// 显示空白或「未知」）；名称未加载完时同理，加载完成后装配层重建本页。
  ///
  /// 为 null 时（未注入）同样显示 id。
  final String? Function(String agentId)? agentNameOf;

  final int pageSize;

  @override
  State<GroupListPage> createState() => _GroupListPageState();
}

class _GroupListPageState extends State<GroupListPage> {
  final _scrollController = ScrollController();
  _GroupFilter _filter = _GroupFilter.all;

  /// 正在创建对话（避免重复提交）。
  ///
  /// 与 [_busyGroupId] 同理：创建是一次往返请求，期间再点一次 `+` 会建出两个
  /// 对话，而用户只会看到一个（第二个被导航覆盖）。这里把按钮禁用掉。
  bool _creating = false;

  /// 正在执行管理动作的 group id。
  ///
  /// ## 为什么需要它
  ///
  /// 改名/删除是**往返请求**。期间若用户再次点菜单，会发出第二个请求——
  /// 对删除尤其危险（第二次会得到 404 并提示「失败」，而实际第一次已成功，
  /// 用户会以为没删掉）。这里把对应条目的菜单禁用掉。
  String? _busyGroupId;

  late final _list = GroupListController(_sources);
  GroupListSources get _sources => (
    api: widget.api,
    pageSize: widget.pageSize,
    cache: widget.cache,
    userId: widget.userId,
    isActive: widget.isActive,
    showWorkOverview: widget.showWorkOverview,
    groupUpdates: widget.groupUpdates,
    overviewGoalUpdates: widget.overviewGoalUpdates,
    turnController: widget.turnController,
    onRefreshConfirmations: widget.onRefreshConfirmations,
    trackTurns: widget.onOpenTurn != null,
  );

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _list
      ..addListener(_onListChanged)
      ..start();
  }

  void _onListChanged() => setState(() {});

  @override
  void didUpdateWidget(GroupListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _list.updateSources(_sources);
  }

  @override
  void dispose() {
    _list.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    // 提前一屏触发：用户滚到底时数据已经在路上了。
    if (position.pixels >=
        position.maxScrollExtent - position.viewportDimension) {
      _list.loadMore();
    }
  }

  /// 用默认占位标题创建对话，成功后进入该对话。
  ///
  /// ## 为什么不弹「输入标题」对话框
  ///
  /// 建对话的**真实意图**是「开一个干净上下文继续聊」，不是「先起个名字」。
  /// 逼用户先想名字会让最常见的动作多一步，而名字随后还能在对话设置里改
  /// （`_RenameDialog`）。webapp 的 `createGroup(title?)` 也是这个取向。
  ///
  /// 标题用 [defaultGroupTitle]（`新对话`）：服务端在标题为空时会兜底成
  /// 「新对话组」，显式传同一个词能让两端列表里的占位一致。
  Future<void> _createGroup() async {
    final handler = widget.onCreateGroup;
    if (handler == null || _creating) return;

    setState(() => _creating = true);
    ChatGroup? created;
    try {
      created = await handler(defaultGroupTitle);
    } on SpbError catch (e) {
      // 网络/解析失败只提示、不崩溃（与 [_handleAction] 的容错策略一致）。
      //
      // 展示的是 `SpbError.message` 原文，**未经 app 层翻译**——与
      // [_handleAction] 不同：那条路径的错误文案由调用方通过
      // `GroupActionRejected(_describeGroupActionError(e))` 预先整理成人话，
      // 而本回调的签名（返回 [ChatGroup] / 抛错）没有承载文案的位置。
      // 对新建而言实际会出现的失败是网络中断与服务端 5xx，`message` 已足以定位；
      // 若将来需要与服务端错误体对齐文案，应统一两个 app 各自私有的
      // `_describeGroupActionError`，而不是在这里再分叉一份。
      if (mounted) _showMessage('创建失败：${e.message}', isError: true);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
    if (!mounted || created == null) return;

    _list.insertCreated(created);

    // 导航交给调用方（页面不碰路由）。
    _openGroup(created);
  }

  void _openGroup(ChatGroup group) {
    if (widget.onOpenGroupWithList case final open?) {
      open(group, List.unmodifiable(_list.groups));
    } else {
      widget.onOpenGroup?.call(group);
    }
  }

  /// 收集意图并交给调用方，然后按权威结果更新本地列表。
  Future<void> _handleAction(ChatGroup group, GroupAction action) async {
    final handler = widget.onGroupAction;
    if (handler == null || _busyGroupId != null) return;

    setState(() => _busyGroupId = group.id);
    GroupActionResult result;
    try {
      result = await handler(group, action);
    } on SpbError catch (e) {
      // 网络/解析失败：不是业务拒绝，但页面同样只提示、不崩溃。
      result = GroupActionRejected(e.message);
    } finally {
      if (mounted) setState(() => _busyGroupId = null);
    }
    if (!mounted) return;

    switch (result) {
      case GroupActionApplied(group: final updated):
        _list.applyChange(group.id, updated);
      case SnapshotDownloaded(:final bytes, :final suggestedFileName):
        // 落盘是装配层的事（桌面端写文件系统、移动端走分享/保存），
        // 页面只把「拿到了这些字节」交出去。未注入时降级为提示——
        // 不静默丢弃，否则用户会以为点击没生效。
        final save = widget.onSaveSnapshot;
        if (save == null) {
          _showMessage('已下载 ${bytes.length} 字节，但未配置保存入口');
        } else {
          try {
            await save(suggestedFileName, bytes);
            _showMessage('已保存 $suggestedFileName');
          } on Object catch (e) {
            _showMessage('保存失败：$e', isError: true);
          }
        }
      case SnapshotSiteActionApplied(:final result):
        // pending / none 是 202 语义（动作已接受、结果稍后可见），不是失败。
        // 只有 ready 才说「成功」；其余提示「已提交，稍后刷新」。
        if (result.isReady) {
          _showMessage('站点已就绪');
        } else if (result.isPending) {
          _showMessage('站点正在渲染，稍后刷新查看');
        } else {
          _showMessage('站点已重置，稍后会自动重建');
        }
        // 站点状态由服务端异步推进，本地不猜转换——直接刷新列表。
        unawaited(_refreshAfterSiteAction());
      case GroupActionRejected(:final message):
        _showMessage(message, isError: true);
    }
  }

  /// 站点动作后刷新列表（状态从 pending → ready 是异步的）。
  ///
  /// 不在这里直接调 `api.listGroups`：页面已有 [GroupListController.refresh] 承担「清空去重集合
  /// 并重拉首页」的职责，重复实现会让两处的缓存/分页逻辑漂移。
  ///
  /// ## 为什么用 [GroupListController.refresh] 而不是只替换单个条目
  ///
  /// 站点状态是服务端 worker 异步推进的，`redeploy` 返回 pending 时列表里的
  /// `site.status` 仍是旧值；本地拼一个 pending 会在下一轮 worker 失败时
  /// 永远显示「渲染中」。重拉首页拿到的是服务端权威值。
  Future<void> _refreshAfterSiteAction() async {
    if (!mounted) return;
    await _list.refresh();
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? scheme.errorContainer : null,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  /// AppBar 动作（按**可用宽度**与平台分档，见 §6.16 与 §6.88）。
  ///
  /// ## 为什么按宽度分档（而不是「塞得下就全摆」）
  ///
  /// 300dp 级窄屏上五个 48dp 图标会把标题压到 **0 宽**（实测：320dp、
  /// 系统字号 2.0 时 `Text('对话')` 的宽度为 0）——用户看不出自己在哪一页，
  /// 而 AppBar 本身**不会报溢出**（没有黄黑条，问题静默）。
  ///
  /// 与 `ConversationPage` 的 AppBar（§6.16）同一条判据：按频率分档，
  /// **低频道入口只多一步，不消失**。
  ///
  /// | 入口 | 常驻 | 收进溢出菜单 |
  /// |---|---|---|
  /// | 新建 / 待确认 / 搜索 | ✅（与「现在这份列表」直接相关） | — |
  /// | 工作台 / 习惯 / 设置 | 宽屏 | 窄屏（<720dp） |
  /// | 刷新（**仅桌面**） | 宽屏 | 窄屏 |
  ///
  /// ## 为什么桌面端要一个显式「刷新」
  ///
  /// 列表靠 `RefreshIndicator`（下拉）刷新，而它需要 **overscroll 拖拽**：
  /// 鼠标滚轮滚不出 overscroll，桌面默认的 `ScrollBehavior` 也不把鼠标
  /// 当作拖动设备（`dragDevices` 只含 touch/stylus/trackpad）。结果是
  /// **桌面用户没有任何手动刷新入口**（SSE 只推变更，拉漏的分页与缓存
  /// 不会自愈）。
  ///
  /// 判据用 `SpbTheme.isDesktopPlatform`（主题注入的平台，不是 `dart:io`）：
  /// 测试里默认平台是 android，故本入口不会凭空出现在移动端用例里。
  ///
  /// 宽度读 `MediaQuery.sizeOf`（窗口宽）：桌面主窗口的最小宽度是 720
  /// （`WindowSpec.main.minWidth`），故窄屏分支实际只在移动端成立——那里
  /// 窗口宽就是页面宽。桌面端若将来放宽最小宽度，再改成量 AppBar 的实际
  /// 约束（`LayoutBuilder`），不要用窗口宽近似（§6.84 踩过同一个坑）。
  List<Widget> _appBarActions(BuildContext context) {
    final compact = SpbBreakpoints.isCompact(MediaQuery.sizeOf(context).width);
    final desktop = SpbTheme.isDesktopPlatform(context);

    // 新建入口：AppBar 版只在**不是** FAB 载体的端渲染（见 [createInFab]）。
    final primary = <Widget>[
      if (widget.onCreateGroup != null && !widget.createInFab)
        IconButton(
          key: const ValueKey('group-list-create'),
          icon: const Icon(Icons.add),
          tooltip: '新建对话',
          // 创建往返期间禁用：否则连点会建出两个对话。
          onPressed: _creating ? null : _createGroup,
        ),
      if (widget.onOpenConfirmations != null)
        IconButton(
          key: const ValueKey('group-list-confirmations'),
          // 计数参与布局，避免大字号或 50+ 角标被窗口右缘裁掉。
          icon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.pending_actions_outlined),
              if (widget.pendingConfirmationCount > 0) ...[
                const SizedBox(width: SpbSpacing.xs),
                Badge(
                  label: Text(
                    '${widget.pendingConfirmationCount}'
                    '${widget.pendingConfirmations?.isTruncated == true ? '+' : ''}',
                  ),
                ),
              ],
            ],
          ),
          tooltip: '待确认',
          onPressed: widget.onOpenConfirmations,
        ),
      if (widget.onSearch != null)
        IconButton(
          key: const ValueKey('group-list-search'),
          icon: const Icon(Icons.search_outlined),
          tooltip: '搜索消息',
          onPressed: widget.onSearch,
        ),
    ];

    // 低频入口：宽屏常驻、窄屏进溢出菜单。
    // 低频入口：宽屏常驻、窄屏进溢出菜单。[desktop] 那一项不是「低频」而是
    // 「本端才有」——鼠标滚轮拖不出 RefreshIndicator 需要的 overscroll。
    final secondary = <Widget>[
      if (widget.onOpenWorks != null)
        IconButton(
          key: const ValueKey('group-list-works'),
          icon: const Icon(Icons.work_outline),
          tooltip: '工作台',
          onPressed: widget.onOpenWorks,
        ),
      if (widget.onOpenHabits != null)
        IconButton(
          key: const ValueKey('group-list-habits'),
          icon: const Icon(Icons.repeat_outlined),
          tooltip: '习惯',
          onPressed: widget.onOpenHabits,
        ),
      if (widget.onOpenMemories != null)
        IconButton(
          key: const ValueKey('group-list-memories'),
          icon: const Icon(Icons.psychology_outlined),
          tooltip: '记忆',
          onPressed: widget.onOpenMemories,
        ),
      // 个人助手：宽屏常驻、窄屏进菜单（与上面三项同一分档）。
      if (widget.onOpenAssistant != null)
        IconButton(
          key: const ValueKey('group-list-assistant'),
          icon: const Icon(Icons.smart_toy_outlined),
          tooltip: '个人助手',
          onPressed: widget.onOpenAssistant,
        ),
      if (desktop)
        IconButton(
          key: const ValueKey('group-list-refresh'),
          icon: const Icon(Icons.refresh),
          tooltip: '刷新',
          // 首次加载/刷新途中禁用；成功与否由列表自身反馈（转圈 / 内容变化）。
          onPressed: _list.loading ? null : () => unawaited(_list.refresh()),
        ),
      // 全局设置放**最后**：它是低频入口，而前面几项都与「对话」这个
      // 当前任务直接相关。顺序也贴合平台惯例（设置在最右）。
      if (widget.onOpenSettings != null)
        IconButton(
          key: const ValueKey('group-list-settings'),
          icon: const Icon(Icons.settings_outlined),
          tooltip: '设置',
          onPressed: widget.onOpenSettings,
        ),
    ];

    return [
      ...primary,
      if (!compact) ...secondary,
      if (compact && secondary.isNotEmpty) _overflowMenu(),
    ];
  }

  /// 窄屏的溢出菜单（收纳 [_appBarActions] 里的低频入口）。
  ///
  /// 菜单项的 `key` 与宽屏图标**不同**（`menu-group-list-*` vs
  /// `group-list-*`）：同一个 key 指向两种交互会让断言的语义随窗口宽度漂移
  /// （与 `ConversationPage` 的 `menu-conversation-search` 同一约定）。
  Widget _overflowMenu() {
    final desktop = SpbTheme.isDesktopPlatform(context);
    Widget row(IconData icon, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: SpbSpacing.lg),
        const SizedBox(width: SpbSpacing.md),
        Text(label),
      ],
    );

    // 用 `VoidCallback` 作菜单值：每个条目的动作已在装配层闭包里，
    // 这里只转发，不重新实现。
    final items = <(String, IconData, String, VoidCallback)>[
      if (widget.onOpenWorks != null)
        (
          'menu-group-list-works',
          Icons.work_outline,
          '工作台',
          widget.onOpenWorks!,
        ),
      if (widget.onOpenHabits != null)
        (
          'menu-group-list-habits',
          Icons.repeat_outlined,
          '习惯',
          widget.onOpenHabits!,
        ),
      if (widget.onOpenMemories != null)
        (
          'menu-group-list-memories',
          Icons.psychology_outlined,
          '记忆',
          widget.onOpenMemories!,
        ),
      if (widget.onOpenAssistant != null)
        (
          'menu-group-list-assistant',
          Icons.smart_toy_outlined,
          '个人助手',
          widget.onOpenAssistant!,
        ),
      if (desktop)
        (
          'menu-group-list-refresh',
          Icons.refresh,
          '刷新',
          () => unawaited(_list.refresh()),
        ),
      if (widget.onOpenSettings != null)
        (
          'menu-group-list-settings',
          Icons.settings_outlined,
          '设置',
          widget.onOpenSettings!,
        ),
    ];

    return PopupMenuButton<int>(
      key: const ValueKey('group-list-overflow'),
      tooltip: '更多',
      icon: const Icon(Icons.more_vert),
      onSelected: (index) => items[index].$4(),
      itemBuilder: (context) => [
        for (var i = 0; i < items.length; i++)
          PopupMenuItem<int>(
            key: ValueKey(items[i].$1),
            value: i,
            child: row(items[i].$2, items[i].$3),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.showWorkOverview &&
        widget.onOpenWorkDetail != null &&
        widget.onOpenConversationList != null &&
        widget.onOpenOverviewConfirmations != null &&
        widget.onOpenAssistant != null) {
      return WorkOverviewPage(
        groups: _list.groups,
        loading: _list.loading,
        hasMore: _list.hasMore,
        fromCache: _list.fromCache,
        loadFailed: _list.error != null,
        confirmations: widget.pendingConfirmations,
        confirmationsUnavailable: widget.pendingConfirmationsUnavailable,
        turnSummaries: widget.onOpenTurn == null ? null : _list.turns,
        onOpenTurn: widget.onOpenTurn,
        onRefresh: _list.refresh,
        onLoadMore: _list.loadMore,
        onOpenWork: widget.onOpenWorkDetail!,
        onOpenConversations: widget.onOpenConversationList!,
        onOpenConfirmations: widget.onOpenOverviewConfirmations!,
        onAssistant: widget.onOpenAssistant!,
        fileSummaryOf: widget.groupFileSummary,
        moreActions: {
          if (widget.onSearch case final action?) '搜索对话': action,
          if (widget.onOpenWorks case final action?) '小程序工作台': action,
          if (widget.onOpenHabits case final action?) '习惯': action,
          if (widget.onOpenMemories case final action?) '记忆': action,
          if (widget.onOpenSettings case final action?) '设置': action,
        },
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('对话'),
        leading: widget.onOpenWorkOverview == null
            ? null
            : IconButton(
                tooltip: '工作概览',
                icon: const Icon(Icons.dashboard_outlined),
                onPressed: widget.onOpenWorkOverview,
              ),
        actions: _appBarActions(context),
      ),
      body: RefreshIndicator(
        onRefresh: _list.refresh,
        child: Column(
          children: [
            // 离线缓存提示条（issue #26 切片 A）。
            //
            // 放在列表**上方**而不是列表里：它描述的是「整个列表的来源」，
            // 不是某一条的属性；放在 itemBuilder 里会被滚动带出屏幕（用户
            // 滚到中间就看不见「这是缓存」了）。
            if (_list.fromCache)
              _CacheNotice(
                fetchedAt: _list.cacheFetchedAt,
                onRetry: _list.refresh,
              ),
            if (widget.onOpenWorkOverview != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.lg,
                  ),
                  child: PopupMenuButton<_GroupFilter>(
                    tooltip: '筛选已加载的对话',
                    initialValue: _filter,
                    onSelected: (filter) {
                      if (_scrollController.hasClients) {
                        _scrollController.jumpTo(0);
                      }
                      setState(() => _filter = filter);
                    },
                    itemBuilder: (context) => [
                      for (final filter in _GroupFilter.values)
                        if (filter != _GroupFilter.turnFailed ||
                            widget.onOpenTurn != null)
                          PopupMenuItem(
                            value: filter,
                            child: Text(filter.label),
                          ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: SpbSpacing.md,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.filter_list),
                          const SizedBox(width: SpbSpacing.sm),
                          Text(_filter.label),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (widget.pendingConfirmationsUnavailable)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '待确认信息暂不可用',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (widget.onRefreshConfirmations != null)
                      TextButton(
                        onPressed: widget.onRefreshConfirmations,
                        child: const Text('重试'),
                      ),
                  ],
                ),
              ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
      // 新建对话（FAB 载体，见 [createInFab]）。
      //
      // 桌面端不渲染：AppBar 的「＋」已经覆盖同一动作，而且桌面窗口没有
      // 「拇指可达」这个概念，FAB 会遮住列表最后一行。
      floatingActionButton:
          (widget.onCreateGroup == null || !widget.createInFab)
          ? null
          : FloatingActionButton(
              key: const ValueKey('group-list-create-fab'),
              tooltip: '新建对话',
              onPressed: _creating ? null : _createGroup,
              child: const Icon(Icons.add),
            ),
    );
  }

  Widget _buildInitialLoadingSkeleton() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final desktop = SpbTheme.isDesktopPlatform(context);
        final gutter =
            desktop &&
                constraints.maxWidth > _desktopListMaxWidth + _pageGutter * 2
            ? (constraints.maxWidth - _desktopListMaxWidth) / 2
            : _pageGutter;
        final width = constraints.maxWidth - gutter * 2;
        final cardHeight = desktop ? 96.0 : 112.0;
        return Semantics(
          container: true,
          liveRegion: true,
          label: '正在加载对话',
          child: ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              gutter,
              SpbSpacing.sm,
              gutter,
              SpbSpacing.lg,
            ),
            itemCount: 5,
            separatorBuilder: (context, index) =>
                const SizedBox(height: _cardGap),
            itemBuilder: (context, index) => _buildInitialSkeletonCard(
              width: width,
              height: cardHeight,
              desktop: desktop,
              index: index,
            ),
          ),
        );
      },
    );
  }

  Widget _buildInitialSkeletonCard({
    required double width,
    required double height,
    required bool desktop,
    required int index,
  }) {
    final titleWidth = width * (0.42 + (index % 3) * 0.08);
    final detailWidth = width * (0.62 - (index % 2) * 0.08);
    final metaWidth = width * (0.3 + (index % 3) * 0.04);
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: desktop
              ? Theme.of(context).colorScheme.surface
              : Theme.of(context).colorScheme.surfaceContainer,
          borderRadius: SpbRadius.cardAll,
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: desktop ? SpbSpacing.lg : SpbSpacing.md,
            vertical: desktop ? SpbSpacing.md : SpbSpacing.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SpbSkeleton(
                width: titleWidth,
                height: 16,
                borderRadius: SpbRadius.inputAll,
              ),
              const SizedBox(height: SpbSpacing.sm),
              SpbSkeleton(
                width: detailWidth,
                height: 12,
                borderRadius: SpbRadius.inputAll,
              ),
              const SizedBox(height: SpbSpacing.sm),
              SpbSkeleton(
                width: metaWidth,
                height: 12,
                borderRadius: SpbRadius.inputAll,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    // 首次加载：保留真实卡片行高，避免内容回来时布局跳动。
    if (_list.groups.isEmpty && _list.loading) {
      return _buildInitialLoadingSkeleton();
    }

    // 首次加载失败：整页错误 + 重试。
    if (_list.groups.isEmpty && _list.error != null) {
      return ErrorState(message: _list.error!.message, onRetry: _list.loadMore);
    }

    if (_list.groups.isEmpty) {
      // 用 ListView 而非 Center：让 RefreshIndicator 在空列表上仍可下拉。
      //
      // ## 为什么空态要能下拉刷新
      //
      // 空列表的常见成因是「刚建完对话但列表还没刷出来」或「另一台设备上建的」。
      // 不能下拉的话用户只能杀进程重开。
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(height: MediaQuery.sizeOf(context).height * 0.3),
          const EmptyState(message: '还没有对话', icon: Icons.chat_bubble_outline),
        ],
      );
    }

    final groups = _filter == _GroupFilter.all
        ? _list.groups
        : _list.groups.where(_matchesFilter).toList();
    if (_filter != _GroupFilter.all && groups.isEmpty) {
      final checking =
          _filter == _GroupFilter.confirmation &&
          widget.pendingConfirmations == null;
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: SpbSpacing.pagePadding,
        children: [
          Text(checking ? '待确认状态尚未核实' : '已加载的对话中暂无匹配项'),
          if (_list.hasMore)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _list.loading ? null : _list.loadMore,
                child: Text(_list.error == null ? '加载更多对话' : '重试加载'),
              ),
            ),
        ],
      );
    }
    return ScrollConfiguration(
      // 桌面端鼠标拖拽（同 conversation_page.dart）。
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.trackpad,
          PointerDeviceKind.stylus,
        },
      ),
      // 限宽和列数都取实际可用宽度，不能把侧边栏占用的空间算进来。
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (SpbTheme.isDesktopPlatform(context)) {
            final gutter =
                constraints.maxWidth > _desktopListMaxWidth + _pageGutter * 2
                ? (constraints.maxWidth - _desktopListMaxWidth) / 2
                : _pageGutter;
            final width = constraints.maxWidth - gutter * 2;
            return SpbVerticalListFocus(
              child: ListView.builder(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(gutter, SpbSpacing.sm, gutter, 0),
                itemCount: groups.length + 1,
                itemBuilder: (context, index) {
                  if (index == groups.length) return _buildFooter();
                  return SpbVerticalListFocus.item(
                    context,
                    key: ValueKey(('group-row', groups[index].id)),
                    index: index,
                    builder: (focusNode) =>
                        _cardAt(groups, index, width, focusNode: focusNode),
                  );
                },
              ),
            );
          }
          final columns = _columnsFor(constraints.maxWidth - _pageGutter * 2);
          final cardWidth =
              (constraints.maxWidth -
                  _pageGutter * 2 -
                  _cardGap * (columns - 1)) /
              columns;
          // 视觉行数（向上取整）：最后一行的空位由 [_cardAt] 返回空盒占位，
          // 否则最后一行会左对齐堆在第一名上、宽度与上面几行对不齐。
          final rows = (groups.length / columns).ceil();
          return ListView.builder(
            controller: _scrollController,
            // RefreshIndicator 需要列表始终可滚动才能下拉（内容不足一屏时）。
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(
              _pageGutter,
              SpbSpacing.sm,
              _pageGutter,
              // 底部不给留白：footer（「没有更多了」/重试）自带 padding，
              // 再加一层会让滚动到底时多一截空白。
              0,
            ),
            itemCount: rows + 1,
            itemBuilder: (context, index) {
              if (index == rows) return _buildFooter();
              // **单列时不套 IntrinsicHeight**：「等高」只在同一行有 ≥2 张时
              // 成立，单列每行只有它自己，撑出来的就是它自己的高度。
              // 而 IntrinsicHeight 的成本不低：它对子树做一次
              // `getIntrinsicHeight`，Flutter **不缓存**内在尺寸、逐层递归，
              // 等于让卡片里每个节点多走一遍 layout——滚动时每新建一行都要付。
              // 逐像素等价的写法就是桌面端单列分支那个（见上面
              // `isDesktopPlatform` 分支）；由
              // `group_list_page_test.dart`「单列不套 IntrinsicHeight」钉住。
              if (columns == 1) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: _cardGap),
                  child: _cardAt(groups, index, cardWidth),
                );
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: _cardGap),
                child: IntrinsicHeight(
                  child: Row(
                    // stretch：同一视觉行的卡片**等高**。
                    //
                    // 不 stretch 时「有目标/进度/文件的富卡片」与「只有标题的
                    // 空卡片」并排，底边参差、行与行之间出现犬牙交错的空隙。
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: _cardGap,
                    children: [
                      for (var i = 0; i < columns; i++)
                        Expanded(
                          child: _cardAt(
                            groups,
                            index * columns + i,
                            cardWidth,
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  bool _matchesFilter(ChatGroup group) {
    if (_filter == _GroupFilter.turnFailed) {
      final summary = _list.turns[group.id];
      return !group.isArchived &&
          summary?.isVerified == true &&
          summary?.latestFinished?.status == GroupTurnStatus.failed;
    }
    if (_filter == _GroupFilter.confirmation) {
      return widget.pendingConfirmations?.byGroup.containsKey(group.id) ??
          false;
    }
    final summary = GroupGoalSummary(
      GoalSnapshot.fromJson(group.currentGoal ?? const {}),
    );
    return _filter == _GroupFilter.failed
        ? summary.errorCount > 0
        : summary.blockedCount > 0;
  }

  /// 移动端按可用宽度算卡片列数；桌面端独立使用限宽单列。
  ///
  /// 公式是「按**最小宽度**能塞下几列」，而不是按断点写死（`SpbBreakpoints`
  /// 那三档是给「列表 + 内容 + 详情」这种分栏用的，与本页无关）：
  ///
  /// | 可用宽度 | 列数 | 每张宽度 |
  /// |---------|-----|---------|
  /// | 336（360 手机） | 1 | 336 |
  /// | 776（800 窗口） | 2 | 388 |
  /// | 976（1000 窗口） | 3 | 325 |
  /// | 1416（1440 窗口） | 4 | 354 |
  /// | 1896（1920 窗口） | 4（封顶） | 474 |
  static int _columnsFor(double usableWidth) {
    if (!usableWidth.isFinite || usableWidth <= 0) return 1;
    return (usableWidth / _minCardWidth).floor().clamp(1, _maxColumns);
  }

  /// 第 [index] 张卡片；超出已加载条目时返回空盒（占住该行剩下的列宽）。
  Widget _cardAt(
    List<ChatGroup> groups,
    int index,
    double cardWidth, {
    FocusNode? focusNode,
  }) {
    if (index >= groups.length) return const SizedBox.shrink();
    final group = groups[index];
    final turnSummary = _list.turns[group.id];
    final finished = turnSummary?.latestFinished;
    final openTurn = widget.onOpenTurn;
    final stagger = Duration(milliseconds: 40 * index.clamp(0, 4));
    final duration = SpbMotion.duration(context, SpbDuration.normal);
    final start = duration == Duration.zero
        ? 0.0
        : stagger.inMicroseconds / duration.inMicroseconds;
    final tile = GroupListTile(
      key: ValueKey(group.id),
      group: group,
      compact: cardWidth - SpbSpacing.md * 2 < 400,
      focusNode: focusNode,
      onTap: widget.onOpenGroup == null && widget.onOpenGroupWithList == null
          ? null
          : () => _openGroup(group),
      // 动作进行中时禁用菜单，避免重复提交（见 _busyGroupId）。
      actionsEnabled: _busyGroupId == null,
      onAction: widget.onGroupAction == null
          ? null
          : (action) => _handleAction(group, action),
      onOpenSnapshotSite: widget.onOpenSnapshotSite,
      fileSummary: widget.groupFileSummary?.call(group.id),
      agentNameOf: widget.agentNameOf,
      pendingCount: widget.pendingConfirmations?.byGroup[group.id] ?? 0,
      pendingCountIsTruncated:
          widget.pendingConfirmations?.isTruncated ?? false,
      turnLabel: openTurn == null
          ? null
          : groupTurnLabel(
              turnSummary,
              archived: group.isArchived,
              hasConfirmation:
                  (widget.pendingConfirmations?.byGroup[group.id] ?? 0) > 0,
            ),
      onOpenFailedTurn:
          openTurn != null &&
              !group.isArchived &&
              turnSummary?.isVerified == true &&
              finished?.status == GroupTurnStatus.failed
          ? () => openTurn(group.id, finished!.id)
          : null,
    );
    if (index == 0) return tile;
    return TweenAnimationBuilder<double>(
      key: ValueKey(('group-row-entrance', group.id)),
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Interval(start.clamp(0.0, 0.8), 1, curve: Curves.easeOut),
      child: tile,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
    );
  }

  Widget _buildFooter() {
    if (_list.error != null) {
      // 加载更多失败：底部内联重试，不清空已有列表（用户仍能用已有数据）。
      return Padding(
        padding: SpbSpacing.pagePadding,
        child: Column(
          children: [
            Text(
              _list.error!.message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: SpbSpacing.sm),
            OutlinedButton(onPressed: _list.loadMore, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_list.loading) {
      return const Padding(
        padding: EdgeInsets.all(SpbSpacing.lg),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (!_list.hasMore) {
      return Padding(
        padding: SpbSpacing.pagePadding,
        child: Center(
          child: Text(
            '没有更多了',
            style: SpbType.listMeta(Theme.of(context).textTheme),
          ),
        ),
      );
    }
    if (_filter != _GroupFilter.all) {
      return Padding(
        padding: SpbSpacing.pagePadding,
        child: Center(
          child: TextButton(
            onPressed: _list.loadMore,
            child: const Text('加载更多对话'),
          ),
        ),
      );
    }
    return const SizedBox(height: SpbSpacing.xxl);
  }
}

/// 离线缓存提示条（issue #26 切片 A）。
///
/// ## 为什么需要它（而不是直接展示缓存当无事发生）
///
/// 缓存可能是几小时前的快照：别人新建的对话不在里面、已删除的可能还在。
/// 用户不知道这一点时会以为「对话消失了」。提示条明确告知「这是离线数据」，
/// 并提供重试入口。
///
/// ## 为什么用 `MaterialBanner` 风格的内联条而不是 `SnackBar`
///
/// SnackBar 会**自动消失**（几秒后），而「当前看到的是缓存」是一个**持续成立**
/// 的事实，不是一次性通知。用内联条才能让它在整个离线期间可见。
///
/// ## 为什么不用 `ErrorBanner`
///
/// [ErrorBanner] 的语义是「出错了」（错误色）。而这里既不是错误也不是失败——
/// 数据是**有效**的，只是旧。用 `surfaceContainerHighest` + `onSurfaceVariant`
/// 传达「提示」而非「警告」，与真正的错误态区分开。
class _CacheNotice extends StatelessWidget {
  const _CacheNotice({required this.fetchedAt, this.onRetry});

  /// 缓存写入时刻；null 时退化为不带时间的文案。
  final DateTime? fetchedAt;

  final VoidCallback? onRetry;

  /// 把「多久之前」格式化成中文。
  ///
  /// 只做到「天」粒度：更细的分钟数对「这份缓存多旧」这个判断没有帮助，
  /// 反而会让文案频繁变化（每次 rebuild 都不一样）。
  String _ageText() {
    final at = fetchedAt;
    if (at == null) return '';
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return '刚刚';
    if (d.inHours < 1) return '${d.inMinutes} 分钟前';
    if (d.inDays < 1) return '${d.inHours} 小时前';
    return '${d.inDays} 天前';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final age = _ageText();
    return Material(
      key: const ValueKey('group-list-cache-notice'),
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.md,
          vertical: SpbSpacing.sm,
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: SpbSpacing.sm),
            Expanded(
              child: Text(
                // 文案不写「已中断」「加载失败」：网络错误不代表中断，只是
                // 这次没拉到。也不写「正在重试」——页面不会自动重试。
                age.isEmpty ? '离线数据' : '离线数据 · $age',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
