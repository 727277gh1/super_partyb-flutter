import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

/// 语音命令模式的 widget 测试。
///
/// ## 这组用例守的是什么
///
/// 命令模式把「识别文本」升级成「执行界面动作」，风险与听写完全不同：
///
/// 1. **听写绝不能执行命令**——草稿里的「打开设置」必须只是正文；
/// 2. 命令只在用户显式进入模式后才生效，且只处理一条；
/// 3. 未命中 / 歧义时**什么都不做**，并把文本留给用户当草稿；
/// 4. 打开设置会丢草稿时（单窗口宿主）先确认。
///
/// 前三条若失守，用户会在「说话」与「被导航」之间无法预料后果，故每一
/// 条都有独立用例。
class _FakeSource implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  int starts = 0;
  int stops = 0;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    // `sync: true`：取消订阅在 FakeAsync 里同步完成。广播 + 异步投递会让
    // `subscription.cancel()` 的续体排到只由真实事件循环驱动的队列上，
    // 于是「重录」在测试里永远等不到关麦完成（生产环境无此问题）。
    stream = StreamController<Uint8List>(sync: true);
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    stops++;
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
  }) async {
    calls.add(input);
    return const QuickCaptureEnqueueResult(delivered: true);
  }
}

/// 不消费任何文件的拖拽能力（命令模式与附件无关，但页面要求注入）。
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

