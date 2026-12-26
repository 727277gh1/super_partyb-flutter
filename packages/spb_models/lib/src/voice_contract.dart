/// 连续语音决策/改写候选契约（V0，**尚未实现服务端路由**）。
///
/// 真源提案：`super_partyb/apps/go-api/docs/voice-contract-proposal.md`。
/// 本文件是手写镜像，不是 codegen 输入；fixture 见
/// `fixtures/voice-contract.json`（仅合成数据，由 `test/voice_contract_test.dart` 校验）。
///
/// 解析策略：
/// - 缺字段、类型不符、非法分数/分布、未知关联字段抛 [FormatException]；
///   消息只含字段名与期望，不含正文，便于上层转为固定错误类别。
/// - 未知的辅助枚举（`negated_or_conditional` / `compound_or_ambiguous`）安全降级为
///   unknown 并强制要求澄清，不伪装成 `no`。
///
/// 本文件不声明任何发送授权：`send` 只是候选意图，实际投递由领域会话与既有
/// enqueue 事务另行决定。
library;

/// 语音意图闭集（服务端候选契约的镜像，顺序固定为分布校验顺序）。
enum VoiceIntent { append, edit, send, rerecord, cancel, undo, unknown }

/// 决策响应来源。缺省（旧服务端）按 Jev 处理；Jev 失败后由 LLM 降级时
/// 服务端返回 `llm_fallback`，此时 Jev 候选分布与风险证据允许缺省。
enum VoiceDecisionSource { jev, llmFallback }

/// 服务端决策的最终动作。clarify 交给客户端的重说流程；question 是 LLM
/// 兜底或 Jev 问题快速通道把口述整合成的问题（需请求开启 `allow_question`）。
enum VoiceDecisionAction {
  append,
  edit,
  send,
  rerecord,
  cancel,
  undo,
  clarify,
  uiAction,
  question,
}

/// 辅助证据三值。`unknown` 与 `no` 不等价。
enum VoiceEvidence { yes, no, unknown }

/// 允许的澄清答复（与意图闭集分开：`adopt` 不是意图）。
enum VoiceClarificationReply { adopt, discard, retry, rerecord }

/// 单个意图的候选分数。
class VoiceIntentCandidate {
  const VoiceIntentCandidate({required this.intent, required this.score});

  final VoiceIntent intent;

  /// Jev 分布中的单项概率，`[0,1]`；不是正确率或授权。
  final double score;
}

/// 明确关联的待答对象。`baseRevision` 是该对象自己的基础版本。
class VoiceClarificationTarget {
  const VoiceClarificationTarget({
    required this.candidateId,
    required this.sourceUtteranceId,
    required this.baseRevision,
    required this.allowedReplies,
  });

  final String candidateId;
  final String sourceUtteranceId;
  final int baseRevision;
  final List<VoiceClarificationReply> allowedReplies;
}

/// 页面快照上限（与服务端 `internal/voice/ui_action.go` 一致）。
const int maxVoiceUiActions = 24;
const int maxVoiceUiEntitiesPerType = 8;
const int maxVoiceUiClarificationCandidates = 8;
const int maxVoiceUiLabelScalars = 80;
const int maxVoiceUiRevisionScalars = 128;

/// 页面可见实体（P2）。服务端只用于 LLM 选择，不执行也不保存。
class VoiceUiEntity {
  const VoiceUiEntity({
    required this.id,
    required this.ordinal,
    required this.label,
    this.enabled = true,
  });

  final String id;
  final int ordinal;
  final String label;
  final bool enabled;

  Map<String, dynamic> toJson() => {
    'id': id,
    'ordinal': ordinal,
    'label': label,
    'enabled': enabled,
  };

  factory VoiceUiEntity.fromJson(Map<String, dynamic> json) {
    final id = _requiredString(json, 'id');
    final ordinal = json['ordinal'];
    if (ordinal is! int || ordinal < 1 || ordinal > 999) {
      throw FormatException('ordinal 非法：${json['ordinal']}');
    }
    final label = _requiredString(json, 'label');
    if (label.runes.length > maxVoiceUiLabelScalars) {
      throw const FormatException('label 超过页面快照上限');
    }
    final enabled = json['enabled'];
    if (enabled is! bool) {
      throw FormatException('enabled 应为布尔：${enabled.runtimeType}');
    }
    return VoiceUiEntity(
      id: id,
      ordinal: ordinal,
      label: label,
      enabled: enabled,
    );
  }
}

