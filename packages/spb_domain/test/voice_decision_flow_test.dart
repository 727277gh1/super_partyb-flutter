import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

VoiceDecisionResponse _response(
  VoiceDecisionRequest request, {
  VoiceIntent intent = VoiceIntent.append,
  VoiceDecisionAction? action,
  VoiceDraftEditResponse? edit,
  VoiceUiActionPayload? uiAction,
  VoiceUiClarificationPayload? uiClarification,
  VoiceQuestionResolution? question,
  bool ambiguous = false,
}) => VoiceDecisionResponse(
  sessionId: request.sessionId,
  utteranceId: request.utteranceId,
  baseRevision: request.baseRevision,
  decisionId: 'decision',
  candidates: [
    for (final item in VoiceIntent.values)
      VoiceIntentCandidate(intent: item, score: item == intent ? 1 : 0),
  ],
  action: action,
  edit: edit,
  uiAction: uiAction,
  uiClarification: uiClarification,
  question: question,
  margin: 1,
  concentration: 1,
  negatedOrConditional: VoiceEvidence.no,
  compoundOrAmbiguous: ambiguous ? VoiceEvidence.yes : VoiceEvidence.no,
  requiresClarification: false,
  modelVersion: 'model',
  policyVersion: 'policy',
);

void main() {
  late ContinuousVoiceSession voice;
  late VoiceDraftEditSession edits;
  late VoiceDecisionFlow flow;
  late List<VoiceDecisionResult> results;
  late List<VoiceReentryReason> cues;
  late int finished;

  setUp(() {
    voice = ContinuousVoiceSession()..start();
    results = [];
    cues = [];
    finished = 0;
    edits = VoiceDraftEditSession(
      voice: voice,
      decisions: VoiceDecisionSession(voice: voice),
    );
    flow = VoiceDecisionFlow(edits, onReentry: cues.add);
  });

  Future<void> decide(
    String text, {
    bool handsFree = false,
    VoiceUiContext? ui,
    bool Function()? isCurrent,
    Future<VoiceDecisionResponse> Function(VoiceDecisionRequest, CancelSignal)?
    request,
    Future<void> Function(VoiceDecisionResult)? consume,
  }) {
    expect(
      voice.stageTranscript(voice.beginUtterance()!, text),
      VoiceStageOutcome.staged,
    );
    return flow.run(
      sessionId: 'session',
      handsFree: handsFree,
      ui: ui,
      canEdit: () => true,
      isCurrent: isCurrent ?? () => true,
      decide: request ?? (req, _) async => _response(req),
      consume: consume ?? (result) async => results.add(result),
      onFinished: () => finished++,
    );
  }

  for (final fails in [false, true]) {
    test('取消后旧请求的${fails ? '失败' : '成功'}和收尾不影响新暂存句', () async {
      final old = Completer<void>();
      final latest = Completer<void>();
      late CancelSignal oldSignal;
      final first = decide(
        '旧句',
        request: (req, signal) async {
          oldSignal = signal;
          await old.future;
          if (fails) throw const VoiceApiException(VoiceErrorCategory.timeout);
          return _response(req);
        },
      );
      flow.cancel('手改');
      expect(oldSignal.isCancelled, isTrue);
      voice.releaseStaged();
      final next = decide(
        '新句',
        request: (req, _) async {
          await latest.future;
          return _response(req);
        },
      );
      old.complete();
      await first;
      expect(flow.busy, isTrue);
      expect(voice.staged?.text, '新句');
      expect(results, isEmpty);
      expect(cues, isEmpty);
      expect(finished, 0);
      latest.complete();
      await next;
      expect(voice.text, '新句');
      expect(finished, 1);
      expect(flow.busy, isFalse);
    });
  }

  test('页面资格检查同步撤销时也不落稿', () async {
    await decide(
      '旧句',
      isCurrent: () {
        flow.cancel('账号切换');
        return true;
      },
    );
    expect(voice.text, isEmpty);
    expect(results, isEmpty);
    expect(finished, 0);
  });

  test('歧义进入重说，重说成功只提交新句并解除门控', () async {
    await decide(
      '待确认',
      request: (req, _) async => _response(req, ambiguous: true),
    );
    expect(cues, [VoiceReentryReason.clarification]);
    expect(voice.text, isEmpty);
    expect(flow.hasUnresolved, isTrue);
    await decide('完整新句');
    expect(voice.text, '完整新句');
    expect(flow.hasUnresolved, isFalse);
  });

  test('普通听写拒绝意外的两阶段动作', () async {
    await decide(
      '一句',
      request: (req, _) async =>
          _response(req, action: VoiceDecisionAction.append),
    );
    expect(
      (results.single as VoiceDecisionFailed).category,
      VoiceErrorCategory.invalidOutput,
    );
    expect(cues, [VoiceReentryReason.serviceFailure]);
    expect(voice.text, isEmpty);
  });

  test('免手页的非整句发送动作只能提示用户确认', () async {
    await decide(
      '这个要发送吗',
      handsFree: true,
      request: (req, _) async {
        expect(req.resolveAction, isTrue);
        expect(req.allowedIntents, isNot(contains(VoiceIntent.unknown)));
        return _response(req, action: VoiceDecisionAction.send);
      },
    );
    expect(
      (results.single as VoiceDecisionApplied).effect,
      VoiceDecisionEffect.promptSend,
    );
    expect(voice.staged, isNull);
    expect(voice.text, isEmpty);
  });

  test('发送保留暂存句供独立授权，消费结束才释放 busy', () async {
    await decide(
      '确认发送',
      request: (req, _) async => _response(req, intent: VoiceIntent.send),
      consume: (result) async {
        expect((result as VoiceSendRequested).utterance, same(voice.staged));
        await Future<void>.value();
        expect(flow.busy, isTrue);
        expect(voice.text, isEmpty);
      },
    );
    expect(flow.busy, isFalse);
  });

  test('跳过失败改写留下的重输时一并放弃重试要求', () async {
    await decide('原稿');
    edits.begin(
      sessionId: 'session',
      utteranceId: 'u-fail',
      instruction: '改成四点',
    );
    edits.fail('timeout');
    flow.beginReentry(
      utteranceId: 'u-fail',
      baseRevision: voice.revision,
      originalText: '改成四点',
      reason: VoiceReentryReason.serviceFailure,
      failure: 'timeout',
    );
    expect(flow.hasUnresolved, isTrue);
    expect(edits.retryInstruction, '改成四点');

    flow.skip();
    expect(flow.hasUnresolved, isFalse);
    expect(edits.retryInstruction, isNull, reason: '跳过不能留下仍挡住发送的改写要求');
    expect(voice.text, '原稿');
  });

  test('重说成功解除重输时一并放弃失败改写要求', () async {
    await decide('原稿');
    edits.begin(
      sessionId: 'session',
      utteranceId: 'u-fail',
      instruction: '改成四点',
    );
    edits.fail('timeout');
    flow.beginReentry(
      utteranceId: 'u-fail',
      baseRevision: voice.revision,
      originalText: '改成四点',
      reason: VoiceReentryReason.serviceFailure,
      failure: 'timeout',
    );
    expect(edits.retryInstruction, '改成四点');

    await decide('补充');
    expect(voice.text, '原稿\n补充');
    expect(flow.hasUnresolved, isFalse);
    expect(edits.retryInstruction, isNull);
  });

  test('两阶段决策内联改写结果直接整段替换，不再请求 draft-edits', () async {
    await decide('明天下午三点开会。');
    await decide(
      '改成四点',
      handsFree: true,
      request: (req, _) async => _response(
        req,
        intent: VoiceIntent.edit,
        action: VoiceDecisionAction.edit,
        edit: VoiceDraftEditResponse(
          sessionId: req.sessionId,
          utteranceId: req.utteranceId,
          baseRevision: req.baseRevision,
          resultText: '明天下午四点开会。',
          changes: const [],
          warnings: const [],
          modelVersion: 'edit-model',
          policyVersion: 'edit-policy',
        ),
      ),
    );
    expect(voice.text, '明天下午四点开会。');
    expect(voice.staged, isNull);
    expect(flow.hasUnresolved, isFalse);
    expect(
      (results.last as VoiceDecisionApplied).effect,
      VoiceDecisionEffect.edited,
    );
    expect(edits.lastChanges.single.from, '三');
    expect(edits.lastChanges.single.to, '四');
  });

  test('已有在途改写时内联改写不落稿，草稿不变', () async {
    await decide('原稿');
    edits.begin(
      sessionId: 'session',
      utteranceId: 'u-other',
      instruction: '改成五点',
    );
    await decide(
      '改成四点',
      handsFree: true,
      request: (req, _) async => _response(
        req,
        intent: VoiceIntent.edit,
        action: VoiceDecisionAction.edit,
        edit: VoiceDraftEditResponse(
          sessionId: req.sessionId,
          utteranceId: req.utteranceId,
          baseRevision: req.baseRevision,
          resultText: '四点原稿',
          changes: const [],
          warnings: const [],
          modelVersion: 'edit-model',
          policyVersion: 'edit-policy',
        ),
      ),
    );
    expect(voice.text, '原稿');
    expect(voice.staged, isNull);
    expect(
      (results.last as VoiceDecisionApplied).effect,
      VoiceDecisionEffect.stale,
    );
  });

  test('重复追加与上一句相同的内容不累加草稿', () async {
    await decide('同一句');
    await decide('同一句');
    expect(voice.text, '同一句');
    expect(
      (results.last as VoiceDecisionApplied).effect,
      VoiceDecisionEffect.duplicate,
    );
  });

  test('跳过重录清除替换目标，下一句不能覆盖原稿', () async {
    await decide('原稿');
    await decide(
      '重录',
      request: (req, _) async => _response(req, intent: VoiceIntent.rerecord),
    );
    expect(flow.hasRerecordTarget, isTrue);
    flow.skip();
    expect(flow.replaceIfPending('补充'), isNull);
    expect(flow.hasUnresolved, isFalse);
    await decide('补充');
    expect(voice.text, '原稿\n补充');
  });

  const uiSnapshot = VoiceUiContext(
    revision: 'ui_1',
    actions: ['attachment.remove', 'reply.replay'],
    entities: {
      'attachment': [
        VoiceUiEntity(
          id: 'attachment:1',
          ordinal: 2,
          label: '报价.xlsx',
          enabled: true,
        ),
      ],
    },
  );

  test('免手页两阶段决策返回页面动作时保留暂存句语义并交给页面复核', () async {
    await decide('原稿');
    await decide(
      '删掉报价附件',
      handsFree: true,
      ui: uiSnapshot,
      request: (req, _) async {
        expect(req.ui?.actions, contains('attachment.remove'));
        expect(req.toJson()['ui'], isA<Map<String, dynamic>>());
        return _response(
          req,
          action: VoiceDecisionAction.uiAction,
          uiAction: const VoiceUiActionPayload(
            action: 'attachment.remove',
            targetId: 'attachment:1',
            targetType: 'attachment',
          ),
        );
      },
    );
    expect(voice.staged, isNull);
    expect(voice.text, '原稿', reason: '页面动作不能改动草稿');
    final result = results.last;
    expect(result, isA<VoiceUiActionRequested>());
    expect((result as VoiceUiActionRequested).payload.targetId, 'attachment:1');
    expect(flow.hasUnresolved, isFalse);
  });

  test('页面动作缺少请求快照、动作不可用或目标不在快照都按非法输出拒绝', () async {
    await decide('原稿');
    for (final testCase in [
      (
        ui: null,
        action: 'attachment.remove',
        targetId: 'attachment:1',
        targetType: 'attachment',
      ),
      (
        ui: uiSnapshot,
        action: 'history.select',
        targetId: 'attachment:1',
        targetType: 'attachment',
      ),
      (
        ui: uiSnapshot,
        action: 'attachment.remove',
        targetId: 'attachment:99',
        targetType: 'attachment',
      ),
      (
        ui: uiSnapshot,
        action: 'reply.replay',
        targetId: 'attachment:1',
        targetType: 'attachment',
      ),
    ]) {
      await decide(
        '执行页面动作',
        handsFree: true,
        ui: testCase.ui,
        request: (req, _) async => _response(
          req,
          action: VoiceDecisionAction.uiAction,
          uiAction: VoiceUiActionPayload(
            action: testCase.action,
            targetId: testCase.targetId,
            targetType: testCase.targetType,
          ),
        ),
      );
      expect(
        (results.last as VoiceDecisionFailed).category,
        VoiceErrorCategory.invalidOutput,
        reason: '${testCase.action}/${testCase.targetId}',
      );
      expect(flow.hasUnresolved, isTrue);
      flow.skip();
    }
    expect(voice.text, '原稿');
  });
  const uiClarificationSnapshot = VoiceUiContext(
    revision: 'ui_2',
    actions: ['attachment.remove', 'reply.replay'],
    entities: {
      'attachment': [
        VoiceUiEntity(
          id: 'attachment:1',
          ordinal: 1,
          label: '报价.xlsx',
          enabled: true,
        ),
        VoiceUiEntity(
          id: 'attachment:2',
          ordinal: 2,
          label: '报价备份.xlsx',
          enabled: true,
        ),
        VoiceUiEntity(
          id: 'attachment:3',
          ordinal: 3,
          label: '旧文件.pdf',
          enabled: false,
        ),
      ],
    },
  );

  test('免手页页面动作多候选澄清交给页面按新鲜快照待选', () async {
    await decide('原稿');
    await decide(
      '删掉那个报价附件',
      handsFree: true,
      ui: uiClarificationSnapshot,
      request: (req, _) async => _response(
        req,
        action: VoiceDecisionAction.clarify,
        uiClarification: const VoiceUiClarificationPayload(
          action: 'attachment.remove',
          targetType: 'attachment',
          candidateIds: ['attachment:1', 'attachment:2'],
        ),
      ),
    );
    expect(voice.staged, isNull);
    expect(voice.text, '原稿');
    final result = results.last;
    expect(result, isA<VoiceUiClarificationRequested>());
    expect((result as VoiceUiClarificationRequested).payload.candidateIds, [
      'attachment:1',
      'attachment:2',
    ]);
    expect(flow.hasUnresolved, isFalse);
  });

  test('页面动作多候选澄清越界/无快照/非目标动作按非法输出拒绝', () async {
    await decide('原稿');
    final cases = [
      (
        ui: null,
        payload: const VoiceUiClarificationPayload(
          action: 'attachment.remove',
          targetType: 'attachment',
          candidateIds: ['attachment:1', 'attachment:2'],
        ),
      ),
      (
        ui: uiClarificationSnapshot,
        payload: const VoiceUiClarificationPayload(
          action: 'history.select',
          targetType: 'attachment',
          candidateIds: ['attachment:1', 'attachment:2'],
        ),
      ),
      (
        ui: uiClarificationSnapshot,
        payload: const VoiceUiClarificationPayload(
          action: 'reply.replay',
          targetType: 'attachment',
          candidateIds: ['attachment:1', 'attachment:2'],
        ),
      ),
      (
        ui: uiClarificationSnapshot,
        payload: const VoiceUiClarificationPayload(
          action: 'attachment.remove',
          targetType: 'audio',
          candidateIds: ['attachment:1', 'attachment:2'],
        ),
      ),
      (
        ui: uiClarificationSnapshot,
        payload: const VoiceUiClarificationPayload(
          action: 'attachment.remove',
          targetType: 'attachment',
          candidateIds: ['attachment:1', 'attachment:3'],
        ),
      ),
      (
        ui: uiClarificationSnapshot,
        payload: const VoiceUiClarificationPayload(
          action: 'attachment.remove',
          targetType: 'attachment',
          candidateIds: ['attachment:1', 'attachment:99'],
        ),
      ),
    ];
    for (final testCase in cases) {
      await decide(
        '删掉那个附件',
        handsFree: true,
        ui: testCase.ui,
        request: (req, _) async => _response(
          req,
          action: VoiceDecisionAction.clarify,
          uiClarification: testCase.payload,
        ),
      );
      expect(
        (results.last as VoiceDecisionFailed).category,
        VoiceErrorCategory.invalidOutput,
        reason: '${testCase.payload.action}/${testCase.payload.targetType}',
      );
      expect(flow.hasUnresolved, isTrue);
      flow.skip();
    }
    expect(voice.text, '原稿');
  });

  test('免手页 question 替换草稿并保留变更与撤销，请求开启 allow_question', () async {
    voice.setText('明天下午三点开会');
    VoiceDecisionRequest? seen;
    final question = VoiceQuestionResolution(
      text: '明天下午三点开会吗？',
      changes: const [VoiceDraftChange(from: '开会', to: '开会吗？')],
      warnings: const ['已补全问号'],
      autoSubmit: true,
      modelVersion: 'llm',
      policyVersion: 'policy',
    );
    await decide(
      '三点开会吗',
      handsFree: true,
      request: (req, _) async {
        seen = req;
        return _response(
          req,
          action: VoiceDecisionAction.question,
          question: question,
        );
      },
    );
    expect(seen?.resolveAction, isTrue);
    expect(seen?.allowQuestion, isTrue);
    expect(voice.staged, isNull);
    expect(voice.text, '明天下午三点开会吗？');
    expect(voice.revision, greaterThan(1));
    expect(results.single, isA<VoiceQuestionRequested>());
    final requested = results.single as VoiceQuestionRequested;
    expect(requested.question.autoSubmit, isTrue);
    expect(edits.lastChanges.single.to, '开会吗？');
    expect(edits.lastWarnings, ['已补全问号']);
    expect(flow.hasUnresolved, isFalse);
    expect(edits.undoLastEdit(), isTrue);
    expect(voice.text, '明天下午三点开会');
  });

  test('llm_fallback question 响应缺省 Jev 证据仍可直接提交', () async {
    voice.setText('明天下午三点开会');
    VoiceDecisionRequest? seen;
    await decide(
      '三点开会吗',
      handsFree: true,
      request: (req, _) async {
        seen = req;
        return VoiceDecisionResponse(
          sessionId: req.sessionId,
          utteranceId: req.utteranceId,
          baseRevision: req.baseRevision,
          decisionId: 'decision-fallback',
          decisionSource: VoiceDecisionSource.llmFallback,
          fallbackReason: 'jev_timeout',
          candidates: const [],
          action: VoiceDecisionAction.question,
          margin: 0,
          concentration: 0,
          negatedOrConditional: VoiceEvidence.unknown,
          compoundOrAmbiguous: VoiceEvidence.unknown,
          requiresClarification: false,
          modelVersion: 'llm',
          policyVersion: 'voice-fallback-v0',
          question: VoiceQuestionResolution(
            text: '明天下午三点开会吗？',
            changes: [],
            warnings: [],
            autoSubmit: true,
            modelVersion: 'llm',
            policyVersion: 'voice-fallback-v0',
          ),
        );
      },
    );
    expect(seen?.resolveAction, isTrue);
    expect(seen?.allowQuestion, isTrue);
    expect(voice.staged, isNull);
    expect(voice.text, '明天下午三点开会吗？');
    expect(results.single, isA<VoiceQuestionRequested>());
    final requested = results.single as VoiceQuestionRequested;
    expect(requested.question.autoSubmit, isTrue);
    expect(flow.hasUnresolved, isFalse);
  });

  test('普通听写拒绝 question 动作，已有在途改写时不改草稿', () async {
    await decide(
      '三点开会吗',
      request: (req, _) async => _response(
        req,
        action: VoiceDecisionAction.question,
        question: VoiceQuestionResolution(
          text: '明天下午三点开会吗？',
          changes: const [],
          warnings: const [],
          autoSubmit: false,
          modelVersion: 'llm',
          policyVersion: 'policy',
        ),
      ),
    );
    expect(
      (results.single as VoiceDecisionFailed).category,
      VoiceErrorCategory.invalidOutput,
    );
    expect(voice.text, isEmpty);
    flow.skip();

    voice.setText('原稿');
    expect(
      edits.begin(sessionId: 'session', utteranceId: 'u0', instruction: '改一下'),
      isNotNull,
    );
    results.clear();
    await decide(
      '原稿有问题吗',
      handsFree: true,
      request: (req, _) async => _response(
        req,
        action: VoiceDecisionAction.question,
        question: VoiceQuestionResolution(
          text: '原稿有问题吗？',
          changes: const [],
          warnings: const [],
          autoSubmit: false,
          modelVersion: 'llm',
          policyVersion: 'policy',
        ),
      ),
    );
    expect(voice.text, '原稿');
    expect(results.single, isA<VoiceDecisionApplied>());
    expect(
      (results.single as VoiceDecisionApplied).effect,
      VoiceDecisionEffect.stale,
    );
  });
}
