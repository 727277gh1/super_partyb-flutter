/// 语音草稿改写与可恢复重录的领域状态（V2）。
///
/// 职责边界：
/// - 只维护「一次改写操作的快照与结果」以及「重录到底替换哪一段」；
/// - 不构造 HTTP 请求、不调用模型、不发送；失败绝不静默丢草稿；
/// - 任何改写成功都会递增草稿版本，使旧的发送/改写授权立即失效；
/// - 账号、会话或附件变化时，未完成的操作全部失效（快照不可跨上下文复用）。
library;

import 'package:spb_models/spb_models.dart';

import 'continuous_voice_session.dart';
import 'voice_decision.dart';

/// 客户端权威 diff：模型自报的 `changes` 只有在机械一致时才采用，
/// 否则由 before/after 现算最小差异段，避免展示与 `result_text` 不一致。
List<VoiceDraftChange> resolveVoiceDraftChanges({
  required String before,
  required String after,
  required List<VoiceDraftChange> reported,
}) {
  if (before == after) return const [];
  if (_reportedChangesMatch(before: before, after: after, changes: reported)) {
    return List.unmodifiable(reported);
  }
  return List.unmodifiable(_computedDraftChanges(before, after));
}

bool _reportedChangesMatch({
  required String before,
  required String after,
  required List<VoiceDraftChange> changes,
}) {
  if (changes.isEmpty) return false;
  var current = before;
  for (final change in changes) {
    if (change.from.isEmpty) return false;
    final index = current.indexOf(change.from);
    if (index < 0) return false;
    current = current.replaceRange(
      index,
      index + change.from.length,
      change.to,
    );
  }
  return current == after;
}

List<VoiceDraftChange> _computedDraftChanges(String before, String after) {
  final a = before.runes.toList(growable: false);
  final b = after.runes.toList(growable: false);
  var prefix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] == b[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < a.length - prefix &&
      suffix < b.length - prefix &&
      a[a.length - 1 - suffix] == b[b.length - 1 - suffix]) {
    suffix++;
  }
  return [
    VoiceDraftChange(
      from: String.fromCharCodes(a.sublist(prefix, a.length - suffix)),
      to: String.fromCharCodes(b.sublist(prefix, b.length - suffix)),
    ),
  ];
}

/// 一次改写的关联快照（请求与重试都用它）。
class VoiceDraftEditRequestData {
  const VoiceDraftEditRequestData({
    required this.sessionId,
    required this.utteranceId,
    required this.baseRevision,
    required this.originalText,
    required this.instruction,
    required this.operationId,
  });

  final String sessionId;
  final String utteranceId;
  final int baseRevision;
  final String originalText;
  final String instruction;
  final String operationId;
}

/// [VoiceDraftEditSession.apply] 的结果。
enum VoiceEditOutcome {
  /// 已应用到草稿并递增版本。
  applied,

  /// 基础版本已变化或没有对应在途操作；结果被丢弃，草稿不动。
  stale,

  /// 没有在途操作。
  noPending,
}

/// 重录替换范围。
enum VoiceRerecordScope { candidate, lastAppend, ambiguous }

/// 重录计划：明确「替换哪一段、为什么」；歧义时 requiresClarification=true。
class VoiceRerecordPlan {
  const VoiceRerecordPlan({
    required this.scope,
    required this.baseRevision,
    required this.before,
    required this.replacementTarget,
    required this.requiresClarification,
    this.candidateId,
    this.utteranceId,
    this.reason,
  });

  final VoiceRerecordScope scope;
  final int baseRevision;

  /// 替换前的完整草稿（成功前不得改动）。
  final String before;

  /// 要被替换的片段（用于展示与校验）。
  final String replacementTarget;
  final bool requiresClarification;
  final String? candidateId;
  final String? utteranceId;
  final String? reason;

  String applyTo(String newText) =>
      before.replaceFirst(replacementTarget, newText);
}

class _PendingEdit extends VoiceDraftEditRequestData {
  const _PendingEdit({
    required super.sessionId,
    required super.utteranceId,
    required super.baseRevision,
    required super.originalText,
    required super.instruction,
    required super.operationId,
  });
}

