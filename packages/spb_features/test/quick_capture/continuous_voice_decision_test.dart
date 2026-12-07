import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 连续语音决策（V2）的页面用例。
///
/// 守的是四条：
/// 1. 决策成功后有可见的采纳/丢弃/重试与澄清说明；
/// 2. 判定失败保留 unknown 候选，不吞本句；
/// 3. 有未解决候选时按钮与 Enter 都提交不了；
/// 4. `send` 只是候选，采纳/丢弃都不会触发投递（V2 不自动发送）。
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
  final requests = <VoiceDecisionRequest>[];
  Object? error;
  VoiceIntent intent = VoiceIntent.append;
  bool requiresClarification = false;
  int calls = 0;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    requests.add(request);
    final failure = error;
    if (failure != null) throw failure;
    return _response(
      request,
      top: intent,
      requiresClarification: requiresClarification,
    );
  }
}

VoiceDecisionResponse _response(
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
  final sorted = (scores.values.toList()..sort((a, b) => b.compareTo(a)));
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

  Widget build() => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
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

  /// 说完一句：进入转写 → 回填结果 → 决策回调落地。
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

  testWidgets('决策成功：候选可见（含采纳/丢弃/重试），有候选时不能提交', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '明天下午三点');

    expect(find.text('语音候选（追加）：明天下午三点'), findsOneWidget);
    expect(find.text('采纳'), findsOneWidget);
    expect(find.text('丢弃'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(submitEnabled(tester), isFalse, reason: '未解决候选时发送按钮必须禁用');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submit.calls, isEmpty, reason: 'Enter 不能绕过领域资格');

    await tester.tap(find.text('采纳'));
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('overlay-voice-candidates')),
      findsNothing,
    );
    expect(submit.calls, isEmpty, reason: '采纳只解决候选，V2 不自动发送');
    await stopVoice(tester);
  });

  testWidgets('判定失败保留 unknown 候选，并提示丢弃或重试', (tester) async {
    createVoice();
    decide.error = const VoiceApiException(VoiceErrorCategory.timeout);
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(find.text('未识别：改成四点'), findsOneWidget);
    expect(find.text('这句没有可靠结果，请丢弃或重试'), findsOneWidget);
    expect(submitEnabled(tester), isFalse);
    expect(submit.calls, isEmpty);
    await stopVoice(tester);
  });

  testWidgets('澄清要求可见，且「采纳」不会顺带发送', (tester) async {
    createVoice();
    decide
      ..intent = VoiceIntent.send
      ..requiresClarification = true;
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '发送');

    expect(find.text('语音候选（发送）：发送'), findsOneWidget);
    expect(find.textContaining('需要确认'), findsWidgets);
    expect(submitEnabled(tester), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submit.calls, isEmpty);

    await tester.tap(find.text('采纳'));
    await tester.pump();
    await tester.pump();
    expect(submit.calls, isEmpty, reason: 'send 只是候选，V2 不执行自动发送');
    await stopVoice(tester);
  });

  testWidgets('丢弃后候选消失，恢复采集', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '不要了');

    await tester.tap(find.text('丢弃'));
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('overlay-voice-candidates')),
      findsNothing,
    );
    expect(voice.continuousMode, isTrue);
    expect(source.starts, greaterThanOrEqualTo(2), reason: '清空候选后可继续听');
    await stopVoice(tester);
  });

  testWidgets('重试会重新发起决策并替换为新的候选', (tester) async {
    createVoice();
    decide.error = const VoiceApiException(VoiceErrorCategory.upstream);
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(decide.calls, 1);
    expect(find.text('未识别：改成四点'), findsOneWidget);

    decide
      ..error = null
      ..intent = VoiceIntent.edit;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(decide.calls, 2);
    expect(find.text('未识别：改成四点'), findsNothing);
    expect(find.text('语音候选（改写）：改成四点'), findsOneWidget);
    await stopVoice(tester);
  });
}
