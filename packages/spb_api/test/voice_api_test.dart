import 'dart:async';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

VoiceDecisionRequest _request() => const VoiceDecisionRequest(
  sessionId: 'session-1',
  utteranceId: 'u2',
  baseRevision: 3,
  draftText: '明天下午三点开会。',
  latestText: '改成四点',
  allowedIntents: [
    VoiceIntent.append,
    VoiceIntent.edit,
    VoiceIntent.send,
    VoiceIntent.rerecord,
    VoiceIntent.cancel,
    VoiceIntent.undo,
    VoiceIntent.unknown,
  ],
);

Map<String, dynamic> _responseJson({String sessionId = 'session-1'}) => {
  'session_id': sessionId,
  'utterance_id': 'u2',
  'base_revision': 3,
  'decision_id': 'vd-1',
  'candidates': [
    {'intent': 'append', 'score': 0.03},
    {'intent': 'edit', 'score': 0.8},
    {'intent': 'send', 'score': 0.03},
    {'intent': 'rerecord', 'score': 0.03},
    {'intent': 'cancel', 'score': 0.03},
    {'intent': 'undo', 'score': 0.03},
    {'intent': 'unknown', 'score': 0.05},
  ],
  'margin': 0.75,
  'concentration': 0.8,
  'negated_or_conditional': 'no',
  'compound_or_ambiguous': 'no',
  'requires_clarification': false,
  'model_version': 'jev-1.0',
  'policy_version': 'voice-policy-v0',
};