/// 当前页面可见动作与实体快照；`revision` 由客户端生成，用于后续追踪。
class VoiceUiContext {
  const VoiceUiContext({
    required this.revision,
    required this.actions,
    this.entities = const {},
  });

  final String revision;
  final List<String> actions;
  final Map<String, List<VoiceUiEntity>> entities;

  Map<String, dynamic> toJson() => {
    'revision': revision,
    'actions': actions,
    if (entities.isNotEmpty)
      'entities': {
        for (final entry in entities.entries)
          entry.key: [for (final entity in entry.value) entity.toJson()],
      },
  };

  factory VoiceUiContext.fromJson(Map<String, dynamic> json) {
    final revision = _requiredString(json, 'revision');
    if (revision.runes.length > maxVoiceUiRevisionScalars) {
      throw const FormatException('revision 超过页面快照上限');
    }
    final actions = _strings(json, 'actions');
    if (actions.isEmpty || actions.length > maxVoiceUiActions) {
      throw FormatException('actions 数量非法：${actions.length}');
    }
    final rawEntities = json['entities'];
    final entities = <String, List<VoiceUiEntity>>{};
    if (rawEntities != null) {
      if (rawEntities is! Map<String, dynamic>) {
        throw FormatException('entities 应为对象：${rawEntities.runtimeType}');
      }
      for (final entry in rawEntities.entries) {
        if (!const {'audio', 'history', 'attachment'}.contains(entry.key)) {
          throw FormatException('entities 类别不合法：${entry.key}');
        }
        final value = entry.value;
        if (value is! List || value.length > maxVoiceUiEntitiesPerType) {
          throw FormatException('entities.${entry.key} 数量非法');
        }
        entities[entry.key] = value
            .map((item) {
              if (item is! Map<String, dynamic>) {
                throw FormatException('entities.${entry.key} 元素应为对象');
              }
              return VoiceUiEntity.fromJson(item);
            })
            .toList(growable: false);
      }
    }
    return VoiceUiContext(
      revision: revision,
      actions: actions,
      entities: entities,
    );
  }
}

/// 服务端选出的页面动作；目标由 `targetId`/`targetType` 绑定当前快照实体。
class VoiceUiActionPayload {
  const VoiceUiActionPayload({
    required this.action,
    this.targetId,
    this.targetType,
  });

  final String action;
  final String? targetId;
  final String? targetType;

  factory VoiceUiActionPayload.fromJson(Map<String, dynamic> json) {
    final action = _requiredString(json, 'action');
    final targetId = json['target_id'];
    if (targetId != null && (targetId is! String || targetId.isEmpty)) {
      throw FormatException('target_id 应为非空字符串：${targetId.runtimeType}');
    }
    final targetType = json['target_type'];
    if (targetType != null && (targetType is! String || targetType.isEmpty)) {
      throw FormatException('target_type 应为非空字符串：${targetType.runtimeType}');
    }
    if (targetId != null && targetType == null) {
      throw const FormatException('ui_action 带目标时必须提供 target_type');
    }
    if (targetType != null &&
        !const {'audio', 'history', 'attachment'}.contains(targetType)) {
      throw FormatException('target_type 不合法：$targetType');
    }
    return VoiceUiActionPayload(
      action: action,
      targetId: targetId as String?,
      targetType: targetType as String?,
    );
  }
}

/// 服务端返回的页面动作多候选澄清；候选 ID 必须在请求快照中复核。
class VoiceUiClarificationPayload {
  const VoiceUiClarificationPayload({
    required this.action,
    required this.targetType,
    required this.candidateIds,
  });

  final String action;
  final String targetType;
  final List<String> candidateIds;

  factory VoiceUiClarificationPayload.fromJson(Map<String, dynamic> json) {
    final action = _requiredString(json, 'action');
    final targetType = _requiredString(json, 'target_type');
    if (!const {'audio', 'history', 'attachment'}.contains(targetType)) {
      throw FormatException('target_type 不合法：$targetType');
    }
    final candidateIds = _strings(json, 'candidate_ids');
    if (candidateIds.length < 2 ||
        candidateIds.length > maxVoiceUiClarificationCandidates) {
      throw FormatException('candidate_ids 数量非法：${candidateIds.length}');
    }
    final seen = <String>{};
    for (final id in candidateIds) {
      if (id.isEmpty || !seen.add(id)) {
        throw const FormatException('candidate_ids 含空值或重复项');
      }
    }
    return VoiceUiClarificationPayload(
      action: action,
      targetType: targetType,
      candidateIds: candidateIds,
    );
  }
}

