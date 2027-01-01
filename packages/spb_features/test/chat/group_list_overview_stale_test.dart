import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/src/chat/group_list_controller.dart';
import 'package:spb_models/spb_models.dart';

/// 假 SSE 客户端：只覆盖 `ChatStreamController` 会用到的那几个成员。
///
/// 为什么不在 `spb_features` 里复刻 spb_domain 的全套 harness：本文件只需要
/// 「推一帧 → 控制器转发 → 列表控制器通知概览失效」这一条链路。
class _FakeSseClient extends SseClient {
  _FakeSseClient()
    : super(dio: Dio(), baseUrl: 'https://fake.invalid', maxRetries: 0);

  final _frames = StreamController<SseFrame>.broadcast();
  final _states = StreamController<SseState>.broadcast();

  @override
  String? lastEventId;

  @override
  Stream<SseFrame> get frames => _frames.stream;

  @override
  Stream<SseState> get states => _states.stream;

  @override
  SseState get state => SseState.connected;

  @override
  bool isSilentFor(Duration threshold, {DateTime? now}) => false;

  @override
  Future<void> connect({required String path, String? initialCursor}) async {}

  @override
  Future<void> resume() async {}

  @override
  void recordEventId(String eventId) => lastEventId = eventId;

  @override
  Future<void> dispose() async {
    await _frames.close();
    await _states.close();
  }

  void push(String event, Map<String, dynamic> data) {
    _frames.add(SseFrame(event: event, data: _encode(data), id: null));
  }

  static String _encode(Map<String, dynamic> m) {
    final sb = StringBuffer('{');
    var first = true;
    for (final e in m.entries) {
      if (!first) sb.write(',');
      first = false;
      sb.write('"${e.key}":${_json(e.value)}');
    }
    sb.write('}');
    return sb.toString();
  }

  static String _json(Object? v) {
    if (v == null) return 'null';
    if (v is num || v is bool) return '$v';
    if (v is String) return '"${v.replaceAll('"', '\\"')}"';
    if (v is Map) {
      return _encode({for (final e in v.entries) '${e.key}': e.value});
    }
    if (v is List) return '[${v.map(_json).join(',')}]';
    return '"$v"';
  }
}

GroupListSources _sources({
  required ChatApi api,
  required ChatStreamController turnController,
  VoidCallback? onOverviewStale,
}) => (
  api: api,
  pageSize: 30,
  cache: null,
  userId: 'usr_1',
  isActive: false,
  showWorkOverview: true,
  groupUpdates: null,
  overviewGoalUpdates: null,
  turnController: turnController,
  onRefreshConfirmations: null,
  onOverviewStale: onOverviewStale,
  trackTurns: true,
);

Map<String, dynamic> _doneEvent(String groupId, String turnId, String status) =>
    {
      'eventId': 'evt_$turnId',
      'userId': 'usr_1',
      'groupId': groupId,
      'turnId': turnId,
      'eventType': EventTypes.done,
      'seq': 1,
      'globalSeq': 1,
      'source': 'test',
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'payload': {'status': status},
    };

void main() {
  test('轮次进入终态时通知宿主失效概览（否则 hero 数字停在打开页面那一刻）', () async {
    final sse = _FakeSseClient();
    final api = ChatApi(createDio(baseUrl: 'https://fake.invalid'));
    final turnController = ChatStreamController(
      sse: sse,
      api: api,
      userId: 'usr_1',
    );
    var stale = 0;
    final controller = GroupListController(
      _sources(
        api: api,
        turnController: turnController,
        onOverviewStale: () => stale++,
      ),
    );
    controller.start();
    await turnController.ensureConnected();
    await Future<void>.delayed(Duration.zero);

    sse.push(EventTypes.done, _doneEvent('g1', 't1', 'failed'));
    await Future<void>.delayed(Duration.zero);
    expect(stale, 1, reason: '终态轮次改变「失败与阻塞」与「近 7 天完成」');

    // 同一条终态事件重放（序号不前进）不得重复通知。
    sse.push(EventTypes.done, _doneEvent('g1', 't1', 'failed'));
    await Future<void>.delayed(Duration.zero);
    expect(stale, 1);

    controller.dispose();
    await turnController.dispose();
  });

  test('目标快照更新也算概览过期（任务异常数变了）', () async {
    final sse = _FakeSseClient();
    final api = ChatApi(createDio(baseUrl: 'https://fake.invalid'));
    final turnController = ChatStreamController(
      sse: sse,
      api: api,
      userId: 'usr_1',
    );
    final goals = StreamController<GoalUpdate>.broadcast();
    addTearDown(goals.close);
    var stale = 0;
    final controller = GroupListController((
      api: api,
      pageSize: 30,
      cache: null,
      userId: 'usr_1',
      isActive: false,
      showWorkOverview: true,
      groupUpdates: null,
      overviewGoalUpdates: goals.stream,
      turnController: turnController,
      onRefreshConfirmations: null,
      onOverviewStale: () => stale++,
      trackTurns: false,
    ));
    controller.start();
    await Future<void>.delayed(Duration.zero);

    goals.add(
      const GoalUpdate(
        op: 'task_status',
        groupId: 'g_out',
        source: 'user',
        goal: {'id': 'goal1', 'goal_text': '完成发布'},
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(stale, 1, reason: '窗口外的工作也影响服务端计数');

    controller.dispose();
    await turnController.dispose();
  });
}
