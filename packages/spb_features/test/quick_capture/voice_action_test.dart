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

class _FakeTts implements SystemTts {
  _FakeTts(this.spoken);
  final List<String> spoken;

  @override
  Future<void> speak(String text) async => spoken.add(text);

  @override
  Future<void> stop() async {}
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
  VoiceUiActionPayload? remoteUiAction;
  VoiceUiClarificationPayload? remoteUiClarification;
  Completer<VoiceDecisionResponse>? hold;
  int calls = 0;
  final requests = <VoiceDecisionRequest>[];

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    requests.add(request);
    final held = hold;
    if (held != null) return held.future;
    return response(request);
  }

  VoiceDecisionResponse response(VoiceDecisionRequest request) {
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
    final uiAction = remoteUiAction;
    final uiClarification = remoteUiClarification;
    return VoiceDecisionResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      decisionId: 'vd-test',
      candidates: candidates,
      action: uiClarification != null
          ? VoiceDecisionAction.clarify
          : uiAction == null
          ? null
          : VoiceDecisionAction.uiAction,
      uiAction: uiAction,
      uiClarification: uiClarification,
      margin: sorted[0] - sorted[1],
      concentration: 0.8,
      negatedOrConditional: VoiceEvidence.no,
      compoundOrAmbiguous: VoiceEvidence.no,
      requiresClarification: uiClarification != null,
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

  Widget build({
    List<DroppedFile> initialFiles = const [],
    List<String>? spoken,
    VoiceHandsFreeDeliveryMode deliveryMode = VoiceHandsFreeDeliveryMode.voice,
  }) => MaterialApp(
    home: AssistantPage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      initialText: '明天下午三点开会。',
      initialFiles: initialFiles,
      handsFreeDeliveryMode: deliveryMode,
      handsFreeStatusTtsEnabled: spoken != null,
      systemTts: spoken == null ? null : _FakeTts(spoken),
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

  testWidgets('本地页面动作生效后念一句固定确认，不念附件名或草稿', (tester) async {
    createVoice();
    final spoken = <String>[];
    await tester.pumpWidget(
      build(
        spoken: spoken,
        initialFiles: [
          DroppedFile.fromBytes(name: 'a.txt', bytes: const [1]),
          DroppedFile.fromBytes(name: 'b.txt', bytes: const [2]),
        ],
      ),
    );
    await pumpFrames(tester);
    await startContinuous(tester);

    await speak(tester, '移除第二个附件');

    expect(spoken, contains('已移除附件'));
    expect(
      spoken.any((line) => line.contains('b.txt') || line.contains('开会')),
      isFalse,
      reason: '系统 TTS 只念固定短句，不念附件名、草稿或回复正文',
    );
    await stopVoice(tester);
  });

  testWidgets('说「暂停监听」直接暂停连续听写，不进入决策也不改草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    expect(voice.continuousMode, isTrue);

    await speak(tester, '暂停监听');

    expect(voice.continuousIdle, isTrue);
    expect(decide.calls, 0, reason: '本地动作不请求决策');
    expect(find.text('本地识别：暂停听写'), findsOneWidget);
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
    expect(find.text('本地识别：移除附件：第 2 个「b.txt」'), findsOneWidget);
    expect(find.text('已移除附件'), findsOneWidget);
    expect(find.byTooltip('已移除附件：b.txt'), findsOneWidget);
    expect(decide.calls, 0, reason: '本地动作不请求决策');
    expect(draftText(tester), '明天下午三点开会。');
    await stopVoice(tester);
  });

  testWidgets('服务端页面动作按请求快照选择附件，并在执行前复核新鲜快照', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        initialFiles: [
          DroppedFile.fromBytes(name: 'a.txt', bytes: const [1]),
          DroppedFile.fromBytes(name: 'b.txt', bytes: const [2]),
        ],
      ),
    );
    await pumpFrames(tester);
    await startContinuous(tester);

    decide.remoteUiAction = const VoiceUiActionPayload(
      action: 'attachment.remove',
      targetId: 'att:1',
      targetType: 'attachment',
    );
    await speak(tester, '把带报价的那个附件删掉');

    final request = decide.requests.single;
    expect(request.resolveAction, isTrue);
    expect(request.ui?.actions, contains('attachment.remove'));
    expect(request.ui?.entities['attachment']?.map((e) => e.id), [
      'att:0',
      'att:1',
    ]);
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('b.txt'), findsOneWidget);
    expect(find.text('远端识别：移除附件：第 2 个「b.txt」'), findsOneWidget);
    expect(find.textContaining('确认移除附件「b.txt」'), findsOneWidget);
    expect(draftText(tester), '明天下午三点开会。');

    await speak(tester, '确认');
    expect(find.text('本地识别：移除附件：第 2 个「b.txt」'), findsOneWidget);
    expect(find.text('b.txt'), findsNothing);
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('已移除附件'), findsOneWidget);
    expect(find.byTooltip('已移除附件：b.txt'), findsOneWidget);
    expect(decide.calls, 1, reason: '确认在本地处理，不再次请求决策');
    expect(draftText(tester), '明天下午三点开会。');
    await stopVoice(tester);
  });

  testWidgets('文字模式等待确认也在顶栏状态行显示需要你确认', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        deliveryMode: VoiceHandsFreeDeliveryMode.text,
        initialFiles: [
          DroppedFile.fromBytes(name: 'a.txt', bytes: const [1]),
          DroppedFile.fromBytes(name: 'b.txt', bytes: const [2]),
        ],
      ),
    );
    await pumpFrames(tester);
    await startContinuous(tester);

    decide.remoteUiAction = const VoiceUiActionPayload(
      action: 'attachment.remove',
      targetId: 'att:1',
      targetType: 'attachment',
    );
    await speak(tester, '把带报价的那个附件删掉');
    expect(find.textContaining('确认移除附件「b.txt」'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '需要你确认',
    );
    await stopVoice(tester);
  });

  testWidgets('服务端多候选澄清按序号补全，确认前不执行，取消不删除', (tester) async {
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
    await startContinuous(tester);

    decide.remoteUiClarification = const VoiceUiClarificationPayload(
      action: 'attachment.remove',
      targetType: 'attachment',
      candidateIds: ['att:1', 'att:2'],
    );
    await speak(tester, '把带报价的那个附件删掉');
    expect(decide.calls, 1);
    expect(find.textContaining('找到多个附件'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '需要选择',
    );
    expect(find.text('b.txt'), findsOneWidget);
    expect(find.text('c.txt'), findsOneWidget);
    expect(draftText(tester), '明天下午三点开会。');

    await speak(tester, '第二个');
    expect(find.textContaining('确认移除附件「b.txt」'), findsOneWidget);
    expect(find.text('b.txt'), findsOneWidget);

    await speak(tester, '取消');
    expect(find.text('b.txt'), findsOneWidget);
    expect(find.text('已取消选择'), findsOneWidget);
    expect(decide.calls, 1);

    await speak(tester, '把报价那个附件删掉');
    expect(decide.calls, 2);
    await speak(tester, '第二个');
    await speak(tester, '确认');
    expect(find.text('b.txt'), findsNothing);
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('c.txt'), findsOneWidget);
    expect(find.text('已移除附件'), findsOneWidget);
    expect(find.byTooltip('已移除附件：b.txt'), findsOneWidget);
    expect(draftText(tester), '明天下午三点开会。');
    await stopVoice(tester);
  });

  testWidgets('服务端页面动作响应迟到且目标已删除时不误删另一个附件', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        initialFiles: [
          DroppedFile.fromBytes(name: 'a.txt', bytes: const [1]),
          DroppedFile.fromBytes(name: 'b.txt', bytes: const [2]),
        ],
      ),
    );
    await pumpFrames(tester);
    await startContinuous(tester);

    decide.hold = Completer<VoiceDecisionResponse>();
    await speak(tester, '把刚才那个附件删掉');
    final request = decide.requests.single;
    final oldTarget = request.ui!.entities['attachment']!.first.id;

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('overlay-attachment-0')),
        matching: find.byIcon(Icons.close),
      ),
    );
    await pumpFrames(tester);
    expect(find.text('a.txt'), findsNothing);
    expect(find.text('b.txt'), findsOneWidget);

    decide.remoteUiAction = VoiceUiActionPayload(
      action: 'attachment.remove',
      targetId: oldTarget,
      targetType: 'attachment',
    );
    decide.hold!.complete(decide.response(request));
    await pumpFrames(tester);

    expect(find.text('b.txt'), findsOneWidget, reason: '目标已删除后不能按旧快照误删新首项');
    expect(find.textContaining('对象已变化'), findsOneWidget);
    expect(draftText(tester), '明天下午三点开会。');
    await stopVoice(tester);
  });

  testWidgets('说「撤销上一句」只撤销最近一次语音追加，不请求决策', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    await speak(tester, '记得带电脑');
    expect(decide.calls, 1);
    expect(
      find.byKey(const ValueKey('hands-free-local-voice-parse')),
      findsNothing,
    );
    expect(draftText(tester), '明天下午三点开会。\n记得带电脑');

    await speak(tester, '撤销上一句');

    expect(draftText(tester), '明天下午三点开会。');
    expect(find.text('已撤销'), findsWidgets);
    expect(find.byTooltip('已撤销上一句语音追加'), findsOneWidget);
    expect(decide.calls, 1, reason: '本地动作不请求决策');
    await stopVoice(tester);
  });
}