/// 改写/重录会话：串在 [ContinuousVoiceSession] 与 [VoiceDecisionSession] 上。
class VoiceDraftEditSession {
  VoiceDraftEditSession({
    required this.voice,
    required this.decisions,
    this.maxInstructionCharacters = 2000,
  });

  final ContinuousVoiceSession voice;
  final VoiceDecisionSession decisions;

  /// 修改指令（用户原话）上限；超出直接拒绝，绝不截断成另一个请求。
  final int maxInstructionCharacters;

  _PendingEdit? _pending;
  _PendingEdit? _failed;
  String? _lastOperationId;
  String? _invalidatedReason;
  List<VoiceDraftChange> _lastChanges = const [];
  List<String> _lastWarnings = const [];
  int _seq = 0;

  /// 账号/会话/附件版本；任一变化都会使未完成的操作失效。
  String? _accountId;
  String? _sessionId;
  int _attachmentVersion = 0;

  bool get hasPending => _pending != null;

  /// 失败后仍保留的修改要求（可重试）；null 表示没有可恢复的改写。
  String? get retryInstruction => _failed?.instruction;

  /// 最近一次失效原因（账号切换/版本过期等），供页面提示。
  String? get invalidatedReason => _invalidatedReason;

  /// 最近应用结果的辅助 changes/warnings（只展示，不是权威 diff）。
  List<VoiceDraftChange> get lastChanges => _lastChanges;

  List<String> get lastWarnings => _lastWarnings;

  /// 最近一次成功应用的操作 ID；撤销只作用于它。
  String? get lastAppliedOperationId => _lastOperationId;

  /// 撤销最近一次成功的改写；若无（或被别的操作覆盖）则返回 false。
  bool undoLastEdit() {
    final opId = _lastOperationId;
    if (opId == null) return false;
    final last = voice.lastOperation;
    if (last == null || last.utteranceId != opId) return false;
    if (!voice.undo()) return false;
    _lastOperationId = null;
    _lastChanges = const [];
    _lastWarnings = const [];
    return true;
  }

  /// 放弃失败后保留的改写要求（不动草稿与已生效的撤销历史）。
  ///
  /// 失败要求会挡住发送；用户显式跳过/重说或放弃改写时必须能清掉它，
  /// 否则会一直卡在「先重试或撤销改写」而没有任何可见出口。
  bool discardFailed() {
    if (_failed == null) return false;
    _failed = null;
    return true;
  }

  /// 开始一次改写：快照当前草稿与版本。
  ///
  /// 返回 null 表示不应发起（没有指令、超长、已有在途操作）。
  VoiceDraftEditRequestData? begin({
    required String sessionId,
    required String utteranceId,
    required String instruction,
  }) {
    if (_pending != null) return null;
    final trimmed = instruction.trim();
    if (trimmed.isEmpty || trimmed.runes.length > maxInstructionCharacters) {
      return null;
    }
    final pending = _PendingEdit(
      sessionId: sessionId,
      utteranceId: utteranceId,
      baseRevision: voice.revision,
      originalText: voice.text,
      instruction: trimmed,
      operationId: 'ev${++_seq}',
    );
    _pending = pending;
    _failed = null;
    _invalidatedReason = null;
    return pending;
  }

  /// 应用服务端结果：关联字段与基础版本必须都未变。
  VoiceEditOutcome apply(VoiceDraftEditResponse response) {
    final pending = _pending;
    if (pending == null) return VoiceEditOutcome.noPending;
    if (response.sessionId != pending.sessionId ||
        response.utteranceId != pending.utteranceId ||
        response.baseRevision != pending.baseRevision ||
        pending.baseRevision != voice.revision ||
        voice.text != pending.originalText) {
      // 用户已经改过草稿：结果作废，但把修改要求留成可重试。
      _pending = null;
      _failed = pending;
      return VoiceEditOutcome.stale;
    }
    voice.applyReplacement(
      utteranceId: pending.operationId,
      before: pending.originalText,
      after: response.resultText,
    );
    if (voice.text != response.resultText) {
      // applyReplacement 拒绝了（before 不匹配）；保持原状并保留请求。
      _pending = null;
      _failed = pending;
      return VoiceEditOutcome.stale;
    }
    _pending = null;
    _failed = null;
    final changed = response.resultText != pending.originalText;
    _lastOperationId = changed ? pending.operationId : null;
    _lastChanges = resolveVoiceDraftChanges(
      before: pending.originalText,
      after: response.resultText,
      reported: response.changes,
    );
    _lastWarnings = response.warnings;
    return VoiceEditOutcome.applied;
  }

