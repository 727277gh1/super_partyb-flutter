import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

/// 连续听写（V1）的页面用例。
///
/// 守的是四条：
/// 1. 默认关闭，必须显式点「连续听写」才开麦；
/// 2. 每句转写只追加一次，多句按顺序拼接且采集流不重开；
/// 3. 暂停/继续保留草稿；
/// 4. 转写期间界面显示「正在转写」，绝不宣称「正在听」。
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

/// 模拟「转写结果刚回来」：与 overlay_voice_command_test 同一手法，直接写
/// 控制器的公开状态并广播，不真跑录音与网络。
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

  void createVoice() {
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

  Widget build() => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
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

  /// 进入「正在转写」并回填一条结果。
  Future<void> deliverUtterance(WidgetTester tester, String text) async {
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    await tester.pump();
    _deliverTranscript(voice, text);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('默认关闭：不点「连续听写」就不开麦、不追加', (tester) async {
    createVoice();
    await tester.pumpWidget(build());

    expect(source.starts, 0, reason: '页面挂载不得自动开麦');
    expect(find.text('连续听写'), findsOneWidget);
    expect(find.text('结束连续听写'), findsNothing);

    // 即便控制器送来转写（例如唤醒监听），未开启连续模式也按旧听写路径处理。
    _deliverTranscript(voice, '普通听写');
    await tester.pump();
    expect(find.text('普通听写'), findsOneWidget);
    expect(source.starts, 0);
    await stopVoice(tester);
  });

  testWidgets('空转写提示没听清，保留草稿并能继续下一句', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await deliverUtterance(tester, '已有草稿');
    await deliverUtterance(tester, '');
    expect(find.text('已有草稿'), findsOneWidget);
    expect(find.text('没有听清这一句，请重说'), findsWidgets);
    expect(voice.phase, VoiceActivationPhase.listening);
    expect(voice.transcript, isNull);
    expect(voice.canRetry, isFalse);
    expect(submit.calls, isEmpty);
    await deliverUtterance(tester, '下一句');
    expect(find.text('已有草稿\n下一句'), findsOneWidget);
    expect(source.starts, 1);
    await stopVoice(tester);
  });

  testWidgets('显式开始：开麦一次，逐句转写按顺序追加且只追加一次', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    expect(source.starts, 1, reason: '点「连续听写」应开麦');
    expect(find.text('结束连续听写'), findsOneWidget);
    expect(find.text('正在听…'), findsOneWidget);
    expect(voice.continuousMode, isTrue);

    await deliverUtterance(tester, '第一句');
    expect(find.text('第一句'), findsOneWidget);
    expect(voice.transcript, isNull, reason: '结果必须被消费，不能重复追加');
    expect(find.text('正在听…'), findsOneWidget, reason: '回填后继续听');

    await deliverUtterance(tester, '第二句');
    expect(find.text('第一句\n第二句'), findsOneWidget);
    expect(source.starts, 1, reason: '多句只开一次采集流');
    await stopVoice(tester);
  });

  testWidgets('转写期间显示「正在转写」，不显示「正在听」', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    await tester.pump();

    expect(find.text('正在转写…'), findsOneWidget);
    expect(find.text('正在听…'), findsNothing);
    expect(find.text('正在听…（说完停顿即可）'), findsNothing);
    await stopVoice(tester);
  });

  testWidgets('连续听写时输入框不再显示「说点什么…」', (tester) async {
    createVoice();
    await tester.pumpWidget(build());

    TextField field() =>
        tester.widget<TextField>(find.byKey(const ValueKey('overlay-input')));
    expect(field().decoration?.hintText, isNotNull, reason: '默认态要邀请用户打字');

    await startContinuous(tester);
    expect(
      field().decoration?.hintText,
      isNull,
      reason: '麦克风正在听时，框里再写「说点什么…」会让人以为必须手动输入',
    );
    await stopVoice(tester);
  });

  testWidgets('暂停 / 继续：草稿保留，恢复后重新开麦', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await deliverUtterance(tester, '还没发的内容');

    await tester.tap(find.byKey(const ValueKey('overlay-continuous-pause')));
    await tester.pump();
    await tester.pump();

    expect(find.text('已暂停（草稿已保留）'), findsOneWidget);
    expect(find.text('还没发的内容'), findsOneWidget, reason: '暂停不清草稿');
    expect(find.text('继续'), findsOneWidget);
    expect(voice.phase, VoiceActivationPhase.paused);

    await tester.tap(find.byKey(const ValueKey('overlay-continuous-pause')));
    await tester.pump();
    await tester.pump();

    expect(find.text('正在听…'), findsOneWidget);
    expect(source.starts, 2, reason: '恢复需要重新开流');
    await stopVoice(tester);
  });

  testWidgets('撤销只回退语音追加，并可重复撤销', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await deliverUtterance(tester, '一句');
    await deliverUtterance(tester, '二句');
    expect(find.text('一句\n二句'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('overlay-continuous-undo')));
    await tester.pump();
    expect(find.text('一句'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('overlay-continuous-undo')));
    await tester.pump();
    expect(find.text('一句'), findsNothing, reason: '第二次撤销回退到空草稿');
    expect(find.textContaining('已撤销上一句'), findsWidgets);

    expect(
      tester
          .widget<TextButton>(
            find.byKey(const ValueKey('overlay-continuous-undo')),
          )
          .onPressed,
      isNull,
    );
    await stopVoice(tester);
  });

  testWidgets('控制器空闲暂停：界面同步显示已暂停，不冒充正在听', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);

    // 平台在 30 秒空闲后自行暂停并置 continuousIdle。
    voice
      ..phase = VoiceActivationPhase.paused
      ..error = '长时间没有说话，已暂停；草稿已保留'
      ..notifyListeners();
    // 直接改 phase 不会走 pauseContinuous，需同步 controller 的 idle 标记：
    // 用真实的 pauseContinuous 才能同时置位。
    await tester.pump();
    await voice.pauseContinuous();
    await tester.pump();
    await tester.pump();

    expect(find.text('已暂停（草稿已保留）'), findsOneWidget);
    expect(find.text('正在听…'), findsNothing);
    await stopVoice(tester);
  });

  testWidgets('结束连续听写：释放采集但保留草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build());
    await startContinuous(tester);
    await deliverUtterance(tester, '保留我');

    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pump();
    await tester.pump();

    expect(find.text('连续听写'), findsOneWidget);
    expect(find.text('保留我'), findsOneWidget);
    expect(voice.continuousMode, isFalse);
    await stopVoice(tester);
  });
}
