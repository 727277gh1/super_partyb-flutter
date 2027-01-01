import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

class _Source implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  bool fail = false;
  @override
  Future<Stream<Uint8List>> start() async {
    if (fail) throw StateError('device unavailable');
    stream = StreamController<Uint8List>(sync: true, onCancel: () async {});
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    final previous = stream;
    stream = null;
    unawaited(previous?.close());
  }

  @override
  Future<void> dispose() => stop();
}

class _Player extends MediaPlayback {
  @override
  bool playing = false;
  @override
  bool completed = false;
  @override
  bool get buffering => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 10);
  @override
  double get rate => 1;
  @override
  String? get error => null;
  @override
  Future<void> open(String path) async {
    playing = true;
    completed = false;
  }

  @override
  Future<void> play() async {
    playing = true;
  }

  @override
  Future<void> pause() async {
    playing = false;
  }

  @override
  Future<void> stop() async {
    playing = false;
    completed = false;
  }

  @override
  Future<void> seek(Duration value) async {}
  @override
  Future<void> setRate(double value) async {}
  @override
  Widget buildVideo() => const SizedBox.shrink();
  @override
  Future<void> close() => stop();
  void finish() {
    playing = false;
    completed = true;
    notifyListeners();
  }
}

class _Reply extends QuickCaptureVoiceReply {
  _Reply()
    : super(
        api: ChatApi(Dio()),
        userId: 'u',
        frames: const Stream.empty(),
        ensureConnected: () async {},
      );
  final result = Completer<QuickCaptureVoiceReplyResult>();
  bool stopped = false;
  @override
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
    void Function(List<ReplyStep>)? onSteps,
    void Function(String)? onReplyText,
    void Function(String)? onReplyDelta,
    void Function(List<AgentFileItem> prefix)? onNarration,
    void Function(List<AgentFileItem> prefix)? onAudio,
  }) => result.future;
  @override
  void dispose() {
    stopped = true;
    super.dispose();
  }
}

class _Drop implements DragDropCapability {
  @override
  bool get isSupported => false;
  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile>) onFiles,
    void Function(bool)? onHoverChanged,
  }) => child;
}

class _Layout {
  _Layout(this.tester);
  final WidgetTester tester;
  final source = _Source();
  late final voice = VoiceActivationController(
    source: source,
    loadTemplates: () async => null,
    saveTemplates: (_) async {},
    transcribe: (_) async => '',
    onWake: () async {},
  );
  final reply = _Reply();
  final players = <_Player>[];
  int sent = 0;
  int closed = 0;
  Future<void> pump() async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(tester.takeException(), isNull);
  }

  Future<void> mount(
    Size size, {
    double scale = 1,
    double keyboard = 0,
    bool fit = false,
    String? initialText,
    List<DroppedFile> initialFiles = const [],
    TargetPlatform? platform,
  }) async {
    tester.view.devicePixelRatio = 1;
    await tester.binding.setSurfaceSize(size);
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    await tester.pumpWidget(
      MaterialApp(
        theme: platform == null ? null : ThemeData(platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: AssistantPage(
          autoStartVoice: true,
          initialText:
              initialText ?? List.filled(24, '大字草稿：需要保留并手动编辑的内容。').join('\n'),
          initialFiles: initialFiles,
          voiceActivation: voice,
          dragDrop: _Drop(),
          onContentHeight: fit ? (_) {} : null,
          submit:
              ({
                required input,
                required attachments,
                onUploadProgress,
                attempt,
                canEnqueue,
              }) async {
                sent++;
                return const QuickCaptureEnqueueResult(delivered: true);
              },
          submissionStore: SubmissionAttemptStore(
            requestIdFactory: () => 'layout',
          ),
          submissionAccountId: () => 'u',
          handsFreeTtsEnabled: true,
          createVoiceReply: () => reply,
          loadVoiceReplyMedia: (f, _) async => f.fileName,
          createVoiceReplyPlayer: () {
            final p = _Player();
            players.add(p);
            return p;
          },
          onClose: () {
            closed++;
          },
        ),
      ),
    );
    await pump();
    if (platform == null) {
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
            .focusNode!
            .hasFocus,
        isFalse,
      );
    }
  }

  Future<void> tap(String key) async {
    final target = find.byKey(ValueKey(key));
    tester
        .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
        .focusNode!
        .unfocus();
    await pump();
    await tester.ensureVisible(target);
    await pump();
    final size = tester.getSize(target);
    expect(size.height, greaterThanOrEqualTo(48));
    expect(size.width, greaterThanOrEqualTo(48));
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await pump();
  }

  void respond() => reply.result.complete(
    QuickCaptureVoiceReplyResult(
      text: List.filled(40, '这是很长的回复正文，仍应能滚动到播放和恢复操作。').join('\n'),
      audio: [
        for (var i = 1; i <= 2; i++)
          AgentFileItem(
            id: 'a$i',
            createdAt: DateTime.utc(2026),
            relativePath: 'reports/tts/t/speech_t_$i.mp3',
            fileName: 'speech_t_$i.mp3',
            displayName: '很长的回复语音名称，分段仍然清晰可见 $i',
            action: 'created',
            ufsFileId: 'u$i',
            ttsKind: TtsStreamKind.reply,
          ),
      ],
      ttsStatus: QuickCaptureTtsStatus.completed,
    ),
  );
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await pump();
    voice.dispose();
    await tester.pump();
    tester.view.resetViewInsets();
    tester.view.resetDevicePixelRatio();
    await tester.binding.setSurfaceSize(null);
  }
}

