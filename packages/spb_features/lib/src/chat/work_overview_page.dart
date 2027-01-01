import 'package:flutter/material.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import 'goal_tasks_panel.dart';
import 'group_turn_labels.dart';

part 'work_overview_detail_page.dart';
part 'work_overview_widgets.dart';

/// 完成轮次与上周的差：正数「多 N 轮」、负数「少 N 轮」、0 不显示。
String _completedDeltaLabel(int delta) {
  if (delta > 0) return '，比上周多 $delta 轮';
  if (delta < 0) return '，比上周少 ${-delta} 轮';
  return '';
}

enum WorkOverviewSection { home, inbox, issues, works, files, more }

enum WorkDetailSection { overview, tasks, files }

typedef OpenWorkDetail = void Function(
  ChatGroup group,
  WorkDetailSection section, {
  GoalTask? task,
});

/// 复用对话列表的已加载窗口，避免两页各自请求和写入同一份缓存。
class WorkOverviewPage extends StatefulWidget {
  const WorkOverviewPage({
    super.key,
    required this.groups,
    required this.loading,
    required this.hasMore,
    required this.fromCache,
    required this.loadFailed,
    required this.confirmations,
    required this.confirmationsUnavailable,
    required this.onRefresh,
    required this.onLoadMore,
    required this.onOpenConversations,
    required this.onOpenConfirmations,
    required this.onOpenWork,
    this.onAssistant,
    this.leading,
    this.fileSummaryOf,
    this.moreActions = const {},
    this.turnSummaries,
    this.onOpenTurn,
    this.overview,
    this.overviewUnavailable = false,
    this.moreHints = const {},
    this.onOpenGroupId,
    this.onCreateConversation,
  });

  final List<ChatGroup> groups;
  final bool loading;
  final bool hasMore;
  final bool fromCache;
  final bool loadFailed;
  final PendingConfirmationSummary? confirmations;
  final bool confirmationsUnavailable;
  final Future<void> Function() onRefresh;
  final VoidCallback onLoadMore;
  final VoidCallback onOpenConversations;
  final ValueChanged<ChatConfirmation?> onOpenConfirmations;
  final OpenWorkDetail onOpenWork;

  /// 个人助手入口；null = 不显示（移动端把该入口收进了抽屉）。
  final VoidCallback? onAssistant;

  /// 「首页」分区 AppBar 的 leading（移动端传抽屉的汉堡按钮）。
  ///
  /// 为 null 时不占位（桌面端：侧栏常驻，不需要汉堡）。子分区（待处理 /
  /// 异常任务 / …）仍用返回按钮回到首页分区。
  final Widget? leading;
  final GroupFileSummary? Function(String groupId)? fileSummaryOf;
  final Map<String, VoidCallback> moreActions;
  final Map<String, GroupTurnSummary>? turnSummaries;
  final void Function(String groupId, String turnId)? onOpenTurn;

  /// `GET /me/overview` 的权威计数与 `generated_at`；null = 未取到（旧服务端 /
  /// 加载中 / 失败），此时全部退回已加载窗口内合成（与改造前一致）。
  ///
  /// 两者不是「哪个更准」的关系：窗口合成只能给出下界（满页就是「至少 N」），
  /// 有 overview 时计数是服务端同刻的确定数字，列表行仍来自窗口。
  final MeOverview? overview;

  /// `GET /me/overview` **请求失败**（不是旧服务端 404）。
  ///
  /// 两者都会让 [overview] 为 null，但含义不同：404 = 服务端没这个端点（长期
  /// 退回窗口口径），失败 = 这一刻数字不可信（口径行要写「计数未核实」）。
  final bool overviewUnavailable;

  /// 「更多」分区每个入口右侧的提示（如「3 条未读」）：入口名 → 提示文案。
  ///
  /// 只放**已有数据源**能给出的一行事实；需要逐工作请求才能算出来的数字
  /// （同步待确认、自动任务）不在这里堆，那会把一页变成 N+1。
  final Map<String, String> moreHints;

  /// 按 groupId 直达对话。窗口外的工作（只在 `attention.items` 里出现）没有
  /// `ChatGroup` 可开详情页，只能退到对话。为 null 时这类行不可点。
  final ValueChanged<String>? onOpenGroupId;

  /// 新建对话（复用列表页那条 `_createGroup`：默认标题、创建后直接进入对话）。
  ///
  /// 概览是默认落点，但此前开新对话必须先切到列表——「开一个干净上下文」
  /// 是最常见的动作之一，不该藏在另一个视图里。创建往返期间宿主传 null
  /// （按钮置灰），避免连点建出两个对话。
  final VoidCallback? onCreateConversation;

  @override
  State<WorkOverviewPage> createState() => _WorkOverviewPageState();
}

