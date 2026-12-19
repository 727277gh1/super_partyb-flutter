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
  Completer<VoiceDecisionResponse>? hold;

  /// 非空时模拟两阶段决策内联返回的改写结果（action=edit + edit）。
  String? inlineEditText;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    requests.add(request);
    final held = hold;
    if (held != null) return held.future;
    final inline = inlineEditText;
    if (inline != null) {
      return _decision(
        request,
        top: VoiceIntent.edit,
        requiresClarification: false,
        action: VoiceDecisionAction.edit,
        edit: VoiceDraftEditResponse(
          sessionId: request.sessionId,
          utteranceId: request.utteranceId,
          baseRevision: request.baseRevision,
          resultText: inline,
          changes: const [],
          warnings: const [],
          modelVersion: 'edit-test',
          policyVersion: 'voice-edit-policy-v0',
        ),
      );
    }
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
    return response(request);
  }

  VoiceDraftEditResponse response(VoiceDraftEditRequest request) {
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
  VoiceDecisionAction? action,
  VoiceDraftEditResponse? edit,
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
    action: action,
    edit: edit,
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

Future<void> _pumpPending(WidgetTester tester) async {
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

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

  Widget build({
    bool cancellable = false,
    String Function()? account,
    bool handsFree = false,
  }) => MaterialApp(
    home: handsFree
        ? AssistantPage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            voiceActivation: voice,
            voiceDecide: decide.call,
            voiceEdit: edit.call,
            voiceEditCancellable: cancellable ? edit.callCancellable : null,
            submissionAccountId: account,
            initialText: '明天下午三点开会。',
          )
        : OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            voiceActivation: voice,
            voiceDecide: decide.call,
            voiceEdit: edit.call,
            voiceEditCancellable: cancellable ? edit.callCancellable : null,
            submissionAccountId: account,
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
    await _pumpPending(tester);
  }

  bool submitEnabled(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('overlay-submit')))
          .onPressed !=
      null;

  for (final restart in [false, true]) {
    for (final failed in [false, true]) {
      testWidgets(
        '旧改写${failed ? '失败' : '成功'}在${restart ? '停止重开' : '手改'}后不覆盖新稿、不消费新句',
        (tester) async {
          createVoice();
          await tester.pumpWidget(build(cancellable: true));
          await startContinuous(tester);
          final old = edit.hold = Completer<VoiceDraftEditResponse>();
          await speak(tester, '改成四点');
          final oldRequest = edit.requests.single;
          final oldSignal = edit.lastSignal!;
          if (restart) {
            await tester.tap(
              find.byKey(const ValueKey('overlay-continuous-voice')),
            );
            await tester.pumpAndSettle();
            await startContinuous(tester);
          } else {
            await tester.enterText(
              find.byKey(const ValueKey('overlay-input')),
              '用户改为周四开会',
            );
            await tester.pumpAndSettle();
          }
          expect(oldSignal.isCancelled, isTrue);
          final expectedDraft = restart ? '明天下午三点开会。' : '用户改为周四开会';
          final current = edit.hold = Completer<VoiceDraftEditResponse>();
          await speak(tester, '改成五点');
          expect(edit.requests, hasLength(2));
          final currentRequest = edit.requests.last;
          expect(currentRequest.originalText, expectedDraft);
          if (restart) {
            expect(currentRequest.sessionId, isNot(oldRequest.sessionId));
          }

          if (failed) {
            old.completeError(
              const VoiceApiException(VoiceErrorCategory.timeout),
            );
          } else {
            old.complete(edit.response(oldRequest));
          }
          await _pumpPending(tester);
          expect(draftText(tester), expectedDraft);
          expect(voice.transcript, '改成五点', reason: '旧 _applyEdit 不得消费新改写的转写');
          expect(submitEnabled(tester), isFalse, reason: '新改写仍在处理中');
          expect(
            find.byKey(const ValueKey('overlay-voice-edit-retry')),
            findsNothing,
          );
          expect(find.textContaining('改写失败'), findsNothing);
          expect(find.textContaining('改写结果已过期'), findsNothing);

          edit.result = '最终改为五点开会';
          current.complete(edit.response(currentRequest));
          await tester.pumpAndSettle();
          expect(draftText(tester), '最终改为五点开会');
          expect(submitEnabled(tester), isTrue);
          expect(submit.calls, isEmpty);
          await stopVoice(tester);
        },
      );
    }
  }

  testWidgets('手改后迟到 edit 决策不得以新稿重新发起改写', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    final old = decide.hold = Completer<VoiceDecisionResponse>();
    await speak(tester, '改成四点');
    final oldRequest = decide.requests.single;
    await tester.enterText(
      find.byKey(const ValueKey('overlay-input')),
      '新的手写稿',
    );
    await tester.pumpAndSettle();
    final current = decide.hold = Completer<VoiceDecisionResponse>();
    await speak(tester, '新的修改要求');
    old.complete(
      _decision(
        oldRequest,
        top: VoiceIntent.edit,
        requiresClarification: false,
      ),
    );
    await _pumpPending(tester);
    expect(edit.calls, 0);
    expect(draftText(tester), '新的手写稿');
    expect(voice.transcript, '新的修改要求');
    current.complete(
      _decision(
        decide.requests.last,
        top: VoiceIntent.edit,
        requiresClarification: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(edit.calls, 1);
    expect(edit.requests.single.originalText, '新的手写稿');
    await stopVoice(tester);
  });

  for (final failed in [false, true]) {
    testWidgets('切账号后迟到改写${failed ? '失败' : '成功'}无副作用', (tester) async {
      createVoice();
      var account = 'user-a';
      await tester.pumpWidget(build(cancellable: true, account: () => account));
      await startContinuous(tester);
      final old = edit.hold = Completer<VoiceDraftEditResponse>();
      await speak(tester, '改成四点');
      final request = edit.requests.single;
      final signal = edit.lastSignal!;
      account = 'user-b';
      if (failed) {
        old.completeError(const VoiceApiException(VoiceErrorCategory.canceled));
      } else {
        old.complete(edit.response(request));
      }
      await tester.pumpAndSettle();
      expect(signal.isCancelled, isTrue);
      expect(draftText(tester), '明天下午三点开会。');
      expect(voice.continuousMode, isFalse);
      expect(
        find.byKey(const ValueKey('overlay-voice-edit-retry')),
        findsNothing,
      );
      expect(find.textContaining('已改写草稿'), findsNothing);
      expect(find.textContaining('语音请求已取消'), findsNothing);
      expect(submitEnabled(tester), isTrue);
      await stopVoice(tester);
    });
  }

  testWidgets('超长改写要求被拒绝后只消费本句，下一句仍可正常处理', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改' * 2001);
    expect(edit.calls, 0);
    expect(voice.transcript, isNull);
    expect(draftText(tester), '明天下午三点开会。');
    expect(submitEnabled(tester), isTrue);
    await speak(tester, '改成四点');
    expect(edit.calls, 1);
    expect(draftText(tester), '明天下午四点开会。');
    await stopVoice(tester);
  });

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

  testWidgets('两阶段决策内联改写结果直接整段替换，不再调用改写端点', (tester) async {
    createVoice();
    decide.inlineEditText = '明天下午四点开会。';
    await tester.pumpWidget(build(handsFree: true));
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(edit.calls, 0, reason: '决策已带改写结果，不再请求 draft-edits');
    expect(draftText(tester), '明天下午四点开会。');
    expect(find.text('改写差异：三 → 四'), findsOneWidget);
    expect(submitEnabled(tester), isTrue);
    await stopVoice(tester);
  });

  testWidgets('内联改写后说「撤销改写」本地撤销，不再请求决策或改写端点', (tester) async {
    createVoice();
    decide.inlineEditText = '明天下午四点开会。';
    await tester.pumpWidget(build(handsFree: true));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(decide.calls, 1);
    expect(edit.calls, 0);
    expect(draftText(tester), '明天下午四点开会。');

    decide.inlineEditText = null;
    decide.intent = VoiceIntent.undo;
    await speak(tester, '撤销改写');

    expect(decide.calls, 1, reason: '本地动作不进入决策');
    expect(edit.calls, 0, reason: '撤销不请求改写端点');
    expect(draftText(tester), '明天下午三点开会。');
    expect(find.text('已撤销改写'), findsOneWidget);
    expect(find.byTooltip('已撤销这次改写'), findsOneWidget);
    expect(submitEnabled(tester), isTrue);
    await stopVoice(tester);
  });

  testWidgets('改写失败有可见的放弃入口，点了就解除门控且草稿不变', (tester) async {
    createVoice();
    edit.error = const VoiceApiException(VoiceErrorCategory.timeout);
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '明天下午三点开会。');
    final undo = find.byKey(const ValueKey('overlay-voice-edit-undo'));
    expect(undo, findsOneWidget, reason: '失败时没有 diff 也必须有可见出口');
    expect(find.text('放弃改写'), findsOneWidget);
    expect(submitEnabled(tester), isFalse);

    await tester.tap(undo);
    await tester.pump();
    expect(draftText(tester), '明天下午三点开会。', reason: '放弃不得改动草稿');
    expect(
      find.byKey(const ValueKey('overlay-voice-edit-retry')),
      findsNothing,
    );
    expect(undo, findsNothing);
    expect(find.text('已放弃未执行的改写，草稿未变'), findsOneWidget);
    expect(submitEnabled(tester), isTrue, reason: '放弃后不得再被失败要求挡住');
    await stopVoice(tester);
  });

  testWidgets('改写失败后重说一句成功即解除门控，无需再点跳过', (tester) async {
    createVoice();
    edit.error = const VoiceApiException(VoiceErrorCategory.timeout);
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(submitEnabled(tester), isFalse);

    decide.intent = VoiceIntent.append;
    await speak(tester, '记得带电脑');
    expect(draftText(tester), '明天下午三点开会。\n记得带电脑');
    expect(
      find.byKey(const ValueKey('overlay-voice-edit-retry')),
      findsNothing,
    );
    expect(submitEnabled(tester), isTrue, reason: '重说落地后旧改写要求不得继续挡住发送');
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
