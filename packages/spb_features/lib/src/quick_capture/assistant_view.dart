import 'dart:async';
import 'dart:math' as math;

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

/// 助手页交付形态的展示信息（值本体在 `spb_domain`，见
/// `VoiceHandsFreeDeliveryMode`）。
extension VoiceHandsFreeDeliveryModeView on VoiceHandsFreeDeliveryMode {
  String get label => this == VoiceHandsFreeDeliveryMode.voice ? '语音' : '文字';

  /// 切换按钮要切到的另一种形态。
  VoiceHandsFreeDeliveryMode get other =>
      this == VoiceHandsFreeDeliveryMode.voice
      ? VoiceHandsFreeDeliveryMode.text
      : VoiceHandsFreeDeliveryMode.voice;

  IconData get switchIcon => other == VoiceHandsFreeDeliveryMode.voice
      ? Icons.equalizer_outlined
      : Icons.chat_bubble_outline;
}

/// 麦克风图标表示设备状态，紧邻的文字说明按下去会发生什么。
class AssistantHeader extends StatelessWidget {
  const AssistantHeader({
    super.key,
    required this.identity,
    required this.status,
    this.statusDetail,
    required this.statusIcon,
    required this.statusColor,
    required this.action,
    required this.onToggleCapture,
    required this.onClose,
    this.onEndCapture,
    this.onExpand,
    this.avatarMood = AssistantAvatarMood.idle,
    this.avatarReaction,
    this.avatarLevel,
    this.onAvatarTap,
    this.compact = false,
    this.deliveryMode,
    this.onDeliveryModeChanged,
    this.onShowCommands,
    this.avatarInHeader = true,
    this.showStatus = true,
    this.showCapture = true,
    this.onShowAgentInfo,
  });

  final AssistantIdentity identity;
  final String status;
  final String? statusDetail;
  final IconData statusIcon;
  final Color statusColor;
  final String action;
  final VoidCallback? onToggleCapture;
  final VoidCallback? onEndCapture;
  final VoidCallback? onExpand;
  final VoidCallback onClose;
  final AssistantAvatarMood avatarMood;
  final AssistantAvatarReaction? avatarReaction;
  final ValueListenable<double>? avatarLevel;
  final VoidCallback? onAvatarTap;
  final bool compact;
  final VoiceHandsFreeDeliveryMode? deliveryMode;
  final ValueChanged<VoiceHandsFreeDeliveryMode>? onDeliveryModeChanged;

  /// 按需展开「可用口令」（不再常驻小字提示）。
  final VoidCallback? onShowCommands;

  /// 语音模式的大头像在阶段区，顶栏不再重复画一个。
  final bool avatarInHeader;
  final bool showStatus;

  /// 语音模式把采集开关移到底部拇指区（§11.50），顶栏不再重复渲染。
  final bool showCapture;

  /// 打开当前助手的只读配置（语音模式大头像不再响应点按）。
  final VoidCallback? onShowAgentInfo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = Row(
      children: [
        if (avatarInHeader)
          AssistantAvatar(
            key: const ValueKey('hands-free-agent-avatar'),
            initial: identity.initial,
            mood: avatarMood,
            reaction: avatarReaction,
            level: avatarLevel,
            onTap: onAvatarTap,
            semanticLabel: '查看当前助手：${identity.label}',
          ),
        if (avatarInHeader) const SizedBox(width: SpbSpacing.xs),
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
      container: true,
      liveRegion: true,
      excludeSemantics: true,
      label: statusDetail ?? status,
      child: Text(
        status,
        key: const ValueKey('hands-free-status'),
        maxLines: compact ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style:
            (compact ? theme.textTheme.titleMedium : theme.textTheme.titleLarge)
                ?.copyWith(color: statusColor, fontWeight: FontWeight.w600),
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
                children: [
                  if (!compact) title,
                  if (!stacked && showStatus) state,
                ],
              ),
            ),
            if (deliveryMode case final mode?)
              IconButton(
                key: const ValueKey('hands-free-mode-toggle'),
                tooltip: '切换到${mode.other.label}模式',
                onPressed: onDeliveryModeChanged == null
                    ? null
                    : () => onDeliveryModeChanged!(mode.other),
                icon: Icon(mode.other.switchIcon),
              ),
            if (showCapture)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .5,
                ),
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
            if (onEndCapture != null ||
                onExpand != null ||
                onShowCommands != null ||
                onShowAgentInfo != null)
              // PopupMenuButton 会压入新路由，触发页面的离页停麦逻辑。
              MenuAnchor(
                menuChildren: [
                  if (onShowCommands != null)
                    MenuItemButton(
                      key: const ValueKey('hands-free-show-commands'),
                      onPressed: onShowCommands,
                      leadingIcon: const Icon(Icons.settings_voice_outlined),
                      child: const Text('可用口令'),
                    ),
                  if (onShowAgentInfo != null)
                    MenuItemButton(
                      key: const ValueKey('hands-free-agent-info'),
                      onPressed: onShowAgentInfo,
                      leadingIcon: const Icon(Icons.info_outline),
                      child: const Text('助手信息'),
                    ),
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
          children: [controls, if (stacked && showStatus) state],
        );
      },
    );
  }
}

