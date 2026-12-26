import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

import 'support/chat_stream_controller_harness.dart';

class _OverlappingPages extends ChatApi {
  _OverlappingPages() : super(dio);

  final pending = Completer<CursorPage<ChatEvent>>();
  final cursors = <String?>[];

  CursorPage<ChatEvent> page(List<int> ids) => CursorPage(
    items: [
      for (final id in ids)
        ChatEvent.fromJson(
          sseEvent(
            EventTypes.userMessage,
            id: 'e$id',
            turnId: 't$id',
            globalSeq: id,
          ),
        ),
    ],
  );

  @override
  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int limit = 200,
    String? beforeGlobalSeq,
  }) async {
    cursors.add(beforeGlobalSeq);
    if (beforeGlobalSeq == '5') return pending.future;
    if (beforeGlobalSeq == '2') return page([1]);
    return page(cursors.length == 1 ? [5, 6] : [2, 3, 4, 5, 6]);
  }
}

void main() {
  setUpHarness();

  Map<String, dynamic> event(int n) =>
      sseEvent(EventTypes.userMessage, id: 'e$n', turnId: 't$n', globalSeq: n);

  Future<ChatStreamController> started() async {
    final c = ChatStreamController(
      sse: sse,
      api: api,
      userId: 'usr_1',
      replayGapProbeDelay: Duration.zero,
    );
    addTearDown(c.dispose);
    await c.start(groupId: 'grp_1');
    await pumpEventQueue();
    return c;
  }

  Future<void> reconnect({int tail = 900}) async {
    sse.emitState(SseState.reconnecting);
    sse.push(EventTypes.userMessage, event(tail));
    await pumpEventQueue();
    sse.emitState(SseState.connected);
    await pumpEventQueue();
  }

  test('补拉覆盖了在途翻页，旧页不宣告到顶，继续使用新的历史边界', () async {
    final pages = _OverlappingPages();
    final chat = ChatStreamController(
      sse: sse,
      api: pages,
      userId: 'usr_1',
      replayGapProbeDelay: Duration.zero,
    );
    addTearDown(chat.dispose);
    await chat.start(groupId: 'grp_1');
    final older = chat.loadOlder(limit: 2);
    sse.emitState(SseState.connected);
    await pumpEventQueue();
    expect(chat.timelineDiagnostics().oldestLoadedGlobalSeq, 2);
    pages.pending.complete(pages.page([3, 4]));
    expect(await older, isTrue);
    expect(await chat.loadOlder(limit: 2), isFalse);
    expect(pages.cursors, [null, '5', null, '2']);
    expect(chat.bufferedEventIds, ['e1', 'e2', 'e3', 'e4', 'e5', 'e6']);
  });

  test('首次连接没有游标时不重复回填', () async {
    final calls = mockTimelineSequence([[]]);
    await started();
    sse.emitState(SseState.connected);
    await pumpEventQueue();
    expect(calls(), 1);
  });

  test('最新 SSE 已到达仍补齐中间缺页，保留已加载历史', () async {
    final calls = mockTimelineSequence([
      [event(1)],
      [event(701), event(900)],
    ]);
    var olderCalls = 0;
    adapter.onGet(
      '/chat/groups/grp_1/timeline',
      (server) => server.replyCallback(200, (_) {
        olderCalls++;
        return {
          'items': [event(1), event(500)],
          'next_before_global_seq': '1',
        };
      }),
      queryParameters: {'limit': 200, 'before_global_seq': '701'},
    );
    final c = await started();
    await reconnect();
    expect(calls(), 2);
    expect(olderCalls, 1);
    expect(c.bufferedEventIds, ['e1', 'e500', 'e701', 'e900']);
    expect(c.timelineDiagnostics().replayGapRepairs, 1);
    expect(c.timelineDiagnostics().lastReplaceDropped, 0);
  });

  test('重连没有缺页也不重复气泡或删除旧历史', () async {
    mockTimelineSequence([
      [event(1), event(2)],
      [event(1), event(2)],
    ]);
    final c = await started();
    await reconnect(tail: 2);
    expect(c.bufferedEventIds.toSet(), {'e1', 'e2'});
    expect(c.bufferedEventIds, hasLength(2));
    expect(c.timelineDiagnostics().replayGapRepairs, 0);
  });

  test('本地为空时重连恢复首屏', () async {
    mockTimelineSequence([
      [],
      [event(900)],
    ]);
    final c = await started();
    // 游标可来自其他 group，本组首屏失败也应重新获取。
    sse.lastEventId = 'other-group-event';
    sse.emitState(SseState.connected);
    await pumpEventQueue();
    expect(c.bufferedEventIds, ['e900']);
  });

  test('补拉中切组，旧页不会灌入新对话', () async {
    mockTimelineSequence([
      [event(1)],
      [event(900)],
    ]);
    adapter.onGet(
      '/chat/groups/grp_1/timeline',
      (server) => server.reply(200, {
        'items': [event(1), event(500)],
      }, delay: const Duration(milliseconds: 100)),
      queryParameters: {'limit': 200, 'before_global_seq': '900'},
    );
    adapter.onGet(
      '/chat/groups/grp_2/timeline',
      (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
      queryParameters: {'limit': 200},
    );
    final c = await started();
    await reconnect();
    await c.switchGroup('grp_2');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(c.bufferedEventIds, isEmpty);
  });

  test('补拉失败后自动重试，不依赖下一次断线', () async {
    mockTimeline(events: [event(1)]);
    final c = await started();
    adapter.onGet(
      '/chat/groups/grp_1/timeline',
      (server) => server.reply(500, <String, dynamic>{}),
      queryParameters: {'limit': 200},
    );
    await reconnect();
    expect(c.bufferedEventIds, contains('e1'));
    mockTimeline(events: [event(1), event(500), event(900)]);
    await Future<void>.delayed(const Duration(milliseconds: 5200));
    expect(c.bufferedEventIds, contains('e500'));
  });

  test('dispose 取消挂起的恢复任务', () async {
    final calls = mockTimelineSequence([
      [event(1)],
    ]);
    final c = ChatStreamController(
      sse: sse,
      api: api,
      userId: 'usr_1',
      replayGapProbeDelay: const Duration(seconds: 30),
    );
    await c.start(groupId: 'grp_1');
    await reconnect();
    await c.dispose();
    expect(calls(), 1);
  });
}