  /// 应用服务端整合后的问题文本：按当前草稿版本整段替换并保留撤销与提示。
  ///
  /// 只做草稿替换与差异计算，不提交；`autoSubmit` 由调用方决定。返回
  /// [VoiceEditOutcome.noPending] 表示已有在途改写，[VoiceEditOutcome.stale]
  /// 表示版本已变（草稿不动）。
  VoiceEditOutcome applyQuestion({
    required int baseRevision,
    required VoiceQuestionResolution question,
  }) {
    if (_pending != null) return VoiceEditOutcome.noPending;
    final before = voice.text;
    if (baseRevision != voice.revision) return VoiceEditOutcome.stale;
    final operationId = 'q${++_seq}';
    voice.applyReplacement(
      utteranceId: operationId,
      before: before,
      after: question.text,
    );
    if (voice.text != question.text) return VoiceEditOutcome.stale;
    final changed = question.text != before;
    _lastOperationId = changed ? operationId : null;
    _lastChanges = resolveVoiceDraftChanges(
      before: before,
      after: question.text,
      reported: question.changes,
    );
    _lastWarnings = question.warnings;
    _failed = null;
    _invalidatedReason = null;
    return VoiceEditOutcome.applied;
  }

  /// 记录一次改写失败：草稿不动，修改要求保留可重试。
  void fail(String category) {
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    _failed = pending;
    _invalidatedReason = category;
  }

  /// 用保留的指令在当前草稿版本上重试（版本已变则重新快照）。
  VoiceDraftEditRequestData? retry({required String sessionId}) {
    final failed = _failed;
    if (failed == null) return null;
    _failed = null;
    return begin(
      sessionId: sessionId,
      utteranceId: failed.utteranceId,
      instruction: failed.instruction,
    );
  }

  /// 账号/会话/附件变化：未完成的操作与最近 diff 全部失效。
  void noteContext({
    String? accountId,
    String? sessionId,
    int? attachmentVersion,
  }) {
    final changedAccount = accountId != _accountId;
    final changedSession = sessionId != _sessionId;
    final changedAttachments =
        attachmentVersion != null && attachmentVersion != _attachmentVersion;
    if (_accountId == null && _sessionId == null && _attachmentVersion == 0) {
      // 首次登记不算变化。
      _accountId = accountId;
      _sessionId = sessionId;
      if (attachmentVersion != null) _attachmentVersion = attachmentVersion;
      return;
    }
    _accountId = accountId ?? _accountId;
    _sessionId = sessionId ?? _sessionId;
    if (attachmentVersion != null) _attachmentVersion = attachmentVersion;
    if (changedAccount || changedSession || changedAttachments) {
      invalidate('上下文已变化，改写结果已作废');
    }
  }

  /// 显式失效（切账号、离页、附件变化、发送成功）。
  void invalidate(String reason) {
    _pending = null;
    _failed = null;
    _lastOperationId = null;
    _lastChanges = const [];
    _lastWarnings = const [];
    _invalidatedReason = reason;
  }