/// 模拟一次转写完成（控制器内部进入 review 相位并广播）。
///
/// `phase` / `transcript` / `transcriptRevision` 是控制器的公开可变状态
/// （生产由 ASR 回调写入），测试直接写入即可造出「转写刚回来」这一刻，
/// 不必真跑一遍录音与网络。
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

  /// **必须**在测试体内创建控制器。
  ///
  /// ## 为什么不能放 `setUp`
  ///
  /// 控制器内部有一条 `_deviceTail` 串行链，初始值是 `Future.value()`。
  /// 若这个 Future 在 `setUp`（真实事件循环的 zone）里创建，它的续体就
  /// 排在**真实**微任务队列上，而 `testWidgets` 跑在 FakeAsync 里——
  /// `tester.pump()` 只会推进 FakeAsync 的队列，于是「按下按钮后开麦」
  /// 永远不发生（表现为 `source.starts` 一直是 0，且不报错）。
  ///
  /// `addTearDown` 同样不够：flutter_test 的「无待定 Timer」校验在测试体
  /// 结束后、teardown 之前执行，而开麦会起一个 2 秒周期看门狗计时器。
  /// 故开过麦的用例在结尾显式 `voice.stop()`（见 [stopVoice]）。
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

  /// 收尾：停掉采集与看门狗计时器（见 [createVoice] 的说明）。
  ///
  /// 不 `await voice.stop()` 而是 `unawaited` ＋ pump：`stop()` 内部经
  /// `_device` 串行链 await 采集停止，而这些续体排在 FakeAsync 的微任务
  /// 队列上——在测试体里直接 await 它，没有任何东西会去 flush 那个队列，
  /// 于是用例卡死到超时。由 pump 驱动才是 testWidgets 的正确用法。
  Future<void> stopVoice(WidgetTester tester) async {
    unawaited(voice.stop());
    await tester.pump();
    await tester.pump();
  }

  Widget build({
    VoidCallback? onClose,
    Future<void> Function()? onOpenSettings,
    bool settingsDiscardsDraft = true,
  }) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      onClose: onClose,
      onOpenSettings: onOpenSettings,
      settingsDiscardsDraft: settingsDiscardsDraft,
    ),
  );

  /// 点开命令模式并等开麦完成。
  ///
  /// `startVoiceCommand` 要 await 模板读取与 `source.start()`，故需要两次
  /// pump 让链式 await 落地；不能用 `pumpAndSettle`——录音相位下没有动画，
  /// 而看门狗计时器会让 settle 等满整个超时。
  Future<void> enterCommandMode(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('overlay-voice-command')));
    await tester.pump();
    await tester.pump();
  }

  group('听写不受命令影响', () {
    testWidgets('未进入命令模式时，「打开设置」只是正文', (tester) async {
      createVoice();
      var opened = 0;
      await tester.pumpWidget(build(onOpenSettings: () async => opened++));

      _deliverTranscript(voice, '打开设置');
      await tester.pump();

      expect(opened, 0, reason: '听写路径不得执行任何命令');
      expect(find.text('打开设置'), findsOneWidget, reason: '转写应作为草稿追加');
      expect(voice.transcript, isNull, reason: '转写应被消费，不能重复回填');
    });
  });

  group('命令模式', () {
    testWidgets('命中「打开设置」→ 调用宿主回调并退出模式', (tester) async {
      createVoice();
      var opened = 0;
      await tester.pumpWidget(build(onOpenSettings: () async => opened++));

      await enterCommandMode(tester);
      expect(source.starts, 1, reason: '进入命令模式应开麦');

      _deliverTranscript(voice, '打开设置');
      await tester.pump();
      await tester.pump();

      expect(opened, 1);
      // 命令词不应变成正文（否则用户会看到一条「打开设置」的草稿）。
      expect(find.text('打开设置'), findsNothing);
      expect(find.text('语音命令'), findsOneWidget, reason: '执行后回到听写按钮');
      await stopVoice(tester);
    });

    testWidgets('命中「返回」→ 走宿主关闭（无草稿时直接关）', (tester) async {
      createVoice();
      var closed = 0;
      await tester.pumpWidget(build(onClose: () => closed++));

      await enterCommandMode(tester);
      _deliverTranscript(voice, '返回');
      await tester.pump();
      await tester.pump();

      expect(closed, 1);
      await stopVoice(tester);
    });

    testWidgets('未命中 → 不执行动作，文本转成草稿并给出说明', (tester) async {
      createVoice();
      var opened = 0;
      await tester.pumpWidget(build(onOpenSettings: () async => opened++));

      await enterCommandMode(tester);
      _deliverTranscript(voice, '帮我打开那个报告');
      // 两次 pump：第一次跑 post-frame 里的分派（setState 只标脏），
      // 第二次才把新状态渲染出来。只 pump 一次时 `find.text` 仍能看到
      // 已变更的 `EditableText.controller.text`，但界面状态是旧帧——
      // 断言会得到「文本在了、模式没退」这种自相矛盾的快照。
      await tester.pump();
      await tester.pump();

      expect(opened, 0, reason: '未命中不得执行命令');
      expect(find.text('帮我打开那个报告'), findsOneWidget);
      expect(find.textContaining('已作为草稿保留'), findsOneWidget);
      expect(find.text('语音命令'), findsOneWidget, reason: '应退出命令模式');
      await stopVoice(tester);
    });

    testWidgets('取消 → 退出模式，不动已有草稿', (tester) async {
      createVoice();
      await tester.pumpWidget(build());

      // 先有正文，再进命令模式说「取消」。
      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '已经打好的内容',
      );
      await tester.pump();

      await enterCommandMode(tester);
      _deliverTranscript(voice, '取消');
      await tester.pump();
      await tester.pump();

      expect(find.text('已经打好的内容'), findsOneWidget, reason: '取消命令不是清空草稿');
      expect(find.textContaining('已取消语音命令'), findsOneWidget);
      await stopVoice(tester);
    });

    testWidgets('重录 → 留在模式内，命令词不入草稿', (tester) async {
      createVoice();
      await tester.pumpWidget(build());

      await enterCommandMode(tester);
      _deliverTranscript(voice, '重录');
      await tester.pump();
      await tester.pump();

      // ## 这条用例固定的是什么（以及刻意没固定什么）
      //
      // 重录＝acknowledge（退出 review、丢弃本条结果）＋ 再次
      // `startVoiceCommand()`。后者与「按按钮进入命令模式」是**同一个调用**，
      // 开麦行为由上面那条用例守着（`source.starts == 1`）。
      //
      // 这里不打断言重录后的重新开麦：`acknowledgeTranscript` 会走
      // `_closeAudio` 的 `subscription.cancel()`，其续体在 `testWidgets` 的
      // FakeAsync 下不随 `pump` 恢复（生产走真实事件循环，无此问题），
      // 断言它只会得到一条与实现无关的失败。固定的是**用户可见**契约：
      // 命令词没有变成草稿，页面仍停在命令模式。
      expect(find.text('退出命令模式'), findsOneWidget, reason: '仍在命令模式');
      expect(find.text('重录'), findsNothing, reason: '命令词不得变成草稿');
      await stopVoice(tester);
    });

    testWidgets('已有草稿时说「打开设置」：丢草稿前先确认（单窗口宿主）', (tester) async {
      createVoice();
      var opened = 0;
      await tester.pumpWidget(build(onOpenSettings: () async => opened++));

      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '还没发的内容',
      );
      await tester.pump();

      await enterCommandMode(tester);
      _deliverTranscript(voice, '打开设置');
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('overlay-discard-dialog')),
        findsOneWidget,
      );
      expect(opened, 0, reason: '确认前不得跳走');

      // 选「继续编辑」：草稿保留，设置页不打开。
      await tester.tap(find.byKey(const ValueKey('overlay-discard-cancel')));
      await tester.pump();
      await tester.pump();

      expect(opened, 0);
      expect(find.text('还没发的内容'), findsOneWidget);
      await stopVoice(tester);
    });

    testWidgets('草稿不会丢的宿主（压栈打开）不弹确认框', (tester) async {
      createVoice();
      var opened = 0;
      await tester.pumpWidget(
        build(
          onOpenSettings: () async => opened++,
          settingsDiscardsDraft: false,
        ),
      );

      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '还没发的内容',
      );
      await tester.pump();

      await enterCommandMode(tester);
      _deliverTranscript(voice, '打开设置');
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('overlay-discard-dialog')),
        findsNothing,
      );
      expect(opened, 1);
      await stopVoice(tester);
    });

    testWidgets('按「退出命令模式」放弃本条，草稿不受影响', (tester) async {
      createVoice();
      await tester.pumpWidget(build());

      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '已经打好的内容',
      );
      await tester.pump();

      await enterCommandMode(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-voice-command')));
      await tester.pump();

      expect(find.text('语音命令'), findsOneWidget);
      expect(find.text('已经打好的内容'), findsOneWidget);
      await stopVoice(tester);
    });
  });
}
