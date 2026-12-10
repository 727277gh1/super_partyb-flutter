import 'dart:async';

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
    status: 'completed',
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

  test('完整正文先于在途 TTS 配置读取交付，取消保留正文且不撤销任务', () async {
    final entered = Completer<void>();
    final group = Completer<ChatGroup>();
    api.groupRead = () {
      entered.complete();
      return group.future;
    };
    final texts = <String>[];
    final pending = run(text: texts.add);
    await entered.future;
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

  test('正文回调同步取消时，不开始 TTS、不丢已取得的正文', () async {
    final result = await run(text: (_) => reply.cancel());
    expect(result.text, '同一请求的完整正文');
    expect(result.ttsStatus, QuickCaptureTtsStatus.cancelled);
    expect(api.groupReads, 0);
  });

  test('正文尚未返回时取消，迟到 timeline 不交付正文也不开始 TTS', () async {
    final entered = Completer<void>();
    final late = Completer<CursorPage<ChatEvent>>();
    api.timelineRead = () {
      entered.complete();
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
    expect(api.groupReads, 0);
  });
}
