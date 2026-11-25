import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

class _Store implements ConfirmationReceiptStore {
  Map<String, ConfirmationReceipt> rows = {};
  @override
  Future<T> exclusive<T>(Future<T> Function() action) => action();
  @override
  Future<Map<String, ConfirmationReceipt>> loadReceipts() async => rows;
  @override
  Future<void> saveReceipts(Map<String, ConfirmationReceipt> receipts) async {
    rows = receipts;
  }
}

/// `NoticeBanner` 的关闭按钮（#129）。
///
/// ## 这条防的是什么
///
/// 全仓 67 个 `IconButton` 里只有这一个没有 `tooltip`——图标按钮没有可读
/// 文本，读屏会把 `Icons.close` 念成「按钮」。这类缺口**任何测试都不会红**：
/// 图标照常渲染、点击照常生效，只有用读屏的人点不明白。
void main() {
  testWidgets('关闭按钮有可读名称，点击后通知消失', (tester) async {
    // 读屏名称要读**语义树**：不开语义，`find.bySemanticsLabel` 恒为空。
    final semantics = tester.ensureSemantics();

    final dio = Dio();
    final adapter = DioAdapter(dio: dio);
    adapter.onGet(
      '/me/notices',
      (server) => server.reply(200, {
        'notices': [
          {
            'id': 'n1',
            'kind': 'sandbox_suppressed',
            'severity': 'warning',
            'title': '执行被沙箱拦下',
            'body': '本轮命令被策略拒绝',
            'created_at': '2026-11-20T10:00:00Z',
          },
        ],
        'unread': 1,
      }),
      queryParameters: {'limit': 200},
    );
    final center = NoticeCenter(
      api: NoticesApi(dio),
      inbox: ConfirmationNotificationInbox(
        store: _Store(),
        show: (_) async => true,
        cancel: (_) async {},
        canNotify: () async => true,
      ),
      sessionVersion: () async => 1,
      isFocused: () => true,
    );
    addTearDown(center.dispose);
    addTearDown(dio.close);

    // ⚠️ 先挂载再刷新：`NoticeCenter.changes` 是 broadcast 流，
    // 刷新若发生在订阅之前，这次通知就丢了（横幅永远不出现）。
    await tester.pumpWidget(
      MaterialApp(
        home: NoticeBanner(
          center: center,
          focused: true,
          onOpen: (_) {},
          child: const Scaffold(body: SizedBox.expand()),
        ),
      ),
    );
    await tester.runAsync(center.refresh);
    await tester.pump();
    await tester.pump();

    expect(find.text('执行被沙箱拦下'), findsOneWidget);

    final close = find.byTooltip('关闭通知');
    expect(close, findsOneWidget, reason: '缺 tooltip 的图标按钮在读屏里只是一句「按钮」');
    // tooltip 同时充当无障碍名称：读屏念的就是这一句。
    // 直接读语义节点（`Tooltip` 把文案放在 `tooltip` 字段上）：这是读屏真正
    // 拿到的内容，比找 `Tooltip` widget 更贴近用户可感知的东西。
    final node = tester.getSemantics(close);
    expect(
      node.label == '关闭通知' || node.tooltip == '关闭通知',
      isTrue,
      reason:
          '语义节点必须有可读名称（label=${node.label} / '
          'tooltip=${node.tooltip}），否则读屏只念「按钮」',
    );

    await tester.tap(close);
    await tester.pumpAndSettle();

    expect(find.text('执行被沙箱拦下'), findsNothing);

    // 必须在用例结束前释放：SemanticsHandle 泄漏会在 `_endOfTestVerifications`
    // 里报「A SemanticsHandle was active at the end of the test」。
    semantics.dispose();
  });
}
