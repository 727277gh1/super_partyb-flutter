import 'dart:async';
import 'dart:math' as math;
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
  int starts = 0;
  bool failStart = false;
  bool failStop = false;
  bool overlap = false;
  bool Function() playing = () => false;
  bool get active => stream != null;
  @override
  Future<Stream<Uint8List>> start() async {
    if (playing()) overlap = true;
    starts++;
    if (failStart) throw StateError('device unavailable');
    stream = StreamController<Uint8List>(sync: true, onCancel: () async {});
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    if (failStop && stream != null) throw StateError('device stop failed');
    final old = stream;
    stream = null;
    unawaited(old?.close());
  }

  @override
  Future<void> dispose() async {
    await stop();
  }
}

class _Player extends MediaPlayback {
  _Player(this.journey);
  final _Journey journey;
  final opened = <String>[];
  bool closed = false;
  int stopFailures = 0;
  bool reply = false;
  @override
  int interruptionRevision = 0;
  @override
  bool playing = false;
  @override
  bool completed = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 4);
  @override
  double rate = 1;
  @override
  String? error;
  @override
  bool get buffering => false;
  @override
  void setHandsFreeReply(bool value) => reply = value;
  Future<void> _takenOver() async {
    playing = false;
    interruptionRevision++;
    notifyListeners();
  }

  @override
  Future<void> open(String path) async {
    if (journey.source.active && !journey.voice.monitoringReply) {
      journey.source.overlap = true;
    }
    await journey.media.acquire(
      this,
      _takenOver,
      handsFreeReply: reply,
      start: () async {
        expectSync(
          journey.voice.monitoringReply,
          isTrue,
          reason: '免手播报必须在专用监听状态出声',
        );
        if (journey.source.active && !journey.voice.monitoringReply) {
          journey.source.overlap = true;
        }
        opened.add(path);
        playing = true;
        completed = false;
        position = Duration.zero;
      },
    );
    notifyListeners();
  }

  @override
  bool get supportsPlaylist => journey.playlist;
  final _paths = <String>[];
  @override
  int playlistIndex = 0;
  @override
  Future<void> openPlaylist(List<String> paths) {
    _paths
      ..clear()
      ..addAll(paths);
    playlistIndex = 0;
    return open(paths.first);
  }

  @override
  Future<void> appendToPlaylist(String path) async {
    if (journey.appendFails) throw StateError('append failed');
    _paths.add(path);
  }

  @override
  Future<void> jump(int index) async {
    playlistIndex = index;
  }

  @override
  Future<void> play() =>
      open(_paths.isEmpty ? opened.last : _paths[playlistIndex]);
  @override
  Future<void> pause() => journey.media.deactivate(this, () async {
    playing = false;
  });
  @override
  Future<void> stop() async {
    if (stopFailures > 0) {
      stopFailures--;
      throw StateError('stop failed');
    }
    await journey.media.deactivate(this, () async {
      playing = false;
      completed = false;
    });
  }

  @override
  Future<void> seek(Duration value) async {
    position = value;
  }

  @override
  Future<void> setRate(double value) async {
    rate = value;
  }

  @override
  Widget buildVideo() => const SizedBox.shrink();
  @override
  Future<void> close() async {
    await stop();
    closed = true;
  }

  void finish() {
    playing = false;
    completed = true;
    unawaited(journey.media.release(this));
    notifyListeners();
  }

  void fail() {
    error = 'media unavailable';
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
  int runs = 0;
  void Function(String)? deliverText;
  void Function(String)? deliverDelta;
  void Function(List<AgentFileItem>)? deliverAudio;
  void Function(List<AgentFileItem>)? deliverNarration;
  @override
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
    void Function(String)? onReplyText,
    void Function(String)? onReplyDelta,
    void Function(List<AgentFileItem> prefix)? onNarration,
    void Function(List<AgentFileItem> prefix)? onAudio,
  }) {
    deliverText = onReplyText;
    deliverDelta = onReplyDelta;
    deliverAudio = onAudio;
    deliverNarration = onNarration;
    runs++;
    return result.future;
  }
}

class _NoDrop implements DragDropCapability {
  @override
  bool get isSupported => false;
  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile>) onFiles,
    void Function(bool)? onHoverChanged,
  }) => child;
}

