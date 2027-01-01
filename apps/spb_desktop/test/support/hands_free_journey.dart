// 两端保留相同旅程场景；仅 provider/router/harness 导入属于各宿主。
//
// ⚠️ 与 `apps/spb_mobile/test/support/hands_free_journey.dart` **同源但不同步**：
// 两端只能各自 import 自己的包（跨包相对导入会被分析器拒绝），而本文件的差异
// 不止 import——桌面端多一段 `_Caps`（窗口展示目标 + 托盘动作目标）与
// `capabilities: caps` 注入。故**未**登记进 `tools/check_test_support_sync.sh`
// 的逐字节比对清单（登记了会永远红）。
//
// 该守卫管不到这里 ⇒ **改旅程场景（步骤、断言、假源）时两边一起改**，
// 只有「_Caps / capabilities / 包名导入」这三块允许不同。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_desktop/providers.dart';
import 'package:spb_desktop/router.dart';

import 'desktop_harness.dart';

class _Caps extends FakeDesktopCapabilities
    implements WindowDisplayTarget, TrayActionTarget {
  void Function(WindowRole)? show;
  @override
  bool trayAvailable = true;
  @override
  Future<void> popUpTrayContextMenu() async {}
  @override
  Future<void> setHideOnClose(bool value) async {}
  @override
  void registerTrayAction(String id, void Function() action) {}

  @override
  set onShowWindow(void Function(WindowRole)? value) => show = value;
  @override
  set onHideWindow(void Function(WindowRole)? value) {}
  @override
  Future<void> showWindow(WindowRole role) async {
    show?.call(role);
  }
}

class _Source implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  bool disposed = false;
  @override
  Future<Stream<Uint8List>> start() async {
    stream = StreamController(sync: true, onCancel: () async {});
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    final previous = stream;
    stream = null;
    unawaited(previous?.close());
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await stop();
  }
}

class _Decision extends VoiceDecisionApi {
  _Decision() : super(Dio());
  int calls = 0;
  @override
  Future<VoiceDecisionResponse> decide(
    VoiceDecisionRequest r, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDecisionApi.defaultBudget,
  }) async {
    calls++;
    final top = r.latestText.contains('改')
        ? VoiceIntent.edit
        : VoiceIntent.append;
    return VoiceDecisionResponse(
      sessionId: r.sessionId,
      utteranceId: r.utteranceId,
      baseRevision: r.baseRevision,
      decisionId: 'd$calls',
      candidates: [
        for (final intent in VoiceIntent.values)
          VoiceIntentCandidate(
            intent: intent,
            score: intent == top ? 0.9 : 0.1 / 6,
          ),
      ],
      margin: 0.9 - 0.1 / 6,
      concentration: 0.9,
      negatedOrConditional: VoiceEvidence.no,
      compoundOrAmbiguous: VoiceEvidence.no,
      requiresClarification: false,
      modelVersion: 'fake',
      policyVersion: 'fake',
    );
  }
}

class _Edit extends VoiceDraftEditApi {
  _Edit() : super(Dio());
  int calls = 0;
  @override
  Future<VoiceDraftEditResponse> edit(
    VoiceDraftEditRequest r, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDraftEditApi.defaultBudget,
  }) async {
    calls++;
    return VoiceDraftEditResponse(
      sessionId: r.sessionId,
      utteranceId: r.utteranceId,
      baseRevision: r.baseRevision,
      resultText: '周四开会',
      changes: const [],
      warnings: const [],
      modelVersion: 'fake',
      policyVersion: 'fake',
    );
  }
}

class _Speech extends SpeechApi {
  _Speech() : super(Dio());
  @override
  Future<SpeechTranscription> transcribe({
    required List<int> audio,
    required String filename,
    required String contentType,
    CancelToken? cancelToken,
    Duration? totalBudget,
  }) async => const SpeechTranscription(text: '测试');
}