/// 阶段 1 程序规则发现的文本问题（只报问题，不判断意图、不改写）。
class VoiceTextIssue {
  const VoiceTextIssue({required this.code, this.detail = ''});

  /// 闭集：`empty` / `fragment` / `repetition` / `abnormal_chars`。
  final String code;

  /// 面向展示的说明，不含转写原文。
  final String detail;

  factory VoiceTextIssue.fromJson(Map<String, dynamic> json) {
    final code = _requiredString(json, 'code');
    if (code.runes.length > maxVoiceTextIssueCodeScalars) {
      throw const FormatException('text_issues.code 超过上限');
    }
    final detail = _optionalString(json, 'detail') ?? '';
    if (detail.runes.length > maxVoiceTextIssueDetailScalars) {
      throw const FormatException('text_issues.detail 超过上限');
    }
    return VoiceTextIssue(code: code, detail: detail);
  }
}

/// 阶段 2 Jev 对当前页面可见操作的分组 Choice 判断结果（只判断、不执行）。
class VoiceUiJudgment {
  const VoiceUiJudgment({
    required this.matched,
    required this.domainScore,
    required this.actionScore,
    required this.margin,
    this.domain,
    this.action,
  });

  final bool matched;
  final String? domain;
  final String? action;
  final double domainScore;
  final double actionScore;
  final double margin;

  factory VoiceUiJudgment.fromJson(Map<String, dynamic> json) {
    final matched = json['matched'];
    if (matched is! bool) {
      throw FormatException('ui_judgment.matched 应为布尔：${matched.runtimeType}');
    }
    final domain = _optionalString(json, 'domain');
    final action = _optionalString(json, 'action');
    if (matched && (domain == null || action == null)) {
      throw const FormatException(
        'ui_judgment.matched=true 时必须提供 domain 与 action',
      );
    }
    return VoiceUiJudgment(
      matched: matched,
      domain: domain,
      action: action,
      domainScore: _requiredUnit(json, 'domain_score'),
      actionScore: _requiredUnit(json, 'action_score'),
      margin: _requiredUnit(json, 'margin'),
    );
  }
}

/// 阶段 3 LLM 兜底把口述整合成的问题结果。
///
/// 服务端不建 turn、不发送：`autoSubmit=true` 表示改动不大，由客户端直接
/// 提交对话并回显；`false` 表示回显为草稿并提示。限额与草稿改写一致。
class VoiceQuestionResolution {
  VoiceQuestionResolution({
    required this.text,
    required this.changes,
    required this.warnings,
    required this.autoSubmit,
    required this.modelVersion,
    required this.policyVersion,
  }) {
    if (text.trim().isEmpty) {
      throw const FormatException('question.text 不能为空');
    }
    if (text.runes.length > maxVoiceDraftScalars) {
      throw const FormatException(
        'question.text 超过 $maxVoiceDraftScalars 个 scalar',
      );
    }
    if (changes.length > 100) {
      throw FormatException('question.changes 超过 100 项：${changes.length}');
    }
    for (final change in changes) {
      if (change.from.runes.length > maxVoiceDraftScalars ||
          change.to.runes.length > maxVoiceDraftScalars) {
        throw const FormatException('question.changes 单项文本超过草稿上限');
      }
    }
    if (warnings.length > 20) {
      throw FormatException('question.warnings 超过 20 项：${warnings.length}');
    }
    for (final warning in warnings) {
      if (warning.runes.length > 256) {
        throw const FormatException('question.warnings 单项超过 256 个 scalar');
      }
    }
    _requireNonEmpty('question.model_version', modelVersion);
    _requireNonEmpty('question.policy_version', policyVersion);
  }

  factory VoiceQuestionResolution.fromJson(Map<String, dynamic> json) {
    final autoSubmit = json['auto_submit'];
    if (autoSubmit is! bool) {
      throw FormatException(
        'question.auto_submit 应为布尔：${autoSubmit.runtimeType}',
      );
    }
    final changes = _objects(json, 'changes')
        .map(
          (raw) => VoiceDraftChange(
            from: _stringValue(raw, 'from'),
            to: _stringValue(raw, 'to'),
          ),
        )
        .toList(growable: false);
    return VoiceQuestionResolution(
      text: _requiredString(json, 'text'),
      changes: changes,
      warnings: _strings(json, 'warnings'),
      autoSubmit: autoSubmit,
      modelVersion: _requiredString(json, 'model_version'),
      policyVersion: _requiredString(json, 'policy_version'),
    );
  }

