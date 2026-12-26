import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
        // 免手播报要么在专用监听里出声，要么麦克风已关；不能一边连续听写
        // 一边外放（桌面端没有回声消除）。
        expectSync(
          journey.voice.monitoringReply || !journey.source.active,
          isTrue,
          reason: '免手播报不能在可转写的连续听写中出声',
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
  void Function(List<ReplyStep>)? deliverSteps;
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
  }) {
    deliverText = onReplyText;
    deliverDelta = onReplyDelta;
    deliverAudio = onAudio;
    deliverNarration = onNarration;
    deliverSteps = onSteps;
    runs++;
    return result.future;
  }
}

class _JourneyTts implements SystemTts {
  _JourneyTts(this.spoken);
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
    bool muteDuringPlayback = false,
    Future<LocalVoiceCommand?> Function(Uint8List)? recognize,
  }) {
    voice = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      loadMuteDuringPlayback: () async => muteDuringPlayback,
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
  final modeChanges = <VoiceHandsFreeDeliveryMode>[];
  bool autoPlay = true;
  bool downloadFails = false;
  bool playlist = false;
  bool appendFails = false;
  bool statusTts = false;
  final spoken = <String>[];
  Future<void> pump() async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(source.overlap, isFalse, reason: '提交时若还在可转写的连续听写，外放的 TTS 就会被当成用户输入');
  }

  Widget page() => AssistantPage(
    autoStartVoice: true,
    initialText: '问题',
    autofocus: false,
    voiceActivation: voice,
    handsFreeTtsEnabled: autoPlay,
    handsFreeStatusTtsEnabled: statusTts,
    onHandsFreeDeliveryModeChanged: modeChanges.add,
    systemTts: statusTts ? _JourneyTts(spoken) : null,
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
          // 全程监听（§11.30）：提交时麦克风可以开着，但必须已经切成只跑
          // 离线口令的监听；仍在连续听写就等于把 TTS 采进草稿。
          if (source.active && !voice.monitoringReply) source.overlap = true;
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

  Future<void> send({bool monitoring = true}) async {
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await pump();
    expect(
      enqueues,
      1,
      reason:
          'phase=${voice.phase}, source=${source.active}, draft=$draft, status=${tester.widget<Text>(find.byKey(const ValueKey("hands-free-status"))).data}',
    );
    expect(reply.runs, 1);
    if (monitoring) {
      expect(voice.monitoringReply, isTrue, reason: '发送后麦克风不关，改成只跑离线口令的监听');
    }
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

  /// 说一句被本地口令识别器判成 [command] 的话（§11.47 的新口令）。
  Future<void> sayCommand() async {
    final stream = startPhrase();
    await pump();
    for (var i = 0; i < voice.continuousConfig.silenceFrames; i++) {
      stream.add(Uint8List(640));
    }
    await pump();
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

  testWidgets('语音口令「播放第二段语音」直接跳到第二段，不把口令写进草稿', (tester) async {
    final j = _Journey(tester)..autoPlay = false;
    await j.mount();
    await j.send();
    await j.respond();
    expect(j.players, isEmpty, reason: '关闭自动播报后不自动挂播放器');
    expect(j.voice.monitoringReply, isFalse);
    expect(j.voice.continuousMode, isTrue);

    await j.speak('播放第二段语音');

    expect(j.players, hasLength(1));
    final player = j.players.single;
    expect(player.opened.last, 'speech_t_2.mp3');
    expect(player.playing, isTrue);
    expect(j.draft, '', reason: '页面动作口令不能写进草稿');
    await j.close();
  });

  testWidgets('紧凑播放条调速不重建播放器、不中断本轮口令监听', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    await j.send();
    await j.respond();
    final player = j.players.single;
    final stream = j.source.stream;
    await tester.tap(find.byTooltip('分段与播放速度'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1 / 2 段'), findsOneWidget);
    await tester.tap(find.text('1.5×'));
    await tester.pumpAndSettle();
    expect(j.players.single, same(player));
    expect(player.rate, 1.5);
    expect(player.playing, isTrue);
    expect(j.voice.monitoringReply, isTrue);
    expect(j.source.stream, same(stream));
    await j.close();
  });

  testWidgets('分段播放中撤销本轮播报，先恢复等待口令，再在完整正文后恢复听写', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    await j.send();
    j.reply.deliverDelta!('生成中');
    j.reply.deliverAudio!([_audio(1)]);
    await j.pump();
    expect(j.players.single.playing, isTrue);
    await tester.tap(find.byTooltip('本次不播报'));
    await j.pump();
    expect(j.players.single.playing, isFalse);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '正在思考',
      reason: '语音模式主状态只报状态；口令说明已改为按需弹层',
    );
    expect(j.voice.monitoringReply, isTrue);
    j.reply.deliverText!('回复正文');
    await j.pump();
    expect(j.voice.monitoringReply, isFalse);
    expect(j.voice.continuousMode, isTrue);
    await j.respond();
    expect(j.players, hasLength(1));
    expect(j.enqueues, 1);
    await j.close();
  });

  testWidgets('静音回复增量可阅读，完整正文到达后才恢复收音', (tester) async {
    final j = _Journey(tester)..autoPlay = false;
    await j.mount();
    await j.send();
    j.reply.deliverDelta!('生成中的正文');
    await j.pump();
    expect(find.text('生成中的正文'), findsOneWidget);
    // 全程监听（§11.30）：等待期间麦克风不关，只跑离线口令。
    expect(j.voice.monitoringReply, isTrue);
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
    expect(j.source.starts, 2, reason: '提交时就切成只听口令的监听');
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
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '正在回答',
    );
    p.finish();
    await j.pump();
    expect(
      p.opened,
      ['speech_t_1.mp3', 'speech_t_2.mp3'],
      reason:
          'phase=${j.voice.phase} suspended=${j.voice.replySuspended} status=${tester.widget<Text>(find.byKey(const ValueKey("hands-free-status"))).data}',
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

  testWidgets('播报关麦仅关闭播放期采集，跨段保持关闭，重播跳过后也只恢复一次', (tester) async {
    final j = _Journey(tester, muteDuringPlayback: true);
    await j.mount();
    await j.send();
    expect(j.source.active, isTrue, reason: '等待仍能说算了');
    await j.respond();
    final player = j.players.single;
    expect(player.playing, isTrue);
    expect(j.source.active, isFalse);
    expect(j.voice.monitoringReply, isFalse);
    expect(find.text('播报中 · 已关麦'), findsOneWidget);
    player.finish();
    await j.pump();
    expect(player.opened.last, 'speech_t_2.mp3');
    expect(j.source.active, isFalse);
    expect(j.source.starts, 2);
    player.finish();
    await j.pump();
    expect(j.voice.continuousMode, isTrue);
    expect(j.source.starts, 3);
    await j.speak('再读一遍刚才的回答');
    expect(j.players.last.playing, isTrue);
    expect(j.source.active, isFalse);
    await tester.tap(find.byKey(const ValueKey('hands-free-skip-playback')));
    await j.pump();
    expect(j.voice.continuousMode, isTrue);
    expect(j.source.starts, 4);
    expect(j.uploads, 0);
    await j.close();
  });

  testWidgets('等待期被播报策略关麦：按钮说「已关麦」而不是「无法开麦」', (tester) async {
    final j = _Journey(tester, muteDuringPlayback: true);
    await j.mount();
    await j.send();
    // 模拟等待期被播报策略关麦（未建立口令监听），并触发一次页面重建。
    await j.voice.suspendForReply();
    j.reply.deliverDelta?.call('回复片段');
    await j.pump();
    expect(find.text('等待回复 · 已关麦'), findsOneWidget);
    expect(find.text('已关麦'), findsOneWidget);
    expect(find.text('无法开麦'), findsNothing);
    expect(
      tester
          .widget<TextButton>(
            find.byKey(const ValueKey('overlay-continuous-voice')),
          )
          .onPressed,
      isNull,
      reason: '等待期播报策略关麦时不能假装能重开',
    );
    await j.close();
  });

  testWidgets('播报关麦时底部控制条仍能停播并撤销续听', (tester) async {
    final j = _Journey(tester, muteDuringPlayback: true);
    await j.mount();
    await j.send();
    await j.respond();
    final player = j.players.single;
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await j.pump();
    expect(player.playing, isFalse);
    expect(j.voice.replySuspended, isFalse);
    expect(j.source.active, isFalse);
    expect(j.source.starts, 2);
    await j.close();
  });

  testWidgets('播报关麦失败时不开始外放', (tester) async {
    final j = _Journey(tester, muteDuringPlayback: true);
    await j.mount();
    await j.send();
    j.source.failStop = true;
    await j.respond();
    expect(j.players.where((player) => player.opened.isNotEmpty), isEmpty);
    expect(j.voice.canResumeAfterReply, isFalse);
    j.source.failStop = false;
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
        // 等待期间麦克风不关：只听口令，不回填草稿（§11.30）。
        expect(j.voice.monitoringReply, isTrue);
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
        case LocalVoiceCommand.progress:
        case LocalVoiceCommand.help:
        case LocalVoiceCommand.modeText:
        case LocalVoiceCommand.modeVoice:
          // §11.47：这三类口令在听写期也生效，口令本身不能变成草稿正文。
          expect(j.draft, draft);
        case LocalVoiceCommand.skipPlayback:
        case LocalVoiceCommand.stopPlayback:
        case LocalVoiceCommand.cancelWait:
        case LocalVoiceCommand.replyMuteOnce:
          // 不在回复轮次里：停止类口令不生效，仍走完整转写。
          expect(j.draft, contains('普通话语'));
      }
      final fallsThroughToAsr = const {
        LocalVoiceCommand.skip,
        LocalVoiceCommand.skipPlayback,
        LocalVoiceCommand.stopPlayback,
        LocalVoiceCommand.cancelWait,
        LocalVoiceCommand.replyMuteOnce,
      }.contains(command);
      expect(j.uploads, fallsThroughToAsr ? 1 : 0);
      const keepsDraft = {
        LocalVoiceCommand.replay,
        LocalVoiceCommand.pause,
        LocalVoiceCommand.progress,
        LocalVoiceCommand.help,
        LocalVoiceCommand.modeText,
        LocalVoiceCommand.modeVoice,
      };
      if (keepsDraft.contains(command)) {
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

  for (final reason in ['用户结束', '后台', '账号变化', '路由覆盖', '设备抢占']) {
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
        if (reason == '后台') {
          // 回前台按 §11.30/§11.49 重新开麦；这是新的听写会话，不是旧回复轮次复活。
          expect(j.source.starts, starts + 1, reason: '助手页回前台自动恢复监听');
          expect(j.voice.continuousMode, isTrue);
          expect(j.voice.monitoringReply, isFalse, reason: '旧回复监听不能复活');
          expect(j.source.active, isTrue);
        } else {
          expect(j.source.starts, starts, reason: '旧完成通知不能重开听写');
          expect(j.voice.continuousMode, isFalse);
          expect(j.source.active, isFalse);
        }
        await j.close();
      });
    }
  }

  testWidgets('重播遇到音频流错误，立即停播并释放监听', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    await j.send();
    await j.respond();
    j.players.last.finish();
    await j.pump();
    j.players.last.finish();
    await j.pump();
    expect(j.voice.continuousMode, isTrue, reason: '播完回到听写');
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
    expect(
      tester
          .widget<AssistantAvatar>(
            find.byKey(const ValueKey('hands-free-agent-avatar')),
          )
          .reaction
          ?.type,
      AssistantAvatarReactionType.skip,
      reason: '跳过剩余播放后头像应给一次短反应',
    );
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
          .widget<TextButton>(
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

  for (final action in ['overlay-continuous-voice']) {
    testWidgets('显式 $action 结束听写后重播仍出声，但不再开麦', (tester) async {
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
      expect(j.voice.monitoringReply, isFalse, reason: '用户刚让麦克风闭嘴，重播不能把它重新打开');
      j.players.last.finish();
      await j.pump();
      j.players.last.finish();
      await j.pump();
      expect(j.source.active, isFalse);
      expect(j.source.starts, starts, reason: '重播全程不开麦');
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

  testWidgets('提交时开不了监听只降级成没有语音控制，不拦发送也不假装在听', (tester) async {
    final j = _Journey(tester);
    await j.mount();
    // 全程监听下监听在提交时就打开：开不了只降级，不是发送失败（§11.30）。
    j.source.failStart = true;
    await j.send(monitoring: false);
    expect(j.enqueues, 1);
    expect(j.source.active, isFalse);
    expect(find.text('无法开麦'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(
            find.byKey(const ValueKey('overlay-continuous-voice')),
          )
          .onPressed,
      isNull,
      reason: '本轮命令监听没建立，等待/播报期间不能假装能重开',
    );
    j.source.failStart = false;
    await j.respond();
    expect(find.text('回复正文'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('hands-free-status'))).data,
      '麦克风未开启',
      reason: '本轮没有命令监听：状态行必须说真话',
    );
    expect(j.players.single.playing, isTrue, reason: '仍然要播报');
    j.players.single.finish();
    await j.pump();
    expect(j.source.active, isFalse, reason: '本轮没有语音控制，播完也不开麦');
    expect(j.enqueues, 1);
    await j.close();
  });

  // 全程监听（§11.30）：回复轮次里麦克风不关，只跑离线口令。
  // 口令生效后必须出声确认（§11.43）：免手场景里用户不看状态行。
  for (final (command, resumes, cue) in [
    (LocalVoiceCommand.skipPlayback, true, '已跳过剩余播放'),
    (LocalVoiceCommand.stopPlayback, false, '已停止播报，麦克风已关闭'),
    (LocalVoiceCommand.replyMuteOnce, true, '本轮不播报'),
  ]) {
    testWidgets('播报中说 ${command.name} 停掉播报（回到听=$resumes）', (tester) async {
      final j = _Journey(tester, recognize: (_) async => command)
        ..statusTts = true;
      await j.mount();
      await j.send();
      await j.respond();
      final player = j.players.single;
      expect(player.playing, isTrue);
      final stream = j.startPhrase();
      for (var i = 0; i < 60; i++) {
        stream.add(Uint8List(640));
      }
      await j.pump();
      expect(j.uploads, 0, reason: '播报期只听口令，不上传音频');
      expect(j.draft, isEmpty, reason: '播报期说的话不能进草稿');
      expect(player.playing, isFalse, reason: '口令应停掉播报');
      expect(j.spoken, contains(cue), reason: '口令生效要有固定短句确认');
      expect(j.voice.monitoringReply, isFalse);
      expect(j.voice.continuousMode, resumes);
      if (!resumes) {
        expect(j.source.active, isFalse, reason: '「停止」同时暂停监听');
      }
      await j.close();
    });
  }

  testWidgets('等待回复中说“不播了”只撤本轮自动播报，不再自动出声', (tester) async {
    final j = _Journey(
      tester,
      recognize: (_) async => LocalVoiceCommand.replyMuteOnce,
    )..statusTts = true;
    await j.mount();
    await j.send();
    final stream = j.startPhrase();
    for (var i = 0; i < 60; i++) {
      stream.add(Uint8List(640));
    }
    await j.pump();
    expect(j.uploads, 0, reason: '等待期只听口令，不上传音频');
    expect(j.spoken, contains('本轮不播报'));
    await j.respond();
    expect(j.players, isEmpty, reason: '本轮已撤自动播报，不能又自动出声');
    await j.close();
  });

  testWidgets('等待回复中说“算了”停止本地等待并继续听', (tester) async {
    final j = _Journey(
      tester,
      recognize: (_) async => LocalVoiceCommand.cancelWait,
    )..autoPlay = false;
    await j.mount();
    await j.send();
    final stream = j.startPhrase();
    for (var i = 0; i < 60; i++) {
      stream.add(Uint8List(640));
    }
    await j.pump();
    expect(j.uploads, 0);
    expect(j.reply.runs, 1, reason: '已发出的消息不撤回');
    expect(j.voice.continuousMode, isTrue, reason: '停止等待后接着听');
    expect(find.textContaining('已停止本地等待'), findsOneWidget);
    await j.close();
  });

  testWidgets('等待回复中说普通句子只回提示，不进草稿也不上传', (tester) async {
    final j = _Journey(tester, transcript: '这句不该进草稿')..autoPlay = false;
    await j.mount();
    await j.send();
    final stream = j.startPhrase();
    for (var i = 0; i < 60; i++) {
      stream.add(Uint8List(640));
    }
    await j.pump();
    expect(j.uploads, 0, reason: '等待期不跑 ASR：否则只能等 TTS 回采进草稿');
    expect(j.draft, isEmpty);
    expect(
      find.text('正在等回复，这句没有收；可以说“算了”或“不播了”'),
      findsOneWidget,
      reason: '不提示就会被当成“在排队”',
    );
    await j.close();
  });

  testWidgets('思考期无旁白时 8 秒后念一句固定提示，只念一次', (tester) async {
    final j = _Journey(tester)..statusTts = true;
    await j.mount();
    await j.send();
    expect(j.spoken, isNot(contains('还在处理，请稍等')));
    await tester.pump(const Duration(seconds: 8));
    expect(j.spoken, contains('还在处理，请稍等'));
    await tester.pump(const Duration(seconds: 10));
    expect(
      j.spoken.where((line) => line == '还在处理，请稍等'),
      hasLength(1),
      reason: '同一轮静默只补一句，不能变成计时器播报',
    );
    await j.close();
  });

  testWidgets('正文到达后不再补「还在处理」', (tester) async {
    final j = _Journey(tester)..statusTts = true;
    await j.mount();
    await j.send();
    j.reply.deliverText!('回复正文');
    await j.pump();
    await tester.pump(const Duration(seconds: 8));
    expect(j.spoken, isNot(contains('还在处理，请稍等')));
    await j.close();
  });

  testWidgets('工具步骤开始按动作念固定短句，不念工具名或参数', (tester) async {
    final j = _Journey(tester)..statusTts = true;
    await j.mount();
    await j.send();
    final before = j.spoken.length;
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件']);
    await j.close();
  });

  testWidgets('同一轮工具步骤变化按 8 秒限频，最多 3 句', (tester) async {
    final j = _Journey(tester)..statusTts = true;
    await j.mount();
    await j.send();
    final before = j.spoken.length;
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件'], reason: '间隔不足 8 秒不重复提示');
    await tester.pump(const Duration(seconds: 8));
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.command, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件', '正在执行命令']);
    await tester.pump(const Duration(seconds: 8));
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.completed, count: 1),
      (
        action: ReplyAction.command,
        state: ReplyActionState.completed,
        count: 1,
      ),
      (action: ReplyAction.edit, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['正在查看文件', '正在执行命令', '正在修改文件']);
    await tester.pump(const Duration(seconds: 8));
    j.reply.deliverSteps!([
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.web, state: ReplyActionState.completed, count: 1),
      (
        action: ReplyAction.command,
        state: ReplyActionState.completed,
        count: 1,
      ),
      (action: ReplyAction.edit, state: ReplyActionState.completed, count: 1),
      (action: ReplyAction.write, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), [
      '正在查看文件',
      '正在执行命令',
      '正在修改文件',
    ], reason: '一轮最多 3 句，不能变成工具名播报');
    await j.close();
  });

  testWidgets('工具步骤失败只念一次错误提示', (tester) async {
    final j = _Journey(tester)..statusTts = true;
    await j.mount();
    await j.send();
    final before = j.spoken.length;
    j.reply.deliverSteps!([
      (action: ReplyAction.command, state: ReplyActionState.failed, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['有一步没成功，仍在继续']);
    j.reply.deliverSteps!([
      (action: ReplyAction.command, state: ReplyActionState.failed, count: 2),
      (action: ReplyAction.read, state: ReplyActionState.failed, count: 1),
    ]);
    await j.pump();
    expect(j.spoken.sublist(before), ['有一步没成功，仍在继续']);
    await j.close();
  });

  testWidgets('等待回复连续忽略语音只强提示一次，冷却后恢复', (tester) async {
    final sounds = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemSound.play') sounds.add('${call.arguments}');
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final j = _Journey(tester)..autoPlay = false;
    await j.mount();
    await j.send();
    Future<void> ignoredPhrase() async {
      final stream = j.startPhrase();
      for (var i = 0; i < 70; i++) {
        stream.add(Uint8List(640));
      }
      await j.pump();
    }

    final baseline = sounds.length;
    await ignoredPhrase();
    expect(find.text('正在等回复，这句没有收；可以说“算了”或“不播了”'), findsOneWidget);
    expect(sounds, hasLength(baseline + 1));
    await ignoredPhrase();
    expect(sounds, hasLength(baseline + 1), reason: '冷却期内重复忽略不能反复强提示');
    await tester.pump(const Duration(seconds: 3));
    await ignoredPhrase();
    expect(sounds, hasLength(baseline + 2), reason: '冷却结束后仍可再次提示');
    await j.close();
  });

  for (final failure in ['下载', '播放器']) {
    testWidgets('$failure 失败显示可执行恢复入口且不循环开麦', (tester) async {
      final j = _Journey(tester);
      await j.mount();
      await j.send();
      if (failure == '下载') j.downloadFails = true;
      await j.respond();
      if (failure == '播放器') {
        j.players.last.fail();
        await j.pump();
      }
      final starts = j.source.starts;
      expect(j.source.active, isFalse);
      final toggle = tester.widget<TextButton>(
        find.byKey(const ValueKey('overlay-continuous-voice')),
      );
      expect(find.text('开始听'), findsOneWidget);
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

  // §11.47：进度、口令清单与交付形态的语音口令。
  testWidgets('「做到哪了」空闲时说没在处理，等待期念当前一步的固定短句', (tester) async {
    final j = _Journey(
      tester,
      recognize: (_) async => LocalVoiceCommand.progress,
    )..statusTts = true;
    await j.mount();
    final draft = j.draft;
    await j.sayCommand();
    expect(j.spoken, contains('现在没有在处理'));
    expect(j.draft, draft, reason: '口令不能进草稿');
    expect(j.uploads, 0);

    await j.send();
    j.reply.deliverSteps!([
      (action: ReplyAction.web, state: ReplyActionState.running, count: 1),
    ]);
    await j.pump();
    final before = j.spoken.length;
    final afterSend = j.draft;
    await j.sayCommand();
    expect(j.spoken.sublist(before), ['正在搜索网络资料']);
    expect(j.draft, afterSend);
    expect(j.uploads, 0, reason: '等待期只听口令，不上传音频');
    await j.close();
  });

  testWidgets('「我能做什么」打开口令清单并出声确认', (tester) async {
    final j = _Journey(tester, recognize: (_) async => LocalVoiceCommand.help)
      ..statusTts = true;
    await j.mount();
    final draft = j.draft;
    await j.sayCommand();
    expect(
      find.byKey(const ValueKey('hands-free-command-help')),
      findsOneWidget,
    );
    expect(j.spoken, contains('口令清单已打开'));
    expect(j.draft, draft);
    // 清单里按当前相位列出新口令，用户不必猜。
    expect(find.text('做到哪了'), findsOneWidget);
    expect(find.text('文字模式'), findsOneWidget);
    await j.close();
  });

  for (final (command, mode, cue) in [
    (LocalVoiceCommand.modeText, VoiceHandsFreeDeliveryMode.text, '已切到文字模式'),
    (LocalVoiceCommand.modeVoice, VoiceHandsFreeDeliveryMode.voice, '已切到语音模式'),
  ]) {
    testWidgets('「${command.name}」换交付形态并出声确认', (tester) async {
      final j = _Journey(tester, recognize: (_) async => command)
        ..statusTts = true;
      await j.mount();
      if (mode == VoiceHandsFreeDeliveryMode.voice) {
        // 默认就是语音模式：先说「文字模式」切过去，再切回来。
        j.modeChanges.clear();
      }
      final draft = j.draft;
      await j.sayCommand();
      expect(j.draft, draft, reason: '口令不能进草稿');
      expect(j.uploads, 0);
      expect(
        j.spoken.last,
        mode == VoiceHandsFreeDeliveryMode.voice ? '现在就是语音模式' : cue,
      );
      expect(
        j.modeChanges,
        mode == VoiceHandsFreeDeliveryMode.voice ? isEmpty : [mode],
      );
      await j.close();
    });
  }

  testWidgets('换交付形态口令不改变麦克风与自动播报', (tester) async {
    final j = _Journey(
      tester,
      recognize: (_) async => LocalVoiceCommand.modeText,
    );
    await j.mount();
    await j.sayCommand();
    expect(j.modeChanges, [VoiceHandsFreeDeliveryMode.text]);
    expect(j.source.active, isTrue, reason: '切形态不能顺手关麦或开麦');
    expect(j.voice.monitoringReply, isFalse);
    expect(j.autoPlay, isTrue);
    expect(
      find.byKey(const ValueKey('hands-free-composer-expanded')),
      findsOneWidget,
    );
    await j.close();
  });
}
