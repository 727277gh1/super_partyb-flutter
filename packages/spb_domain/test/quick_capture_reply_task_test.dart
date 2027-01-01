import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

final _now = DateTime.utc(2026, 1, 1);
const _request = 'mq-u:client-1';

ChatEvent _event(
  String type,
  int seq, {
  String turn = 't',
  String group = 'g',
  String? request,
  String? text,
  String? agent,
  String? call,
  String? name,
  bool failed = false,
  bool transient = false,
}) => ChatEvent(
  transient: transient,
  eventId: '$turn-$seq',
  userId: 'u',
  groupId: group,
  turnId: turn,
  eventType: type,
  seq: seq,
  globalSeq: seq,
  agentId: agent,
  source: 'agent',
  createdAt: _now,
  payload: {
    if (call != null) 'id': call,
    if (name != null) 'name': name,
    if (failed) 'status': 'failed',
    if (request != null) 'request_id': request,
    if (text != null) 'content': text,
  },
);

ChatTurn _turn({
  String id = 't',
  String request = _request,
  String status = 'completed',
  String user = 'u',
}) => ChatTurn(
  id: id,
  groupId: 'g',
  userId: user,
  requestId: request,
  inputText: '同样的需求',
  status: status,
  fanoutCount: 1,
  completedCount: 1,
  errorCount: 0,
  createdAt: _now,
);

ChatTurnSummary _summary(String id, {String? groupTitle}) => ChatTurnSummary(
  turnId: id,
  groupId: 'g',
  groupTitle: groupTitle,
  inputPreview: '同样的需求',
  status: 'completed',
  source: TurnSource.fromServer('direct'),
  createdAt: _now,
);

class _Api extends ChatApi {
  _Api() : super(Dio());
  final requests = <String?>[];
  Future<void> Function()? enqueue;
  List<ChatTurnSummary> candidates = [];
  final turns = <String, ChatTurn>{'t': _turn()};
  final pages = <String?, CursorPage<ChatEvent>>{};
  final readCursors = <String?>[];
  Completer<void>? readPage;
  Future<CursorPage<ChatEvent>> Function()? pendingPage;
  Future<void> Function()? beforeGetTurn;
  Future<CursorPage<ChatEvent>> Function(String? cursor)? readTimeline;
  final turnsPerListCall = <int>[];
  int getTurnCalls = 0;
  int listCalls = 0;

  @override
  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) async {
    requests.add(clientRequestId);
    await enqueue?.call();
  }

  @override
  Future<List<ChatTurnSummary>> listMyTurns({
    int limit = 50,
    int? days,
    String? status,
    String? source,
    String? groupId,
  }) async {
    listCalls++;
    turnsPerListCall.add(0);
    return candidates;
  }

  @override
  Future<ChatTurn> getTurn(String turnId) async {
    getTurnCalls++;
    if (turnsPerListCall.isNotEmpty) {
      turnsPerListCall[turnsPerListCall.length - 1]++;
    }
    await beforeGetTurn?.call();
    return turns[turnId]!;
  }

  @override
  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int? limit,
    String? beforeGlobalSeq,
  }) async {
    readCursors.add(beforeGlobalSeq);
    if (readPage != null && !readPage!.isCompleted) readPage!.complete();
    if (readTimeline != null) return readTimeline!(beforeGlobalSeq);
    if (pendingPage != null) return pendingPage!();
    return pages[beforeGlobalSeq] ?? const CursorPage(items: []);
  }
}