class _WorkOverviewPageState extends State<WorkOverviewPage> {
  WorkOverviewSection _section = WorkOverviewSection.home;

  /// 最近一次拿到**网络**数据的时刻：「更新于 x」的口径。
  ///
  /// 离线缓存不刷新它——缓存不是「刚更新的」。
  DateTime? _refreshedAt;

  @override
  void initState() {
    super.initState();
    if (!widget.loading && !widget.fromCache) _refreshedAt = DateTime.now();
  }

  @override
  void didUpdateWidget(WorkOverviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loading && !widget.loading && !widget.fromCache) {
      _refreshedAt = DateTime.now();
    }
  }

  Future<void> _refresh() async {
    await widget.onRefresh();
    if (!mounted || widget.fromCache) return;
    setState(() => _refreshedAt = DateTime.now());
  }

  void _select(WorkOverviewSection section) =>
      setState(() => _section = section);

  @override
  Widget build(BuildContext context) {
    final home = _section == WorkOverviewSection.home;
    final width = MediaQuery.sizeOf(context).width;
    final compact = SpbBreakpoints.isCompact(width);
    final works = [
      for (final group in widget.groups)
        _WorkSummary(
          group,
          GoalSnapshot.fromJson(group.currentGoal ?? const {}),
        ),
    ];
    final current = works.where((work) => !work.group.isArchived).toList();
    final groupTitles = {
      for (final group in widget.groups) group.id: group.title,
    };
    final issues = works
        .where((work) => work.summary.needsAttention && !work.group.isArchived)
        .toList();
    final failedTurns = [
      for (final work in current)
        if (widget.turnSummaries?[work.group.id] case final summary?
            when summary.isVerified)
          if (summary.latestFinished case final turn?
              when turn.status == GroupTurnStatus.failed)
            (group: work.group, turnId: turn.id),
    ];
    final failedTurnByGroup = {
      for (final failure in failedTurns) failure.group.id: failure,
    };
    final confirmItems = widget.confirmations?.items ?? const [];
    final confirmation = confirmItems.firstOrNull;
    final confirmationGroup = widget.groups
        .where((group) => group.id == confirmation?.groupId)
        .firstOrNull;
    final fileSummaryOf = widget.fileSummaryOf;
    final localFileCount = fileSummaryOf == null
        ? null
        : works.fold<int>(
            0,
            (sum, work) => sum + (fileSummaryOf(work.group.id)?.fileCount ?? 0),
          );
    final syncedWorkCount = fileSummaryOf == null
        ? 0
        : works
              .where(
                (work) => (fileSummaryOf(work.group.id)?.fileCount ?? 0) > 0,
              )
              .length;
    final errorTaskCount = current.fold<int>(
      0,
      (sum, work) => sum + work.summary.errorCount,
    );
    final blockedTaskCount = current.fold<int>(
      0,
      (sum, work) => sum + work.summary.blockedCount,
    );
    final problemWorkCount = <String>{
      for (final work in issues) work.group.id,
      for (final failure in failedTurns) failure.group.id,
    }.length;
    final activeWorkCount = current
        .where(
          (work) => widget.turnSummaries?[work.group.id]?.activeStatus != null,
        )
        .length;
    final readingWorks = widget.loading && widget.groups.isEmpty;
    final worksUnavailable =
        readingWorks || (widget.loadFailed && widget.groups.isEmpty);
    final overview = widget.overview;
    final confirmKnown = widget.confirmations != null;
    // 窗口是否被截断：决定「列出来的条目只是下界」（attention 那行要加 `+`）。
    final confirmTruncated = widget.confirmations?.isTruncated ?? false;
    // 展示用计数：overview 权威 > /chat/confirmations 的 total > 窗口内条数。
    final confirmTotal =
        overview?.confirmationCount ??
        (widget.confirmations?.displayCount ?? 0);
    // 只有靠满页推断（既无 overview 也无 total）时，数字才需要「至少 / +」前缀。
    final confirmApproximate =
        overview == null && (widget.confirmations?.isApproximate ?? false);
    final problemParts = overview != null
        ? [
            if (overview.taskIssueCount > 0)
              '${overview.taskIssueCount} 个工作有任务异常',
            if (overview.failedTurnCount > 0)
              '${overview.failedTurnCount} 个工作最近一轮失败',
          ]
        : [
            if (errorTaskCount > 0) '$errorTaskCount 项失败',
            if (blockedTaskCount > 0) '$blockedTaskCount 项阻塞',
            if (failedTurns.isNotEmpty) '${failedTurns.length} 个工作最近一轮失败',
          ];
    final latestUpdate = current
        .map((work) => work.group.updatedAt)
        .fold<DateTime?>(
          null,
          (latest, at) => latest == null || at.isAfter(latest) ? at : latest,
        );

    // 待你处理：**条目**而不是计数卡。计数由 hero 承担，这里回答「是哪几件」。
    // 同一工作只占一行（有失败轮次优先于任务异常），避免同一件事出现两次。
    //
    // 有 `/me/overview` 时以服务端排好序的**指针条目**为主源：窗口外的事项也
    // 在里面（否则 hero 说「7 件」、列表只列 2 行），排序也跟服务端一致
    // （失败轮次 > 待确认 > 任务异常）。无 overview 时退回窗口内合成。
    final workByGroupId = {for (final work in current) work.group.id: work};
    final confirmById = {for (final item in confirmItems) item.id: item};
    final attention = <({String id, Widget card})>[
      if (overview != null)
        for (final item in overview.attentionItems)
          (
            id: _attentionId(item),
            card: _attentionCard(
              item,
              workByGroupId[item.groupId],
              confirmById[item.confirmationId],
            ),
          )
      else ...[
        for (final (index, item) in confirmItems.indexed)
          (
            id: index == 0 ? 'home-confirmations' : 'inbox-${item.id}',
            card: _OverviewCard(
              icon: Icons.pending_actions_outlined,
              tone: _RowTone.warning,
              title: item.reason,
              pill: (label: '待确认', tone: SpbPillTone.warning),
              detail: groupTitles[item.groupId],
              time: relativeTimeLabel(item.createdAt),
              onTap: () => widget.onOpenConfirmations(item),
            ),
          ),
        for (final work in current)
          if (failedTurnByGroup[work.group.id] case final failure?)
            (
              id: 'failure-${failure.group.id}-${failure.turnId}',
              card: _OverviewCard(
                icon: Icons.error_outline,
                tone: _RowTone.error,
                title: work.group.title,
                pill: (label: '最近一轮失败', tone: SpbPillTone.danger),
                detail: '查看对话',
                // 失败就是失败那一刻：用终态轮次的时间，不借 group.updatedAt
                // （那可能是任何一次改名/归档的时间）。
                time: relativeTimeLabel(
                  widget.turnSummaries?[failure.group.id]?.latestFinishedAt ??
                      work.group.updatedAt,
                ),
                onTap: () =>
                    widget.onOpenTurn?.call(failure.group.id, failure.turnId),
              ),
            )
          else if (work.summary.needsAttention)
            (
              id: 'issue-${work.group.id}',
              card: _workCard(work, WorkDetailSection.tasks),
            ),
      ],
    ];

    // hero：一句结论 + 一个数。先答「要不要我出手」，再答「进展如何」。
    final hasProblem = overview != null
        ? overview.failedTurnCount > 0 || overview.taskIssueCount > 0
        : failedTurns.isNotEmpty || issues.isNotEmpty;
    final _HeroTone heroTone;
    final IconData heroIcon;
    final String heroHeadline;
    final String heroBreakdown;
    VoidCallback? heroAction;
    if (hasProblem) {
      heroTone = _HeroTone.error;
      heroIcon = Icons.error_outline;
      heroHeadline = overview != null
          ? '${overview.attentionTotal} 件事需要你处理'
          : attention.isEmpty
          ? '有任务需要你处理'
          : '${attention.length}${confirmTruncated ? '+' : ''} 件事需要你处理';
      heroBreakdown = [
        if (confirmTotal > 0)
          '$confirmTotal${confirmApproximate ? '+' : ''} 项待确认',
        if (!confirmKnown && overview == null)
          widget.confirmationsUnavailable ? '待确认状态未核实' : '正在读取待确认',
        ...problemParts,
      ].join(' · ');
      heroAction = () => _select(WorkOverviewSection.inbox);
    } else if (confirmTotal > 0) {
      heroTone = _HeroTone.warning;
      heroIcon = Icons.pending_actions_outlined;
      heroHeadline = '$confirmTotal${confirmApproximate ? '+' : ''} 项待确认';
      final firstParts = [
        if (confirmationGroup != null) confirmationGroup.title,
        if ((confirmation?.reason ?? '').trim().isNotEmpty)
          confirmation!.reason.trim(),
      ];
      heroBreakdown = firstParts.isEmpty ? '打开查看待确认事项' : firstParts.join(' · ');
      heroAction = () => widget.onOpenConfirmations(null);
    } else {
      heroTone = _HeroTone.neutral;
      heroIcon = Icons.task_alt;
      if (!confirmKnown) {
        heroHeadline = widget.confirmationsUnavailable ? '待确认状态未核实' : '正在读取待确认';
        heroBreakdown = widget.confirmationsUnavailable ? '稍后刷新重试' : '稍候即可看到待办';
      } else if (worksUnavailable) {
        heroHeadline = '当前没有需要你处理的事';
        heroBreakdown = widget.loadFailed ? '工作列表读取失败，可刷新重试' : '正在读取工作';
      } else {
        heroHeadline = '当前没有需要你处理的事';
        if (overview != null) {
          // 有权威计数时补上参照系（近 7 天完成轮次与上周对比）。
          heroBreakdown = [
            if (latestUpdate != null) '最近更新 ${relativeTimeLabel(latestUpdate)}',
            if (overview.completedCount > 0 || overview.completedDelta != 0)
              '近 ${overview.completedDays} 天完成 ${overview.completedCount} 轮'
                  '${_completedDeltaLabel(overview.completedDelta)}',
            if (latestUpdate == null && overview.completedCount == 0)
              overview.worksTotal == 0
                  ? '暂无当前工作'
                  : '${overview.worksTotal} 个当前工作',
          ].join(' · ');
        } else {
          heroBreakdown = latestUpdate == null
              ? '已加载范围内暂无当前工作'
              : '最近更新 ${relativeTimeLabel(latestUpdate)} · ${current.length} 个当前工作';
        }
      }
    }

    // 指标数字：有 overview 用服务端权威值，否则退回窗口内合成。
    final worksCount = overview?.worksTotal ?? current.length;
    final issueCount = overview?.worksWithIssues ?? problemWorkCount;
    final activeCount = overview?.worksActive ?? activeWorkCount;
    final worksDetailParts = [
      if (activeCount > 0) '$activeCount 项进行中',
      if (overview == null && widget.hasMore) '仅已加载范围',
    ];
    final metrics = [
      _Metric(
        key: const ValueKey('work-overview-stat-works'),
        icon: Icons.flag_outlined,
        label: '当前工作',
        value: worksUnavailable ? '—' : '$worksCount',
        detail: worksUnavailable
            ? (readingWorks ? '正在读取' : '状态未核实')
            : worksDetailParts.isEmpty
            ? '暂无进行中的轮次'
            : worksDetailParts.join(' · '),
        onTap: () => _select(WorkOverviewSection.works),
      ),
      _Metric(
        key: const ValueKey('work-overview-stat-issues'),
        icon: Icons.error_outline,
        label: '失败与阻塞',
        value: worksUnavailable ? '—' : '$issueCount',
        detail: worksUnavailable
            ? (readingWorks ? '正在读取' : '状态未核实')
            : problemParts.isNotEmpty
            ? problemParts.join(' · ')
            : '未发现异常',
        alert: issueCount > 0,
        onTap: () => _select(WorkOverviewSection.issues),
      ),
      _Metric(
        key: const ValueKey('work-overview-stat-files'),
        icon: Icons.folder_outlined,
        label: '交付物',
        value: localFileCount == null ? '—' : '$localFileCount',
        detail: fileSummaryOf == null
            ? '本地同步记录暂不可用'
            : syncedWorkCount == 0
            ? '本地暂无同步记录'
            : '$syncedWorkCount 个工作有本地副本',
        onTap: () => _select(WorkOverviewSection.files),
      ),
    ];

    final previewWorks = current.take(3).toList();
    // 交付物预览只列**有本地副本**的工作：列一堆「暂无」不是预览。
    final fileWorks = fileSummaryOf == null
        ? works
        : works
              .where(
                (work) => (fileSummaryOf(work.group.id)?.fileCount ?? 0) > 0,
              )
              .toList();
    final currentPreview = Column(
      children: [
        _SectionHeading(
          '当前工作',
          onMore: () => _select(WorkOverviewSection.works),
        ),
        if (previewWorks.isEmpty && !widget.loading && !widget.loadFailed)
          const _OverviewNotice('已加载范围内暂无当前工作'),
        for (final (index, work) in previewWorks.indexed)
          _cardRow(
            'preview-work-${work.group.id}',
            index,
            _workCard(work, WorkDetailSection.overview),
          ),
      ],
    );
    final filePreview = Column(
      children: [
        _SectionHeading(
          '交付物',
          moreLabel: '按工作浏览',
          onMore: () => _select(WorkOverviewSection.files),
        ),
        if (fileWorks.isEmpty && !widget.loading && !widget.loadFailed)
          _OverviewNotice(fileSummaryOf == null ? '本地同步记录暂不可用' : '本地暂无同步记录'),
        for (final (index, work) in fileWorks.take(2).indexed)
          _cardRow(
            'preview-file-${work.group.id}',
            index,
            _workCard(work, WorkDetailSection.files),
          ),
      ],
    );
    return PopScope(
      canPop: home,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !home) _select(WorkOverviewSection.home);
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: home
              ? widget.leading
              : BackButton(onPressed: () => _select(WorkOverviewSection.home)),
          title: Text(
            switch (_section) {
              WorkOverviewSection.home => '工作概览',
              WorkOverviewSection.inbox => '待你处理',
              WorkOverviewSection.issues => '异常任务',
              WorkOverviewSection.works => '当前工作',
              WorkOverviewSection.files => '交付物',
              WorkOverviewSection.more => '更多',
            },
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            // 新建对话放在最前：它是这个页面唯一的「从零开始」动作，
            // 与列表页 AppBar 的 ＋ 同一个图标与提示。
            if (home && widget.onCreateConversation != null)
              IconButton(
                key: const ValueKey('work-overview-create'),
                tooltip: '新建对话',
                icon: const Icon(Icons.add),
                onPressed: widget.onCreateConversation,
              ),
            if (home && compact)
              IconButton(
                tooltip: '对话',
                icon: const Icon(Icons.forum_outlined),
                onPressed: widget.onOpenConversations,
              ),
            if (home && !compact)
              TextButton.icon(
                onPressed: widget.onOpenConversations,
                icon: const Icon(Icons.forum_outlined),
                label: const Text('对话'),
              ),
            // 个人助手：不再是页面里的唯一实心按钮（它会抢 hero 的注意力），
            // 收进 AppBar 与「对话」同一档；移动端该入口在抽屉里，这里为 null。
            if (home && widget.onAssistant != null)
              IconButton(
                tooltip: '个人助手',
                icon: const Icon(Icons.smart_toy_outlined),
                onPressed: widget.onAssistant,
              ),
            if (_section != WorkOverviewSection.more)
              IconButton(
                tooltip: '刷新',
                onPressed: widget.loading ? null : _refresh,
                icon: const Icon(Icons.refresh),
              ),
            if (home && widget.moreActions.isNotEmpty)
              IconButton(
                tooltip: '更多',
                icon: const Icon(Icons.more_horiz),
                onPressed: () => _select(WorkOverviewSection.more),
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          // 分区切换只淡入 + 微位移（不重建子树、不做双页 crossfade）；
          // 减少动效时组件自己退化成原样返回。
          child: SpbSharedAxisSwitch(
            index: _section.index,
            child: _section == WorkOverviewSection.more
                ? ListView(
                    padding: SpbSpacing.pagePadding,
                    children: [
                      // 入口归到一张卡里分组，而不是裸 ListTile 平铺。
                      SpbCard.group(
                        child: Column(
                          children: [
                            for (final (index, action)
                                in widget.moreActions.entries.indexed) ...[
                              if (index > 0) const Divider(height: 1),
                              SpbListRow(
                                title: Text(action.key),
                                // 入口带一行已有数据源的计数（如「3 条未读」）：
                                // 不把首屏扩成 8 个卡，也不把用户当搜索引擎。
                                trailing:
                                    switch (widget.moreHints[action.key]) {
                                      final hint? when hint.isNotEmpty => Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            hint,
                                            style:
                                                SpbType.listMeta(
                                                  Theme.of(context).textTheme,
                                                )?.copyWith(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                          ),
                                          const Icon(Icons.chevron_right),
                                        ],
                                      ),
                                      _ => const Icon(Icons.chevron_right),
                                    },
                                onTap: action.value,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  )
                : SpbRefreshIndicator(
                    onRefresh: _refresh,
                    child: CustomScrollView(
                      key: PageStorageKey(_section),
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.symmetric(
                            horizontal: ((width - SpbBreakpoints.medium) / 2)
                                .clamp(SpbSpacing.lg, double.infinity),
                            vertical: SpbSpacing.lg,
                          ),
                          sliver: SliverList.list(
                            children: [
                              // 首屏没有缓存时用骨架占位：布局与实际内容同形，
                              // 数据回来时不整页跳动。
                              if (home && readingWorks)
                                const _OverviewSkeleton()
                              else ...[
                                if (home) ...[
                                  _OverviewHero(
                                    tone: heroTone,
                                    icon: heroIcon,
                                    headline: heroHeadline,
                                    breakdown: heroBreakdown,
                                    onAction: heroAction,
                                  ),
                                  const SizedBox(height: SpbSpacing.md),
                                  _MetricStrip(metrics: metrics),
                                  _ScopeLine(
                                    refreshedAt: _refreshedAt,
                                    generatedAt: overview?.generatedAt,
                                    unavailable: widget.overviewUnavailable,
                                    fromCache: widget.fromCache,
                                    refreshing: widget.loading,
                                  ),
                                ],
                                if (widget.fromCache)
                                  const _OverviewNotice('离线 · 显示已缓存的工作'),
                                if (widget.loadFailed)
                                  const _OverviewNotice('工作列表读取失败，可刷新重试'),
                                if (!home && widget.loading)
                                  const LinearProgressIndicator(),
                                if (home) ...[
                                  // 待你处理只在真有事项时出现：全零时 hero 已经
                                  // 说过「没有需要处理的事」，不再占首屏。
                                  if (attention.isNotEmpty) ...[
                                    _SectionHeading(
                                      '待你处理',
                                      moreLabel: '查看全部待处理',
                                      onMore: () =>
                                          _select(WorkOverviewSection.inbox),
                                    ),
                                    for (final (index, entry)
                                        in attention.take(4).indexed)
                                      _cardRow(entry.id, index, entry.card),
                                  ],
                                  if (width >= SpbBreakpoints.medium)
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(child: currentPreview),
                                        const SizedBox(width: SpbSpacing.xl),
                                        Expanded(child: filePreview),
                                      ],
                                    )
                                  else ...[
                                    currentPreview,
                                    filePreview,
                                  ],
                                ],
                                if (_section == WorkOverviewSection.works) ...[
                                  if (current.isEmpty &&
                                      !widget.loading &&
                                      !widget.loadFailed)
                                    EmptyState(
                                      message: widget.hasMore
                                          ? '已加载范围内暂无当前工作'
                                          : '暂无当前工作',
                                      icon: Icons.flag_outlined,
                                    ),
                                  // 列表只加载了一页，指标却是服务端总数：不写
                                  // 「已加载 30 / 共 40」，用户会以为列表漏了。
                                  if (overview != null &&
                                      overview.worksTotal > current.length)
                                    _OverviewNotice(
                                      '已加载 ${current.length} / 共 ${overview.worksTotal} 个工作',
                                    ),
                                  for (final (index, work) in current.indexed)
                                    _cardRow(
                                      'work-${work.group.id}',
                                      index,
                                      _workCard(
                                        work,
                                        WorkDetailSection.overview,
                                      ),
                                    ),
                                ],
                                if (_section == WorkOverviewSection.inbox) ...[
                                  if (overview != null) ...[
                                    // 有权威计数时，列表就是 hero 那个数的展开：
                                    // 同一份 attention（服务端排序），不再分
                                    // 「待确认」/「失败与阻塞」两段。
                                    _SectionHeading(
                                      overview.attentionTotal == 0
                                          ? '暂无待处理事项'
                                          : '${overview.attentionTotal} 件事需要你处理',
                                      moreLabel: '打开确认列表',
                                      onMore: confirmItems.isEmpty
                                          ? null
                                          : () => widget.onOpenConfirmations(
                                              null,
                                            ),
                                    ),
                                    if (overview.attentionTotal == 0)
                                      const EmptyState(
                                        message: '当前没有需要你处理的事',
                                        icon: Icons.verified_outlined,
                                      ),
                                    for (final (index, entry)
                                        in attention.indexed)
                                      _cardRow(
                                        'inbox-${entry.id}',
                                        index,
                                        entry.card,
                                      ),
                                    if (overview.attentionTruncated &&
                                        overview.attentionTotal >
                                            attention.length)
                                      _OverviewNotice(
                                        '还有 ${overview.attentionTotal - attention.length} 件未列出（共 ${overview.attentionTotal} 件）',
                                      ),
                                  ] else ...[
                                    _SectionHeading(
                                      _confirmationLabel,
                                      moreLabel: '打开确认列表',
                                      onMore: confirmItems.isEmpty
                                          ? null
                                          : () => widget.onOpenConfirmations(
                                              null,
                                            ),
                                    ),
                                    for (final (index, item)
                                        in confirmItems.indexed)
                                      _cardRow(
                                        'inbox-${item.id}',
                                        index,
                                        _OverviewCard(
                                          icon: Icons.pending_actions_outlined,
                                          tone: _RowTone.warning,
                                          title: item.reason,
                                          pill: (
                                            label: '待确认',
                                            tone: SpbPillTone.warning,
                                          ),
                                          detail: groupTitles[item.groupId],
                                          time: relativeTimeLabel(
                                            item.createdAt,
                                          ),
                                          onTap: () =>
                                              widget.onOpenConfirmations(item),
                                        ),
                                      ),
                                    const _SectionHeading('失败与阻塞'),
                                  ],
                                ],
                                if (_section == WorkOverviewSection.issues ||
                                    _section == WorkOverviewSection.inbox) ...[
                                  // 有 overview 时 inbox 已用 attention 列表，
                                  // 这段只在无 overview 的 inbox 与异常任务分区
                                  // 渲染（否则同一批事项会出现两次）。
                                  if (overview == null ||
                                      _section ==
                                          WorkOverviewSection.issues) ...[
                                    if (issues.isEmpty && failedTurns.isEmpty)
                                      EmptyState(
                                        message: _issuesStatus,
                                        icon: Icons.verified_outlined,
                                      ),
                                    if (overview != null &&
                                        overview.worksWithIssues >
                                            problemWorkCount)
                                      _OverviewNotice(
                                        '已加载 $problemWorkCount / 共 ${overview.worksWithIssues} 个有异常的工作',
                                      ),
                                    for (final (index, failure)
                                        in failedTurns.indexed)
                                      _cardRow(
                                        'failure-${failure.group.id}-${failure.turnId}',
                                        index,
                                        _OverviewCard(
                                          icon: Icons.error_outline,
                                          tone: _RowTone.error,
                                          title: failure.group.title,
                                          pill: (
                                            label: '最近一轮失败',
                                            tone: SpbPillTone.danger,
                                          ),
                                          detail: '查看对话',
                                          time: relativeTimeLabel(
                                            widget
                                                    .turnSummaries?[failure
                                                        .group
                                                        .id]
                                                    ?.latestFinishedAt ??
                                                failure.group.updatedAt,
                                          ),
                                          onTap: () => widget.onOpenTurn?.call(
                                            failure.group.id,
                                            failure.turnId,
                                          ),
                                        ),
                                      ),
                                    for (final (index, work) in issues.indexed)
                                      _cardRow(
                                        'issue-${work.group.id}',
                                        index,
                                        _workCard(
                                          work,
                                          WorkDetailSection.tasks,
                                        ),
                                      ),
                                  ],
                                ],
                                if (_section == WorkOverviewSection.files) ...[
                                  if (works.isEmpty &&
                                      !widget.loading &&
                                      !widget.loadFailed)
                                    const EmptyState(
                                      message: '暂无可浏览的工作',
                                      icon: Icons.folder_outlined,
                                    ),
                                  for (final (index, work) in works.indexed)
                                    _cardRow(
                                      'file-${work.group.id}',
                                      index,
                                      _workCard(work, WorkDetailSection.files),
                                    ),
                                ],
                                if (!home && widget.hasMore && !widget.loading)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton(
                                      onPressed: widget.onLoadMore,
                                      child: const Text('加载更多工作'),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  String get _confirmationLabel {
    if (widget.overview case final overview?) {
      final count = overview.confirmationCount;
      return count == 0 ? '暂无待确认事项' : '$count 项待确认';
    }
    final summary = widget.confirmations;
    if (summary == null) {
      return widget.confirmationsUnavailable ? '待确认暂无法核实' : '正在读取待确认';
    }
    final count = summary.displayCount;
    if (summary.isApproximate) return '至少 $count 项待确认';
    return count == 0 ? '暂无待确认事项' : '$count 项待确认';
  }

  String get _issuesStatus {
    if (widget.loading && widget.groups.isEmpty) return '正在读取工作';
    if (widget.loadFailed && widget.groups.isEmpty) return '异常状态暂无法核实';
    if (widget.turnSummaries case final turns?) {
      if (widget.groups.any(
        (group) => !group.isArchived && turns[group.id]?.isVerified != true,
      )) {
        return '已核实范围内未发现失败或阻塞';
      }
    }
    return '已加载工作中未发现失败或阻塞';
  }

  /// 行卡片之间的间距 + 错峰入场。key 按条目 id 固定，刷新不重播。
  Widget _cardRow(String id, int index, Widget card) => Padding(
    key: ValueKey('work-overview-row-$id'),
    padding: const EdgeInsets.only(bottom: SpbSpacing.md),
    child: SpbEntranceFade(index: index, child: card),
  );

  /// 工作行上的状态胶囊：待确认优先于轮次状态，未知/未核实不编造。
  ({String label, SpbPillTone tone})? _workPill(_WorkSummary work) {
    final hasConfirmation =
        (widget.confirmations?.byGroup[work.group.id] ?? 0) > 0;
    if (hasConfirmation) {
      return (label: '待你确认', tone: SpbPillTone.warning);
    }
    final label = groupTurnLabel(
      widget.turnSummaries?[work.group.id],
      archived: work.group.isArchived,
      hasConfirmation: false,
    );
    if (label == null) return null;
    return (
      label: label,
      tone: switch (label) {
        '执行中' || '排队中' || '待处理' => SpbPillTone.emphasized,
        '最近一轮失败' => SpbPillTone.danger,
        '最近一轮已完成' => SpbPillTone.positive,
        '状态未核实' => SpbPillTone.warning,
        _ => SpbPillTone.neutral,
      },
    );
  }

  ({String label, SpbPillTone tone})? _issuePill(_WorkSummary work) {
    if (work.summary.errorCount > 0) {
      return (label: '任务失败', tone: SpbPillTone.danger);
    }
    if (work.summary.blockedCount > 0) {
      return (label: '任务阻塞', tone: SpbPillTone.warning);
    }
    return null;
  }

  String? _workDetail(_WorkSummary work, WorkDetailSection section) {
    switch (section) {
      case WorkDetailSection.overview:
        final summary = widget.turnSummaries?[work.group.id];
        final failedElsewhere =
            summary?.isVerified == true &&
            summary?.latestFinished?.status == GroupTurnStatus.failed &&
            _workPill(work)?.label != '最近一轮失败';
        final parts = [?work.progressLabel, if (failedElsewhere) '最近一轮失败'];
        return parts.isEmpty ? null : parts.join(' · ');
      case WorkDetailSection.tasks:
        return work.issueLabel;
      case WorkDetailSection.files:
        return switch (widget.fileSummaryOf?.call(work.group.id)) {
          final summary? => '本地同步记录 · ${summary.fileCount} 个文件',
          null => widget.fileSummaryOf == null ? '本地同步记录暂不可用' : '本地暂无同步记录',
        };
    }
  }

  Widget _workCard(_WorkSummary work, WorkDetailSection section) =>
      _OverviewCard(
        icon: switch (section) {
          WorkDetailSection.overview => Icons.flag_outlined,
          WorkDetailSection.tasks => Icons.error_outline,
          WorkDetailSection.files => Icons.folder_outlined,
        },
        tone: switch (section) {
          WorkDetailSection.overview => _RowTone.tertiary,
          WorkDetailSection.tasks => _RowTone.error,
          WorkDetailSection.files => _RowTone.brand,
        },
        title: work.group.title,
        pill: switch (section) {
          WorkDetailSection.overview => _workPill(work),
          WorkDetailSection.tasks => _issuePill(work),
          WorkDetailSection.files => null,
        },
        detail: _workDetail(work, section),
        progress: switch (section) {
          WorkDetailSection.overview => switch (work.summary.progress) {
            final progress? when progress.total > 0 => (
              completed: progress.completed,
              total: progress.total,
            ),
            _ => null,
          },
          _ => null,
        },
        time: relativeTimeLabel(work.group.updatedAt),
        onTap: () => widget.onOpenWork(
          work.group,
          section,
          task: section == WorkDetailSection.tasks
              ? work.summary.problemTask
              : null,
        ),
      );

  /// `attention.items` 的稳定行 key（与窗口合成那条路径同形，刷新不重播入场）。
  String _attentionId(MeOverviewAttentionItem item) => switch (item.kind) {
    'failed_turn' => 'failure-${item.groupId}-${item.turnId}',
    'confirmation' => 'confirm-${item.confirmationId}',
    _ => 'issue-${item.groupId}',
  };

  /// 把服务端的**指针条目**渲染成行。
  ///
  /// 富信息能补就补（确认正文/工作进度取窗口内的副本）；窗口外的事只能
  /// 退到指针本身——但不得因此把这一行藏起来，那正是「hero 说 7 件、
  /// 列表只列 2 行」的来源。
  Widget _attentionCard(
    MeOverviewAttentionItem item,
    _WorkSummary? work,
    ChatConfirmation? confirmation,
  ) {
    final at = item.createdAt;
    final groupTitle = item.groupTitle ?? work?.group.title;
    switch (item.kind) {
      case 'failed_turn':
        final turnId = item.turnId ?? '';
        return _OverviewCard(
          icon: Icons.error_outline,
          tone: _RowTone.error,
          title: groupTitle ?? '工作',
          pill: (label: '最近一轮失败', tone: SpbPillTone.danger),
          detail: '查看对话',
          time: at == null ? null : relativeTimeLabel(at),
          onTap: turnId.isEmpty || widget.onOpenTurn == null
              ? null
              : () => widget.onOpenTurn!(item.groupId, turnId),
        );
      case 'confirmation':
        final reason = (confirmation?.reason ?? item.title ?? '').trim();
        final createdAt = at ?? confirmation?.createdAt;
        return _OverviewCard(
          icon: Icons.pending_actions_outlined,
          tone: _RowTone.warning,
          title: reason.isEmpty ? '需要确认' : reason,
          pill: (label: '待确认', tone: SpbPillTone.warning),
          detail: groupTitle,
          time: createdAt == null ? null : relativeTimeLabel(createdAt),
          // 窗口外的那条确认没有完整对象：传 null 打开确认列表，
          // 而不是给一个点不动的行。
          onTap: () => widget.onOpenConfirmations(confirmation),
        );
      default:
        // 任务异常：窗口内有 ChatGroup 时直接复用工作行（带进度与任务定位），
        // 窗口外只给指针。
        if (work != null) return _workCard(work, WorkDetailSection.tasks);
        final parts = [
          if (item.errorCount > 0) '${item.errorCount} 项失败',
          if (item.blockedCount > 0) '${item.blockedCount} 项阻塞',
        ];
        return _OverviewCard(
          icon: Icons.error_outline,
          tone: _RowTone.error,
          title: groupTitle ?? '工作',
          pill: (label: '任务异常', tone: SpbPillTone.danger),
          detail: parts.isEmpty ? null : parts.join(' · '),
          time: at == null ? null : relativeTimeLabel(at),
          onTap: widget.onOpenGroupId == null
              ? null
              : () => widget.onOpenGroupId!(item.groupId),
        );
    }
  }
}
