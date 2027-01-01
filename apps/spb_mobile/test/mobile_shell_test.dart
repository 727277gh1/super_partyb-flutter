import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_mobile/router.dart';
import 'package:spb_mobile/shell/mobile_navigation.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_ui/spb_ui.dart';

import 'support/mobile_harness.dart';

/// 从屏幕左缘向右滑（与 `spb_ui` 的壳测试同一手法）。
Future<void> _swipeFromEdge(WidgetTester tester) async {
  final gesture = await tester.startGesture(const Offset(4, 300));
  for (var i = 0; i < 8; i++) {
    await gesture.moveBy(const Offset(32, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  group('mobileNavSelectionFor', () {
    test('根路径与子页面高亮到所属目的地', () {
      String at(String location) => mobileNavSelectionFor(Uri.parse(location));
      expect(at('/'), mobileNavChats);
      expect(at('/?view=work'), mobileNavWorkOverview);
      expect(at('/chat/grp_1'), mobileNavChats);
      // 搜索是对话列表 AppBar 的常驻动作，不在抽屉里；高亮回落对话。
      expect(at('/search?q=x'), mobileNavChats);
      expect(at('/confirmations?id=c1'), mobileNavConfirmations);
      expect(at('/my-turns'), mobileNavMyTurns);
      expect(at('/habits'), mobileNavHabits);
      expect(at('/memories'), mobileNavMemories);
      expect(at('/twin'), mobileNavTwin);
      expect(at('/miniapp/works'), mobileNavWorks);
      expect(at('/miniapp/works/grp_1'), mobileNavWorks);
      expect(at('/settings?tab=sync'), mobileNavSettings);
      expect(at('/hands-free'), mobileNavAssistant);
      expect(
        mobileNavDestinations.map((d) => d.id),
        isNot(contains('search')),
        reason: '搜索入口只在 AppBar，抽屉里不再重复',
      );
    });

    test('每个目的地都有唯一的 id 与可解析的路由', () {
      final ids = mobileNavDestinations.map((d) => d.id).toSet();
      expect(ids.length, mobileNavDestinations.length);
      for (final destination in mobileNavDestinations) {
        expect(destination.route.startsWith('/'), isTrue);
        expect(mobileNavDestinationById(destination.id), destination);
      }
      expect(mobileNavDestinationById('nope'), isNull);
      // 抽屉复用桌面侧栏组件：两边目的地一一对应。
      expect(
        mobileNavSidebarDestinations.map((d) => d.id).toList(),
        mobileNavDestinations.map((d) => d.id).toList(),
      );
    });
  });

  group('移动壳（左缘抽屉）', () {
    testWidgets('列表页有汉堡按钮，抽屉默认关闭且不构建', (tester) async {
      await pumpApp(tester);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile-drawer-button')),
        findsOneWidget,
      );
      expect(find.byType(SpbSidebar), findsNothing);
    });

    testWidgets('抽屉里点「习惯」导航到 /habits 并自动收起', (tester) async {
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/api/habits',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'limit': 50, 'offset': 0},
          );
          adapter.onGet(
            '/api/habits/runs',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'limit': 50},
          );
        },
      );
      await tester.pumpAndSettle();

      await tapDrawerDestination(tester, mobileNavHabits);

      expect(h.router.state.matchedLocation, SpbRoutes.habits);
      expect(find.byType(SpbSidebar), findsNothing, reason: '选完目的地抽屉要自己收起');
    });

    testWidgets('抽屉进设置：有返回键，点返回回到列表', (tester) async {
      final h = await pumpApp(tester);
      await tester.pumpAndSettle();

      await tapDrawerDestination(tester, mobileNavSettings);
      expect(h.router.state.matchedLocation, SpbRoutes.settings);
      expect(
        find.byType(BackButton),
        findsOneWidget,
        reason: '设置页是整屏 push 进来的，必须有返回键（go 会让它变成无路可退的死页面）',
      );

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(h.router.state.matchedLocation, SpbRoutes.conversations);
      expect(
        find.byKey(const ValueKey('mobile-drawer-button')),
        findsOneWidget,
        reason: '返回列表后应重新看到汉堡按钮',
      );
    });

    testWidgets('抽屉进工作台（壳外整屏页）：有返回键，点返回回到列表', (tester) async {
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/chat/miniapp/works',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'status': 'active', 'limit': 20},
          );
        },
      );
      await tester.pumpAndSettle();

      await tapDrawerDestination(tester, mobileNavWorks);
      expect(h.router.state.matchedLocation, SpbRoutes.works);
      expect(
        find.byType(BackButton),
        findsOneWidget,
        reason: '工作台在壳外、没有汉堡按钮，必须有返回键',
      );

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(h.router.state.matchedLocation, SpbRoutes.conversations);
    });

    testWidgets('工作概览页（同一路由的 query 视图）也能开抽屉，且高亮工作概览', (tester) async {
      await pumpApp(tester, initialLocation: SpbRoutes.workOverview);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();

      final scheme = Theme.of(tester.element(find.byType(SpbSidebar)))
          .colorScheme;
      SpbPressable row(String id) => tester.widget<SpbPressable>(
        find.byKey(ValueKey(('sidebar-row', id))),
      );
      expect(
        row(mobileNavWorkOverview).backgroundColor,
        scheme.secondaryContainer,
      );
      expect(row(mobileNavChats).backgroundColor, Colors.transparent);
    });

    testWidgets('根页左缘滑动开抽屉；进推入页后左缘留给返回手势（不再开抽屉）', (tester) async {
      // 报告的缺陷：推入页上从左边滑，抽屉和「退一页」同时发生（看着像退出）。
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/api/habits',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'limit': 50, 'offset': 0},
          );
          adapter.onGet(
            '/api/habits/runs',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'limit': 50},
          );
        },
      );
      await tester.pumpAndSettle();

      await _swipeFromEdge(tester);
      expect(
        find.byType(SpbSidebar),
        findsOneWidget,
        reason: '根页（对话列表）的左缘没人要，应该能滑出抽屉',
      );
      await tester.tapAt(const Offset(780, 300));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsNothing);

      // 进「习惯」页：它是 `/` 的子路由 → 壳内栈深 2，能返回。
      await tapDrawerDestination(tester, mobileNavHabits);
      expect(h.router.state.matchedLocation, SpbRoutes.habits);

      await _swipeFromEdge(tester);
      expect(
        find.byType(SpbSidebar),
        findsNothing,
        reason: '推入页的左缘是平台返回手势，不能再拿来开抽屉',
      );
    });

    testWidgets('个人助手在壳内：顶栏有抽屉按钮，能开抽屉', (tester) async {
      await pumpApp(tester, initialLocation: SpbRoutes.handsFree);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile-drawer-button')),
        findsOneWidget,
        reason: '助手页在壳内，必须有汉堡（Android 手势导航下左缘属于系统返回）',
      );
      expect(find.byType(SpbSidebar), findsNothing);

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsOneWidget);
    });

    testWidgets('无归属输入窗不在壳内：没有抽屉按钮', (tester) async {
      await pumpApp(tester, initialLocation: SpbRoutes.overlay);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('mobile-drawer-button')), findsNothing);
      expect(find.byType(SpbSidebar), findsNothing);
    });

    testWidgets('抽屉里的目的地按分组标题分开', (tester) async {
      await pumpApp(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.text('会话'), findsOneWidget);
      expect(find.text('工作'), findsOneWidget);
      expect(find.byType(Divider), findsWidgets, reason: '分组之间有分隔线');
      final scrollable = find
          .descendant(
            of: find.byKey(const ValueKey('mobile-shell-drawer')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('助手'),
        100,
        scrollable: scrollable,
      );
      expect(find.text('助手'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('其他'),
        100,
        scrollable: scrollable,
      );
      expect(find.text('其他'), findsOneWidget);
    });

    testWidgets('待确认项在抽屉里显示计数角标', (tester) async {
      await pumpApp(
        tester,
        mockPendingConfirmations: false,
        beforePump: (adapter) {
          adapter.onGet(
            '/chat/confirmations',
            (server) => server.reply(200, {
              'items': [
                {'id': 'c1', 'group_id': 'g1', 'status': 'pending'},
              ],
            }),
            queryParameters: {'status': 'pending', 'limit': 50},
          );
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();

      final row = find.byKey(
        const ValueKey(('sidebar-row', mobileNavConfirmations)),
      );
      expect(
        find.descendant(of: row, matching: find.byType(SpbCountBadge)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('1')),
        findsOneWidget,
      );
    });

    testWidgets('抽屉底部「扫一扫」只在相机可用时渲染（桌面/无相机不显示）', (tester) async {
      await pumpApp(tester, qrScanner: const NoopQrScanner());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsOneWidget);
      expect(find.byKey(const ValueKey('mobile-drawer-scan-qr')), findsNothing);
      expect(find.text('扫一扫'), findsNothing);
    });

    testWidgets('抽屉底部扫一扫：点击先收起抽屉再开相机，取消后留在原页', (tester) async {
      final scanner = _FakeQrScanner(null);
      final h = await pumpApp(tester, qrScanner: scanner);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.text('扫一扫'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-scan-qr')));
      await tester.pumpAndSettle();

      expect(scanner.calls, 1);
      expect(
        find.byType(SpbSidebar),
        findsNothing,
        reason: '点扫一扫要先收起抽屉，不能等相机返回后抽屉还开着',
      );
      expect(h.router.state.matchedLocation, SpbRoutes.conversations);
    });

    testWidgets('抽屉底部扫一扫：扫到登录码进确认页（push），返回回到原页', (tester) async {
      final scanner = _FakeQrScanner('https://dever.atjog.com/idp/qr/abc123');
      final h = await pumpApp(
        tester,
        qrScanner: scanner,
        qrLoginClient: _FakeQrLoginClient(),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-scan-qr')));
      await tester.pumpAndSettle();

      expect(h.router.state.uri.path, SpbRoutes.qrLogin);
      expect(h.router.state.uri.queryParameters['scene'], 'abc123');
      expect(find.text('是否在这台设备上登录？'), findsOneWidget);
      expect(find.byType(SpbSidebar), findsNothing);

      h.router.pop();
      await tester.pumpAndSettle();
      expect(
        h.router.state.matchedLocation,
        SpbRoutes.conversations,
        reason: '确认页是 push 上来的，返回应回到进入前的页面',
      );
    });

    testWidgets('抽屉底部扫一扫：扫到非登录码给出可见提示，不导航', (tester) async {
      final scanner = _FakeQrScanner('https://example.com/x');
      final h = await pumpApp(tester, qrScanner: scanner);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-scan-qr')));
      await tester.pumpAndSettle();

      expect(find.text('这不是 PartyB 的登录码（扫到的是别的二维码）'), findsOneWidget);
      expect(h.router.state.matchedLocation, SpbRoutes.conversations);
    });
  });
}

class _FakeQrScanner implements QrScanner {
  _FakeQrScanner(this.text);

  final String? text;
  int calls = 0;

  @override
  bool get isSupported => true;

  @override
  String? get problem => null;

  @override
  Future<String?> scan(BuildContext context) async {
    calls++;
    return text;
  }
}

class _FakeQrLoginClient extends QrLoginClient {
  _FakeQrLoginClient() : super(issuer: Uri.parse('https://idp.test/idp'));

  @override
  Future<QrLoginPreview> preview(String scene) async => const QrLoginPreview(
    status: QrLoginStatus.pending,
    device: '1.2.3.4 · Chrome · Linux',
    accountName: 'Test',
  );
}
