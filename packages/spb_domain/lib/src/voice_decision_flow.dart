import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'continuous_voice_session.dart';
import 'voice_action.dart';
import 'voice_draft_edit.dart';
import 'voice_reentry.dart';
import 'voice_send_policy.dart';

/// 需要宿主处理的结果。发送与改写保留暂存句，由各自的授权或改写流程消费。
sealed class VoiceDecisionResult {
  const VoiceDecisionResult();
}

final class VoiceSendRequested extends VoiceDecisionResult {
  const VoiceSendRequested(this.utterance);
  final VoiceStagedUtterance utterance;
}

final class VoiceEditRequested extends VoiceDecisionResult {
  const VoiceEditRequested(this.instruction);
  final String instruction;
}

final class VoiceDecisionFailed extends VoiceDecisionResult {
  const VoiceDecisionFailed(this.category);
  final VoiceErrorCategory? category;
}

final class VoiceDecisionApplied extends VoiceDecisionResult {
  const VoiceDecisionApplied(this.effect, {this.detail});
  final VoiceDecisionEffect effect;
  final String? detail;
}

/// 服务端从页面快照里选出的页面动作；页面需在新鲜快照中复核后再执行。
final class VoiceUiActionRequested extends VoiceDecisionResult {
  const VoiceUiActionRequested(this.payload);
  final VoiceUiActionPayload payload;
}

/// 服务端从页面快照里给出的多候选澄清；页面需在新鲜快照中复核候选后再待选。
final class VoiceUiClarificationRequested extends VoiceDecisionResult {
  const VoiceUiClarificationRequested(this.payload);
  final VoiceUiClarificationPayload payload;
}

/// 服务端把口述整合成的问题；草稿已替换为 `question.text`，页面按
/// `autoSubmit` 决定直接提交或回显为草稿。
final class VoiceQuestionRequested extends VoiceDecisionResult {
  const VoiceQuestionRequested(this.question);
  final VoiceQuestionResolution question;
}

enum VoiceDecisionEffect {
  appended,
  edited,
  duplicate,
  stale,
  noStaged,
  undone,
  nothingToUndo,
  cancel,
  promptSend,
  repeat,
  noRerecordTarget,
}

/// 未配置、鉴权、限流等错误需要用户或管理员处理，重复口述无法解决。
bool canRepeatVoiceRequest(VoiceErrorCategory? category) => switch (category) {
  null ||
  VoiceErrorCategory.timeout ||
  VoiceErrorCategory.upstream ||
  VoiceErrorCategory.busy ||
  VoiceErrorCategory.invalidOutput ||
  VoiceErrorCategory.unknown => true,
  _ => false,
};

/// 每个连续听写会话共用一个决策流程，复用原有草稿、重录和重输规则。
class VoiceDecisionFlow {
  VoiceDecisionFlow(this.edits, {this.onReentry});

  final VoiceDraftEditSession edits;
  final void Function(VoiceReentryReason reason)? onReentry;
  final _reentry = VoiceReentrySession();
  VoiceRerecordPlan? _rerecord;
  CancelSignal? _active;

  ContinuousVoiceSession get _voice => edits.voice;
  bool get busy => _active != null;
  bool get hasRerecordTarget => _rerecord != null;
  bool get hasUnresolved => _reentry.hasUnresolved;
  VoiceReentryProblem? get problem => _reentry.problem;
  int get epoch => _reentry.epoch;

  void cancel(String reason) {
    final signal = _active;
    _active = null;
    signal?.cancel(reason);
  }

  /// 停止听写撤销替换目标，但用户尚未回答的问题仍阻止发送。
  void stopCapture() {
    edits.decisions.clear();
    _rerecord = null;
  }

  void clear() {
    stopCapture();
    clearReentry();
  }

  void clearReentry() {
    _rerecord = null;
    _reentry.clear();
    // 与失败改写一同留下的可重试要求属于同一句；重说成功或上下文失效时
    // 一并放弃，否则跳过重输后仍会被改写门控挡住。
    edits.discardFailed();
  }

