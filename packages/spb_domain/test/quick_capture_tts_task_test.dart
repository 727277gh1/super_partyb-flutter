import 'dart:async';

import 'package:dio/dio.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

final _now = DateTime.utc(2026, 1, 1);

ChatGroup _group({bool tts = true, String user = 'u', String id = 'g'}) =>
    ChatGroup(
      id: id,
      userId: user,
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
  String user = 'u',
  String group = 'g',
  bool transient = false,
  Map<String, dynamic> payload = const {},
}) => ChatEvent(
  eventId: '$turn-$seq',
  userId: user,
  groupId: group,
  turnId: turn,
  eventType: type,
  seq: seq,
  globalSeq: seq,
  source: 'agent',
  transient: transient,
  createdAt: _now.add(Duration(seconds: seq)),
  payload: payload,
);

Map<String, dynamic> _ttsFile(String rel, String id) => {
  'relative_path': rel,
  'mime_type': 'audio/mpeg',
  'size_bytes': 10,
  'ufs_file_id': id,
};

ChatEvent _speech(int part, int seq, {String? id}) => _event(
  EventTypes.agentFileCreated,
  seq,
  payload: _ttsFile('reports/tts/t/speech_t_$part.mp3', id ?? 'f$part'),
);

ChatEvent _complete(int parts, int seq) =>
    _event(EventTypes.ttsCompleted, seq, payload: {'parts': parts});

class _Api extends ChatApi {
  _Api() : super(Dio());
  ChatGroup group = _group();
  List<ChatEvent> events = [];
  final pages = <String?, CursorPage<ChatEvent>>{};
  final cursors = <String?>[];
  final limits = <int?>[];
  int get reads => cursors.length;
  int groupReads = 0;
  Future<ChatGroup> Function()? readGroup;
  Future<CursorPage<ChatEvent>> Function(String? cursor)? readPage;

  @override
  Future<ChatGroup> getGroup(String groupId) async {
    groupReads++;
    return readGroup != null ? readGroup!() : group;
  }

  @override
  Future<CursorPage<ChatEvent>> groupTimeline(
    String groupId, {
    int? limit,
    String? beforeGlobalSeq,
  }) async {
    cursors.add(beforeGlobalSeq);
    limits.add(limit);
    return readPage != null
        ? readPage!(beforeGlobalSeq)
        : pages[beforeGlobalSeq] ?? CursorPage(items: events);
  }
}

class _ReplyApi extends _Api {
  int enqueues = 0;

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
    requestId: 'mq-u:client',
    inputText: '问题',
    status: 'completed',
    fanoutCount: 1,
    completedCount: 1,
    errorCount: 0,
    createdAt: _now,
  );

  void replyEvents() {
    events = [
      _event(EventTypes.userMessage, 1, payload: {'request_id': 'mq-u:client'}),
      _event(EventTypes.message, 2, payload: {'content': '回答正文'}),
      _event(EventTypes.done, 3),
      ...events,
    ];
  }
}

