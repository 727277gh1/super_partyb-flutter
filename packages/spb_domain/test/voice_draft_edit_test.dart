import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

VoiceDecisionResponse _decision({
  VoiceIntent top = VoiceIntent.edit,
  bool requiresClarification = false,
}) {
  final scores = <VoiceIntent, double>{
    for (final intent in VoiceIntent.values) intent: 0.0,
  };
  scores[top] = 0.8;
  final others = VoiceIntent.values.where((intent) => intent != top).toList();
  for (final intent in others) {
    scores[intent] = 0.2 / others.length;
  }
  final candidates = [
    for (final intent in VoiceIntent.values)
      VoiceIntentCandidate(intent: intent, score: scores[intent]!),
  ];
  final sorted = scores.values.toList()..sort((a, b) => b.compareTo(a));
  return VoiceDecisionResponse(
    sessionId: 's1',
    utteranceId: 'u1',
    baseRevision: 0,
    decisionId: 'vd-1',
    candidates: candidates,
    margin: sorted[0] - sorted[1],
    concentration: 0.8,
    negatedOrConditional: VoiceEvidence.no,
    compoundOrAmbiguous: VoiceEvidence.no,
    requiresClarification: requiresClarification,
    modelVersion: 'jev-1.0',
    policyVersion: 'voice-policy-v0',
  );
}

VoiceDraftEditResponse _edit({
  required int baseRevision,
  required String result,
  String sessionId = 's1',
  String utteranceId = 'u2',
}) => VoiceDraftEditResponse(
  sessionId: sessionId,
  utteranceId: utteranceId,
  baseRevision: baseRevision,
  resultText: result,
  changes: const [VoiceDraftChange(from: '三点', to: '四点')],
  warnings: const [],
  modelVersion: 'edit-model-1.0',
  policyVersion: 'voice-edit-policy-v0',
);

