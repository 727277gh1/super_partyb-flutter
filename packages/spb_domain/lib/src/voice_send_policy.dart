/// 严格语音发送确认与自然语言 shadow 门控。
///
/// ## 为什么不能复用 [normalizeVoiceText]
///
/// 命令匹配的归一化会删掉所有标点、剥离开头客套语，于是
/// 「不发送」「发送吗」「把“发送”这个词翻译一下」都会被压成同一个字符串。
/// 对界面导航来说最坏结果是误跳页；对**发送**来说就是误发消息，不可撤销。
/// 所以本文件先检查 ASR 原始整句的否定/条件/疑问/引用/额外正文，再只对
/// **句末**标点做受控裁剪，最后与闭集短语精确比较。
///
/// ## 为什么自然语言默认只 shadow
///
/// 模型判 intent 与规则判整句是两条独立证据。只有同时具备「Jev 校准候选」
/// 与「经评审的本地完整语句规则/整句模板」才允许未来 enforce；当前没有任何
/// 校准数据，故 [NaturalLanguageSendGate] 只能产出 shadow 统计，不执行发送。
library;

/// 严格发送确认的闭集短语（**已裁剪句末标点后**的精确形式）。
const Set<String> strictVoiceSendPhrases = {
  '发送',
  '发送吧',
  '发出去',
  '提交',
  '确认',
  '确认发送',
  '立即发送',
};

/// 整句检查中判为「不是纯确认」的类别。
enum VoiceSendTextViolation {
  empty,
  quoted,
  negated,
  conditional,
  question,
  extraBody,
}

/// 严格匹配结果。
class StrictVoiceSendMatch {
  const StrictVoiceSendMatch({
    required this.matched,
    this.phrase,
    this.violations = const [],
  });

  final bool matched;
  final String? phrase;
  final List<VoiceSendTextViolation> violations;

  bool get hasViolation => violations.isNotEmpty;
}

const List<String> _negationTokens = [
  '不',
  '没',
  '别',
  '勿',
  '无需',
  '禁止',
  '不用',
  '不要',
  '不必',
];

const List<String> _conditionalTokens = ['如果', '假如', '要是', '若是', '只有', '除非'];

const List<String> _questionTokens = ['?', '？', '吗', '呢'];

const String _quoteChars = '"\'“”‘’「」『』';

/// ASR 在嘈杂环境里容易在句首句尾粘上标点或孤立语气词（「嗯发送」「发送，啊」），
/// 整句闭集比较会因此全部落空。这里只清理**句首句尾**的标点与纯语气词，
/// 中间正文一个字符都不动，所以「请帮我发送」「发送然后关闭」仍被判额外正文。
///
/// 否定/条件/问句/引用仍按**原始整句**判定（见 [matchStrictVoiceSend]），
/// 不在这条路径上被清理，因此「啊不发送」「嗯发送吗」照旧拒绝。
const String _boundaryPunctuation = '，、,;；:：~～…·　 ';

/// 纯语气词：本身不承载语义，贴在句首句尾只可能是识别噪声。
/// **不含「吧」**——它在闭集短语里参与语义（`发送吧`），剥掉会让「发送吧啊」
/// 退化成另一个合法短语；宁可多拒，不可扩大闭集。也不含「呀/呢」，「呢」是问句标记。
const List<String> _boundaryFillers = [
  '嗯',
  '啊',
  '呃',
  '哦',
  '喔',
  '噢',
  '唉',
  '诶',
  '欸',
  '额',
];

/// 反复剥句首句尾的标点与孤立语气词，直到稳定。
String _stripBoundaryNoise(String raw) {
  var text = raw.trim();
  var changed = true;
  while (changed) {
    changed = false;
    while (text.isNotEmpty && _boundaryPunctuation.contains(text[0])) {
      text = text.substring(1).trimLeft();
      changed = true;
    }
    while (text.isNotEmpty &&
        _boundaryPunctuation.contains(text[text.length - 1])) {
      text = text.substring(0, text.length - 1).trimRight();
      changed = true;
    }
    for (final filler in _boundaryFillers) {
      if (text.startsWith(filler)) {
        text = text.substring(filler.length).trimLeft();
        changed = true;
      }
      if (text.endsWith(filler) && text.length > filler.length) {
        text = text.substring(0, text.length - filler.length).trimRight();
        changed = true;
      }
    }
  }
  return text;
}

