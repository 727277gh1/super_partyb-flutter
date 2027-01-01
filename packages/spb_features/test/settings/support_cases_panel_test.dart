import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_features/src/settings/support_cases_panel.dart';

void main() {
  testWidgets('翻页前显示待确认答复，切换工单独立保存草稿', (tester) async {
    final dio = Dio();
    final adapter = DioAdapter(dio: dio);
    final cases = [
      for (final id in ['A', 'B'])
        {'case_ref': id, 'subject': '工单$id', 'status': 'waiting_user'},
    ];
    adapter.onGet('/me/support/cases', (s) => s.reply(200, {'items': cases}));
    for (final item in cases) {
      final id = item['case_ref'];
      adapter.onGet(
        '/me/support/cases/$id',
        (s) => s.reply(200, {
          ...item,
          'assistant': {
            'state': 'answered',
            'answer': '最新答复$id',
            'answer_revision': 'message:52',
          },
        }),
      );
      adapter.onGet(
        '/me/support/cases/$id/messages?after_id=0',
        (s) => s.reply(200, {
          'messages': [
            {'id': 1, 'body': '较早的消息'},
          ],
          'next_after_id': 1,
        }),
      );
    }
    var confirmed = false;
    adapter.onPost('/me/support/cases/A/resolution', (s) {
      confirmed = true;
      s.reply(200, {'case_ref': 'A', 'status': 'closed'});
    }, data: {'verdict': 'resolved', 'answer_revision': 'message:52'});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SupportCasesPanel(api: SupportApi(dio), initialCaseRef: 'A'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('最新答复A'), findsOneWidget);
    expect(find.text('加载更多消息'), findsOneWidget);
    final field = find.byType(TextField);
    Future<void> select(String id) async {
      final tile = find.text('工单$id');
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    await tester.enterText(field, '只发给 A');
    await select('B');
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.enterText(field, '只发给 B');
    await select('A');
    expect(tester.widget<TextField>(field).controller!.text, '只发给 A');
    final button = find.widgetWithText(TextButton, '已解决');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
  });

  testWidgets('首屏三个请求并发发出：列表/详情/消息互不依赖，不串行等 RTT', (tester) async {
    final api = _BlockingSupportApi();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SupportCasesPanel(api: api, initialCaseRef: 'A'),
        ),
      ),
    );
    await tester.pump();

    expect(
      api.started,
      containsAll(['list', 'get', 'messages']),
      reason: '三个请求必须同时发出（串行实现只会发出 list）',
    );

    api.listC.complete([
      SupportCase.fromJson({
        'case_ref': 'A',
        'subject': '工单A',
        'description': '',
        'status': 'waiting_user',
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-01T00:00:00Z',
      }),
    ]);
    api.getC.complete(
      SupportCase.fromJson({
        'case_ref': 'A',
        'subject': '工单A',
        'description': '',
        'status': 'waiting_user',
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-01T00:00:00Z',
      }),
    );
    api.messagesC.complete(
      const SupportCaseMessages(messages: [], nextAfterId: 0),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('工单A'), findsOneWidget);
  });
}

/// 用 Completer 卡住每个请求：只有三个都已发出才说明实现是并发的。
class _BlockingSupportApi extends SupportApi {
  _BlockingSupportApi() : super(Dio());

  final started = <String>[];
  final listC = Completer<List<SupportCase>>();
  final getC = Completer<SupportCase>();
  final messagesC = Completer<SupportCaseMessages>();

  @override
  Future<List<SupportCase>> list() {
    started.add('list');
    return listC.future;
  }

  @override
  Future<SupportCase> get(String caseRef) {
    started.add('get');
    return getC.future;
  }

  @override
  Future<SupportCaseMessages> messages(String caseRef, {int afterId = 0}) {
    started.add('messages');
    return messagesC.future;
  }
}