void main() {
  late ContinuousVoiceSession voice;
  late VoiceDecisionSession decisions;
  late VoiceDraftEditSession session;

  setUp(() {
    voice = ContinuousVoiceSession();
    decisions = VoiceDecisionSession(voice: voice);
    session = VoiceDraftEditSession(voice: voice, decisions: decisions);
  });

  test('base_revision 变化使旧改写失效：草稿不动、修改要求保留', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final request = session.begin(
      sessionId: 's1',
      utteranceId: 'u2',
      instruction: '改成四点',
    )!;
    expect(request.baseRevision, voice.revision);

    // 等待期间用户手动改字 → 版本递增。
    voice.setText('明天下午三点开会，记得带电脑。');

    final outcome = session.apply(
      _edit(baseRevision: request.baseRevision, result: '明天下午四点开会。'),
    );
    expect(outcome, VoiceEditOutcome.stale);
    expect(voice.text, '明天下午三点开会，记得带电脑。');
    expect(session.retryInstruction, '改成四点');
  });

  test('账号/会话/附件变化使未完成改写失效', () {
    session.noteContext(accountId: 'a', sessionId: 's1', attachmentVersion: 1);
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    expect(
      session.begin(sessionId: 's1', utteranceId: 'u2', instruction: '改成四点'),
      isNotNull,
    );

    session.noteContext(accountId: 'b');
    expect(session.hasPending, isFalse);
    expect(session.invalidatedReason, contains('上下文'));

    final outcome = session.apply(
      _edit(baseRevision: voice.revision, result: '明天下午四点开会。'),
    );
    expect(outcome, VoiceEditOutcome.noPending);
    expect(voice.text, '明天下午三点开会。');
  });

  test('改写成功：diff 可撤销，撤销后回到原文', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final request = session.begin(
      sessionId: 's1',
      utteranceId: 'u2',
      instruction: '改成四点',
    )!;

    final outcome = session.apply(
      _edit(baseRevision: request.baseRevision, result: '明天下午四点开会。'),
    );
    expect(outcome, VoiceEditOutcome.applied);
    expect(voice.text, '明天下午四点开会。');
    expect(session.lastChanges.single.from, '三点');
    expect(session.lastChanges.single.to, '四点');
    expect(voice.lastOperation!.before, '明天下午三点开会。');

    expect(session.undoLastEdit(), isTrue);
    expect(voice.text, '明天下午三点开会。');
    expect(session.lastChanges, isEmpty);
  });

  test('客户端校验模型自报 diff，不一致时按前后文本现算', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final request = session.begin(
      sessionId: 's1',
      utteranceId: 'u2',
      instruction: '改成四点',
    )!;
    final outcome = session.apply(
      VoiceDraftEditResponse(
        sessionId: 's1',
        utteranceId: 'u2',
        baseRevision: request.baseRevision,
        resultText: '明天下午四点开会。',
        changes: const [VoiceDraftChange(from: '不存在', to: '四点')],
        warnings: const [],
        modelVersion: 'edit-test',
        policyVersion: 'voice-edit-policy-v0',
      ),
    );
    expect(outcome, VoiceEditOutcome.applied);
    expect(voice.text, '明天下午四点开会。');
    expect(session.lastChanges.single.from, '三');
    expect(session.lastChanges.single.to, '四');
  });

  test('改写结果与原文相同视为未改动：不产生可撤销项', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final request = session.begin(
      sessionId: 's1',
      utteranceId: 'u2',
      instruction: '改成四点',
    )!;
    final outcome = session.apply(
      VoiceDraftEditResponse(
        sessionId: 's1',
        utteranceId: 'u2',
        baseRevision: request.baseRevision,
        resultText: '明天下午三点开会。',
        changes: const [],
        warnings: const [],
        modelVersion: 'edit-test',
        policyVersion: 'voice-edit-policy-v0',
      ),
    );
    expect(outcome, VoiceEditOutcome.applied);
    expect(session.lastChanges, isEmpty);
    expect(session.undoLastEdit(), isFalse);
    expect(voice.text, '明天下午三点开会。');
  });

  test('改写失败：草稿保留，指令可重试且按新版本重新快照', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    session.begin(sessionId: 's1', utteranceId: 'u2', instruction: '改成四点');

    session.fail('timeout');
    expect(voice.text, '明天下午三点开会。');
    expect(session.hasPending, isFalse);
    expect(session.retryInstruction, '改成四点');

    // 用户补了字，再重试：必须用新版本，而不是旧快照。
    voice.setText('明天下午三点开会。');
    final retried = session.retry(sessionId: 's1')!;
    expect(retried.baseRevision, voice.revision);
    expect(retried.instruction, '改成四点');
    expect(retried.originalText, '明天下午三点开会。');
  });

  test('失败保留的改写要求可被显式放弃，草稿与撤销历史不动', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    session.begin(sessionId: 's1', utteranceId: 'u2', instruction: '改成四点');
    session.fail('timeout');
    expect(session.retryInstruction, '改成四点');

    expect(session.discardFailed(), isTrue);
    expect(session.retryInstruction, isNull);
    expect(voice.text, '明天下午三点开会。');
    expect(session.discardFailed(), isFalse);
  });

  test('重录优先替换关联候选，成功前保留原文', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final candidateId = decisions.recordDecision(
      _decision(top: VoiceIntent.edit, requiresClarification: true),
      draftText: voice.text,
      latestText: '下午三点',
    );

    final plan = session.planRerecord(candidateId: candidateId);
    expect(plan.requiresClarification, isFalse);
    expect(plan.scope, VoiceRerecordScope.candidate);
    expect(plan.before, '明天下午三点开会。');
    expect(voice.text, '明天下午三点开会。', reason: '计划阶段不得改草稿');

    expect(session.applyRerecord(plan, '下午四点'), isTrue);
    expect(voice.text, '明天下午四点开会。');
    expect(voice.lastOperation!.before, '明天下午三点开会。');
    expect(decisions.pendingCount, 0);
  });

  test('重录目标被手动编辑后不被旧快照覆盖', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final candidateId = decisions.recordDecision(
      _decision(top: VoiceIntent.edit, requiresClarification: true),
      draftText: voice.text,
      latestText: '下午三点',
    );
    final plan = session.planRerecord(candidateId: candidateId);

    voice.setText('明天下午三点开会，记得带电脑。');
    expect(session.applyRerecord(plan, '下午四点'), isFalse);
    expect(voice.text, '明天下午三点开会，记得带电脑。');
  });

  test('多个未解决候选且未指明目标：先澄清，不改草稿', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    decisions.recordDecision(
      _decision(top: VoiceIntent.edit, requiresClarification: true),
      draftText: voice.text,
      latestText: '下午三点',
    );
    decisions.recordDecision(
      _decision(top: VoiceIntent.append, requiresClarification: true),
      draftText: voice.text,
      latestText: '记得带电脑',
    );

    final plan = session.planRerecord();
    expect(plan.scope, VoiceRerecordScope.ambiguous);
    expect(plan.requiresClarification, isTrue);
    expect(session.applyRerecord(plan, '下午四点'), isFalse);
    expect(voice.text, '明天下午三点开会。');
  });

  test('无候选时只替换历史顶端的语音追加', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');

    final plan = session.planRerecord();
    expect(plan.scope, VoiceRerecordScope.lastAppend);
    expect(plan.requiresClarification, isFalse);
    expect(plan.replacementTarget, '明天下午三点开会。');

    expect(session.applyRerecord(plan, '明天下午四点开会。'), isTrue);
    expect(voice.text, '明天下午四点开会。');
  });

  test('重录失败不删除原稿：空文本与过期快照都拒绝', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final plan = session.planRerecord();
    expect(plan.requiresClarification, isFalse);

    expect(session.applyRerecord(plan, '   '), isFalse, reason: '空文本不得删掉原句');
    expect(voice.text, '明天下午三点开会。');

    voice.setText('明天下午三点开会，记得带电脑。');
    expect(session.applyRerecord(plan, '下午四点'), isFalse, reason: '过期快照不得覆盖');
    expect(voice.text, '明天下午三点开会，记得带电脑。');
  });

  test('撤销只作用于最近一次改写，重复撤销返回 false', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点开会。');
    final first = session.begin(
      sessionId: 's1',
      utteranceId: 'u2',
      instruction: '改成四点',
    )!;
    expect(
      session.apply(
        _edit(baseRevision: first.baseRevision, result: '明天下午四点开会。'),
      ),
      VoiceEditOutcome.applied,
    );

    final second = session.begin(
      sessionId: 's1',
      utteranceId: 'u3',
      instruction: '再加一句',
    )!;
    expect(
      session.apply(
        _edit(
          baseRevision: second.baseRevision,
          result: '明天下午四点开会。记得带电脑。',
          utteranceId: 'u3',
        ),
      ),
      VoiceEditOutcome.applied,
    );

    expect(session.undoLastEdit(), isTrue);
    expect(voice.text, '明天下午四点开会。');
    expect(session.undoLastEdit(), isFalse, reason: '一次改写只能撤销一次');
    expect(voice.text, '明天下午四点开会。');
  });
}