class _Api extends ChatApi {
  _Api(super.dio);
  String request = '';
  int enqueues = 0;
  int replyReads = 0;
  final submissions = <({String text, List<String> attachments})>[];
  bool unknown = false;
  Completer<CursorPage<ChatEvent>>? delayed;
  final now = DateTime.utc(2026);
  @override
  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) async {
    expect(enableGroupTts, isTrue);
    request = clientRequestId!;
    enqueues++;
    submissions.add((text: input, attachments: List.of(attachments)));
    if (unknown) {
      throw const NetworkError('连接中断');
    }
    await super.enqueueQuickCapture(
      input: input,
      attachments: attachments,
      clientRequestId: clientRequestId,
      enableGroupTts: enableGroupTts,
    );
  }

  @override
  Future<List<ChatTurnSummary>> listMyTurns({
    int limit = 50,
    int? days,
    String? status,
    String? source,
    String? groupId,
  }) async {
    replyReads++;
    return [
      ChatTurnSummary(
        turnId: 't',
        groupId: 'g',
        inputPreview: '',
        status: 'completed',
        source: TurnSource.fromServer('direct'),
        createdAt: now,
      ),
    ];
  }

  @override
  Future<ChatTurn> getTurn(String turnId) async => ChatTurn(
    id: 't',
    groupId: 'g',
    userId: 'usr_TEST',
    requestId: 'mq-usr_TEST:$request',
    inputText: '周四开会',
    status: 'completed',
    fanoutCount: 1,
    completedCount: 1,
    errorCount: 0,
    createdAt: now,
  );
  @override
  Future<ChatGroup> getGroup(String groupId) async => ChatGroup(
    id: 'g',
    userId: 'usr_TEST',
    title: '群',
    status: 'active',
    createdAt: now,
    updatedAt: now,
    metadata: const {
      'tts': {'enabled': true},
    },
  );
  CursorPage<ChatEvent> get page => CursorPage(
    items: [
      event(EventTypes.userMessage, 1, {'request_id': 'mq-usr_TEST:$request'}),
      event(EventTypes.message, 2, {'content': '同一请求的群回复正文'}),
      event(EventTypes.done, 3, {}),
      event(EventTypes.agentFileCreated, 4, {
        'relative_path': 'reports/tts/t/speech_t_1.mp3',
        'ufs_file_id': 'f1',
        'mime_type': 'audio/mpeg',
      }),
      event(EventTypes.agentFileCreated, 5, {
        'relative_path': 'reports/tts/t/speech_t_2.mp3',
        'ufs_file_id': 'f2',
        'mime_type': 'audio/mpeg',
      }),
      event(EventTypes.ttsCompleted, 6, {'parts': 2}),
    ],
  );
  ChatEvent event(String type, int seq, Map<String, dynamic> payload) =>
      ChatEvent(
        eventId: 'e$seq',
        userId: 'usr_TEST',
        groupId: 'g',
        turnId: 't',
        eventType: type,
        seq: seq,
        globalSeq: seq,
        source: 'agent',
        createdAt: now,
        payload: payload,
      );
  @override
  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int? limit,
    String? beforeGlobalSeq,
  }) async => delayed == null ? page : delayed!.future;
}

class _Ufs extends UfsApi {
  _Ufs() : super(Dio());
  int downloads = 0;
  @override
  Future<UfsDownloadStream> downloadStream(
    String fileId, {
    String? ifNoneMatch,
  }) async {
    downloads++;
    return UfsDownloadStream(
      notModified: false,
      bytes: Stream.value([fileId == 'f1' ? 1 : 2]),
      contentType: 'audio/mpeg',
    );
  }
}

