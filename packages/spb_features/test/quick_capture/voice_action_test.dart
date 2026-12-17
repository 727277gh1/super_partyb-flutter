import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 本地“可见即可说”动作：常见页面动作在客户端直接解析并执行，
/// 不进入服务端决策，也不把口令写进草稿。
class _FakeSource implements PcmAudioSource {
  StreamController<Uint8List>? stream;

  @override
  Future<Stream<Uint8List>> start() async {
    stream = StreamController<Uint8List>(sync: true, onCancel: () async {});
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    stream = null;
  }

  @override
  Future<void> dispose() => stop();
}

class _FakeSubmit {
  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async => const QuickCaptureEnqueueResult(delivered: true);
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

class _FakeDecide {
  VoiceIntent intent = VoiceIntent.append;
  int calls = 0;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    final scores = <VoiceIntent, double>{
      for (final intent in VoiceIntent.values) intent: 0.0,
    };
    scores[intent] = 0.8;
    final others = VoiceIntent.values.where((i) => i != intent);
    for (final item in others) {
      scores[item] = 0.2 / others.length;
    }
    final candidates = [
      for (final item in VoiceIntent.values)
        VoiceIntentCandidate(intent: item, score: scores[item]!),
    ];
    final sorted = scores.values.toList()..sort((a, b) => b.compareTo(a));
    return VoiceDecisionResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      decisionId: 'vd-test',
      candidates: candidates,
      margin: sorted[0] - sorted[1],
      concentration: 0.8,
      negatedOrConditional: VoiceEvidence.no,
      compoundOrAmbiguous: VoiceEvidence.no,
      requiresClarification: false,
      modelVersion: 'jev-test',
      policyVersion: 'voice-policy-v0',
    );
  }
}

String draftText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
    .controller!
    .text;

void main() {
  late _FakeSource source;
  late VoiceActivationController voice;
  late _FakeSubmit submit;
  late _FakeDecide decide;

  void createVoice() {
    source = _FakeSource();
    submit = _FakeSubmit();
    decide = _FakeDecide();
    voice = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    addTearDown(voice.dispose);
  }

  Widget build({List<DroppedFile> initialFiles = const []}) => MaterialApp(
    home: AssistantPage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      initialText: '明天下午三点开会。',
      initialFiles: initialFiles,
    ),
  );

  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  }

  Future<void> startContinuous(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pump();
    await tester.pump();
  }

  Future<void> speak(WidgetTester tester, String text) async {
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    await tester.pump();
    voice
      ..phase = VoiceActivationPhase.review
      ..transcript = text
      ..transcriptRevision = voice.transcriptRevision + 1
      ..notifyListeners();
    await pumpFrames(tester);
  }

  Future<void> stopVoice(WidgetTester tester) async {
    unawaited(voice.stop());
    await tester.pump();
    await tester.pump();
  }

  testWidgets('说「暂停监听」直接暂停连续听写，不进入决策也不改草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    expect(voice.continuousMode, isTrue);

    await speak(tester, '暂停监听');

    expect(voice.continuousIdle, isTrue);
    expect(decide.calls, 0, reason: '本地动作不请求决策');
    expect(draftText(tester), '明天下午三点开会。');
    await stopVoice(tester);
  });

  testWidgets('说「移除第二个附件」按当前可见序号移除，不进入决策', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        initialFiles: [
          DroppedFile.fromBytes(name: 'a.txt', bytes: const [1]),
          DroppedFile.fromBytes(name: 'b.txt', bytes: const [2]),
          DroppedFile.fromBytes(name: 'c.txt', bytes: const [3]),
        ],
      ),
    );
    await pumpFrames(tester);
    expect(find.text('b.txt'), findsOneWidget);
    await startContinuous(tester);

    await speak(tester, '移除第二个附件');

    expect(find.text('b.txt'), findsNothing);
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('c.txt'), findsOneWidget);
    expect(find.text('已移除附件：b.txt'), findsOneWidget);
    expect(decide.calls, 0, reason: '本地动作不请求决策');
    expect(draftText(tester), '明天下午三点开会。');
    await stopVoice(tester);
  });

  testWidgets('说「撤销上一句」只撤销最近一次语音追加，不请求决策', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    await speak(tester, '记得带电脑');
    expect(decide.calls, 1);
    expect(draftText(tester), '明天下午三点开会。\n记得带电脑');

    await speak(tester, '撤销上一句');

    expect(draftText(tester), '明天下午三点开会。');
    expect(find.text('已撤销上一句语音追加'), findsWidgets);
    expect(decide.calls, 1, reason: '本地动作不请求决策');
    await stopVoice(tester);
  });
}
