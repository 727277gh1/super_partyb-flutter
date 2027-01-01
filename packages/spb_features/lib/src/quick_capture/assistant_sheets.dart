part of 'quick_capture_pages.dart';

/// 头像背后的柔光光晕（通话主区的视觉锚点）。
///
/// 只画在头像盒外一圈：`Stack` 尺寸就是头像尺寸，光晕用 `Positioned` +
/// `Clip.none` 溢出绘制，**不改变布局**（头像四档与居中判据仍按头像盒算）。
/// 静态绘制 + `RepaintBoundary` 隔离，不引入循环动画，减少动效时也保持静止。
class _AssistantAvatarHalo extends StatelessWidget {
  const _AssistantAvatarHalo({
    required this.size,
    required this.color,
    required this.child,
    this.level,
  });

  final double size;
  final Color color;
  final Widget child;

  /// 监听时的真实输入电平（null = 静态光晕）。
  ///
  /// 只调光晕的透明度（已有 `RepaintBoundary` 缓存渐变层），不重画渐变，
  /// 也不是循环动画——没声音时完全静止。
  final ValueListenable<double>? level;

  @override
  Widget build(BuildContext context) {
    final halo = size * 2.2;
    Widget glow = RepaintBoundary(
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                color.withValues(alpha: 0.16),
                color.withValues(alpha: 0.05),
                color.withValues(alpha: 0),
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        ),
      ),
    );
    final notifier = level;
    if (notifier != null) {
      glow = ValueListenableBuilder<double>(
        valueListenable: notifier,
        builder: (context, value, child) =>
            Opacity(opacity: 0.6 + 0.4 * value.clamp(0.0, 1.0), child: child),
        child: glow,
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Positioned(
            left: (size - halo) / 2,
            top: (size - halo) / 2,
            width: halo,
            height: halo,
            child: glow,
          ),
          child,
        ],
      ),
    );
  }
}