class _Player extends MediaPlayback {
  _Player(this.media, this.source, this.voice);
  final MediaPlaybackCoordinator media;
  final _Source Function() source;
  final VoiceActivationController Function() voice;
  bool overlap = false;
  bool reply = false;
  bool closed = false;
  String? _path;
  final parts = <int>[];
  @override
  bool playing = false;
  @override
  bool completed = false;
  @override
  bool get buffering => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 4);
  @override
  double get rate => 1;
  @override
  String? get error => null;
  @override
  void setHandsFreeReply(bool value) => reply = value;
  @override
  Future<void> open(String path) async {
    if (source().stream != null && !voice().monitoringReply) overlap = true;
    final part = (await File(path).readAsBytes()).single;
    await media.acquire(
      this,
      () async {
        playing = false;
      },
      handsFreeReply: reply,
      start: () async {
        expectSync(voice().monitoringReply, isTrue);
        expectSync(source().stream, isNotNull);
        _path = path;
        parts.add(part);
        playing = true;
        completed = false;
      },
    );
  }

  @override
  Future<void> play() => open(_path!);
  @override
  Future<void> pause() => media.deactivate(this, () async {
    playing = false;
  });
  @override
  Future<void> stop() => media.deactivate(this, () async {
    playing = false;
    completed = false;
  });
  @override
  Future<void> seek(Duration p) async {}

  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> close() async {
    await stop();
    closed = true;
  }

  @override
  Widget buildVideo() => const SizedBox.shrink();
  void finish() {
    playing = false;
    completed = true;
    unawaited(media.release(this));
    notifyListeners();
  }
}

