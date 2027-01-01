part of 'work_overview_page.dart';

class _LatestWorkTurn extends StatelessWidget {
  const _LatestWorkTurn({
    required this.latest,
    required this.onOpenTurn,
    required this.onRetry,
  });

  final Future<ChatTurn?> latest;
  final ValueChanged<String>? onOpenTurn;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => FutureBuilder<ChatTurn?>(
    future: latest,
    builder: (context, snapshot) {
      final turn = snapshot.data;
      final status = GroupTurnStatus.parse(turn?.status);
      final label = switch (status) {
        GroupTurnStatus.running => '执行中',
        GroupTurnStatus.queued => '排队中',
        GroupTurnStatus.pending => '待处理',
        GroupTurnStatus.completed => '已完成',
        GroupTurnStatus.failed => '失败',
        GroupTurnStatus.cancelled => '已取消',
        null when snapshot.connectionState != ConnectionState.done => '正在核实',
        null when snapshot.hasError || turn != null => '状态未核实',
        null => '暂无轮次',
      };
      return SpbListRow(
        leading: const Icon(Icons.forum_outlined),
        title: Text('最近一轮 · $label'),
        onTap: switch (turn) {
          final item? when item.id.isNotEmpty && onOpenTurn != null =>
            () => onOpenTurn!(item.id),
          _ => null,
        },
        trailing: snapshot.hasError
            ? IconButton(
                tooltip: '重试核实轮次',
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
              )
            : null,
      );
    },
  );
}

/// hero 的语气：只有「要你出手 / 要你确认 / 没事」三档。
enum _HeroTone { error, warning, neutral }

/// 概览首屏的状态条：一句结论 + 一个数，回答「现在要不要我出手」。
///
/// 5 秒测试的落点：标题就是结论，不需要用户自己从四张卡里加总。
class _OverviewHero extends StatelessWidget {
  const _OverviewHero({
    required this.tone,
    required this.icon,
    required this.headline,
    required this.breakdown,
    this.onAction,
  });

  final _HeroTone tone;
  final IconData icon;
  final String headline;
  final String breakdown;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = SpbStatusColors.of(context);
    final (Color background, Color foreground) = switch (tone) {
      _HeroTone.error => (scheme.errorContainer, scheme.onErrorContainer),
      _HeroTone.warning => (status.warningContainer, status.onWarningContainer),
      _HeroTone.neutral => (scheme.surfaceContainerHighest, scheme.onSurface),
    };
    final texts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          headline,
          style: SpbType.cardTitle(theme.textTheme)
              ?.copyWith(color: foreground),
        ),
        const SizedBox(height: SpbSpacing.xxs),
        Text(
          breakdown,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: SpbType.listMeta(theme.textTheme)?.copyWith(color: foreground),
        ),
      ],
    );
    final action = onAction == null
        ? null
        : FilledButton.tonal(
            key: const ValueKey('work-overview-hero-action'),
            onPressed: onAction,
            child: const Text('去处理'),
          );
    return Semantics(
      container: true,
      label: '$headline。$breakdown',
      child: SpbCard(
        key: const ValueKey('work-overview-hero'),
        color: background,
        child: Padding(
          padding: SpbSpacing.cardPadding,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 窄屏（大字号 / 320dp）把按钮落到文字下方，别和标题抢宽度。
              final narrow = constraints.maxWidth < 360;
              final heading = Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(icon, size: SpbIconSize.standalone, color: foreground),
                  const SizedBox(width: SpbSpacing.md),
                  Expanded(child: ExcludeSemantics(child: texts)),
                ],
              );
              if (action == null) return heading;
              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    heading,
                    const SizedBox(height: SpbSpacing.sm),
                    Align(alignment: Alignment.centerLeft, child: action),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: heading),
                  const SizedBox(width: SpbSpacing.sm),
                  action,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 一条指标：数字 + 标签 + 一行口径说明。
class _Metric {
  const _Metric({
    required this.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.detail,
    required this.onTap,
    this.alert = false,
  });

  final Key key;
  final IconData icon;
  final String label;
  final String value;
  final String detail;
  final VoidCallback onTap;

  /// 只在异常时给语义色（`errorContainer`）；其余一律中性，不做装饰配色。
  final bool alert;
}

/// 指标条：宽屏三列并排，窄屏纵向三行（大字号下数值不被挤断）。
class _MetricStrip extends StatelessWidget {
  const _MetricStrip({required this.metrics});

