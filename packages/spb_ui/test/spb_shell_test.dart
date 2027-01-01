import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

Widget _shell({
  required double width,
  String selectedId = 'chats',
  ValueChanged<String>? onSelected,
  bool showSidebar = true,
  Widget? child,
  Color? chromeSurface,
}) => MaterialApp(
  theme: SpbTheme.lightFor(TargetPlatform.linux, chromeSurface: chromeSurface),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: width,
        height: 600,
        child: SpbAppShell(
          selectedId: selectedId,
          onSelected: onSelected ?? (_) {},
          showSidebar: showSidebar,
          destinations: const [
            SpbSidebarDestination(
              id: 'chats',
              label: '对话',
              icon: Icons.forum_outlined,
            ),
            SpbSidebarDestination(
              id: 'settings',
              label: '设置',
              icon: Icons.settings_outlined,
            ),
          ],
          child: child ?? const Text('内容'),
        ),
      ),
    ),
  ),
);

/// 把测试视图放大到能容纳 1000dp 的壳（默认 800×600 会把 SizedBox 夹到 800）。
void _useLargeView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  group('SpbAppShell', () {
    testWidgets('宽窗显示完整侧栏（含文案），选中项高亮', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(_shell(width: 1000, selectedId: 'settings'));
      expect(find.byType(SpbSidebar), findsOneWidget);
      expect(find.text('对话'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);

      final sidebar = tester.widget<SpbSidebar>(find.byType(SpbSidebar));
      expect(sidebar.collapsed, isFalse);

      // 选中行用 secondaryContainer 底，未选中行透明。
      final scheme = SpbTheme.lightFor(TargetPlatform.linux).colorScheme;
      SpbPressable row(String id) => tester.widget<SpbPressable>(
        find.byKey(ValueKey(('sidebar-row', id))),
      );
      expect(row('settings').backgroundColor, scheme.secondaryContainer);
      expect(row('chats').backgroundColor, Colors.transparent);
    });

    testWidgets('窄窗折叠成图标窄轨（不显示文案，保留 tooltip）', (tester) async {
      await tester.pumpWidget(_shell(width: 800));
      final sidebar = tester.widget<SpbSidebar>(find.byType(SpbSidebar));
      expect(sidebar.collapsed, isTrue);
      expect(find.text('对话'), findsNothing);
      expect(find.byTooltip('对话'), findsOneWidget);
      expect(
        tester.getSize(find.byType(SpbSidebar)).width,
        SpbSidebar.collapsedWidth,
      );
    });

    testWidgets('点侧栏项回调对应 id', (tester) async {
      _useLargeView(tester);
      final taps = <String>[];
      await tester.pumpWidget(_shell(width: 1000, onSelected: taps.add));
      await tester.tap(find.byKey(const ValueKey(('sidebar-row', 'settings'))));
      expect(taps, ['settings']);
    });

    testWidgets('沉浸式页面（showSidebar: false）只渲染内容', (tester) async {
      await tester.pumpWidget(
        _shell(width: 1000, showSidebar: false, child: const Text('登录')),
      );
      expect(find.byType(SpbSidebar), findsNothing);
      expect(find.text('登录'), findsOneWidget);
    });

    testWidgets('侧栏底：读不到系统外壳色时用品牌 surfaceContainerLow', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(_shell(width: 1000));
      final scheme = SpbTheme.lightFor(TargetPlatform.linux).colorScheme;
      // 侧栏自己的 Material 是最外层那个（行内 SpbPressable 也有 Material）。
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(SpbSidebar),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, scheme.surfaceContainerLow);
    });

    testWidgets('侧栏底：有系统外壳色时用它，选中行改强调色染色', (tester) async {
      _useLargeView(tester);
      const chrome = Color(0xFFECECEC);
      await tester.pumpWidget(
        _shell(width: 1000, selectedId: 'settings', chromeSurface: chrome),
      );
      final theme = SpbTheme.lightFor(
        TargetPlatform.linux,
        chromeSurface: chrome,
      );
      final scheme = theme.colorScheme;

      // 侧栏自己的 Material 是最外层那个（行内 SpbPressable 也有 Material）。
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(SpbSidebar),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, chrome, reason: '侧栏是外壳：跟系统窗口底色');

      SpbPressable row(String id) => tester.widget<SpbPressable>(
        find.byKey(ValueKey(('sidebar-row', id))),
      );
      // 品牌 secondaryContainer 叠在 #ECECEC 上几乎看不见，故改成强调色染。
      expect(row('settings').backgroundColor, isNot(scheme.secondaryContainer));
      expect(
        row('settings').backgroundColor,
        Color.alphaBlend(scheme.primary.withValues(alpha: 0.16), chrome),
      );
      // 内容表面不动：卡片底仍是品牌 surfaceContainerLow（chrome 只喂外壳）。
      expect(scheme.surfaceContainerLow, isNot(chrome));
    });

    testWidgets('内容区的 MediaQuery 宽度扣掉侧栏与分隔线', (tester) async {
      _useLargeView(tester);
      double? contentWidth;
      await tester.pumpWidget(
        _shell(
          width: 1000,
          child: Builder(
            builder: (context) {
              contentWidth = MediaQuery.sizeOf(context).width;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      // 1000 - 224(侧栏) - 1(分隔线)
      expect(contentWidth, 775);
    });
  });

  group('SpbRefreshIndicator', () {
    testWidgets('桌面主题不包 RefreshIndicator（原样返回 child）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: SpbRefreshIndicator(
              onRefresh: () async {},
              child: ListView(children: const [Text('行')]),
            ),
          ),
        ),
      );
      expect(find.byType(RefreshIndicator), findsNothing);
      expect(find.text('行'), findsOneWidget);
    });

    testWidgets('移动端主题保留 RefreshIndicator', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.android),
          home: Scaffold(
            body: SpbRefreshIndicator(
              onRefresh: () async {},
              child: ListView(children: const [Text('行')]),
            ),
          ),
        ),
      );
      expect(find.byType(RefreshIndicator), findsOneWidget);
    });
  });
}
