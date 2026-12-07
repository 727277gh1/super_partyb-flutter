import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

VoiceDecisionResponse _response({
  required VoiceIntent top,
  required bool requiresClarification,
}) {
  final scores = <VoiceIntent, double>{
    for (final intent in VoiceIntent.values) intent: 0.0,
  };
  scores[top] = 0.8;
  final others = VoiceIntent.values.where((intent) => intent != top).toList();
  final rest = (1 - 0.8) / others.length;
  for (final intent in others) {
    scores[intent] = rest;
  }
  final candidates = [
    for (final intent in VoiceIntent.values)
      VoiceIntentCandidate(intent: intent, score: scores[intent]!),
  ];
  final sorted = scores.values.toList()..sort((a, b) => b.compareTo(a));
  return VoiceDecisionResponse(
    sessionId: 'session-1',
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

void main() {
  late ContinuousVoiceSession voice;
  late VoiceDecisionSession session;

  setUp(() {
    voice = ContinuousVoiceSession();
    session = VoiceDecisionSession(voice: voice);
  });

  test('未知意图保留候选并要求澄清，先回答再继续采集', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '嗯嗯那个');
    final id = session.recordDecision(
      _response(top: VoiceIntent.unknown, requiresClarification: false),
      draftText: '',
      latestText: '嗯嗯那个',
    );
    final candidate = session.pending.single;
    expect(candidate.candidateId, id);
    expect(candidate.topIntent, VoiceIntent.unknown);
    expect(candidate.requiresClarification, isTrue, reason: 'unknown 必须强制澄清');
    expect(candidate.latestText, '嗯嗯那个');
    expect(session.sendAllowed, isFalse);
    expect(session.sendBlockReason, contains('未解决'));
    expect(voice.phase, ContinuousVoicePhase.paused);
  });

  test('超时保留本句为 unknown 候选，不吞错误、不丢草稿', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '改成四点');
    final draftBefore = voice.text;
    expect(voice.text, '改成四点');

    session.recordFailure(
      failure: 'timeout',
      sessionId: 'session-1',
      utteranceId: token.utteranceId,
      baseRevision: voice.revision,
      draftText: draftBefore,
      latestText: '改成四点',
    );

    final candidate = session.pending.single;
    expect(candidate.failure, 'timeout');
    expect(candidate.isUnknown, isTrue);
    expect(candidate.latestText, '改成四点');
    expect(voice.text, '改成四点', reason: '失败不改写草稿');
    expect(voice.phase, ContinuousVoicePhase.paused);
    expect(session.sendAllowed, isFalse);
  });

  test('「改成四点」判定失败后再说「发送」不能提交旧稿', () {
    voice.start();
    final first = voice.beginUtterance()!;
    voice.applyTranscript(first, '改成四点');
    session.recordFailure(
      failure: 'timeout',
      sessionId: 'session-1',
      utteranceId: first.utteranceId,
      baseRevision: voice.revision,
      draftText: voice.text,
      latestText: '改成四点',
    );
    expect(session.sendAllowed, isFalse);

    final second = voice.beginUtterance();
    expect(second, isNull, reason: '有未解决候选时不允许开始下一句');
    session.recordFailure(
      failure: 'unknown',
      sessionId: 'session-1',
      utteranceId: 'u2',
      baseRevision: voice.revision,
      draftText: voice.text,
      latestText: '发送',
    );

    expect(session.sendAllowed, isFalse);
    expect(
      session.pending.map((c) => c.latestText),
      containsAll(<String>['改成四点', '发送']),
    );
    expect(voice.text, '改成四点', reason: '旧稿仍在，但绝不能凭旧版本发送');
  });

  test('候选上限有界：到顶暂停采集且保留最新一句', () {
    voice.start();
    for (var i = 1; i <= 4; i++) {
      session.recordFailure(
        failure: 'timeout',
        sessionId: 'session-1',
        utteranceId: 'u$i',
        baseRevision: voice.revision,
        draftText: '',
        latestText: '第$i句',
      );
    }
    expect(session.pendingCount, 3);
    expect(session.pending.map((c) => c.latestText), isNot(contains('第1句')));
    expect(session.pending.map((c) => c.latestText), contains('第4句'));
    expect(session.pendingCount, lessThanOrEqualTo(3));
    expect(voice.phase, ContinuousVoicePhase.paused);
    expect(voice.message, contains('上限'));
    expect(session.sendAllowed, isFalse);
  });

  test('澄清答复绑定候选 ID：只解决指定候选', () {
    voice.start();
    final first = session.recordDecision(
      _response(top: VoiceIntent.send, requiresClarification: true),
      draftText: '明天下午三点开会。',
      latestText: '发送',
    );
    final second = session.recordDecision(
      _response(top: VoiceIntent.edit, requiresClarification: true),
      draftText: '明天下午三点开会。',
      latestText: '改成四点',
    );
    expect(session.pendingCount, 2);

    expect(
      session.resolveCandidate(second, VoiceClarificationReply.rerecord),
      isTrue,
    );
    expect(session.pending.map((c) => c.candidateId), [first]);
    expect(
      session.resolveCandidate('vc999', VoiceClarificationReply.adopt),
      isFalse,
    );
  });

  test('采纳只解决候选；全部解决后才恢复发送资格与采集', () {
    voice.start();
    final token = voice.beginUtterance()!;
    voice.applyTranscript(token, '明天下午三点');
    final id = session.recordDecision(
      _response(top: VoiceIntent.append, requiresClarification: false),
      draftText: '',
      latestText: '明天下午三点',
    );
    expect(session.sendAllowed, isFalse);
    expect(voice.phase, ContinuousVoicePhase.paused);

    expect(session.resolveCandidate(id, VoiceClarificationReply.adopt), isTrue);
    expect(session.lastAction, '$id:adopt');
    expect(session.sendAllowed, isTrue);
    expect(voice.phase, ContinuousVoicePhase.listening, reason: '候选清空后恢复采集');
  });

  test('处理中不允许发送；停止会话清空候选但保留草稿', () {
    voice.start();
    voice.beginUtterance();
    expect(session.sendAllowed, isFalse);
    expect(session.sendBlockReason, contains('正在处理'));
    session.clear();
    expect(session.pendingCount, 0);
    expect(voice.text, '');
  });
}
