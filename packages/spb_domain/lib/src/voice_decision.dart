/// 连续语音决策结果到「待解决候选」的领域链路（V2）。
///
/// ## 边界
///
/// - 只保存与判定候选，不执行任何写操作：`adopt`/`retry`/`rerecord` 只解决
///   候选；发送事务属于后续切片，**V2 不自动发送**。
/// - 失败（超时、取消、非法输出）不得静默丢弃本句：保留为 `unknown` 候选并
///   暂停采集，直到用户处理。候选数量有上限，到顶后仍保留最新一句。
/// - 澄清答复必须绑定 `candidateId`；「对/可以了」不能顺带授权发送。
/// - 有未解决候选时发送资格为 false：用户先说了「改成四点」但判定失败，之后
///   再说「发送」不能把旧稿发出去。
library;

import 'continuous_voice_session.dart';

import 'package:spb_models/spb_models.dart';

/// 候选状态。
enum VoiceCandidateStatus { pending, resolved, discarded }

/// 一个待解决（或刚被解决）的语音候选。
///
/// `draftText`/`latestText` 保留判定时的快照：后续澄清只能作用于这一版本，
/// 用户改过草稿后旧候选不再可信。
class VoicePendingCandidate {
  VoicePendingCandidate({
    required this.candidateId,
    required this.sessionId,
    required this.utteranceId,
    required this.baseRevision,
    required this.draftText,
    required this.latestText,
    required this.topIntent,
    required this.requiresClarification,
    required this.allowedReplies,
    this.margin,
    this.concentration,
    this.negatedOrConditional = VoiceEvidence.unknown,
    this.compoundOrAmbiguous = VoiceEvidence.unknown,
    this.failure,
  });

  /// 客户端本地候选 ID（ASCII，供澄清请求回传；不是服务端凭证）。
  final String candidateId;
  final String sessionId;
  final String utteranceId;
  final int baseRevision;
  final String draftText;
  final String latestText;
  final VoiceIntent topIntent;
  bool requiresClarification;
  final List<VoiceClarificationReply> allowedReplies;
  final double? margin;
  final double? concentration;
  final VoiceEvidence negatedOrConditional;
  final VoiceEvidence compoundOrAmbiguous;

  /// 判定失败的固定类别（timeout/invalid_output/...）；null 表示拿到了响应。
  final String? failure;

  VoiceCandidateStatus status = VoiceCandidateStatus.pending;

  /// 失败或意图为 unknown：绝不能凭它执行任何动作。
  bool get isUnknown => failure != null || topIntent == VoiceIntent.unknown;

  /// 展示用短标签（不含草稿正文以外的推断）。
  String get label => switch (topIntent) {
    VoiceIntent.append => '追加',
    VoiceIntent.edit => '改写',
    VoiceIntent.send => '发送',
    VoiceIntent.rerecord => '重录',
    VoiceIntent.cancel => '取消',
    VoiceIntent.undo => '撤销',
    VoiceIntent.unknown => '未识别',
  };
}

/// 决策会话：串在 [ContinuousVoiceSession] 上，维护有界候选与发送资格。
class VoiceDecisionSession {
  VoiceDecisionSession({required this.voice, this.maxPendingCandidates = 3});

  final ContinuousVoiceSession voice;

  /// 未解决候选上限；到顶后暂停采集，避免用户说完一句就被丢一句。
  final int maxPendingCandidates;

  final _pending = <VoicePendingCandidate>[];
  int _seq = 0;
  bool _pausedByCapacity = false;
  String? _lastAction;

  /// 当前未解决候选（只读视图）。
  List<VoicePendingCandidate> get pending => List.unmodifiable(_pending);

  int get pendingCount => _pending.length;

  bool get hasPending => _pending.isNotEmpty;

  bool get atCapacity => _pending.length >= maxPendingCandidates;

  /// 最近一次澄清/采纳动作（供页面提示，不授予任何权限）。
  String? get lastAction => _lastAction;

  /// 是否允许开始一次新的模型决策：已有句在途且候选未到顶。
  bool get canDecide => voice.isProcessing && !atCapacity;

  /// 有未解决候选时**绝不**允许提交；`adopt` 也只解决候选，不发送。
  bool get sendAllowed =>
      _pending.isEmpty &&
      !voice.isProcessing &&
      voice.phase != ContinuousVoicePhase.error;

  String? get sendBlockReason {
    if (voice.isProcessing) return '还有一句语音正在处理，请稍候';
    if (_pending.isNotEmpty) return '还有未解决的语音候选，先采纳、丢弃或重试';
    if (voice.phase == ContinuousVoicePhase.error) return '语音采集失败，请重试或手动输入';
    return null;
  }