  final String text;
  final List<VoiceDraftChange> changes;
  final List<String> warnings;
  final bool autoSubmit;
  final String modelVersion;
  final String policyVersion;
}

/// 阶段 1/2 响应辅助字段上限（与服务端闭集检查一致，留有余量）。
const int maxVoiceTextIssues = 16;
const int maxVoiceTextIssueCodeScalars = 64;
const int maxVoiceTextIssueDetailScalars = 256;

/// 决策请求。`allowedIntents` 只限定可执行动作，不裁剪响应分布。
class VoiceDecisionRequest {
  const VoiceDecisionRequest({
    required this.sessionId,
    required this.utteranceId,
    required this.baseRevision,
    required this.draftText,
    required this.latestText,
    required this.allowedIntents,
    this.clarification,
    this.resolveAction = false,
    this.allowQuestion = false,
    this.ui,
  }) : assert(
         !allowQuestion || resolveAction,
         'allow_question 仅能与 resolve_action 同时开启',
       );

  final String sessionId;
  final String utteranceId;
  final int baseRevision;
  final String draftText;
  final String latestText;
  final List<VoiceIntent> allowedIntents;
  final VoiceClarificationTarget? clarification;
  final bool resolveAction;

  /// 是否允许 LLM 兜底返回 `action=question`（把口述整合成问题）。
  ///
  /// 仅 [resolveAction] 为 true 时可用；未开启时服务端不会返回 question。
  final bool allowQuestion;

  /// 当前页面可见动作与实体快照；仅 `resolveAction` 为 true 时使用。
  final VoiceUiContext? ui;

  Map<String, dynamic> toJson() => {
    'session_id': sessionId,
    'utterance_id': utteranceId,
    'base_revision': baseRevision,
    'draft_text': draftText,
    'latest_text': latestText,
    if (resolveAction) 'resolve_action': true,
    if (allowQuestion) 'allow_question': true,
    if (ui != null) 'ui': ui!.toJson(),
    'allowed_intents': [
      for (final intent in allowedIntents) voiceIntentWireName(intent),
    ],
    if (clarification != null)
      'clarification': {
        'candidate_id': clarification!.candidateId,
        'source_utterance_id': clarification!.sourceUtteranceId,
        'base_revision': clarification!.baseRevision,
        'allowed_replies': [
          for (final reply in clarification!.allowedReplies)
            voiceClarificationReplyWireName(reply),
        ],
      },
  };
}