AgentFileItem _audio(int part) => AgentFileItem(
  id: 'p$part',
  createdAt: DateTime.utc(2026),
  relativePath: 'reports/tts/t/speech_t_$part.mp3',
  fileName: 'speech_t_$part.mp3',
  displayName: '回复第$part段',
  action: 'created',
  ufsFileId: 'file-$part',
  ttsKind: TtsStreamKind.reply,
);

class _Journey {
  _Journey(
    this.tester, {
    String transcript = '',
    Future<LocalVoiceCommand?> Function(Uint8List)? recognize,
  }) {
    voice = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      recognizeLocalCommand: recognize,
      transcribe: (_) async {
        uploads++;
        return transcript;
      },
      onWake: () async {},
    );
    media = MediaPlaybackCoordinator(
      suspendWake: () => voice.pauseForManualRecording(),
      suspendWakeForPlayback: (reply) =>
          voice.pauseForManualRecording(forHandsFreeReply: reply),
      resumeWake: () => voice.resumeAfterManualRecording(),
    );
    source.playing = () => players.any((p) => p.playing);
  }
  final WidgetTester tester;
  final source = _Source();
  late final VoiceActivationController voice;
  late final MediaPlaybackCoordinator media;
  final reply = _Reply();
  final players = <_Player>[];
  final nav = GlobalKey<NavigatorState>();
  String account = 'u';
  int enqueues = 0;
  int uploads = 0;
  bool autoPlay = true;
  bool downloadFails = false;
  bool playlist = false;
  bool appendFails = false;
  Future<void> pump() async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(source.overlap, isFalse, reason: '发送期间关闭采集，播放仅与专用监听共享');
  }

  Widget page() => OverlayQuickCapturePage(
    handsFree: true,
    autoStartVoice: true,
    initialText: '问题',
    autofocus: false,
    voiceActivation: voice,
    handsFreeTtsEnabled: autoPlay,
    voiceSendSettings: const VoiceSendSettings(enabled: true),
    submissionAccountId: () => account,
    submissionStore: SubmissionAttemptStore(
      requestIdFactory: () => 'req-$enqueues',
    ),
    createVoiceReply: () => reply,
    submit:
        ({
          required input,
          required attachments,
          onUploadProgress,
          attempt,
          canEnqueue,
        }) async {
          if (source.active) source.overlap = true;
          enqueues++;
          return const QuickCaptureEnqueueResult(delivered: true);
        },
    loadVoiceReplyMedia: (file, _) async =>
        downloadFails ? null : file.fileName,
    createVoiceReplyPlayer: () {
      final p = _Player(this);
      players.add(p);
      return p;
    },
    onClose: () {},
    dragDrop: _NoDrop(),
  );
  Future<void> mount() async {
    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: page()));
    await pump();
    expect(source.active, isTrue);
  }

  Future<void> send() async {
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pump();
    expect(
      enqueues,
      1,
      reason:
          'phase=${voice.phase}, source=${source.active}, draft=$draft, status=${tester.widget<Text>(find.byKey(const ValueKey("hands-free-status"))).data}',
    );
    expect(reply.runs, 1);
    expect(source.active, isFalse);
  }

  Future<void> respond({
    QuickCaptureTtsStatus status = QuickCaptureTtsStatus.completed,
    bool audio = true,
  }) async {
    reply.result.complete(
      QuickCaptureVoiceReplyResult(
        text: '回复正文',
        audio: audio ? [_audio(1), _audio(2)] : [],
        ttsStatus: status,
      ),
    );
    await pump();
  }

  StreamController<Uint8List> startPhrase() {
    final frame = ByteData(640);
    for (var i = 0; i < 320; i++) {
      frame.setInt16(
        i * 2,
        (7000 * math.sin(i * math.pi / 40)).round(),
        Endian.little,
      );
    }
    final stream = source.stream!;
    for (var i = 0; i < 20; i++) {
      stream.add(frame.buffer.asUint8List());
    }
    return stream;
  }

  Future<void> speak(String text) async {
    expect(source.active, isTrue);
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await pump();
    voice
      ..transcript = text
      ..transcriptRevision = voice.transcriptRevision + 1
      ..phase = VoiceActivationPhase.review
      ..notifyListeners();
    await pump();
  }

  String get draft => tester
      .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
      .controller!
      .text;
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await pump();
    await media.close();
    voice.dispose();
    await tester.pump();
    await tester.binding.setSurfaceSize(null);
  }
}

