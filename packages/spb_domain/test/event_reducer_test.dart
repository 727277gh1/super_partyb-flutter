import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// [EventReducer] 的归约正确性测试。
///
/// 归约是对话 UI 的正确性核心，且是纯函数——所有状态显式传入，故可无头单测。
void main() {
  /// 造一个事件。默认 transient=false（落库事件），便于用 `globalSeq` 排序。
  ChatEvent ev(
    String type, {
    String id = '',
    String turnId = 'turn_1',
    Map<String, dynamic>? payload,
    bool transient = false,
    int seq = 1,
    int globalSeq = 1,
    String groupId = 'grp_1',
    String? agentId,
    String source = 'test',
  }) => ChatEvent(
    eventId: id.isEmpty ? '${type}_$globalSeq' : id,
    userId: 'usr_1',
    groupId: groupId,
    turnId: turnId,
    eventType: type,
    seq: seq,
    globalSeq: transient ? null : globalSeq,
    source: source,
    createdAt: DateTime.utc(2024, 3, 5, 8, 9, globalSeq.clamp(0, 59)),
    payload: payload,
    transient: transient,
    agentId: agentId,
  );

  /// EventReducer 的归约正确性测试（时间线核心）
  ///
  /// ⚠️ 本文件由 `event_reducer_test.dart` 按 **group 边界**拆出（issue #48）——
  /// 纯移动，**未改动任何断言**。`ev(...)` 辅助函数在每份文件里各带一份
  /// （同 `chat_stream_controller_stale_test.dart` 的既有先例：Dart 的测试
  /// 辅助无法跨文件共享，除非进 `lib/`——那会让测试代码进生产产物）。

  test('中断快照接管增量，历史回放保留独立段和中断标记', () {
    final complete = ev(EventTypes.message, payload: {'content': '完整段'});
    final interrupted = ev(
      EventTypes.messageInterrupted,
      globalSeq: 4,
      payload: {'content': '中断正文', 'reason': 'cancelled'},
    );
    final live = EventReducer.reduce([
      complete,
      ev(
        EventTypes.message,
        transient: true,
        globalSeq: 2,
        payload: {'content': '短增量'},
      ),
      ev(
        EventTypes.toolCall,
        globalSeq: 3,
        payload: {'id': 'tool', 'name': 'read'},
      ),
      interrupted,
    ]).items.whereType<AssistantMessageItem>().toList();
    final replay = EventReducer.reduce([complete, interrupted]).items
        .whereType<AssistantMessageItem>()
        .toList();
    expect(live.map((i) => (i.text, i.interrupted, i.isStreaming)), [
      ('完整段', false, false),
      ('中断正文', true, false),
    ]);
    expect(
      replay.map((i) => (i.text, i.interrupted, i.isStreaming)),
      live.map((i) => (i.text, i.interrupted, i.isStreaming)),
    );
  });

  group('user_message → UserMessageItem', () {
    test('正文取自 payload[input]，而非 payload[text]', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.userMessage,
          payload: {'input': '帮我看看这个报错', 'status': 'queued'},
        ),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single;
      expect(item, isA<UserMessageItem>());
      expect((item as UserMessageItem).text, '帮我看看这个报错');
      expect(item.turnId, 'turn_1');
    });

    test('payload[input] 缺失时回退 payload[text]', () {
      final r = EventReducer.reduce([
        ev(EventTypes.userMessage, payload: {'text': '兜底文本'}),
      ]);

      expect((r.items.single as UserMessageItem).text, '兜底文本');
    });

    test('payload 为 null 时产出空文本项被跳过（不渲染空气泡）', () {
      final r = EventReducer.reduce([ev(EventTypes.userMessage)]);
      expect(r.items, isEmpty);
    });

    test('id 取事件 eventId，供列表 diff 使用', () {
      final r = EventReducer.reduce([
        ev(EventTypes.userMessage, id: 'evt_user_1', payload: {'input': 'hi'}),
      ]);

      expect(r.items.single.id, 'evt_user_1');
    });

    test('落库的 user_message 推进 lastEventId（可作 SSE 游标）', () {
      final r = EventReducer.reduce([
        ev(EventTypes.userMessage, id: 'evt_user_9', payload: {'input': 'hi'}),
      ]);

      expect(r.lastEventId, 'evt_user_9');
    });

    test('来源从事件 source 映射到 UserMessageInputSource', () {
      for (final (raw, expected) in [
        ('user', UserMessageInputSource.user),
        ('twin', UserMessageInputSource.twin),
        ('system', UserMessageInputSource.system),
        ('schedule', UserMessageInputSource.schedule),
      ]) {
        final r = EventReducer.reduce([
          ev(EventTypes.userMessage, payload: {'input': '输入'}, source: raw),
        ]);
        expect(
          (r.items.single as UserMessageItem).inputSource,
          expected,
          reason: 'source=$raw',
        );
      }
    });

    test('本地回显 client 与未知来源 fail-open 为普通用户输入', () {
      for (final raw in ['client', '', 'future_source']) {
        final r = EventReducer.reduce([
          ev(
            EventTypes.userMessage,
            payload: {'input': '输入'},
            source: raw,
            transient: true,
          ),
        ]);
        expect(
          (r.items.single as UserMessageItem).inputSource,
          UserMessageInputSource.user,
          reason: 'source=$raw 不得显示成孪生/系统/自动',
        );
      }
    });

    test('服务端权威帧覆盖本地回显来源', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.userMessage,
          id: 'local-1',
          turnId: 'turn_7',
          payload: {'input': '你好', 'pending': true},
          source: 'client',
          transient: true,
        ),
        ev(
          EventTypes.userMessage,
          id: 'evt_real',
          turnId: 'turn_7',
          payload: {'input': '你好'},
          source: 'twin',
          globalSeq: 42,
        ),
      ]);

      expect(
        (r.items.single as UserMessageItem).inputSource,
        UserMessageInputSource.twin,
      );
    });
  });

  group('user_message 去重（乐观回显 + 服务端广播）', () {
    test('同一 turnId 的两条只产出一个气泡', () {
      final r = EventReducer.reduce([
        // 客户端乐观回显（transient，无 globalSeq）。
        ev(
          EventTypes.userMessage,
          id: 'local-1',
          turnId: 'turn_7',
          payload: {'input': '你好'},
          transient: true,
        ),
        // 服务端随后广播的真实事件（同一 turnId）。
        ev(
          EventTypes.userMessage,
          id: 'evt_real',
          turnId: 'turn_7',
          payload: {'input': '你好'},
          globalSeq: 42,
        ),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single as UserMessageItem;
      expect(item.text, '你好');
      // 服务端事件胜出：id 换成真实 eventId，游标才有意义。
      expect(item.id, 'evt_real');
      expect(r.lastEventId, 'evt_real');
    });

    test('agent_id 在权威帧到达后仍保留（供「重发」带上同一个 agent）', () {
      // 本地回显带 agent_id（客户端自己加的键），服务端事件不带。
      final r = EventReducer.reduce([
        ev(
          EventTypes.userMessage,
          id: 'local-1',
          turnId: 'turn_7',
          payload: {'input': '你好', 'agent_id': 'agt_x'},
          transient: true,
        ),
        ev(
          EventTypes.userMessage,
          id: 'evt_real',
          turnId: 'turn_7',
          payload: {'input': '你好'},
          globalSeq: 42,
        ),
      ]);

      expect((r.items.single as UserMessageItem).agentId, 'agt_x');
    });

    test('服务端事件自带 agent_id 时以它为准', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.userMessage,
          turnId: 'turn_7',
          payload: {'input': '你好', 'agent_id': 'agt_server'},
        ),
      ]);

      expect((r.items.single as UserMessageItem).agentId, 'agt_server');
    });

    test('pending 键只认字面 true（issue #52）', () {
      UserMessageItem reduceWith(Object? pending) =>
          EventReducer.reduce([
                ev(
                  EventTypes.userMessage,
                  turnId: 'turn_7',
                  payload: {
                    'input': '你好',
                    if (pending != null) 'pending': pending,
                  },
                  transient: true,
                ),
              ]).items.single
              as UserMessageItem;

      expect(reduceWith(true).pending, isTrue);
      expect(reduceWith(null).pending, isFalse, reason: '服务端权威帧不带这个键');
      expect(reduceWith(false).pending, isFalse);
      // 这是**客户端**独有的键，但 payload 是 JSON 透传：若将来有人把布尔
      // 序列化成字符串，`== true` 让「发送中」永不误弹（宁可不显示，也不要
      // 一条已落地的消息永远转圈）。
      expect(reduceWith('true').pending, isFalse);
    });

    test('两边都没有 agent_id 时为 null（不编造）', () {
      final r = EventReducer.reduce([
        ev(EventTypes.userMessage, turnId: 'turn_7', payload: {'input': '你好'}),
      ]);

      expect((r.items.single as UserMessageItem).agentId, isNull);
    });

    test('不同 turnId 的用户消息各自成项（不误合并）', () {
      final r = EventReducer.reduce([
        ev(EventTypes.userMessage, turnId: 'turn_a', payload: {'input': 'A'}),
        ev(EventTypes.userMessage, turnId: 'turn_b', payload: {'input': 'B'}),
      ]);

      expect(r.items, hasLength(2));
      expect(r.items.whereType<UserMessageItem>().map((e) => e.text), [
        'A',
        'B',
      ]);
    });

    test('去重后用户气泡仍排在 assistant 流式段落之前', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.userMessage,
          turnId: 'turn_7',
          payload: {'input': '你好'},
          transient: true,
        ),
        ev(
          EventTypes.message,
          turnId: 'turn_7',
          payload: {'text': '你好，有什么'},
          transient: true,
        ),
        ev(
          EventTypes.userMessage,
          turnId: 'turn_7',
          payload: {'input': '你好'},
          globalSeq: 42,
        ),
      ]);

      expect(r.items.first, isA<UserMessageItem>());
      expect(r.items.last, isA<AssistantMessageItem>());
      expect(r.items, hasLength(2));
    });

    test('turnId 为空时不参与去重（无法判定归属）', () {
      final r = EventReducer.reduce([
        ev(EventTypes.userMessage, turnId: '', payload: {'input': 'A'}),
        ev(EventTypes.userMessage, turnId: '', payload: {'input': 'B'}),
      ]);

      expect(r.items, hasLength(2));
    });
  });

  group('流式增量 vs 权威帧', () {
    test('transient message 追加到同一段', () {
      final r = EventReducer.reduce([
        ev(EventTypes.message, payload: {'text': '你好'}, transient: true),
        ev(
          EventTypes.message,
          payload: {'text': '，世界'},
          transient: true,
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single as AssistantMessageItem;
      expect(item.text, '你好，世界');
      expect(item.isStreaming, isTrue);
    });

    test('权威帧替换累积的增量（防断线残缺）', () {
      final r = EventReducer.reduce([
        ev(EventTypes.message, payload: {'text': '你好'}, transient: true),
        ev(
          EventTypes.message,
          payload: {'text': '，世界'},
          transient: true,
          globalSeq: 2,
        ),
        // 权威帧：段级完整文本，应替换而非追加。
        ev(EventTypes.message, payload: {'text': '你好，世界！'}, globalSeq: 3),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single as AssistantMessageItem;
      expect(item.text, '你好，世界！');
      expect(item.isStreaming, isFalse);
    });

    test('非流式 message 在同一段内替换（对齐「同 turn 权威帧拼接」不变式）', () {
      // 无工具轮分隔时，同 turn 的权威帧属同一段——后到的替换先前的，
      // 这是「权威帧是段级完整快照」的直接推论。
      final r = EventReducer.reduce([
        ev(EventTypes.message, payload: {'text': '完整回答'}, globalSeq: 1),
        ev(EventTypes.message, payload: {'text': '完整回答（修订）'}, globalSeq: 2),
      ]);

      expect(r.items, hasLength(1));
      expect((r.items.single as AssistantMessageItem).text, '完整回答（修订）');
    });

    test('多轮工具调用的权威帧各自成段（tool_call 是段落边界）', () {
      // 回归：Go 侧 `pigo_core.go` 约定「最终回复 = 同 turn 全部 message 权威帧
      // 拼接」，而 `segmentFlushed` 在 turn_start/turn_end 重置，故 N 个工具轮
      // 会产生 N 份完整权威帧。若不在 tool_call 处闭合段落，第二轮的权威帧会走
      // 「替换」分支把第一轮文本整个覆盖——多轮工具调用只剩最后一段。
      final r = EventReducer.reduce([
        ev(EventTypes.message, payload: {'text': '我先读参考材料'}, globalSeq: 1),
        ev(
          EventTypes.toolCall,
          payload: {'tool_call_id': 'c1', 'name': 'read_file'},
          globalSeq: 2,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'tool_call_id': 'c1', 'output': '...'},
          globalSeq: 3,
        ),
        ev(EventTypes.message, payload: {'text': '结论如下'}, globalSeq: 4),
      ]);

      final texts = r.items
          .whereType<AssistantMessageItem>()
          .map((e) => e.text)
          .toList();
      expect(texts, ['我先读参考材料', '结论如下']);
      expect(r.items, hasLength(3), reason: '两段回答 + 一个工具调用');
    });

    test('工具轮之间的流式增量不会跨轮追加到上一段', () {
      final r = EventReducer.reduce([
        ev(EventTypes.message, payload: {'text': '第一轮'}, transient: true),
        ev(
          EventTypes.toolCall,
          payload: {'tool_call_id': 'c1', 'name': 'x'},
          globalSeq: 2,
        ),
        ev(
          EventTypes.message,
          payload: {'text': '第二轮'},
          transient: true,
          globalSeq: 3,
        ),
      ]);

      final texts = r.items
          .whereType<AssistantMessageItem>()
          .map((e) => e.text)
          .toList();
      expect(texts, ['第一轮', '第二轮'], reason: '不应拼成「第一轮第二轮」');
    });

    test('thought 增量同样追加，且与 assistant 段落互不干扰', () {
      final r = EventReducer.reduce([
        ev(EventTypes.thought, payload: {'text': '想'}, transient: true),
        ev(
          EventTypes.thought,
          payload: {'text': '一下'},
          transient: true,
          globalSeq: 2,
        ),
        ev(
          EventTypes.message,
          payload: {'text': '答案'},
          transient: true,
          globalSeq: 3,
        ),
      ]);

      expect(r.items, hasLength(2));
      expect((r.items[0] as ThoughtItem).text, '想一下');
      expect((r.items[1] as AssistantMessageItem).text, '答案');
    });

    test('start 只闭合流式状态、不产生 item', () {
      final r = EventReducer.reduce([
        ev(EventTypes.start, payload: {'status': 'running'}),
      ]);
      expect(r.items, isEmpty);
    });

    // 2026-11-18 生产：客户端出现**重复的思考内容**，且刷新后消失。
    // 根因：服务端先发 transient 增量、再发权威快照（「增量追加、快照替换」契约），
    // 而 tool_call 是段落边界——pigo 的 toolCalls 增量帧**先于**本轮 message_end
    // 到达，快照到达时 current*Idx 已被清空，旧逻辑于是新建一段，同一段文本渲染两次。
    group('权威快照接回自己的流式段（防重复渲染）', () {
      test('思考：增量 + 权威快照只渲染一段', () {
        final r = EventReducer.reduce([
          ev(
            EventTypes.thought,
            id: 'th1',
            payload: {'text': '先看'},
            transient: true,
          ),
          ev(
            EventTypes.thought,
            id: 'th2',
            payload: {'text': '一下数据'},
            transient: true,
          ),
          ev(
            EventTypes.thought,
            id: 'th3',
            payload: {'text': '先看一下数据'},
            globalSeq: 3,
          ),
        ]);

        expect(r.items, hasLength(1), reason: '同一段思考不应出现两份');
        final item = r.items.single as ThoughtItem;
        expect(item.text, '先看一下数据');
        expect(item.isStreaming, isFalse);
      });

      test('思考：增量 → tool_call → 权威快照仍只一段（段落边界不得造成重复）', () {
        // 实测帧序：thinking 增量 → toolCalls 增量（tool_call 事件）→ message_end。
        final r = EventReducer.reduce([
          ev(
            EventTypes.thought,
            id: 'th1',
            payload: {'text': '该读文件了'},
            transient: true,
          ),
          ev(
            EventTypes.toolCall,
            id: 'tc1',
            payload: {
              'tool_call_id': 'c1',
              'name': 'bash',
              'status': 'running',
            },
            transient: true,
          ),
          ev(
            EventTypes.thought,
            id: 'th2',
            payload: {'text': '该读文件了'},
            globalSeq: 3,
          ),
        ]);

        final thoughts = r.items.whereType<ThoughtItem>().toList();
        expect(thoughts, hasLength(1), reason: '快照应接回工具调用之前那段思考');
        expect(thoughts.single.text, '该读文件了');
        expect(thoughts.single.isStreaming, isFalse);
        expect(r.items.whereType<ToolCallItem>(), hasLength(1));
        // 顺序：思考在工具之前（快照接回的是原位置，不是追加到末尾）。
        expect(r.items.indexWhere((e) => e is ThoughtItem), 0);
      });

      test('正文：增量 → tool_call → 权威快照仍只一段', () {
        final r = EventReducer.reduce([
          ev(
            EventTypes.message,
            id: 'm1',
            payload: {'text': '我先读参考材料'},
            transient: true,
          ),
          ev(
            EventTypes.toolCall,
            id: 'tc1',
            payload: {
              'tool_call_id': 'c1',
              'name': 'read_file',
              'status': 'running',
            },
            transient: true,
          ),
          ev(
            EventTypes.message,
            id: 'm2',
            payload: {'text': '我先读参考材料'},
            globalSeq: 3,
          ),
        ]);

        final texts = r.items
            .whereType<AssistantMessageItem>()
            .map((e) => e.text)
            .toList();
        expect(texts, ['我先读参考材料'], reason: '过渡语不应因段落边界渲染两遍');
      });

      test('增量丢帧时快照仍接管同一段（文本以快照为准）', () {
        final r = EventReducer.reduce([
          ev(
            EventTypes.thought,
            id: 'th1',
            payload: {'text': '先看'},
            transient: true,
          ),
          // 后半截增量被限流丢掉：快照比累积文本长。
          ev(
            EventTypes.thought,
            id: 'th2',
            payload: {'text': '先看一下完整数据'},
            globalSeq: 2,
          ),
        ]);

        expect(r.items, hasLength(1));
        expect((r.items.single as ThoughtItem).text, '先看一下完整数据');
      });

      test('历史回放（无增量的连续权威帧）不得互相覆盖', () {
        // 回放时 transient 增量不落库，一个 turn 的多轮思考都是权威帧。
        // 若把「接回」错写成「替换 currentThoughtIdx」，上一轮思考会被覆盖。
        final r = EventReducer.reduce([
          ev(EventTypes.thought, id: 'th1', payload: {'text': '第一轮思考'}),
          ev(
            EventTypes.toolCall,
            payload: {'tool_call_id': 'c1', 'name': 'bash'},
            globalSeq: 2,
          ),
          ev(
            EventTypes.thought,
            id: 'th2',
            payload: {'text': '第二轮思考'},
            globalSeq: 3,
          ),
        ]);

        final texts = r.items
            .whereType<ThoughtItem>()
            .map((e) => e.text)
            .toList();
        expect(texts, ['第一轮思考', '第二轮思考']);
      });

      test('跨 turn 的残留索引不接管（防重放顺序错乱）', () {
        final r = EventReducer.reduce([
          ev(
            EventTypes.thought,
            id: 'th1',
            turnId: 'turn_1',
            payload: {'text': '上一轮思考'},
            transient: true,
          ),
          ev(
            EventTypes.thought,
            id: 'th2',
            turnId: 'turn_2',
            payload: {'text': '这一轮思考'},
            globalSeq: 2,
          ),
        ]);

        final texts = r.items
            .whereType<ThoughtItem>()
            .map((e) => e.text)
            .toList();
        expect(texts, ['上一轮思考', '这一轮思考'], reason: '不同 turn 的段落不得互相接管');
      });
    });
  });

  group('tool_call / tool_result 配对', () {
    test('按 tool_call_id 合并为一项', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolCall,
          payload: {
            'tool_call_id': 'call_1',
            'name': 'read_file',
            'args': {'p': 'a.txt'},
          },
        ),
        ev(
          EventTypes.toolResult,
          payload: {'tool_call_id': 'call_1', 'output': '文件内容'},
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single as ToolCallItem;
      expect(item.name, 'read_file');
      expect(item.output, '文件内容');
      expect(item.isComplete, isTrue);
      expect(item.args?['p'], 'a.txt');
    });

    test('result 先于 call 到达时独立成项，不丢信息', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolResult,
          payload: {'tool_call_id': 'call_x', 'output': '孤儿结果'},
        ),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single as ToolCallItem;
      expect(item.output, '孤儿结果');
      expect(item.isComplete, isTrue);
    });

    test('工具轮之间的权威帧不会覆盖前一工具轮的文本（多轮拼接）', () {
      // 与「多轮工具调用的权威帧各自成段」同源：这里验证工具轮全带权威帧的形态。
      final r = EventReducer.reduce([
        ev(EventTypes.message, payload: {'text': '过渡语一'}, globalSeq: 1),
        ev(
          EventTypes.toolCall,
          payload: {'tool_call_id': 'c1', 'name': 'a'},
          globalSeq: 2,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'tool_call_id': 'c1', 'output': 'ra'},
          globalSeq: 3,
        ),
        ev(EventTypes.message, payload: {'text': '过渡语二'}, globalSeq: 4),
        ev(
          EventTypes.toolCall,
          payload: {'tool_call_id': 'c2', 'name': 'b'},
          globalSeq: 5,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'tool_call_id': 'c2', 'output': 'rb'},
          globalSeq: 6,
        ),
        ev(EventTypes.message, payload: {'text': '最终结论'}, globalSeq: 7),
      ]);

      final texts = r.items
          .whereType<AssistantMessageItem>()
          .map((e) => e.text)
          .toList();
      expect(texts, ['过渡语一', '过渡语二', '最终结论']);
    });

    test('两个 call 各自配对（不串味）', () {
      final r = EventReducer.reduce([
        ev(EventTypes.toolCall, payload: {'tool_call_id': 'c1', 'name': 'a'}),
        ev(
          EventTypes.toolCall,
          payload: {'tool_call_id': 'c2', 'name': 'b'},
          globalSeq: 2,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'tool_call_id': 'c1', 'output': 'ra'},
          globalSeq: 3,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'tool_call_id': 'c2', 'output': 'rb'},
          globalSeq: 4,
        ),
      ]);

      expect(r.items, hasLength(2));
      expect((r.items[0] as ToolCallItem).output, 'ra');
      expect((r.items[1] as ToolCallItem).output, 'rb');
    });
  });

  group('同一调用的重复 tool_call（tool_execution_start）合并', () {
    // 生产真实形态（2026-11，turn 06e3bd60 / 3c4e87c8 实测）：
    //   seq=8 tool_call {"arguments":{...},"id":"call_x","name":"read"}   ← 权威帧（handleAuthoritative）
    //   seq=9 tool_call {"id":"call_x","name":"read","status":"running"} ← tool_execution_start（c8041a65）
    //   seq=10 tool_result {"id":"call_x","status":"completed"}
    // webapp 用 dedupeToolCallsById 按 id 合并；归约器此前把②当新行且覆盖
    // toolIdxById，导致「两个气泡一个有数据一个没数据」。
    test('tool_execution_start 不开新行：就地更新既有调用（保 id / 保参数）', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolCall,
          payload: {
            'id': 'call_f7d57',
            'name': 'read',
            'arguments': {'path': '/tmp/a.md'},
          },
          id: 'evt_8',
        ),
        ev(
          EventTypes.toolCall,
          payload: {'id': 'call_f7d57', 'name': 'read', 'status': 'running'},
          id: 'evt_9',
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(1), reason: '同 id 不应产生两个气泡');
      final item = r.items.single as ToolCallItem;
      expect(item.id, 'evt_8', reason: '保留首见（权威帧）的 eventId，避免 ValueKey 抖动');
      expect(item.name, 'read');
      expect(item.args?['path'], '/tmp/a.md');
      expect(item.isComplete, isFalse, reason: '尚未收到结果，不能谎报完成');
    });

    test('合并后 tool_result 正常回填（生产三连序列）', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolCall,
          payload: {
            'id': 'call_f7d57',
            'name': 'read',
            'arguments': {'path': '/tmp/a.md'},
          },
          id: 'evt_8',
        ),
        ev(
          EventTypes.toolCall,
          payload: {'id': 'call_f7d57', 'name': 'read', 'status': 'running'},
          id: 'evt_9',
          globalSeq: 2,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'id': 'call_f7d57', 'name': 'read', 'status': 'completed'},
          id: 'evt_10',
          globalSeq: 3,
        ),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single as ToolCallItem;
      expect(item.isComplete, isTrue);
      expect(item.args?['path'], '/tmp/a.md');
    });

    test('结果先到、重复 call 后到：孤儿结果行被合并而非新增', () {
      // tool_result 分支的孤儿路径会先开一行（id=result 的 eventId）；
      // 随后的重复 tool_call 不应再开第二行。tool_result 的真实形态是
      // {id, name, status}（pigo headless 不回传结果正文），故用显式
      // output 键验证「孤儿行已有的输出不丢」。
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolResult,
          payload: {
            'id': 'call_x',
            'name': 'bash',
            'status': 'completed',
            'output': '文件列表',
          },
          id: 'evt_10',
        ),
        ev(
          EventTypes.toolCall,
          payload: {'id': 'call_x', 'name': 'bash', 'status': 'running'},
          id: 'evt_9',
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(1), reason: '同 id 不得出两行');
      final item = r.items.single as ToolCallItem;
      expect(item.output, '文件列表', reason: '孤儿行已有的输出不丢');
      expect(item.isComplete, isTrue);
    });

    test('第二个 tool_call 带完整参数时补齐首见缺失', () {
      // 乱序边界：权威帧参数缺失（极端情况）而 execution_start 反而带了参数。
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolCall,
          payload: {'id': 'call_y', 'name': 'bash'},
          id: 'evt_1',
        ),
        ev(
          EventTypes.toolCall,
          payload: {
            'id': 'call_y',
            'name': 'bash',
            'arguments': {'command': 'ls'},
          },
          id: 'evt_2',
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(1));
      final item = r.items.single as ToolCallItem;
      expect(item.args?['command'], 'ls');
    });

    test('不同 id 的 tool_call 不受影响，仍各开一行', () {
      final r = EventReducer.reduce([
        ev(EventTypes.toolCall, payload: {'id': 'c1', 'name': 'a'}, id: 'e1'),
        ev(
          EventTypes.toolCall,
          payload: {'id': 'c2', 'name': 'b'},
          id: 'e2',
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(2));
    });

    test('同 call_id 但不同 turn 不合并（两个 turn 撞名不得串行）', () {
      // call_id 的唯一性只由产生它的执行器会话保证；两个 turn 撞名时
      // （如重试重放、或调用方复用简单命名），按裸 id 合并会把第二个
      // turn 的调用并进第一个 turn 的行——第二个 turn 整行消失。
      // 键必须含 turnId。webapp 的 collectToolCalls 同样按 turn 内去重。
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolCall,
          payload: {'id': 'c0', 'name': 'tool_0'},
          turnId: 'turn_1',
          id: 't1_tc0',
        ),
        ev(
          EventTypes.toolCall,
          payload: {'id': 'c0', 'name': 'tool_0'},
          turnId: 'turn_2',
          id: 't2_tc0',
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(2), reason: '不同 turn 的同名 call 各自成行');
      expect((r.items[0] as ToolCallItem).turnId, 'turn_1');
      expect((r.items[1] as ToolCallItem).turnId, 'turn_2');
    });

    test('tool_result 按 turnId + call_id 回填，不串到别 turn 的同 id 调用', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolCall,
          payload: {'id': 'c0', 'name': 'a'},
          turnId: 'turn_1',
          id: 't1_tc0',
        ),
        ev(
          EventTypes.toolCall,
          payload: {'id': 'c0', 'name': 'a'},
          turnId: 'turn_2',
          id: 't2_tc0',
          globalSeq: 2,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'id': 'c0', 'output': 'r2'},
          turnId: 'turn_2',
          id: 't2_tr0',
          globalSeq: 3,
        ),
        ev(
          EventTypes.toolResult,
          payload: {'id': 'c0', 'output': 'r1'},
          turnId: 'turn_1',
          id: 't1_tr0',
          globalSeq: 4,
        ),
      ]);

      expect(r.items, hasLength(2));
      expect((r.items[0] as ToolCallItem).output, 'r1');
      expect((r.items[1] as ToolCallItem).output, 'r2');
    });

    test('无 tool_call_id 的 tool_call 不合并（旧行为：独立成行）', () {
      // 无法关联调用者，合并会张冠李戴；保持旧路径。
      final r = EventReducer.reduce([
        ev(EventTypes.toolCall, payload: {'name': 'a'}, id: 'e1'),
        ev(EventTypes.toolCall, payload: {'name': 'a'}, id: 'e2', globalSeq: 2),
      ]);

      expect(r.items, hasLength(2));
    });
  });

  group('确认卡状态', () {
    test('confirmation_required 产出未解决卡片', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.confirmationRequired,
          payload: {
            'question': '继续吗？',
            'options': ['继续', '停止'],
          },
        ),
      ]);

      final card = r.items.single as ConfirmationItem;
      expect(card.question, '继续吗？');
      expect(card.options, ['继续', '停止']);
      expect(card.resolved, isFalse);
    });

    test('confirmation_required 带上 groupId（resolve 路径需要它，issue #1）', () {
      // 真实写端点：POST /api/chat/groups/:group_id/confirmations/:id/resolve
      // 只凭 confirmation_id 拼不出该路径，故归约时必须把事件里的 group 带上。
      final r = EventReducer.reduce([
        ev(
          EventTypes.confirmationRequired,
          groupId: 'grp_abc',
          payload: {'question': '继续吗？', 'confirmation_id': 'cf_row_1'},
        ),
      ]);

      final card = r.items.single as ConfirmationItem;
      expect(card.groupId, 'grp_abc');
      expect(card.confirmationId, 'cf_row_1');
      expect(card.canResolve, isTrue);
    });

    test('缺 confirmation_id 或 groupId 时 canResolve 为 false', () {
      // 两个 id 都必须齐备：缺 group_id 拼不出真实路径，缺 confirmation_id
      // 服务端 0 行受影响。
      final r = EventReducer.reduce([
        ev(
          EventTypes.confirmationRequired,
          payload: {'question': '只有 question'},
        ),
      ]);
      expect((r.items.single as ConfirmationItem).canResolve, isFalse);
    });

    test('confirmation_resolved 把对应卡片标为已解决', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.confirmationRequired,
          turnId: 'turn_1',
          payload: {'question': '继续吗？'},
        ),
        ev(EventTypes.confirmationResolved, turnId: 'turn_1', globalSeq: 2),
      ]);

      expect(r.items, hasLength(1));
      expect((r.items.single as ConfirmationItem).resolved, isTrue);
    });

    test('confirmation_expired 复用同一段标记逻辑（卡片置为已解决）', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.confirmationRequired,
          turnId: 'turn_1',
          payload: {'question': '继续吗？'},
        ),
        ev(
          EventTypes.confirmationExpired,
          turnId: 'turn_1',
          payload: {'expired_at': '2024-03-05T08:10:00Z'},
          globalSeq: 2,
        ),
      ]);

      expect(r.items, hasLength(1));
      final card = r.items.single as ConfirmationItem;
      expect(card.resolved, isTrue);
      // 标记已解决后仍必须保留 groupId（resolve 路径需要它）。
      expect(card.groupId, 'grp_1');
      // 卡片本身保留在时间线上（呈现「确认已失效」而非凭空消失）。
      expect(card.question, '继续吗？');
    });

    test('按 turnId 匹配：A 的过期不会误标 B 的卡片', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.confirmationRequired,
          turnId: 'turn_A',
          payload: {'question': 'A?'},
        ),
        ev(
          EventTypes.confirmationRequired,
          turnId: 'turn_B',
          payload: {'question': 'B?'},
          globalSeq: 2,
        ),
        ev(EventTypes.confirmationExpired, turnId: 'turn_A', globalSeq: 3),
      ]);

      expect(r.items, hasLength(2));
      final a = r.items[0] as ConfirmationItem;
      final b = r.items[1] as ConfirmationItem;
      expect(a.resolved, isTrue, reason: 'A 自己过期');
      expect(b.resolved, isFalse, reason: 'B 不该被 A 的过期事件波及');
    });

    test('无对应卡片时静默忽略（不抛异常）', () {
      final r = EventReducer.reduce([
        ev(EventTypes.confirmationExpired, turnId: 'turn_none'),
      ]);

      expect(r.items, isEmpty);
    });

    test('已解决的卡片不会被再次标记（幂等）', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.confirmationRequired,
          turnId: 'turn_1',
          payload: {'question': 'Q'},
        ),
        ev(EventTypes.confirmationResolved, turnId: 'turn_1', globalSeq: 2),
        ev(EventTypes.confirmationExpired, turnId: 'turn_1', globalSeq: 3),
      ]);

      expect(r.items, hasLength(1));
      expect((r.items.single as ConfirmationItem).resolved, isTrue);
    });
  });

  group('终态与游标', () {
    test('done 闭合所有流式段落', () {
      final r = EventReducer.reduce([
        ev(EventTypes.message, payload: {'text': '回答'}, transient: true),
        ev(
          EventTypes.thought,
          payload: {'text': '想法'},
          transient: true,
          globalSeq: 2,
        ),
        ev(EventTypes.done, payload: {'status': 'completed'}, globalSeq: 3),
      ]);

      expect((r.items[0] as AssistantMessageItem).isStreaming, isFalse);
      expect((r.items[1] as ThoughtItem).isStreaming, isFalse);
    });

    test('done 给未完成的工具调用补「无输出」提示（避免永远转圈）', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.toolCall,
          payload: {'tool_call_id': 'c1', 'name': 'slow'},
        ),
        ev(EventTypes.done, payload: {'status': 'failed'}, globalSeq: 2),
      ]);

      final item = r.items.single as ToolCallItem;
      expect(item.isComplete, isTrue);
      expect(item.output, '(无输出)');
    });

    test('transient 事件不推进 lastEventId（否则重连会跳过权威帧）', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.message,
          id: 'real_1',
          payload: {'text': 'x'},
          globalSeq: 1,
        ),
        ev(
          EventTypes.message,
          id: 'inc_2',
          payload: {'text': 'y'},
          transient: true,
        ),
      ]);

      expect(r.lastEventId, 'real_1');
    });

    test('error 事件产出 ErrorItem', () {
      final r = EventReducer.reduce([
        ev(EventTypes.error, payload: {'error': '执行失败'}),
      ]);

      expect((r.items.single as ErrorItem).message, '执行失败');
    });

    test('error 事件只带 content 时也能出真实文案（不是「未知错误」）', () {
      // 服务端 error 事件的实际 payload 是 `{"content": …}`
      // （chatexec 的 flushEvent / turn_worker 的超时与中断分支；生产库实测
      // 为 `{"content":"transport: upstream 429"}`）。此处兼归约层和行为层
      // 一起守：键读不到时用户会看到「未知错误」，真实原因静默丢失。
      final r = EventReducer.reduce([
        ev(EventTypes.error, payload: {'content': 'transport: upstream 429'}),
      ]);

      expect((r.items.single as ErrorItem).message, 'transport: upstream 429');
    });

    test('error 事件带 code 时：OOM 不给重发，限流给重发（#182 / #115）', () {
      // 服务端对「值不值得重发」给了真源（`chatbus.Retryable`）：OOM 重发必然再
      // 撞同一面墙（同样输入 + 同样内存上限），限流则值得再试。归约层是唯一
      // 能把它落成 `ErrorItem` 表现位的地方。
      final oom =
          EventReducer.reduce([
                ev(
                  EventTypes.error,
                  payload: {
                    'code': 'oom_kill',
                    'message': '执行被内存上限 1024 MB 打断（OOM），本轮未完成',
                    'detail': 'OOM killer',
                  },
                ),
              ]).items.single
              as ErrorItem;

      expect(oom.isRecoverable, isFalse);
      expect(oom.code, 'oom_kill');
      expect(oom.detail, 'OOM killer');

      final limited =
          EventReducer.reduce([
                ev(
                  EventTypes.error,
                  payload: {'code': 'upstream_rate_limited', 'message': '上游限流'},
                ),
              ]).items.single
              as ErrorItem;

      expect(limited.isRecoverable, isTrue);
      expect(limited.code, 'upstream_rate_limited');
      expect(limited.detail, isNull);
    });

    test('error 事件无 code / 未知 code 时保持可重发（fail-open）', () {
      // 历史事件（#182 之前只写 content）与未来服务端先发的新 code 都不能
      // 把「重发」入口收掉——那是用户可见的负向行为变化。
      for (final payload in <Map<String, dynamic>>[
        {'content': 'transport: upstream 429'},
        {'code': 'brand_new_code', 'message': '新错误'},
      ]) {
        final item =
            EventReducer.reduce([ev(EventTypes.error, payload: payload)])
                    .items
                    .single
                as ErrorItem;

        expect(item.isRecoverable, isTrue, reason: '$payload');
      }
    });

    test('follow_up_suggested 产出建议项；空建议不产出', () {
      final withItems = EventReducer.reduce([
        ev(
          EventTypes.followUpSuggested,
          payload: {
            'suggestions': ['再问一句'],
          },
        ),
      ]);
      expect((withItems.items.single as FollowUpSuggestionItem).suggestions, [
        '再问一句',
      ]);

      final empty = EventReducer.reduce([
        ev(EventTypes.followUpSuggested, payload: {'suggestions': <String>[]}),
      ]);
      expect(empty.items, isEmpty);
    });

    test('follow_up_suggested 钉到所属 turn 末尾（2026-11-18 顺序反转后）', () {
      // 服务端改成「建议先发、正文后写」：建议事件的 seq 小于正文帧，
      // 若只按 seq 排，用户会先看到卡片、后看到答案。
      final r = EventReducer.reduce([
        ev(
          EventTypes.followUpSuggested,
          payload: {
            'suggestions': ['再问一句'],
          },
          seq: 2,
          globalSeq: 2,
        ),
        ev(
          EventTypes.message,
          payload: {'content': '正文答案'},
          seq: 3,
          globalSeq: 3,
        ),
      ]);

      expect(r.items, hasLength(2));
      expect(r.items.first, isA<AssistantMessageItem>());
      expect((r.items.first as AssistantMessageItem).text, '正文答案');
      expect(r.items.last, isA<FollowUpSuggestionItem>());
    });

    test('钉末尾只作用于所属 turn，不跨 turn 移动，且重放幂等', () {
      final events = <ChatEvent>[
        ev(
          EventTypes.followUpSuggested,
          payload: {
            'suggestions': ['第一轮建议'],
          },
          turnId: 'turn_a',
          seq: 2,
          globalSeq: 2,
        ),
        ev(
          EventTypes.message,
          payload: {'content': '第一轮正文'},
          turnId: 'turn_a',
          seq: 3,
          globalSeq: 3,
        ),
        ev(
          EventTypes.userMessage,
          payload: {'input': '第二轮提问'},
          turnId: 'turn_b',
          seq: 1,
          globalSeq: 4,
        ),
        ev(EventTypes.start, turnId: 'turn_b', seq: 2, globalSeq: 5),
        ev(
          EventTypes.message,
          payload: {'content': '第二轮正文'},
          turnId: 'turn_b',
          seq: 3,
          globalSeq: 6,
        ),
      ];

      final first = EventReducer.reduce(events);
      expect(first.items.map((e) => e.turnId).toList(), [
        'turn_a',
        'turn_a',
        'turn_b',
        'turn_b',
      ]);
      expect(first.items[0], isA<AssistantMessageItem>());
      expect(first.items[1], isA<FollowUpSuggestionItem>());
      expect(first.items[2], isA<UserMessageItem>());
      expect(first.items[3], isA<AssistantMessageItem>());

      // 重放同一批事件：顺序不再变化（已排好的列表再跑一遍不变）。
      final again = EventReducer.reduce(events);
      expect(
        again.items.map((e) => e.id).toList(),
        first.items.map((e) => e.id).toList(),
      );
    });

    test('控制/诊断事件不进对话列表', () {
      final r = EventReducer.reduce([
        ev(EventTypes.heartbeat, payload: {}),
        ev(EventTypes.queueState, payload: {'status': 'queued'}, globalSeq: 2),
        ev(EventTypes.executorStarted, payload: {}, globalSeq: 3),
        ev(EventTypes.goalUpdated, payload: {}, globalSeq: 4),
      ]);

      expect(r.items, isEmpty);
    });

    test('goal_updated 即使带完整快照也不进对话列表', () {
      // 归约器的 default 丢弃是**有意**的：目标快照走 `goalUpdates` 通道
      // （见 `ChatStreamController._onFrame` 的提前分流），时间线里不该出现
      // 「目标已更新」气泡。上面的用例用空 payload，这里用真实形态钉住。
      final r = EventReducer.reduce([
        ev(
          EventTypes.goalUpdated,
          payload: {
            'op': 'task_status',
            'goal': {'id': 'goal_1', 'goal_text': '把同步做稳'},
            'tasks': [
              {'task_id': 't1', 'status': 'in_progress'},
            ],
            'progress': {'total': 1, 'completed': 0},
          },
          globalSeq: 1,
        ),
      ]);

      expect(r.items, isEmpty);
      expect(r.gateDecisions, isEmpty);
      expect(r.activities, isEmpty);
    });

    test('未知事件类型不再静默：产出一行可见的「未知事件」（#117）', () {
      // ⚠️ 行为变更是**有意**的（issue #116 / #117）：这条用例此前断言
      // 「静默忽略（向前兼容）」。但静默的代价是这个形状在历史上已经吞过两次
      // 真事件（`agent.file.*` 2927 条、`goal_gate_stopped`）——用户的感受是
      // 「回答缺了一块」，而测试全绿。
      //
      // 现在的契约是：不认识 + 落库 + 非诊断类 ⇒ 产 [UnknownEventItem]；
      // 增量 / 服务端标诊断 / 登记在 `EventTypes.diagnosticOnly` 的控制类仍静默
      // （逐条见 `event_reducer_contract_drift_test.dart`）。
      final r = EventReducer.reduce([
        ev('brand_new_event', payload: {'text': 'x'}),
      ]);

      expect(r.items, hasLength(1));
      expect(r.items.single, isA<UnknownEventItem>());
      expect((r.items.single as UnknownEventItem).eventType, 'brand_new_event');
    });

    test('token_usage 不进时间线（观测数据不挤占对话事件）', () {
      // 它是**落库业务事件**（有 eventId、推游标），但不在渲染白名单里：
      // 账单位于顶部读数区（见 ConversationPage 的 _UsageBar），进时间线会把
      // 对话冲散。归约器无 case → 落到 default，不产生任何条目。
      final r = EventReducer.reduce([
        ev(
          EventTypes.tokenUsage,
          payload: {'input_tokens': 100, 'output_tokens': 20, 'calls': 1},
        ),
      ]);

      expect(r.items, isEmpty);
      expect(r.gateDecisions, isEmpty);
      expect(r.activities, isEmpty);
      // 也不能把它当成活动状态或成本：
      expect(r.executionStatus, isNull);
      expect(r.contextUsage, isNull);
    });

    test('空输入产出空结果', () {
      final r = EventReducer.reduce(const <ChatEvent>[]);
      expect(r.items, isEmpty);
      expect(r.lastEventId, isEmpty);
    });
  });

  group('端到端：一个完整 turn 的归约', () {
    test('user_message → start → 增量 → 权威帧 → tool → done 的最终形态', () {
      final r = EventReducer.reduce([
        ev(
          EventTypes.userMessage,
          turnId: 't1',
          payload: {'input': '读一下 a.txt'},
          globalSeq: 1,
        ),
        ev(
          EventTypes.start,
          turnId: 't1',
          payload: {'status': 'running'},
          globalSeq: 2,
        ),
        ev(
          EventTypes.message,
          turnId: 't1',
          payload: {'text': '好的'},
          transient: true,
        ),
        ev(
          EventTypes.message,
          turnId: 't1',
          payload: {'text': '，我看'},
          transient: true,
          globalSeq: 3,
        ),
        ev(
          EventTypes.message,
          turnId: 't1',
          payload: {'text': '好的，我看一下'},
          globalSeq: 4,
        ),
        ev(
          EventTypes.toolCall,
          turnId: 't1',
          payload: {
            'tool_call_id': 'c1',
            'name': 'read_file',
            'args': {'p': 'a.txt'},
          },
          globalSeq: 5,
        ),
        ev(
          EventTypes.toolResult,
          turnId: 't1',
          payload: {'tool_call_id': 'c1', 'output': '...'},
          globalSeq: 6,
        ),
        ev(
          EventTypes.done,
          turnId: 't1',
          payload: {'status': 'completed'},
          globalSeq: 7,
        ),
      ]);

      expect(r.items, hasLength(3));
      expect(r.items[0], isA<UserMessageItem>());
      expect((r.items[0] as UserMessageItem).text, '读一下 a.txt');
      expect(r.items[1], isA<AssistantMessageItem>());
      expect((r.items[1] as AssistantMessageItem).text, '好的，我看一下');
      expect((r.items[1] as AssistantMessageItem).isStreaming, isFalse);
      expect((r.items[2] as ToolCallItem).name, 'read_file');

      expect(r.lastEventId, 'done_7');
    });
  });
}