/// 只裁剪句末空白与句号/感叹号；**不**裁剪问号（问句不是确认）。
String _trimSentenceEnd(String raw) {
  var text = raw.trim();
  while (text.isNotEmpty) {
    final last = text.substring(text.length - 1);
    if (last == '。' || last == '.' || last == '！' || last == '!') {
      text = text.substring(0, text.length - 1).trimRight();
      continue;
    }
    break;
  }
  return text;
}

/// 对 ASR 原始整句做严格发送确认匹配。
///
/// 顺序固定：先整句证据，再句首句尾噪声与句末标点，最后闭集精确比较。
/// 任一步失败都返回 [StrictVoiceSendMatch.matched] 为 false，并带上可展示的
/// 拒绝类别（不展示正文）。
StrictVoiceSendMatch matchStrictVoiceSend(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const StrictVoiceSendMatch(
      matched: false,
      violations: [VoiceSendTextViolation.empty],
    );
  }
  final violations = <VoiceSendTextViolation>[];
  if (trimmed.split('').any(_quoteChars.contains)) {
    violations.add(VoiceSendTextViolation.quoted);
  }
  if (_negationTokens.any(trimmed.contains)) {
    violations.add(VoiceSendTextViolation.negated);
  }
  if (_conditionalTokens.any(trimmed.contains)) {
    violations.add(VoiceSendTextViolation.conditional);
  }
  if (_questionTokens.any(trimmed.contains)) {
    violations.add(VoiceSendTextViolation.question);
  }

  final candidate = _trimSentenceEnd(_stripBoundaryNoise(trimmed));
  // 「发送发送」「请帮我发送」这类多出正文的输入不属于闭集确认。
  if (!strictVoiceSendPhrases.contains(candidate)) {
    violations.add(VoiceSendTextViolation.extraBody);
  }
  if (violations.isNotEmpty) {
    return StrictVoiceSendMatch(matched: false, violations: violations);
  }
  return StrictVoiceSendMatch(matched: true, phrase: candidate);
}

/// 声纹过滤证据。**未知**与不匹配都必须拒绝自动发送，不能当成本人。
enum VoiceprintEvidence { notRequested, unknown, matched, mismatched }

/// 显式开启的自动发送设置（默认关闭）。
class VoiceSendSettings {
  const VoiceSendSettings({
    this.enabled = false,
    this.voiceprintFilterEnabled = false,
    this.calibration = const VoiceSendCalibrationEvidence.none(),
  });

  /// 用户显式试用「说完发送即发送」；默认关闭。
  final bool enabled;

  /// 是否启用了声纹过滤；启用后证据未知也不能自动发送。
  final bool voiceprintFilterEnabled;

  /// 自然语言 enforce 的校准证据；默认没有。
  final VoiceSendCalibrationEvidence calibration;
}

/// 当前草稿与运行状态快照；授权必须绑定这些版本。
class VoiceSendContext {
  const VoiceSendContext({
    required this.accountId,
    required this.sessionId,
    required this.draftText,
    required this.revision,
    required this.echoedRevision,
    required this.attachmentVersion,
    this.foreground = true,
    this.processing = false,
    this.hasPendingCandidate = false,
    this.hasRerecordTarget = false,
    this.unresolvedReentry = false,
    this.unknownAttempt = false,
    this.recoveryEpoch = 0,
  });

  final String accountId;
  final String sessionId;
  final String draftText;
  final int revision;

  /// UI 已回显的草稿版本；与 [revision] 不等时不得自动发送。
  final int echoedRevision;

  final int attachmentVersion;
  final bool foreground;
  final bool processing;
  final bool hasPendingCandidate;
  final bool hasRerecordTarget;

  /// 存在未完成的重输/重录等恢复问题：先重说或明确跳过，才能发送。
  final bool unresolvedReentry;

  /// 当前账号持有「受理结果未知」的事务：只能按原键原载荷重试，
  /// 不能凭一次语音确认另开新事务（否则会拿冻结的旧载荷当成新草稿发出）。
  final bool unknownAttempt;

  /// 重输轮次（见 `VoiceReentrySession.epoch`）：授权绑定它，跳过/重说即失效。
  final int recoveryEpoch;
}

