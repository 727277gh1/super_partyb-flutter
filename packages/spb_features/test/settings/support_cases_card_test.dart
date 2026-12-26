import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_features/src/settings/support_cases_card.dart';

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
            child: SupportCasesCard(api: SupportApi(dio), initialCaseRef: 'A'),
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
}
