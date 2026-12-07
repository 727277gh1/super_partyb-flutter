import 'dart:async';

import 'package:dio/dio.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 免手快速对话页（§6.125）的页面用例。
///
/// 守两条：
/// 1. 进入免手页后自动开麦，不需要先点“连续听写”；
/// 2. Jev 明确返回 `cancel` 时真的结束本次语音交互并保留草稿，不落回重说。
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
  Completer<QuickCaptureEnqueueResult>? pending;
  bool Function()? checkEnqueue;

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
    checkEnqueue = canEnqueue;
    return pending?.future ??
        Future.value(const QuickCaptureEnqueueResult(delivered: true));
  }
}

class _FakeScreenAwake implements ScreenAwake {
  bool enabled = false;
  int calls = 0;
  Completer<void>? enabling;
  final values = <bool>[];

  @override
  Future<void> setEnabled(bool value) async {
    calls++;
    values.add(value);
    if (value) await enabling?.future;
    enabled = value;
  }
}

class _FakeVoiceReply extends QuickCaptureVoiceReply {
  _FakeVoiceReply(this.result)
    : super(
        api: ChatApi(Dio()),
        userId: 'u',
        frames: const Stream.empty(),
        ensureConnected: () async {},
      );

  final QuickCaptureVoiceReplyResult result;
  int runs = 0;
  bool disposed = false;
  Completer<QuickCaptureVoiceReplyResult>? pending;
  void Function(String)? progress;

  @override
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
  }) async {
    runs++;
    progress = onProgress;
    onProgress?.call('已提交，正在等待回复…');
    return pending?.future ?? Future.value(result);
  }

  @override
  void cancel() {}

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