/// 拒绝自动发送的原因。
enum VoiceSendRejection {
  disabled,
  emptyDraft,
  revisionMismatch,
  notEchoed,
  notForeground,
  processing,
  pendingCandidate,
  rerecordTarget,
  reentryUnresolved,
  unknownSubmission,
  voiceprintUnknown,
  voiceprintMismatch,
  notStrictMatch,
}

/// 授权结果。只有 [allowed] 为 true 才能原子认领 V3a 事务。
class VoiceSendAuthorization {
  const VoiceSendAuthorization({
    required this.allowed,
    this.rejection,
    this.match,
    this.accountId,
    this.attachmentVersion,
    this.sessionId,
    this.draftText,
    this.revision,
    this.recoveryEpoch,
  });

  final bool allowed;
  final VoiceSendRejection? rejection;
  final StrictVoiceSendMatch? match;

  /// 授权绑定的上下文（仅允许时填写）；认领前用它复核，防旧授权被重用。
  final String? accountId;
  final int? attachmentVersion;
  final String? sessionId;
  final String? draftText;
  final int? revision;
  final int? recoveryEpoch;

  /// 授权是否仍对当前上下文有效。
  ///
  /// 账号、会话、正文、附件或重输轮次变化后，旧确认不能用于新的提交。
  bool validFor(VoiceSendContext context) =>
      allowed &&
      context.accountId == accountId &&
      context.attachmentVersion == attachmentVersion &&
      context.sessionId == sessionId &&
      context.draftText == draftText &&
      context.revision == revision &&
      context.recoveryEpoch == recoveryEpoch;
}

/// 评估一次严格语音发送确认。
VoiceSendAuthorization authorizeVoiceSend({
  required VoiceSendSettings settings,
  required VoiceSendContext context,
  required String rawTranscript,
  VoiceprintEvidence voiceprint = VoiceprintEvidence.unknown,
}) {
  final match = matchStrictVoiceSend(rawTranscript);
  if (!settings.enabled) {
    return const VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.disabled,
    );
  }
  if (context.draftText.trim().isEmpty) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.emptyDraft,
      match: match,
    );
  }
  if (context.revision != context.echoedRevision) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.notEchoed,
      match: match,
    );
  }
  if (!context.foreground) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.notForeground,
      match: match,
    );
  }
  if (context.processing) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.processing,
      match: match,
    );
  }
  if (context.hasPendingCandidate) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.pendingCandidate,
      match: match,
    );
  }
  if (context.hasRerecordTarget) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.rerecordTarget,
      match: match,
    );
  }
  if (context.unresolvedReentry) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.reentryUnresolved,
      match: match,
    );
  }
  if (context.unknownAttempt) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.unknownSubmission,
      match: match,
    );
  }
  if (settings.voiceprintFilterEnabled &&
      voiceprint != VoiceprintEvidence.matched) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: voiceprint == VoiceprintEvidence.mismatched
          ? VoiceSendRejection.voiceprintMismatch
          : VoiceSendRejection.voiceprintUnknown,
      match: match,
    );
  }
  if (!match.matched) {
    return VoiceSendAuthorization(
      allowed: false,
      rejection: VoiceSendRejection.notStrictMatch,
      match: match,
    );
  }
  return VoiceSendAuthorization(
    allowed: true,
    match: match,
    accountId: context.accountId,
    attachmentVersion: context.attachmentVersion,
    sessionId: context.sessionId,
    draftText: context.draftText,
    revision: context.revision,
    recoveryEpoch: context.recoveryEpoch,
  );
}

/// 自然语言 enforce 的两项独立前置证据。
class VoiceSendCalibrationEvidence {
  const VoiceSendCalibrationEvidence({
    this.jevCalibrationCandidate = false,
    this.reviewedLocalRules = false,
  });

  const VoiceSendCalibrationEvidence.none()
    : jevCalibrationCandidate = false,
      reviewedLocalRules = false;

  final bool jevCalibrationCandidate;
  final bool reviewedLocalRules;

  bool get complete => jevCalibrationCandidate && reviewedLocalRules;
}

/// shadow 结果：只统计「若 enforce 会发送」，永不执行。
class NaturalLanguageSendShadow {
  const NaturalLanguageSendShadow({
    required this.wouldSend,
    required this.enforced,
    required this.reason,
  });

