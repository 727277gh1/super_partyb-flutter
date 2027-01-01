import 'package:flutter/foundation.dart';

/// 助手「气泡勾勾」的 16 个主阶段。
///
/// 主阶段只表达客户端可核实的运行状态；没有独立事件的内部步骤不单列，
/// 合并为 `transcribing` / `understanding` / `thinking`。
enum AssistantPresenceStage {
  unavailable,
  idle,
  connecting,
  listening,
  transcribing,
  understanding,
  awaitingUser,
  sending,
  waiting,
  thinking,
  tooling,
  replying,
  preparingSpeech,
  speaking,
  paused,
  error,
}

/// 角色配色族：品牌青 / 暖橙 / 错误 / 静音灰。
enum AssistantPresenceTone { brand, warm, error, muted }

/// 与主阶段正交的修饰位；不抢主阶段，只补一层状态说明。
@immutable
class AssistantPresenceModifiers {
  const AssistantPresenceModifiers({
    this.muted = false,
    this.needsConfirmation = false,
    this.needsChoice = false,
    this.historyReview = false,
    this.textMode = false,
    this.reducedMotion = false,
    this.background = false,
    this.dragging = false,
    this.attachmentsLoading = false,
    this.oversizedAttachment = false,
    this.editPending = false,
    this.fillBusy = false,
    this.retrying = false,
    this.blockedByMainWindow = false,
    this.partialTts = false,
    this.turnCompleted = false,
  });

  final bool muted;
  final bool needsConfirmation;
  final bool needsChoice;
  final bool historyReview;
  final bool textMode;
  final bool reducedMotion;
  final bool background;
  final bool dragging;
  final bool attachmentsLoading;
  final bool oversizedAttachment;
  final bool editPending;
  final bool fillBusy;
  final bool retrying;
  final bool blockedByMainWindow;
  final bool partialTts;
  final bool turnCompleted;

  bool get any =>
      muted ||
      needsConfirmation ||
      needsChoice ||
      historyReview ||
      textMode ||
      reducedMotion ||
      background ||
      dragging ||
      attachmentsLoading ||
      oversizedAttachment ||
      editPending ||
      fillBusy ||
      retrying ||
      blockedByMainWindow ||
      partialTts ||
      turnCompleted;

  /// 视觉上需要占用「唯一辅助徽记」的修饰位优先级（高 → 低）。
  ///
  /// 对勾是外圈左上角的主完成徽记，不占这个辅助位；这里只选一个角标，
  /// 避免多个提示同时挤在角色旁边。
  AssistantPresenceModifierCue get cue {
    if (muted) return AssistantPresenceModifierCue.muted;
    if (historyReview) return AssistantPresenceModifierCue.historyReview;
    if (oversizedAttachment) {
      return AssistantPresenceModifierCue.oversizedAttachment;
    }
    if (editPending) return AssistantPresenceModifierCue.editPending;
    if (retrying) return AssistantPresenceModifierCue.retrying;
    if (blockedByMainWindow) {
      return AssistantPresenceModifierCue.blockedByMainWindow;
    }
    if (fillBusy) return AssistantPresenceModifierCue.fillBusy;
    if (attachmentsLoading) {
      return AssistantPresenceModifierCue.attachmentsLoading;
    }
    if (partialTts) return AssistantPresenceModifierCue.partialTts;
    if (needsConfirmation) {
      return AssistantPresenceModifierCue.needsConfirmation;
    }
    if (needsChoice) return AssistantPresenceModifierCue.needsChoice;
    if (dragging) return AssistantPresenceModifierCue.dragging;
    return AssistantPresenceModifierCue.none;
  }

  AssistantPresenceModifiers copyWith({
    bool? muted,
    bool? needsConfirmation,
    bool? needsChoice,
    bool? historyReview,
    bool? textMode,
    bool? reducedMotion,
    bool? background,
    bool? dragging,
    bool? attachmentsLoading,
    bool? oversizedAttachment,
    bool? editPending,
    bool? fillBusy,
    bool? retrying,
    bool? blockedByMainWindow,
    bool? partialTts,
    bool? turnCompleted,
  }) => AssistantPresenceModifiers(
    muted: muted ?? this.muted,
    needsConfirmation: needsConfirmation ?? this.needsConfirmation,
    needsChoice: needsChoice ?? this.needsChoice,
    historyReview: historyReview ?? this.historyReview,
    textMode: textMode ?? this.textMode,
    reducedMotion: reducedMotion ?? this.reducedMotion,
    background: background ?? this.background,
    dragging: dragging ?? this.dragging,
    attachmentsLoading: attachmentsLoading ?? this.attachmentsLoading,
    oversizedAttachment: oversizedAttachment ?? this.oversizedAttachment,
    editPending: editPending ?? this.editPending,
    fillBusy: fillBusy ?? this.fillBusy,
    retrying: retrying ?? this.retrying,
    blockedByMainWindow: blockedByMainWindow ?? this.blockedByMainWindow,
    partialTts: partialTts ?? this.partialTts,
    turnCompleted: turnCompleted ?? this.turnCompleted,
  );

