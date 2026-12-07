import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 修改/重录意图在本切片的边界（§6.124 §7）。
///
/// 本切片只交付「暂存 + unknown 后的自动重输」：识别为 edit/rerecord 的句子
/// 暂不执行，草稿保持原样，改为要求用户完整重说。真正接通改写、撤销与重录
/// 替换属于后续切片，届时这些断言会被替换成执行结果与 diff 的断言。
///
/// 守的是三条：
/// 1. 修改指令绝不进入正文；
/// 2. 需要澄清的修改同样不执行、不自动改写；
/// 3. 重录意图不会替换正文，也不构成任何发送行为。
class _FakeSource implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  int starts = 0;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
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
  final calls = <String>[];

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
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

class _FakeDecide {
  VoiceIntent intent = VoiceIntent.edit;
  bool requiresClarification = false;
  int calls = 0;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    return _decision(
      request,
      top: intent,
      requiresClarification: requiresClarification,
    );
  }
}

class _FakeEdit {
  Object? error;
  String result = '明天下午四点开会。';
  int calls = 0;
  final requests = <VoiceDraftEditRequest>[];

  Future<VoiceDraftEditResponse> call(VoiceDraftEditRequest request) async {
    calls++;
    requests.add(request);
    final failure = error;
    if (failure != null) throw failure;
    return VoiceDraftEditResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      resultText: result,
      changes: const [VoiceDraftChange(from: '三点', to: '四点')],
      warnings: const [],
      modelVersion: 'edit-test',
      policyVersion: 'voice-edit-policy-v0',
    );
  }
}

VoiceDecisionResponse _decision(
  VoiceDecisionRequest request, {
  required VoiceIntent top,
  required bool requiresClarification,
}) {
  final scores = <VoiceIntent, double>{
    for (final intent in VoiceIntent.values) intent: 0.0,
  };
  scores[top] = 0.8;
  final others = VoiceIntent.values.where((intent) => intent != top);
  for (final intent in others) {
    scores[intent] = 0.2 / others.length;
  }
  final candidates = [
    for (final intent in VoiceIntent.values)
      VoiceIntentCandidate(intent: intent, score: scores[intent]!),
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
    compoundOrAmbiguous: requiresClarification
        ? VoiceEvidence.yes
        : VoiceEvidence.no,
    requiresClarification: requiresClarification,
    modelVersion: 'jev-test',
    policyVersion: 'voice-policy-v0',
  );
}

void _deliverTranscript(VoiceActivationController voice, String text) {
  voice
    ..phase = VoiceActivationPhase.review
    ..transcript = text
    ..transcriptRevision = voice.transcriptRevision + 1
    ..notifyListeners();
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
  late _FakeEdit edit;

  void createVoice() {
    source = _FakeSource();
    submit = _FakeSubmit();
    decide = _FakeDecide();
    edit = _FakeEdit();
    voice = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    addTearDown(voice.dispose);
  }

  Widget build() => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      voiceEdit: edit.call,
      initialText: '明天下午三点开会。',
    ),
  );

  Future<void> stopVoice(WidgetTester tester) async {
    unawaited(voice.stop());
    await tester.pump();
    await tester.pump();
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
    _deliverTranscript(voice, text);
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
  }

  bool submitEnabled(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
          .onPressed !=
      null;

  testWidgets('改写意图暂不执行：指令不入正文，也不调用改写', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '明天下午三点开会。', reason: '修改指令不能先进正文');
    expect(edit.calls, 0, reason: '本切片尚未接通改写');
    expect(find.textContaining('目前还不能执行'), findsOneWidget);
    expect(submitEnabled(tester), isFalse);
    await stopVoice(tester);
  });

  testWidgets('需要澄清的修改不自动改写，草稿保持原样', (tester) async {
    createVoice();
    decide.requiresClarification = true;
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点再发送');

    expect(edit.calls, 0, reason: '歧义修改不得自动改写');
    expect(draftText(tester), '明天下午三点开会。');
    expect(find.textContaining('完整说一次'), findsOneWidget);
    await stopVoice(tester);
  });

  testWidgets('重录意图不替换正文，也不构成发送授权', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.rerecord;
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '下午三点整');

    expect(draftText(tester), '明天下午三点开会。');
    expect(submit.calls, isEmpty);
    expect(find.textContaining('目前还不能执行'), findsOneWidget);
    await stopVoice(tester);
  });
}
