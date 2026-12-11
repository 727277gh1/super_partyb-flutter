import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeEnqueueApi extends ChatApi {
  _FakeEnqueueApi() : super(Dio());

  final calls =
      <({String input, List<String> attachments, String? requestId})>[];
  int failuresLeft = 1;

  @override
  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) async {
    calls.add((
      input: input,
      attachments: attachments,
      requestId: clientRequestId,
    ));
    if (failuresLeft > 0) {
      failuresLeft--;
      throw const NetworkError('连接中断');
    }
  }
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.asrText);

  String asrText;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.path;
    Map<String, dynamic>? data;
    if (path.contains('/api/speech/transcriptions')) {
      data = {'text': asrText};
    } else if (path.contains('/api/voice/decisions')) {
      data = _decisionJson(options.data as Map<String, dynamic>);
    } else if (path.contains('/api/voice/draft-edits')) {
      final body = options.data as Map<String, dynamic>;
      data = {
        'session_id': body['session_id'],
        'utterance_id': body['utterance_id'],
        'base_revision': body['base_revision'],
        'result_text': '明天下午四点开会。',
        'changes': [
          {'from': '三点', 'to': '四点'},
        ],
        'warnings': <String>[],
        'model_version': 'edit-fake',
        'policy_version': 'voice-edit-policy-v0',
      };
    }
    return ResponseBody.fromString(
      jsonEncode(data ?? <String, dynamic>{}),
      data == null ? 404 : 200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _decisionJson(Map<String, dynamic> request) {
  final session = request['session_id'] as String;
  final utterance = request['utterance_id'] as String;
  final revision = (request['base_revision'] as num).toInt();
  final scores = <VoiceIntent, double>{
    for (final intent in VoiceIntent.values) intent: 0.0,
  };
  scores[VoiceIntent.edit] = 0.8;
  final others = VoiceIntent.values.where((i) => i != VoiceIntent.edit);
  for (final i in others) {
    scores[i] = 0.2 / others.length;
  }
  final candidates = [
    for (final intent in VoiceIntent.values)
      VoiceIntentCandidate(intent: intent, score: scores[intent]!),
  ];
  final sorted = scores.values.toList()..sort((a, b) => b.compareTo(a));
  return {
    'session_id': session,
    'utterance_id': utterance,
    'base_revision': revision,
    'decision_id': 'vd-journey',
    'candidates': [
      for (final c in candidates) {'intent': c.intent.name, 'score': c.score},
    ],
    'margin': sorted[0] - sorted[1],
    'concentration': 0.8,
    'negated_or_conditional': VoiceEvidence.no.name,
    'compound_or_ambiguous': VoiceEvidence.no.name,
    'requires_clarification': false,
    'model_version': 'jev-fake',
    'policy_version': 'voice-policy-v0',
  };
}

void main() {
  test('假 ASR→Jev→改写→diff→新授权→enqueue，失败后同键恢复', () async {
    var asrText = '明天下午三点开会。';
    final speechDio = createDio(baseUrl: 'https://api.test/pba');
    final speechAdapter = DioAdapter(dio: speechDio);
    speechAdapter.onPost(
      '/api/speech/transcriptions',
      (server) => server.reply(200, {'text': asrText}),
      data: Matchers.any,
    );
    final speech = SpeechApi(speechDio);
    final voiceDio = Dio(BaseOptions(baseUrl: 'https://api.test/pba'));
    voiceDio.httpClientAdapter = _FakeAdapter(asrText);
    final decisions = VoiceDecisionApi(voiceDio);
    final edits = VoiceDraftEditApi(voiceDio);
    final enqueueApi = _FakeEnqueueApi();
    final useCase = QuickCaptureEnqueueUseCase(enqueueApi);

    // 1. 真实 SpeechApi 客户端 + 假网络。
    final transcribed = await speech.transcribe(
      audio: const [1, 2, 3],
      filename: 'journey.wav',
      contentType: 'audio/wav',
    );
    expect(transcribed.text, '明天下午三点开会。');
    asrText = transcribed.text;

    // 2. 草稿回显 + Jev 决策。
    final voice = ContinuousVoiceSession(initialText: '');
    voice.start();
    final token = voice.beginUtterance()!;
    expect(
      voice.applyTranscript(token, asrText),
      VoiceTranscriptOutcome.applied,
    );
    final revision = voice.revision;
    final decision = await decisions.decide(
      VoiceDecisionRequest(
        sessionId: 's1',
        utteranceId: token.utteranceId,
        baseRevision: revision,
        draftText: voice.text,
        latestText: asrText,
        allowedIntents: VoiceIntent.values,
      ),
    );
    expect(decision.baseRevision, revision);
    final top = decision.candidates.reduce(
      (a, b) => a.score >= b.score ? a : b,
    );
    expect(top.intent, VoiceIntent.edit);

    // 3. 真实改写客户端 → diff。
    final decisionsSession = VoiceDecisionSession(voice: voice);
    final editSession = VoiceDraftEditSession(
      voice: voice,
      decisions: decisionsSession,
    );
    final begin = editSession.begin(
      sessionId: 's1',
      utteranceId: 'u2',
      instruction: asrText,
    )!;
    final edit = await edits.edit(
      VoiceDraftEditRequest(
        sessionId: begin.sessionId,
        utteranceId: begin.utteranceId,
        baseRevision: begin.baseRevision,
        originalText: begin.originalText,
        instruction: begin.instruction,
      ),
    );
    expect(edit.resultText, '明天下午四点开会。');
    expect(edit.changes.single.from, '三点');
    expect(editSession.apply(edit), VoiceEditOutcome.applied);
    expect(voice.text, '明天下午四点开会。');

    // 4. 新授权：严格确认 + 当前回显版本。
    final authorization = authorizeVoiceSend(
      settings: const VoiceSendSettings(enabled: true),
      context: VoiceSendContext(
        accountId: 'user-a',
        sessionId: 's1',
        draftText: voice.text,
        revision: voice.revision,
        echoedRevision: voice.revision,
        attachmentVersion: 0,
      ),
      rawTranscript: '发送',
    );
    expect(authorization.allowed, isTrue);

    // 5. 原子认领 + 真实 enqueue 用例；首次失败为未知，重试同键。
    final store = SubmissionAttemptStore();
    final attempt = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: voice.revision,
      input: voice.text,
      attachments: const [],
      requiresAllAttachments: true,
    );
    final first = await useCase.submit(attempt: attempt);
    expect(first.status, SubmissionAcceptance.acceptanceUnknown);
    expect(voice.text, '明天下午四点开会。', reason: '失败必须保留草稿');
    expect(enqueueApi.calls.single.requestId, attempt.requestId);

    final retry = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: voice.revision,
      input: voice.text,
      attachments: const [],
      requiresAllAttachments: true,
    );
    expect(retry.requestId, attempt.requestId);
    final second = await useCase.submit(attempt: retry);
    expect(second.status, SubmissionAcceptance.accepted);
    expect(enqueueApi.calls, hasLength(2));
    expect(enqueueApi.calls.last.requestId, attempt.requestId);
    expect(enqueueApi.calls.last.input, '明天下午四点开会。');
    expect(enqueueApi.calls.last.attachments, isEmpty);
    expect(
      store.clearAccepted(
        accountId: 'user-a',
        requestId: attempt.requestId,
        revision: attempt.revision,
      ),
      isTrue,
    );
  });
}
