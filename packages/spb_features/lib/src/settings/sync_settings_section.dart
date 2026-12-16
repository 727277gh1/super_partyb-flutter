import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import '../sync/sync_run_section.dart';
import '../sync/workspace_sync_reviews_section.dart';
import 'downloaded_files_card.dart';
import 'sync_settings_editor.dart';

/// 「全部删除」在清理策略对话框里的哨兵值。
///
/// 用哨兵而非第二个布尔变量：三个选项因此共用同一个 `RadioGroup<int>`，
/// 选中状态只有一处真源，不会出现「天数与全部同时选中」的矛盾态。
const int _pruneAllSentinel = -1;

class SyncSettingsSection extends StatefulWidget {
  const SyncSettingsSection({
    super.key,
    required this.editor,
    required this.executePrune,
    required this.showAutoSync,
    required this.localRootIsDefault,
    this.runSync,
    this.scanDirtyFiles,
    this.uploadChanges,
    this.loadSyncReviews,
    this.resolveSyncReview,
    this.todoChanges,
    this.loadDownloadedFiles,
    this.deleteDownloadedFiles,
    this.onOpenDirectory,
  });
  final SyncSettingsEditor editor;
  final Future<PruneOutcome> Function(PrunePlan) executePrune;
  final LoadDownloadedFiles? loadDownloadedFiles;
  final DeleteDownloadedFiles? deleteDownloadedFiles;
  final Future<bool> Function(String path)? onOpenDirectory;
  final RunSyncAction? runSync;
  final ScanDirtyFilesAction? scanDirtyFiles;
  final UploadChangesAction? uploadChanges;
  final LoadSyncReviewsAction? loadSyncReviews;
  final ResolveSyncReviewAction? resolveSyncReview;
  final Stream<TodoChange>? todoChanges;
  final bool showAutoSync;
  final bool localRootIsDefault;

  @override
  State<SyncSettingsSection> createState() => _SyncSettingsSectionState();
}

