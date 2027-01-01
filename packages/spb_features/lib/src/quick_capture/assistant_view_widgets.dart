part of 'assistant_view.dart';

/// 麦克风输入波形：只消费平台归一化后的音量，不接触原始音频。
///
/// 波形是装饰性反馈，状态仍由顶栏/语音坞文字播报；因此这里排除语义树，
/// 避免每 20 ms 的电平变化打断读屏。没有无限动画，减少动效时也保持静态。
class AssistantWaveform extends StatelessWidget {
  const AssistantWaveform({
    super.key,
    required this.level,
    required this.active,
    this.color,
    this.width = 48,
    this.height = 28,
  });

  final ValueListenable<double>? level;
  final bool active;
  final Color? color;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? Theme.of(context).colorScheme.primary;
    Widget paint(double value) => RepaintBoundary(
      child: ExcludeSemantics(
        child: CustomPaint(
          size: Size(width, height),
          painter: _WaveformPainter(
            level: active ? value.clamp(0.0, 1.0) : 0,
            active: active,
            color: effectiveColor,
          ),
        ),
      ),
    );
    final notifier = level;
    return SizedBox(
      width: width,
      height: height,
      child: notifier == null
          ? paint(0)
          : ValueListenableBuilder<double>(
              valueListenable: notifier,
              builder: (_, value, _) => paint(value),
            ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter({
    required this.level,
    required this.active,
    required this.color,
  });

  final double level;
  final bool active;
  final Color color;

  // 固定权重让同一电平也呈现波浪轮廓；电平变化时各柱按比例起伏。
  static const _weights = [0.34, 0.62, 0.86, 1.0, 0.78, 0.52, 0.3];

  @override
  void paint(Canvas canvas, Size size) {
    const gap = 2.0;
    final barWidth =
        (size.width - gap * (_weights.length - 1)) / _weights.length;
    final centerY = size.height / 2;
    final paint = Paint()
      ..color = active ? color : color.withValues(alpha: 0.32);
    for (var i = 0; i < _weights.length; i++) {
      final height = active
          ? 2.0 + (size.height - 2.0) * _weights[i] * (0.12 + 0.88 * level)
          : 1.5;
      final left = i * (barWidth + gap);
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(left + barWidth / 2, centerY),
          width: barWidth,
          height: height.clamp(1.5, size.height),
        ),
        Radius.circular(barWidth / 2),
      );
      canvas.drawRRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) =>
      oldDelegate.level != level ||
      oldDelegate.active != active ||
      oldDelegate.color != color;
}

enum AssistantTtsState {
  hidden,
  preparing,
  thinking,
  playing,
  ready,
  muted,
  unavailable,
}

class AssistantTtsButton extends StatelessWidget {
  const AssistantTtsButton({
    super.key,
    required this.state,
    required this.onReplay,
  });
  final AssistantTtsState state;
  final VoidCallback? onReplay;

  static String labelFor(AssistantTtsState state) => switch (state) {
    AssistantTtsState.hidden => '',
    AssistantTtsState.preparing => '正在准备语音回复',
    AssistantTtsState.thinking => '正在播放思考旁白，正式回复随后开始',
    AssistantTtsState.playing => '正在播放回复语音，点按从头重播',
    AssistantTtsState.ready => '重播回复',
    AssistantTtsState.muted => '本次不自动播报，点按播放回复语音',
    AssistantTtsState.unavailable => '语音回复不可用',
  };

  @override
  Widget build(BuildContext context) {
    if (state == AssistantTtsState.hidden) return const SizedBox.shrink();
    final icon = switch (state) {
      AssistantTtsState.thinking => Icons.record_voice_over,
      AssistantTtsState.muted => Icons.volume_mute,
      AssistantTtsState.unavailable => Icons.volume_off,
      _ => Icons.volume_up,
    };
    final button = IconButton(
      key: const ValueKey('hands-free-replay-reply'),
      onPressed: switch (state) {
        AssistantTtsState.playing ||
        AssistantTtsState.ready ||
        AssistantTtsState.muted => onReplay,
        _ => null,
      },
      tooltip: labelFor(state),
      color: state == AssistantTtsState.playing
          ? Theme.of(context).colorScheme.primary
          : null,
      icon: Icon(icon),
    );
    if (MediaQuery.disableAnimationsOf(context) ||
        (state != AssistantTtsState.playing &&
            state != AssistantTtsState.thinking)) {
      return button;
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey(state),
      duration: SpbDuration.normal,
      tween: Tween(begin: .86, end: 1),
      curve: Curves.easeOutBack,
      builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
      child: button,
    );
  }
}

/// 等待和流式生成都保留停止入口。窄屏或放大字号时按操作换行。
class AssistantThinking extends StatelessWidget {
  const AssistantThinking({
    super.key,
    required this.label,
    required this.onStop,
    this.onMute,
    this.showLabel = true,
  });
  final String label;

