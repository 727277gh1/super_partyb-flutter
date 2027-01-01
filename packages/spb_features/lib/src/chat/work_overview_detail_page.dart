part of 'work_overview_page.dart';

/// 同一工作的只读摘要与任务使用同一份目标快照。
class WorkOverviewDetailPage extends StatefulWidget {
  const WorkOverviewDetailPage({
    super.key,
    required this.group,
    required this.initialSection,
    required this.onOpenConversation,
    required this.deliverablesBuilder,
    this.taskId,
    this.goalId,
    this.onReload,
    this.confirmations,
    this.confirmationsUnavailable = false,
    this.onOpenConfirmations,
    this.localFiles,
    this.loadLatestTurn,
    this.onOpenTurn,
    this.generatedAt,
  });

  final ChatGroup group;
  final WorkDetailSection initialSection;
  final VoidCallback onOpenConversation;
  final WidgetBuilder deliverablesBuilder;
  final String? taskId;
  final String? goalId;
  final Future<void> Function()? onReload;
  final PendingConfirmationSummary? confirmations;
  final bool confirmationsUnavailable;
  final VoidCallback? onOpenConfirmations;
  final GroupFileSummary? localFiles;
  final Future<ChatTurn?> Function()? loadLatestTurn;
  final ValueChanged<String>? onOpenTurn;

  /// 概览聚合的 `generated_at`：详情页与概览页写同一个「数据截至」。
  /// 为 null 时不渲染口径行（没有聚合就没有这句话可说）。
  final DateTime? generatedAt;

  @override
  State<WorkOverviewDetailPage> createState() => _WorkOverviewDetailPageState();
}

class _WorkOverviewDetailPageState extends State<WorkOverviewDetailPage> {
  late WorkDetailSection _section = widget.initialSection;
  Future<ChatTurn?>? _latestTurn;

  @override
  void initState() {
    super.initState();
    if (_section == WorkDetailSection.overview) {
      _latestTurn = widget.loadLatestTurn?.call();
    }
  }

  @override
  void didUpdateWidget(WorkOverviewDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group.id != widget.group.id ||
        oldWidget.initialSection != widget.initialSection ||
        oldWidget.taskId != widget.taskId) {
      _section = widget.initialSection;
      if (oldWidget.group.id != widget.group.id) _latestTurn = null;
      if (_section == WorkDetailSection.overview) {
        _latestTurn ??= widget.loadLatestTurn?.call();
      }
    }
  }

  void _selectSection(WorkDetailSection section) => setState(() {
    _section = section;
    if (section == WorkDetailSection.overview) {
      _latestTurn ??= widget.loadLatestTurn?.call();
    }
  });

  /// 详情页的行卡：带间距与错峰入场（与概览页同一套语言）。
  Widget _detailCard(int index, Widget card) => Padding(
    padding: const EdgeInsets.only(bottom: SpbSpacing.md),
    child: SpbEntranceFade(index: index, child: card),
  );

  @override
  Widget build(BuildContext context) {
    final snapshot = GoalSnapshot.fromJson(
      widget.group.currentGoal ?? const {},
    );
    final work = _WorkSummary(widget.group, snapshot);
    final confirmations = widget.confirmations;
    final count = confirmations?.byGroup[widget.group.id] ?? 0;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.group.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: SpbBreakpoints.medium),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: SpbSpacing.pagePadding,
                  child: Wrap(
                    spacing: SpbSpacing.sm,
                    children: [
                      for (final (section, label) in const [
                        (WorkDetailSection.overview, '概览'),
                        (WorkDetailSection.tasks, '任务'),
                        (WorkDetailSection.files, '交付物'),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: _section == section,
                          onSelected: (_) => _selectSection(section),
                        ),
                      TextButton(
                        onPressed: widget.onOpenConversation,
                        child: const Text('对话'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: switch (_section) {
                    WorkDetailSection.overview => ListView(
                      padding: SpbSpacing.pagePadding,
                      children: [
                        if (widget.generatedAt != null)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: SpbSpacing.sm,
                            ),
                            child: _ScopeLine(
                              refreshedAt: null,
                              generatedAt: widget.generatedAt,
                              fromCache: false,
                              refreshing: false,
                            ),
                          ),
                        if ((snapshot.goal?.goalText ?? widget.group.goal ?? '')
                            .trim()
                            .isNotEmpty) ...[
                          Text(
                            snapshot.goal?.goalText ?? widget.group.goal ?? '',
                          ),
                          const SizedBox(height: SpbSpacing.md),
                        ],
                        if (_latestTurn case final latest?) ...[
                          _LatestWorkTurn(
                            latest: latest,
                            onOpenTurn: widget.onOpenTurn,
                            onRetry: () => setState(
                              () => _latestTurn = widget.loadLatestTurn?.call(),
                            ),
                          ),
                          const SizedBox(height: SpbSpacing.sm),
                        ],
                        _detailCard(
                          0,
                          _OverviewCard(
                            icon: Icons.flag_outlined,
                            tone: _RowTone.tertiary,
                            title: '任务清单',
                            detail: work.progressLabel,
                            progress: switch (work.summary.progress) {
                              final progress? when progress.total > 0 => (
                                completed: progress.completed,
                                total: progress.total,
                              ),
                              _ => null,
                            },
                            onTap: () =>
                                _selectSection(WorkDetailSection.tasks),
                          ),
                        ),
                        if (widget.onOpenConfirmations case final open?)
                          _detailCard(
                            1,
                            _OverviewCard(
                              icon: Icons.pending_actions_outlined,
                              tone: _RowTone.warning,
                              title: '本工作待确认',
                              pill: count > 0
                                  ? (
                                      label:
                                          '${confirmations?.isTruncated == true ? '至少 ' : ''}$count 项',
                                      tone: SpbPillTone.warning,
                                    )
                                  : null,
                              detail: switch (confirmations) {
                                null when widget.confirmationsUnavailable =>
                                  '待确认状态暂无法核实',
                                null => '正在读取待确认',
                                _
                                    when count == 0 &&
                                        confirmations.isTruncated =>
                                  '当前查询内暂无匹配事项',
                                _ when count == 0 => '暂无待确认事项',
                                _ => null,
                              },
                              onTap: open,
                            ),
                          ),
                        _detailCard(
                          2,
                          _OverviewCard(
                            icon: Icons.folder_outlined,
                            tone: _RowTone.brand,
                            title: '查看工作文件',
                            detail: widget.localFiles == null
                                ? null
                                : '本地同步记录 · ${widget.localFiles!.fileCount} 个文件',
                            onTap: () =>
                                _selectSection(WorkDetailSection.files),
                          ),
                        ),
                      ],
                    ),
                    WorkDetailSection.tasks => GoalTasksPanel(
                      snapshot: snapshot,
                      onReload: widget.onReload,
                      onOpenProblemConversation: widget.onOpenConversation,
                      focusTaskId: widget.goalId == snapshot.goal?.id
                          ? widget.taskId
                          : null,
                    ),
                    WorkDetailSection.files => Builder(
                      builder: widget.deliverablesBuilder,
                    ),
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