class _SyncSettingsSectionState extends State<SyncSettingsSection>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  SyncSettingsEditor get editor => widget.editor;
  bool _pruning = false;

  /// 清理本地目录：选策略 → 预览计划 → 确认 → 执行。
  Future<void> _prune() async {
    final draft = editor.draft;
    if (draft == null || _pruning) return;
    if (!draft.hasLocalRoot) {
      editor.onError('请先选择同步目录');
      return;
    }

    final policy = await _askPrunePolicy();
    if (policy == null || !mounted) return; // 用户取消

    editor.onError(null);

    // ## 为什么「扫描 + 预览 + 确认」期间**不**显示进度
    //
    // 这段是同步的（扫描本地目录 + 纯函数算计划），耗时在毫秒级；而确认对话框
    // 会一直等着用户点，此时转圈既没有信息量，又会让界面看起来「还在忙」。
    // 进度只应该覆盖**真正在执行删除**的那一段。
    try {
      final groups = await editor.scanGroups();
      if (!mounted) return;

      // 计划是纯函数（domain），页面直接算——它只做「哪些有资格删」的规则，
      // 不碰磁盘。
      final plan = buildPrunePlan(groups: groups, policy: policy);
      if (!mounted) return;

      if (plan.isEmpty) {
        editor.onError('没有符合条件的历史数据需要清理');
        return;
      }

      // 删除前必须确认，且文案含具体数量与体积。
      final confirmed = await _confirmPrune(plan);
      if (!mounted || confirmed != true) return;

      setState(() => _pruning = true);
      final outcome = await widget.executePrune(plan);
      if (!mounted) return;
      setState(() => _pruning = false);
      editor.afterPrune(outcome);
    } catch (e) {
      if (!mounted) return;
      setState(() => _pruning = false);
      editor.onError('清理失败：$e');
    }
  }

  /// 询问清理策略。
  ///
  /// ## 为什么用一个 [RadioGroup] 而不是三个 `groupValue`
  ///
  /// `RadioListTile.groupValue` / `onChanged` 在 Flutter 3.32 起已弃用，改由
  /// 祖先 [RadioGroup] 统一持有选中值与回调。用弃用 API 会留下 analyzer 噪音，
  /// 且未来版本会移除。
  ///
  /// 「全部删除」用哨兵值 [_pruneAllSentinel] 表达，这样三个选项共用一个
  /// `RadioGroup<int>`（而不是「天数」与「全部」两个不同类型的选择）。
  Future<PrunePolicy?> _askPrunePolicy() {
    var choice = 30;
    return showDialog<PrunePolicy>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('清理本地文件'),
          // 三个单选行 + 说明文字在窄屏上会顶到按钮；`scrollable` 只滚内容区。
          scrollable: true,
          content: RadioGroup<int>(
            groupValue: choice,
            onChanged: (v) => setDialogState(() => choice = v ?? 30),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const RadioListTile<int>(
                  key: ValueKey('settings-prune-7d'),
                  value: 7,
                  title: Text('删除超过 7 天未更新的对话目录'),
                ),
                const RadioListTile<int>(
                  key: ValueKey('settings-prune-30d'),
                  value: 30,
                  title: Text('删除超过 30 天未更新的对话目录'),
                ),
                const RadioListTile<int>(
                  key: ValueKey('settings-prune-all'),
                  value: _pruneAllSentinel,
                  title: Text('全部删除'),
                ),
                const SizedBox(height: SpbSpacing.sm),
                Text(
                  '只清理 group_id 形状的目录，你自己的文件不会被删除。'
                  '云端副本不受影响，清理后可用「立即同步」重新拉取。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('settings-prune-next'),
              onPressed: () => Navigator.of(context).pop(
                // days = 0 是**显式「全部可删」**语义（见 PruneOlderThanDays）。
                PruneOlderThanDays(
                  days: choice == _pruneAllSentinel ? 0 : choice,
                  nowUnix: nowUnix(),
                ),
              ),
              child: const Text('下一步'),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool?> _confirmPrune(PrunePlan plan) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('确认清理'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(plan.summarize()),
          const SizedBox(height: SpbSpacing.sm),
          Text(
            '此操作不可撤销（云端副本仍在）。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('settings-prune-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('删除'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final draft = editor.draft!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('同步目录', highlight: true),
        _DirectoryCard(
          localRoot: draft.localRoot,
          // 有未保存改动时不标「默认」：那行字描述的是**已保存**的
          // 事实，而用户刚选的新目录还未落盘（且一旦保存就不再是
          // 默认值），标签会在下一帧自相矛盾。
          isDefault: widget.localRootIsDefault && !editor.dirty,
          onPick: editor.chooseDirectory,
          onOpenDirectory:
              widget.onOpenDirectory == null ||
                  draft.localRoot == null ||
                  draft.localRoot!.isEmpty
              ? null
              : () async {
                  final ok = await widget.onOpenDirectory!(draft.localRoot!);
                  if (!context.mounted) return;
                  if (!ok) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('无法打开目录，请检查路径是否存在')),
                    );
                  }
                },
        ),
        const SizedBox(height: SpbSpacing.lg),

        // 常用操作靠近目录；仍只执行已保存设置，草稿不能越过禁用检查。
        if (widget.runSync != null) ...[
          SyncRunSection(
            runSync: widget.runSync!,
            localRoot: draft.localRoot,
            hasUnsavedChanges: editor.dirty,
            scanDirtyFiles: widget.scanDirtyFiles,
            uploadChanges: widget.uploadChanges,
            loadSyncReviews: widget.loadSyncReviews,
            resolveSyncReview: widget.resolveSyncReview,
            todoChanges: widget.todoChanges,
          ),
          const SizedBox(height: SpbSpacing.lg),
        ],
        _SyncChannelsCard(schedulesEnabled: widget.showAutoSync),
        const SizedBox(height: SpbSpacing.lg),

        const SectionTitle('同步范围', highlight: true),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('settings-scope-all'),
                value: draft.scope.allGroups,
                onChanged: editor.setScopeAll,
                title: const Text('全部对话'),
                subtitle: const Text('同步该账号下所有对话的交付物'),
              ),
              if (!draft.scope.allGroups) _buildGroupPicker(draft),
            ],
          ),
        ),
        const SizedBox(height: SpbSpacing.lg),

        const SectionTitle('过滤与范围', highlight: true),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              SwitchListTile(
                key: const ValueKey('settings-include-media'),
                value: draft.filter.includeMedia,
                onChanged: editor.setIncludeMedia,
                title: const Text('同步图片与音视频'),
                subtitle: const Text('默认关闭：生产环境中媒体占交付物体积的绝大多数'),
              ),
              const Divider(height: 1),
              ListTile(
                title: const Text('单文件上限'),
                subtitle: const Text('超过此大小的文件跳过；0 表示不限'),
                trailing: SizedBox(
                  width: 96,
                  child: TextField(
                    key: const ValueKey('settings-max-file-size'),
                    controller: editor.maxSizeController,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textAlign: TextAlign.end,
                    onChanged: editor.setMaxSizeFromField,
                    decoration: const InputDecoration(
                      suffixText: 'MB',
                      isDense: true,
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                title: const Text('拉取范围'),
                subtitle: const Text('只同步最近变动过的交付物；「不限」会拉全部历史'),
                trailing: DropdownButton<int?>(
                  key: const ValueKey('settings-since-days'),
                  value: draft.sinceDays,
                  onChanged: editor.setSinceDays,
                  items: const [
                    DropdownMenuItem(value: null, child: Text('不限')),
                    DropdownMenuItem(value: 7, child: Text('近 7 天')),
                    DropdownMenuItem(value: 30, child: Text('近 30 天')),
                    DropdownMenuItem(value: 90, child: Text('近 90 天')),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: SpbSpacing.lg),

        // 自动同步：仅桌面端渲染（见 [SyncSettingsSection.showAutoSync] 的说明）。
        if (widget.showAutoSync) ...[
          const SectionTitle('自动同步', highlight: true),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                SwitchListTile(
                  key: const ValueKey('settings-auto-sync-on-group-open'),
                  value: draft.auto.onGroupOpen,
                  onChanged: editor.setAutoGroupOpen,
                  title: const Text('进入对话时按需同步'),
                  // 说清「按需」的含义：不是每次进都拉，而是先判定有没有新的。
                  subtitle: const Text('打开对话时先检查该对话有没有新交付物，有才拉取'),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  key: const ValueKey('settings-auto-sync-on-launch'),
                  value: draft.auto.onLaunch,
                  onChanged: editor.setAutoOnLaunch,
                  title: const Text('启动后自动同步一次'),
                  subtitle: const Text('打开应用并完成登录后拉取一轮'),
                ),
                const Divider(height: 1),
                ListTile(
                  title: const Text('周期同步'),
                  subtitle: const Text('应用运行期间每隔一段时间自动拉取一轮'),
                  trailing: DropdownButton<int>(
                    key: const ValueKey('settings-auto-sync-interval'),
                    value: draft.auto.intervalMinutes,
                    onChanged: editor.setAutoInterval,
                    items: const [
                      DropdownMenuItem(value: 0, child: Text('关闭')),
                      DropdownMenuItem(value: 15, child: Text('每 15 分钟')),
                      DropdownMenuItem(value: 30, child: Text('每 30 分钟')),
                      DropdownMenuItem(value: 60, child: Text('每小时')),
                      DropdownMenuItem(value: 180, child: Text('每 3 小时')),
                    ],
                  ),
                ),
                if (draft.auto.isEnabled) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline, size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            // 首次全量同步可能很大（生产实测 5666 条 / 4.7 GB）。
                            // 不说清楚会让用户以为「开了自动同步却卡住」——
                            // 那其实是正在下第一批。
                            '自动同步只从云端拉取到本地（不会上传本地改动）。'
                            '首次同步会拉取全部历史交付物，可能较慢且占用较多流量，'
                            '可用上方「拉取范围」限制。',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: SpbSpacing.lg),
        ],

        const SectionTitle('本地数据', highlight: true),
        _StatsCard(
          stats: editor.stats,
          loading: editor.loadingStats,
          pruning: _pruning,
          canPrune: draft.hasLocalRoot,
          onPrune: _prune,
        ),

        if (widget.loadDownloadedFiles != null &&
            widget.deleteDownloadedFiles != null) ...[
          const SizedBox(height: SpbSpacing.lg),
          const SectionTitle('下载副本', highlight: true),
          DownloadedFilesCard(
            loadFiles: widget.loadDownloadedFiles!,
            deleteFiles: widget.deleteDownloadedFiles!,
          ),
        ],

        const SizedBox(height: SpbSpacing.lg),
      ],
    );
  }

  Widget _buildGroupPicker(SyncSettings draft) {
    if (editor.loadingGroups) {
      return const Padding(
        padding: EdgeInsets.all(SpbSpacing.lg),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (editor.groupsError != null) {
      return ListTile(
        title: Text(editor.groupsError!),
        trailing: TextButton(
          onPressed: editor.ensureGroups,
          child: const Text('重试'),
        ),
      );
    }
    final groups = editor.groups ?? const <ChatGroup>[];
    if (groups.isEmpty) {
      return const ListTile(title: Text('没有可选的对话'));
    }

    return Column(
      children: [
        const Divider(height: 1),
        for (final g in groups)
          CheckboxListTile(
            key: ValueKey('settings-group-${g.id}'),
            value: draft.scope.groupIds.contains(g.id),
            onChanged: (v) => editor.toggleGroup(g.id, v ?? false),
            title: Text(g.title, overflow: TextOverflow.ellipsis),
            subtitle: g.isArchived ? const Text('已归档') : null,
            dense: true,
          ),
      ],
    );
  }
}

/// 交付物同步的「通道地图」。
///
/// ## 为什么需要这张卡
///
/// 下行同步有四条入口（手动 / 启动后一次 / 周期 / 进对话按需），它们共用
/// 同一套目录与过滤配置，又各自有独立的开关。没有一张把它们说清的卡时，
/// 用户只能靠「试」来理解：开了「周期同步」却问「为什么我没点它也在下载」，
/// 或开了自动同步却发现什么都没发生（其实没选目录）。
///
/// ## 为什么把「不会上传」写在地图上
///
/// 四条下行通道**都是单向的**（云端 → 本地），而本地改动只能走「回传改动」
/// 那一条显式通道。这两个方向极易被读成同一件事（「同步」在用户心里通常是
/// 双向的），故单独占一行而不是只写在按钮下方的小字里。
///
/// [schedulesEnabled] 为 false（移动端）时，三条定时通道不列入——它们在
/// 本端根本不会执行（后台定时器会被系统冻结/杀掉，见 §6.42），把它们写
/// 成「可用」是在骗用户。
class _SyncChannelsCard extends StatelessWidget {
  const _SyncChannelsCard({required this.schedulesEnabled});

  /// 本端是否装配了自动同步排程器（仅桌面端）。
  final bool schedulesEnabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      key: const ValueKey('settings-sync-channels'),
      child: ExpansionTile(
        title: const Text('同步方式说明'),
        subtitle: Text(schedulesEnabled ? '支持手动和自动下载' : '本设备仅支持手动下载'),
        childrenPadding: SpbSpacing.cardPadding,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            schedulesEnabled
                ? '可立即同步，也可设置启动时、定时或进入对话时检查更新。所有下载共用本页的目录、范围与过滤设置。'
                : '点击「立即同步」下载交付物。移动端不在后台定时下载，请在需要时打开应用同步。',
            style: textTheme.bodyMedium,
          ),
          const SizedBox(height: SpbSpacing.sm),
          Text(
            '下载不会上传本地修改。需要交给 Agent 的改动，请先扫描并勾选文件，再选择「回传改动」。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 同步目录卡片。
class _DirectoryCard extends StatelessWidget {
  const _DirectoryCard({
    required this.localRoot,
    required this.onPick,
    this.isDefault = false,
    this.onOpenDirectory,
  });

  final String? localRoot;
  final VoidCallback onPick;

  /// 目录是否为应用给的**默认值**（而非用户选过的）。
  ///
  /// 为 `true` 时在路径下方加一行「默认，可修改」：没有它，用户无法区分
  /// 「这条路径是我配的」与「应用替我挑的」——而两者的心理预期不同
  /// （前者不该动，后者可以换）。
  final bool isDefault;

  /// 打开目录回调（null = 不展示「打开目录」按钮）。桌面端注入。
  final Future<void> Function()? onOpenDirectory;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final hasRoot = localRoot != null && localRoot!.trim().isNotEmpty;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: SpbSpacing.cardPadding,
        child: Row(
          children: [
            Icon(
              hasRoot ? Icons.folder_outlined : Icons.folder_off_outlined,
              color: hasRoot ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: SpbSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hasRoot ? localRoot! : '尚未选择（点右侧按钮选择）',
                    key: const ValueKey('settings-local-root'),
                    style: textTheme.bodyMedium?.copyWith(
                      color: hasRoot ? null : scheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 2,
                  ),
                  if (hasRoot && isDefault) ...[
                    const SizedBox(height: SpbSpacing.xxs),
                    Text(
                      '默认，可修改',
                      key: const ValueKey('settings-local-root-default'),
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: SpbSpacing.xxs),
                  Text(
                    // 「换目录会重置同步记录」必须写在用户能看到的地方：
                    // 否则他会以为同步出错了（明明同步过，怎么又要重下）。
                    // 「点保存才生效」同样必须写：本页现在直接带「立即同步」
                    // 按钮，不提醒的话用户会拿未保存的新目录去跑一轮。
                    '选择后需点右上角「保存」才生效；更换目录会重置同步记录'
                    '（已下载的文件不会自动迁移）',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: SpbSpacing.sm),
            TextButton(
              key: const ValueKey('settings-pick-directory'),
              onPressed: onPick,
              child: const Text('选择目录'),
            ),
            if (onOpenDirectory != null)
              TextButton.icon(
                key: const ValueKey('settings-open-directory'),
                onPressed: onOpenDirectory,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('打开目录'),
              ),
          ],
        ),
      ),
    );
  }
}

/// 本地统计 + 清理入口。
class _StatsCard extends StatelessWidget {
  const _StatsCard({
    required this.stats,
    required this.loading,
    required this.pruning,
    required this.canPrune,
    required this.onPrune,
  });

  final LocalSyncStats? stats;
  final bool loading;
  final bool pruning;
  final bool canPrune;
  final VoidCallback onPrune;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final s = stats;

    return Card(
      key: const ValueKey('settings-stats'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: SpbSpacing.cardPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: SpbSpacing.sm),
                child: LinearProgressIndicator(),
              )
            else if (s == null || s.isEmpty)
              Text('本地还没有同步过数据', style: textTheme.bodyMedium)
            else
              Wrap(
                spacing: SpbSpacing.lg,
                runSpacing: SpbSpacing.sm,
                children: [
                  Text('${s.groupCount} 个对话目录', style: textTheme.bodyMedium),
                  Text('${s.fileCount} 个文件', style: textTheme.bodyMedium),
                  Text(humanBytes(s.totalBytes), style: textTheme.bodyMedium),
                ],
              ),
            const SizedBox(height: SpbSpacing.md),
            OutlinedButton.icon(
              key: const ValueKey('settings-prune'),
              onPressed: (!canPrune || pruning) ? null : onPrune,
              icon: pruning
                  ? const SizedBox(
                      width: SpbSpacing.lg,
                      height: SpbSpacing.lg,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cleaning_services_outlined),
              label: Text(pruning ? '清理中…' : '清理本地文件'),
            ),
          ],
        ),
      ),
    );
  }
}
