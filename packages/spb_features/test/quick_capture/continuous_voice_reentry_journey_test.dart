import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 重输闭环的端到端旅程（§6.124 §7）。
///
/// 与只串领域类的 `continuous_voice_journey_test` 不同，这一条**必须**穿过：
/// 真实采集帧 → 真实 `VoiceActivationController` → 真实 `SpeechApi` →
/// 真实页面（stage → 决策 → 追加/改写/重输/跳过/严格确认）→ 真实
/// `VoiceDecisionApi` / `VoiceDraftEditApi` → 真实提交事务。
/// 假网络只替换 HTTP 传输，不替换任何客户端解析与页面状态机。
///
/// 守的是七条：
/// 1. 普通口述直接追加，全程不需要人工点候选；
/// 2. `unknown` 保持原稿、提示重说、继续听且阻止提交；
/// 3. 重说的改写句经真实改写客户端落地，原句与指令都不混入正文；
/// 4. 再次 `unknown` 后「跳过这句」只关掉问题，草稿不变；
/// 5. 跳过后必须**另说**一次「发送」才投递，确认句不进正文；
/// 6. 提交响应丢失时如实保留未知受理，草稿与事务键都在；
/// 7. 重试复用同一个 requestId，不另开新事务。
class _FakeSource implements PcmAudioSource, PcmAudioEventSource {
  final _events = StreamController<PcmAudioSourceEvent>.broadcast();
  StreamController<Uint8List>? stream;
  int starts = 0;

  @override
  Stream<PcmAudioSourceEvent> get events => _events.stream;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    stream = StreamController<Uint8List>(sync: true);
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    final current = stream;
    stream = null;
    if (current != null && !current.isClosed) await current.close();
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _events.close();
  }

  void feed(Uint8List frame) => stream!.add(frame);
}

class _FakeSubmit {
  final calls = <String>[];
  final attempts = <SubmissionAttempt?>[];

  /// 非空时按真实用例的语义返回「受理结果未知」：HTTP 响应丢了，服务端可能
  /// 已经受理，所以页面必须保留草稿与事务键，只能按原键重试。
  bool responseLost = false;

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
    attempts.add(attempt);
    if (responseLost) {
      responseLost = false;
      // 与真实用例一致：结果未知时把事务标记为「未知受理」，后续只能按原键重试。
      attempt?.markUnknown();
      return const QuickCaptureEnqueueResult(
        delivered: false,
        error: NetworkError('连接中断'),
        acceptance: SubmissionAcceptance.acceptanceUnknown,
      );
    }
    // 与真实用例一致：受理成功即把事务标记为已受理，页面才能结清它。
    attempt?.markAccepted();
    return const QuickCaptureEnqueueResult(delivered: true);
  }
}

class _NoDrop implements DragDropCapability {
  @override
  bool get isSupported => false;

  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile> files) onFiles,
    void Function(bool hovering)? onHoverChanged,
  }) => child;
}

/// 一句决策脚本：与页面真实请求体一起决定返回什么。
class _DecisionScript {
  const _DecisionScript(this.intent);

  final VoiceIntent intent;
}