class _HandsFreeNotice extends StatelessWidget {
  const _HandsFreeNotice({required this.hint});
  final Hint hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // `warn` 与 `HintLine` 同一套状态色（上提前这里用 `tertiary`、
    // `HintLine` 用 `secondary`，同一语义两处不同色）。`info` 仍取中性色：
    // 这条通知条只有一行，不再多占一个色相。
    final (color, defaultIcon) = switch (hint.kind) {
      HintKind.error => (scheme.error, Icons.error_outline),
      HintKind.warn => (
        SpbStatusColors.of(context).warning,
        Icons.warning_amber_outlined,
      ),
      HintKind.info => (scheme.onSurfaceVariant, Icons.info_outline),
    };
    final icon = hint.icon ?? defaultIcon;
    final label = hint.shortLabel ?? hint.text;
    final text = Text(
      label,
      key: const ValueKey('hands-free-feedback'),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(color: color),
    );
    return TweenAnimationBuilder<double>(
      key: ValueKey(hint.text),
      tween: Tween(begin: 0, end: 1),
      duration: SpbMotion.duration(context, SpbDuration.fast),
      curve: SpbCurves.standard,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 4 * (1 - t)),
          child: child,
        ),
      ),
      child: Container(
        padding: const EdgeInsets.all(SpbSpacing.sm),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: SpbRadius.cardAll,
          border: Border.all(color: SpbLine.hairline(scheme)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: SpbIconSize.list, color: color),
            const SizedBox(width: SpbSpacing.sm),
            Expanded(
              child: Semantics(
                liveRegion: true,
                label: hint.text,
                excludeSemantics: true,
                child: hint.shortLabel == null
                    ? text
                    : Tooltip(message: hint.text, child: text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 计时只刷新这一行，不逐秒打断读屏。
class _TranscriptionWait extends StatefulWidget {
  const _TranscriptionWait({super.key, required this.onCancel});
  final VoidCallback onCancel;
  @override
  State<_TranscriptionWait> createState() => _TranscriptionWaitState();
}

class _TranscriptionWaitState extends State<_TranscriptionWait> {
  late final Timer _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(SpbSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: SpbRadius.cardAll,
        border: Border.all(color: SpbLine.hairline(scheme)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: SpbSpacing.xs,
            children: [
              Icon(
                Icons.hourglass_top,
                size: SpbIconSize.compact,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              Text(
                _timer.tick == 0 ? '正在转写…' : '转写已等 ${_timer.tick} 秒',
                semanticsLabel: '正在转写',
                // 秒数每秒变。
                style: SpbType.numeric(
                  Theme.of(context).textTheme,
                  base: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          TextButton(
            key: const ValueKey('hands-free-cancel-transcription'),
            onPressed: widget.onCancel,
            child: const Text('取消本句'),
          ),
        ],
      ),
    );
  }
}

/// 当前助手的只读配置弹层。
///
/// 只展示安全字段：名称、分组、描述、执行器、模型、声音方案、技能与标签。
/// `provider_config` / `env` / `content_md` 可能含凭据引用或内部提示词，
/// 不进入界面；配置真源仍在服务端 Agent 记录。
class AssistantAgentInfoSheet extends StatefulWidget {
  const AssistantAgentInfoSheet({
    super.key,
    required this.identity,
    this.loadAgent,
  });

  final AssistantIdentity identity;
  final HandsFreeAgentLoader? loadAgent;

  @override
  State<AssistantAgentInfoSheet> createState() =>
      _AssistantAgentInfoSheetState();
}

class _AssistantAgentInfoSheetState extends State<AssistantAgentInfoSheet> {
  Future<Agent?>? _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<Agent?>? _load() {
    final id = widget.identity.agentId;
    final loader = widget.loadAgent;
    if (id.isEmpty || loader == null) return null;
    return loader(id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * .72;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              key: const ValueKey('hands-free-agent-sheet'),
              padding: const EdgeInsets.fromLTRB(
                SpbSpacing.lg,
                0,
                SpbSpacing.lg,
                SpbSpacing.lg,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AssistantAvatar(
                        initial: widget.identity.initial,
                        mood: AssistantAvatarMood.idle,
                        semanticLabel: widget.identity.label,
                      ),
                      const SizedBox(width: SpbSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.identity.label,
                              key: const ValueKey(
                                'hands-free-agent-sheet-name',
                              ),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (widget.identity.subtitle.isNotEmpty)
                              Text(
                                widget.identity.subtitle,
                                key: const ValueKey(
                                  'hands-free-agent-sheet-group',
                                ),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('hands-free-agent-sheet-close'),
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: SpbSpacing.md),
                  if (widget.identity.agentId.isEmpty)
                    _sheetNotice(
                      context,
                      key: const ValueKey('hands-free-agent-sheet-auto'),
                      title: '自动路由',
                      text: '尚未确定执行助手。发送第一条消息后由服务端判定本轮助手，这里会显示已确定的配置。',
                    )
                  else if (widget.loadAgent == null)
                    _sheetNotice(
                      context,
                      key: const ValueKey('hands-free-agent-sheet-unwired'),
                      title: '未接入助手配置查询',
                      text: '当前入口没有注入配置查询；仍可继续对话。',
                    )
                  else
                    FutureBuilder<Agent?>(
                      future: _future,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const SpbSkeletonList(
                            key: ValueKey('hands-free-agent-sheet-loading'),
                            padding: EdgeInsets.all(SpbSpacing.lg),
                            itemCount: 4,
                            itemHeight: 56,
                          );
                        }
                        if (snapshot.hasError) {
                          return _sheetNotice(
                            context,
                            key: const ValueKey('hands-free-agent-sheet-error'),
                            title: '无法读取助手配置',
                            text: '请稍后重试；当前仍可继续对话。',
                          );
                        }
                        final agent = snapshot.data;
                        if (agent == null) {
                          return _sheetNotice(
                            context,
                            key: const ValueKey(
                              'hands-free-agent-sheet-missing',
                            ),
                            title: '未找到助手配置',
                            text: '该助手可能已归档或不可用；当前仍可继续对话。',
                          );
                        }
                        return _agentBody(context, agent);
                      },
                    ),
                  const SizedBox(height: SpbSpacing.md),
                  Text(
                    '只读信息；本轮助手由服务端判定。',
                    style: SpbType.listMeta(theme.textTheme)
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _agentBody(BuildContext context, Agent agent) {
    final theme = Theme.of(context);
    final model = [
      agent.modelTier.trim(),
      agent.defaultModelId.trim(),
    ].where((part) => part.isNotEmpty).join(' · ');
    final description = agent.description.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (description.isNotEmpty)
          _sheetField(
            context,
            label: '说明',
            value: description,
            valueKey: const ValueKey('hands-free-agent-sheet-description'),
          ),
        _sheetField(
          context,
          label: '执行器',
          value: agent.providerType.trim().isEmpty
              ? '未配置'
              : agent.providerType.trim(),
          valueKey: const ValueKey('hands-free-agent-sheet-provider'),
        ),
        _sheetField(
          context,
          label: '模型',
          value: model.isEmpty ? '未配置' : model,
          valueKey: const ValueKey('hands-free-agent-sheet-model'),
        ),
        _sheetField(
          context,
          label: '声音方案',
          value: agent.ttsProfileId.trim().isEmpty
              ? '沿用默认音色'
              : agent.ttsProfileId.trim(),
          valueKey: const ValueKey('hands-free-agent-sheet-tts'),
        ),
        if (agent.groupName.trim().isNotEmpty)
          _sheetField(context, label: '分组', value: agent.groupName.trim()),
        if (agent.status.trim().isNotEmpty)
          _sheetField(
            context,
            label: '状态',
            value: agent.isActive ? '启用' : agent.status.trim(),
          ),
        if (agent.skills.isNotEmpty)
          _sheetTags(
            context,
            label: '技能',
            values: agent.skills,
            key: const ValueKey('hands-free-agent-sheet-skills'),
          ),
        if (agent.tags.isNotEmpty)
          _sheetTags(
            context,
            label: '标签',
            values: agent.tags,
            key: const ValueKey('hands-free-agent-sheet-tags'),
          ),
        if (description.isEmpty &&
            agent.providerType.trim().isEmpty &&
            model.isEmpty &&
            agent.ttsProfileId.trim().isEmpty &&
            agent.skills.isEmpty &&
            agent.tags.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
            child: Text(
              '该助手没有可展示的配置项。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  Widget _sheetField(
    BuildContext context, {
    required String label,
    required String value,
    Key? valueKey,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: SpbType.listMeta(theme.textTheme)
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: SpbSpacing.xxs),
          Text(value, key: valueKey, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }

  Widget _sheetTags(
    BuildContext context, {
    required String label,
    required List<String> values,
    Key? key,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: SpbType.listMeta(theme.textTheme)
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: SpbSpacing.xxs),
          Wrap(
            spacing: SpbSpacing.xs,
            runSpacing: SpbSpacing.xs,
            children: [
              for (final value in values)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.sm,
                    vertical: SpbSpacing.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: SpbRadius.inputAll,
                  ),
                  child: Text(
                    value,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sheetNotice(
    BuildContext context, {
    required Key key,
    required String title,
    required String text,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      key: key,
      padding: const EdgeInsets.all(SpbSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: SpbRadius.cardAll,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: SpbType.rowTitle(theme.textTheme)),
          const SizedBox(height: SpbSpacing.xxs),
          Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 两种交付形态的使用说明（按需从「更多」打开，不自动打断首次进入）。
class _VoiceGuideSheet extends StatelessWidget {
  const _VoiceGuideSheet();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            key: const ValueKey('hands-free-voice-guide'),
            padding: const EdgeInsets.fromLTRB(
              SpbSpacing.lg,
              0,
              SpbSpacing.lg,
              SpbSpacing.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '语音与文字两种形态',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('hands-free-voice-guide-close'),
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: const Text('知道了'),
                    ),
                  ],
                ),
                const SizedBox(height: SpbSpacing.sm),
                _guideRow(
                  context,
                  icon: Icons.graphic_eq,
                  title: '语音模式（通话式）',
                  text:
                      '大头像与一句主状态；底部控制条可暂停、关麦、结束听写，'
                      '点「键盘」切到文字模式。',
                ),
                _guideRow(
                  context,
                  icon: Icons.chat_bubble_outline,
                  title: '文字模式（对话式）',
                  text:
                      '对话流与输入框常驻；输入区旁可切回语音模式，输入框内麦克风'
                      '用于听写。',
                ),
                _guideRow(
                  context,
                  icon: Icons.swap_horiz,
                  title: '切换不丢东西',
                  text:
                      '草稿、当前会话、附件与正在播放的回复都会保留；'
                      '切换不会自动发送，也不会重新开麦或改变播报偏好。',
                ),
                _guideRow(
                  context,
                  icon: Icons.content_copy_outlined,
                  title: '回复可回看与复制',
                  text: '对话流与详情里保留历史轮次，正文可复制、可重播，不必回到主窗口。',
                ),
                _guideRow(
                  context,
                  icon: Icons.record_voice_over_outlined,
                  title: '免手口令',
                  text:
                      '说「做到哪了」「我能做什么」「文字模式」「通话模式」；'
                      '播报中说「停」或「跳过」可打断。',
                ),
                const SizedBox(height: SpbSpacing.sm),
                Text(
                  '首次使用建议先确认麦克风与播报偏好；这些设置仍在设置页维护。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _guideRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String text,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: SpbIconSize.list, color: scheme.primary),
          const SizedBox(width: SpbSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: SpbType.rowTitle(theme.textTheme)),
                Text(
                  text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 免手轮的相位：决定哪几条口令现在能用（与 `_consumeLocalCommand` 一致）。
enum _CommandPhase {
  idle('空闲'),
  starting('开麦中'),
  listening('听写中'),
  processing('处理中'),
  paused('已暂停'),
  error('出错'),
  sending('发送中'),
  waiting('等回复'),
  playing('播报中');

  const _CommandPhase(this.label);
  final String label;
}

/// 按需展开的「可用口令」（§11.46）。
///
/// §11.43 把口令的可发现性放在「用户困惑时用声音教」；语音模式把常驻的
/// 口令小字收掉后，这里补一条可点开的清单，措辞仍只说相位与动作。
class _CommandHelpSheet extends StatelessWidget {
  const _CommandHelpSheet({required this.phase});

  final _CommandPhase phase;

  static const _commands =
      <({String phrase, String effect, Set<_CommandPhase> phases})>[
        (
          phrase: '发送',
          effect: '听写结束、草稿可以发送时（也可说「确认」）',
          phases: {_CommandPhase.listening},
        ),
        (
          phrase: '跳过',
          effect: '听写中丢弃没听清的那句；播报中跳过剩余播报',
          phases: {_CommandPhase.listening, _CommandPhase.playing},
        ),
        (phrase: '暂停听写', effect: '听写中暂停麦克风', phases: {_CommandPhase.listening}),
        (
          phrase: '重播上一条',
          effect: '再听一遍最近一次回复',
          phases: {_CommandPhase.listening},
        ),
        (
          phrase: '做到哪了',
          effect: '念一句当前进度',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '我能做什么',
          effect: '打开这份口令清单',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '文字模式',
          effect: '切到文字交付形态',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '通话模式',
          effect: '切回语音通话形态',
          phases: {_CommandPhase.listening, _CommandPhase.waiting},
        ),
        (
          phrase: '算了',
          effect: '停止等待回复（不撤回已发出的消息）',
          phases: {_CommandPhase.waiting},
        ),
        (phrase: '停止', effect: '停止播报并关闭麦克风', phases: {_CommandPhase.playing}),
        (
          phrase: '不播了',
          effect: '这一轮不再自动播报（不改保存的偏好）',
          phases: {_CommandPhase.waiting, _CommandPhase.playing},
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            key: const ValueKey('hands-free-command-help'),
            padding: const EdgeInsets.fromLTRB(
              SpbSpacing.lg,
              0,
              SpbSpacing.lg,
              SpbSpacing.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '可用口令',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '现在：${phase.label}',
                      key: const ValueKey('hands-free-command-help-phase'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SpbSpacing.sm),
                for (final row in _commands)
                  _CommandRow(row: row, available: row.phases.contains(phase)),
                const SizedBox(height: SpbSpacing.sm),
                Text(
                  '每条口令生效都会有一声提示音与触觉确认；听不清时会回一句提示。'
                  '切换语音/文字形态不会丢草稿、会话或正在播放的回复。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CommandRow extends StatelessWidget {
  const _CommandRow({required this.row, required this.available});

  final ({String phrase, String effect, Set<_CommandPhase> phases}) row;
  final bool available;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = available ? scheme.onSurface : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            available
                ? Icons.check_circle_outline
                : Icons.remove_circle_outline,
            size: SpbIconSize.list,
            // 细线守卫豁免：这是禁用态图标色，不是描边。
            color: available ? scheme.primary : scheme.outlineVariant,
          ),
          const SizedBox(width: SpbSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.phrase,
                  style: SpbType.rowTitle(theme.textTheme)
                      ?.copyWith(color: color),
                ),
                Text(
                  row.effect,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
