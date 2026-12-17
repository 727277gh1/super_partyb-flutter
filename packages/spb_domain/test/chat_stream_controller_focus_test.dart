import 'dart:async';

import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

import 'support/chat_stream_controller_harness.dart';

class _SlowCache extends FakeTimelineCache {
  final secondReading = Completer<void>();
  final secondResult = Completer<List<ChatEvent>>();
  final reading = Completer<void>();
  final result = Completer<List<ChatEvent>>();

  @override
  Future<List<ChatEvent>> load(String groupId, {String? userId, int? limit}) {
    if (groupId == 'grp_2') {
      secondReading.complete();
      return secondResult.future;
    }
    reading.complete();
    return result.future;
  }

  void finish() {
    result.complete([
      ChatEvent(
        eventId: 'cached',
        userId: 'usr_1',
        groupId: 'grp_1',
        turnId: 'old',
        eventType: EventTypes.userMessage,
        seq: 1,
        globalSeq: 1,
        source: 'user',
        createdAt: DateTime.utc(2024),
        payload: {'input': '旧缓存'},
      ),
    ]);
  }
}

void main() {
  setUpHarness();
  late _SlowCache cache;
  late ChatStreamController chat;
  setUp(() {
    cache = _SlowCache();
    chat = ChatStreamController(
      sse: sse,
      api: api,
      userId: 'usr_1',
      timelineCache: cache,
    );
    addTearDown(chat.dispose);
  });

  final live = sseEvent(
    EventTypes.userMessage,
    id: 'live',
    globalSeq: 7,
    payload: {'input': '实时'},
  );
  for (final back in [false, true]) {
    test('等待缓存时切组，旧历史不能写入新时间线，切回同组=$back', () async {
      await chat.start();
      final old = chat.switchGroup('grp_1');
      await cache.reading.future;
      mockTimelineSequence([[]], groupId: 'grp_2');
      await chat.switchGroup('grp_2');
      if (back) {
        mockTimeline();
        await chat.switchGroup('grp_1');
      }
      cache.finish();
      await old;
      expect(chat.snapshot, isEmpty);
      expect(chat.timelineFromCacheSnapshot, isFalse);
      expect(await chat.loadOlder(), isFalse);
    });
  }

  test('等待缓存时已有实时消息，缓存不得追加或改写离线标记', () async {
    await chat.start();
    final switching = chat.switchGroup('grp_1');
    await cache.reading.future;
    sse.push(EventTypes.userMessage, live);
    await pumpEventQueue();
    cache.finish();
    await switching;
    expect(
      chat.snapshot.whereType<UserMessageItem>().map((item) => item.text),
      ['实时'],
    );
    expect(chat.timelineFromCacheSnapshot, isFalse);
  });

  test('回填期间销毁，迟到结果不再订阅或连接 SSE', () async {
    final starting = chat.start(groupId: 'grp_1');
    await cache.reading.future;
    await chat.dispose();
    cache.finish();
    await starting;
    expect(sse.connectedPaths, isEmpty);
    expect(sse.framesController.hasListener, isFalse);
    expect(sse.statesController.hasListener, isFalse);
  });

  test('列表确保连接时保留正在回填的焦点，只用首屏游标建连一次', () async {
    final starting = chat.start(groupId: 'grp_1');
    await cache.reading.future;
    final ensuring = chat.ensureConnected();
    cache.finish();
    await Future.wait([starting, ensuring]);
    expect(sse.initialCursors, ['cached']);
    expect(chat.timelineFromCacheSnapshot, isTrue);
    sse.push(EventTypes.userMessage, live);
    await pumpEventQueue();
    expect(
      chat.snapshot.whereType<UserMessageItem>().map((item) => item.text),
      ['旧缓存', '实时'],
    );
  });

  test('列表等待建连时切组，新连接完成即可返回，无需等旧缓存', () async {
    final starting = chat.start(groupId: 'grp_1');
    await cache.reading.future;
    var ready = false;
    final waiting = chat.ensureConnected().then((_) => ready = true);
    await pumpEventQueue();
    expect(ready, isFalse);
    mockTimelineSequence([[]], groupId: 'grp_2');
    await chat.switchGroup('grp_2');
    await pumpEventQueue();
    expect(ready, isTrue);
    cache.finish();
    await starting;
    await waiting;
    expect(sse.connectedPaths, hasLength(1));
  });

  test('旧缓存先返回时，列表仍等待新首屏，多个调用只建连一次', () async {
    final starting = chat.start(groupId: 'grp_1');
    await cache.reading.future;
    var completed = 0;
    final first = chat.ensureConnected().then((_) => completed++);
    final switching = chat.switchGroup('grp_2');
    await cache.secondReading.future;
    final second = chat.ensureConnected().then((_) => completed++);
    cache.finish();
    await starting;
    await pumpEventQueue();
    expect(completed, 0);
    expect(sse.connectedPaths, isEmpty);
    cache.secondResult.complete([]);
    await switching;
    await Future.wait([first, second]);
    expect(completed, 2);
    expect(sse.connectedPaths, hasLength(1));
  });

  test('首屏异常会通知所有等待方，后续切组不沿用失败的建连请求', () async {
    final starting = chat.start(groupId: 'grp_1');
    await cache.reading.future;
    final waiting = chat.ensureConnected();
    final error = StateError('缓存不可用');
    final results = Future.wait([
      expectLater(starting, throwsA(same(error))),
      expectLater(waiting, throwsA(same(error))),
    ]);
    cache.result.completeError(error);
    await results;
    mockTimelineSequence([[]], groupId: 'grp_2');
    await chat.switchGroup('grp_2');
    expect(sse.connectedPaths, isEmpty);
    await chat.ensureConnected();
    expect(sse.connectedPaths, hasLength(1));
  });

  test('控制器销毁时释放首屏建连等待，不依赖缓存完成', () async {
    final starting = chat.start(groupId: 'grp_1');
    await cache.reading.future;
    var ready = false;
    final waiting = chat.ensureConnected().then((_) => ready = true);
    await chat.dispose();
    await pumpEventQueue();
    expect(ready, isTrue);
    cache.finish();
    await starting;
    await waiting;
    expect(sse.connectedPaths, isEmpty);
  });

  test('首次建连中途切组，按新对话的首屏游标连接一次', () async {
    final starting = chat.start(groupId: 'grp_1');
    await cache.reading.future;
    mockTimelineSequence([
      [
        {...live, 'groupId': 'grp_2'},
      ],
    ], groupId: 'grp_2');
    await chat.switchGroup('grp_2');
    expect(sse.initialCursors, ['live']);
    cache.finish();
    await starting;
    expect(sse.initialCursors, ['live']);
    expect(chat.snapshot, hasLength(1));
  });
}