/// 决策/改写端点的假传输层：**只**替换 HTTP，客户端解析与页面状态机保持真实。
class _VoiceTransport implements HttpClientAdapter {
  final decisions = <_DecisionScript>[];
  final decisionRequests = <Map<String, dynamic>>[];
  final editRequests = <Map<String, dynamic>>[];
  int decisionFailuresLeft = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = options.data;
    if (options.path.contains('/api/voice/decisions')) {
      final request = (body as Map).cast<String, dynamic>();
      decisionRequests.add(request);
      if (decisionFailuresLeft > 0) {
        decisionFailuresLeft--;
        return _json(503, {'code': 'voice_not_configured', 'message': '未配置'});
      }
      final script = decisions.isEmpty ? null : decisions.removeAt(0);
      return _json(200, _decisionJson(request, script));
    }
    if (options.path.contains('/api/voice/draft-edits')) {
      final request = (body as Map).cast<String, dynamic>();
      editRequests.add(request);
      return _json(200, _editJson(request));
    }
    return _json(404, {'message': 'unexpected ${options.path}'});
  }

  ResponseBody _json(int status, Map<String, dynamic> body) =>
      ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );

  @override
  void close({bool force = false}) {}

  Map<String, dynamic> _decisionJson(
    Map<String, dynamic> request,
    _DecisionScript? script,
  ) {
    final intent = script?.intent ?? VoiceIntent.append;
    final scores = <VoiceIntent, double>{
      for (final value in VoiceIntent.values) value: 0.0,
    };
    scores[intent] = 0.8;
    final others = VoiceIntent.values.where((value) => value != intent);
    for (final value in others) {
      scores[value] = 0.2 / others.length;
    }
    final sorted = scores.values.toList()..sort((a, b) => b.compareTo(a));
    return {
      'session_id': request['session_id'],
      'utterance_id': request['utterance_id'],
      'base_revision': request['base_revision'],
      'decision_id': 'vd-reentry-journey',
      'candidates': [
        for (final value in VoiceIntent.values)
          {'intent': value.name, 'score': scores[value]!},
      ],
      'margin': sorted[0] - sorted[1],
      'concentration': 0.8,
      'negated_or_conditional': 'no',
      'compound_or_ambiguous': 'no',
      'requires_clarification': false,
      'model_version': 'jev-fake',
      'policy_version': 'voice-policy-v0',
    };
  }

  Map<String, dynamic> _editJson(Map<String, dynamic> request) => {
    'session_id': request['session_id'],
    'utterance_id': request['utterance_id'],
    'base_revision': request['base_revision'],
    'result_text': '四点开会',
    'changes': [
      {'from': '三点', 'to': '四点'},
    ],
    'warnings': <String>[],
    'model_version': 'edit-fake',
    'policy_version': 'voice-edit-policy-v0',
  };
}

Uint8List _speechFrame(int seed) {
  return _encode(
    List.generate(320, (i) {
      final t = (i + seed * 320) / 16000;
      return 0.2 * math.sin(2 * math.pi * 440 * t) +
          0.08 * math.sin(2 * math.pi * 880 * t);
    }),
  );
}

Uint8List _encode(List<double> samples) {
  final bytes = Uint8List(samples.length * 2);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < samples.length; i++) {
    view.setInt16(i * 2, (samples[i] * 32767).round(), Endian.little);
  }
  return bytes;
}

Uint8List _silence() => Uint8List(640);

String draftText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
    .controller!
    .text;

bool submitEnabled(WidgetTester tester) =>
    tester
        .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
        .onPressed !=
    null;