void main() {
  late Dio dio;
  late DioAdapter adapter;
  late VoiceDecisionApi api;
  late VoiceDraftEditApi editApi;

  setUp(() {
    dio = createDio(baseUrl: 'https://api.test/pba');
    adapter = DioAdapter(dio: dio);
    api = VoiceDecisionApi(dio);
    editApi = VoiceDraftEditApi(dio);
  });

  test('请求路径与正文符合契约，响应解析为七类分布', () async {
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, _responseJson()),
      data: _request().toJson(),
    );

    final result = await api.decide(_request());
    expect(result.sessionId, 'session-1');
    expect(result.utteranceId, 'u2');
    expect(result.baseRevision, 3);
    expect(result.topIntent, VoiceIntent.edit);
    expect(result.scoreOf(VoiceIntent.edit), 0.8);
    expect(result.requiresClarification, isFalse);
    expect(result.modelVersion, 'jev-1.0');
  });

  test('页面动作请求携带 ui 快照，响应按快照校验动作与目标', () async {
    const request = VoiceDecisionRequest(
      sessionId: 'session-1',
      utteranceId: 'u2',
      baseRevision: 3,
      draftText: '明天下午三点开会。',
      latestText: '删掉报价附件',
      allowedIntents: [
        VoiceIntent.append,
        VoiceIntent.edit,
        VoiceIntent.send,
        VoiceIntent.rerecord,
        VoiceIntent.cancel,
        VoiceIntent.undo,
      ],
      resolveAction: true,
      ui: VoiceUiContext(
        revision: 'ui_1',
        actions: ['attachment.remove'],
        entities: {
          'attachment': [
            VoiceUiEntity(id: 'att:1', ordinal: 2, label: '报价.xlsx'),
          ],
        },
      ),
    );
    final body = {
      ..._responseJson(),
      'action': 'ui_action',
      'ui_action': {
        'action': 'attachment.remove',
        'target_id': 'att:1',
        'target_type': 'attachment',
      },
    };
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, body),
      data: request.toJson(),
    );
    final result = await api.decide(request);
    expect(result.action, VoiceDecisionAction.uiAction);
    expect(result.uiAction?.action, 'attachment.remove');
    expect(result.uiAction?.targetId, 'att:1');
    expect(result.uiAction?.targetType, 'attachment');

    final invalid = {
      ...body,
      'ui_action': {
        'action': 'attachment.remove',
        'target_id': 'att:99',
        'target_type': 'attachment',
      },
    };
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, invalid),
      data: request.toJson(),
    );
    await expectLater(
      api.decide(request),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );
  });

  test('页面动作多候选澄清按请求快照校验候选', () async {
    const request = VoiceDecisionRequest(
      sessionId: 'session-1',
      utteranceId: 'u2',
      baseRevision: 3,
      draftText: '明天下午三点开会。',
      latestText: '删掉那个报价附件',
      allowedIntents: [
        VoiceIntent.append,
        VoiceIntent.edit,
        VoiceIntent.send,
        VoiceIntent.rerecord,
        VoiceIntent.cancel,
        VoiceIntent.undo,
      ],
      resolveAction: true,
      ui: VoiceUiContext(
        revision: 'ui_1',
        actions: ['attachment.remove'],
        entities: {
          'attachment': [
            VoiceUiEntity(id: 'att:1', ordinal: 1, label: '报价.xlsx'),
            VoiceUiEntity(id: 'att:2', ordinal: 2, label: '报价备份.xlsx'),
            VoiceUiEntity(
              id: 'att:3',
              ordinal: 3,
              label: '旧文件.pdf',
              enabled: false,
            ),
          ],
        },
      ),
    );
    final body = {
      ..._responseJson(),
      'action': 'clarify',
      'requires_clarification': true,
      'ui_clarification': {
        'action': 'attachment.remove',
        'target_type': 'attachment',
        'candidate_ids': ['att:1', 'att:2'],
      },
    };
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, body),
      data: request.toJson(),
    );
    final result = await api.decide(request);
    expect(result.action, VoiceDecisionAction.clarify);
    expect(result.uiClarification?.action, 'attachment.remove');
    expect(result.uiClarification?.candidateIds, ['att:1', 'att:2']);

    for (final ids in [
      ['att:1', 'att:99'],
      ['att:1', 'att:3'],
    ]) {
      final invalid = {
        ...body,
        'ui_clarification': {
          ...body['ui_clarification'] as Map<String, dynamic>,
          'candidate_ids': ids,
        },
      };
      adapter.onPost(
        '/api/voice/decisions',
        (server) => server.reply(200, invalid),
        data: request.toJson(),
      );
      await expectLater(
        api.decide(request),
        throwsA(
          isA<VoiceApiException>().having(
            (e) => e.category,
            'category',
            VoiceErrorCategory.invalidOutput,
          ),
        ),
        reason: '$ids',
      );
    }
  });

  test('question 响应要求请求开启 allow_question，且 ui_judgment 需匹配快照', () async {
    const questionRequest = VoiceDecisionRequest(
      sessionId: 'session-1',
      utteranceId: 'u2',
      baseRevision: 3,
      draftText: '明天下午三点开会。',
      latestText: '三点开会吗',
      allowedIntents: [VoiceIntent.append, VoiceIntent.edit],
      resolveAction: true,
      allowQuestion: true,
      ui: VoiceUiContext(revision: 'ui_1', actions: ['reply.replay']),
    );
    final body = {
      ..._responseJson(),
      'action': 'question',
      'text_issues': [
        {'code': 'fragment', 'detail': '没有可识别的文字或数字'},
      ],
      'ui_judgment': {
        'matched': true,
        'domain': 'reply',
        'action': 'reply.replay',
        'domain_score': 0.9,
        'action_score': 0.85,
        'margin': 0.5,
      },
      'question': {
        'text': '明天下午三点开会吗？',
        'changes': [
          {'from': '开会。', 'to': '开会吗？'},
        ],
        'warnings': <String>[],
        'auto_submit': true,
        'model_version': 'llm-1',
        'policy_version': 'voice-policy-v0',
      },
    };
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, body),
      data: questionRequest.toJson(),
    );
    final result = await api.decide(questionRequest);
    expect(result.action, VoiceDecisionAction.question);
    expect(result.question?.text, '明天下午三点开会吗？');
    expect(result.question?.autoSubmit, isTrue);
    expect(result.textIssues.single.code, 'fragment');
    expect(result.uiJudgment?.action, 'reply.replay');

    const noQuestionFlag = VoiceDecisionRequest(
      sessionId: 'session-1',
      utteranceId: 'u2',
      baseRevision: 3,
      draftText: '明天下午三点开会。',
      latestText: '三点开会吗',
      allowedIntents: [VoiceIntent.append, VoiceIntent.edit],
      resolveAction: true,
    );
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, body),
      data: noQuestionFlag.toJson(),
    );
    await expectLater(
      api.decide(noQuestionFlag),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );

    final staleJudgment = {
      ...body,
      'ui_judgment': {
        'matched': true,
        'domain': 'history',
        'action': 'history.select',
        'domain_score': 0.9,
        'action_score': 0.85,
        'margin': 0.5,
      },
    };
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, staleJudgment),
      data: questionRequest.toJson(),
    );
    await expectLater(
      api.decide(questionRequest),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );
  });

  test('Jev 失败降级响应缺省 Jev 字段，可解析 question 并自动提交', () async {
    const request = VoiceDecisionRequest(
      sessionId: 'session-1',
      utteranceId: 'u2',
      baseRevision: 3,
      draftText: '',
      latestText: '明天下午三点开会吗',
      allowedIntents: [VoiceIntent.append, VoiceIntent.edit],
      resolveAction: true,
      allowQuestion: true,
    );
    final body = {
      'session_id': 'session-1',
      'utterance_id': 'u2',
      'base_revision': 3,
      'decision_id': 'vd-fallback-1',
      'decision_source': 'llm_fallback',
      'fallback_reason': 'jev_timeout',
      'requires_clarification': false,
      'model_version': 'llm-1',
      'policy_version': 'voice-fallback-v0',
      'action': 'question',
      'question': {
        'text': '明天下午三点开会吗？',
        'changes': <Map<String, dynamic>>[],
        'warnings': <String>[],
        'auto_submit': true,
        'model_version': 'llm-1',
        'policy_version': 'voice-fallback-v0',
      },
    };
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, body),
      data: request.toJson(),
    );
    final result = await api.decide(request);
    expect(result.decisionSource, VoiceDecisionSource.llmFallback);
    expect(result.fallbackReason, 'jev_timeout');
    expect(result.candidates, isEmpty);
    expect(result.action, VoiceDecisionAction.question);
    expect(result.question?.autoSubmit, isTrue);
    expect(result.question?.text, '明天下午三点开会吗？');
  });

  test('澄清请求携带候选关联字段', () async {
    const request = VoiceDecisionRequest(
      sessionId: 'session-1',
      utteranceId: 'u3',
      baseRevision: 4,
      draftText: '明天下午三点开会。',
      latestText: '对',
      allowedIntents: [VoiceIntent.append, VoiceIntent.send],
      clarification: VoiceClarificationTarget(
        candidateId: 'c1',
        sourceUtteranceId: 'u2',
        baseRevision: 3,
        allowedReplies: [
          VoiceClarificationReply.adopt,
          VoiceClarificationReply.discard,
        ],
      ),
    );
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, {
        ..._responseJson(),
        'utterance_id': 'u3',
        'base_revision': 4,
      }),
      data: request.toJson(),
    );

    final result = await api.decide(request);
    expect(result.utteranceId, 'u3');
    expect(result.baseRevision, 4);
  });

  test('关联字段不一致按 invalidOutput 拒绝（迟到结果不得生效）', () async {
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, _responseJson(sessionId: 'other')),
      data: _request().toJson(),
    );

    await expectLater(
      api.decide(_request()),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );
  });

  test('非法分布按 invalidOutput 拒绝', () async {
    final broken = _responseJson();
    broken['candidates'] = [
      {'intent': 'append', 'score': 0.03},
      {'intent': 'edit', 'score': 0.8},
      {'intent': 'send', 'score': 0.03},
      {'intent': 'rerecord', 'score': 0.03},
      {'intent': 'cancel', 'score': 0.03},
      {'intent': 'undo', 'score': 0.03},
    ];
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(200, broken),
      data: _request().toJson(),
    );

    await expectLater(
      api.decide(_request()),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );
  });

  test('固定错误映射：400/401/403/413/503/504', () async {
    final cases = <int, VoiceErrorCategory>{
      400: VoiceErrorCategory.invalidRequest,
      401: VoiceErrorCategory.notAuthenticated,
      403: VoiceErrorCategory.forbidden,
      413: VoiceErrorCategory.tooLarge,
      503: VoiceErrorCategory.notConfigured,
      504: VoiceErrorCategory.timeout,
    };
    for (final entry in cases.entries) {
      adapter.onPost(
        '/api/voice/decisions',
        (server) => server.reply(entry.key, {'code': 'x'}),
        data: _request().toJson(),
        // 同一路径需要多次注册时，后注册覆盖行为一致，直接断言映射即可。
      );
      await expectLater(
        api.decide(_request()),
        throwsA(
          isA<VoiceApiException>().having(
            (e) => e.category,
            'category',
            entry.value,
          ),
        ),
        reason: 'HTTP ${entry.key}',
      );
    }
  });

  test('429 区分 busy 与 rate_limited（含通用限流形状）', () async {
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(429, {'code': 'busy'}),
      data: _request().toJson(),
    );
    await expectLater(
      api.decide(_request()),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.busy,
        ),
      ),
    );

    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(429, {
        'error': 'rate_limited',
        'message': '请求过于频繁，请稍后重试',
      }),
      data: _request().toJson(),
    );
    await expectLater(
      api.decide(_request()),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.rateLimited,
        ),
      ),
    );
  });

  test('502 区分 upstream 与 invalid_output，且不回显响应正文', () async {
    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(502, {'code': 'invalid_output'}),
      data: _request().toJson(),
    );
    await expectLater(
      api.decide(_request()),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );

    adapter.onPost(
      '/api/voice/decisions',
      (server) => server.reply(502, {
        'code': 'upstream',
        'detail': 'key=SEKRET https://api.typesafe.ai',
      }),
      data: _request().toJson(),
    );
    await expectLater(
      api.decide(_request()),
      throwsA(
        isA<VoiceApiException>()
            .having((e) => e.category, 'category', VoiceErrorCategory.upstream)
            .having((e) => e.message, 'message', isNot(contains('SEKRET'))),
      ),
    );
  });

  test('500/501 等未列出的 5xx 归 upstream，不落到 unknown', () async {
    for (final status in [500, 501, 505]) {
      adapter.onPost(
        '/api/voice/decisions',
        (server) => server.reply(status, {'code': 'internal'}),
        data: _request().toJson(),
      );
      await expectLater(
        api.decide(_request()),
        throwsA(
          isA<VoiceApiException>()
              .having(
                (e) => e.category,
                'category',
                VoiceErrorCategory.upstream,
              )
              .having((e) => e.statusCode, 'statusCode', status),
        ),
        reason: 'HTTP $status',
      );
    }
  });

  test('免手两阶段决策预算覆盖 Jev 5s + LLM fallback 15s 并留有余量', () {
    expect(
      VoiceDecisionApi.actionBudget,
      greaterThan(const Duration(seconds: 20)),
    );
  });

  test('调用方取消映射为 canceled', () async {
    adapter.onPost(
      '/api/voice/decisions',
      (server) =>
          server.reply(200, _responseJson(), delay: const Duration(seconds: 5)),
      data: _request().toJson(),
    );
    final token = CancelToken();
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 20), token.cancel),
    );

    await expectLater(
      api.decide(_request(), cancelToken: token),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.canceled,
        ),
      ),
    );
  });

  test('总预算到点映射为 timeout，并快速返回', () async {
    adapter.onPost(
      '/api/voice/decisions',
      (server) =>
          server.reply(200, _responseJson(), delay: const Duration(seconds: 5)),
      data: _request().toJson(),
    );

    final watch = Stopwatch()..start();
    await expectLater(
      api.decide(_request(), totalBudget: const Duration(milliseconds: 30)),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.timeout,
        ),
      ),
    );
    watch.stop();
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('非正预算直接拒绝，不发起请求', () async {
    await expectLater(
      api.decide(_request(), totalBudget: Duration.zero),
      throwsArgumentError,
    );
  });

  test('改写：路径/正文符合契约，解析 result/changes/warnings', () async {
    adapter.onPost(
      '/api/voice/draft-edits',
      (server) => server.reply(200, _editJson()),
      data: _editRequest().toJson(),
    );
    final result = await editApi.edit(_editRequest());
    expect(result.sessionId, 'session-1');
    expect(result.utteranceId, 'u2');
    expect(result.baseRevision, 3);
    expect(result.resultText, '明天下午四点开会。');
    expect(result.changes.single.from, '三点');
    expect(result.changes.single.to, '四点');
    expect(result.policyVersion, 'voice-edit-policy-v0');
  });

  test('改写：关联字段不一致按 invalidOutput 拒绝', () async {
    adapter.onPost(
      '/api/voice/draft-edits',
      (server) => server.reply(200, _editJson(sessionId: 'other')),
      data: _editRequest().toJson(),
    );
    await expectLater(
      editApi.edit(_editRequest()),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );
  });

  test('改写：空结果/超限结果按 invalidOutput 拒绝', () async {
    for (final text in ['', ' ']) {
      adapter.onPost(
        '/api/voice/draft-edits',
        (server) => server.reply(200, _editJson(resultText: text)),
        data: _editRequest().toJson(),
      );
      await expectLater(
        editApi.edit(_editRequest()),
        throwsA(
          isA<VoiceApiException>().having(
            (e) => e.category,
            'category',
            VoiceErrorCategory.invalidOutput,
          ),
        ),
      );
    }
  });

  test('改写：截断/工具调用/拒答由服务端映射为 invalid_output', () async {
    adapter.onPost(
      '/api/voice/draft-edits',
      (server) => server.reply(502, {'code': 'invalid_output'}),
      data: _editRequest().toJson(),
    );
    await expectLater(
      editApi.edit(_editRequest()),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      ),
    );
  });

  test('改写：上游错误不外显 provider 细节', () async {
    adapter.onPost(
      '/api/voice/draft-edits',
      (server) => server.reply(502, {
        'code': 'upstream',
        'detail': 'key=SEKRET https://api.example.com',
      }),
      data: _editRequest().toJson(),
    );
    await expectLater(
      editApi.edit(_editRequest()),
      throwsA(
        isA<VoiceApiException>()
            .having((e) => e.category, 'category', VoiceErrorCategory.upstream)
            .having((e) => e.message, 'message', isNot(contains('SEKRET'))),
      ),
    );
  });

  test('改写：取消与预算分别映射 canceled/timeout', () async {
    adapter.onPost(
      '/api/voice/draft-edits',
      (server) =>
          server.reply(200, _editJson(), delay: const Duration(seconds: 5)),
      data: _editRequest().toJson(),
    );
    final token = CancelToken();
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 20), token.cancel),
    );
    await expectLater(
      editApi.edit(_editRequest(), cancelToken: token),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.canceled,
        ),
      ),
    );

    adapter.onPost(
      '/api/voice/draft-edits',
      (server) =>
          server.reply(200, _editJson(), delay: const Duration(seconds: 5)),
      data: _editRequest().toJson(),
    );
    await expectLater(
      editApi.edit(
        _editRequest(),
        totalBudget: const Duration(milliseconds: 30),
      ),
      throwsA(
        isA<VoiceApiException>().having(
          (e) => e.category,
          'category',
          VoiceErrorCategory.timeout,
        ),
      ),
    );
  });

  group('取消桥接（平台信号 → Dio 取消令牌）', () {
    test('未取消信号：发出请求，信号取消时网络层 token 被取消', () async {
      RequestOptions? captured;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            captured = options;
            handler.next(options);
          },
        ),
      );
      adapter.onPost(
        '/api/voice/decisions',
        (server) => server.reply(
          200,
          _responseJson(),
          delay: const Duration(seconds: 5),
        ),
        data: _request().toJson(),
      );
      final signal = CancelSignal();
      final future = api.decide(
        _request(),
        cancelToken: cancelTokenFor(signal),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      signal.cancel('用户停止');

      await expectLater(
        future,
        throwsA(
          isA<VoiceApiException>().having(
            (e) => e.category,
            'category',
            VoiceErrorCategory.canceled,
          ),
        ),
      );
      expect(captured?.cancelToken?.isCancelled, isTrue);
    });

    test('已取消信号：直接得到已取消 token；不传信号时保持旧行为', () {
      final signal = CancelSignal()..cancel('切账号');
      final token = cancelTokenFor(signal)!;
      expect(token.isCancelled, isTrue);
      expect(cancelTokenFor(null), isNull);
    });

    test('改写同样桥接取消', () async {
      adapter.onPost(
        '/api/voice/draft-edits',
        (server) =>
            server.reply(200, _editJson(), delay: const Duration(seconds: 5)),
        data: _editRequest().toJson(),
      );
      final signal = CancelSignal();
      final future = editApi.edit(
        _editRequest(),
        cancelToken: cancelTokenFor(signal),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      signal.cancel('离页');

      await expectLater(
        future,
        throwsA(
          isA<VoiceApiException>().having(
            (e) => e.category,
            'category',
            VoiceErrorCategory.canceled,
          ),
        ),
      );
    });
  });
}

VoiceDraftEditRequest _editRequest() => const VoiceDraftEditRequest(
  sessionId: 'session-1',
  utteranceId: 'u2',
  baseRevision: 3,
  originalText: '明天下午三点开会。',
  instruction: '改成四点',
);

Map<String, dynamic> _editJson({
  String sessionId = 'session-1',
  String resultText = '明天下午四点开会。',
}) => {
  'session_id': sessionId,
  'utterance_id': 'u2',
  'base_revision': 3,
  'result_text': resultText,
  'changes': [
    {'from': '三点', 'to': '四点'},
  ],
  'warnings': <String>[],
  'model_version': 'edit-fake-1.0',
  'policy_version': 'voice-edit-policy-v0',
};