  final bool wouldSend;
  final bool enforced;
  final String reason;
}

/// 自然语言发送门控。默认只 shadow，没有执行入口。
class NaturalLanguageSendGate {
  const NaturalLanguageSendGate({
    this.calibration = const VoiceSendCalibrationEvidence.none(),
    this.enforceEnabled = false,
  });

  final VoiceSendCalibrationEvidence calibration;
  final bool enforceEnabled;

  /// 未来 enforce 必须同时具备 Jev 校准候选、经评审的本地规则与显式开关。
  bool get canEnforce =>
      enforceEnabled &&
      calibration.jevCalibrationCandidate &&
      calibration.reviewedLocalRules;

  /// 产生 shadow 统计；当前版本无论证据如何都**不执行**发送。
  NaturalLanguageSendShadow evaluate(String raw) {
    final trimmed = raw.trim();
    final wouldSend =
        !matchStrictVoiceSend(trimmed).matched &&
        (trimmed.contains('发出去') ||
            trimmed.contains('发送') ||
            trimmed.contains('提交')) &&
        !trimmed.contains('不') &&
        !trimmed.contains('别');
    final reason = !calibration.jevCalibrationCandidate
        ? '缺少 Jev 校准候选'
        : !calibration.reviewedLocalRules
        ? '缺少经评审的本地整句规则/模板'
        : !enforceEnabled
        ? 'enforce 开关未开启'
        : '自然语言发送当前只做 shadow，不执行';
    return NaturalLanguageSendShadow(
      wouldSend: wouldSend,
      enforced: false,
      reason: reason,
    );
  }
}

/// 设置页暴露的三种语音发送模式。
enum VoiceSendMode {
  /// 默认：语音只追加正文，绝不发送。
  off,

  /// 显式试用：严格闭集确认才允许自动发送。
  strictConfirmation,

  /// 自然语言只做 shadow 统计；当前版本永不执行发送。
  naturalLanguageShadow,
}

/// 助手页的交付形态（按账号持久化，§6.125 §11.46）。
///
/// `voice` 是通话式（大头像 + 一句主状态 + 详情按需展开），`text` 是对话式
/// （完整对话流 + 展开的输入区）。它只决定**怎么看**：不改变语音会话、发送
/// 门控、自动播报或麦克风状态。
enum VoiceHandsFreeDeliveryMode {
  voice,
  text;

  /// 只影响展示，读不出来的旧值一律退回默认的语音形态。
  static VoiceHandsFreeDeliveryMode parse(String? raw) {
    for (final mode in VoiceHandsFreeDeliveryMode.values) {
      if (mode.name == raw) return mode;
    }
    return VoiceHandsFreeDeliveryMode.voice;
  }
}

/// 按账号持久化的语音发送偏好。
class VoiceSendPreferences {
  const VoiceSendPreferences({
    this.mode = VoiceSendMode.off,
    this.voiceprintFilterEnabled = false,
    this.handsFreeWakeEnabled = false,
    this.handsFreeTtsEnabled = false,
    this.handsFreeStatusTtsEnabled = false,
    this.handsFreeDeliveryMode = VoiceHandsFreeDeliveryMode.voice,
  });

  final VoiceSendMode mode;
  final bool voiceprintFilterEnabled;

  /// 唤醒后进入免手大字页（而不是悬浮快速输入窗）。默认关闭。
  ///
  /// 只影响落点，不改变语音会话、决策、改写或发送门控。
  final bool handsFreeWakeEnabled;

  /// 免手页发送后自动播放该群回复的 TTS 语音；默认关闭。
  ///
  /// 只影响「是否自动播放」，不改变群级 TTS 合成配置。
  final bool handsFreeTtsEnabled;

  /// 助手页状态提示（已发送 / 回复到达 / 没听清）用**系统 TTS**念出来；默认关闭。
  ///
  /// 与 [handsFreeTtsEnabled] 分开：后者是服务端合成的回复语音（音色一致、
  /// 占媒体租约），这里只是固定短句的提示音，不朗读任何回复正文或用户文本。
  final bool handsFreeStatusTtsEnabled;

