part of 'group_list_page.dart';

// 本文件承载列表页的**声明与展示**（`GroupListPage` 配置、分组条目与离线提示条）；
// 行为（分页、筛选、管理操作）留在 `_GroupListPageState` 所在的库根文件。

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
/// ## 布局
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
    this.onOpenTwin,
    this.onOpenAssistant,
    this.onOpenSettings,
    this.onOpenNotices,
    this.onCreateGroup,
    this.createInFab = false,
    this.pendingConfirmationCount = 0,
    this.meOverview,
    this.meOverviewUnavailable = false,
    this.moreHints = const {},
    this.onOpenGroupId,
    this.onOverviewStale,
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
    this.leading,
    this.draftTextOf,
    this.draftStore,
  });

  /// AppBar 的 leading（移动端传抽屉的汉堡按钮，见 `SpbDrawerButton`）。
  ///
  /// 为 null 时退回「工作概览」仪表盘图标（桌面端用：它没有抽屉，侧栏已
  /// 常驻）。给了 leading 就占掉这一格，工作概览入口由调用方另行提供
  /// （移动端把它放进抽屉）。
  final Widget? leading;

  /// 读取某个对话的未发送草稿；null 时不展示草稿行。
  final String? Function(String groupId)? draftTextOf;

  /// 草稿存储（用于实时刷新卡片上的草稿行）；null 时用共享实例。
  final ChatDraftStore? draftStore;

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
  /// 与真实运行不一致，且**断言不会红**（记过同一类假绿）。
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

  /// 打开用户孪生（Twin）页（探索 / 画像 / 关注 / 委托）。
  ///
  /// 与 [onOpenHabits] / [onOpenMemories] 同档：同为「对话的衍生视图」，
  /// 故放在同一层低频入口里从列表进；设置页那行 `settings-twin-entry`
  /// 保留作兜底（用户会去设置里找）。
  ///
  /// 为 null 时不展示（保持「只读列表」用法，与其余可选入口一致）。
  final VoidCallback? onOpenTwin;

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

  /// 通知中心（`/settings/notices`）：概览「更多」里的独立入口。
  ///
  /// 它不只是「设置里的一个区块」——未读数是服务端给的「需要你注意」清单，
  /// 值得从概览一步直达（之前只能先进设置再往下翻）。
  final VoidCallback? onOpenNotices;

  /// 跨 group 的待确认数量（角标）。> 0 时显示角标。
  final int pendingConfirmationCount;

  /// 跨对话待确认索引；null 表示尚未取得有效结果，不展示虚假零值。
  /// `GET /me/overview` 的权威计数（概览页 hero/指标用）；null = 未取到，
  /// 概览页退回已加载窗口内合成。
  final MeOverview? meOverview;

  /// `/me/overview` **请求失败**（不是旧服务端 404）：概览口径行要写「计数未核实」。
  final bool meOverviewUnavailable;

  /// 概览「更多」分区每个入口的提示（入口名 → 一行事实，如「3 条未读」）。
  final Map<String, String> moreHints;

  /// 按 groupId 直达对话（概览里窗口外的工作只能退到对话）。
  final ValueChanged<String>? onOpenGroupId;

  /// 概览聚合的计数已变（轮次终态 / 目标快照更新）：宿主应失效 `meOverviewProvider`。
  final VoidCallback? onOverviewStale;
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

sealed class _GroupListEntry {
  const _GroupListEntry();
}

class _GroupSectionHeaderEntry extends _GroupListEntry {
  const _GroupSectionHeaderEntry(this.bucket, {required this.first});

  final GroupTimeBucket bucket;
  final bool first;
}

class _GroupRowEntry extends _GroupListEntry {
  const _GroupRowEntry(this.items);

  final List<_GroupCardItem> items;
}

class _GroupCardItem {
  const _GroupCardItem(this.group, this.index);

  final ChatGroup group;
  final int index;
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
            Icon(
              Icons.cloud_off,
              size: SpbIconSize.compact,
              color: scheme.onSurfaceVariant,
            ),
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