/// 决策响应。
///
/// `decisionSource=jev`（缺省）时严格校验七类分布、总和 1（容差 1e-6）、
/// 有限分数、margin 与 top1-top2 一致、`concentration` 在 `[0,1]`。
/// `decisionSource=llmFallback` 时 Jev 字段允许缺省，但仍校验动作负载、
/// 关联字段与版本非空。
class VoiceDecisionResponse {
  VoiceDecisionResponse({
    required this.sessionId,
    required this.utteranceId,
    required this.baseRevision,
    required this.decisionId,
    required this.candidates,
    this.action,
    required this.margin,
    required this.concentration,
    required this.negatedOrConditional,
    required this.compoundOrAmbiguous,
    required this.requiresClarification,
    required this.modelVersion,
    required this.policyVersion,
    this.decisionSource = VoiceDecisionSource.jev,
    this.fallbackReason,
    this.edit,
    this.uiAction,
    this.uiClarification,
    this.textIssues = const [],
    this.uiJudgment,
    this.question,
  }) {
    _requireNonEmpty('session_id', sessionId);
    _requireNonEmpty('utterance_id', utteranceId);
    _requireNonEmpty('decision_id', decisionId);
    _requireNonEmpty('model_version', modelVersion);
    _requireNonEmpty('policy_version', policyVersion);
    _requireVersion('base_revision', baseRevision);
    if (decisionSource == VoiceDecisionSource.llmFallback) {
      if (action == null) {
        throw const FormatException('llm_fallback 响应必须带 action');
      }
      if (candidates.isNotEmpty) {
        throw const FormatException('llm_fallback 不应伪造 Jev candidates');
      }
    } else {
      if (candidates.length != VoiceIntent.values.length) {
        throw FormatException(
          'candidates 数量应为 ${VoiceIntent.values.length}：${candidates.length}',
        );
      }
      final seen = <VoiceIntent>{};
      var total = 0.0;
      for (final candidate in candidates) {
        if (!seen.add(candidate.intent)) {
          throw FormatException('candidates 含重复意图：${candidate.intent.name}');
        }
        final score = candidate.score;
        if (!score.isFinite || score < 0 || score > 1) {
          throw FormatException('candidates 分数非法：${candidate.intent.name}');
        }
        total += score;
      }
      if ((total - 1).abs() > 1e-6) {
        throw FormatException('candidates 分数总和应为 1：$total');
      }
      final sorted = _sortedScores();
      final expectedMargin = sorted[0] - sorted[1];
      if (!margin.isFinite || margin < 0 || margin > 1) {
        throw FormatException('margin 非法：$margin');
      }
      if ((margin - expectedMargin).abs() > 1e-6) {
        throw FormatException('margin 与 top1-top2 不一致：$margin');
      }
      if (!concentration.isFinite || concentration < 0 || concentration > 1) {
        throw FormatException('concentration 非法：$concentration');
      }
      // 未知辅助枚举与未知/冲突意图都不能被当作已验证的否定或非歧义证据。
      if (negatedOrConditional == VoiceEvidence.unknown ||
          compoundOrAmbiguous == VoiceEvidence.unknown ||
          topIntent == VoiceIntent.unknown) {
        requiresClarification = true;
      }
    }
    if (edit != null) {
      if (action != VoiceDecisionAction.edit) {
        throw const FormatException('edit 仅在 action=edit 时允许');
      }
      if (edit!.sessionId != sessionId ||
          edit!.utteranceId != utteranceId ||
          edit!.baseRevision != baseRevision) {
        throw const FormatException('edit 关联字段与决策不一致');
      }
    }
    if (uiAction != null) {
      if (action != VoiceDecisionAction.uiAction) {
        throw const FormatException('ui_action 仅在 action=ui_action 时允许');
      }
    } else if (action == VoiceDecisionAction.uiAction) {
      throw const FormatException('action=ui_action 缺少 ui_action');
    }
    if (uiClarification != null) {
      if (action != VoiceDecisionAction.clarify) {
        throw const FormatException('ui_clarification 仅在 action=clarify 时允许');
      }
      if (uiAction != null) {
        throw const FormatException('ui_action 与 ui_clarification 不能共存');
      }
    }
    if (question != null) {
      if (action != VoiceDecisionAction.question) {
        throw const FormatException('question 仅在 action=question 时允许');
      }
      if (edit != null || uiAction != null || uiClarification != null) {
        throw const FormatException('question 不能与其他动作负载共存');
      }
    } else if (action == VoiceDecisionAction.question) {
      throw const FormatException('action=question 缺少 question');
    }
  }

