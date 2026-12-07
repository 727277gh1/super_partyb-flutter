import 'package:dio/dio.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

final _now = DateTime.utc(2026, 1, 1);

ChatGroup _group({bool tts = true}) => ChatGroup(
  id: 'g',
  userId: 'u',
  title: '群',
  status: 'active',
  createdAt: _now,
  updatedAt: _now,
  metadata: {
    if (tts) 'tts': {'enabled': true},
  },
);

ChatEvent _event(
  String type,
  int seq, {
  String turn = 't',
  Map<String, dynamic> payload = const {},
}) => ChatEvent(
  eventId: '$turn-$seq',
  userId: 'u',
  groupId: 'g',
  turnId: turn,
  eventType: type,
  seq: seq,
  globalSeq: seq,
  source: 'agent',
  createdAt: _now,
  payload: payload,
);

Map<String, dynamic> _ttsFile(String rel, String id) => {
  'relative_path': rel,
  'mime_type': 'audio/mpeg',
  'size_bytes': 10,
  'ufs_file_id': id,
};

class _Api extends ChatApi {
  _Api() : super(Dio());
  ChatGroup group = _group();
  List<ChatEvent> events = [];
  int reads = 0;

  @override
  Future<ChatGroup> getGroup(String groupId) async => group;

  @override
  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int? limit,
    String? beforeGlobalSeq,
  }) async {
    reads++;
    return CursorPage(items: events);
  }
}

void main() {
  late _Api api;

  setUp(() => api = _Api());

  test('等到 tts_completed 后只取本轮 reply 语音，按分段排序', () async {
    api.events = [
      _event(
        EventTypes.agentFileCreated,
        1,
        payload: _ttsFile('reports/tts/t/message_2.mp3', 'f2'),
      ),
      _event(
        EventTypes.agentFileCreated,
        2,
        payload: _ttsFile('reports/tts/t/narration_t_1.mp3', 'fn'),
      ),
      _event(
        EventTypes.agentFileCreated,
        3,
        payload: _ttsFile('reports/tts/t/message_1.mp3', 'f1'),
      ),
      _event(
        EventTypes.agentFileCreated,
        4,
        payload: _ttsFile('reports/tts/other/message_1.mp3', 'fx'),
        turn: 'other',
      ),
      _event(EventTypes.ttsCompleted, 5, payload: {'parts': 2}),
    ];
    final files = await QuickCaptureTtsTask(
      api: api,
      userId: 'u',
      groupId: 'g',
      turnId: 't',
      pollInterval: const Duration(milliseconds: 1),
      timeout: const Duration(seconds: 1),
    ).run();

    expect(files.map((f) => f.ufsFileId), ['f1', 'f2']);
    expect(files.every((f) => f.ttsKind == TtsStreamKind.reply), isTrue);
  });

  test('群未开启 TTS 时不等待也不读 timeline', () async {
    api.group = _group(tts: false);
    final files = await QuickCaptureTtsTask(
      api: api,
      userId: 'u',
      groupId: 'g',
      turnId: 't',
      pollInterval: const Duration(milliseconds: 1),
      timeout: const Duration(seconds: 1),
    ).run();
    expect(files, isEmpty);
    expect(api.reads, 0);
  });

  test('合成失败但已有分段时交付可播放部分', () async {
    api.events = [
      _event(
        EventTypes.agentFileCreated,
        1,
        payload: _ttsFile('reports/tts/t/message_1.mp3', 'f1'),
      ),
      _event(EventTypes.ttsFailed, 2),
    ];
    final files = await QuickCaptureTtsTask(
      api: api,
      userId: 'u',
      groupId: 'g',
      turnId: 't',
      pollInterval: const Duration(milliseconds: 1),
      timeout: const Duration(seconds: 1),
    ).run();
    expect(files.map((f) => f.ufsFileId), ['f1']);
  });

  test('合成失败且没有可用分段时返回空', () async {
    api.events = [_event(EventTypes.ttsFailed, 1)];
    final files = await QuickCaptureTtsTask(
      api: api,
      userId: 'u',
      groupId: 'g',
      turnId: 't',
      pollInterval: const Duration(milliseconds: 1),
      timeout: const Duration(seconds: 1),
    ).run();
    expect(files, isEmpty);
  });

  test('超时返回空，页面可降级为文字提示', () async {
    final files = await QuickCaptureTtsTask(
      api: api,
      userId: 'u',
      groupId: 'g',
      turnId: 't',
      pollInterval: const Duration(milliseconds: 1),
      timeout: const Duration(milliseconds: 1),
    ).run();
    expect(files, isEmpty);
  });
}