enum AssistantAvatarMood { idle, listening, thinking, speaking, error }

enum AssistantAvatarReactionType {
  skip,
  cancel,
  stop,
  send,
  error,
  replyArrived,
  needsRepeat,
  retry,
  rerecord,

  /// 交付形态切换（语音↔文字，§11.47）：左右轻移一下。
  modeSwitch,
}

@immutable
class AssistantAvatarReaction {
  const AssistantAvatarReaction(this.type, this.id);

  final AssistantAvatarReactionType type;
  final int id;

  @override
  bool operator ==(Object other) =>
      other is AssistantAvatarReaction && other.type == type && other.id == id;

  @override
  int get hashCode => Object.hash(type, id);
}

/// 助手头像：字母头像 + 状态环 + 一次性短反应，不画完整人脸。
///
/// 状态环只消费真实 `inputLevel`（监听时），短反应只在命令真正生效后
/// 播放一次；减少动效时保持静态，不引入无限循环动画。传入 `onTap` 时
/// 可打开助手只读配置（文字模式顶栏头像）；语音模式大头像不接点按，
/// 避免通话中误触弹层（§11.50）。
class AssistantAvatar extends StatefulWidget {
  const AssistantAvatar({
    super.key,
    required this.initial,
    required this.mood,
    this.reaction,
    this.level,
    this.onTap,
    this.semanticLabel,
    this.size = 36,
  });

  final String initial;
  final AssistantAvatarMood mood;
  final AssistantAvatarReaction? reaction;
  final ValueListenable<double>? level;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final double size;

  @override
  State<AssistantAvatar> createState() => _AssistantAvatarState();
}

class _AssistantAvatarState extends State<AssistantAvatar>
    with TickerProviderStateMixin {
  late final AnimationController _reactionController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    value: 1,
  );

  /// 形态切换（思考 / 执行 / 回答 / 倾听 / 出错）时的有限脉冲。
  ///
  /// 只在形态真的变了才播一次，不是无限循环：减少动效时静止，测试可以
  /// `pumpAndSettle`（§11.46 的动画判据不变）。
  late final AnimationController _moodController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    value: 1,
  );
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      _reactionController
        ..stop()
        ..value = 1;
      _moodController
        ..stop()
        ..value = 1;
    }
  }

  @override
  void didUpdateWidget(AssistantAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.reaction;
    if (next != null && next.id != oldWidget.reaction?.id) {
      if (_reduceMotion) {
        _reactionController.value = 1;
      } else {
        _reactionController.forward(from: 0);
      }
    }
    if (widget.mood != oldWidget.mood) {
      if (_reduceMotion) {
        _moodController.value = 1;
      } else {
        _moodController.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _reactionController.dispose();
    _moodController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (background, foreground) = switch (widget.mood) {
      AssistantAvatarMood.idle => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
      AssistantAvatarMood.error => (
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      _ => (scheme.primaryContainer, scheme.onPrimaryContainer),
    };
    final accent = switch (widget.mood) {
      AssistantAvatarMood.idle => scheme.outline,
      AssistantAvatarMood.error => scheme.error,
      _ => scheme.primary,
    };
    final level = widget.level;

    Widget visual(double inputLevel) {
      final normalized = inputLevel.clamp(0.0, 1.0);
      final listening = widget.mood == AssistantAvatarMood.listening;
      final (baseAlpha, baseWidth) = switch (widget.mood) {
        // 思考中与回答中是两种不同的「在进行」：靠环的轻重区分，不引新配色。
        AssistantAvatarMood.thinking => (.55, 2.5),
        AssistantAvatarMood.speaking => (.75, 2.5),
        AssistantAvatarMood.error => (.8, 2.5),
        _ => (.45, 2.0),
      };
      final ringAlpha = listening ? .35 + .5 * normalized : baseAlpha;
      final ringWidth = listening ? 2.0 + 2.0 * normalized : baseWidth;
      return Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: background,
          shape: BoxShape.circle,
          border: Border.all(
            color: accent.withValues(alpha: ringAlpha),
            width: ringWidth,
          ),
          boxShadow: listening && normalized > .02
              ? [
                  BoxShadow(
                    color: accent.withValues(alpha: .18 * normalized),
                    blurRadius: 8 + 8 * normalized,
                  ),
                ]
              : null,
        ),
        alignment: Alignment.center,
        child: Text(
          widget.initial,
          maxLines: 1,
          style: theme.textTheme.titleMedium?.copyWith(
            color: foreground,
            fontWeight: FontWeight.w600,
            height: 1,
          ),
        ),
      );
    }

    final content =
        level != null && widget.mood == AssistantAvatarMood.listening
        ? ValueListenableBuilder<double>(
            valueListenable: level,
            builder: (_, value, _) => visual(value),
          )
        : visual(0);
    final reaction = widget.reaction;
    final animated = AnimatedBuilder(
      animation: Listenable.merge([_reactionController, _moodController]),
      child: content,
      builder: (context, child) {
        // 形态脉冲：一次有限的轻微放大，表示状态真的换了一段。
        final pulse = _reduceMotion
            ? 0.0
            : math.sin(math.pi * _moodController.value) *
                  (_moodController.isAnimating ? 1 : 0);
        Widget next = Transform.scale(scale: 1 + .05 * pulse, child: child);
        if (reaction == null || _reduceMotion) return next;
        final t = Curves.easeOutCubic.transform(_reactionController.value);
        final motion = _avatarMotion(reaction.type, t);
        return Transform.translate(
          offset: Offset(motion.dx, motion.dy),
          child: Transform.rotate(
            angle: motion.rotation,
            child: Transform.scale(scale: motion.scale, child: next),
          ),
        );
      },
    );
    // 触控目标不小于 48dp；大尺寸头像（语音模式 96/64）不能被 48 的
    // 外壳压回 48（§11.50）。
    final box = math.max(48.0, widget.size);
    final target = SizedBox(
      width: box,
      height: box,
      child: Center(child: RepaintBoundary(child: animated)),
    );
    final label = widget.semanticLabel ?? widget.initial;
    if (widget.onTap == null) {
      return Semantics(label: label, child: target);
    }
    return Tooltip(
      message: '查看助手配置',
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: Material(
          color: Colors.transparent,
          child: InkResponse(onTap: widget.onTap, radius: 24, child: target),
        ),
      ),
    );
  }
}