  final List<_Metric> metrics;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final narrow =
          constraints.maxWidth < 420 ||
          MediaQuery.textScalerOf(context).scale(1) > 1.3;
      if (narrow) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, metric) in metrics.indexed) ...[
              if (index > 0) const SizedBox(height: SpbSpacing.sm),
              _MetricCard(metric: metric, horizontal: true),
            ],
          ],
        );
      }
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, metric) in metrics.indexed) ...[
              if (index > 0) const SizedBox(width: SpbSpacing.md),
              Expanded(child: _MetricCard(metric: metric)),
            ],
          ],
        ),
      );
    },
  );
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.metric, this.horizontal = false});

  final _Metric metric;
  final bool horizontal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final background = metric.alert ? scheme.errorContainer : null;
    final foreground = metric.alert
        ? scheme.onErrorContainer
        : scheme.onSurface;
    final muted = metric.alert
        ? scheme.onErrorContainer
        : scheme.onSurfaceVariant;

    final value = Text(
      metric.value,
      style: SpbType.numeric(
        textTheme,
        base: textTheme.headlineSmall,
      )?.copyWith(color: foreground, fontWeight: FontWeight.w600),
    );
    final label = Text(
      metric.label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: SpbType.rowTitle(textTheme)?.copyWith(color: foreground),
    );
    final detail = Text(
      metric.detail,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: SpbType.listMeta(textTheme)?.copyWith(color: muted),
    );

    return SpbCard(
      key: metric.key,
      color: background,
      onTap: metric.onTap,
      child: Padding(
        padding: SpbSpacing.cardPadding,
        child: Semantics(
          // 读屏顺序按「标签 → 数值 → 口径」，而不是视觉顺序（数值在前）。
          label: '${metric.label} ${metric.value}，${metric.detail}',
          child: ExcludeSemantics(
            child: horizontal
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            label,
                            const SizedBox(height: SpbSpacing.xxs),
                            detail,
                          ],
                        ),
                      ),
                      const SizedBox(width: SpbSpacing.md),
                      value,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Icon(
                            metric.icon,
                            size: SpbIconSize.list,
                            color: muted,
                          ),
                          const SizedBox(width: SpbSpacing.xs),
                          Expanded(child: label),
                        ],
                      ),
                      const SizedBox(height: SpbSpacing.sm),
                      value,
                      const SizedBox(height: SpbSpacing.xxs),
                      detail,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// 统计口径与新鲜度：数字是窗口内的，得说清楚窗口有多大、什么时候取的。
class _ScopeLine extends StatelessWidget {
  const _ScopeLine({
    required this.refreshedAt,
    required this.fromCache,
    required this.refreshing,
    this.generatedAt,
    this.unavailable = false,
  });

  final DateTime? refreshedAt;
  final bool fromCache;
  final bool refreshing;

  /// `/me/overview` 的 `generated_at`：计数由服务端汇总时的口径锚点。
  /// 为 null 时退回窗口口径（「统计范围 最近 30 天 · 最多 200 条」）。
  final DateTime? generatedAt;

  /// 聚合请求失败（不是旧服务端 404）：数字这一刻不可信，得说出来，
  /// 而不是默默退回窗口口径让用户以为那是全部。
  final bool unavailable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final parts = [
      if (generatedAt != null) ...[
        '计数由服务端汇总',
        '数据截至 ${relativeTimeLabel(generatedAt!)}',
      ] else ...[
        if (unavailable) '计数未核实',
        '统计范围 最近 30 天 · 最多 200 条',
        if (!fromCache && refreshedAt != null)
          '更新于 ${relativeTimeLabel(refreshedAt!)}',
      ],
      if (refreshing) '正在更新',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: SpbSpacing.sm),
      child: Text(
        parts.join(' · '),
        style: SpbType.listMeta(theme.textTheme)
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// 首屏骨架：与真实布局同形（hero + 三指标 + 三行卡），数据回来不跳动。
class _OverviewSkeleton extends StatelessWidget {
  const _OverviewSkeleton();

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    label: '正在读取工作概览',
    child: ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SpbSkeleton(
            width: double.infinity,
            height: 72,
            borderRadius: SpbRadius.cardAll,
          ),
          const SizedBox(height: SpbSpacing.md),
          Row(
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0) const SizedBox(width: SpbSpacing.md),
                const Expanded(
                  child: SpbSkeleton(
                    width: double.infinity,
                    height: 96,
                    borderRadius: SpbRadius.cardAll,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: SpbSpacing.xl),
          for (var i = 0; i < 3; i++) ...[
            const SpbSkeleton(
              width: double.infinity,
              height: 72,
              borderRadius: SpbRadius.cardAll,
            ),
            const SizedBox(height: SpbSpacing.md),
          ],
        ],
      ),
    ),
  );
}

class _WorkSummary {
  _WorkSummary(this.group, GoalSnapshot snapshot)
    : summary = GroupGoalSummary(snapshot);

  final ChatGroup group;
  final GroupGoalSummary summary;