void main() {
  for (final playlist in [false, true]) {
    testWidgets('正文与思考/回复音频逐步到达，段间复用播报监听（playlist=$playlist）', (tester) async {
      final j = _Journey(tester)..playlist = playlist;
      await j.mount();
      await j.send();
      final narration = AgentFileItem(
        id: 'n1',
        createdAt: DateTime.utc(2026),
        relativePath: 'reports/tts/t/narration_t_1.mp3',
        fileName: 'narration_t_1.mp3',
        displayName: '思考填充语',
        action: 'created',
        ufsFileId: 'n1',
        ttsKind: TtsStreamKind.narration,
      );
      j.reply.deliverNarration!([narration]);
      await j.pump();
      final p = j.players.single;
      expect(p.opened, ['narration_t_1.mp3'], reason: '正文尚未到达也能播放思考播报');
      j.reply.deliverDelta!('先到的正文');
      await j.pump();
      expect(find.text('先到的正文'), findsOneWidget);
      p.finish();
      await j.pump();
      expect(j.source.active, isTrue, reason: '思考语音结束仍保持播报监听');
      expect(j.voice.monitoringReply, isTrue);
      final monitorStream = j.source.stream;
      expect(j.source.starts, 2);
      j.reply.deliverAudio!([_audio(1)]);
      j.reply.deliverDelta!('先到的正文，继续生成');
      await j.pump();
      expect(p.opened, ['narration_t_1.mp3', 'speech_t_1.mp3']);
      expect(p.playing, isTrue);
      p.finish();
      await j.pump();
      expect(j.source.stream, same(monitorStream), reason: '段间复用监听流');
      expect(j.voice.monitoringReply, isTrue);
      j.reply.deliverAudio!([_audio(1), _audio(2)]);
      await j.pump();
      expect(p.opened.last, 'speech_t_2.mp3');
      p.finish();
      await j.pump();
      expect(j.source.stream, same(monitorStream));
      expect(j.voice.monitoringReply, isTrue);
      await j.respond();
      expect(j.voice.monitoringReply, isFalse);
      expect(j.source.stream, same(monitorStream));
      expect(j.source.active, isTrue, reason: '最终结果已到、队列已播完才进入听写');
      expect(j.source.starts, 2);
      expect(j.enqueues, 1);
      // 重播只读正式回复，不把思考填充语再次播给用户。
      await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
      await j.pump();
      expect(j.players.last.opened, ['speech_t_1.mp3']);
      await j.close();
    });
  }

  testWidgets('静音回复增量可阅读，完整正文到达后才恢复收音', (tester) async {
    final j = _Journey(tester)..autoPlay = false;
    await j.mount();
    await j.send();
    j.reply.deliverDelta!('生成中的正文');
    await j.pump();
    expect(find.text('生成中的正文'), findsOneWidget);
    expect(j.source.active, isFalse);
    j.reply.deliverText!('完整正文');
    await j.pump();
    expect(j.source.active, isTrue);
    expect(j.players, isEmpty);
    await j.respond(audio: false);
    await j.close();
  });

  testWidgets('发送→等待→两段播放→仅续听一次→语音重播→再次续听，草稿不变', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    await j.send();
    expect(j.source.starts, 1);
    await j.respond();
    final p = j.players.single;
    expect(p.opened, ['speech_t_1.mp3']);
    expect(j.source.active, isTrue);
    expect(j.voice.monitoringReply, isTrue);
    final monitorStream = j.source.stream;
    j.startPhrase();
    for (var i = 0; i < 60; i++) {
      monitorStream!.add(Uint8List(640));
    }
    await j.pump();
    expect(j.uploads, 0, reason: '播报监听不能触发转写或发送');
    expect(j.enqueues, 1);
    expect(j.draft, isEmpty);
    expect(find.text('正在播放回复，麦克风监听中'), findsOneWidget);
    p.finish();
    await j.pump();
    expect(
      p.opened,
      ['speech_t_1.mp3', 'speech_t_2.mp3'],
      reason:
          'phase=${j.voice.phase} suspended=${j.voice.replySuspended} status=${tester.widget<Text>(find.byKey(const ValueKey("hands-free-voice-reply-status"))).data}',
    );
    expect(j.source.starts, 2, reason: '分段复用播报监听流');
    expect(j.source.stream, same(monitorStream));
    final ended = tester
        .widget<AgentMediaPreview>(find.byType(AgentMediaPreview))
        .onPlaybackEnded!;
    p.finish();
    p.finish();
    await j.pump();
    expect(j.source.starts, 2);
    expect(j.source.active, isTrue);
    ended(AgentMediaPlaybackEnd.completed);
    await j.pump();
    expect(j.source.starts, 2, reason: '迟到/重复完成通知不能重复开麦');
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '新草稿');
    await j.pump();
    await j.speak('再读一遍刚才的回答');
    expect(j.source.active, isTrue);
    expect(j.voice.monitoringReply, isTrue);
    final replay = j.players.last;
    expect(replay.opened, ['speech_t_1.mp3']);
    expect(j.draft, '新草稿');
    replay.finish();
    await j.pump();
    expect(replay.opened.last, 'speech_t_2.mp3');
    replay.finish();
    await j.pump();
    expect(j.source.active, isTrue);
    expect(j.source.starts, 3);
    expect(j.enqueues, 1);
    expect(j.reply.runs, 1);
    await j.close();
  });

  for (final initiallyEnabled in [false, true]) {
    testWidgets('正文到达后${initiallyEnabled ? "点本次不播报" : "关闭播报的会话"}可在音频返回前追问', (
      tester,
    ) async {
      final j = _Journey(tester, transcript: '请展开第二点')
        ..autoPlay = initiallyEnabled;
      await j.mount();
      await j.send();
      j.reply.deliverText!('回复正文');
      await j.pump();
      if (initiallyEnabled) {
        expect(j.source.active, isFalse);
        await tester.tap(
          find.byKey(const ValueKey('hands-free-skip-tts-once')),
        );
        await j.pump();
      }
      expect(j.source.active, isTrue);
      expect(j.source.starts, 2);
      // 在一句话中间交付旧音频，验证采集、断句和草稿回填都能继续。
      final stream = j.startPhrase();
      await j.pump();
      expect(j.voice.phase, VoiceActivationPhase.recording);
      await j.respond();
      expect(j.players, isEmpty);
      expect(j.source.stream, same(stream));
      expect(j.voice.phase, VoiceActivationPhase.recording);
      for (var i = 0; i < j.voice.continuousConfig.silenceFrames; i++) {
        stream.add(Uint8List(640));
      }
      await j.pump();
      expect(j.draft, '请展开第二点');
      expect(j.enqueues, 1);
      expect(j.source.starts, 2);
      expect(
        find.byKey(const ValueKey('hands-free-reply-audio-available')),
        findsOneWidget,
      );
      await j.close();
    });
  }

  for (final command in LocalVoiceCommand.values) {
    testWidgets('免手页在服务端转写前按页面状态处理 ${command.name}', (tester) async {
      final j = _Journey(
        tester,
        transcript: '普通话语',
        recognize: (_) async => command,
      )..autoPlay = false;
      await j.mount();
      if (command == LocalVoiceCommand.replay) {
        await j.send();
        await j.respond();
      }
      final draft = j.draft;
      final stream = j.startPhrase();
      await j.pump();
      for (var i = 0; i < j.voice.continuousConfig.silenceFrames; i++) {
        stream.add(Uint8List(640));
      }
      await j.pump();
      switch (command) {
        case LocalVoiceCommand.send:
          expect(j.enqueues, 1);
          expect(j.reply.runs, 1);
        case LocalVoiceCommand.replay:
          expect(j.players.single.playing, isTrue);
          expect(j.source.active, isTrue);
          expect(j.voice.monitoringReply, isTrue);
        case LocalVoiceCommand.pause:
          expect(j.voice.continuousIdle, isTrue);
          expect(j.source.active, isFalse);
        case LocalVoiceCommand.skip:
          // 没有待重说句子，即使本地返回 skip 也要用原录音取正文。
          expect(j.draft, contains('普通话语'));
      }
      expect(j.uploads, command == LocalVoiceCommand.skip ? 1 : 0);
      if (command == LocalVoiceCommand.replay ||
          command == LocalVoiceCommand.pause) {
        expect(j.draft, draft);
      }
      await j.close();
    });
  }

  testWidgets('正文续听后停止等待迟到音频，保留新一轮麦克风', (tester) async {
    final j = _Journey(tester)..autoPlay = false;
    await j.mount();
    await j.send();
    j.reply.deliverText!('回复正文');
    await j.pump();
    expect(j.source.active, isTrue);
    final stream = j.source.stream;
    await tester.tap(find.byKey(const ValueKey('hands-free-stop-waiting')));
    await j.pump();
    await j.respond();
    expect(j.players, isEmpty);
    expect(j.source.stream, same(stream));
    await j.speak('继续追问');
    expect(j.draft, '继续追问');
    await j.close();
  });

  for (final reason in ['用户撤销续听', '用户结束', '后台', '账号变化', '路由覆盖', '设备抢占']) {
    for (final when in ['等待', '播放']) {
      testWidgets('$when 时$reason 撤销自动续听，旧完成通知不能恢复新会话', (tester) async {
        final j = _Journey(tester);
        await j.mount();
        await j.send();
        if (when == '播放') await j.respond();
        final ended = when == '播放'
            ? tester
                  .widget<AgentMediaPreview>(find.byType(AgentMediaPreview))
                  .onPlaybackEnded
            : null;
        final starts = j.source.starts;
        switch (reason) {
          case '用户撤销续听':
            await tester.tap(
              find.byKey(const ValueKey('hands-free-revoke-continue')),
            );
          case '用户结束':
            await tester.tap(
              find.byKey(const ValueKey('overlay-continuous-voice')),
            );
          case '后台':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.hidden,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
          case '账号变化':
            j.account = 'other';
            await tester.pumpWidget(
              MaterialApp(navigatorKey: j.nav, home: j.page()),
            );
          case '路由覆盖':
            unawaited(
              j.nav.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('其他页面')),
                ),
              ),
            );
          case '设备抢占':
            // 普通媒体属于外部使用者，不享有免手回复的续听资格。
            await j.media.acquire(Object(), () async {});
        }
        await j.pump();
        if (when == '等待') await j.respond();
        ended?.call(AgentMediaPlaybackEnd.completed);
        await j.pump();
        if (reason == '设备抢占') await j.media.close();
        if (reason == '后台') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await j.pump();
        }
        expect(
          j.source.starts,
          starts + (when == '等待' && reason == '用户撤销续听' ? 1 : 0),
          reason: '撤销续听仍可播报，但旧完成通知不能重开听写',
        );
        expect(j.voice.continuousMode, isFalse);
        if (when == '等待' && reason == '用户撤销续听') {
          expect(j.source.active, isTrue, reason: '回复仍在播报，仅撤销播完续听');
          expect(j.voice.monitoringReply, isTrue);
        } else {
          expect(j.source.active, isFalse);
        }
        await j.close();
      });
    }
  }

  testWidgets('结束听写后手动重播遇到音频流错误，立即停播并释放监听', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    await j.send();
    await j.respond();
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await j.pump();
    expect(j.source.active, isFalse);
    await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
    await j.pump();
    expect(j.voice.monitoringReply, isTrue);
    expect(j.players.last.playing, isTrue);
    j.source.stream!.addError(StateError('device unavailable'));
    await j.pump();
    expect(j.voice.monitoringReply, isFalse);
    expect(j.source.active, isFalse);
    expect(j.players.last.playing, isFalse);
    expect(j.voice.canResumeAfterReply, isFalse);
    expect(j.uploads, 0);
    expect(j.enqueues, 1);
    await j.close();
  });

  testWidgets('用户跳过剩余播放后旧播放器完成不能暂停或重开新采集', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    await j.send();
    await j.respond();
    final ended = tester
        .widget<AgentMediaPreview>(find.byType(AgentMediaPreview))
        .onPlaybackEnded!;
    await tester.tap(find.byKey(const ValueKey('hands-free-skip-playback')));
    await j.pump();
    expect(j.source.active, isTrue, reason: '跳过剩余播放后按原授权续听');
    final starts = j.source.starts;
    ended(AgentMediaPlaybackEnd.completed);
    ended(AgentMediaPlaybackEnd.failed);
    await j.pump();
    expect(j.source.starts, starts);
    expect(j.source.active, isTrue);
    await j.close();
  });

  testWidgets('无法确认关麦时不发送也不播放，保稿并提供可重试入口', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    j.source.failStop = true;
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await j.pump();
    expect(j.enqueues, 0);
    expect(j.players, isEmpty);
    expect(j.draft, '问题');
    expect(find.textContaining('无法暂停麦克风'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('overlay-continuous-voice')),
          )
          .onPressed,
      isNotNull,
    );
    j.source.failStop = false;
    await j.close();
  });

  testWidgets('原生列表后段追加失败不误报完成，不自动恢复麦克风', (tester) async {
    final j = _Journey(tester)
      ..playlist = true
      ..appendFails = true;
    await j.mount();
    await j.send();
    await j.respond();
    final player = j.players.single;
    expect(player.playing, isTrue, reason: '仍可听完已打开的第一段');
    player.finish();
    await j.pump();
    expect(j.source.active, isFalse);
    expect(j.source.starts, 2, reason: '后段缺失关闭播报监听，不进入听写');
    expect(find.textContaining('播放失败'), findsOneWidget);
    expect(find.text('回复正文'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await j.pump();
    expect(j.source.active, isTrue, reason: '用户仍可明确恢复采集');
    await j.close();
  });

  testWidgets('完成时停止播放器失败不续听，释放后可手动恢复', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    await j.send();
    await j.respond();
    j.players.last.finish();
    await j.pump();
    j.players.last.stopFailures = 1;
    j.players.last.finish();
    await j.pump();
    expect(j.source.active, isFalse);
    expect(j.source.starts, 2);
    expect(find.textContaining('播放失败'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await j.pump();
    expect(j.source.active, isTrue);
    await j.close();
  });

  for (final action in [
    'hands-free-revoke-continue',
    'overlay-continuous-voice',
  ]) {
    testWidgets('显式 $action 后按钮重播可出声，完成后仍保持关麦', (tester) async {
      final j = _Journey(tester);
      await j.mount();
      await j.send();
      await j.respond();
      await tester.tap(find.byKey(ValueKey(action)));
      await j.pump();
      final starts = j.source.starts;
      await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
      await j.pump();
      expect(j.players.last.playing, isTrue);
      j.players.last.finish();
      await j.pump();
      j.players.last.finish();
      await j.pump();
      expect(j.source.active, isFalse);
      expect(
        j.source.starts,
        starts + (action == 'overlay-continuous-voice' ? 1 : 0),
        reason: '仍在播报时复用监听，已结束后重播只开一次监听',
      );
      expect(j.enqueues, 1);
      await j.close();
    });
  }

  for (final status in [
    QuickCaptureTtsStatus.disabled,
    QuickCaptureTtsStatus.failed,
    QuickCaptureTtsStatus.timedOut,
  ]) {
    testWidgets('$status 正文降级后仅有效会话续听', (tester) async {
      final j = _Journey(tester);
      await j.mount();
      await j.send();
      await j.respond(status: status, audio: false);
      expect(find.text('回复正文'), findsOneWidget);
      expect(j.source.active, isTrue);
      expect(j.source.starts, 2);
      await j.close();
    });
  }

  testWidgets('自动播报关闭时文字回复后续听；明确按钮重播切换到播报监听', (tester) async {
    final j = _Journey(tester)..autoPlay = false;
    await j.mount();
    await j.send();
    await j.respond();
    expect(j.source.active, isTrue);
    expect(j.players, isEmpty);
    await tester.tap(find.byKey(const ValueKey('hands-free-replay-reply')));
    await j.pump();
    expect(j.source.active, isTrue);
    expect(j.voice.monitoringReply, isTrue);
    j.players.last.finish();
    await j.pump();
    j.players.last.finish();
    await j.pump();
    expect(j.source.active, isTrue);
    expect(j.enqueues, 1);
    await j.close();
  });

  for (final failure in ['下载', '播放器', '播报监听']) {
    testWidgets('$failure 失败显示可执行恢复入口且不循环开麦', (tester) async {
      final j = _Journey(tester);
      await j.mount();
      await j.send();
      if (failure == '下载') j.downloadFails = true;
      if (failure == '播报监听') j.source.failStart = true;
      await j.respond();
      if (failure == '播放器') {
        j.players.last.fail();
        await j.pump();
      }
      final starts = j.source.starts;
      expect(j.source.active, isFalse);
      // 采集开关搬到顶栏后是图标按钮：可点性与语义由 tooltip 承载
      // （图标不单独承担语义，§11.24），不再有「开始听」文字标签。
      final toggle = tester.widget<IconButton>(
        find.byKey(const ValueKey('overlay-continuous-voice')),
      );
      expect(toggle.tooltip, '开始听');
      expect(toggle.onPressed, isNotNull);
      await j.pump();
      expect(j.source.starts, starts);
      j.source.failStart = false;
      await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
      await j.pump();
      expect(j.source.active, isTrue);
      expect(j.enqueues, 1);
      await j.close();
    });
  }
}
