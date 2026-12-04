import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

class _UnusedAudio implements PcmAudioSource {
  @override
  Future<Stream<Uint8List>> start() async => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

class _Activation extends VoiceActivationController {
  _Activation()
    : super(
        source: _UnusedAudio(),
        loadTemplates: () async => null,
        saveTemplates: (_) async {},
        transcribe: (_) async => '',
        onWake: () async {},
      );

  int enrollments = 0;
  @override
  Future<void> enroll() async {
    enrollments++;
  }

  void receive(String text) {
    transcript = text;
    transcriptRevision++;
    phase = VoiceActivationPhase.review;
    notifyListeners();
  }

  void recording() {
    phase = VoiceActivationPhase.recording;
    notifyListeners();
  }
}

void main() {
  testWidgets('设置解释本地模板与后端转写，未录满时不能开启监听', (tester) async {
    final activation = _Activation();
    await activation.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettingsCard(controller: activation),
          ),
        ),
      ),
    );
    expect(find.text('语音唤醒（实验功能）'), findsOneWidget);
    expect(find.textContaining('已录制 0 / 5'), findsOneWidget);
    final toggle = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('voice-enable')),
    );
    expect(toggle.value, isFalse);
    expect(toggle.onChanged, isNull);
    await tester.tap(find.byKey(const ValueKey('voice-enroll')));
    expect(activation.enrollments, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('转写追加到已有草稿，每次只消费一次，必须主动发送', (tester) async {
    final activation = _Activation();
    var submits = 0;
    Widget page() => MaterialApp(
      home: OverlayQuickCapturePage(
        initialText: '已有草稿',
        voiceActivation: activation,
        dragDrop: const NoopDragDropCapability(),
        submit:
            ({required input, required attachments, onUploadProgress}) async {
              submits++;
              return const QuickCaptureEnqueueResult(delivered: true);
            },
      ),
    );
    await tester.pumpWidget(page());
    activation.receive('第一句');
    await tester.pumpAndSettle();
    TextField input() =>
        tester.widget<TextField>(find.byKey(const ValueKey('overlay-input')));
    expect(input().controller!.text, '已有草稿\n第一句');
    expect(activation.transcript, isNull);
    expect(submits, 0);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(input().controller!.text, '已有草稿\n第一句');
    activation.receive('第二句');
    await tester.pumpAndSettle();
    expect(input().controller!.text, '已有草稿\n第一句\n第二句');
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    expect(submits, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('发送旧草稿期间完成的新转写留在输入窗，不自动关窗或发送', (tester) async {
    final activation = _Activation();
    final delivery = Completer<QuickCaptureEnqueueResult>();
    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: OverlayQuickCapturePage(
          initialText: '正在发送的旧草稿',
          voiceActivation: activation,
          dragDrop: const NoopDragDropCapability(),
          onClose: () {
            closed = true;
          },
          submit: ({required input, required attachments, onUploadProgress}) =>
              delivery.future,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pump();
    activation.receive('刚说的新指令');
    await tester.pump();
    delivery.complete(const QuickCaptureEnqueueResult(delivered: true));
    await tester.pumpAndSettle();
    expect(closed, isFalse);
    final input = tester.widget<TextField>(
      find.byKey(const ValueKey('overlay-input')),
    );
    expect(input.controller!.text, '刚说的新指令');
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('页面晚挂载仍接住转写；指令录音中禁止提交旧草稿', (tester) async {
    final activation = _Activation()..receive('页面打开前完成的结果');
    await tester.pumpWidget(
      MaterialApp(
        home: OverlayQuickCapturePage(
          voiceActivation: activation,
          dragDrop: const NoopDragDropCapability(),
          submit: ({
            required input,
            required attachments,
            onUploadProgress,
          }) async => const QuickCaptureEnqueueResult(delivered: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final input = tester.widget<TextField>(
      find.byKey(const ValueKey('overlay-input')),
    );
    expect(input.controller!.text, '页面打开前完成的结果');
    activation.recording();
    await tester.pumpAndSettle();
    final submit = tester.widget<FilledButton>(
      find.byKey(const ValueKey('overlay-submit')),
    );
    expect(submit.onPressed, isNull);
    expect(find.text('结束并转写'), findsOneWidget);
    await tester.tap(find.text('取消本次录音'));
    await tester.pumpAndSettle();
    expect(input.controller!.text, '页面打开前完成的结果');
    expect(activation.phase, VoiceActivationPhase.off);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });
}