  /// 记录一次成功决策；返回本地候选 ID。
  ///
  /// 候选到顶时丢弃**最旧**的一项并暂停采集：保留最新一句比保留最旧一句
  /// 更符合「用户刚说的话」的预期，且仍有候选在，发送资格不会因此变为 true。
  String recordDecision(
    VoiceDecisionResponse response, {
    required String draftText,
    required String latestText,
  }) {
    final candidate = VoicePendingCandidate(
      candidateId: _nextCandidateID(),
      sessionId: response.sessionId,
      utteranceId: response.utteranceId,
      baseRevision: response.baseRevision,
      draftText: draftText,
      latestText: latestText,
      topIntent: response.topIntent,
      requiresClarification: response.requiresClarification,
      allowedReplies: const [
        VoiceClarificationReply.adopt,
        VoiceClarificationReply.discard,
        VoiceClarificationReply.retry,
        VoiceClarificationReply.rerecord,
      ],
      margin: response.margin,
      concentration: response.concentration,
      negatedOrConditional: response.negatedOrConditional,
      compoundOrAmbiguous: response.compoundOrAmbiguous,
    );
    return _add(candidate);
  }

  /// 记录一次判定失败（timeout / canceled / invalid_output / unknown）。
  ///
  /// 保留本句为 `unknown` 候选，并暂停采集：不能吞掉错误、丢弃本句或让用户
  /// 以为「刚才那句被采纳了」。`draftText`/`baseRevision` 用于把后续澄清绑定
  /// 到同一版本。
  String recordFailure({
    required String failure,
    required String sessionId,
    required String utteranceId,
    required int baseRevision,
    required String draftText,
    required String latestText,
  }) {
    final candidate = VoicePendingCandidate(
      candidateId: _nextCandidateID(),
      sessionId: sessionId,
      utteranceId: utteranceId,
      baseRevision: baseRevision,
      draftText: draftText,
      latestText: latestText,
      topIntent: VoiceIntent.unknown,
      requiresClarification: true,
      allowedReplies: const [
        VoiceClarificationReply.discard,
        VoiceClarificationReply.retry,
        VoiceClarificationReply.rerecord,
      ],
      failure: failure,
    );
    return _add(candidate);
  }

  /// 按候选 ID 解决一项；未知 ID 返回 false（不误伤别的候选）。
  ///
  /// `retry`/`rerecord` 都只移除候选，由页面决定是否重新录音/重试请求。
  bool resolveCandidate(String candidateId, VoiceClarificationReply reply) {
    final index = _pending.indexWhere((c) => c.candidateId == candidateId);
    if (index < 0) return false;
    final candidate = _pending.removeAt(index);
    candidate.status = reply == VoiceClarificationReply.discard
        ? VoiceCandidateStatus.discarded
        : VoiceCandidateStatus.resolved;
    candidate.requiresClarification = false;
    _lastAction = '${candidate.candidateId}:${reply.name}';
    _resumeIfCapacityPause();
    return true;
  }

  /// 丢弃指定候选的快捷方式。
  bool discardCandidate(String candidateId) =>
      resolveCandidate(candidateId, VoiceClarificationReply.discard);

  /// 停止会话时清空候选（草稿保留；未解决信息不能跨会话继续阻塞）。
  void clear() {
    _pending.clear();
    _lastAction = null;
    _pausedByCapacity = false;
  }

  String _add(VoicePendingCandidate candidate) {
    if (atCapacity) {
      // 有界：先丢最旧的一项，再放最新一句；仍保留候选，发送资格不受影响。
      _pending.removeAt(0);
    }
    _pending.add(candidate);
    if (atCapacity) {
      _pausedByCapacity = true;
      voice.pause(message: '待解决的语音候选已达上限，先处理再继续');
    } else if (voice.phase == ContinuousVoicePhase.listening) {
      // 有候选未解决时不再自动进入下一句：避免用户还没答就继续采集。
      voice.pause(message: '有未解决的语音候选，处理后可继续');
      _pausedByCapacity = true;
    }
    return candidate.candidateId;
  }

  void _resumeIfCapacityPause() {
    if (!_pausedByCapacity || _pending.isNotEmpty) return;
    _pausedByCapacity = false;
    if (voice.phase == ContinuousVoicePhase.paused) {
      voice.resume();
    }
  }

  String _nextCandidateID() => 'vc${++_seq}';
}
