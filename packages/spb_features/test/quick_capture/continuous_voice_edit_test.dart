import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 语音修改、撤销与重录的页面用例（§6.124 §7）。
///
/// 守的是四条：
/// 1. 明确的修改直接执行改写：指令不入正文，`original_text` 只含最后有效草稿；
/// 2. 歧义/复合修改不执行，改为要求完整重述；
/// 3. 改写失败保留原稿与可重试要求，重试成功才解除提交门控；
/// 4. 重录只替换明确目标，失败不删除原稿，也不构成发送授权。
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
  final requests = <VoiceDecisionRequest>[];

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    requests.add(request);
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
  CancelSignal? lastSignal;

  /// 非空时挂起改写，用于验证「离页时取消在途请求」。
  Completer<VoiceDraftEditResponse>? hold;

  Future<VoiceDraftEditResponse> callCancellable(
    VoiceDraftEditRequest request,
    CancelSignal signal,
  ) {
    lastSignal = signal;
    return call(request);
  }

  Future<VoiceDraftEditResponse> call(VoiceDraftEditRequest request) async {
    calls++;
    requests.add(request);
    final held = hold;
    if (held != null) return held.future;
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

  Widget build({bool cancellable = false}) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      voiceEdit: edit.call,
      voiceEditCancellable: cancellable ? edit.callCancellable : null,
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

  testWidgets('明确的修改直接执行改写：指令不入正文，diff 可见可撤销', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(edit.calls, 1, reason: '明确修改不再要求点击候选');
    expect(edit.requests.single.instruction, '改成四点');
    expect(
      edit.requests.single.originalText,
      '明天下午三点开会。',
      reason: 'original_text 只能是最后有效草稿，不含指令本身',
    );
    expect(draftText(tester), '明天下午四点开会。');
    expect(draftText(tester), isNot(contains('改成四点')));
    expect(find.text('改写差异：三点 → 四点'), findsOneWidget);
    expect(submit.calls, isEmpty, reason: '改写不构成发送授权');

    await tester.tap(find.byKey(const ValueKey('overlay-voice-edit-undo')));
    await tester.pump();
    expect(draftText(tester), '明天下午三点开会。');
    expect(find.text('改写差异：三点 → 四点'), findsNothing);
    await stopVoice(tester);
  });

  testWidgets('歧义/复合修改不执行，要求完整重述', (tester) async {
    createVoice();
    decide.requiresClarification = true;
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点再发送');

    expect(edit.calls, 0, reason: '歧义修改不得自动改写');
    expect(draftText(tester), '明天下午三点开会。');
    expect(find.textContaining('完整说一次'), findsOneWidget);
    expect(submitEnabled(tester), isFalse, reason: '未重述前不能提交');
    await stopVoice(tester);
  });

  testWidgets('改写失败保留原稿与重试入口，重试成功才解除门控', (tester) async {
    createVoice();
    edit.error = const VoiceApiException(VoiceErrorCategory.timeout);
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '明天下午三点开会。', reason: '失败不得改动草稿');
    expect(
      find.byKey(const ValueKey('overlay-voice-edit-retry')),
      findsOneWidget,
    );
    expect(submitEnabled(tester), isFalse, reason: '改写要求未完成时不得发送旧稿');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submit.calls, isEmpty);

    edit.error = null;
    await tester.tap(find.byKey(const ValueKey('overlay-voice-edit-retry')));
    await tester.pumpAndSettle();
    expect(draftText(tester), '明天下午四点开会。');
    expect(find.text('改写差异：三点 → 四点'), findsOneWidget);
    expect(submitEnabled(tester), isTrue, reason: '改写落地后恢复提交资格');
    await stopVoice(tester);
  });

  testWidgets('重录只替换明确目标，失败不删除原稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    decide.intent = VoiceIntent.append;
    await speak(tester, '记得带电脑');
    expect(draftText(tester), '明天下午三点开会。\n记得带电脑');

    decide.intent = VoiceIntent.rerecord;
    await speak(tester, '重录');
    expect(draftText(tester), '明天下午三点开会。\n记得带电脑');
    expect(find.textContaining('请重说要替换的内容'), findsOneWidget);
    expect(submitEnabled(tester), isFalse, reason: '等待重录时不能发送旧稿');

    await speak(tester, '记得带笔记本');
    expect(draftText(tester), '明天下午三点开会。\n记得带笔记本');
    expect(decide.calls, 2, reason: '替换文本不再请求决策');
    expect(submit.calls, isEmpty, reason: '重录不触发发送');
    await stopVoice(tester);
  });

  testWidgets('没有可替换目标时重录不猜，草稿保持原样', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    decide.intent = VoiceIntent.rerecord;
    await speak(tester, '重录');

    expect(draftText(tester), '明天下午三点开会。');
    expect(find.textContaining('请重说要替换的内容'), findsNothing);
    await stopVoice(tester);
  });

  testWidgets('离页时取消在途改写，迟到的结果不改草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build(cancellable: true));
    await startContinuous(tester);
    edit.hold = Completer<VoiceDraftEditResponse>();
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    await tester.pump();
    _deliverTranscript(voice, '改成四点');
    await tester.pump();
    await tester.pump();
    expect(edit.calls, 1);
    final signal = edit.lastSignal;
    expect(signal, isNotNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(signal!.isCancelled, isTrue, reason: '离页必须中止在途改写');
    expect(signal.reason, contains('关闭'));

    edit.hold!.complete(
      VoiceDraftEditResponse(
        sessionId: edit.requests.single.sessionId,
        utteranceId: edit.requests.single.utteranceId,
        baseRevision: edit.requests.single.baseRevision,
        resultText: '明天下午四点开会。',
        changes: const [VoiceDraftChange(from: '三点', to: '四点')],
        warnings: const [],
        modelVersion: 'edit-test',
        policyVersion: 'voice-edit-policy-v0',
      ),
    );
    await tester.pumpAndSettle();
    expect(edit.calls, 1);
    unawaited(voice.stop());
  });

  testWidgets('改写服务未配置：如实说明并撤掉无用的重试要求', (tester) async {
    createVoice();
    edit.error = const VoiceApiException(VoiceErrorCategory.notConfigured);
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '明天下午三点开会。');
    expect(find.textContaining('未配置'), findsWidgets);
    expect(find.textContaining('重新说'), findsNothing, reason: '配置类失败不得诱导重说');
    expect(
      find.byKey(const ValueKey('overlay-voice-edit-retry')),
      findsNothing,
      reason: '重试也没用时不能留下假的「重试」入口',
    );
    expect(submitEnabled(tester), isTrue, reason: '草稿有效，不该被永久锁住');
    await stopVoice(tester);
  });
}
