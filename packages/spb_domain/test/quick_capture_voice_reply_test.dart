import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

final _now = DateTime.utc(2026);

ChatEvent _event(
  String type,
  int seq, [
  Map<String, dynamic> payload = const {},
]) => ChatEvent(
  eventId: 'e$seq',
  userId: 'u',
  groupId: 'g',
  turnId: 't',
  eventType: type,
  seq: seq,
  globalSeq: seq,
  source: 'agent',
  createdAt: _now,
  payload: payload,
);

class _Api extends ChatApi {
  _Api() : super(Dio());
  bool enabled = true;
  String status = 'completed';
  int enqueues = 0;
  int cancels = 0;
  int groupReads = 0;
  int timelines = 0;
  final events = <ChatEvent>[
    _event(EventTypes.userMessage, 1, {'request_id': 'mq-u:req'}),
    _event(EventTypes.message, 2, {'content': '同一请求的完整正文'}),
    _event(EventTypes.done, 3),
  ];
  Future<ChatGroup> Function()? groupRead;
  Future<CursorPage<ChatEvent>> Function()? timelineRead;

  ChatGroup get group => ChatGroup(
    id: 'g',
    userId: 'u',
    title: '群',
    status: 'active',
    createdAt: _now,
    updatedAt: _now,
    metadata: {
      'tts': {'enabled': enabled},
    },
  );

  @override
  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) async {
    enqueues++;
  }

  @override
  Future<void> cancelTurn(String turnId) async {
    cancels++;
  }

  @override
  Future<List<ChatTurnSummary>> listMyTurns({
    int limit = 50,
    int? days,
    String? status,
    String? source,
    String? groupId,
  }) async => [
    ChatTurnSummary(
      turnId: 't',
      groupId: 'g',
      inputPreview: '问题',
      status: 'completed',
      source: TurnSource.fromServer('direct'),
      createdAt: _now,
    ),
  ];

  @override
  Future<ChatTurn> getTurn(String turnId) async => ChatTurn(
    id: 't',
    groupId: 'g',
    userId: 'u',
    requestId: 'mq-u:req',
    inputText: '问题',
    status: status,
    fanoutCount: 1,
    completedCount: 1,
    errorCount: 0,
    createdAt: _now,
  );

  @override
  Future<ChatGroup> getGroup(String groupId) async {
    groupReads++;
    return groupRead == null ? group : groupRead!();
  }

  @override
  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int? limit,
    String? beforeGlobalSeq,
  }) async {
    timelines++;
    return timelineRead == null ? CursorPage(items: events) : timelineRead!();
  }
}