class _Player extends MediaPlayback {
  final opened = <String>[];
  bool closed = false;
  @override
  bool playing = false;
  @override
  bool get buffering => false;
  @override
  bool get completed => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 10);
  @override
  double get rate => 1;
  @override
  String? get error => null;
  @override
  Future<void> open(String localPath) async {
    opened.add(localPath);
    playing = true;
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
  }

  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Widget buildVideo() => const SizedBox.shrink();
  @override
  Future<void> close() async {
    closed = true;
    playing = false;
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
  VoiceIntent intent = VoiceIntent.append;
  int calls = 0;

  Future<VoiceDecisionResponse> call(VoiceDecisionRequest request) async {
    calls++;
    final others = VoiceIntent.values.where((i) => i != intent);
    final scores = <VoiceIntent, double>{
      for (final i in others) i: 0.2 / others.length,
    };
    scores[intent] = 0.8;
    final candidates = [
      for (final i in VoiceIntent.values)
        VoiceIntentCandidate(intent: i, score: scores[i]!),
    ];
    return VoiceDecisionResponse(
      sessionId: request.sessionId,
      utteranceId: request.utteranceId,
      baseRevision: request.baseRevision,
      decisionId: 'vd-hands-free',
      candidates: candidates,
      margin: 0.8 - (0.2 / others.length),
      concentration: 0.8,
      negatedOrConditional: VoiceEvidence.no,
      compoundOrAmbiguous: VoiceEvidence.no,
      requiresClarification: false,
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

AgentFileItem _audioFile() => AgentFileItem(
  id: 'reply-audio',
  createdAt: DateTime.utc(2026),
  relativePath: 'reports/tts/reply.wav',
  fileName: 'reply.wav',
  displayName: '回复语音',
  action: 'created',
  ufsFileId: 'ufs-audio',
  mimeType: 'audio/wav',
);

String draftText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
    .controller!
    .text;

void main() {
  late _FakeSource source;
  late VoiceActivationController voice;
  late _FakeSubmit submit;
  late _FakeDecide decide;

  /// 必须在 testWidgets 内创建：setUp 属于真实异步 zone，widget 测试的 fake
  /// async 等待那里的 Future 会永远挂起（采集启动不了）。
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
    String initialText = '',
    bool autoStartVoice = true,
    SubmissionAttemptStore? store,
    bool ttsEnabled = false,
    ValueChanged<bool>? onTtsChanged,
    QuickCaptureVoiceReply Function()? replyFactory,
    VoidCallback? onClose,
    ScreenAwake? screenAwake,
    LoadAgentMedia? loadMedia,
    MediaPlaybackFactory? createPlayer,
    String Function()? account,
  }) => MaterialApp(
    home: OverlayQuickCapturePage(
      submit: submit.call,
      dragDrop: _NoDrop(),
      voiceActivation: voice,
      voiceDecide: decide.call,
      initialText: initialText,
      handsFree: true,
      autoStartVoice: autoStartVoice,
      submissionStore: store,
      submissionAccountId: account ?? () => 'u',
      handsFreeTtsEnabled: ttsEnabled,
      onHandsFreeTtsChanged: onTtsChanged,
      createVoiceReply: replyFactory,
      screenAwake: screenAwake,
      loadVoiceReplyMedia: loadMedia,
      createVoiceReplyPlayer: createPlayer,
      onClose: onClose,
    ),
  );

  Future<void> speak(WidgetTester tester, String text) async {
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    _deliverTranscript(voice, text);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
  }

  testWidgets('免手页只展示大字状态、草稿与兜底按钮，并在首帧后自动开麦', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '明天下午三点开会'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('hands-free-status')), findsOneWidget);
    expect(find.byKey(const ValueKey('overlay-input')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('overlay-continuous-voice')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('overlay-submit')), findsOneWidget);
    // 常规悬浮窗的附件与键盘提示不进入免手布局。
    expect(find.byKey(const ValueKey('overlay-attach')), findsNothing);
    expect(find.byKey(const ValueKey('overlay-voice-command')), findsNothing);
    expect(voice.continuousMode, isTrue, reason: '进入免手页应自动开始连续听写');
    expect(draftText(tester), '明天下午三点开会');

    // 页面卸载会异步停采集；先把设备关闭排空，避免看门狗计时器留到测试结束。
    await tester.pumpWidget(const SizedBox.shrink());
    await voice.stopContinuous();
    await tester.pumpAndSettle();
  });

  testWidgets('唤醒录音已在采集中时进入免手页：并入本句而不是报无法开始', (tester) async {
    createVoice();
    // 模拟唤醒路径：控制器已在 recorder 相位录音，页面随后才挂载。
    await voice.startVoiceCommand();
    expect(voice.phase, VoiceActivationPhase.recording);
    expect(source.starts, 1);

    await tester.pumpWidget(build(autoStartVoice: true));
    await tester.pumpAndSettle();

    expect(voice.continuousMode, isTrue);
    expect(voice.phase, VoiceActivationPhase.recording);
    expect(source.starts, 1, reason: '不得关麦重开，否则丢掉唤醒后已说的话');
    expect(find.textContaining('无法开始连续听写'), findsNothing);
    expect(find.byKey(const ValueKey('hands-free-status')), findsOneWidget);
  });

  testWidgets('结果先到、页面后挂载：并入 review 结果并按连续会话处理', (tester) async {
    createVoice();
    // 模拟唤醒路径的极端时序：ASR 已回到 review，页面还没挂载。
    voice
      ..phase = VoiceActivationPhase.review
      ..transcript = '明天下午三点开会'
      ..transcriptRevision = 1
      ..notifyListeners();

    await tester.pumpWidget(build(autoStartVoice: true));
    await tester.pumpAndSettle();

    expect(voice.continuousMode, isTrue);
    expect(decide.calls, 1, reason: '预到的结果也要走决策，不能被丢掉');
    expect(voice.transcript, isNull, reason: '结果必须被消费，否则同一句会反复出现');
    expect(find.textContaining('无法开始连续听写'), findsNothing);
  });

  testWidgets('Jev 返回 cancel 时结束语音交互并保留草稿', (tester) async {
    createVoice();
    await tester.pumpWidget(build(initialText: '三点开会', autoStartVoice: false));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pump();
    await tester.pump();
    expect(voice.continuousMode, isTrue);

    decide.intent = VoiceIntent.cancel;
    await speak(tester, '取消');

    expect(draftText(tester), '三点开会', reason: '取消不得改动或清空草稿');
    expect(voice.continuousMode, isFalse, reason: '明确取消应关闭连续会话');
    expect(find.textContaining('已取消本次语音输入'), findsOneWidget);
    expect(submit.calls, isEmpty, reason: '取消不是发送授权');
  });

  testWidgets('开启自动播报后发送不关页，等待同一请求的回复语音', (tester) async {
    createVoice();
    final reply = _FakeVoiceReply(
      const QuickCaptureVoiceReplyResult(text: '完整回复', audio: []),
    );
    var closed = false;
    await tester.pumpWidget(
      build(
        initialText: '明天下午三点开会',
        autoStartVoice: false,
        store: SubmissionAttemptStore(requestIdFactory: () => 'req-tts'),
        ttsEnabled: true,
        replyFactory: () => reply,
        onClose: () => closed = true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();

    expect(submit.calls, ['明天下午三点开会']);
    expect(reply.runs, 1);
    expect(closed, isFalse, reason: '等待语音期间不能把页面关掉');
    expect(find.textContaining('没有可播放的语音回复'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(reply.disposed, isTrue);
  });

  testWidgets('免手页活跃时保持亮屏，后台释放，关闭后收回', (tester) async {
    createVoice();
    final screen = _FakeScreenAwake();
    await tester.pumpWidget(build(autoStartVoice: false, screenAwake: screen));
    await tester.pumpAndSettle();
    expect(screen.enabled, isTrue, reason: '免手页打开后应阻止系统自动熄屏');

    // Flutter 要求生命周期按 resumed → inactive → hidden → paused 迁移；
    // 不能从 paused 直接跳回 resumed，否则 AppLifecycleListener 会断言失败。
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(screen.enabled, isFalse, reason: '进入后台必须释放常亮，避免后台耗电');

    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(screen.enabled, isTrue, reason: '回前台继续免手流程时重新保持亮屏');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(screen.enabled, isFalse, reason: '页面关闭后不能把常亮留给其他页面');
  });

  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<NavigatorState?> losePage(WidgetTester tester, String how) async {
    NavigatorState? navigator;
    if (how == '覆盖') {
      navigator = Navigator.of(
        tester.element(find.byType(OverlayQuickCapturePage)),
      );
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text('其他页面'))),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    } else if (how == '关闭') {
      await tester.pumpWidget(const SizedBox.shrink());
    } else {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
    }
    await pumpFrames(tester);
    return navigator;
  }

  Future<void> returnPage(
    WidgetTester tester,
    String how,
    NavigatorState? navigator,
  ) async {
    if (how == '覆盖') {
      navigator!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    } else if (how == '后台') {
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
    }
    await pumpFrames(tester);
  }

  for (final how in ['后台', '覆盖', '关闭']) {
    testWidgets('$how 期间亮屏开启才完成，也应串行释放；返回不恢复旧采集', (tester) async {
      createVoice();
      final enabling = Completer<void>();
      final screen = _FakeScreenAwake()..enabling = enabling;
      await tester.pumpWidget(build(initialText: '保留正文', screenAwake: screen));
      await pumpFrames(tester);
      expect(voice.continuousMode, isTrue);
      expect(screen.values, [true]);
      final starts = source.starts;
      if (how == '后台') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await pumpFrames(tester);
        expect(voice.continuousMode, isTrue, reason: '权限弹窗不收回采集');
        expect(screen.values, [true]);
      }
      final navigator = await losePage(tester, how);
      expect(voice.continuousMode, isFalse);
      enabling.complete();
      await pumpFrames(tester);
      expect(screen.values, [true, false]);
      expect(screen.enabled, isFalse);
      await returnPage(tester, how, navigator);
      expect(voice.continuousMode, isFalse);
      expect(source.starts, starts, reason: '返回页面不能重新开麦');
      if (how != '关闭') expect(draftText(tester), '保留正文');
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
      expect(screen.enabled, isFalse);
    });

    testWidgets('$how 后迟到的 TTS 成功及进度不能恢复播放器', (tester) async {
      createVoice();
      final pending = Completer<QuickCaptureVoiceReplyResult>();
      final reply = _FakeVoiceReply(
        const QuickCaptureVoiceReplyResult(text: '回复', audio: []),
      )..pending = pending;
      var players = 0;
      await tester.pumpWidget(
        build(
          initialText: '问题',
          autoStartVoice: false,
          ttsEnabled: true,
          store: SubmissionAttemptStore(requestIdFactory: () => 'late-reply'),
          replyFactory: () => reply,
          loadMedia: (_, _) async => '/tmp/reply.wav',
          createPlayer: () {
            players++;
            return _Player();
          },
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await pumpFrames(tester);
      expect(reply.runs, 1);
      final navigator = await losePage(tester, how);
      expect(reply.disposed, isTrue);
      await returnPage(tester, how, navigator);
      reply.progress?.call('迟到的进度');
      pending.complete(
        QuickCaptureVoiceReplyResult(text: '迟到回复', audio: [_audioFile()]),
      );
      await pumpFrames(tester);
      expect(players, 0);
      expect(find.text('迟到的进度'), findsNothing);
      expect(
        find.byKey(const ValueKey('hands-free-voice-reply-player')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpFrames(tester);
    });

    for (final delayed in [true, false]) {
      testWidgets('$how 时${delayed ? '下载尚未完成' : '正在播放'}，释放播放器且返回不自动出声', (
        tester,
      ) async {
        createVoice();
        await tester.binding.setSurfaceSize(const Size(1000, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final download = Completer<String?>();
        final player = _Player();
        final reply = _FakeVoiceReply(
          QuickCaptureVoiceReplyResult(text: '回复', audio: [_audioFile()]),
        );
        await tester.pumpWidget(
          build(
            initialText: '问题',
            autoStartVoice: false,
            ttsEnabled: true,
            store: SubmissionAttemptStore(
              requestIdFactory: () => 'reply-media',
            ),
            replyFactory: () => reply,
            loadMedia: (_, _) async =>
                delayed ? download.future : '/tmp/reply.wav',
            createPlayer: () => player,
          ),
        );
        await pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('overlay-submit')));
        await pumpFrames(tester);
        expect(
          find.byKey(const ValueKey('hands-free-voice-reply-player')),
          findsOneWidget,
        );
        expect(player.opened.length, delayed ? 0 : 1);
        if (how == '后台' && !delayed) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await pumpFrames(tester);
          expect(player.playing, isTrue, reason: '免手宿主的 inactive 不撤回正在播放的回复');
        }
        final navigator = await losePage(tester, how);
        expect(player.closed, isTrue);
        expect(player.playing, isFalse);
        await returnPage(tester, how, navigator);
        if (delayed) download.complete('/tmp/reply.wav');
        await pumpFrames(tester);
        expect(player.opened.length, delayed ? 0 : 1);
        expect(player.playing, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpFrames(tester);
      });
    }
  }

  testWidgets('上传期间后台再回前台，旧 canEnqueue 永久失效且迟到成功不播报/关页', (tester) async {
    createVoice();
    final pending = submit.pending = Completer<QuickCaptureEnqueueResult>();
    var replies = 0;
    var closed = false;
    await tester.pumpWidget(
      build(
        initialText: '待上传正文',
        autoStartVoice: false,
        ttsEnabled: true,
        store: SubmissionAttemptStore(requestIdFactory: () => 'upload'),
        replyFactory: () {
          replies++;
          return _FakeVoiceReply(
            const QuickCaptureVoiceReplyResult(text: '', audio: []),
          );
        },
        onClose: () => closed = true,
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    final check = submit.checkEnqueue!;
    expect(check(), isTrue);
    await losePage(tester, '后台');
    expect(check(), isFalse);
    await returnPage(tester, '后台', null);
    expect(check(), isFalse, reason: '旧提交不能在恢复后重新获得 enqueue 资格');
    pending.complete(const QuickCaptureEnqueueResult(delivered: true));
    await pumpFrames(tester);
    expect(replies, 0);
    expect(closed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('切换账号时回收已取得的旧音频，迟到下载不能绑定新账号', (tester) async {
    createVoice();
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var account = 'u';
    final download = Completer<String?>();
    final player = _Player();
    final reply = _FakeVoiceReply(
      QuickCaptureVoiceReplyResult(text: '回复', audio: [_audioFile()]),
    );
    final store = SubmissionAttemptStore(
      requestIdFactory: () => 'account-reply',
    );
    Widget page() => build(
      initialText: '问题',
      autoStartVoice: false,
      ttsEnabled: true,
      store: store,
      replyFactory: () => reply,
      account: () => account,
      loadMedia: (_, _) => download.future,
      createPlayer: () => player,
    );
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsOneWidget,
    );
    account = 'other';
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    expect(reply.disposed, isTrue);
    expect(player.closed, isTrue);
    download.complete('/tmp/reply.wav');
    await pumpFrames(tester);
    expect(player.opened, isEmpty);
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsNothing,
    );
    account = 'u';
    await tester.pumpWidget(page());
    await pumpFrames(tester);
    expect(
      find.byKey(const ValueKey('hands-free-voice-reply-player')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames(tester);
  });

  testWidgets('免手页可切换“发送后自动播报回复”', (tester) async {
    createVoice();
    bool? saved;
    await tester.pumpWidget(
      build(autoStartVoice: false, onTtsChanged: (value) => saved = value),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('hands-free-tts'));
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(saved, isTrue);
  });
}
