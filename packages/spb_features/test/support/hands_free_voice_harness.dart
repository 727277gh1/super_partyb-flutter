/// 免手语音回复/口令旅程测试的共享夹具。
///
/// 从 `hands_free_voice_reply_journey_test.dart` 抽出（§6.27 测试文件 ≤1500 行）：
/// 回复旅程与等待期/状态口令两个测试文件共用同一套假音频源、播放器与页面装配。
library;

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

class HandsFreeVoiceSource implements PcmAudioSource {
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

class HandsFreeVoicePlayer extends MediaPlayback {
  HandsFreeVoicePlayer(this.journey);
  final HandsFreeVoiceJourney journey;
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

class HandsFreeVoiceReply extends QuickCaptureVoiceReply {
  HandsFreeVoiceReply()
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

class HandsFreeJourneyTts implements SystemTts {
  HandsFreeJourneyTts(this.spoken);
  final List<String> spoken;
  @override
  Future<void> speak(String text) async => spoken.add(text);
  @override
  Future<void> stop() async {}
}

class HandsFreeNoDrop implements DragDropCapability {
  @override
  bool get isSupported => false;
  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile>) onFiles,
    void Function(bool)? onHoverChanged,
  }) => child;
}

AgentFileItem handsFreeAudio(int part) => AgentFileItem(
  id: 'p$part',
  createdAt: DateTime.utc(2026),
  relativePath: 'reports/tts/t/speech_t_$part.mp3',
  fileName: 'speech_t_$part.mp3',
  displayName: '回复第$part段',
  action: 'created',
  ufsFileId: 'file-$part',
  ttsKind: TtsStreamKind.reply,
);

class HandsFreeVoiceJourney {
  HandsFreeVoiceJourney(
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
  final source = HandsFreeVoiceSource();
  late final VoiceActivationController voice;
  late final MediaPlaybackCoordinator media;
  final reply = HandsFreeVoiceReply();
  final players = <HandsFreeVoicePlayer>[];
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
    systemTts: statusTts ? HandsFreeJourneyTts(spoken) : null,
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
      final p = HandsFreeVoicePlayer(this);
      players.add(p);
      return p;
    },
    onClose: () {},
    dragDrop: HandsFreeNoDrop(),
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
        audio: audio ? [handsFreeAudio(1), handsFreeAudio(2)] : [],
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
