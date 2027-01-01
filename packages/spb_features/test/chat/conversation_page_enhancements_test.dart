import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

import '../support/conversation_page_harness.dart';

void main() {
  setUpHarness();
  tearDownHarness();
  setUp(() {
    PerfProbe.reset();
    SpbLog.clearRecentLogs();
  });

  Map<String, dynamic> at(Map<String, dynamic> event, String createdAt) => {
    ...event,
    'createdAt': createdAt,
  };

  Future<void> pushUser(
    WidgetTester tester, {
    required String id,
    required String text,
    required String turnId,
    required String createdAt,
    int seq = 1,
  }) => pushEvent(
    tester,
    EventTypes.userMessage,
    at(
      sseEvent(
        EventTypes.userMessage,
        id: id,
        turnId: turnId,
        payload: {'input': text},
        seq: seq,
      ),
      createdAt,
    ),
  );

  Future<void> pushAssistant(
    WidgetTester tester, {
    required String id,
    required String text,
    required String turnId,
    required String createdAt,
    int seq = 1,
  }) => pushEvent(
    tester,
    EventTypes.message,
    at(
      sseEvent(
        EventTypes.message,
        id: id,
        turnId: turnId,
        payload: {'text': text},
        seq: seq,
      ),
      createdAt,
    ),
  );

  Future<void> pushStart(
    WidgetTester tester, {
    required String turnId,
    required String createdAt,
    required int seq,
  }) => pushEvent(
    tester,
    EventTypes.start,
    at(
      sseEvent(EventTypes.start, id: 'start_$turnId', turnId: turnId, seq: seq),
      createdAt,
    ),
  );

  ScrollPosition timelinePosition(WidgetTester tester) => tester
      .widget<CustomScrollView>(find.byType(CustomScrollView).first)
      .controller!
      .position;

  testWidgets('不同日期插入日期分隔，连续同发送者消息间距收紧', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    mockTimeline();
    await startController(tester);
    await pumpPage(tester);

    await pushStart(
      tester,
      turnId: 'turn_a',
      createdAt: '2024-03-04T11:59:00Z',
      seq: 0,
    );
    await pushUser(
      tester,
      id: 'u1',
      text: '第一天第一句',
      turnId: 'turn_a',
      createdAt: '2024-03-04T12:00:00Z',
      seq: 1,
    );
    await pushStart(
      tester,
      turnId: 'turn_b',
      createdAt: '2024-03-04T12:00:30Z',
      seq: 1,
    );
    await pushUser(
      tester,
      id: 'u2',
      text: '第一天第二句',
      turnId: 'turn_b',
      createdAt: '2024-03-04T12:01:00Z',
      seq: 2,
    );
    await pushAssistant(
      tester,
      id: 'a2',
      text: '第一天回复',
      turnId: 'turn_b',
      createdAt: '2024-03-04T12:02:00Z',
      seq: 3,
    );
    await pushStart(
      tester,
      turnId: 'turn_c',
      createdAt: '2024-03-05T11:59:00Z',
      seq: 3,
    );
    await pushUser(
      tester,
      id: 'u3',
      text: '第二天',
      turnId: 'turn_c',
      createdAt: '2024-03-05T12:00:00Z',
      seq: 4,
    );
    await pushAssistant(
      tester,
      id: 'a3',
      text: '第二天回复',
      turnId: 'turn_c',
      createdAt: '2024-03-05T12:01:00Z',
      seq: 5,
    );
    await tester.pumpAndSettle();

    expect(find.text('2024-03-04'), findsOneWidget);
    expect(find.text('2024-03-05'), findsOneWidget);

    final first = find.ancestor(
      of: find.text('第一天第一句'),
      matching: find.byType(UserMessageBubble),
    );
    final second = find.ancestor(
      of: find.text('第一天第二句'),
      matching: find.byType(UserMessageBubble),
    );
    final reply = find.ancestor(
      of: find.text('第一天回复'),
      matching: find.byType(AssistantMessageBubble),
    );
    final sameSenderGap =
        tester.getTopLeft(second).dy - tester.getBottomLeft(first).dy;
    final crossSenderGap =
        tester.getTopLeft(reply).dy - tester.getBottomLeft(second).dy;
    expect(sameSenderGap, closeTo(SpbSpacing.xs, 1));
    expect(crossSenderGap, closeTo(SpbSpacing.md, 1));
  });

  testWidgets('上翻期间新消息显示分界与数量入口，点击回到最新', (tester) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    mockTimeline();
    await startController(tester);
    await pumpPage(tester);

    for (var i = 0; i < 8; i++) {
      await pushStart(
        tester,
        turnId: 'turn_$i',
        createdAt: '2024-03-04T11:0$i:00Z',
        seq: i * 4 + 1,
      );
      await pushUser(
        tester,
        id: 'u$i',
        text: '历史消息 $i',
        turnId: 'turn_$i',
        createdAt: '2024-03-04T12:0$i:00Z',
        seq: i * 4 + 2,
      );
      await pushAssistant(
        tester,
        id: 'a$i',
        text: List.generate(8, (j) => '第 $i 轮回复第 $j 段。').join('\n\n'),
        turnId: 'turn_$i',
        createdAt: '2024-03-04T12:0$i:30Z',
        seq: i * 4 + 3,
      );
    }
    await tester.pumpAndSettle();
    expect(timelinePosition(tester).maxScrollExtent, greaterThan(500));

    timelinePosition(tester).jumpTo(0);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('conversation-new-messages')),
      findsNothing,
    );

    await pushStart(
      tester,
      turnId: 'turn_new',
      createdAt: '2024-03-05T11:59:00Z',
      seq: 99,
    );
    await pushUser(
      tester,
      id: 'u_new',
      text: '上翻后的新消息',
      turnId: 'turn_new',
      createdAt: '2024-03-05T12:00:00Z',
      seq: 100,
    );
    await pushAssistant(
      tester,
      id: 'a_new',
      text: '新回复',
      turnId: 'turn_new',
      createdAt: '2024-03-05T12:00:01Z',
      seq: 101,
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('conversation-new-messages')),
      findsOneWidget,
    );
    expect(find.text('2 条新消息'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('conversation-new-messages')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('conversation-new-messages')),
      findsNothing,
    );
    expect(timelinePosition(tester).extentAfter, lessThan(2));
    expect(
      find.byKey(const ValueKey('conversation-unread-divider')),
      findsOneWidget,
    );
  });

  testWidgets('编辑提示词回填输入框，重新生成复用原话，反馈可切换', (tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final sent = <String>[];
    mockTimeline();
    await startController(tester);
    await pumpPage(tester, onSend: (text) async => sent.add(text));

    await pushUser(
      tester,
      id: 'u1',
      text: '帮我看看这个问题',
      turnId: 'turn_1',
      createdAt: '2024-03-05T12:00:00Z',
      seq: 1,
    );
    await pushAssistant(
      tester,
      id: 'a1',
      text: '先看日志',
      turnId: 'turn_1',
      createdAt: '2024-03-05T12:00:01Z',
      seq: 2,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('编辑提示词'));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '帮我看看这个问题',
    );

    await tester.tap(find.byTooltip('重新生成'));
    await tester.pump();
    expect(sent, ['帮我看看这个问题']);

    await tester.tap(find.byKey(const ValueKey('assistant-feedback-up')));
    await tester.pump();
    expect(find.byIcon(Icons.thumb_up), findsOneWidget);
  });

  testWidgets('中断回复可继续生成', (tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final sent = <String>[];
    mockTimeline();
    await startController(tester);
    await pumpPage(tester, onSend: (text) async => sent.add(text));

    await pushUser(
      tester,
      id: 'u1',
      text: '开始执行',
      turnId: 'turn_1',
      createdAt: '2024-03-05T12:00:00Z',
      seq: 1,
    );
    await pushEvent(
      tester,
      EventTypes.messageInterrupted,
      sseEvent(
        EventTypes.messageInterrupted,
        id: 'a1',
        turnId: 'turn_1',
        payload: {'content': '做到一半', 'reason': 'cancelled'},
        seq: 2,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已中断'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('assistant-continue')));
    await tester.pump();
    expect(sent, ['继续']);
  });

  testWidgets('草稿按会话保存并在切回时回填', (tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final store = ChatDraftStore();
    mockTimeline();
    await startController(tester);
    await pumpPage(tester, historyKey: 'grp_1', draftStore: store);

    await tester.enterText(find.byType(TextField), '还没写完');
    await tester.pump();
    expect(store.textOf('grp_1'), '还没写完');

    await pumpPage(tester, historyKey: 'grp_2', draftStore: store);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );

    await pumpPage(tester, historyKey: 'grp_1', draftStore: store);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '还没写完',
    );
  });

  testWidgets('发送中禁用再次发送', (tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final gate = Completer<void>();
    var calls = 0;
    mockTimeline();
    await startController(tester);
    await pumpPage(
      tester,
      onSend: (_) {
        calls++;
        return gate.future;
      },
    );

    await tester.enterText(find.byType(TextField), '第一条');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();

    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('composer-send')),
    );
    expect(button.onPressed, isNull);
    expect(button.tooltip, '发送中…');
    expect(calls, 1);

    gate.complete();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('composer-send')))
          .tooltip,
      '输入消息后可发送',
    );
  });
}
