import 'dart:async';

import 'package:flutter/material.dart';

import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

/// 拉取待确认同步项（跨 group 聚合）。null = 不展示本区块。
typedef LoadSyncReviewsAction = Future<WorkspaceSyncReviewsSnapshot> Function();

/// 处理一条待确认项（「同步」或「忽略」）。
typedef ResolveSyncReviewAction = Future<void> Function(
  WorkspaceSyncReviewEntry entry,
  WorkspaceSyncReviewAction action,
);

/// groupsync **待确认同步项**区块（设置页「交付物同步」标签内）。
///
/// ## 它解决的是什么
///
/// 服务端的文件同步 worker 在派发上传前会按目录/文件统计，命中上限就**不上传**
/// 并把集合挂起（单文件超 10 MiB、单目录超 500 个或 100 MiB、短时突增超 200 个，
/// 均可由部署覆盖）。挂起期间这些文件不进 UFS，**下行同步也永远拉不到**。
///
/// 用户的症状是「我让 agent 生成的报告没出现在交付物里」，而界面上原本没有任何
/// 东西解释这件事——本区块就是那个解释 + 处理入口（对齐 webapp 的
/// `WorkspaceSyncReviews`）。
///
/// ## 为什么只能轮询
///
/// 服务端不为挂起/解除 emit 任何 SSE 事件（`chatbus/catalog.go` 里没有对应事件），
/// webapp 也是 15 秒轮询。故本组件自带 [pollInterval] 定时器，页面关闭（dispose）
/// 即停。
///
/// ## 为什么不复用确认卡（`confirmation_required`）
///
/// 那是 agent 侧「要不要继续跑」的确认卡（`chat_confirmations` + SSE + 过期 TTL）。
/// 本区块是**文件同步 worker** 的挂起队列，端点、数据表、处理动作都不同，
/// 混用会让用户以为「确认继续」就能放行文件。
///
/// ## 空态就是**什么都不显示**
///
/// 没有待确认项时整块返回 [SizedBox.shrink]（与 webapp 一致）。理由：这是异常
/// 路径的解释，常态下占一块屏幕只会让「同步设置」页面变长，用户还得读一段
/// 永远不生效的说明。
class WorkspaceSyncReviewsSection extends StatefulWidget {
  const WorkspaceSyncReviewsSection({
    super.key,
    required this.load,
    required this.resolve,
    this.pollInterval = const Duration(seconds: 15),
  });

  /// 拉取聚合后的待确认项。
  final LoadSyncReviewsAction load;

  /// 处理一条（服务端拒绝时抛 [SpbError]）。
  final ResolveSyncReviewAction resolve;

  /// 轮询间隔。`Duration.zero` 表示不轮询（只在挂载时取一次）。
  ///
  /// 可缩短/关闭是为了无头测试：真实间隔下 widget test 要么等待 15 秒，
  /// 要么留下未完成的定时器。
  final Duration pollInterval;

  @override
  State<WorkspaceSyncReviewsSection> createState() =>
      _WorkspaceSyncReviewsSectionState();
}

