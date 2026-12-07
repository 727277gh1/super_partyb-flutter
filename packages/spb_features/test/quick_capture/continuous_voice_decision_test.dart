import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 连续语音决策在两轮交互下的页面用例（§6.124 §7）。
///
/// 守的是五条：
/// 1. 明确的追加直接写回草稿，不再逐句要求点击采纳/丢弃；
/// 2. `unknown` 保持原稿、提示重新说一次，并真的恢复接收下一句；
/// 3. 重说成功只追加一次，原句绝不混入正文；
/// 4. 决策服务失败不假称「没听懂」，原稿也不变；
/// 5. 未完成重输时按钮与 Enter 都不能提交。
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
  VoiceEvidence negated = VoiceEvidence.no;
  VoiceEvidence compound = VoiceEvidence.no;
  int calls = 0;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    requests.add(request);
    final failure = error;
    if (failure != null) throw failure;
    return _response(request);
  }

  VoiceDecisionResponse _response(VoiceDecisionRequest request) {
    final scores = <VoiceIntent, double>{
      for (final intent in VoiceIntent.values) intent: 0.0,
    };
    scores[intent] = 0.8;
    final others = VoiceIntent.values.where((i) => i != intent);
    for (final i in others) {
      scores[i] = 0.2 / others.length;
    }
    final candidates = [
      for (final i in VoiceIntent.values)
        VoiceIntentCandidate(intent: i, score: scores[i]!),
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
      negatedOrConditional: negated,
      compoundOrAmbiguous: compound,
      requiresClarification: requiresClarification,
      modelVersion: 'jev-test',
      policyVersion: 'voice-policy-v0',
    );
  }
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

  Widget build({String initialText = ''}) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      initialText: initialText,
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

  /// 说完一句：进入转写 → 回填结果 → 决策落地。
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

  testWidgets('两句普通口述按顺序追加，不出现候选选择', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    await speak(tester, '第一句');
    expect(draftText(tester), '第一句');
    expect(find.text('采纳'), findsNothing, reason: '明确追加不再要求点击候选');
    expect(
      find.byKey(const ValueKey('overlay-voice-candidates')),
      findsNothing,
    );
    expect(voice.transcript, isNull, reason: '结果必须被消费，不能重复追加');
    expect(voice.phase, VoiceActivationPhase.listening, reason: '落地后继续听');

    await speak(tester, '第二句');
    expect(draftText(tester), '第一句\n第二句');
    expect(decide.calls, 2, reason: '每句只请求一次决策');
    await stopVoice(tester);
  });

  testWidgets('unknown 保持原稿、提示重说并恢复监听', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '三点开会', reason: '未识别的句子不能混入正文');
    expect(find.text('没听懂这句，请重新说一次'), findsOneWidget);
    expect(find.text('采纳'), findsNothing);
    expect(
      voice.phase,
      VoiceActivationPhase.listening,
      reason: '等待重输时不能宣告停止采集',
    );
    expect(voice.continuousMode, isTrue);
    expect(submitEnabled(tester), isFalse, reason: '未完成重输时不能提交');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submit.calls, isEmpty, reason: 'Enter 不能绕过未完成的识别失败');
    await stopVoice(tester);
  });

  testWidgets('重说成功只追加一次，原句不混入正文', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(find.text('没听懂这句，请重新说一次'), findsOneWidget);

    decide.intent = VoiceIntent.append;
    await speak(tester, '四点开会');

    expect(draftText(tester), '三点开会\n四点开会');
    expect(draftText(tester), isNot(contains('改成四点')));
    expect(find.text('没听懂这句，请重新说一次'), findsNothing, reason: '重说成功后结束重输');
    expect(decide.calls, 2);
    await stopVoice(tester);
  });

  testWidgets('决策服务失败如实提示，不假称没听懂', (tester) async {
    createVoice();
    decide.error = const VoiceApiException(VoiceErrorCategory.timeout);
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');

    expect(draftText(tester), '三点开会');
    expect(find.text('没听懂这句，请重新说一次'), findsNothing, reason: '服务故障不是用户表达不清');
    expect(find.textContaining('草稿未变'), findsWidgets);
    expect(submitEnabled(tester), isFalse);
    expect(submit.calls, isEmpty);
    await stopVoice(tester);
  });

  testWidgets('否定的/条件句不执行追加，要求完整重说', (tester) async {
    createVoice();
    decide.negated = VoiceEvidence.yes;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '如果下雨就加一句');

    expect(draftText(tester), '三点开会', reason: '否定/条件句不得当成追加');
    expect(find.textContaining('完整说一次'), findsOneWidget);
    await stopVoice(tester);
  });

  testWidgets('迟到的重复转写不会重复追加', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await speak(tester, '第一句');
    expect(draftText(tester), '第一句');
    expect(decide.calls, 1);

    // 没有在途 token 的重复结果（例如上一次响应已消费后的再次广播）。
    _deliverTranscript(voice, '第一句');
    await tester.pump();
    await tester.pump();

    expect(draftText(tester), '第一句', reason: '同一句不能追加两遍');
    expect(decide.calls, 1, reason: '重复结果不能再发起决策');
    await stopVoice(tester);
  });

  testWidgets('明确跳过只清除当前问题：草稿不变、不再请求决策', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');
    expect(decide.calls, 1);
    expect(submitEnabled(tester), isFalse);

    await speak(tester, '跳过这句');

    expect(draftText(tester), '三点开会', reason: '跳过不删已生效正文');
    expect(draftText(tester), isNot(contains('跳过这句')));
    expect(find.text('没听懂这句，请重新说一次'), findsNothing, reason: '问题已关闭');
    expect(find.text('已跳过这句，草稿未变'), findsOneWidget);
    expect(decide.calls, 1, reason: '控制短语不进入决策');
    expect(submitEnabled(tester), isTrue);
    await stopVoice(tester);
  });

  testWidgets('疑问/否定的跳过表达不误执行，按普通听写处理', (tester) async {
    createVoice();
    decide.intent = VoiceIntent.unknown;
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    await speak(tester, '改成四点');

    decide.intent = VoiceIntent.append;
    await speak(tester, '跳过这句吗？');
    expect(decide.calls, 2, reason: '疑问句不是下令');
    expect(draftText(tester), '三点开会\n跳过这句吗？');
    expect(find.text('已跳过这句，草稿未变'), findsNothing);
    await stopVoice(tester);
  });

  testWidgets('语音撤销：只回退最近一次语音追加，不阻塞后续提交', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '三点开会'));
    await startContinuous(tester);
    decide.intent = VoiceIntent.append;
    await speak(tester, '记得带电脑');
    expect(draftText(tester), '三点开会\n记得带电脑');

    decide.intent = VoiceIntent.undo;
    await speak(tester, '撤销');

    expect(draftText(tester), '三点开会');
    expect(find.text('已撤销上一句语音追加'), findsWidgets);
    expect(submitEnabled(tester), isTrue);
    await stopVoice(tester);
  });
}