void registerHandsFreeJourneys() {
  for (final ending in ['close', 'background', 'account', 'late']) {
    testWidgets('生产装配旅程：唤醒/改写/发送/群TTS/续听/语音重播/$ending', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final caps = _Caps();
      final sources = <_Source>[];
      final players = <_Player>[];
      final decision = _Decision();
      final edit = _Edit();
      final ufs = _Ufs();
      late TestHarness h;
      late _Api api;
      var user = 'usr_TEST';
      h = await pumpApp(
        tester,
        capabilities: caps,
        userId: () async => user,
        pcmAudioSource: () {
          final s = _Source();
          sources.add(s);
          return s;
        },
        speechApi: _Speech(),
        voiceDecisionApi: decision,
        voiceDraftEditApi: edit,
        chatApiFactory: (dio) => api = _Api(dio),
        ufsApi: ufs,
        mediaPlaybackFactory: () {
          final p = _Player(
            h.container.read(mediaPlaybackCoordinatorProvider),
            () => sources.last,
            () => h.container.read(voiceActivationProvider)!,
          );
          players.add(p);
          return p;
        },
        beforePump: (adapter) {
          adapter.onPost(
            '/me/quick-capture/enqueue',
            (s) => s.reply(202, <String, dynamic>{'accepted': true}),
            data: Matchers.any,
          );
        },
      );
      Future<void> tick() async {
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        expect(tester.takeException(), isNull);
        expect(players.any((p) => p.overlap), isFalse);
      }

      Future<void> tap(String key) async {
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        await tick();
        await tester.tap(find.byKey(ValueKey(key)));
        await tick();
      }

      final voice = h.container.read(voiceActivationProvider)!;
      await h.container
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeWakeEnabled(true);
      await h.container
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeTtsEnabled(true);
      // onWake 保留真实宿主唤醒入口；原生声音识别属于设备边界。
      await voice.onWake();
      await tick();
      expect(h.router.state.uri.path, SpbRoutes.handsFree);
      Future<void> say(String text) async {
        voice.phase = VoiceActivationPhase.transcribing;
        voice.notifyListeners();
        await tick();
        voice.transcript = text;
        voice.transcriptRevision++;
        voice.phase = VoiceActivationPhase.review;
        voice.notifyListeners();
        await tick();
      }

      await say('周三开会');
      await say('改成周四');
      expect(edit.calls, 1);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
            .controller!
            .text,
        '周四开会',
      );
      if (ending == 'late') api.delayed = Completer<CursorPage<ChatEvent>>();
      if (ending == 'close') {
        api.unknown = true;
        await tap('overlay-submit');
        expect(api.enqueues, 1);
        final request = api.request;
        api.unknown = false;
        await tap('overlay-submit');
        expect(api.request, request, reason: '断网未知受理沿用原键');
        expect(
          api.submissions.last.text,
          api.submissions.first.text,
          reason: '原正文不变',
        );
        expect(
          api.submissions.last.attachments,
          api.submissions.first.attachments,
          reason: '原附件载荷不变',
        );
      } else {
        await tap('overlay-submit');
      }
      if (ending == 'late') {
        await tap('hands-free-stop-waiting');
        await tick();
        expect(players, isEmpty);
      } else {
        expect(find.text('同一请求的群回复正文'), findsOneWidget);
        expect(sources.last.stream, isNotNull);
        expect(voice.monitoringReply, isTrue);
        expect(players.last.playing, isTrue);
        players.last.finish();
        await tick();
        players.last.finish();
        await tick();
        if (ending == 'close') {
          expect(sources.last.stream, isNull, reason: '未知受理后不会复活旧续听授权');
          await tap('overlay-continuous-voice');
        }
        expect(sources.last.stream, isNotNull);
        final sends = api.enqueues;
        final decisions = decision.calls;
        final replyReads = api.replyReads;
        expect(players.first.parts, [1, 2]);
        await say('重播最近回复');
        for (var i = 0; i < 20 && !players.last.playing; i++) {
          await tick();
        }
        expect(api.enqueues, sends);
        expect(decision.calls, decisions, reason: '本地重播无需Jev');
        expect(api.replyReads, replyReads, reason: '重播复用现有产物，不重新请求回复');
        expect(players.last.parts.last, 1, reason: '重播从首段开始');
        expect(players.last.playing, isTrue);
        expect(sources.last.stream, isNotNull);
        expect(voice.monitoringReply, isTrue);
      }
      final sends = api.enqueues;
      if (ending == 'background') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tick();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tick();
        // §11.49：助手页回前台且用户未主动暂停时自动恢复监听。
        expect(sources.last.stream, isNotNull, reason: '助手页回前台自动恢复监听');
        expect(voice.continuousMode, isTrue);
        expect(voice.monitoringReply, isFalse);
      } else if (ending == 'account') {
        user = 'user-b';
        h.container.invalidate(currentUserIdProvider);
        await tick();
        expect(sources.first.disposed, isTrue);
        expect(h.container.read(voiceSendSettingsProvider).enabled, isFalse);
      } else {
        expect(
          find.byKey(const ValueKey('hands-free-close')).hitTestable(),
          findsOneWidget,
        );
        await tap('hands-free-close');
        // 播放中点关闭会先问「要不要切断正在听的语音」，与草稿确认一样按需点掉。
        if (find
            .byKey(const ValueKey('overlay-playback-close-confirm'))
            .evaluate()
            .isNotEmpty) {
          await tap('overlay-playback-close-confirm');
        }
        if (find
            .byKey(const ValueKey('overlay-discard-confirm'))
            .evaluate()
            .isNotEmpty) {
          await tap('overlay-discard-confirm');
        }
        await tester.pump(const Duration(milliseconds: 500));
        await tick();
        expect(h.router.state.uri.path, isNot(SpbRoutes.handsFree));
      }
      if (ending == 'late') {
        api.delayed!.complete(api.page);
        await tick();
        expect(players, isEmpty, reason: '离页后的网络结果不能重新播放');
      }
      for (final p in players) {
        p.finish();
      }
      await tick();
      expect(api.enqueues, sends);
      expect(players.every((p) => !p.playing), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tick();
      expect(
        sources.every((s) => s.stream == null),
        isTrue,
        reason:
            'sources=${sources.map((s) => [s.stream != null, s.disposed]).toList()}',
      );
      expect(
        players.every((p) => p.closed),
        isTrue,
        reason:
            'players=${players.map((p) => [p.closed, p.playing, p.parts]).toList()}',
      );
    });
  }
}