void main() {
  late _Api api;
  late StreamController<SseFrame> frames;
  late QuickCaptureReplyTask task;

  void emit(ChatEvent event) => frames.add(
    SseFrame(
      event: event.eventType,
      data: jsonEncode(event.toJson()),
      id: event.eventId,
    ),
  );

  void completePage() {
    api.pages[null] = CursorPage(
      items: [
        _event(EventTypes.userMessage, 1, request: _request),
        _event(EventTypes.message, 2, text: '完整回复'),
        _event(EventTypes.done, 3),
      ],
    );
  }

  setUp(() {
    api = _Api();
    frames = StreamController.broadcast();
    task = QuickCaptureReplyTask(
      api: api,
      userId: 'u',
      frames: frames.stream,
      ensureConnected: () async {},
      requestIdFactory: () => 'client-1',
      pollInterval: const Duration(milliseconds: 5),
      timeout: const Duration(seconds: 2),
    );
  });
  tearDown(() async {
    task.dispose();
    await frames.close();
  });

  test('SSE 早于受理响应，仍按请求关联；跨页读取并排除思考和工具输出', () async {
    final accepted = Completer<void>();
    api.enqueue = () => accepted.future;
    api.pages[null] = CursorPage(
      items: [
        _event(EventTypes.done, 7),
        _event(EventTypes.message, 6, text: '第二段'),
        _event(EventTypes.toolResult, 5, text: '不能填入的工具输出'),
      ],
      nextCursor: '4',
    );
    api.pages['4'] = CursorPage(
      items: [
        _event(EventTypes.thought, 4, text: '不能填入的思考'),
        _event(EventTypes.toolCall, 3),
        _event(EventTypes.message, 2, text: '第一段'),
        _event(EventTypes.userMessage, 1, request: _request),
      ],
    );
    final result = task.run('需求');
    emit(_event(EventTypes.userMessage, 1, turn: 'other', request: '其他请求'));
    emit(_event(EventTypes.userMessage, 1, request: _request));
    await Future<void>.delayed(Duration.zero);
    expect(api.readCursors, isEmpty);
    accepted.complete();
    expect(await result, '第一段\n\n第二段');
    expect(api.requests, ['client-1']);
    expect(api.readCursors, [null, '4']);
  });

  test('实时并行工具按 id 去重，回放补漏并按调用顺序合并，失败不被迟到帧覆盖', () async {
    final updates = <List<ReplyStep>>[];
    final start = _event(EventTypes.userMessage, 1, request: _request);
    final read = _event(EventTypes.toolCall, 2, call: 'a', name: 'Read');
    final other = _event(EventTypes.toolCall, 4, call: 'c', name: '未公开工具');
    final failed = _event(
      EventTypes.toolResult,
      5,
      call: 'c',
      failed: true,
      text: '输出详情',
    );
    api.pages[null] = CursorPage(
      items: [
        start,
        read,
        _event(EventTypes.toolCall, 3, call: 'b', name: 'read'),
        other,
        failed,
        _event(EventTypes.toolResult, 6, call: 'a'),
        _event(EventTypes.toolResult, 7, call: 'b'),
        _event(EventTypes.message, 8, text: '答案'),
        _event(EventTypes.done, 9),
      ],
    );
    final result = task.watch(
      input: '问题',
      clientRequestId: 'client-1',
      onSteps: updates.add,
    );
    emit(start);
    emit(_event(EventTypes.toolCall, 2, call: 'z', turn: 'other'));
    emit(read);
    emit(
      _event(EventTypes.toolCall, 0, call: 'a', name: 'read', transient: true),
    );
    emit(other);
    emit(failed);
    emit(_event(EventTypes.toolCall, 0, call: 'c', transient: true));
    expect(await result, '答案');
    expect(updates.length, 4);
    expect(updates[2], [
      (action: ReplyAction.read, state: ReplyActionState.running, count: 1),
      (action: ReplyAction.other, state: ReplyActionState.failed, count: 1),
    ]);
    expect(updates.last, [
      (action: ReplyAction.read, state: ReplyActionState.completed, count: 2),
      (action: ReplyAction.other, state: ReplyActionState.failed, count: 1),
    ]);
  });

  test('同轮思考和工具切换只发布状态，不发布过程正文', () async {
    completePage();
    final statuses = <String>[];
    final result = task.run('需求', onProgress: statuses.add);
    emit(_event(EventTypes.userMessage, 1, request: _request));
    emit(_event(EventTypes.toolCall, 2, turn: 'other'));
    emit(_event(EventTypes.thought, 3, text: '思考详情'));
    emit(_event(EventTypes.thought, 4, text: '另一个片段'));
    emit(_event(EventTypes.toolCall, 5, text: '工具参数'));
    emit(_event(EventTypes.toolResult, 6, text: '工具输出'));
    expect(await result, '完整回复');
    expect(
      statuses.where(
        (s) =>
            s == QuickCaptureReplyTask.executingStatus ||
            s == QuickCaptureReplyTask.thinkingStatus,
      ),
      [
        QuickCaptureReplyTask.thinkingStatus,
        QuickCaptureReplyTask.executingStatus,
        QuickCaptureReplyTask.thinkingStatus,
      ],
    );
    expect(statuses.join(), isNot(contains('工具输出')));
  });

  test('漏掉全部 SSE 时用持久化对账；同文候选不能替代 request_id', () async {
    api.candidates = [_summary('other'), _summary('t')];
    api.turns['other'] = _turn(id: 'other', request: '其他设备');
    completePage();
    expect(await task.run('同样的需求'), '完整回复');
  });

  test('有 completed 但尚无 done 时继续等待，不能交付半段正文', () async {
    api.candidates = [_summary('t')];
    api.readPage = Completer<void>();
    completePage();
    final full = api.pages[null]!;
    api.pages[null] = CursorPage(
      items: full.items.where((e) => e.eventType != EventTypes.done).toList(),
    );
    var delivered = false;
    final result = task.run('需求').then((text) {
      delivered = true;
      return text;
    });
    await api.readPage!.future;
    await Future<void>.delayed(Duration.zero);
    expect(delivered, isFalse);
    api.pages[null] = full;
    expect(await result, '完整回复');
  });

  test('取消等待后，迟到的完整正文不能完成旧任务', () async {
    api.candidates = [_summary('t')];
    api.readPage = Completer<void>();
    final page = Completer<CursorPage<ChatEvent>>();
    api.pendingPage = () => page.future;
    final result = task.run('需求');
    final expectation = expectLater(result, throwsA(isA<ValidationError>()));
    await api.readPage!.future;
    task.cancel();
    completePage();
    page.complete(api.pages[null]);
    await expectation;
    expect(task.busy, isFalse);
  });

  test('失败轮次不会交付已有部分回答', () async {
    api.candidates = [_summary('t')];
    api.turns['t'] = _turn(status: 'failed');
    completePage();
    await expectLater(task.run('需求'), throwsA(isA<ValidationError>()));
    expect(api.readCursors, isEmpty);
  });

  test('未读到本轮开头时拒绝截断回答', () async {
    api.candidates = [_summary('t')];
    api.pages[null] = CursorPage(
      items: [
        _event(EventTypes.message, 2, text: '尾部片段'),
        _event(EventTypes.done, 3),
      ],
    );
    await expectLater(
      task.run('需求'),
      throwsA(
        isA<ValidationError>().having(
          (e) => e.message,
          'message',
          contains('完整回复'),
        ),
      ),
    );
  });

  test('受理响应丢失后重试复用幂等键，明确重置后才换键', () async {
    var n = 0;
    task.dispose();
    task = QuickCaptureReplyTask(
      api: api,
      userId: 'u',
      frames: frames.stream,
      ensureConnected: () async {},
      requestIdFactory: () => 'client-${++n}',
      pollInterval: const Duration(milliseconds: 5),
    );
    api.enqueue = () async {
      throw const NetworkError('响应丢失');
    };
    await expectLater(task.run('需求'), throwsA(isA<NetworkError>()));
    api.enqueue = null;
    api.candidates = [_summary('t')];
    completePage();
    expect(await task.run('需求'), '完整回复');
    expect(api.requests, ['client-1', 'client-1']);
    task.reset();
    api.enqueue = () async {
      throw const NetworkError('响应丢失');
    };
    await expectLater(task.run('需求'), throwsA(isA<NetworkError>()));
    expect(api.requests.last, 'client-2');
  });

  test('SSE 绑定轮次时带上 agentId；助手页据此显示身份', () async {
    completePage();
    final result = task.run('需求');
    emit(_event(EventTypes.userMessage, 1, request: _request, agent: 'a-9'));
    expect(await result, '完整回复');
    expect(task.agentId, 'a-9');
    expect(task.groupId, 'g');
  });

  test('轮询绑定轮次时带上 group_title；纯轮询路径没有 agentId', () async {
    api.candidates = [_summary('t', groupTitle: '季度复盘')];
    completePage();
    expect(await task.run('需求'), '完整回复');
    expect(task.groupTitle, '季度复盘');
    expect(task.agentId, isEmpty, reason: '轮询详情不带 agent；不能伪造一个');
  });

  test('重放重复事件只产生一份正文', () async {
    api.candidates = [_summary('t')];
    completePage();
    api.pages[null] = CursorPage(
      items: [...api.pages[null]!.items, ...api.pages[null]!.items],
    );
    expect(await task.run('需求'), '完整回复');
  });

  test('SSE 已绑定轮次时立即停止候选扫描，不再耗尽网关令牌桶', () async {
    final gate = Completer<void>();
    api.candidates = [
      for (var i = 0; i < 20; i++) _summary('old$i'),
      _summary('t'),
    ];
    for (var i = 0; i < 20; i++) {
      api.turns['old$i'] = _turn(id: 'old$i', request: '其他设备');
    }
    api.beforeGetTurn = () async {
      // 只卡住第一次候选扫描，等 SSE 先绑定本轮。
      if (!gate.isCompleted) await gate.future;
    };
    completePage();
    final result = task.run('需求');
    while (api.getTurnCalls == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    emit(_event(EventTypes.userMessage, 1, request: _request));
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    expect(await result, '完整回复');
    // 第一个候选 + 绑定后校验当前轮；历史候选不再逐个读取。
    expect(api.getTurnCalls, 2);
  });

  test('候选很多时每轮只扫描少量 turn，新轮次出现后仍能绑定', () async {
    api.candidates = [
      for (var i = 0; i < 12; i++) _summary('old$i'),
      _summary('t'),
    ];
    for (var i = 0; i < 12; i++) {
      api.turns['old$i'] = _turn(id: 'old$i', request: '其他设备');
    }
    completePage();
    expect(await task.run('需求'), '完整回复');
    expect(api.listCalls, greaterThan(1), reason: '超过单轮上限后应下一轮再扫');
    expect(
      api.turnsPerListCall.every((n) => n <= 6),
      isTrue,
      reason: '每轮最多扫描 5 个候选，再加绑定后校验当前轮 1 次',
    );
  });

  test('时间线遇 429 退避重试，恢复后仍完成正文交付', () async {
    completePage();
    var failures = 3;
    api.readTimeline = (_) async {
      if (failures-- > 0) throw const HttpError(429, 'too many requests');
      return api.pages[null]!;
    };
    final statuses = <String>[];
    final result = task.run('需求', onProgress: statuses.add);
    emit(_event(EventTypes.userMessage, 1, request: _request));
    expect(await result, '完整回复');
    expect(api.readCursors.length, 4);
    expect(
      statuses.where((s) => s == QuickCaptureReplyTask.retryStatus).length,
      3,
    );
  });
}