  String? get progressLabel {
    final progress = summary.progress;
    final parts = [
      if (summary.currentTaskLabel case final task?) task,
      if (progress != null && progress.total > 0)
        '${progress.completed}/${progress.total} 项已完成',
      if (summary.needsAttention) issueLabel,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String get issueLabel {
    final parts = [
      if (summary.errorCount > 0) '${summary.errorCount} 项失败',
      if (summary.blockedCount > 0) '${summary.blockedCount} 项阻塞',
      if (summary.problemTask case final task?)
        task.title.trim().isEmpty ? task.taskId : task.title,
    ];
    return parts.join(' · ');
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({
    required this.icon,
    required this.tone,
    required this.title,
    required this.onTap,
    this.detail,
    this.pill,
    this.time,
    this.progress,
  });

  final IconData icon;
  final _RowTone tone;
  final String title;
  final String? detail;
  final ({String label, SpbPillTone tone})? pill;
  final String? time;

  /// 工作行的进度（已完成 / 总数）：扫视就能看出进展，不用读文字。
  final ({int completed, int total})? progress;

  /// 为 null 时该行不可点（如窗口外的工作没有 `ChatGroup` 可开详情页）。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final brand = SpbBrandColors.of(context);
    final status = SpbStatusColors.of(context);
    final (Color badgeBackground, Color badgeForeground) = switch (tone) {
      _RowTone.primary => (scheme.primaryContainer, scheme.onPrimaryContainer),
      _RowTone.tertiary => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      _RowTone.brand => (brand.highlightContainer, brand.onHighlightContainer),
      _RowTone.error => (scheme.errorContainer, scheme.onErrorContainer),
      _RowTone.warning => (status.warningContainer, status.onWarningContainer),
      _RowTone.neutral => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
    };
    return SpbCard(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.md,
          vertical: SpbSpacing.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 语义色图标底：行与行靠颜色 + 图标区分类型，不只靠标题文字。
            Container(
              padding: const EdgeInsets.all(SpbSpacing.sm),
              decoration: BoxDecoration(
                color: badgeBackground,
                borderRadius: const BorderRadius.all(
                  Radius.circular(SpbRadius.md),
                ),
              ),
              child: Icon(icon, size: SpbIconSize.list, color: badgeForeground),
            ),
            const SizedBox(width: SpbSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: SpbType.rowTitle(textTheme),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (time case final label?) ...[
                        const SizedBox(width: SpbSpacing.sm),
                        Text(
                          label,
                          style: SpbType.listMeta(textTheme)
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ],
                  ),
                  if (progress case final progress?
                      when progress.total > 0) ...[
                    const SizedBox(height: SpbSpacing.xs),
                    _ProgressLine(
                      completed: progress.completed,
                      total: progress.total,
                    ),
                  ],
                  if (pill != null || detail != null) ...[
                    const SizedBox(height: SpbSpacing.xs),
                    Wrap(
                      spacing: SpbSpacing.sm,
                      runSpacing: SpbSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (pill case final pill?)
                          _AnimatedPill(label: pill.label, tone: pill.tone),
                        if (detail case final detail?)
                          Text(
                            detail,
                            style: SpbType.listMeta(textTheme)
                                ?.copyWith(color: scheme.onSurfaceVariant),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: SpbSpacing.xs),
            Padding(
              padding: const EdgeInsets.only(top: SpbSpacing.xxs),
              child: Icon(
                Icons.chevron_right,
                size: SpbIconSize.inline,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 行内的细进度条：完成走正向色，进行中走主色。
class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.completed, required this.total});

  final int completed;
  final int total;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = SpbStatusColors.of(context);
    final done = completed >= total;
    return ClipRRect(
      borderRadius: SpbRadius.inputAll,
      child: LinearProgressIndicator(
        value: (completed / total).clamp(0.0, 1.0),
        minHeight: SpbSpacing.xs,
        backgroundColor: scheme.surfaceContainerHighest,
        color: done ? status.success : scheme.primary,
        semanticsLabel: '进度 $completed/$total',
      ),
    );
  }
}

/// 行的语义色：图标底与（空态的）强调。颜色只承担类型区分，不承载唯一语义。
enum _RowTone { primary, tertiary, brand, error, warning, neutral }

/// 状态胶囊变化时淡入切换，而不是硬换一个胶囊。
class _AnimatedPill extends StatelessWidget {
  const _AnimatedPill({required this.label, required this.tone});

  final String label;
  final SpbPillTone tone;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: SpbMotion.duration(context, SpbDuration.fast),
    // 默认 Stack 居中对齐；胶囊在 Wrap 里是左对齐排布。
    layoutBuilder: (current, previous) => Stack(
      alignment: Alignment.centerLeft,
      children: [...previous, if (current != null) current],
    ),
    child: SpbStatusPill(
      key: ValueKey((label, tone)),
      label: label,
      tone: tone,
    ),
  );
}

class _OverviewNotice extends StatelessWidget {
  const _OverviewNotice(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
    child: Text(message, style: Theme.of(context).textTheme.bodyMedium),
  );
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.label, {this.onMore, this.moreLabel = '查看全部'});

  final String label;
  final VoidCallback? onMore;
  final String moreLabel;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: SpbSpacing.lg),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(label, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        if (onMore != null)
          TextButton(onPressed: onMore, child: Text(moreLabel)),
      ],
    ),
  );
}