  void skip() {
    _rerecord = null;
    _reentry.skip();
    edits.discardFailed();
  }

  void beginReentry({
    required String utteranceId,
    required int baseRevision,
    required String originalText,
    required VoiceReentryReason reason,
    VoiceIntent? intent,
    String? failure,
  }) {
    if (reason != VoiceReentryReason.rerecordPending) _rerecord = null;
    _reentry.begin(
      utteranceId: utteranceId,
      baseRevision: baseRevision,
      originalText: originalText,
      reason: reason,
      intent: intent,
      failure: failure,
    );
    onReentry?.call(reason);
  }

  /// 下一句按计划替换一次。跳过、改稿或停止后不再持有上一句的替换权限。
  ({bool applied, String target, String? reason})? replaceIfPending(
    String text,
  ) {
    final plan = _rerecord;
    if (plan == null) return null;
    clearReentry();
    final applied = edits.applyRerecord(plan, text);
    return (
      applied: applied,
      target: plan.replacementTarget,
      reason: plan.reason,
    );
  }

  /// 当前暂存句同时绑定决策请求和响应。旧请求的取消、失败和收尾都不能影响新句。
  Future<void> run({
    required String sessionId,
    required bool handsFree,
    required bool Function() canEdit,
    required bool Function() isCurrent,
    required Future<VoiceDecisionResponse> Function(
      VoiceDecisionRequest,
      CancelSignal,
    )
    decide,
    VoiceUiContext? ui,
    required Future<void> Function(VoiceDecisionResult) consume,
    void Function(VoiceDecisionResponse)? onResponse,
    void Function()? onFinished,
  }) async {
    final staged = _voice.staged;
    if (staged == null || staged.baseRevision != _voice.revision || busy) {
      return;
    }
    final request = VoiceDecisionRequest(
      sessionId: sessionId,
      utteranceId: staged.utteranceId,
      baseRevision: staged.baseRevision,
      draftText: _voice.text,
      latestText: staged.text,
      resolveAction: handsFree,
      allowQuestion: handsFree,
      ui: ui,
      allowedIntents: [
        for (final intent in VoiceIntent.values)
          if (!handsFree || intent != VoiceIntent.unknown) intent,
      ],
    );
    final signal = _active = CancelSignal();
    bool current() =>
        identical(_active, signal) &&
        !signal.isCancelled &&
        isCurrent() &&
        identical(_active, signal) &&
        !signal.isCancelled &&
        identical(_voice.staged, staged) &&
        _voice.revision == staged.baseRevision;
    try {
      VoiceDecisionResult result;
      try {
        final response = await decide(request, signal);
        if (!current()) return;
        if (response.sessionId != request.sessionId ||
            response.utteranceId != request.utteranceId ||
            response.baseRevision != request.baseRevision) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
        onResponse?.call(response);
        result = _apply(request, response, staged, canEdit());
      } on Object catch (error) {
        if (!current()) return;
        final category = error is VoiceApiException ? error.category : null;
        if (canRepeatVoiceRequest(category)) {
          beginReentry(
            utteranceId: staged.utteranceId,
            baseRevision: staged.baseRevision,
            originalText: staged.text,
            reason: VoiceReentryReason.serviceFailure,
            failure: category?.name ?? 'unknown',
          );
        } else if (category == VoiceErrorCategory.canceled) {
          clearReentry();
        }
        _voice.releaseStaged();
        result = VoiceDecisionFailed(category);
      }
      // 消费可能等待改写或发送。保持 busy，防止同一转写重入。
      await consume(result);
    } finally {
      if (identical(_active, signal)) {
        _active = null;
        onFinished?.call();
      }
    }
  }