  @override
  bool operator ==(Object other) =>
      other is AssistantPresenceModifiers &&
      other.muted == muted &&
      other.needsConfirmation == needsConfirmation &&
      other.needsChoice == needsChoice &&
      other.historyReview == historyReview &&
      other.textMode == textMode &&
      other.reducedMotion == reducedMotion &&
      other.background == background &&
      other.dragging == dragging &&
      other.attachmentsLoading == attachmentsLoading &&
      other.oversizedAttachment == oversizedAttachment &&
      other.editPending == editPending &&
      other.fillBusy == fillBusy &&
      other.retrying == retrying &&
      other.blockedByMainWindow == blockedByMainWindow &&
      other.partialTts == partialTts &&
      other.turnCompleted == turnCompleted;

  @override
  int get hashCode => Object.hash(
    muted,
    needsConfirmation,
    needsChoice,
    historyReview,
    textMode,
    reducedMotion,
    background,
    dragging,
    attachmentsLoading,
    oversizedAttachment,
    editPending,
    fillBusy,
    retrying,
    blockedByMainWindow,
    partialTts,
    turnCompleted,
  );
}

/// 角色旁唯一辅助徽记的语义；由 [AssistantPresenceModifiers.cue] 裁决。
enum AssistantPresenceModifierCue {
  none,
  muted,
  historyReview,
  oversizedAttachment,
  editPending,
  retrying,
  blockedByMainWindow,
  fillBusy,
  attachmentsLoading,
  partialTts,
  needsConfirmation,
  needsChoice,
  dragging,
}

/// 视图层派生的不可变状态模型；不改变任何业务转移。
@immutable
class AssistantPresence {
  const AssistantPresence({
    required this.stage,
    this.modifiers = const AssistantPresenceModifiers(),
  });

  final AssistantPresenceStage stage;
  final AssistantPresenceModifiers modifiers;

  AssistantPresenceTone get tone => switch (stage) {
    AssistantPresenceStage.unavailable ||
    AssistantPresenceStage.paused => AssistantPresenceTone.muted,
    AssistantPresenceStage.awaitingUser => AssistantPresenceTone.warm,
    AssistantPresenceStage.error => AssistantPresenceTone.error,
    _ => AssistantPresenceTone.brand,
  };

  /// 工具执行节点单独用暖橙，不改气泡本体配色。
  bool get toolRing => stage == AssistantPresenceStage.tooling;

  AssistantPresence copyWith({
    AssistantPresenceStage? stage,
    AssistantPresenceModifiers? modifiers,
  }) => AssistantPresence(
    stage: stage ?? this.stage,
    modifiers: modifiers ?? this.modifiers,
  );

  @override
  bool operator ==(Object other) =>
      other is AssistantPresence &&
      other.stage == stage &&
      other.modifiers == modifiers;

  @override
  int get hashCode => Object.hash(stage, modifiers);
}

@immutable
class AssistantAvatarRingStyle {
  const AssistantAvatarRingStyle({
    required this.opacity,
    required this.width,
    required this.dashed,
  });

  final double opacity;
  final double width;
  final bool dashed;

  @override
  bool operator ==(Object other) =>
      other is AssistantAvatarRingStyle &&
      other.opacity == opacity &&
      other.width == width &&
      other.dashed == dashed;

  @override
  int get hashCode => Object.hash(opacity, width, dashed);
}

/// 星环本体的固定样式：几何、线宽、透明度不随阶段变化。
///
/// 状态差异全部画在星环上的动画层（节点、小球、徽记、流线、光晕），
/// 监听强度也驱动叠加层而不是改星环本体。
const AssistantAvatarRingStyle kAssistantAvatarRingStyle =
    AssistantAvatarRingStyle(opacity: .52, width: 3.6, dashed: false);

/// 兼容旧入口：返回固定星环样式，不再按阶段切换主体。
AssistantAvatarRingStyle assistantAvatarRingStyle(
  AssistantPresenceStage stage, {
  double inputLevel = 0,
}) => kAssistantAvatarRingStyle;

/// 星环上累积的活动小球类型。
enum AssistantAvatarRingTokenKind { thinking, tooling }

/// 一个正在星环上移动/停留的活动小球。
///
/// 由 `AssistantAvatar` 的累积队列驱动；`progress` 从 0（Agent 角标侧）到
/// 1（目标位置）。不参与业务状态，只做视觉承接。
@immutable
class AssistantAvatarRingToken {
  const AssistantAvatarRingToken({required this.kind, required this.progress});

  final AssistantAvatarRingTokenKind kind;
  final double progress;

  @override
  bool operator ==(Object other) =>
      other is AssistantAvatarRingToken &&
      other.kind == kind &&
      other.progress == progress;

  @override
  int get hashCode => Object.hash(kind, progress);
}