class _WorkspaceSyncReviewsSectionState
    extends State<WorkspaceSyncReviewsSection> {
  WorkspaceSyncReviewsSnapshot? _snapshot;
  String? _error;
  Timer? _timer;

  /// 正在处理的那一条（挂起项 id）→ 按 id 禁用按钮，防重复点击。
  String? _busyId;

  /// 一次性结果提示（成功 / 已刷新）。
  String? _notice;

  /// 单飞：轮询与手动刷新可能同时触发，复用同一份在途 Future。
  Future<void>? _inFlight;

  /// 列表展开上限（与 webapp 的 10 条一致）。
  int _visible = 10;

  static const int _pageSize = 10;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _startPolling();
  }

  @override
  void didUpdateWidget(WorkspaceSyncReviewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 轮询间隔被换掉（或从「不轮询」改成有间隔）时重建定时器。
    if (oldWidget.pollInterval != widget.pollInterval) {
      _timer?.cancel();
      _timer = null;
      _startPolling();
    }
  }

  void _startPolling() {
    if (widget.pollInterval <= Duration.zero) return;
    _timer = Timer.periodic(widget.pollInterval, (_) {
      unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  /// 拉取一份新快照。
  ///
  /// [silent] 为 true 时（轮询）失败**不清空**已有列表：一次网关抖动不该让
  /// 用户眼前那份「待确认项」凭空消失，否则他可能以为文件已经被处理了。
  Future<void> _refresh() {
    return _inFlight ??= () async {
      try {
        final snapshot = await widget.load();
        if (!mounted) return;
        setState(() {
          _snapshot = snapshot;
          _error = null;
          if (snapshot.entries.length < _visible) {
            _visible = snapshot.entries.length;
          }
        });
      } on SpbError catch (e) {
        if (!mounted) return;
        setState(() => _error = e.message);
      } catch (e) {
        if (!mounted) return;
        setState(() => _error = '待确认项加载失败：$e');
      } finally {
        _inFlight = null;
      }
    }();
  }

  Future<void> _handleResolve(
    WorkspaceSyncReviewEntry entry,
    WorkspaceSyncReviewAction action,
  ) async {
    if (_busyId != null) return;
    setState(() {
      _busyId = entry.review.id;
      _notice = null;
      _error = null;
    });

    try {
      await widget.resolve(entry, action);
      if (!mounted) return;
      setState(() {
        _busyId = null;
        // 「同步」的文案**不能**说「已下载」：确认只是批准上传，文件还要等
        // worker 上传完 + 下一轮同步才下来（与回传侧的措辞同一理由）。
        // 「忽略」也不说「已删除」：服务端只是写进基线，文件仍在 workspace。
        _notice = action == WorkspaceSyncReviewAction.sync
            ? '已确认同步，文件会在下一轮同步后出现在本地'
            : '已忽略，这些文件不再提示（仍留在工作区）';
      });
    } on HttpError catch (e) {
      if (!mounted) return;
      if (e.isConflict) {
        // 409 = 这份快照已经变了（用户看列表期间 agent 又写了新文件）。
        // 重试同一份列表只会继续 409，故刷新后让用户按新的集合重新决定。
        setState(() {
          _busyId = null;
          _notice = '待处理项已变化，已刷新列表，请重新确认';
        });
      } else {
        setState(() {
          _busyId = null;
          _error = e.message;
        });
      }
    } on SpbError catch (e) {
      if (!mounted) return;
      setState(() {
        _busyId = null;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busyId = null;
        _error = '处理失败：$e';
      });
    }
    // 失败分支**不刷新**：服务端状态没变（503 未启用 / 网络抖动），刷新只会
    // 用同样的列表盖掉刚设的 `_error`，用户看到的是一闪而过的错误。
    if (mounted && _error == null) await _refresh();
  }

  String _pathLabel(WorkspaceSyncReview review) =>
      // 服务端用 `.` 表示 workspace 根（目录级挂起最常见的情形：一次新增了
      // 几百个文件）。直接显示 `.` 会让用户以为是个错值。
      review.path.isEmpty || review.path == '.' ? '工作区根目录' : review.path;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final snapshot = _snapshot;
    final entries = snapshot?.entries ?? const <WorkspaceSyncReviewEntry>[];

    // 加载失败且手里什么都没有 → 只给错误（带重试）。
    if (snapshot == null) {
      final error = _error;
      if (error == null) return const SizedBox.shrink();
      return ErrorBanner(
        key: const ValueKey('sync-reviews-error'),
        message: error,
        onRetry: () => unawaited(_refresh()),
      );
    }

    // 常态（含「服务端未启用 groupsync」与「没有待确认项」）：整块不显示。
    if (entries.isEmpty && _error == null && _notice == null) {
      return const SizedBox.shrink();
    }

    final shown = entries.take(_visible).toList(growable: false);

    return Card(
      key: const ValueKey('sync-reviews-card'),
      margin: EdgeInsets.zero,
      color: scheme.secondaryContainer,
      child: Padding(
        padding: SpbSpacing.cardPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  Icons.pending_actions_outlined,
                  size: SpbSpacing.lg,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: SpbSpacing.sm),
                Expanded(
                  child: Text(
                    '待确认的同步项（${entries.length}）',
                    style: textTheme.titleSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('sync-reviews-refresh'),
                  onPressed: _busyId == null
                      ? () => unawaited(_refresh())
                      : null,
                  child: const Text('刷新'),
                ),
              ],
            ),
            const SizedBox(height: SpbSpacing.xs),
            Text(
              // 说清「为什么没同步」与「确认之后会发生什么」，否则用户只会看到
              // 一堆文件名与两个按钮。
              '这些文件因体积或数量超过服务端上限，被暂缓上传到云端，'
              '所以本地同步里看不到它们。确认后会重新上传，忽略则不再提示。',
              key: const ValueKey('sync-reviews-description'),
              style: SpbType.listMeta(textTheme)
                  ?.copyWith(color: scheme.onSecondaryContainer),
            ),
            if (snapshot.failedGroups > 0) ...[
              const SizedBox(height: SpbSpacing.xs),
              Text(
                // 如实说明覆盖不全：某些对话的待确认项这次没查到，别让用户以为
                // 「列表为空 = 没有待确认项」。
                '另有 ${snapshot.failedGroups} 个对话的待确认项查询失败，下次刷新会重试。',
                key: const ValueKey('sync-reviews-partial'),
                style: SpbType.listMeta(textTheme)
                    ?.copyWith(color: scheme.error),
              ),
            ],
            for (final entry in shown) ...[
              const SizedBox(height: SpbSpacing.sm),
              _ReviewItem(
                entry: entry,
                pathLabel: _pathLabel(entry.review),
                busy: _busyId == entry.review.id,
                disabled: _busyId != null && _busyId != entry.review.id,
                onResolve: (action) => unawaited(_handleResolve(entry, action)),
              ),
            ],
            if (entries.length > _visible) ...[
              const SizedBox(height: SpbSpacing.xs),
              TextButton(
                key: const ValueKey('sync-reviews-more'),
                onPressed: () => setState(() => _visible += _pageSize),
                child: Text('显示更多（还剩 ${entries.length - _visible}）'),
              ),
            ],
            if (_notice != null) ...[
              const SizedBox(height: SpbSpacing.sm),
              Text(
                _notice!,
                key: const ValueKey('sync-reviews-notice'),
                style: SpbType.listMeta(textTheme)
                    ?.copyWith(color: scheme.onSecondaryContainer),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: SpbSpacing.sm),
              Text(
                // 轮询失败时保留旧列表（见 _refresh），故错误只是一行附注。
                _error!,
                key: const ValueKey('sync-reviews-inline-error'),
                style: SpbType.listMeta(textTheme)
                    ?.copyWith(color: scheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 单条待确认项。
class _ReviewItem extends StatelessWidget {
  const _ReviewItem({
    required this.entry,
    required this.pathLabel,
    required this.busy,
    required this.disabled,
    required this.onResolve,
  });

  final WorkspaceSyncReviewEntry entry;
  final String pathLabel;
  final bool busy;
  final bool disabled;
  final void Function(WorkspaceSyncReviewAction action) onResolve;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final review = entry.review;
    final id = review.id;

    return Column(
      key: ValueKey('sync-review-$id'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (entry.groupTitle.isNotEmpty)
          Text(
            entry.groupTitle,
            key: ValueKey('sync-review-group-$id'),
            style: SpbType.listMeta(textTheme)?.copyWith(
              color: scheme.onSecondaryContainer.withValues(alpha: 0.8),
            ),
          ),
        // SelectableText：路径可能很长且用户要复制去文件管理器/对话里核对。
        SelectableText(
          pathLabel,
          style: SpbType.body(textTheme)
              ?.copyWith(color: scheme.onSecondaryContainer),
        ),
        Text(
          review.reason.label,
          key: ValueKey('sync-review-reason-$id'),
          style: SpbType.listMeta(textTheme)
              ?.copyWith(color: scheme.onSecondaryContainer),
        ),
        Text(
          // 体积与数量同 webapp 口径（MB 一位小数）：两端对同一份数据的描述
          // 必须一致，否则用户会以为看到的是两件事。
          '${review.fileCount} 个文件 · ${review.totalMegabytes} MB',
          key: ValueKey('sync-review-summary-$id'),
          style: SpbType.listMeta(textTheme)
              ?.copyWith(color: scheme.onSecondaryContainer),
        ),
        if (review.directory)
          for (final sample in review.samples)
            Text(
              sample,
              style: SpbType.listMeta(textTheme)?.copyWith(
                color: scheme.onSecondaryContainer.withValues(alpha: 0.7),
              ),
            ),
        const SizedBox(height: SpbSpacing.xs),
        Row(
          children: [
            FilledButton.tonal(
              key: ValueKey('sync-review-sync-$id'),
              onPressed: busy || disabled
                  ? null
                  : () => onResolve(WorkspaceSyncReviewAction.sync),
              child: busy
                  ? const SizedBox(
                      width: SpbSpacing.md,
                      height: SpbSpacing.md,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('同步'),
            ),
            const SizedBox(width: SpbSpacing.sm),
            TextButton(
              key: ValueKey('sync-review-ignore-$id'),
              // 忽略是「不再提示」而非删除，故不做二次确认：服务端可逆的语义
              // （文件仍在工作区，只是写进基线）。真正不可逆的是「同步」覆盖
              // 远端，而那条路径的不可逆性由 worker 的上限阈值保护。
              onPressed: busy || disabled
                  ? null
                  : () => onResolve(WorkspaceSyncReviewAction.ignore),
              child: const Text('忽略'),
            ),
          ],
        ),
        const Divider(height: SpbSpacing.lg),
      ],
    );
  }
}
