part of 'assistant_view.dart';

String assistantActionLabel(ReplyAction action) => switch (action) {
  ReplyAction.read => '阅读文件',
  ReplyAction.search => '搜索内容',
  ReplyAction.find => '查找文件',
  ReplyAction.command => '执行命令',
  ReplyAction.edit => '修改文件',
  ReplyAction.write => '写入文件',
  ReplyAction.web => '搜索网络资料',
  ReplyAction.other => '处理任务',
};

/// 当前正在跑的那一步（最后一条 running）；没有就返回 null。
ReplyStep? assistantRunningStep(List<ReplyStep> steps) =>
    steps.where((s) => s.state == ReplyActionState.running).lastOrNull;

/// 活动行文字：当前正在做的事，或任务阶段文字（§11.23）。
///
/// 语音页的主状态与文本页的活动列表共用这一份措辞，避免两处各写一套。
String assistantActivityLabel({
  required List<ReplyStep> steps,
  required String label,
}) {
  final current = assistantRunningStep(steps);
  return switch (label) {
    QuickCaptureReplyTask.pendingStatus ||
    QuickCaptureReplyTask.retryStatus => label,
    _ when current != null => '正在${assistantActionLabel(current.action)}…',
    QuickCaptureReplyTask.executingStatus => '正在整理结果…',
    _ => label,
  };
}

/// 当前轮摘要：操作次数、失败次数与已用时间。
String assistantActivitySummary({
  required List<ReplyStep> steps,
  required Duration elapsed,
}) {
  final total = steps.fold(0, (n, s) => n + s.count);
  final failures = steps
      .where((s) => s.state == ReplyActionState.failed)
      .fold(0, (n, s) => n + s.count);
  final seconds = elapsed.inSeconds;
  final time = seconds == 0 ? '不到 1 秒' : '$seconds 秒';
  return '$total 次操作${failures == 0 ? '' : ' · $failures 次失败'} · $time';
}

/// 当前轮的轻量摘要。只在这里计时，不触发正文重排或语音播报。
class AssistantActivity extends StatefulWidget {
  const AssistantActivity({
    super.key,
    required this.steps,
    required this.active,
    required this.elapsed,
    required this.label,
  });

  final List<ReplyStep> steps;
  final bool active;
  final Duration Function() elapsed;
  final String label;

  @override
  State<AssistantActivity> createState() => _AssistantActivityState();
}

class _AssistantActivityState extends State<AssistantActivity> {
  bool _expanded = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(AssistantActivity oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _expanded = false;
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    if (widget.active) {
      _timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final steps = widget.steps;
    final running = assistantRunningStep(steps);
    final failures = steps
        .where((s) => s.state == ReplyActionState.failed)
        .fold(0, (n, s) => n + s.count);
    final summary = assistantActivitySummary(
      steps: steps,
      elapsed: widget.elapsed(),
    );
    final current = running;
    final activeLabel = assistantActivityLabel(
      steps: steps,
      label: widget.label,
    );
    final visible = _expanded ? steps : <ReplyStep>[];
    if (!_expanded && widget.active) {
      for (final step in steps.reversed) {
        if (step.state != ReplyActionState.running) visible.insert(0, step);
        if (visible.length == 2) break;
      }
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final step in visible)
            _StepRow(step: step, active: widget.active),
          if (widget.active)
            Row(
              children: [
                _ActivityIcon(
                  icon: current == null ? Icons.more_horiz : Icons.sync,
                ),
                const SizedBox(width: SpbSpacing.sm),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      activeLabel,
                      key: const ValueKey('hands-free-thinking'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ),
              ],
            ),
          Semantics(
            expanded: _expanded,
            child: InkWell(
              key: const ValueKey('hands-free-activity-toggle'),
              borderRadius: SpbRadius.cardAll,
              onTap: () => setState(() => _expanded = !_expanded),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        summary,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: failures > 0
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.active});
  final ReplyStep step;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (icon, status) = switch (step.state) {
      ReplyActionState.completed => (Icons.check, '已完成'),
      ReplyActionState.failed => (Icons.error_outline, '失败'),
      ReplyActionState.running =>
        active ? (Icons.sync, '进行中') : (Icons.schedule, '未收到结果'),
    };
    final color = step.state == ReplyActionState.failed
        ? theme.colorScheme.error
        : theme.colorScheme.onSurfaceVariant;
    final count = step.count > 1 ? ' × ${step.count}' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.xs),
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: SpbSpacing.sm),
          Expanded(
            child: Text(
              '${assistantActionLabel(step.action)}$count · $status',
              style: theme.textTheme.bodyMedium?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// 柔和的呼吸提示；系统关闭动画时保留静态图标。
class _ActivityIcon extends StatefulWidget {
  const _ActivityIcon({required this.icon});
  final IconData icon;

  @override
  State<_ActivityIcon> createState() => _ActivityIconState();
}

class _ActivityIconState extends State<_ActivityIcon>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    lowerBound: .45,
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _animation.stop();
      _animation.value = 1;
    } else if (!_animation.isAnimating) {
      _animation.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _animation,
    child: Icon(widget.icon, color: Theme.of(context).colorScheme.primary),
  );
}
