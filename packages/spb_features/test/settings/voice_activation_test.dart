import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  testWidgets('首次进入显示固定唤醒词，开启监听直接准备模型', (tester) async {
    var opens = 0;
    final activation = VoiceActivationController(
      source: _UnusedAudio(),
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      openFixedWakeDetector: () async {
        opens++;
        throw StateError('设备模型不可用');
      },
    );
    await activation.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettings(controller: activation),
          ),
        ),
      ),
    );
    expect(opens, 0);
    expect(find.textContaining('说「你好乙方」'), findsOneWidget);
    expect(find.text('录制自定义唤醒词'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('voice-enable')));
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(activation.phase, VoiceActivationPhase.error);
    expect(find.byKey(const ValueKey('voice-enroll')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('未录满时打开监听只展开录制引导，不自动开麦', (tester) async {
    final activation = _Activation();
    await activation.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettings(controller: activation),
          ),
        ),
      ),
    );
    expect(find.text('语音唤醒（实验功能）'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('voice-microphone-route-help')),
      findsOneWidget,
    );
    expect(find.textContaining('不保证一定使用耳机麦克风'), findsOneWidget);
    final toggle = find.byKey(const ValueKey('voice-enable'));
    final enroll = find.byKey(const ValueKey('voice-enroll'));
    expect(enroll, findsNothing);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(activation.enrollments, 0);
    expect(find.textContaining('已录制 0 / 5'), findsOneWidget);
    await tester.tap(enroll);
    expect(activation.enrollments, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('旧版声纹参考在设置页提示重新注册', (tester) async {
    final reference = List.generate(
      speakerEmbeddingDim,
      (i) => i == 0 ? 1.0 : 0.0,
    );
    final oldProfile = jsonEncode({
      'version': 2,
      'model': 'eres2net-base-cn-v1',
      'reference': reference,
      'wake': List.generate(
        3,
        (_) => {
          'version': 2,
          'frames': List.generate(20, (_) => List.filled(13, 0.0)),
        },
      ),
      'preferSpeaker': false,
    });
    final activation = VoiceActivationController(
      source: _UnusedAudio(),
      loadTemplates: () async => oldProfile,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      speakerExtractor: (_) async => reference,
    );
    await activation.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettings(controller: activation),
          ),
        ),
      ),
    );
    expect(activation.speakerReferenceStale, isTrue);
    expect(
      find.byKey(const ValueKey('voice-speaker-reference-warning')),
      findsOneWidget,
    );
    expect(find.textContaining('旧版采集处理'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('播报关麦开关保存选择，回复期间禁止切换', (tester) async {
    final saved = <bool>[];
    final activation = VoiceActivationController(
      source: _UnusedAudio(),
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      loadMuteDuringPlayback: () async => false,
      saveMuteDuringPlayback: (value) async => saved.add(value),
    );
    addTearDown(activation.dispose);
    await activation.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettings(controller: activation),
          ),
        ),
      ),
    );
    final tile = find.widgetWithText(SwitchListTile, '助手播报时关闭麦克风');
    await tester.ensureVisible(tile);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(saved, [true]);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await activation.suspendForReply();
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).onChanged, isNull);
    await activation.stopReplyMonitoring();
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).onChanged, isNotNull);
  });

  testWidgets('回前台自动恢复监听开关只在移动端出现，默认关且可切换', (tester) async {
    final saved = <bool>[];
    final activation = VoiceActivationController(
      source: _UnusedAudio(),
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      foregroundOnly: true,
      loadAutoResume: () async => false,
      saveAutoResume: (value) async {
        saved.add(value);
      },
    );
    await activation.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettings(controller: activation),
          ),
        ),
      ),
    );
    final toggle = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('voice-resume-on-foreground')),
    );
    expect(toggle.value, isFalse);
    await tester.tap(find.byKey(const ValueKey('voice-resume-on-foreground')));
    await tester.pumpAndSettle();
    expect(saved, [true]);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('voice-resume-on-foreground')),
          )
          .value,
      isTrue,
    );
    // 快捷入口的说明只对移动端有意义：桌面端没有长按图标/桌面小组件。
    expect(find.byKey(const ValueKey('voice-entry-help')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('桌面端不展示移动端专属的回前台恢复开关', (tester) async {
    final activation = _Activation();
    await activation.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettings(controller: activation),
          ),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('voice-resume-on-foreground')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('voice-foreground-help')), findsNothing);
    expect(find.byKey(const ValueKey('voice-entry-help')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
  });

  testWidgets('排查面板按需显示数值，可复制且不包含转写正文', (tester) async {
    final activation = _Activation();
    await activation.initialize();
    activation.receive('private-transcript-not-for-diagnostics');
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VoiceActivationSettings(controller: activation),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('voice-diagnostic-report')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('voice-diagnostics')));
    expect(find.byKey(const ValueKey('voice-sensitivity')), findsNothing);
    await tester.tap(find.text('唤醒没反应？'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('voice-sensitivity')), findsOneWidget);
    final sensitivity = tester.widget<Slider>(
      find.byKey(const ValueKey('voice-sensitivity')),
    );
    expect(sensitivity.min, 0.02);
    expect(sensitivity.max, 0.40);
    expect(sensitivity.value, 0.25);
    expect(find.text('匹配灵敏度：0.25'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('voice-diagnostic-report')),
      findsOneWidget,
    );
    expect(find.textContaining('有效帧：'), findsOneWidget);
    final copy = find.byKey(const ValueKey('voice-copy-diagnostics'));
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pump();
    expect(copied, contains('语音唤醒诊断 v1'));
    expect(copied, contains('能量门槛'));
    expect(copied, isNot(contains('private-transcript-not-for-diagnostics')));
    expect(find.text('已复制唤醒诊断'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    activation.dispose();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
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
            ({
              required input,
              required attachments,
              onUploadProgress,
              SubmissionAttempt? attempt,
              bool Function()? canEnqueue,
            }) async {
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
          submit: ({
            required input,
            required attachments,
            onUploadProgress,
            SubmissionAttempt? attempt,
            bool Function()? canEnqueue,
          }) => delivery.future,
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
            SubmissionAttempt? attempt,
            bool Function()? canEnqueue,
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