  factory VoiceDecisionResponse.fromJson(Map<String, dynamic> json) {
    final decisionSource = parseVoiceDecisionSource(json['decision_source']);
    final isFallback = decisionSource == VoiceDecisionSource.llmFallback;
    final rawCandidates = json['candidates'];
    final candidates = (rawCandidates == null && isFallback)
        ? const <VoiceIntentCandidate>[]
        : _objects(json, 'candidates')
              .map((raw) {
                final intent = parseVoiceIntent(raw['intent']);
                final score = raw['score'];
                if (score is! num || !score.toDouble().isFinite) {
                  throw FormatException('candidates 分数应为有限数值：${raw['intent']}');
                }
                return VoiceIntentCandidate(
                  intent: intent,
                  score: score.toDouble(),
                );
              })
              .toList(growable: false);
    final clarification = json['requires_clarification'];
    final bool requiresClarification;
    if (clarification is bool) {
      requiresClarification = clarification;
    } else if (isFallback) {
      requiresClarification = false;
    } else {
      throw FormatException(
        'requires_clarification 应为布尔：${clarification.runtimeType}',
      );
    }
    VoiceDecisionAction? action;
    if (json.containsKey('action')) {
      action = parseVoiceDecisionAction(json['action']);
    }
    VoiceDraftEditResponse? edit;
    final rawEdit = json['edit'];
    if (rawEdit != null) {
      if (rawEdit is! Map<String, dynamic>) {
        throw const FormatException('edit 应为对象');
      }
      edit = VoiceDraftEditResponse.fromJson(rawEdit);
    }
    VoiceUiActionPayload? uiAction;
    final rawUiAction = json['ui_action'];
    if (rawUiAction != null) {
      if (rawUiAction is! Map<String, dynamic>) {
        throw const FormatException('ui_action 应为对象');
      }
      uiAction = VoiceUiActionPayload.fromJson(rawUiAction);
    }
    VoiceUiClarificationPayload? uiClarification;
    final rawUiClarification = json['ui_clarification'];
    if (rawUiClarification != null) {
      if (rawUiClarification is! Map<String, dynamic>) {
        throw const FormatException('ui_clarification 应为对象');
      }
      uiClarification = VoiceUiClarificationPayload.fromJson(
        rawUiClarification,
      );
    }
    final textIssues = <VoiceTextIssue>[];
    final rawIssues = json['text_issues'];
    if (rawIssues != null) {
      if (rawIssues is! List) {
        throw FormatException('text_issues 应为数组：${rawIssues.runtimeType}');
      }
      if (rawIssues.length > maxVoiceTextIssues) {
        throw FormatException('text_issues 超过上限：${rawIssues.length}');
      }
      for (final item in rawIssues) {
        if (item is! Map<String, dynamic>) {
          throw const FormatException('text_issues 元素应为对象');
        }
        textIssues.add(VoiceTextIssue.fromJson(item));
      }
    }
    VoiceUiJudgment? uiJudgment;
    final rawUiJudgment = json['ui_judgment'];
    if (rawUiJudgment != null) {
      if (rawUiJudgment is! Map<String, dynamic>) {
        throw const FormatException('ui_judgment 应为对象');
      }
      uiJudgment = VoiceUiJudgment.fromJson(rawUiJudgment);
    }
    VoiceQuestionResolution? question;
    final rawQuestion = json['question'];
    if (rawQuestion != null) {
      if (rawQuestion is! Map<String, dynamic>) {
        throw const FormatException('question 应为对象');
      }
      question = VoiceQuestionResolution.fromJson(rawQuestion);
    }
    return VoiceDecisionResponse(
      action: action,
      edit: edit,
      uiAction: uiAction,
      uiClarification: uiClarification,
      textIssues: textIssues,
      uiJudgment: uiJudgment,
      question: question,
      sessionId: _requiredString(json, 'session_id'),
      utteranceId: _requiredString(json, 'utterance_id'),
      baseRevision: _requiredVersion(json, 'base_revision'),
      decisionId: _requiredString(json, 'decision_id'),
      decisionSource: decisionSource,
      fallbackReason: _optionalString(json, 'fallback_reason'),
      candidates: candidates,
      margin: isFallback && json['margin'] == null
          ? 0
          : _requiredDouble(json, 'margin'),
      concentration: isFallback && json['concentration'] == null
          ? 0
          : _requiredDouble(json, 'concentration'),
      negatedOrConditional: parseVoiceEvidence(json['negated_or_conditional']),
      compoundOrAmbiguous: parseVoiceEvidence(json['compound_or_ambiguous']),
      requiresClarification: requiresClarification,
      modelVersion: _requiredString(json, 'model_version'),
      policyVersion: _requiredString(json, 'policy_version'),
    );
  }

  final String sessionId;
  final String utteranceId;
  final int baseRevision;
  final String decisionId;
  final VoiceDecisionSource decisionSource;
  final String? fallbackReason;
  final List<VoiceIntentCandidate> candidates;
  final VoiceDecisionAction? action;
  final double margin;
  final double concentration;
  final VoiceEvidence negatedOrConditional;
  final VoiceEvidence compoundOrAmbiguous;

  /// 未知意图或未知辅助证据时为 true（构造时已强制）。
  bool requiresClarification;

  final String modelVersion;
  final String policyVersion;

  /// 两阶段决策中 LLM 一次返回的改写结果；仅 `action=edit` 时存在。
  ///
  /// 存在时客户端直接按 `result_text` 整段替换，不再请求 `/api/voice/draft-edits`。
  final VoiceDraftEditResponse? edit;

  /// 两阶段决策中 LLM 从页面快照选出的页面动作；仅 `action=ui_action` 时存在。
  final VoiceUiActionPayload? uiAction;

