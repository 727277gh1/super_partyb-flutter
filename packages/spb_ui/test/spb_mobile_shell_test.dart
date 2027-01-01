import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

const _destinations = [
  SpbSidebarDestination(id: 'chats', label: '对话', icon: Icons.forum_outlined),
  SpbSidebarDestination(
    id: 'settings',
    label: '设置',
    icon: Icons.settings_outlined,
  ),
];

Widget _shell({
  String selectedId = 'chats',
  ValueChanged<String>? onSelected,
  Widget? child,
  bool childCanPop = false,
  EdgeInsets systemGestureInsets = EdgeInsets.zero,
  EdgeInsets padding = EdgeInsets.zero,
}) => MaterialApp(
  theme: SpbTheme.lightFor(TargetPlatform.android),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(systemGestureInsets: systemGestureInsets, padding: padding),
      child: SpbMobileShell(
        selectedId: selectedId,
        childCanPop: () => childCanPop,
        onSelected: onSelected ?? (_) {},
        destinations: _destinations,
        child:
            child ??
            Builder(
              builder: (context) => Scaffold(
                appBar: AppBar(
                  leading: const SpbDrawerButton(),
                  title: const Text('对话'),
                ),
                body: const Center(child: Text('内容')),
              ),
            ),
      ),
    ),
  ),
);

