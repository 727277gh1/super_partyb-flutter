import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';

import '../chat/assistant_message_bubble.dart';

part 'assistant_activity.dart';

/// 提交前不猜测落点。绑定轮次后才有 agent 和对话标题。
@immutable
class AssistantIdentity {
  const AssistantIdentity({
    this.agentId = '',
    this.agentName = '',
    this.groupTitle = '',
  });

  final String agentId;
  final String agentName;
  final String groupTitle;

  bool get isKnown => agentName.isNotEmpty || groupTitle.isNotEmpty;
  String get label => agentName.isNotEmpty
      ? agentName
      : (groupTitle.isNotEmpty ? groupTitle : '助手');
  String get subtitle =>
      groupTitle.isNotEmpty && groupTitle != label ? groupTitle : '';
  String get initial => agentName.trim().isEmpty
      ? '助'
      : agentName.trim().characters.first.toUpperCase();

  AssistantIdentity copyWith({
    String? agentId,
    String? agentName,
    String? groupTitle,
  }) => AssistantIdentity(
    agentId: agentId ?? this.agentId,
    agentName: agentName ?? this.agentName,
    groupTitle: groupTitle ?? this.groupTitle,
  );

  bool sameAssistantAs(AssistantIdentity other) =>
      agentId == other.agentId && label == other.label;

  @override
  bool operator ==(Object other) =>
      other is AssistantIdentity &&
      other.agentId == agentId &&
      other.agentName == agentName &&
      other.groupTitle == groupTitle;

  @override
  int get hashCode => Object.hash(agentId, agentName, groupTitle);
}

/// 麦克风图标表示设备状态，紧邻的文字说明按下去会发生什么。
class AssistantHeader extends StatelessWidget {
  const AssistantHeader({
    super.key,
    required this.identity,
    required this.status,
    required this.statusIcon,
    required this.statusColor,
    required this.action,
    required this.onToggleCapture,
    required this.onClose,
    this.onEndCapture,
    this.onExpand,
    this.compact = false,
  });

  final AssistantIdentity identity;
  final String status;
  final IconData statusIcon;
  final Color statusColor;
  final String action;
  final VoidCallback? onToggleCapture;
  final VoidCallback? onEndCapture;
  final VoidCallback? onExpand;
  final VoidCallback onClose;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = Row(
      children: [
        Flexible(
          child: Text(
            identity.label,
            key: const ValueKey('hands-free-agent-name'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (!compact && identity.subtitle.isNotEmpty) ...[
          const SizedBox(width: SpbSpacing.sm),
          Flexible(
            child: Text(
              identity.subtitle,
              key: const ValueKey('hands-free-group-title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SpbType.listMeta(theme.textTheme)
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
    final state = Semantics(
      liveRegion: true,
      child: Text(
        status,
        key: const ValueKey('hands-free-status'),
        maxLines: compact ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium?.copyWith(color: statusColor),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            !compact &&
            constraints.maxWidth < MediaQuery.textScalerOf(context).scale(480);
        final controls = Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [if (!compact) title, if (!stacked) state],
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .5),
              child: TextButton.icon(
                key: const ValueKey('overlay-continuous-voice'),
                onPressed: onToggleCapture,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpbSpacing.sm,
                  ),
                ),
                icon: Icon(
                  statusIcon,
                  key: const ValueKey('hands-free-status-icon'),
                ),
                label: Text(
                  action,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (onEndCapture != null || onExpand != null)
              // PopupMenuButton 会压入新路由，触发页面的离页停麦逻辑。
              MenuAnchor(
                menuChildren: [
                  if (onExpand != null)
                    MenuItemButton(
                      key: const ValueKey('hands-free-expand'),
                      onPressed: onExpand,
                      leadingIcon: const Icon(Icons.open_in_full),
                      child: const Text('展开到主窗口'),
                    ),
                  if (onEndCapture != null)
                    MenuItemButton(
                      key: const ValueKey('hands-free-end-capture'),
                      onPressed: onEndCapture,
                      child: const Text('结束听写'),
                    ),
                ],
                builder: (context, menu, _) => IconButton(
                  key: const ValueKey('hands-free-more'),
                  tooltip: '更多',
                  icon: const Icon(Icons.more_horiz),
                  onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                ),
              ),
            IconButton(
              key: const ValueKey('hands-free-close'),
              tooltip: '关闭',
              onPressed: onClose,
              icon: const Icon(Icons.close),
            ),
          ],
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [controls, if (stacked) state],
        );
      },
    );
  }
}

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
      duration: const Duration(milliseconds: 240),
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
  final VoidCallback onStop;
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

/// 只有已发送的问题用气泡。预览使用纯文本，当前轮与选中的历史轮才解析 Markdown。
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
            style: textTheme.titleSmall?.copyWith(color: scheme.primary),
          ),
        if (activity != null) activity!,
        if (preview)
          Text(
            reply,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodyMedium,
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
    return InkWell(
      key: selectKey,
      onTap: onSelect,
      borderRadius: SpbRadius.cardAll,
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