  /// 页面动作的多候选澄清；仅 `action=clarify` 时可能存在。
  final VoiceUiClarificationPayload? uiClarification;

  /// 阶段 1 程序规则发现的文本问题；文本正常时为空。
  final List<VoiceTextIssue> textIssues;

  /// 阶段 2 Jev 对页面可见操作的分组判断（只判断、不执行）。
  final VoiceUiJudgment? uiJudgment;

  /// 阶段 3 LLM 兜底整合出的问题；仅 `action=question` 时存在。
  final VoiceQuestionResolution? question;

  /// 最高分意图。并列时按闭集顺序取前者，调用方仍须检查 [margin] 与澄清。
  VoiceIntent get topIntent {
    if (candidates.isEmpty) return VoiceIntent.unknown;
    VoiceIntent? best;
    var bestScore = -1.0;
    for (final intent in VoiceIntent.values) {
      final score = scoreOf(intent);
      if (score > bestScore) {
        bestScore = score;
        best = intent;
      }
    }
    return best ?? VoiceIntent.unknown;
  }

  double scoreOf(VoiceIntent intent) {
    for (final candidate in candidates) {
      if (candidate.intent == intent) return candidate.score;
    }
    return 0;
  }

  List<double> _sortedScores() {
    final scores = candidates.map((candidate) => candidate.score).toList();
    scores.sort((a, b) => b.compareTo(a));
    return scores;
  }
}

/// 草稿改写请求。`instruction` 是关联的原始口述，不是 Jev 生成的自由文本。
class VoiceDraftEditRequest {
  const VoiceDraftEditRequest({
    required this.sessionId,
    required this.utteranceId,
    required this.baseRevision,
    required this.originalText,
    required this.instruction,
  });

  final String sessionId;
  final String utteranceId;
  final int baseRevision;
  final String originalText;
  final String instruction;

  Map<String, dynamic> toJson() => {
    'session_id': sessionId,
    'utterance_id': utteranceId,
    'base_revision': baseRevision,
    'original_text': originalText,
    'instruction': instruction,
  };
}

/// 模型给出的辅助变更项（非权威 diff）。
class VoiceDraftChange {
  const VoiceDraftChange({required this.from, required this.to});

  final String from;
  final String to;
}

/// 草稿改写响应。
///
/// `changes` 仅辅助展示，客户端要自行算 diff；`warnings` 是可见提示。
class VoiceDraftEditResponse {
  VoiceDraftEditResponse({
    required this.sessionId,
    required this.utteranceId,
    required this.baseRevision,
    required this.resultText,
    required this.changes,
    required this.warnings,
    required this.modelVersion,
    required this.policyVersion,
  }) {
    _requireNonEmpty('session_id', sessionId);
    _requireNonEmpty('utterance_id', utteranceId);
    _requireVersion('base_revision', baseRevision);
    if (resultText.trim().isEmpty) {
      throw const FormatException('result_text 不能为空');
    }
    if (resultText.runes.length > maxVoiceDraftScalars) {
      throw const FormatException(
        'result_text 超过 $maxVoiceDraftScalars 个 scalar',
      );
    }
    if (changes.length > 100) {
      throw FormatException('changes 超过 100 项：${changes.length}');
    }
    for (final change in changes) {
      if (change.from.runes.length > maxVoiceDraftScalars ||
          change.to.runes.length > maxVoiceDraftScalars) {
        throw const FormatException('changes 单项文本超过草稿上限');
      }
    }
    if (warnings.length > 20) {
      throw FormatException('warnings 超过 20 项：${warnings.length}');
    }
    for (final warning in warnings) {
      if (warning.runes.length > 256) {
        throw const FormatException('warnings 单项超过 256 个 scalar');
      }
    }
    _requireNonEmpty('model_version', modelVersion);
    _requireNonEmpty('policy_version', policyVersion);
  }

  factory VoiceDraftEditResponse.fromJson(Map<String, dynamic> json) {
    final changes = _objects(json, 'changes')
        .map(
          (raw) => VoiceDraftChange(
            from: _stringValue(raw, 'from'),
            to: _stringValue(raw, 'to'),
          ),
        )
        .toList(growable: false);
    final warnings = _strings(json, 'warnings');
    return VoiceDraftEditResponse(
      sessionId: _requiredString(json, 'session_id'),
      utteranceId: _requiredString(json, 'utterance_id'),
      baseRevision: _requiredVersion(json, 'base_revision'),
      resultText: _requiredString(json, 'result_text'),
      changes: changes,
      warnings: warnings,
      modelVersion: _requiredString(json, 'model_version'),
      policyVersion: _requiredString(json, 'policy_version'),
    );
  }