void main() {
  late _Api api;
  late QuickCaptureVoiceReply reply;

  setUp(() {
    api = _Api();
    reply = QuickCaptureVoiceReply(
      api: api,
      userId: 'u',
      frames: const Stream.empty(),
      ensureConnected: () async {},
      replyTimeout: const Duration(seconds: 1),
      replyPollInterval: const Duration(milliseconds: 5),
      ttsTimeout: const Duration(milliseconds: 40),
      ttsPollInterval: const Duration(milliseconds: 5),
    );
  });
  tearDown(() {
    reply.dispose();
    expect(api.enqueues, 0, reason: 'watch 不得重新投递');
    expect(api.cancels, 0, reason: '本地取消不得撤销服务端 turn');
  });

  Future<QuickCaptureVoiceReplyResult> run({
    void Function(String)? text,
    void Function(String)? progress,
  }) => reply.run(
    input: '问题',
    clientRequestId: 'req',
    onReplyText: text,
    onProgress: progress,
  );

  test('生成期间直接交付正文增量和思考/回复音频，不等 timeline 或 done', () async {
    reply.dispose();
    final frames = StreamController<SseFrame>.broadcast(sync: true);
    addTearDown(frames.close);
    api.status = 'running';
    api.events.removeWhere(
      (event) => event.eventType != EventTypes.userMessage,
    );
    final page = Completer<CursorPage<ChatEvent>>();
    api.timelineRead = () => page.future;
    reply = QuickCaptureVoiceReply(
      api: api,
      userId: 'u',
      frames: frames.stream,
      ensureConnected: () async {},
      replyPollInterval: const Duration(milliseconds: 5),
      ttsPollInterval: const Duration(seconds: 10),
      replyTimeout: const Duration(seconds: 2),
      ttsTimeout: const Duration(milliseconds: 40),
    );
    void emit(ChatEvent event) => frames.add(
      SseFrame(
        event: event.eventType,
        data: jsonEncode(event.toJson()),
        id: event.eventId,
      ),
    );
    final texts = <String>[];
    final finalTexts = <String>[];
    final audio = <List<AgentFileItem>>[];
    final narration = <List<AgentFileItem>>[];
    final pending = reply.run(
      input: '问题',
      clientRequestId: 'req',
      onReplyDelta: texts.add,
      onReplyText: finalTexts.add,
      onAudio: audio.add,
      onNarration: narration.add,
    );
    emit(api.events.first);
    // 等群配置校验完成；后续 HTTP timeline 故意不返回。
    await Future<void>.delayed(Duration.zero);
    final thinking = _event(EventTypes.agentFileCreated, 2, {
      'relative_path': 'reports/tts/t/narration_t_1.mp3',
      'ufs_file_id': 'thinking',
      'mime_type': 'audio/mpeg',
    });
    final speech = _event(EventTypes.agentFileCreated, 4, {
      'relative_path': 'reports/tts/t/speech_t_1.mp3',
      'ufs_file_id': 'speech',
      'mime_type': 'audio/mpeg',
    });
    emit(thinking);
    expect(narration.single.single.ufsFileId, 'thinking');
    for (final chunk in ['正在', '回复']) {
      emit(
        ChatEvent.fromJson({
          ..._event(EventTypes.message, 0, {'content': chunk}).toJson(),
          'eventId': '',
          'transient': true,
        }),
      );
    }
    emit(speech);
    expect(audio.single.single.ufsFileId, 'speech');
    // 生成中的 TTS 不受正文完成后 40ms 的尾部等待预算影响。
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(texts, ['正在回复']);
    expect(finalTexts, isEmpty);
    final authoritative = _event(EventTypes.message, 3, {'content': '最终完整正文'});
    emit(authoritative);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(texts.last, '最终完整正文', reason: '权威帧替换增量，不重复拼接');
    api.status = 'completed';
    api.events.addAll([
      thinking,
      authoritative,
      speech,
      _event(EventTypes.done, 5),
      _event(EventTypes.ttsCompleted, 6, {'parts': 1}),
    ]);
    page.complete(CursorPage(items: api.events));
    final result = await pending;
    expect(finalTexts, ['最终完整正文']);
    expect(result.text, '最终完整正文');
    expect(result.audio.single.ufsFileId, 'speech');
    expect(result.ttsStatus, QuickCaptureTtsStatus.completed);
  });

  test('TTS 配置读取不阻塞正文，取消保留正文且不撤销任务', () async {
    final entered = Completer<void>();
    final group = Completer<ChatGroup>();
    api.groupRead = () {
      entered.complete();
      return group.future;
    };
    final delivered = Completer<void>();
    final texts = <String>[];
    final pending = run(
      text: (text) {
        texts.add(text);
        delivered.complete();
      },
    );
    await entered.future;
    await delivered.future;
    expect(texts, ['同一请求的完整正文']);
    expect(reply.running, isTrue);
    reply.cancel();
    final result = await pending.timeout(const Duration(seconds: 1));
    expect(result.text, texts.single);
    expect(result.audio, isEmpty);
    expect(result.ttsStatus, QuickCaptureTtsStatus.cancelled);
    group.complete(api.group);
    await Future<void>.delayed(Duration.zero);
    expect(texts.length, 1);
  });

  test('群未开 TTS 仍交付正文，结果明确 disabled', () async {
    api.enabled = false;
    final texts = <String>[];
    final result = await run(text: texts.add);
    expect(texts, ['同一请求的完整正文']);
    expect(result.text, texts.single);
    expect(result.audio, isEmpty);
    expect(result.ttsStatus, QuickCaptureTtsStatus.disabled);
  });

  for (final status in [
    QuickCaptureTtsStatus.completed,
    QuickCaptureTtsStatus.partial,
    QuickCaptureTtsStatus.failed,
    QuickCaptureTtsStatus.timedOut,
  ]) {
    test('正文与 $status 音频可用性分别返回', () async {
      if (status == QuickCaptureTtsStatus.completed ||
          status == QuickCaptureTtsStatus.partial) {
        api.events.add(
          _event(EventTypes.agentFileCreated, 4, {
            'relative_path': 'reports/tts/t/speech_t_1.mp3',
            'ufs_file_id': 'f',
            'mime_type': 'audio/mpeg',
          }),
        );
      }
      if (status != QuickCaptureTtsStatus.timedOut) {
        api.events.add(
          _event(
            status == QuickCaptureTtsStatus.completed
                ? EventTypes.ttsCompleted
                : EventTypes.ttsFailed,
            5,
            {
              'parts': status == QuickCaptureTtsStatus.failed ? 0 : 1,
              if (status != QuickCaptureTtsStatus.completed)
                'completed_parts': status == QuickCaptureTtsStatus.failed
                    ? 0
                    : 1,
            },
          ),
        );
      }
      final texts = <String>[];
      final result = await run(text: texts.add);
      expect(texts, ['同一请求的完整正文']);
      expect(result.text, texts.single);
      expect(result.ttsStatus, status);
      expect(
        result.audio.length,
        status == QuickCaptureTtsStatus.completed ||
                status == QuickCaptureTtsStatus.partial
            ? 1
            : 0,
      );
    });
  }

  test('正文回调同步取消时，停止并行 TTS、不丢已取得的正文', () async {
    final result = await run(text: (_) => reply.cancel());
    expect(result.text, '同一请求的完整正文');
    expect(result.ttsStatus, QuickCaptureTtsStatus.cancelled);
    expect(api.groupReads, 1);
  });

  test('正文尚未返回时取消，迟到 timeline 不交付正文或继续 TTS', () async {
    final entered = Completer<void>();
    final late = Completer<CursorPage<ChatEvent>>();
    api.timelineRead = () {
      if (!entered.isCompleted) entered.complete();
      return late.future;
    };
    final texts = <String>[];
    final pending = run(text: texts.add);
    await entered.future;
    reply.cancel();
    await expectLater(pending, throwsA(isA<Object>()));
    late.complete(CursorPage(items: api.events));
    await Future<void>.delayed(Duration.zero);
    expect(texts, isEmpty);
    expect(api.groupReads, 1);
  });
}
