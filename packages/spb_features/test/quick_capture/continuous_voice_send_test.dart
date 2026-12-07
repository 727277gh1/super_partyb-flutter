import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

/// V3b：显式语音发送确认只复用既有提交事务；默认不开启时「发送」是正文。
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
  final calls = <String>[];
  final attempts = <SubmissionAttempt?>[];

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
    attempts.add(attempt);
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
  late SubmissionAttemptStore store;

  void createVoice() {
    store = SubmissionAttemptStore();
    source = _FakeSource();
    submit = _FakeSubmit();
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
    VoiceSendSettings? settings,
    VoiceprintEvidence Function()? voiceprint,
  }) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      submissionAccountId: () => 'user-a',
      submissionActive: () => true,
      submissionStore: store,
      voiceSendSettings: settings,
      voiceprintEvidence: voiceprint,
      initialText: '明天下午三点开会',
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

  Future<void> deliverUtterance(WidgetTester tester, String text) async {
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

  testWidgets('显式试用：严格「发送」撤销正文并只走一次既有提交事务', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(settings: const VoiceSendSettings(enabled: true)),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, ['明天下午三点开会']);
    expect(submit.attempts.single, isNotNull, reason: '必须认领 V3a 事务');
    expect(submit.calls, hasLength(1), reason: '确认不能重复提交');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
          .controller!
          .text,
      isEmpty,
      reason: '成功后清空的是已发送版本的草稿',
    );
    await stopVoice(tester);
  });

  testWidgets('未启用：普通听写中的「发送」只保留为正文', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, isEmpty, reason: '默认不得隐式发送');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
          .controller!
          .text,
      '明天下午三点开会\n发送',
    );
    await stopVoice(tester);
  });

  testWidgets('否定的发送句子按普通听写追加，不发送', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(settings: const VoiceSendSettings(enabled: true)),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '不发送');

    expect(submit.calls, isEmpty);
    expect(find.textContaining('明天下午三点开会'), findsOneWidget);
    await stopVoice(tester);
  });

  testWidgets('声纹证据未知：开启过滤时拒绝自动发送且不伪造匹配', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(
        settings: const VoiceSendSettings(
          enabled: true,
          voiceprintFilterEnabled: true,
        ),
        voiceprint: () => VoiceprintEvidence.unknown,
      ),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '发送');

    expect(submit.calls, isEmpty);
    expect(find.textContaining('声纹证据未知'), findsOneWidget);
    await stopVoice(tester);
  });

  testWidgets('旧一次性语音命令没有新增隐式发送', (tester) async {
    createVoice();
    await tester.pumpWidget(
      build(settings: const VoiceSendSettings(enabled: true)),
    );
    await startContinuous(tester);
    await deliverUtterance(tester, '打开设置');

    expect(submit.calls, isEmpty);
    expect(find.textContaining('打开设置'), findsWidgets);
    await stopVoice(tester);
  });
}