  /// 助手页上次使用的交付形态；默认语音形态。
  final VoiceHandsFreeDeliveryMode handsFreeDeliveryMode;

  /// 只有严格确认模式才产生自动发送资格；模式选择本身不授权任何一次发送。
  VoiceSendSettings toSettings({
    VoiceSendCalibrationEvidence calibration =
        const VoiceSendCalibrationEvidence.none(),
  }) => VoiceSendSettings(
    enabled: mode == VoiceSendMode.strictConfirmation,
    voiceprintFilterEnabled: voiceprintFilterEnabled,
    calibration: calibration,
  );

  VoiceSendPreferences copyWith({
    VoiceSendMode? mode,
    bool? voiceprintFilterEnabled,
    bool? handsFreeWakeEnabled,
    bool? handsFreeTtsEnabled,
    bool? handsFreeStatusTtsEnabled,
    VoiceHandsFreeDeliveryMode? handsFreeDeliveryMode,
  }) => VoiceSendPreferences(
    mode: mode ?? this.mode,
    voiceprintFilterEnabled:
        voiceprintFilterEnabled ?? this.voiceprintFilterEnabled,
    handsFreeWakeEnabled: handsFreeWakeEnabled ?? this.handsFreeWakeEnabled,
    handsFreeTtsEnabled: handsFreeTtsEnabled ?? this.handsFreeTtsEnabled,
    handsFreeStatusTtsEnabled:
        handsFreeStatusTtsEnabled ?? this.handsFreeStatusTtsEnabled,
    handsFreeDeliveryMode: handsFreeDeliveryMode ?? this.handsFreeDeliveryMode,
  );

  factory VoiceSendPreferences.fromStored({
    String? explicitMode,
    String? mode,
    bool voiceprintFilterEnabled = false,
    bool handsFreeWakeEnabled = false,
    bool handsFreeTtsEnabled = false,
    bool handsFreeStatusTtsEnabled = false,
    String? handsFreeDeliveryMode,
  }) => VoiceSendPreferences(
    // 旧版只有未启用声纹过滤的严格模式可沿用。被过滤的账号必须在新版
    // 明确重新选择；不修改旧键，避免降级时意外解除旧版的发送限制。
    mode:
        parseVoiceSendMode(
              explicitMode ?? (voiceprintFilterEnabled ? null : mode),
            ) ==
            VoiceSendMode.strictConfirmation
        ? VoiceSendMode.strictConfirmation
        : VoiceSendMode.off,
    handsFreeWakeEnabled: handsFreeWakeEnabled,
    handsFreeTtsEnabled: handsFreeTtsEnabled,
    handsFreeStatusTtsEnabled: handsFreeStatusTtsEnabled,
    handsFreeDeliveryMode: VoiceHandsFreeDeliveryMode.parse(
      handsFreeDeliveryMode,
    ),
  );
}

/// 偏好键按账号隔离；切账号不能沿用别人的发送模式。
String voiceSendModeChoicePreferenceKey(String accountId) =>
    'voice.send_mode.v2.$accountId';

/// 旧版键，仅用于读取升级前的偏好。
String voiceSendModePreferenceKey(String accountId) =>
    'voice.send_mode.v1.$accountId';

String voiceSendVoiceprintPreferenceKey(String accountId) =>
    'voice.voiceprint_filter.v1.$accountId';

/// 免手页落点偏好同样按账号隔离。
String voiceHandsFreeWakePreferenceKey(String accountId) =>
    'voice.hands_free_wake.v1.$accountId';

/// 免手页自动播报偏好同样按账号隔离。
String voiceHandsFreeTtsPreferenceKey(String accountId) =>
    'voice.hands_free_tts.v1.$accountId';

/// 助手页状态提示语音（系统 TTS）偏好同样按账号隔离。
String voiceHandsFreeStatusTtsPreferenceKey(String accountId) =>
    'voice.hands_free_status_tts.v1.$accountId';

/// 助手页交付形态偏好同样按账号隔离。
String voiceHandsFreeDeliveryPreferenceKey(String accountId) =>
    'voice.hands_free_delivery.v1.$accountId';

VoiceSendMode parseVoiceSendMode(String? raw) {
  for (final mode in VoiceSendMode.values) {
    if (mode.name == raw) return mode;
  }
  return VoiceSendMode.off;
}
