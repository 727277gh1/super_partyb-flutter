import 'dart:convert';
import 'dart:io';

import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

void main() {
  final fixture = jsonDecode(
    File('fixtures/voice-contract.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  test('候选 fixture 明确标注未实现状态', () {
    expect(fixture['status'], 'candidate');
    expect(fixture['note'], contains('尚未实现'));
    expect(fixture['schema_version'], 0);
  });

  test('决策请求序列化保留关联字段与澄清对象', () {
    final raw = fixture['decision_request'] as Map<String, dynamic>;
    final request = VoiceDecisionRequest(
      sessionId: raw['session_id'] as String,
      utteranceId: raw['utterance_id'] as String,
      baseRevision: raw['base_revision'] as int,
      draftText: raw['draft_text'] as String,
      latestText: raw['latest_text'] as String,
      allowedIntents: const [
        VoiceIntent.append,
        VoiceIntent.edit,
        VoiceIntent.send,
        VoiceIntent.rerecord,
        VoiceIntent.cancel,
        VoiceIntent.undo,
        VoiceIntent.unknown,
      ],
      clarification: const VoiceClarificationTarget(
        candidateId: 'candidate-demo-1',
        sourceUtteranceId: 'utterance-demo-1',
        baseRevision: 6,
        allowedReplies: [
          VoiceClarificationReply.adopt,
          VoiceClarificationReply.discard,
          VoiceClarificationReply.retry,
          VoiceClarificationReply.rerecord,
        ],
      ),
    );
    final json = request.toJson();
    expect(json['session_id'], raw['session_id']);
    expect(json['utterance_id'], raw['utterance_id']);
    expect(json['base_revision'], raw['base_revision']);
    expect(json['allowed_intents'], raw['allowed_intents']);
    expect(json['clarification'], raw['clarification']);
    expect(json.containsKey('candidate_id'), isFalse);
  });

  test('决策响应解析完整分布并保留模型与策略版本', () {
    final response = VoiceDecisionResponse.fromJson(
      fixture['decision_response'] as Map<String, dynamic>,
    );
    expect(response.sessionId, 'session-demo-1');
    expect(response.utteranceId, 'utterance-demo-2');
    expect(response.baseRevision, 7);
    expect(response.decisionId, 'decision-demo-2');
    expect(response.candidates, hasLength(VoiceIntent.values.length));
    expect(response.scoreOf(VoiceIntent.edit), closeTo(0.88, 1e-9));
    expect(response.topIntent, VoiceIntent.edit);
    expect(response.margin, closeTo(0.8, 1e-9));
    expect(response.concentration, closeTo(0.72, 1e-9));
    expect(response.negatedOrConditional, VoiceEvidence.no);
    expect(response.compoundOrAmbiguous, VoiceEvidence.no);
    expect(response.requiresClarification, isFalse);
    expect(response.modelVersion, 'mock-jev-v0');
    expect(response.policyVersion, 'voice-demo-v0');
  });

  test('保留 Jev 候选并单独解析最终动作，拒绝 unknown 动作', () {
    final raw = _decisionJson(fixture);
    raw['action'] = 'clarify';
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.action, VoiceDecisionAction.clarify);
    expect(response.topIntent, VoiceIntent.edit);
    raw['action'] = 'unknown';
    expect(() => VoiceDecisionResponse.fromJson(raw), throwsFormatException);
  });

  test('未知意图抛固定错误，不降级为 append', () {
    final raw = _decisionJson(fixture);
    raw['candidates'] = [
      for (final entry in raw['candidates'] as List<dynamic>)
        if ((entry as Map<String, dynamic>)['intent'] == 'edit')
          {'intent': 'delete', 'score': entry['score']}
        else
          entry,
    ];
    expect(
      () => VoiceDecisionResponse.fromJson(raw),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('未知意图'),
        ),
      ),
    );
  });

  test('缺字段、非法分数与分布错误都被拒绝', () {
    final missing = _decisionJson(fixture)..remove('decision_id');
    expect(
      () => VoiceDecisionResponse.fromJson(missing),
      throwsFormatException,
    );

    final nan = _decisionJson(fixture);
    (nan['candidates'] as List<dynamic>)[0] = {
      'intent': 'append',
      'score': double.nan,
    };
    expect(() => VoiceDecisionResponse.fromJson(nan), throwsFormatException);

    final negative = _decisionJson(fixture);
    (negative['candidates'] as List<dynamic>)[1] = {
      'intent': 'edit',
      'score': -0.2,
    };
    expect(
      () => VoiceDecisionResponse.fromJson(negative),
      throwsFormatException,
    );

    final badSum = _decisionJson(fixture);
    (badSum['candidates'] as List<dynamic>)[1] = {
      'intent': 'edit',
      'score': 0.9,
    };
    expect(() => VoiceDecisionResponse.fromJson(badSum), throwsFormatException);

    final badMargin = _decisionJson(fixture)..['margin'] = 0.2;
    expect(
      () => VoiceDecisionResponse.fromJson(badMargin),
      throwsFormatException,
    );

    final duplicated = _decisionJson(fixture);
    (duplicated['candidates'] as List<dynamic>)[1] = {
      'intent': 'append',
      'score': 0.88,
    };
    expect(
      () => VoiceDecisionResponse.fromJson(duplicated),
      throwsFormatException,
    );
  });

  test('未知辅助证据降级为 unknown 并强制澄清；未知意图同样强制澄清', () {
    final raw = _decisionJson(fixture);
    raw['negated_or_conditional'] = 'maybe';
    raw['compound_or_ambiguous'] = null;
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.negatedOrConditional, VoiceEvidence.unknown);
    expect(response.compoundOrAmbiguous, VoiceEvidence.unknown);
    expect(response.requiresClarification, isTrue);

    final unknownTop = _decisionJson(fixture);
    final list = unknownTop['candidates'] as List<dynamic>;
    list[1] = {'intent': 'edit', 'score': 0.08};
    list[0] = {'intent': 'append', 'score': 0.88};
    final top = VoiceDecisionResponse.fromJson(unknownTop);
    expect(top.topIntent, VoiceIntent.append);
    expect(top.requiresClarification, isFalse);
  });

  test('base_revision 必须是 JSON 安全非负整数', () {
    for (final value in <Object>[-1, 1.5, '7']) {
      expect(
        () => VoiceDecisionResponse.fromJson(
          _decisionJson(fixture)..['base_revision'] = value,
        ),
        throwsFormatException,
        reason: '$value',
      );
    }
    expect(
      () => VoiceDecisionResponse.fromJson(
        _decisionJson(fixture)..['base_revision'] = 9007199254740992,
      ),
      throwsFormatException,
    );
  });

  test('改写请求使用原始口述；响应解析 diff 辅助与警告', () {
    final requestRaw = fixture['draft_edit_request'] as Map<String, dynamic>;
    final request = VoiceDraftEditRequest(
      sessionId: requestRaw['session_id'] as String,
      utteranceId: requestRaw['utterance_id'] as String,
      baseRevision: requestRaw['base_revision'] as int,
      originalText: requestRaw['original_text'] as String,
      instruction: requestRaw['instruction'] as String,
    );
    expect(request.toJson(), requestRaw);
    expect(request.instruction, '改成四点');

    final response = VoiceDraftEditResponse.fromJson(
      fixture['draft_edit_response'] as Map<String, dynamic>,
    );
    expect(response.baseRevision, 7);
    expect(response.resultText, '明天下午四点开会。');
    expect(response.changes, hasLength(1));
    expect(response.changes.single.from, '三点');
    expect(response.changes.single.to, '四点');
    expect(response.warnings, isEmpty);
  });

  test('两阶段决策可内联返回改写结果，并校验关联字段与动作', () {
    final raw = _decisionJson(fixture);
    raw['action'] = 'edit';
    final edit = jsonDecode(
      jsonEncode(fixture['draft_edit_response']),
    ) as Map<String, dynamic>;
    raw['edit'] = edit;
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.action, VoiceDecisionAction.edit);
    expect(response.edit, isNotNull);
    expect(response.edit!.resultText, '明天下午四点开会。');
    expect(response.edit!.changes.single.from, '三点');

    final wrongAction = _decisionJson(fixture)
      ..['action'] = 'append'
      ..['edit'] = edit;
    expect(
      () => VoiceDecisionResponse.fromJson(wrongAction),
      throwsFormatException,
      reason: '非 edit 动作不得携带 edit',
    );

    final mismatch = _decisionJson(fixture)
      ..['action'] = 'edit'
      ..['edit'] = {...edit, 'base_revision': 8};
    expect(
      () => VoiceDecisionResponse.fromJson(mismatch),
      throwsFormatException,
      reason: '关联字段不一致的 edit 必须拒绝',
    );

    final nonObject = _decisionJson(fixture)
      ..['action'] = 'edit'
      ..['edit'] = 'nope';
    expect(
      () => VoiceDecisionResponse.fromJson(nonObject),
      throwsFormatException,
    );
  });

  test('决策请求可携带页面动作快照，响应可解析 ui_action', () {
    const request = VoiceDecisionRequest(
      sessionId: 's1',
      utteranceId: 'u1',
      baseRevision: 3,
      draftText: '草稿',
      latestText: '删掉报价附件',
      allowedIntents: [VoiceIntent.append, VoiceIntent.edit],
      resolveAction: true,
      ui: VoiceUiContext(
        revision: 'ui_1',
        actions: ['attachment.remove'],
        entities: {
          'attachment': [
            VoiceUiEntity(id: 'attachment:1', ordinal: 2, label: '报价.xlsx'),
          ],
        },
      ),
    );
    expect(request.toJson()['ui'], {
      'revision': 'ui_1',
      'actions': ['attachment.remove'],
      'entities': {
        'attachment': [
          {
            'id': 'attachment:1',
            'ordinal': 2,
            'label': '报价.xlsx',
            'enabled': true,
          },
        ],
      },
    });

    final raw = _decisionJson(fixture)
      ..['action'] = 'ui_action'
      ..['ui_action'] = {
        'action': 'attachment.remove',
        'target_id': 'attachment:1',
        'target_type': 'attachment',
      };
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.action, VoiceDecisionAction.uiAction);
    expect(response.uiAction?.action, 'attachment.remove');
    expect(response.uiAction?.targetId, 'attachment:1');
    expect(response.uiAction?.targetType, 'attachment');

    final wrongAction = _decisionJson(fixture)
      ..['action'] = 'append'
      ..['ui_action'] = raw['ui_action'];
    expect(
      () => VoiceDecisionResponse.fromJson(wrongAction),
      throwsFormatException,
      reason: '非 ui_action 动作不得携带 ui_action',
    );

    final missingPayload = _decisionJson(fixture)..['action'] = 'ui_action';
    expect(
      () => VoiceDecisionResponse.fromJson(missingPayload),
      throwsFormatException,
      reason: 'ui_action 必须带负载',
    );

    final targetWithoutType = _decisionJson(fixture)
      ..['action'] = 'ui_action'
      ..['ui_action'] = {
        'action': 'attachment.remove',
        'target_id': 'attachment:1',
      };
    expect(
      () => VoiceDecisionResponse.fromJson(targetWithoutType),
      throwsFormatException,
      reason: '目标动作必须回显 target_type',
    );
  });

  test('页面动作多候选澄清仅在 clarify 时允许，并校验候选列表', () {
    final raw = _decisionJson(fixture)
      ..['action'] = 'clarify'
      ..['requires_clarification'] = true
      ..['ui_clarification'] = {
        'action': 'attachment.remove',
        'target_type': 'attachment',
        'candidate_ids': ['attachment:1', 'attachment:2'],
      };
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.action, VoiceDecisionAction.clarify);
    expect(response.uiClarification?.action, 'attachment.remove');
    expect(response.uiClarification?.targetType, 'attachment');
    expect(response.uiClarification?.candidateIds, [
      'attachment:1',
      'attachment:2',
    ]);

    final wrongAction = _decisionJson(fixture)
      ..['action'] = 'append'
      ..['ui_clarification'] = raw['ui_clarification'];
    expect(
      () => VoiceDecisionResponse.fromJson(wrongAction),
      throwsFormatException,
      reason: '非 clarify 动作不得携带 ui_clarification',
    );

    for (final payload in [
      {
        'action': 'attachment.remove',
        'target_type': 'attachment',
        'candidate_ids': ['attachment:1'],
      },
      {
        'action': 'attachment.remove',
        'target_type': 'attachment',
        'candidate_ids': ['attachment:1', 'attachment:1'],
      },
      {
        'action': 'attachment.remove',
        'target_type': 'attachment',
        'candidate_ids': ['attachment:1', ''],
      },
      {
        'action': 'attachment.remove',
        'target_type': 'attachment',
        'candidate_ids': ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i'],
      },
    ]) {
      final broken = _decisionJson(fixture)
        ..['action'] = 'clarify'
        ..['ui_clarification'] = payload;
      expect(
        () => VoiceDecisionResponse.fromJson(broken),
        throwsFormatException,
        reason: '$payload',
      );
    }

    final nonObject = _decisionJson(fixture)
      ..['action'] = 'clarify'
      ..['ui_clarification'] = 'nope';
    expect(
      () => VoiceDecisionResponse.fromJson(nonObject),
      throwsFormatException,
    );
  });

  test('改写响应拒绝空结果、超限结果与缺失数组', () {
    final raw = fixture['draft_edit_response'] as Map<String, dynamic>;
    expect(
      () => VoiceDraftEditResponse.fromJson({...raw, 'result_text': '  '}),
      throwsFormatException,
    );
    expect(
      () => VoiceDraftEditResponse.fromJson({
        ...raw,
        'result_text': 'a'.padRight(maxVoiceDraftScalars + 1, 'a'),
      }),
      throwsFormatException,
    );
    expect(
      () => VoiceDraftEditResponse.fromJson({...raw}..remove('changes')),
      throwsFormatException,
    );
    expect(
      () => VoiceDraftEditResponse.fromJson({...raw}..remove('warnings')),
      throwsFormatException,
    );
    expect(
      () => VoiceDraftEditResponse.fromJson({...raw, 'base_revision': -2}),
      throwsFormatException,
    );
  });

  test('决策请求可开启 allow_question，且必须与 resolve_action 同时使用', () {
    const request = VoiceDecisionRequest(
      sessionId: 's1',
      utteranceId: 'u1',
      baseRevision: 1,
      draftText: '明天下午三点开会',
      latestText: '三点开会吗',
      allowedIntents: [VoiceIntent.append, VoiceIntent.edit],
      resolveAction: true,
      allowQuestion: true,
    );
    final json = request.toJson();
    expect(json['resolve_action'], isTrue);
    expect(json['allow_question'], isTrue);

    const disabled = VoiceDecisionRequest(
      sessionId: 's1',
      utteranceId: 'u1',
      baseRevision: 1,
      draftText: '草稿',
      latestText: '三点开会吗',
      allowedIntents: [VoiceIntent.append],
    );
    expect(disabled.toJson().containsKey('resolve_action'), isFalse);
    expect(disabled.toJson().containsKey('allow_question'), isFalse);

    expect(
      () => VoiceDecisionRequest(
        sessionId: 's1',
        utteranceId: 'u1',
        baseRevision: 1,
        draftText: '草稿',
        latestText: '三点开会吗',
        allowedIntents: const [VoiceIntent.append],
        allowQuestion: true,
      ),
      throwsA(isA<AssertionError>()),
      reason: 'allow_question 不能脱离 resolve_action 单独开启',
    );
  });

  test('响应解析阶段 1 文本问题与阶段 2 分组判断', () {
    final raw = _decisionJson(fixture)
      ..['text_issues'] = [
        {'code': 'repetition', 'detail': '重复 2-gram'},
        {'code': 'fragment'},
      ]
      ..['ui_judgment'] = {
        'matched': true,
        'domain': 'reply',
        'action': 'reply.replay',
        'domain_score': 0.91,
        'action_score': 0.88,
        'margin': 0.42,
      };
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.textIssues.map((e) => e.code), ['repetition', 'fragment']);
    expect(response.textIssues.first.detail, '重复 2-gram');
    expect(response.textIssues.last.detail, '');
    expect(response.uiJudgment?.matched, isTrue);
    expect(response.uiJudgment?.domain, 'reply');
    expect(response.uiJudgment?.action, 'reply.replay');
    expect(response.uiJudgment?.domainScore, closeTo(0.91, 1e-9));
    expect(response.uiJudgment?.margin, closeTo(0.42, 1e-9));

    final unmatched = _decisionJson(fixture)
      ..['ui_judgment'] = {
        'matched': false,
        'domain_score': 0.0,
        'action_score': 0.0,
        'margin': 0.0,
      };
    final none = VoiceDecisionResponse.fromJson(unmatched);
    expect(none.uiJudgment?.matched, isFalse);
    expect(none.uiJudgment?.domain, isNull);
    expect(none.uiJudgment?.action, isNull);

    final missingAction = _decisionJson(fixture)
      ..['ui_judgment'] = {
        'matched': true,
        'domain': 'reply',
        'domain_score': 0.9,
        'action_score': 0.9,
        'margin': 0.4,
      };
    expect(
      () => VoiceDecisionResponse.fromJson(missingAction),
      throwsFormatException,
    );

    final badScore = _decisionJson(fixture)
      ..['ui_judgment'] = {
        'matched': false,
        'domain_score': 1.2,
        'action_score': 0.0,
        'margin': 0.0,
      };
    expect(
      () => VoiceDecisionResponse.fromJson(badScore),
      throwsFormatException,
    );
  });

  test('llm_fallback 响应允许缺省 Jev 字段并解析 question 动作', () {
    final raw = <String, dynamic>{
      'session_id': 'session-demo-1',
      'utterance_id': 'utterance-demo-2',
      'base_revision': 7,
      'decision_id': 'decision-fallback-1',
      'decision_source': 'llm_fallback',
      'fallback_reason': 'jev_timeout',
      'requires_clarification': false,
      'model_version': 'mock-llm-v0',
      'policy_version': 'voice-fallback-v0',
      'action': 'question',
      'question': {
        'text': '明天下午三点开会吗？',
        'changes': <Map<String, dynamic>>[],
        'warnings': <String>[],
        'auto_submit': true,
        'model_version': 'mock-llm-v0',
        'policy_version': 'voice-fallback-v0',
      },
    };
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.decisionSource, VoiceDecisionSource.llmFallback);
    expect(response.fallbackReason, 'jev_timeout');
    expect(response.candidates, isEmpty);
    expect(response.topIntent, VoiceIntent.unknown);
    expect(response.scoreOf(VoiceIntent.append), 0);
    expect(response.margin, 0);
    expect(response.concentration, 0);
    expect(response.action, VoiceDecisionAction.question);
    expect(response.question?.text, '明天下午三点开会吗？');
    expect(response.question?.autoSubmit, isTrue);
    expect(response.requiresClarification, isFalse);

    final forged = {
      ...raw,
      'candidates': fixture['decision_response']['candidates'],
    };
    expect(
      () => VoiceDecisionResponse.fromJson(forged),
      throwsFormatException,
      reason: 'llm_fallback 不应携带伪造 Jev 候选',
    );
    final unknownSource = {...raw, 'decision_source': 'other'};
    expect(
      () => VoiceDecisionResponse.fromJson(unknownSource),
      throwsFormatException,
      reason: '未知来源必须拒绝',
    );
  });

  test('question 动作仅在带 question 时允许，并校验限额与自动提交标记', () {
    final raw = _decisionJson(fixture)
      ..['action'] = 'question'
      ..['question'] = {
        'text': '明天下午三点开会吗？',
        'changes': [
          {'from': '开会', 'to': '开会吗？'},
        ],
        'warnings': ['已补全问号'],
        'auto_submit': true,
        'model_version': 'mock-llm',
        'policy_version': 'voice-question-v0',
      };
    final response = VoiceDecisionResponse.fromJson(raw);
    expect(response.action, VoiceDecisionAction.question);
    expect(response.question?.text, '明天下午三点开会吗？');
    expect(response.question?.changes.single.to, '开会吗？');
    expect(response.question?.warnings, ['已补全问号']);
    expect(response.question?.autoSubmit, isTrue);
    expect(response.question?.modelVersion, 'mock-llm');
    expect(response.question?.policyVersion, 'voice-question-v0');

    final wrongAction = _decisionJson(fixture)
      ..['action'] = 'append'
      ..['question'] = raw['question'];
    expect(
      () => VoiceDecisionResponse.fromJson(wrongAction),
      throwsFormatException,
      reason: '非 question 动作不得携带 question',
    );

    final missingQuestion = _decisionJson(fixture)..['action'] = 'question';
    expect(
      () => VoiceDecisionResponse.fromJson(missingQuestion),
      throwsFormatException,
      reason: 'question 动作必须带负载',
    );

    final payload = raw['question'] as Map<String, dynamic>;
    for (final broken in [
      {...payload, 'text': '  '},
      {...payload, 'auto_submit': 'yes'},
      {...payload, 'changes': 'nope'},
      {...payload, 'warnings': List.filled(21, 'a')},
      {...payload, 'model_version': ''},
    ]) {
      final candidate = _decisionJson(fixture)
        ..['action'] = 'question'
        ..['question'] = broken;
      expect(
        () => VoiceDecisionResponse.fromJson(candidate),
        throwsFormatException,
        reason: '$broken',
      );
    }
  });
}

Map<String, dynamic> _decisionJson(Map<String, dynamic> fixture) =>
    jsonDecode(jsonEncode(fixture['decision_response']))
        as Map<String, dynamic>;