void main() {
  late _Api api;
  setUp(() => api = _Api());

  QuickCaptureTtsTask task({
    Duration timeout = const Duration(milliseconds: 30),
    Duration poll = const Duration(milliseconds: 1),
  }) => QuickCaptureTtsTask(
    api: api,
    userId: 'u',
    groupId: 'g',
    turnId: 't',
    pollInterval: poll,
    timeout: timeout,
  );

  test('跨两页使用 beforeGlobalSeq 读到本轮起点，去重并按分段排序', () async {
    final second = _speech(2, 4);
    api.pages[null] = CursorPage(
      items: [_complete(2, 5), second],
      nextCursor: '3',
    );
    api.pages['3'] = CursorPage(
      items: [second, _speech(1, 2), _event(EventTypes.userMessage, 1)],
      nextCursor: 'older',
    );
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.completed);
    expect(result.audio.map((f) => f.ufsFileId), ['f1', 'f2']);
    expect(result.expectedParts, 2);
    expect(api.cursors, [null, '3']);
    expect(api.limits, everyElement(500));
  });

  test('最新页都是其他轮次时仍向前翻，不能按最新完成事件绑定', () async {
    api.pages[null] = CursorPage(
      items: [
        _event(
          EventTypes.ttsCompleted,
          30,
          turn: 'other',
          payload: {'parts': 1},
        ),
      ],
      nextCursor: '20',
    );
    api.pages['20'] = CursorPage(
      items: [
        _complete(1, 3),
        _speech(1, 2),
        _event(EventTypes.userMessage, 1),
      ],
    );
    expect((await task().runResult()).audio.single.ufsFileId, 'f1');
    expect(api.cursors, [null, '20']);
  });

  test('重复游标有界终止，不能把当前页尾段交付为完整回复', () async {
    api.pages[null] = CursorPage(
      items: [_complete(2, 5), _speech(2, 4)],
      nextCursor: 'loop',
    );
    api.pages['loop'] = api.pages[null]!;
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.unavailable);
    expect(result.audio, isEmpty);
    expect(api.cursors, [null, 'loop']);
  });

  test('50 页上限有界终止，不能把不完整历史交付为完整回复', () async {
    api.readPage = (_) async => CursorPage(
      items: [_complete(1, api.reads + 1), _speech(1, 1)],
      nextCursor: '${api.reads}',
    );
    final result = await task(timeout: const Duration(seconds: 1)).runResult();
    expect(api.reads, 50);
    expect(result.status, QuickCaptureTtsStatus.unavailable);
    expect(result.audio, isEmpty);
  });

  test('完成事件先可见，尾段不能充数；等晚到的第一段后完整交付', () async {
    api.readPage = (_) async => CursorPage(
      items: [
        _complete(2, 5),
        _speech(2, 4),
        if (api.reads >= 2) _speech(1, 2),
      ],
    );
    final result = await task().runResult();
    expect(api.reads, 2);
    expect(result.status, QuickCaptureTtsStatus.completed);
    expect(result.audio.map((f) => f.ufsFileId), ['f1', 'f2']);
  });

  test('onAudio 只在从第 1 段起无缺口的前缀变长时通知，缺口后的段不提前交付', () async {
    api.readPage = (_) async {
      final read = api.reads;
      return CursorPage(
        items: [
          if (read >= 4) _complete(3, 9),
          if (read >= 2) _speech(3, 6),
          if (read >= 3) _speech(2, 4),
          _speech(1, 2),
        ],
      );
    };
    final prefixes = <List<String?>>[];
    final result = await task(timeout: const Duration(seconds: 2)).runResult(
      onAudio: (prefix) =>
          prefixes.add(prefix.map((f) => f.ufsFileId).toList()),
    );
    expect(prefixes, [
      ['f1'],
      ['f1', 'f2', 'f3'],
    ]);
    expect(result.status, QuickCaptureTtsStatus.completed);
    expect(result.audio.map((f) => f.ufsFileId), ['f1', 'f2', 'f3']);
  });

  test('只有尾段直到超时：标记部分结果，不能冒充完整回答', () async {
    api.events = [_complete(2, 5), _speech(2, 4)];
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.partial);
    expect(result.audio.map((f) => f.ufsFileId), ['f2']);
    expect(result.expectedParts, 2);
    expect(api.reads, greaterThan(1));
  });

  test('message 模式 parts=1 不代表拆块总数，晚到子段收齐也只标部分', () async {
    api.readPage = (_) async => CursorPage(
      items: [
        _event(EventTypes.ttsCompleted, 6, payload: {'seq': 2, 'parts': 1}),
        _event(
          EventTypes.agentFileCreated,
          4,
          payload: _ttsFile('reports/tts/t/message_2.mp3', 'base'),
        ),
        if (api.reads >= 2)
          _event(
            EventTypes.agentFileCreated,
            5,
            payload: _ttsFile('reports/tts/t/message_2_1.mp3', 'sub'),
          ),
      ],
    );
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.partial);
    expect(result.expectedParts, isNull);
    expect(result.audio.map((f) => f.ufsFileId), ['base', 'sub']);
  });

  test('完成事件缺少段数时不从可见文件数量推断完整', () async {
    api.events = [_event(EventTypes.ttsCompleted, 5), _speech(2, 4)];
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.partial);
    expect(result.audio.single.ufsFileId, 'f2');
    expect(result.expectedParts, isNull);
  });

  test('跨页修改按 seq 收敛到最新句柄，同路径只返回一份', () async {
    api.pages[null] = CursorPage(
      items: [
        _complete(1, 6),
        _event(
          EventTypes.agentFileModified,
          5,
          payload: {
            ..._ttsFile('reports/tts/t/speech_t_1.mp3', 'new'),
            'size_bytes': 20,
          },
        ),
      ],
      nextCursor: '4',
    );
    api.pages['4'] = CursorPage(
      items: [
        _speech(1, 2, id: 'old'),
        _event(EventTypes.userMessage, 1),
      ],
    );
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.completed);
    final file = result.audio.single;
    expect(file.ufsFileId, 'new');
    expect(file.action, 'modified');
    expect(file.sizeBytes, 20);
    expect(file.modifiedAt, _now.add(const Duration(seconds: 5)));
  });

  test('新页删除无 UFS id，旧页创建不能复活；保留未删除分段并标部分', () async {
    final original = _speech(1, 2);
    api.pages[null] = CursorPage(
      items: [
        _complete(2, 7),
        _event(
          EventTypes.agentFileDeleted,
          6,
          payload: {'relative_path': 'reports/tts/t/speech_t_1.mp3'},
        ),
        _speech(2, 4),
      ],
      nextCursor: '3',
    );
    api.pages['3'] = CursorPage(
      items: [original, original, _event(EventTypes.userMessage, 1)],
    );
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.partial);
    expect(result.audio.map((f) => f.ufsFileId), ['f2']);
  });

  test('后续轮次删除本轮路径仍参与生命周期归约，不能复活旧音频', () async {
    api.events = [
      _speech(1, 2),
      _complete(1, 3),
      _event(
        EventTypes.agentFileDeleted,
        8,
        turn: 'later',
        payload: {'relative_path': 'reports/tts/t/speech_t_1.mp3'},
      ),
    ];
    final result = await task().runResult();
    expect(result.audio, isEmpty);
    expect(result.status, QuickCaptureTtsStatus.timedOut);
  });

  test('隔离账号/群/轮次/路径，排除 transient、narration、filesummary 和普通文件', () async {
    api.events = [
      _speech(1, 2),
      _complete(1, 20),
      for (final type in [
        EventTypes.agentFileCreated,
        EventTypes.ttsFailed,
      ]) ...[
        _event(
          type,
          5,
          user: 'other',
          payload: _ttsFile('reports/tts/t/speech_t_2.mp3', 'bad-user'),
        ),
        _event(
          type,
          6,
          group: 'other',
          payload: _ttsFile('reports/tts/t/speech_t_3.mp3', 'bad-group'),
        ),
        _event(
          type,
          7,
          turn: 'other',
          payload: _ttsFile('reports/tts/other/speech_other_1.mp3', 'bad-turn'),
        ),
        _event(
          type,
          8,
          transient: true,
          payload: _ttsFile('reports/tts/t/speech_t_4.mp3', 'transient'),
        ),
      ],
      for (final path in [
        'reports/tts/other/message_1.mp3',
        'reports/tts/t/narration_t_1.mp3',
        'reports/tts/t/filesummary_t_1.mp3',
        'reports/other.mp3',
      ])
        _event(
          EventTypes.agentFileCreated,
          10 + path.length,
          payload: _ttsFile(path, path),
        ),
    ];
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.completed);
    expect(result.audio.map((f) => f.ufsFileId), ['f1']);
  });

  test('失败使用 completed_parts 等待晚到的可播部分，不等待失败段', () async {
    api.readPage = (_) async => CursorPage(
      items: [
        _event(
          EventTypes.ttsFailed,
          7,
          payload: {'parts': 99, 'completed_parts': 2, 'failed_part': 3},
        ),
        _speech(1, 2),
        if (api.reads >= 2) _speech(2, 4),
      ],
    );
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.partial);
    expect(result.expectedParts, 2);
    expect(result.audio.map((f) => f.ufsFileId), ['f1', 'f2']);
    expect(api.reads, 2);
  });

  test('message 失败缺少 completed_parts，保留已经可播的部分', () async {
    api.events = [
      _speech(1, 2),
      _event(EventTypes.ttsFailed, 5, payload: {'seq': 2}),
    ];
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.partial);
    expect(result.audio.single.ufsFileId, 'f1');
  });

  test('零段失败不返回音频；零段完成不假造语音', () async {
    api.events = [
      _event(EventTypes.ttsFailed, 5, payload: {'completed_parts': 0}),
    ];
    expect((await task().runResult()).status, QuickCaptureTtsStatus.failed);
    api.events = [_complete(0, 5)];
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.completed);
    expect(result.audio, isEmpty);
  });

  test('群未开启或归属不符时不读取 timeline', () async {
    for (final group in [
      _group(tts: false),
      _group(user: 'other'),
      _group(id: 'other'),
    ]) {
      api.group = group;
      final result = await task().runResult();
      expect(
        result.status,
        group.ttsEnabled
            ? QuickCaptureTtsStatus.unavailable
            : QuickCaptureTtsStatus.disabled,
      );
      expect(result.audio, isEmpty);
    }
    expect(api.reads, 0);
  });

  test('无终态即使有音频也只能超时，不提前交付正在生成的回答', () async {
    api.events = [_speech(1, 2)];
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.timedOut);
    expect(result.audio, isEmpty);
  });

  for (final phase in ['群配置', '第一页', '下一页', '轮询']) {
    test('取消覆盖$phase 在途等待，迟到成功/失败不能交付或继续翻页', () async {
      final entered = Completer<void>();
      final group = Completer<ChatGroup>();
      final page = Completer<CursorPage<ChatEvent>>();
      if (phase == '群配置') {
        api.readGroup = () {
          entered.complete();
          return group.future;
        };
      } else {
        api.readPage = (cursor) async {
          if (phase == '下一页' && cursor == null) {
            return CursorPage(items: [_complete(2, 5)], nextCursor: '3');
          }
          entered.complete();
          return phase == '轮询' ? const CursorPage(items: []) : page.future;
        };
      }
      final wait = task(
        timeout: const Duration(seconds: 5),
        poll: const Duration(seconds: 4),
      );
      final pending = wait.runResult();
      await entered.future;
      // 让轮询进入等待；取消不能等四秒的轮询计时器。
      await Future<void>.delayed(Duration.zero);
      wait.cancel();
      final result = await pending.timeout(const Duration(seconds: 1));
      final reads = api.reads;
      expect(result.status, QuickCaptureTtsStatus.cancelled);
      expect(result.audio, isEmpty);
      expect(wait.running, isFalse);
      group.complete(_group());
      if (phase == '下一页') {
        page.completeError(StateError('late failure'));
      } else {
        page.complete(
          CursorPage(
            items: [_speech(1, 2), _complete(1, 3)],
            nextCursor: 'late',
          ),
        );
      }
      await Future<void>.delayed(Duration.zero);
      expect(api.reads, reads);
    });

    test('总超时包含$phase 在途读取/轮询，返回后迟到读取无副作用', () async {
      final pendingGroup = Completer<ChatGroup>();
      final pendingPage = Completer<CursorPage<ChatEvent>>();
      if (phase == '群配置') {
        api.readGroup = () => pendingGroup.future;
      } else {
        api.readPage = (cursor) async {
          if (phase == '下一页' && cursor == null) {
            return CursorPage(items: [_complete(1, 5)], nextCursor: '3');
          }
          return phase == '轮询'
              ? const CursorPage(items: [])
              : pendingPage.future;
        };
      }
      final wait = task(poll: const Duration(seconds: 4));
      final result = await wait.runResult().timeout(const Duration(seconds: 1));
      expect(result.status, QuickCaptureTtsStatus.timedOut);
      expect(result.audio, isEmpty);
      expect(wait.running, isFalse);
      final reads = api.reads;
      pendingGroup.complete(_group());
      pendingPage.complete(CursorPage(items: [_speech(1, 2), _complete(1, 3)]));
      await Future<void>.delayed(Duration.zero);
      expect(api.reads, reads);
    });
  }

  test('取消后可再次运行，旧读取不能污染新一轮结果', () async {
    final entered = Completer<void>();
    final old = Completer<CursorPage<ChatEvent>>();
    api.readPage = (_) {
      entered.complete();
      return old.future;
    };
    final wait = task();
    final first = wait.runResult();
    await entered.future;
    wait.cancel();
    expect((await first).status, QuickCaptureTtsStatus.cancelled);
    api.readPage = null;
    api.events = [_speech(1, 2, id: 'new'), _complete(1, 3)];
    final second = await wait.runResult();
    old.complete(
      CursorPage(
        items: [
          _speech(1, 2, id: 'old'),
          _complete(1, 3),
        ],
      ),
    );
    expect(second.audio.single.ufsFileId, 'new');
  });

  test('最新 stream 终态覆盖旧终态，不把历史失败带入已完成的段数', () async {
    api.events = [
      _event(EventTypes.ttsFailed, 4, payload: {'completed_parts': 2}),
      _complete(1, 6),
      _speech(1, 2),
    ];
    final result = await task().runResult();
    expect(result.status, QuickCaptureTtsStatus.completed);
    expect(result.expectedParts, 1);
  });

  test('所有分段已删除时不能复活旧创建', () async {
    api.events = [
      _complete(1, 6),
      _speech(1, 2),
      _event(
        EventTypes.agentFileDeleted,
        5,
        payload: {'relative_path': 'reports/tts/t/speech_t_1.mp3'},
      ),
    ];
    final result = await task().runResult();
    expect(result.audio, isEmpty);
    expect(result.status, QuickCaptureTtsStatus.timedOut);
  });

  test('新轮询已看见删除但下一页超时，不能回退交付旧快照', () async {
    final late = Completer<CursorPage<ChatEvent>>();
    api.readPage = (cursor) async {
      if (api.reads == 1) {
        return CursorPage(items: [_complete(2, 6), _speech(1, 2)]);
      }
      if (cursor == null) {
        return CursorPage(
          items: [
            _event(
              EventTypes.agentFileDeleted,
              7,
              payload: {'relative_path': 'reports/tts/t/speech_t_1.mp3'},
            ),
          ],
          nextCursor: '6',
        );
      }
      return late.future;
    };
    final result = await task().runResult();
    expect(api.cursors, [null, null, '6']);
    expect(result.audio, isEmpty);
    expect(result.status, QuickCaptureTtsStatus.timedOut);
    late.complete(CursorPage(items: [_complete(2, 6), _speech(1, 2)]));
  });

  for (final failed in [false, true]) {
    test('组合回复传递${failed ? '部分' : '完整'}状态及正文，始终不再次 enqueue', () async {
      final api = _ReplyApi()
        ..events = [
          _speech(1, 4),
          failed
              ? _event(EventTypes.ttsFailed, 5, payload: {'completed_parts': 1})
              : _complete(1, 5),
        ];
      api.replyEvents();
      final reply = QuickCaptureVoiceReply(
        api: api,
        userId: 'u',
        frames: const Stream.empty(),
        ensureConnected: () async {},
        ttsTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(reply.dispose);
      final result = await reply.run(input: '问题', clientRequestId: 'client');
      expect(result.text, '回答正文');
      expect(result.audio.single.ufsFileId, 'f1');
      expect(
        result.ttsStatus,
        failed
            ? QuickCaptureTtsStatus.partial
            : QuickCaptureTtsStatus.completed,
      );
      expect(api.enqueues, 0);
    });
  }

  test('组合回复正文完成时取消，停止已经并行启动的 TTS', () async {
    final api = _ReplyApi()..replyEvents();
    final reply = QuickCaptureVoiceReply(
      api: api,
      userId: 'u',
      frames: const Stream.empty(),
      ensureConnected: () async {},
    );
    addTearDown(reply.dispose);
    final result = await reply.run(
      input: '问题',
      clientRequestId: 'client',
      onProgress: (message) {
        if (message == '正在等待语音回复…') reply.cancel();
      },
    );
    expect(result.text, '回答正文');
    expect(result.audio, isEmpty);
    expect(result.ttsStatus, QuickCaptureTtsStatus.cancelled);
    expect(api.groupReads, 1);
    expect(api.enqueues, 0);
  });

  test('组合回复取消在途 TTS 后只保留正文，迟到文件不再交付', () async {
    final api = _ReplyApi()..replyEvents();
    final entered = Completer<void>();
    final group = Completer<ChatGroup>();
    api.readGroup = () {
      entered.complete();
      return group.future;
    };
    final reply = QuickCaptureVoiceReply(
      api: api,
      userId: 'u',
      frames: const Stream.empty(),
      ensureConnected: () async {},
    );
    addTearDown(reply.dispose);
    final textReady = Completer<void>();
    final pending = reply.run(
      input: '问题',
      clientRequestId: 'client',
      onReplyText: (_) => textReady.complete(),
    );
    await entered.future;
    await textReady.future;
    reply.cancel();
    final result = await pending.timeout(const Duration(seconds: 1));
    expect(result.text, '回答正文');
    expect(result.audio, isEmpty);
    expect(result.ttsStatus, QuickCaptureTtsStatus.cancelled);
    expect(api.enqueues, 0);
    group.complete(_group());
    await Future<void>.delayed(Duration.zero);
    expect(api.groupReads, 1);
  });

  test('群配置与时间线遇 429 退避重试，恢复后仍完整交付', () async {
    var groupFailures = 1;
    api.readGroup = () async {
      if (groupFailures-- > 0) throw const HttpError(429, 'too many requests');
      return _group();
    };
    var pageFailures = 2;
    api.readPage = (_) async {
      if (pageFailures-- > 0) throw const HttpError(429, 'too many requests');
      return CursorPage(items: [_speech(1, 2), _complete(1, 3)]);
    };
    final result = await task(
      timeout: const Duration(seconds: 1),
      poll: const Duration(milliseconds: 2),
    ).runResult();
    expect(result.status, QuickCaptureTtsStatus.completed);
    expect(result.audio.single.ufsFileId, 'f1');
    expect(api.groupReads, 2);
    expect(api.reads, 3);
  });

  test('非可重试错误立即终止，不反复重试', () async {
    api.readGroup = () async => throw const HttpError(404, 'group not found');
    final result = await task(
      timeout: const Duration(seconds: 1),
      poll: const Duration(milliseconds: 2),
    ).runResult();
    expect(result.status, QuickCaptureTtsStatus.unavailable);
    expect(api.groupReads, 1);
    expect(api.reads, 0);
  });

  test('429 持续到超时返回超时而不是立即放弃等待', () async {
    api.readPage = (_) async => throw const HttpError(429, 'rate limited');
    final result = await task(
      timeout: const Duration(milliseconds: 40),
      poll: const Duration(milliseconds: 2),
    ).runResult();
    expect(result.status, QuickCaptureTtsStatus.timedOut);
    expect(api.reads, greaterThan(1));
  });

  test('原 run 列表接口保持兼容', () async {
    api.events = [_speech(1, 2), _complete(1, 3)];
    expect((await task().run()).single.ufsFileId, 'f1');
  });
}
