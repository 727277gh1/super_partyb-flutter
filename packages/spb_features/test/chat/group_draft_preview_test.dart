import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  testWidgets('列表卡片展示草稿并随存储更新', (tester) async {
    final dio = createDio(baseUrl: 'https://api.test/pba');
    final adapter = DioAdapter(dio: dio);
    adapter.onGet(
      '/chat/groups',
      (server) => server.reply(200, {
        'items': [
          {
            'id': 'g1',
            'user_id': 'usr_1',
            'title': '有草稿的对话',
            'status': 'active',
            'created_at': '2024-03-05T08:00:00Z',
            'updated_at': '2024-03-05T08:09:10Z',
          },
        ],
      }),
      queryParameters: {'limit': 30, 'offset': 0},
    );

    final store = ChatDraftStore();
    await tester.pumpWidget(
      MaterialApp(
        home: GroupListPage(api: ChatApi(dio), draftStore: store),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('草稿：还没发完'), findsNothing);

    store.setText('g1', '还没发完');
    await tester.pump();
    expect(find.text('草稿：还没发完'), findsOneWidget);

    store.setText('g1', '');
    await tester.pump();
    expect(find.text('草稿：还没发完'), findsNothing);
  });
}