  /// 解析重录目标：优先明确关联的候选，否则只允许历史顶端的一次语音追加。
  ///
  /// 歧义（多个候选且未指点、目标文本已不在草稿、没有可替换的历史）时返回
  /// 带 requiresClarification 的计划，绝不猜测替换范围。
  VoiceRerecordPlan planRerecord({String? candidateId, String? utteranceId}) {
    final draft = voice.text;
    VoicePendingCandidate? candidate;
    if (candidateId == null) {
      if (decisions.pendingCount == 1) candidate = decisions.pending.single;
    } else {
      for (final item in decisions.pending) {
        if (item.candidateId == candidateId) {
          candidate = item;
          break;
        }
      }
    }
    if (candidateId != null && candidate == null) {
      return VoiceRerecordPlan(
        scope: VoiceRerecordScope.ambiguous,
        baseRevision: voice.revision,
        before: draft,
        replacementTarget: '',
        requiresClarification: true,
        candidateId: candidateId,
        utteranceId: utteranceId,
        reason: '找不到对应的语音候选',
      );
    }
    if (candidate != null) {
      final target = candidate.latestText.trim();
      if (target.isEmpty || !draft.contains(target)) {
        return VoiceRerecordPlan(
          scope: VoiceRerecordScope.ambiguous,
          baseRevision: voice.revision,
          before: draft,
          replacementTarget: '',
          requiresClarification: true,
          candidateId: candidate.candidateId,
          utteranceId: utteranceId,
          reason: '候选文本已不在草稿中（草稿可能已被修改）',
        );
      }
      return VoiceRerecordPlan(
        scope: VoiceRerecordScope.candidate,
        baseRevision: voice.revision,
        before: draft,
        replacementTarget: target,
        requiresClarification: false,
        candidateId: candidate.candidateId,
        utteranceId: utteranceId ?? candidate.utteranceId,
      );
    }
    if (decisions.pendingCount > 1) {
      return VoiceRerecordPlan(
        scope: VoiceRerecordScope.ambiguous,
        baseRevision: voice.revision,
        before: draft,
        replacementTarget: '',
        requiresClarification: true,
        utteranceId: utteranceId,
        reason: '有多条未解决候选，请指明要重录哪一句',
      );
    }
    final last = voice.lastOperation;
    if (last == null || last.before == last.after) {
      return VoiceRerecordPlan(
        scope: VoiceRerecordScope.ambiguous,
        baseRevision: voice.revision,
        before: draft,
        replacementTarget: '',
        requiresClarification: true,
        utteranceId: utteranceId,
        reason: '没有可替换的语音追加',
      );
    }
    final appended = last.after.substring(last.before.length).trim();
    if (appended.isEmpty) {
      return VoiceRerecordPlan(
        scope: VoiceRerecordScope.ambiguous,
        baseRevision: voice.revision,
        before: draft,
        replacementTarget: '',
        requiresClarification: true,
        utteranceId: utteranceId,
        reason: '历史顶端不是语音追加',
      );
    }
    if (utteranceId != null && last.utteranceId != utteranceId) {
      return VoiceRerecordPlan(
        scope: VoiceRerecordScope.ambiguous,
        baseRevision: voice.revision,
        before: draft,
        replacementTarget: '',
        requiresClarification: true,
        utteranceId: utteranceId,
        reason: '历史顶端不是这句语音追加',
      );
    }
    return VoiceRerecordPlan(
      scope: VoiceRerecordScope.lastAppend,
      baseRevision: voice.revision,
      before: draft,
      replacementTarget: appended,
      requiresClarification: false,
      utteranceId: last.utteranceId,
    );
  }

  /// 应用重录：成功前不改草稿；成功后关联候选一并解决。
  bool applyRerecord(VoiceRerecordPlan plan, String newText) {
    final text = newText.trim();
    if (plan.requiresClarification || text.isEmpty) return false;
    if (voice.revision != plan.baseRevision || voice.text != plan.before) {
      return false;
    }
    if (!plan.before.contains(plan.replacementTarget)) return false;
    final after = plan.applyTo(text);
    if (after == plan.before) return false;
    voice.applyReplacement(
      utteranceId: plan.utteranceId ?? 'rerecord',
      before: plan.before,
      after: after,
    );
    if (voice.text != after) return false;
    final candidateId = plan.candidateId;
    if (candidateId != null) {
      decisions.resolveCandidate(candidateId, VoiceClarificationReply.rerecord);
    }
    return true;
  }
}