  VoiceDecisionResult _apply(
    VoiceDecisionRequest request,
    VoiceDecisionResponse response,
    VoiceStagedUtterance staged,
    bool canEdit,
  ) {
    final action = response.action;
    if (action != null && !request.resolveAction) {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
    if (action == VoiceDecisionAction.uiAction) {
      final payload = response.uiAction;
      if (payload == null || request.ui == null) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final parsed = parseVoiceUiActionWireName(payload.action);
      if (parsed == null || !request.ui!.actions.contains(payload.action)) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final requiredType = voiceUiActionEntityType(parsed);
      if (requiredType != null) {
        final expectedType = voiceUiEntityTypeWireName(requiredType);
        if (payload.targetType != null && payload.targetType != expectedType) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
        final targetId = payload.targetId;
        if (targetId == null || targetId.isEmpty) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
        final entities = request.ui!.entities[expectedType] ?? const [];
        if (!entities.any((e) => e.id == targetId && e.enabled)) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
      } else if (payload.targetId != null && payload.targetId!.isNotEmpty) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      _voice.releaseStaged();
      return VoiceUiActionRequested(payload);
    }
    if (action == VoiceDecisionAction.question) {
      if (!request.resolveAction || !request.allowQuestion) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final question = response.question;
      if (question == null) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final outcome = edits.applyQuestion(
        baseRevision: request.baseRevision,
        question: question,
      );
      _voice.releaseStaged();
      clearReentry();
      if (outcome != VoiceEditOutcome.applied) {
        return VoiceDecisionApplied(
          VoiceDecisionEffect.stale,
          detail: outcome == VoiceEditOutcome.stale
              ? '整合结果已过期，草稿未变；可重新说一次'
              : '有未完成的改写，草稿未变；可重新说一次',
        );
      }
      return VoiceQuestionRequested(question);
    }
    if (action == VoiceDecisionAction.clarify &&
        response.uiClarification != null) {
      final payload = response.uiClarification!;
      final ui = request.ui;
      if (ui == null) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final parsed = parseVoiceUiActionWireName(payload.action);
      final requiredType = parsed == null
          ? null
          : voiceUiActionEntityType(parsed);
      if (parsed == null ||
          requiredType == null ||
          !ui.actions.contains(payload.action) ||
          payload.targetType != voiceUiEntityTypeWireName(requiredType)) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final entities = ui.entities[payload.targetType] ?? const [];
      final enabled = {
        for (final entity in entities)
          if (entity.enabled) entity.id,
      };
      if (payload.candidateIds.any((id) => !enabled.contains(id))) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      _voice.releaseStaged();
      return VoiceUiClarificationRequested(payload);
    }
    if (action == VoiceDecisionAction.clarify) {
      return _repeat(
        staged,
        response.topIntent,
        VoiceReentryReason.clarification,
      );
    }
    final intent = action == null
        ? response.topIntent
        : parseVoiceIntent(action.name);
    if (action != null && !request.allowedIntents.contains(intent)) {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
    final ambiguous =
        response.requiresClarification ||
        response.negatedOrConditional != VoiceEvidence.no ||
        response.compoundOrAmbiguous != VoiceEvidence.no;
    if (action == null && ambiguous) {
      return _repeat(
        staged,
        intent,
        intent == VoiceIntent.unknown
            ? VoiceReentryReason.unknown
            : VoiceReentryReason.clarification,
      );
    }
    switch (intent) {
      case VoiceIntent.append:
        if (_voice.isDuplicateOfLastLine(staged.text)) {
          _voice.releaseStaged();
          clearReentry();
          return const VoiceDecisionApplied(VoiceDecisionEffect.duplicate);
        }
        final outcome = _voice.commitStaged(
          expectedUtteranceId: staged.utteranceId,
        );
        switch (outcome) {
          case VoiceCommitOutcome.applied:
            clearReentry();
            return VoiceDecisionApplied(
              VoiceDecisionEffect.appended,
              detail: staged.text,
            );
          case VoiceCommitOutcome.stale:
            return VoiceDecisionApplied(
              VoiceDecisionEffect.stale,
              detail: _voice.message,
            );
          case VoiceCommitOutcome.noStaged:
            return const VoiceDecisionApplied(VoiceDecisionEffect.noStaged);
        }
      case VoiceIntent.edit:
        if (!canEdit) {
          return _repeat(
            staged,
            response.topIntent,
            VoiceReentryReason.unsupported,
          );
        }
        final inline = response.edit;
        if (inline == null) return VoiceEditRequested(staged.text);
        return _applyInlineEdit(request, staged, inline);
      case VoiceIntent.send:
        if (request.resolveAction &&
            !matchStrictVoiceSend(staged.text).matched) {
          _voice.releaseStaged();
          return const VoiceDecisionApplied(VoiceDecisionEffect.promptSend);
        }
        return VoiceSendRequested(staged);
      case VoiceIntent.cancel:
        _voice.releaseStaged();
        clearReentry();
        return const VoiceDecisionApplied(VoiceDecisionEffect.cancel);
      case VoiceIntent.undo:
        _voice.releaseStaged();
        clearReentry();
        return VoiceDecisionApplied(
          _voice.undo()
              ? VoiceDecisionEffect.undone
              : VoiceDecisionEffect.nothingToUndo,
        );
      case VoiceIntent.rerecord:
        final plan = edits.planRerecord();
        _voice.releaseStaged();
        if (plan.requiresClarification) {
          clearReentry();
          return VoiceDecisionApplied(
            VoiceDecisionEffect.noRerecordTarget,
            detail: plan.reason,
          );
        }
        _rerecord = plan;
        beginReentry(
          utteranceId: staged.utteranceId,
          baseRevision: plan.baseRevision,
          originalText: plan.replacementTarget,
          reason: VoiceReentryReason.rerecordPending,
          intent: intent,
        );
        return const VoiceDecisionApplied(VoiceDecisionEffect.repeat);
      case VoiceIntent.unknown:
        return _repeat(staged, intent, VoiceReentryReason.unknown);
    }
  }

  /// 应用两阶段决策里 LLM 一次返回的改写结果：与 draft-edits 同样按
  /// `original_text`/`base_revision` 校验后整段替换，避免多一次网络往返。
  VoiceDecisionResult _applyInlineEdit(
    VoiceDecisionRequest request,
    VoiceStagedUtterance staged,
    VoiceDraftEditResponse response,
  ) {
    final pending = edits.begin(
      sessionId: request.sessionId,
      utteranceId: staged.utteranceId,
      instruction: staged.text,
    );
    _voice.releaseStaged();
    if (pending == null) {
      return const VoiceDecisionApplied(
        VoiceDecisionEffect.stale,
        detail: '有未完成的改写，草稿未变；可重新说一次',
      );
    }
    final outcome = edits.apply(response);
    if (outcome == VoiceEditOutcome.applied) {
      clearReentry();
      return const VoiceDecisionApplied(VoiceDecisionEffect.edited);
    }
    // 旧结果不落到新版本：与 _runDraftEdit 的过期分支一致，清掉失败要求，
    // 不把用户卡在「先重试或放弃改写」。
    clearReentry();
    return VoiceDecisionApplied(
      VoiceDecisionEffect.stale,
      detail: outcome == VoiceEditOutcome.stale
          ? '改写结果已过期，草稿未变；可重新说一次'
          : '改写未执行，草稿未变',
    );
  }

  VoiceDecisionResult _repeat(
    VoiceStagedUtterance staged,
    VoiceIntent intent,
    VoiceReentryReason reason,
  ) {
    beginReentry(
      utteranceId: staged.utteranceId,
      baseRevision: staged.baseRevision,
      originalText: staged.text,
      reason: reason,
      intent: intent,
    );
    _voice.releaseStaged();
    return const VoiceDecisionApplied(VoiceDecisionEffect.repeat);
  }
}