/// 从屏幕左缘向右滑（`WidgetTester.drag` 会带上触摸 slop，足够触发跟手）。
Future<void> _swipeFromEdge(WidgetTester tester, {double dx = 260}) async {
  final gesture = await tester.startGesture(const Offset(4, 300));
  for (var i = 0; i < 8; i++) {
    await gesture.moveBy(Offset(dx / 8, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  group('SpbMobileShell', () {
    testWidgets('初始关闭：抽屉不构建（不泄漏不可见入口）', (tester) async {
      await tester.pumpWidget(_shell());
      expect(find.text('内容'), findsOneWidget);
      expect(find.byType(SpbSidebar), findsNothing);
      expect(find.byKey(const ValueKey('mobile-shell-drawer')), findsNothing);
    });

    testWidgets('汉堡按钮打开抽屉，点目的地回调并自动收起', (tester) async {
      final picked = <String>[];
      await tester.pumpWidget(_shell(onSelected: picked.add));
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey(('sidebar-row', 'settings'))));
      await tester.pumpAndSettle();
      expect(picked, ['settings']);
      expect(
        find.byType(SpbSidebar),
        findsNothing,
        reason: '选完要自己收起（否则用户还要再点一次遮罩）',
      );
    });

    testWidgets('左缘滑动开启抽屉；不是左缘起手不触发', (tester) async {
      await tester.pumpWidget(_shell());
      // 屏幕中部起手右滑：不该开抽屉。
      final middle = await tester.startGesture(const Offset(400, 300));
      await middle.moveBy(const Offset(200, 0));
      await tester.pump();
      await middle.up();
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsNothing);

      await _swipeFromEdge(tester);
      expect(find.byType(SpbSidebar), findsOneWidget);
    });

    testWidgets('Android 手势导航（systemGestureInsets.left > 0）：左缘不开抽屉，改由汉堡按钮', (
      tester,
    ) async {
      // 那条边上的触摸根本到不了 Flutter（系统当成返回），用户滑出来的是
      // 「退出应用」——所以干脆不认这条手势，入口是汉堡按钮。
      await tester.pumpWidget(
        _shell(systemGestureInsets: const EdgeInsets.only(left: 24)),
      );
      await _swipeFromEdge(tester);
      expect(
        find.byType(SpbSidebar),
        findsNothing,
        reason: '系统手势区内的滑动不该被我们当作开抽屉',
      );

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsOneWidget, reason: '汉堡按钮仍然可用');
    });

    testWidgets('壳内路由可返回时左缘留给返回手势（iOS 边缘返回），不开抽屉', (tester) async {
      await tester.pumpWidget(_shell(childCanPop: true));
      await _swipeFromEdge(tester);
      expect(find.byType(SpbSidebar), findsNothing, reason: '一次滑动不该同时开抽屉又退一页');

      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsOneWidget);
    });

    testWidgets('左缘滑动不吞掉 AppBar 返回键的点按', (tester) async {
      var backTaps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.android),
          home: SpbMobileShell(
            selectedId: 'chats',
            onSelected: (_) {},
            destinations: _destinations,
            child: Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => backTaps++,
                ),
                title: const Text('对话'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(backTaps, 1, reason: '左缘手势层不能挡住按钮（Listener 不拦命中）');
      expect(find.byType(SpbSidebar), findsNothing);
    });

    testWidgets('点遮罩收起', (tester) async {
      await tester.pumpWidget(_shell());
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsOneWidget);

      await tester.tapAt(const Offset(780, 300));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsNothing);
    });

    testWidgets('打开态从抽屉面板向左拖跟手关闭', (tester) async {
      await tester.pumpWidget(_shell());
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(const Offset(200, 300));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-30, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsNothing);
    });

    testWidgets('打开态系统返回先关抽屉（PopScope），不弹路由', (tester) async {
      await tester.pumpWidget(_shell());
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SpbSidebar), findsNothing);
      expect(find.text('内容'), findsOneWidget, reason: '只关抽屉，页面还在');
    });

    testWidgets('没有壳祖先时 SpbDrawerButton 不渲染（不占位、不显示死按钮）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.android),
          home: const Scaffold(
            appBar: PreferredSize(
              preferredSize: Size.fromHeight(56),
              child: Row(children: [SpbDrawerButton()]),
            ),
            body: SizedBox.shrink(),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('mobile-drawer-button')), findsNothing);
      expect(find.byType(IconButton), findsNothing);
    });

    test('SpbShellStackObserver：栈深 > 1 才算能返回', () {
      final observer = SpbShellStackObserver();
      final route = MaterialPageRoute<void>(builder: (_) => const SizedBox());
      expect(observer.canPop, isFalse, reason: '还没 push 任何路由');
      observer.didPush(route, null);
      expect(observer.canPop, isFalse, reason: '栈里只有一页，不能返回');
      observer.didPush(route, route);
      expect(observer.canPop, isTrue);
      observer.didPop(route, route);
      expect(observer.canPop, isFalse);
      // 替换（go 到同级路由）不改变栈深。
      observer.didReplace(newRoute: route, oldRoute: route);
      expect(observer.canPop, isFalse);
      // 移除后不能变负。
      observer.didRemove(route, null);
      observer.didPush(route, null);
      expect(observer.canPop, isFalse);
    });

    testWidgets('选中项高亮跟着 selectedId 走', (tester) async {
      await tester.pumpWidget(_shell(selectedId: 'settings'));
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      final scheme = SpbTheme.lightFor(TargetPlatform.android).colorScheme;
      SpbPressable row(String id) => tester.widget<SpbPressable>(
        find.byKey(ValueKey(('sidebar-row', id))),
      );
      expect(row('settings').backgroundColor, scheme.secondaryContainer);
      expect(row('chats').backgroundColor, Colors.transparent);
    });

    testWidgets('抽屉行高就是 48 触控区（内边距不再叠加在最小高度上）', (tester) async {
      await tester.pumpWidget(_shell());
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      final firstRow = find.byKey(const ValueKey(('sidebar-row', 'chats')));
      expect(
        tester.getSize(firstRow).height,
        48,
        reason: '行高曾因 ConstrainedBox 套在 padding 内变成 64，菜单间距过大',
      );
    });

    testWidgets('抽屉内容避开系统状态栏（面板底色仍铺到顶）', (tester) async {
      await tester.pumpWidget(_shell(padding: const EdgeInsets.only(top: 32)));
      await tester.tap(find.byKey(const ValueKey('mobile-drawer-button')));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('mobile-shell-drawer'));
      expect(tester.getTopLeft(panel).dy, 0, reason: '面板底色要铺到屏幕顶（状态栏下面）');
      final firstRow = find.byKey(const ValueKey(('sidebar-row', 'chats')));
      expect(
        tester.getTopLeft(firstRow).dy,
        greaterThanOrEqualTo(32),
        reason: '第一项不能压在状态栏下面',
      );
    });

    testWidgets('分组标题与分隔线：分组后不再是一坨', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.android),
          home: Scaffold(
            body: SpbSidebar(
              selectedId: 'chats',
              onSelected: (_) {},
              destinations: const [
                SpbSidebarDestination(
                  id: 'chats',
                  label: '对话',
                  icon: Icons.forum_outlined,
                  group: '会话',
                ),
                SpbSidebarDestination(
                  id: 'search',
                  label: '搜索',
                  icon: Icons.search_outlined,
                  group: '会话',
                ),
                SpbSidebarDestination(
                  id: 'settings',
                  label: '设置',
                  icon: Icons.settings_outlined,
                  group: '其他',
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('会话'), findsOneWidget);
      expect(find.text('其他'), findsOneWidget);
      expect(find.byType(Divider), findsOneWidget, reason: '两组之间要有一条分隔线');
    });
  });
}
