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
    // 折叠态：只留最近两条非 running 步骤（running 由下方活动行代表；
    // 非活动轮一条都不留）。展开态：全部步骤。两头多出来的部分用
    // SpbCollapsible 过渡，不再硬切。
    final collapsedIndices = <int>[];
    if (widget.active) {
      for (
        var i = steps.length - 1;
        i >= 0 && collapsedIndices.length < 2;
        i--
      ) {
        if (steps[i].state != ReplyActionState.running) {
          collapsedIndices.insert(0, i);
        }
      }
    }
    final headSteps = collapsedIndices.isEmpty
        ? steps
        : steps.sublist(0, collapsedIndices.first);
    final middleSteps = collapsedIndices.isEmpty
        ? const <ReplyStep>[]
        : steps.sublist(collapsedIndices.first, collapsedIndices.last + 1);
    final tailSteps = collapsedIndices.isEmpty
        ? const <ReplyStep>[]
        : steps.sublist(collapsedIndices.last + 1);
    Widget rows(List<ReplyStep> list) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final step in list) _StepRow(step: step, active: widget.active),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (headSteps.isNotEmpty)
            SpbCollapsible(expanded: _expanded, child: rows(headSteps)),
          for (final step in middleSteps)
            _StepRow(step: step, active: widget.active),
          if (tailSteps.isNotEmpty)
            SpbCollapsible(expanded: _expanded, child: rows(tailSteps)),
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
            child: SpbPressable(
              key: const ValueKey('hands-free-activity-toggle'),
              borderRadius: SpbRadius.cardAll,
              hoverBorder: false,
              hoverElevation: false,
              onTap: () => setState(() => _expanded = !_expanded),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        summary,
                        // 摘要里的秒数/次数每秒变。
                        style:
                            SpbType.numeric(
                              theme.textTheme,
                              base: theme.textTheme.bodyMedium,
                            )?.copyWith(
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
          Icon(icon, size: SpbIconSize.list, color: color),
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
  late final AnimationController _controller = AnimationController(
    vsync: this,
    // 半周期 = `SpbDuration.pulse` / 2：全周期与骨架脉动、三点脉动
    // 同一个循环令牌（1200ms），不再单独定一个 900ms。
    duration: SpbDuration.pulse ~/ 2,
    value: 1,
  );

  /// 透明度下限 0.45、上限 1，走 easeInOut。
  ///
  /// 不能直接把线性 controller 交给 `FadeTransition`：`repeat(reverse: true)`
  /// 的线性值是一条三角波，折返点速度突变，看上去一顿一顿。
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOut,
  );
  late final Animation<double> _opacity = Tween<double>(
    begin: 0.45,
    end: 1,
  ).animate(_curve);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 常驻循环动画的唯一判据（减少动效**或**降档时都停）：
    // 原先只看 `disableAnimations`，远端桌面降档下照样每帧唤醒。
    if (!SpbMotion.allowContinuousMotion(context)) {
      _controller.stop();
      _controller.value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _opacity,
    child: Icon(widget.icon, color: Theme.of(context).colorScheme.primary),
  );
}
