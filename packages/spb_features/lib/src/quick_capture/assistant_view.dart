import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';
import 'package:spb_domain/spb_domain.dart';

import '../chat/assistant_message_bubble.dart';
import 'assistant_avatar_painter.dart';
import 'assistant_presence.dart';

part 'assistant_activity.dart';
part 'assistant_view_widgets.dart';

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
      ? Icons.graphic_eq
      : Icons.chat_bubble;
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
    this.avatarPresence,
    this.avatarReaction,
    this.avatarLevel,
    this.onAvatarTap,
    this.compact = false,
    this.deliveryMode,
    this.onDeliveryModeChanged,
    this.onShowCommands,
    this.onShowVoiceGuide,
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
  final AssistantPresence? avatarPresence;
  final AssistantAvatarReaction? avatarReaction;
  final ValueListenable<double>? avatarLevel;
  final VoidCallback? onAvatarTap;
  final bool compact;
  final VoiceHandsFreeDeliveryMode? deliveryMode;
  final ValueChanged<VoiceHandsFreeDeliveryMode>? onDeliveryModeChanged;

  /// 按需展开「可用口令」（不再常驻小字提示）。
  final VoidCallback? onShowCommands;

  /// 语音/文字两种形态的使用说明。
  final VoidCallback? onShowVoiceGuide;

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
            presence: avatarPresence,
            agentInitial: identity.initial,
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
        // 文字模式的主体是对话流与输入区，状态只是副标题；不再比标题大。
        style: theme.textTheme.titleMedium?.copyWith(
          color: statusColor,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    // 壳内（移动端）才有抽屉：桌面没有 SpbDrawerScope，不占位。
    final hasDrawer = SpbDrawerScope.maybeOf(context) != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            !compact &&
            constraints.maxWidth < MediaQuery.textScalerOf(context).scale(480);
        final controls = Row(
          children: [
            if (hasDrawer) ...[
              const SpbDrawerButton(),
              const SizedBox(width: SpbSpacing.xs),
            ],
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
              if (constraints.maxWidth >= 600)
                Tooltip(
                  message: '切换到${mode.other.label}模式',
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('hands-free-mode-toggle'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      visualDensity: VisualDensity.standard,
                      padding: const EdgeInsets.symmetric(
                        horizontal: SpbSpacing.md,
                      ),
                    ),
                    onPressed: onDeliveryModeChanged == null
                        ? null
                        : () {
                            SpbHaptics.selectionClick(context);
                            onDeliveryModeChanged!(mode.other);
                          },
                    icon: Icon(mode.other.switchIcon),
                    label: Text(mode.other.label),
                  ),
                )
              else
                IconButton.filledTonal(
                  key: const ValueKey('hands-free-mode-toggle'),
                  tooltip: '切换到${mode.other.label}模式',
                  onPressed: onDeliveryModeChanged == null
                      ? null
                      : () {
                          SpbHaptics.selectionClick(context);
                          onDeliveryModeChanged!(mode.other);
                        },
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
                onShowVoiceGuide != null ||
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
                  if (onShowVoiceGuide != null)
                    MenuItemButton(
                      key: const ValueKey('hands-free-voice-guide'),
                      onPressed: onShowVoiceGuide,
                      leadingIcon: const Icon(Icons.help_outline),
                      child: const Text('语音模式怎么用'),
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

/// 语音球状态契约：空闲 / 开麦中 / 倾听 / 思考 / 播报 / 出错 / 不可用。
///
/// 与语音输入的生命周期一一对应：开麦中与思考中是两种不同的「正在进行」，
/// 不可用则明确表示当前没有可用的语音端点；不让用户从一句文字里猜。
enum AssistantAvatarMood {
  idle,
  connecting,
  listening,
  thinking,
  speaking,
  error,
  disabled,
}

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

/// 助手头像：气泡勾勾 + 倾斜外圈状态层 + 一次性短反应。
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
    this.presence,
    this.agentInitial,
    this.reaction,
    this.level,
    this.activity = 0,
    this.onTap,
    this.semanticLabel,
    this.size = 36,
  });

  final String initial;
  final AssistantAvatarMood mood;
  final AssistantPresence? presence;
  final String? agentInitial;
  final AssistantAvatarReaction? reaction;
  final ValueListenable<double>? level;

  /// 真实活动信号（如流式正文长度、工具步骤变化），用来推进当前状态动效。
  /// 默认 0；没有真实变化时仍由状态心跳维持有限脉冲。
  final double activity;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final double size;

  @override
  State<AssistantAvatar> createState() => _AssistantAvatarState();
}

AssistantPresenceStage _stageForAvatarMood(AssistantAvatarMood mood) =>
    switch (mood) {
      AssistantAvatarMood.idle => AssistantPresenceStage.idle,
      AssistantAvatarMood.connecting => AssistantPresenceStage.connecting,
      AssistantAvatarMood.listening => AssistantPresenceStage.listening,
      AssistantAvatarMood.thinking => AssistantPresenceStage.thinking,
      AssistantAvatarMood.speaking => AssistantPresenceStage.speaking,
      AssistantAvatarMood.error => AssistantPresenceStage.error,
      AssistantAvatarMood.disabled => AssistantPresenceStage.unavailable,
    };

AssistantPresence _presenceOf(AssistantAvatar avatar) =>
    avatar.presence ??
    AssistantPresence(stage: _stageForAvatarMood(avatar.mood));

AssistantAvatarRingTokenKind? _ringTokenKindForStage(
  AssistantPresenceStage stage,
) => switch (stage) {
  AssistantPresenceStage.thinking => AssistantAvatarRingTokenKind.thinking,
  AssistantPresenceStage.tooling => AssistantAvatarRingTokenKind.tooling,
  _ => null,
};

class _AssistantAvatarState extends State<AssistantAvatar>
    with TickerProviderStateMixin {
  late final AnimationController _reactionController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarReaction,
    value: 1,
  );

  late final AnimationController _moodController = AnimationController(
    vsync: this,
    duration: SpbDuration.slow,
    value: 1,
  );

  // 星环每拍一次，主体每两拍换向；在同一拍末尾留出无帧窗口。
  static final _pulseTravel = SpbDuration.pulse - SpbDuration.normal;
  static final _swayTravel = SpbDuration.pulse + _pulseTravel;
  late final AnimationController _overlayController = AnimationController(
    vsync: this,
    duration: _pulseTravel,
    value: 1,
  );

  late final AnimationController _breathController = AnimationController(
    vsync: this,
    duration: _swayTravel,
    value: 1,
  );
  double _breathFrom = 0;
  double _breathTo = 0;
  bool _breathVisible = false;

  /// 摆动标量 [−1, 1]；静止时为 null。
  double? get _breath {
    if (!_breathVisible) return null;
    final v = _breathController.value.clamp(0.0, 1.0);
    final eased = (1 - math.cos(math.pi * v)) / 2;
    return _breathFrom + (_breathTo - _breathFrom) * eased;
  }

  /// 主阶段切换时五官形变（胶囊眼插值 / 线条眼先闭后开）的进度。
  late final AnimationController _faceController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarFace,
    value: 1,
  );

  // 主体与高光可以跨越表情切换，保留起摆时的动作直到自然收尾。
  AssistantPresenceStage? _bodyStage;
  late final AnimationController _bodyController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarBody,
    value: 1,
  );
  late final AnimationController _highlightController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarHighlight,
    value: 1,
  );
  late final AnimationController _eyesController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarBlink,
    value: 1,
  );
  late final AnimationController _mouthController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarFace,
    value: 1,
  );

  /// 思考/工具活动小球各自的一次性行程控制器（从 Agent 侧出发）。
  ///
  /// 同一段活动里同类小球只保留一个；后续状态切换不重启动画；进入回复
  /// 数据流时直接清空队列（跳过排队中的中间动画）。仍然都是有限动画。
  late final AnimationController _thinkingTokenController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarRingTravel,
    value: 1,
  );
  late final AnimationController _toolingTokenController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarRingTravel,
    value: 1,
  );
  final List<AssistantAvatarRingTokenKind> _tokenKinds = [];
  final Map<AssistantAvatarRingTokenKind, double> _tokenDelays = {};
  bool _reduceMotion = false;
  bool _initializedTokens = false;
  Timer? _heartbeatTimer;

  /// 主阶段切换时用于五官/外圈细节的短交叉过渡；修饰位变化不重画旧形态。
  AssistantPresence? _transitionFrom;

  /// 当前真正绘制的状态与待播的最新状态。
  ///
  /// 当前表情过渡播完再切到最新状态；跳过已经过期的中间状态。
  late AssistantPresence _visualPresence;
  AssistantPresence? _pendingPresence;
  bool _sequenceActive = false;

  /// 只等五官形变或修饰位脉冲完成，不等主体、高光或滑动小球。
  late final AnimationController _sequenceController = AnimationController(
    vsync: this,
    duration: SpbDuration.avatarFace,
    value: 1,
  )..addStatusListener(_onSequenceStatus);

  @override
  void initState() {
    super.initState();
    _visualPresence = _presenceOf(widget);
    _thinkingTokenController.addStatusListener(_onThinkingTokenStatus);
    _toolingTokenController.addStatusListener(_onToolingTokenStatus);
    _breathController.addStatusListener(_onBreathStatus);
  }

  /// 回中结束后不再给 painter 传入轻摆。
  void _onBreathStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    if (!_breathVisible || _breathTo != 0) return;
    setState(() {
      _breathVisible = false;
      _breathFrom = 0;
      _breathTo = 0;
    });
  }

  void _retireBreath() {
    if (!_breathVisible || _breathTo == 0) return;
    _breathFrom = _breath ?? 0;
    _breathTo = 0;
    _breathController
      ..duration = _pulseTravel
      ..forward(from: 0);
  }

  void _onThinkingTokenStatus(AnimationStatus status) =>
      _onTokenStatus(AssistantAvatarRingTokenKind.thinking, status);

  void _onToolingTokenStatus(AnimationStatus status) =>
      _onTokenStatus(AssistantAvatarRingTokenKind.tooling, status);

  void _onTokenStatus(
    AssistantAvatarRingTokenKind kind,
    AnimationStatus status,
  ) {
    if (status != AnimationStatus.completed) return;
    if (!mounted || !_tokenKinds.contains(kind)) return;
    setState(() {
      _tokenKinds.remove(kind);
      _tokenDelays.remove(kind);
    });
  }

  /// 倾听由真实电平驱动，和空闲一样不启动心跳。
  bool _isOngoingStage(AssistantPresenceStage stage) => switch (stage) {
    AssistantPresenceStage.connecting ||
    AssistantPresenceStage.transcribing ||
    AssistantPresenceStage.understanding ||
    AssistantPresenceStage.sending ||
    AssistantPresenceStage.waiting ||
    AssistantPresenceStage.thinking ||
    AssistantPresenceStage.tooling ||
    AssistantPresenceStage.replying ||
    AssistantPresenceStage.preparingSpeech ||
    AssistantPresenceStage.speaking => true,
    _ => false,
  };

  /// 活动阶段之间复用同一个时钟，避免频繁切换工具或修饰位推迟下一拍。
  void _syncHeartbeat() {
    if (!_reduceMotion && _isOngoingStage(_visualPresence.stage)) {
      _heartbeatTimer ??= Timer.periodic(SpbDuration.pulse, _onHeartbeat);
    } else {
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
    }
  }

  void _onHeartbeat(Timer timer) {
    if (!mounted || _reduceMotion || !_isOngoingStage(_visualPresence.stage)) {
      return;
    }
    if (!_overlayController.isAnimating) _overlayController.forward(from: 0);
    if (timer.tick % 4 == 0 && !_eyesController.isAnimating) {
      _eyesController.forward(from: 0);
    }
    // 首拍从中心走半程；之后每两拍走一个完整单程，端点处速度为零。
    if (timer.tick == 1 || timer.tick.isEven) {
      _breathFrom = _breath ?? 0;
      _breathTo = _breathTo > 0 ? -1 : 1;
      _breathVisible = true;
      _breathController
        ..duration = timer.tick == 1 ? _pulseTravel : _swayTravel
        ..forward(from: 0);
    }
    // 小球跟随真实阶段，不在表情排队时重新发出已过期的工作提示。
    if (timer.tick.isEven) _onActivityChanged();
  }

  /// 真实活动信号（流式正文长度 / 工具步骤变化）只推进已有动效：
  /// 回复阶段的信息流相位直接由 painter 读取 [AssistantAvatar.activity]，
  /// 这里不重置任何控制器；思考/工具阶段仅在当前没有同类小球在途时
  /// 发一颗新的，在途的小球走到终点淡出，不被拉回起点。
  void _onActivityChanged() {
    if (!mounted || _reduceMotion) return;
    final kind = _ringTokenKindForStage(_presenceOf(widget).stage);
    if (kind != null) _emitToken(kind);
  }

  void _onSequenceStatus(AnimationStatus status) {
    if (!_sequenceActive) return;
    if (status == AnimationStatus.completed) {
      _sequenceActive = false;
      _flushPendingPresence();
    }
  }

  void _startSequence(Duration duration) {
    _sequenceController.duration = duration;
    _sequenceActive = true;
    _sequenceController.forward(from: 0);
  }

  void _stopSequence() {
    _sequenceActive = false;
    _sequenceController
      ..stop()
      ..value = 1;
  }

  /// 开始播放目标状态的表情；期间只记录最新待播状态。
  void _beginPresenceTransition(AssistantPresence target) {
    final from = _visualPresence;
    _pendingPresence = null;
    if (target == from) return;
    _visualPresence = target;
    _syncHeartbeat();
    if (!_isOngoingStage(target.stage)) _retireBreath();
    if (_reduceMotion) {
      _stopSequence();
      _transitionFrom = null;
      _moodController
        ..stop()
        ..value = 1;
      _stopLocalMotion();
      return;
    }
    final stageChanged = target.stage != from.stage;
    if (!stageChanged) {
      _transitionFrom = null;
      _moodController.forward(from: 0);
      _startSequence(SpbDuration.slow);
      return;
    }
    final thinkingToolingSwap =
        (from.stage == AssistantPresenceStage.thinking &&
            target.stage == AssistantPresenceStage.tooling) ||
        (from.stage == AssistantPresenceStage.tooling &&
            target.stage == AssistantPresenceStage.thinking);
    if (thinkingToolingSwap) {
      // 思考↔工具只换星环 overlay；不重启主体局部动效，也不占用序列。
      _transitionFrom = null;
      return;
    }
    _transitionFrom = from;
    _startLocalMotion(target.stage);
    _moodController.forward(from: 0);
    _faceController.forward(from: 0);
    _startSequence(SpbDuration.avatarFace);
  }

  void _flushPendingPresence() {
    final pending = _pendingPresence;
    if (pending == null) return;
    _pendingPresence = null;
    if (_reduceMotion) {
      setState(() {
        _visualPresence = pending;
        _transitionFrom = null;
      });
      _syncHeartbeat();
      _moodController
        ..stop()
        ..value = 1;
      _stopLocalMotion();
      return;
    }
    if (pending == _visualPresence) return;
    setState(() => _beginPresenceTransition(pending));
  }

  AnimationController _tokenController(AssistantAvatarRingTokenKind kind) =>
      switch (kind) {
        AssistantAvatarRingTokenKind.thinking => _thinkingTokenController,
        AssistantAvatarRingTokenKind.tooling => _toolingTokenController,
      };

  bool _supportsLocalMotion(AssistantPresenceStage stage) => switch (stage) {
    AssistantPresenceStage.unavailable ||
    AssistantPresenceStage.paused ||
    AssistantPresenceStage.error => false,
    _ => true,
  };

  void _stopLocalMotion() {
    _bodyController
      ..stop()
      ..value = 1;
    _highlightController
      ..stop()
      ..value = 1;
    _eyesController
      ..stop()
      ..value = 1;
    _mouthController
      ..stop()
      ..value = 1;
    _overlayController
      ..stop()
      ..value = 1;
    _breathController
      ..stop()
      ..value = 1;
    _breathVisible = false;
    _breathFrom = 0;
    _breathTo = 0;
    _faceController
      ..stop()
      ..value = 1;
  }

  void _startLocalMotion(AssistantPresenceStage stage) {
    if (_reduceMotion || !_supportsLocalMotion(stage)) {
      _stopLocalMotion();
      return;
    }
    if (!_bodyController.isAnimating) {
      _bodyStage = stage;
      _bodyController.forward(from: 0);
    }
    if (!_highlightController.isAnimating) {
      _highlightController.forward(from: 0);
    }
    _eyesController.forward(from: 0);
    _mouthController.forward(from: 0);
    if (!_overlayController.isAnimating) _overlayController.forward(from: 0);
  }

  void _clearTokens() {
    for (final kind in _tokenKinds) {
      _tokenController(kind).stop();
    }
    _tokenKinds.clear();
    _tokenDelays.clear();
  }

  void _emitToken(AssistantAvatarRingTokenKind kind) {
    if (_reduceMotion || widget.size <= 48) return;
    if (_tokenKinds.contains(kind)) return;
    final delay = _tokenKinds.isEmpty
        ? 0.0
        : (_tokenController(_tokenKinds.last).value < 1 ? .22 : 0.0);
    _tokenKinds.add(kind);
    _tokenDelays[kind] = delay;
    _tokenController(kind).forward(from: 0);
  }

  void _syncTokenForStage(AssistantPresenceStage stage) {
    if (_reduceMotion || widget.size <= 48) {
      _clearTokens();
      return;
    }
    final kind = _ringTokenKindForStage(stage);
    if (kind == null) {
      _clearTokens();
      return;
    }
    _emitToken(kind);
  }

  List<AssistantAvatarRingToken> _ringTokens() {
    if (_reduceMotion || _tokenKinds.isEmpty) return const [];
    return [
      for (final kind in _tokenKinds)
        AssistantAvatarRingToken(kind: kind, progress: _tokenProgress(kind)),
    ];
  }

  double _tokenProgress(AssistantAvatarRingTokenKind kind) {
    final delay = _tokenDelays[kind] ?? 0;
    final raw = _tokenController(kind).value;
    final p = ((raw - delay) / (1 - delay)).clamp(0.0, 1.0);
    return (1 - math.cos(math.pi * p)) / 2;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      _stopSequence();
      _pendingPresence = null;
      _visualPresence = _presenceOf(widget);
      _transitionFrom = null;
      _reactionController
        ..stop()
        ..value = 1;
      _moodController
        ..stop()
        ..value = 1;
      _stopLocalMotion();
      _clearTokens();
    } else if (!_initializedTokens) {
      _initializedTokens = true;
      _syncTokenForStage(_presenceOf(widget).stage);
    }
    _syncHeartbeat();
  }

  @override
  void didUpdateWidget(AssistantAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldPresence = _presenceOf(oldWidget);
    final newPresence = _presenceOf(widget);
    final presenceChanged = newPresence != oldPresence;
    final activityChanged = widget.activity != oldWidget.activity;
    if (newPresence.stage != oldPresence.stage) {
      _syncTokenForStage(newPresence.stage);
    }
    if (!presenceChanged) {
      if (activityChanged) _onActivityChanged();
      _syncReaction(oldWidget);
      return;
    }
    if (_reduceMotion) {
      _stopSequence();
      _pendingPresence = null;
      _visualPresence = newPresence;
      _transitionFrom = null;
      _syncHeartbeat();
      _moodController
        ..stop()
        ..value = 1;
      _stopLocalMotion();
      _syncReaction(oldWidget);
      return;
    }
    if (_sequenceActive) {
      // 完整播完当前动效前不打断；只保留最新状态，过期中间状态直接跳过。
      _pendingPresence = newPresence == _visualPresence ? null : newPresence;
      _syncReaction(oldWidget);
      return;
    }
    if (newPresence == _visualPresence) {
      _syncReaction(oldWidget);
      return;
    }
    _beginPresenceTransition(newPresence);
    _syncReaction(oldWidget);
  }

  /// 一次性短反应（发送/出错/换形态…）只在阶段动效序列空闲时播放。
  ///
  /// 「发送」这类反应与阶段切换总是同时发生，叠加后等于一次切换做两个
  /// 动作；此时只保留阶段动效（§2.5「一次切换只做一个主动作」）。
  void _syncReaction(AssistantAvatar oldWidget) {
    final next = widget.reaction;
    if (next == null || next.id == oldWidget.reaction?.id) return;
    if (_reduceMotion || _sequenceActive) {
      _reactionController.value = 1;
      return;
    }
    _reactionController.forward(from: 0);
  }

  @override
  void dispose() {
    _heartbeatTimer?.cancel();
    _reactionController.dispose();
    _moodController.dispose();
    _overlayController.dispose();
    _bodyController.dispose();
    _highlightController.dispose();
    _eyesController.dispose();
    _mouthController.dispose();
    _breathController.dispose();
    _faceController.dispose();
    _thinkingTokenController.dispose();
    _toolingTokenController.dispose();
    _sequenceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final presence = _visualPresence;
    final palette = AssistantAvatarPalette.fromTheme(
      theme,
      warmAccent: SpbBrandColors.of(context).highlight,
    );
    final level = widget.level;
    final listening = presence.stage == AssistantPresenceStage.listening;
    final levelActive =
        !_reduceMotion &&
        level != null &&
        (listening ||
            presence.stage == AssistantPresenceStage.speaking ||
            presence.stage == AssistantPresenceStage.transcribing);
    final agentInitial = widget.agentInitial ?? widget.initial;

    Widget visual(
      double inputLevel,
      double motion,
      double transition,
      double overlayMotion,
      double bodyMotion,
      double highlightMotion,
      double eyesMotion,
      double mouthMotion,
      List<AssistantAvatarRingToken> tokens,
      double? breath,
    ) => SizedBox.square(
      dimension: widget.size,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: AssistantAvatarPainter(
            size: widget.size,
            presence: presence,
            previousPresence: _transitionFrom,
            palette: palette,
            agentInitial: agentInitial,
            inputLevel: inputLevel,
            activity: _reduceMotion ? 0 : widget.activity,
            motion: motion,
            overlayMotion: overlayMotion,
            bodyStage: _bodyController.isAnimating ? _bodyStage : null,
            bodyMotion: bodyMotion,
            highlightMotion: highlightMotion,
            eyesMotion: eyesMotion,
            mouthMotion: mouthMotion,
            tokens: tokens,
            transition: transition,
            breath: breath,
          ),
        ),
      ),
    );

    final reaction = widget.reaction;
    final animated = AnimatedBuilder(
      animation: Listenable.merge([
        _reactionController,
        _moodController,
        _overlayController,
        _bodyController,
        _highlightController,
        _eyesController,
        _mouthController,
        _thinkingTokenController,
        _toolingTokenController,
        _breathController,
        _faceController,
      ]),
      builder: (context, _) {
        final motion = _reduceMotion ? 1.0 : _moodController.value;
        final transition = _reduceMotion ? 1.0 : _faceController.value;
        final overlayMotion = _reduceMotion ? 1.0 : _overlayController.value;
        final bodyMotion = _reduceMotion ? 1.0 : _bodyController.value;
        final highlightMotion = _reduceMotion
            ? 1.0
            : _highlightController.value;
        final eyesMotion = _reduceMotion ? 1.0 : _eyesController.value;
        final mouthMotion = _reduceMotion ? 1.0 : _mouthController.value;
        final breath = _reduceMotion ? null : _breath;
        final tokens = _ringTokens();
        Widget paint;
        if (levelActive) {
          paint = ValueListenableBuilder<double>(
            valueListenable: level,
            builder: (_, value, _) => visual(
              value,
              motion,
              transition,
              overlayMotion,
              bodyMotion,
              highlightMotion,
              eyesMotion,
              mouthMotion,
              tokens,
              breath,
            ),
          );
        } else {
          paint = visual(
            0,
            motion,
            transition,
            overlayMotion,
            bodyMotion,
            highlightMotion,
            eyesMotion,
            mouthMotion,
            tokens,
            breath,
          );
        }
        // 整体只做姿态（由 painter 的 stage pose 承担），不再每次状态切换
        // 都整只头像缩放一次；变化交给星环上的累积小球和有限反应。
        if (reaction == null || _reduceMotion) return paint;
        // 短反应本身已有正弦包络，不再用 easeOut 把峰值挤到开头。
        final t = _reactionController.value;
        final reactionScale = (widget.size / 96).clamp(.6, 1.25);
        final motionOffset = _avatarMotion(reaction.type, t);
        return Transform.translate(
          offset: Offset(
            motionOffset.dx * reactionScale,
            motionOffset.dy * reactionScale,
          ),
          child: Transform.rotate(
            angle: motionOffset.rotation,
            child: Transform.scale(scale: motionOffset.scale, child: paint),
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