  final String sessionId;
  final String utteranceId;
  final int baseRevision;
  final String resultText;
  final List<VoiceDraftChange> changes;
  final List<String> warnings;
  final String modelVersion;
  final String policyVersion;
}

/// 草稿上限（Unicode scalar，与服务端候选提案一致）。
const int maxVoiceDraftScalars = 16000;

/// 最终动作的 wire 名称（`uiAction` 对应 `ui_action`）。
String voiceDecisionActionWireName(VoiceDecisionAction action) =>
    action == VoiceDecisionAction.uiAction ? 'ui_action' : action.name;

/// 解析最终动作；未知值直接报错，不降级成其他动作。
VoiceDecisionAction parseVoiceDecisionAction(Object? value) {
  for (final action in VoiceDecisionAction.values) {
    if (voiceDecisionActionWireName(action) == value) return action;
  }
  throw const FormatException('action 不合法');
}

/// 解析响应来源；缺省按 Jev 处理，未知值直接报错。
VoiceDecisionSource parseVoiceDecisionSource(Object? value) {
  if (value == null || value == 'jev') return VoiceDecisionSource.jev;
  if (value == 'llm_fallback') return VoiceDecisionSource.llmFallback;
  throw FormatException('未知语音决策来源：$value');
}

/// 意图的 wire 名称（snake_case 闭集）。
String voiceIntentWireName(VoiceIntent intent) => intent.name;

/// 解析意图；未知值不降级为 append/unknown，直接报错交给上层保留候选。
VoiceIntent parseVoiceIntent(Object? value) {
  for (final intent in VoiceIntent.values) {
    if (value == voiceIntentWireName(intent)) return intent;
  }
  throw FormatException('未知意图：${value.runtimeType}');
}

/// 解析辅助证据；未知或缺失安全降级为 [VoiceEvidence.unknown]。
VoiceEvidence parseVoiceEvidence(Object? value) {
  if (value == 'yes') return VoiceEvidence.yes;
  if (value == 'no') return VoiceEvidence.no;
  return VoiceEvidence.unknown;
}

/// 澄清答复的 wire 名称。
String voiceClarificationReplyWireName(VoiceClarificationReply reply) =>
    reply.name;

String _requiredString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('$key 应为非空字符串：${value.runtimeType}');
  }
  return value;
}

String _stringValue(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw FormatException('$key 应为字符串：${value.runtimeType}');
  }
  return value;
}

int _requiredVersion(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! int) {
    throw FormatException('$key 应为整数：${value.runtimeType}');
  }
  _requireVersion(key, value);
  return value;
}

double _requiredDouble(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! num || !value.toDouble().isFinite) {
    throw FormatException('$key 应为有限数值：${value.runtimeType}');
  }
  return value.toDouble();
}

double _requiredUnit(Map<String, dynamic> json, String key) {
  final value = _requiredDouble(json, key);
  if (value < 0 || value > 1) {
    throw FormatException('$key 应在 [0,1]：$value');
  }
  return value;
}

String? _optionalString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! String || value.isEmpty) {
    throw FormatException('$key 应为非空字符串：${value.runtimeType}');
  }
  return value;
}

List<Map<String, dynamic>> _objects(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! List) {
    throw FormatException('$key 应为数组：${value.runtimeType}');
  }
  return value
      .map((item) {
        if (item is! Map<String, dynamic>) {
          throw FormatException('$key 元素应为对象：${item.runtimeType}');
        }
        return item;
      })
      .toList(growable: false);
}

List<String> _strings(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! List) {
    throw FormatException('$key 应为数组：${value.runtimeType}');
  }
  return value
      .map((item) {
        if (item is! String) {
          throw FormatException('$key 元素应为字符串：${item.runtimeType}');
        }
        return item;
      })
      .toList(growable: false);
}

void _requireNonEmpty(String key, String value) {
  if (value.isEmpty) throw FormatException('$key 不能为空');
}

void _requireVersion(String key, int value) {
  // JSON 安全整数边界：超过它会在 JS/Go 侧丢精度。
  if (value < 0 || value > 9007199254740991) {
    throw FormatException('$key 超出非负安全整数范围：$value');
  }
}