  /// 为 null 时不由这里提供停止入参（语音页的控件在主区，避免重复）。
  final VoidCallback? onStop;
  final VoidCallback? onMute;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: SpbSpacing.sm,
      children: [
        if (showLabel && label == QuickCaptureReplyTask.thinkingStatus)
          const _ActivityIcon(icon: Icons.more_horiz),
        if (showLabel)
          Semantics(
            liveRegion: true,
            child: Text(
              label,
              key: const ValueKey('hands-free-thinking'),
              maxLines:
                  label == QuickCaptureReplyTask.thinkingStatus ||
                      label == QuickCaptureReplyTask.executingStatus
                  ? 1
                  : 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (onStop != null)
          TextButton(
            key: const ValueKey('hands-free-stop-waiting'),
            onPressed: onStop,
            child: const Text('停止等待（不撤回消息）'),
          ),
        if (onMute != null)
          TextButton(
            key: const ValueKey('hands-free-skip-tts-once'),
            onPressed: onMute,
            child: const Text('本次不播报'),
          ),
      ],
    );
  }
}

/// 把回复正文压成「预览」用的纯文本：去掉 Markdown 标记，保留可读字符与行结构。
///
/// ## 为什么预览不直接解析 Markdown
///
/// 预览是收起态的一条 3 行摘要，每次重建都跑一遍 Markdown 解析不划算；
/// 但直接把 `**季度复盘**`、`- 时间：15:00` 这些标记原文丢给用户看更不行
/// （展开态解析、收起态露字面星号，同一句话两种样子）。故这里只去标记，
/// 不动内容：链接/图片留文字，列表/标题/引用留行，强调符号直接删。
///
/// 行内 `_` 不删：`snake_case` 在回复里很常见，删了会把标识符改坏；
/// 只处理成对的 `__`。
String assistantPreviewText(String markdown) {
  if (markdown.isEmpty) return '';
  var text = markdown;
  // 围栏代码块只去围栏行（代码本体照旧可读）。
  text = text.replaceAll(RegExp(r'```[A-Za-z0-9_+-]*'), '');
  // 图片 ![alt](url) 与链接 [text](url) 留文字。
  text = text.replaceAllMapped(
    RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  // 行首的列表符/标题井号/引用符。
  text = text.replaceAll(
    RegExp(
      r'^[ \t]{0,3}(?:[-*+]\s+|\d+[.)]\s+|#{1,6}\s+|>\s?)',
      multiLine: true,
    ),
    '',
  );
  // 强调、删除线、行内代码的成对符号。
  text = text.replaceAll(RegExp(r'\*\*|__|~~|`'), '');
  // 单个 `*` 只去**成对**的斜体标记：无脑删会把 `2*3=6` 改成 `23=6`。
  text = text.replaceAllMapped(
    RegExp(r'(?<![\w*])\*([^*\n]+)\*(?![\w*])'),
    (m) => m.group(1) ?? '',
  );
  // 逐行去首尾空白并丢弃空行（列表项之间原本靠空行/换行分隔）。
  final lines = text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  return lines.join('\n');
}

/// 只有已发送的问题用气泡。预览用纯文本（去标记，见 [assistantPreviewText]），
/// 当前轮与选中的历史轮才解析 Markdown。
class AssistantExchange extends StatelessWidget {
  const AssistantExchange({
    super.key,
    required this.utterance,
    required this.reply,
    required this.identity,
    this.streaming = false,
    this.onSelect,
    this.bodyKey,
    this.selectKey,
    this.preview = false,
    this.showIdentity = false,
    this.activity,
  });

  final String utterance;
  final String reply;
  final AssistantIdentity identity;
  final bool streaming;
  final VoidCallback? onSelect;
  final Key? bodyKey;
  final Key? selectKey;
  final bool preview;
  final bool showIdentity;
  final Widget? activity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (utterance.trim().isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Container(
              key: const ValueKey('hands-free-utterance'),
              constraints: const BoxConstraints(maxWidth: 520),
              margin: const EdgeInsets.only(
                left: SpbSpacing.xxl,
                bottom: SpbSpacing.md,
              ),
              padding: SpbSpacing.bubblePadding,
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: SpbRadius.bubbleAll,
              ),
              child: Text(
                utterance.trim(),
                maxLines: preview ? 2 : 8,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyLarge?.copyWith(
                  color: scheme.onSecondaryContainer,
                ),
              ),
            ),
          ),
        if (showIdentity)
          Text(
            identity.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SpbType.rowTitle(textTheme)?.copyWith(color: scheme.primary),
          ),
        if (activity != null) activity!,
        if (preview)
          KeyedSubtree(
            key: bodyKey,
            child: Text(
              // 预览同样不能把字面 `**` / `- ` 直接丢给用户看：它是回复
              // 正文的 3 行摘要，与展开态走同一套 Markdown 语义，只是
              // 不在这里解析（预览每次重建都解析代价不值），改成去标记。
              assistantPreviewText(reply),
              // 预览也是「回复正文已展示」：同一个 key 让语音页收起/展开两种
              // 形态的断言与自动滚动都能找到它。
              key: bodyKey == null
                  ? null
                  : const ValueKey('hands-free-reply-text'),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodyMedium,
            ),
          )
        else if (reply.trim().isNotEmpty)
          KeyedSubtree(
            key: bodyKey,
            child: AssistantMessageBubble(
              key: const ValueKey('hands-free-reply-text'),
              text: reply,
              isStreaming: streaming,
              showBubble: false,
              textStyle: textTheme.bodyLarge,
              onLinkTap: null,
            ),
          ),
      ],
    );
    if (!preview) return content;
    return SpbPressable(
      key: selectKey,
      onTap: onSelect,
      borderRadius: SpbRadius.cardAll,
      hoverElevation: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: SpbSpacing.sm),
          child: content,
        ),
      ),
    );
  }
}