void main() {
  for (final scenario in [
    (size: const Size(360, 640), scale: 1.0, keyboard: 0.0),
    (size: const Size(640, 360), scale: 1.0, keyboard: 0.0),
    (size: const Size(360, 640), scale: 1.0, keyboard: 280.0),
    (size: const Size(640, 360), scale: 2.0, keyboard: 120.0),
    (size: const Size(360, 640), scale: 3.0, keyboard: 0.0),
  ]) {
    testWidgets('$scenario 慢转写时等待提示与取消本句可用', (tester) async {
      final f = _Layout(tester);
      await f.mount(
        scenario.size,
        scale: scenario.scale,
        keyboard: scenario.keyboard,
      );
      f.voice
        ..phase = VoiceActivationPhase.transcribing
        ..notifyListeners();
      await f.pump();
      for (var i = 0; i < 6; i++) {
        f.source.stream!.add(Uint8List(640));
        await tester.pump(const Duration(seconds: 2));
      }
      expect(find.textContaining('已等 12 秒'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('hands-free-scroll'))).height,
        greaterThan(0),
      );
      await f.tap('hands-free-cancel-transcription');
      expect(f.voice.phase, VoiceActivationPhase.listening);
      expect(find.textContaining('已等'), findsNothing);
      await f.close();
    });

    testWidgets('$scenario 长草稿/正文/两段TTS可滚动，关闭/发送/重播/恢复可执行', (tester) async {
      final f = _Layout(tester);
      await f.mount(
        scenario.size,
        scale: scenario.scale,
        keyboard: scenario.keyboard,
      );
      await f.tap('hands-free-close');
      expect(find.text('丢弃这次的输入？'), findsOneWidget);
      await tester.tap(find.text('继续编辑'));
      await tester.pumpAndSettle();
      expect(f.closed, 0);
      final input = find.byKey(const ValueKey('overlay-input'));
      await tester.ensureVisible(input);
      await f.pump();
      final inputRect = tester.getRect(input);
      final viewport = tester.getRect(
        find.byKey(const ValueKey('hands-free-scroll')),
      );
      expect(inputRect.top, greaterThanOrEqualTo(viewport.bottom));
      expect(input.hitTestable(), findsOneWidget);
      await tester.tap(input);
      await f.pump();
      expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      await tester.enterText(input, '手动编辑后发送');
      await f.pump();
      await f.tap('overlay-submit');
      expect(
        f.sent,
        1,
        reason:
            'status=${tester.widget<Text>(find.byKey(const ValueKey("hands-free-status"))).data} feedback=${find.byKey(const ValueKey("hands-free-feedback")).evaluate().map((e) => (e.widget as Text).data).toList()}',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('hands-free-status')))
            .data,
        '正在思考',
        reason: '语音模式主状态只说状态；口令说明不再常驻',
      );
      expect(find.textContaining('只听口令'), findsNothing);
      expect(
        find.byKey(const ValueKey('hands-free-utterance')),
        findsNothing,
        reason: '语音模式预览只留回复，用户那句在详情里',
      );
      f.respond();
      await f.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('hands-free-status')))
            .data,
        '正在回答',
      );
      expect(
        find.byKey(const ValueKey('hands-free-skip-playback')).hitTestable(),
        findsOneWidget,
      );
      await f.tap('hands-free-replay-reply');
      await f.tap('media-play-pause');
      expect(find.textContaining('播放已暂停或设备被占用'), findsWidgets);
      await f.tap('overlay-continuous-voice');
      expect(f.source.stream, isNotNull);
      f.source.fail = true;
      await f.tap('hands-free-replay-reply');
      expect(find.textContaining('无法开启播报监听'), findsWidgets);
      f.source.fail = false;
      await f.tap('overlay-continuous-voice');
      expect(f.source.stream, isNotNull);
      await f.tap('hands-free-replay-reply');
      f.players.last.finish();
      await f.pump();
      f.players.last.finish();
      await f.pump();
      expect(find.text('请说'), findsOneWidget);
      expect(f.source.stream, isNotNull);
      await f.tap('overlay-continuous-voice');
      expect(f.source.stream, isNull);
      await f.tap('hands-free-end-capture');
      await f.tap('hands-free-replay-reply');
      f.players.last.finish();
      await f.pump();
      f.players.last.finish();
      await f.pump();
      expect(find.text('播放已完成，采集已停止'), findsOneWidget);
      expect(f.source.stream, isNull);
      await f.tap('hands-free-close');
      expect(f.closed, 1);
      expect(f.sent, 1);
      await f.close();
    });
  }

  testWidgets('横屏主区两栅、矮屏缩头像', (tester) async {
    final landscape = _Layout(tester);
    await landscape.mount(const Size(640, 360));
    final avatar = find.byKey(const ValueKey('hands-free-agent-avatar'));
    final status = find.byKey(const ValueKey('hands-free-status'));
    expect(
      tester.getSize(avatar),
      const Size(96, 96),
      reason: '横屏 360 高时收一档到 96',
    );
    expect(
      tester.getRect(avatar).right,
      lessThanOrEqualTo(tester.getRect(status).left),
      reason: '横屏头像在左、状态在右，不再竖着堆',
    );
    await landscape.close();

    final compact = _Layout(tester);
    await compact.mount(const Size(360, 640), scale: 3);
    expect(
      tester.getSize(find.byKey(const ValueKey('hands-free-agent-avatar'))),
      const Size(96, 96),
      reason: '矮屏/大字号下大头像收小，把首屏让给状态与正文',
    );
    await compact.close();
  });

  testWidgets('横屏大字体停止等待明确不撤回，迟到回复不复活；结束状态保留', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(640, 360), scale: 2);
    await f.tap('overlay-submit');
    await f.tap('hands-free-stop-waiting');
    expect(f.reply.stopped, isTrue);
    expect(find.textContaining('消息仍在服务端处理'), findsOneWidget);
    expect(f.sent, 1);
    f.respond();
    await f.pump();
    expect(f.players, isEmpty);
    await f.tap('hands-free-end-capture');
    expect(find.text('已结束采集'), findsOneWidget);
    await f.close();
  });

  testWidgets('贴合高度宿主仍随内容滚动，不引入无界 flex', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(360, 640), scale: 2, fit: true);
    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    await f.tap('hands-free-replay-reply');
    await f.close();
  });

  testWidgets('回复正文到达后自动滚到可见位置', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(360, 640));
    // 语音模式默认收起详情（只给预览）；展开后才是完整正文，自动滚动照旧。
    await f.tap('hands-free-details-toggle');
    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    final viewport = tester.getRect(
      find.byKey(const ValueKey('hands-free-scroll')),
    );
    final reply = tester.getRect(
      find.byKey(const ValueKey('hands-free-reply-text')),
    );
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('hands-free-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(
      reply.top,
      lessThan(viewport.bottom),
      reason: '正文到达后要滚到可见位置，不能停在折叠线下面',
    );
    expect(
      reply.top,
      greaterThanOrEqualTo(viewport.top - 1.0),
      reason: '长回复也要从开头读起，不能把首段滚到视口之上',
    );
    expect(
      scrollable.position.pixels,
      greaterThan(0.0),
      reason: '确实滚动过，而不是内容本来就放得下',
    );
    await f.close();
  });

  testWidgets('滚动长回复不移动监听和草稿控件，语音追加后仍可直接编辑', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(360, 640));
    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    // 播完两段 → 回到监听；否则免手阶段是 playing，转写会被当成迟到结果。
    for (var i = 0; i < 2; i++) {
      f.players.last.finish();
      await f.pump();
    }
    expect(find.text('请说'), findsOneWidget);
    final flow = find.byKey(const ValueKey('hands-free-scroll'));
    final mic = find.byKey(const ValueKey('overlay-continuous-voice'));
    final input = find.byKey(const ValueKey('overlay-input'));
    final before = tester.getRect(input);
    final micBefore = tester.getRect(mic);
    await tester.drag(flow, const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(tester.getRect(mic), micBefore);
    expect(tester.getRect(input), before);

    // 用户继续口述一句：草稿必须被带回可见区，否则「说了半天屏幕没反应」。
    f.voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await f.pump();
    f.voice
      ..phase = VoiceActivationPhase.review
      ..transcript = '下一句'
      ..transcriptRevision = f.voice.transcriptRevision + 1
      ..notifyListeners();
    await f.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));

    expect(tester.getRect(input), before);
    expect(input.hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, '下一句');
    expect(find.byKey(const ValueKey('hands-free-heard')), findsNothing);
    await f.close();
  });

  testWidgets('回复播放中关闭要先确认，播完后仅确认新采集的内容', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(360, 640));
    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    expect(f.players, isNotEmpty, reason: '已自动播报');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '正在回答',
      reason: '阶段应为播放',
    );
    expect(find.byKey(const ValueKey('overlay-discard-dialog')), findsNothing);
    await f.tap('hands-free-close');
    expect(
      find.byKey(const ValueKey('overlay-playback-close-dialog')),
      findsOneWidget,
      reason: '播放中点关闭会把正在听的语音直接切断，必须先问一次',
    );
    expect(f.closed, 0);
    expect(f.players.first.playing, isTrue, reason: '确认框不能打断播放');
    await tester.tap(
      find.byKey(const ValueKey('overlay-playback-close-cancel')),
    );
    await tester.pumpAndSettle();
    expect(f.closed, 0);
    expect(f.players.first.playing, isTrue, reason: '点继续听后仍播放当前段');
    f.players.first.finish();
    await f.pump();
    expect(f.players.first.playing, isTrue, reason: '第一段结束后接续第二段');
    // 整条回复的两段都播完后才不再弹框。
    f.players.first.finish();
    await f.pump();
    await f.tap('hands-free-close');
    await f.pump();
    expect(
      find.byKey(const ValueKey('overlay-playback-close-dialog')),
      findsNothing,
    );
    // 播完会恢复采集，仍需保留新一轮语音的丢弃保护。
    expect(
      find.byKey(const ValueKey('overlay-discard-dialog')),
      findsOneWidget,
    );
    await tester.tap(find.text('丢弃'));
    await tester.pumpAndSettle();
    expect(f.closed, 1);
    await f.close();
  });

  testWidgets('播放关闭确认被其他页面覆盖时停播，返回不恢复旧播放', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(360, 640));
    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    await f.tap('hands-free-close');
    expect(f.players.first.playing, isTrue);
    final navigator = Navigator.of(
      tester.element(
        find.byKey(const ValueKey('overlay-playback-close-dialog')),
      ),
    );
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('另一个页面'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(f.players.first.playing, isFalse);
    navigator.pop();
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('overlay-playback-close-cancel')),
    );
    await tester.pumpAndSettle();
    expect(f.players.first.playing, isFalse, reason: '被覆盖后旧播放授权永久失效');
    expect(f.closed, 0);
    await f.close();
  });

  for (final dismiss in ['back', 'barrier']) {
    testWidgets('播放关闭确认通过 $dismiss 取消后仍继续听', (tester) async {
      final f = _Layout(tester);
      await f.mount(const Size(360, 640));
      await f.tap('overlay-submit');
      f.respond();
      await f.pump();
      await f.tap('hands-free-close');
      expect(f.players.first.playing, isTrue);
      if (dismiss == 'back') {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tapAt(const Offset(5, 5));
      }
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('overlay-playback-close-dialog')),
        findsNothing,
      );
      expect(f.players.first.playing, isTrue);
      expect(f.closed, 0);
      await f.close();
    });
  }

  testWidgets('显式关闭有草稿时丢弃确认仍可执行', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(360, 640));
    await f.tap('hands-free-close');
    await tester.tap(find.text('丢弃'));
    await tester.pumpAndSettle();
    expect(f.closed, 1);
    await f.close();
  });

  for (final scenario in [
    (size: const Size(360, 640), scale: 3.0, keyboard: 0.0),
    (size: const Size(640, 360), scale: 2.0, keyboard: 120.0),
  ]) {
    testWidgets('$scenario 附件在固定输入区可见可移除且不溢出', (tester) async {
      final f = _Layout(tester);
      await f.mount(
        scenario.size,
        scale: scenario.scale,
        keyboard: scenario.keyboard,
        initialText: '带附件的草稿',
        initialFiles: [
          DroppedFile.fromBytes(name: 'report.pdf', bytes: const [1, 2, 3]),
          DroppedFile.fromBytes(name: 'photo.png', bytes: const [4, 5]),
        ],
      );
      expect(
        find.byKey(const ValueKey('hands-free-attachments')),
        findsOneWidget,
      );
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('photo.png'), findsOneWidget);

      final close = find.descendant(
        of: find.byKey(const ValueKey('overlay-attachment-0')),
        matching: find.byIcon(Icons.close),
      );
      await tester.ensureVisible(close);
      await f.pump();
      await tester.tap(close);
      await f.pump();
      expect(find.text('report.pdf'), findsNothing);
      expect(find.text('photo.png'), findsOneWidget);
      await f.close();
    });
  }

  testWidgets('播报中给出打断提示，拇指区键盘切文字不打断播放', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(390, 844));
    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    expect(
      find.byKey(const ValueKey('hands-free-interrupt-hint')),
      findsOneWidget,
    );
    final player = f.players.single;
    expect(player.playing, isTrue);

    await f.tap('hands-free-voice-to-text');
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    expect(f.players, hasLength(1));
    expect(player.playing, isTrue, reason: '切到文字不打断正在播的回复');
    expect(
      find.byKey(const ValueKey('hands-free-interrupt-hint')),
      findsNothing,
    );

    await f.tap('hands-free-composer-voice-mode');
    expect(find.byKey(const ValueKey('hands-free-voice-dock')), findsOneWidget);
    expect(f.players, hasLength(1));
    expect(player.playing, isTrue, reason: '切回语音也不重建播放器');
    player.finish();
    await f.pump();
    await f.pump();
    await f.close();
  });

  testWidgets('桌面宽屏双栏切换形态时播放器跨父节点保持同一实例', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(1180, 800), platform: TargetPlatform.linux);
    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsOneWidget,
    );
    final player = f.players.single;
    expect(player.playing, isTrue);

    await f.tap('hands-free-mode-toggle');
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    expect(f.players, hasLength(1));
    expect(player.playing, isTrue, reason: '双栏到单栏重排不能重建播放器');
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsOneWidget,
    );
    player.finish();
    await f.pump();
    await f.pump();
    await f.close();
  });

  testWidgets('语音收起态把控制条与草稿行合成底部 dock，展开后拆开', (tester) async {
    final f = _Layout(tester);
    await f.mount(const Size(390, 844), initialText: '');
    expect(find.byKey(const ValueKey('hands-free-voice-dock')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('hands-free-voice-controls')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('hands-free-composer')), findsOneWidget);
    final input = find.byKey(const ValueKey('overlay-input'));
    await tester.ensureVisible(input);
    await f.pump();
    await tester.tap(input);
    await f.pump();
    expect(
      find.byKey(const ValueKey('hands-free-voice-dock')),
      findsNothing,
      reason: '展开编辑后输入区回到独立卡片，不再嵌在 dock 里',
    );
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    await f.close();
  });

  testWidgets('语音主区在视口里垂直居中，不再贴顶留出大片空白', (tester) async {
    final f = _Layout(tester);
    // 390×844 是典型手机竖屏：顶对齐时主区贴顶，底部控制条之上空出
    // 309px（屏高 36.6%），看起来像没排完。
    await f.mount(const Size(390, 844), initialText: '');
    final viewport = tester.getRect(
      find.byKey(const ValueKey('hands-free-scroll')),
    );
    final avatar = tester.getRect(
      find.byKey(const ValueKey('hands-free-agent-avatar')),
    );
    final toggle = tester.getRect(
      find.byKey(const ValueKey('hands-free-details-toggle')),
    );
    final topGap = avatar.top - viewport.top;
    final bottomGap = viewport.bottom - toggle.bottom;
    expect(
      (topGap - bottomGap).abs(),
      lessThanOrEqualTo(4),
      reason: '主区上下间隙应基本相等（top=$topGap bottom=$bottomGap）',
    );
    expect(topGap, greaterThan(40), reason: '顶对齐时上间隙接近 0，这里必须明显离开顶部');

    // 详情展开后主区只是详情上方的一行，不再居中（否则把正文挤下去）。
    await f.tap('hands-free-details-toggle');
    final expandedAvatar = tester.getRect(
      find.byKey(const ValueKey('hands-free-agent-avatar')),
    );
    final expandedViewport = tester.getRect(
      find.byKey(const ValueKey('hands-free-scroll')),
    );
    expect(
      expandedAvatar.top - expandedViewport.top,
      lessThan(40),
      reason: '展开详情后主区回到顶部，不抢正文的高度',
    );
    await f.close();
  });

  testWidgets('头像档位：空白首屏 180 / 有正文预览 144 / 横屏与紧凑 96 / 详情展开 80', (tester) async {
    double avatarSize() => tester
        .widget<AssistantAvatar>(
          find.byKey(const ValueKey('hands-free-agent-avatar')),
        )
        .size;

    final f = _Layout(tester);
    await f.mount(const Size(390, 844), initialText: '明天下午三点开会');
    expect(avatarSize(), 180, reason: '空白首屏/纯听是通话形态主体，放大到 180');

    await f.tap('overlay-submit');
    f.respond();
    await f.pump();
    expect(avatarSize(), 144, reason: '有正文预览时降到 144');

    await f.tap('hands-free-details-toggle');
    expect(avatarSize(), 80, reason: '详情展开时主区收成一行');
    await f.close();

    // 横屏 390 高：收一档到 96，不抢状态与正文。
    final landscape = _Layout(tester);
    await landscape.mount(const Size(844, 390), initialText: '');
    expect(avatarSize(), 96, reason: '横屏降一档');
    await landscape.close();

    // 键盘弹出后可用高度 < 320（compact）：同样降一档。
    final compact = _Layout(tester);
    await compact.mount(const Size(360, 600), keyboard: 300, initialText: '');
    expect(avatarSize(), 96, reason: '紧凑高度降一档');
    await compact.close();
  });
}