({double dx, double dy, double rotation, double scale}) _avatarMotion(
  AssistantAvatarReactionType type,
  double t,
) {
  final envelope = math.sin(math.pi * t);
  return switch (type) {
    AssistantAvatarReactionType.skip => (
      dx: 7 * envelope,
      dy: 0,
      rotation: 0,
      scale: 1 + .03 * envelope,
    ),
    AssistantAvatarReactionType.cancel => (
      dx: 0,
      dy: 0,
      rotation: .12 * math.sin(2 * math.pi * t) * (1 - t),
      scale: 1,
    ),
    AssistantAvatarReactionType.stop => (
      dx: 0,
      dy: 1.5 * envelope,
      rotation: 0,
      scale: 1 - .07 * envelope,
    ),
    AssistantAvatarReactionType.send => (
      dx: 0,
      dy: -5 * envelope,
      rotation: 0,
      scale: 1 + .04 * envelope,
    ),
    AssistantAvatarReactionType.error => (
      dx: 5 * math.sin(3 * math.pi * t) * (1 - t),
      dy: 0,
      rotation: 0,
      scale: 1,
    ),
    AssistantAvatarReactionType.replyArrived => (
      dx: 0,
      dy: -3 * envelope,
      rotation: 0,
      scale: 1 + .05 * envelope,
    ),
    AssistantAvatarReactionType.needsRepeat => (
      dx: 0,
      dy: 0,
      rotation: -.12 * envelope,
      scale: 1,
    ),
    AssistantAvatarReactionType.retry => (
      dx: 0,
      dy: -2 * math.sin(2 * math.pi * t),
      rotation: .08 * math.sin(2 * math.pi * t),
      scale: 1,
    ),
    AssistantAvatarReactionType.rerecord => (
      dx: -4 * envelope,
      dy: 0,
      rotation: 0,
      scale: 1 - .03 * envelope,
    ),
    // 换形态是布局变化，头像只轻推一下示意「我换了个样子」，不旋转。
    AssistantAvatarReactionType.modeSwitch => (
      dx: 6 * envelope,
      dy: 0,
      rotation: 0,
      scale: 1 + .02 * envelope,
    ),
  };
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
          KeyedSubtree(
            key: bodyKey,
            child: Text(
              reply,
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