void main() {
  late _FakeSource source;
  late VoiceActivationController voice;
  late _FakeSubmit submit;
  late SubmissionAttemptStore store;
  late _VoiceTransport transport;
  late List<String> asrReplies;
  late SpeechApi speech;
  late VoiceDecisionApi decisions;
  late VoiceDraftEditApi edits;
  late DateTime now;
  var reviewCount = 0;

  void createVoice({
    Future<LocalVoiceCommand?> Function(Uint8List)? recognize,
  }) {
    source = _FakeSource();
    submit = _FakeSubmit();
    store = SubmissionAttemptStore();
    transport = _VoiceTransport();
    asrReplies = [];
    now = DateTime(2026, 1, 1, 12);
    final speechDio = createDio(baseUrl: 'https://api.test/pba');
    final speechAdapter = DioAdapter(dio: speechDio);
    speechAdapter.onPost(
      '/api/speech/transcriptions',
      // 每句转写文本不同：必须用 replyCallback（reply 只在注册时算一次）。
      (server) => server.replyCallback(200, (options) {
        final text = asrReplies.isEmpty ? '' : asrReplies.removeAt(0);
        return {'text': text};
      }),
      data: Matchers.any,
    );
    speech = SpeechApi(speechDio);
    final voiceDio = Dio(BaseOptions(baseUrl: 'https://api.test/pba'));
    voiceDio.httpClientAdapter = transport;
    decisions = VoiceDecisionApi(voiceDio);
    edits = VoiceDraftEditApi(voiceDio);
    voice = VoiceActivationController(
      source: source,
      recognizeLocalCommand: recognize,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      // 真实转写客户端：音频仍然真的经过 SpeechApi 的编码与解析。
      transcribe: (recording) async => (await speech.transcribe(
        audio: recording.bytes,
        filename: recording.filename,
        contentType: recording.contentType,
      )).text,
      onWake: () async {},
      now: () => now,
      continuousConfig: const ContinuousCaptureConfig(
        silenceFrames: 15,
        idleTimeout: Duration(seconds: 30),
        preRollFrames: 10,
      ),
    );
    reviewCount = 0;
    voice.addListener(() {
      if (voice.phase == VoiceActivationPhase.review) reviewCount++;
    });
    addTearDown(voice.dispose);
  }

  Widget build({String initialText = '', bool handsFree = false}) {
    final home = handsFree
        ? AssistantPage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            voiceActivation: voice,
            voiceDecide: decisions.decide,
            voiceEdit: edits.edit,
            submissionStore: store,
            submissionAccountId: () => 'user-a',
            submissionActive: () => true,
            voiceSendSettings: const VoiceSendSettings(enabled: true),
            initialText: initialText,
          )
        : OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            voiceActivation: voice,
            voiceDecide: decisions.decide,
            voiceEdit: edits.edit,
            submissionStore: store,
            submissionAccountId: () => 'user-a',
            submissionActive: () => true,
            voiceSendSettings: const VoiceSendSettings(enabled: true),
            initialText: initialText,
          );
    return MaterialApp(home: home);
  }

  void feed(List<Uint8List> frames) {
    for (final frame in frames) {
      now = now.add(const Duration(milliseconds: 20));
      source.feed(frame);
    }
  }

  Future<void> startContinuous(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pump();
    await tester.pump();
    expect(voice.continuousMode, isTrue);
    expect(source.starts, 1);
  }

  /// 真说一句：帧 → 端点 → 真实 SpeechApi → 页面 → 真实决策/改写 → 回写草稿。
  Future<void> speak(
    WidgetTester tester,
    String text, {
    bool endsCapture = false,
  }) async {
    asrReplies.add(text);
    feed(List.generate(20, _speechFrame));
    await tester.pump();
    expect(voice.phase, VoiceActivationPhase.recording, reason: '$text 应进入录音');
    feed(List.generate(15, (_) => _silence()));
    await tester.pump();
    // 转写、决策、改写、acknowledge 都是异步的：必须等到本句真的进入过复核
    // 相位且结果被页面消费，才允许下一句（否则会在转写中途就开始新一句）。
    final reviewsBefore = reviewCount;
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (reviewCount > reviewsBefore &&
          voice.transcript == null &&
          (voice.phase == VoiceActivationPhase.listening ||
              voice.phase == VoiceActivationPhase.recording)) {
        break;
      }
    }
    // 落地回调里的 setState 会在下一帧才显示提示，再补一帧收尾。
    await tester.pump();
    if (endsCapture) {
      // 投递回调（成功/未知）也是异步的：多推几帧让提示与事务状态落地。
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }
    expect(voice.transcript, isNull, reason: '$text 的结果必须被页面消费');
    if (endsCapture) {
      // 提交会主动暂停采集（发送后不再等下一句），这属于预期收尾。
      expect(
        voice.phase,
        anyOf(
          VoiceActivationPhase.paused,
          VoiceActivationPhase.off,
          VoiceActivationPhase.error,
        ),
        reason: '$text 投递后必须停止继续采集',
      );
    } else {
      expect(
        voice.phase,
        anyOf(VoiceActivationPhase.listening, VoiceActivationPhase.recording),
        reason: '$text 落地后必须恢复采集（error=${voice.error}）',
      );
    }
  }

  testWidgets('点跳过后下一句正常追加，不再替换上一句', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(build(handsFree: true));
    await startContinuous(tester);
    await speak(tester, '保留草稿');
    transport.decisions.add(const _DecisionScript(VoiceIntent.rerecord));
    await speak(tester, '重说上一句');
    await tester.tap(find.byKey(const ValueKey('hands-free-skip-utterance')));
    await tester.pump();
    await speak(tester, '继续补充');
    expect(draftText(tester), '保留草稿\n继续补充');
    expect(transport.decisionRequests, hasLength(3));
  });

  testWidgets('免手页的本地跳过消解待重说句子，草稿保留且不再上传', (tester) async {
    var skip = false;
    createVoice(recognize: (_) async => skip ? LocalVoiceCommand.skip : null);
    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(build(handsFree: true));
    await startContinuous(tester);
    await speak(tester, '保留草稿');
    transport.decisions.add(const _DecisionScript(VoiceIntent.rerecord));
    await speak(tester, '重说上一句');
    final skipButton = find.byKey(const ValueKey('hands-free-skip-utterance'));
    expect(skipButton, findsOneWidget);
    skip = true;
    asrReplies.add('回退才会消费');
    feed(List.generate(20, _speechFrame));
    feed(List.generate(15, (_) => _silence()));
    await tester.pump();
    await tester.pump();
    expect(skipButton, findsNothing);
    expect(draftText(tester), '保留草稿');
    expect(asrReplies, ['回退才会消费']);
    expect(transport.decisionRequests, hasLength(2));
    expect(voice.phase, VoiceActivationPhase.listening);
    expect(submit.calls, isEmpty);
  });

  testWidgets('unknown→重说改写→跳过→严格发送→响应丢失同键恢复', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    // 1. 普通口述：直接追加，没有任何候选按钮。
    transport.decisions.add(const _DecisionScript(VoiceIntent.append));
    await speak(tester, '三点开会');
    expect(draftText(tester), '三点开会');
    expect(
      find.byKey(const ValueKey('overlay-voice-candidates')),
      findsNothing,
    );
    expect(find.text('采纳'), findsNothing);
    expect(submitEnabled(tester), isTrue);

    // 2. unknown：原稿不变、如实提示重说、继续听、阻止提交。
    transport.decisions.add(const _DecisionScript(VoiceIntent.unknown));
    await speak(tester, '改成四点');
    expect(draftText(tester), '三点开会');
    expect(find.text('没听懂这句，请重新说一次'), findsOneWidget);
    expect(submitEnabled(tester), isFalse, reason: '未解决重输必须挡住提交');
    expect(transport.decisionRequests.last['latest_text'], '改成四点');
    expect(transport.editRequests, isEmpty, reason: '听不懂的句子不得进入改写');

    // 3. 重说一句明确的改写：经真实 VoiceDraftEditApi 落地。
    transport.decisions.add(const _DecisionScript(VoiceIntent.edit));
    await speak(tester, '把三点改成四点');
    expect(draftText(tester), '四点开会', reason: '改写结果写回草稿');
    expect(draftText(tester), isNot(contains('改成四点')), reason: '指令不入正文');
    expect(transport.editRequests.single['original_text'], '三点开会');
    expect(transport.editRequests.single['instruction'], '把三点改成四点');
    expect(find.text('没听懂这句，请重新说一次'), findsNothing, reason: '重说成功');
    expect(submitEnabled(tester), isTrue);

    // 4. 再一次 unknown，然后明确跳过：只关掉问题，不删已生效正文。
    transport.decisions.add(const _DecisionScript(VoiceIntent.unknown));
    await speak(tester, '顺便说一下天气');
    expect(find.text('没听懂这句，请重新说一次'), findsOneWidget, reason: '未解决重输必须如实提示重说');
    expect(submitEnabled(tester), isFalse);
    final decisionCallsBeforeSkip = transport.decisionRequests.length;

    await speak(tester, '跳过这句');
    expect(draftText(tester), '四点开会', reason: '跳过不删正文');
    expect(draftText(tester), isNot(contains('跳过这句')));
    expect(find.text('已跳过这句，草稿未变'), findsOneWidget, reason: '跳过只关掉当前问题，不应改动草稿');
    expect(
      transport.decisionRequests.length,
      decisionCallsBeforeSkip,
      reason: '控制短语不进入决策服务',
    );
    expect(submitEnabled(tester), isTrue, reason: '跳过后恢复提交资格');

    // 5. 严格确认：只有整句是纯「发送」才投递，确认句不进正文，且只提交一次。
    //    这一投递的响应丢了：如实保留未知受理，草稿与事务键都不能丢。
    submit.responseLost = true;
    transport.decisions.add(const _DecisionScript(VoiceIntent.send));
    await speak(tester, '发送', endsCapture: true);
    expect(submit.calls, ['四点开会']);
    expect(submit.calls, hasLength(1), reason: '确认不能重复投递');
    expect(draftText(tester), '四点开会', reason: '未知受理必须保留草稿');
    expect(draftText(tester), isNot(contains('发送')), reason: '确认句不入正文');
    expect(submit.attempts.single, isNotNull, reason: '必须认领 V3a 事务');
    expect(
      find.text('受理结果未知，草稿已保留；重试会复用同一请求键'),
      findsOneWidget,
      reason: '不能宣称已送达',
    );
    final lostKey = submit.attempts.single!.requestId;

    // 6. 未知受理下重试：复用同一个 requestId，不另开事务，也不把冻结载荷当新内容。
    submit.responseLost = false;
    expect(submitEnabled(tester), isTrue, reason: '按原键重试必须被允许');
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(submit.calls, hasLength(2));
    expect(submit.calls.last, '四点开会');
    expect(
      submit.attempts.last!.requestId,
      lostKey,
      reason: '同键恢复：重试必须复用原 requestId',
    );
    expect(store.attemptFor('user-a'), isNull, reason: '受理后必须结清事务');

    unawaited(voice.stop());
    await tester.pump();
    await tester.pump();
  });
}
