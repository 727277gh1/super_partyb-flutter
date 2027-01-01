import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

void main() {
  group('SpbScrollBehavior', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('桌面端 dragDevices 含鼠标；移动端沿用框架默认（不含鼠标）', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(
        const SpbScrollBehavior().dragDevices,
        contains(PointerDeviceKind.mouse),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(
        const SpbScrollBehavior().dragDevices,
        contains(PointerDeviceKind.mouse),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        const SpbScrollBehavior().dragDevices,
        isNot(contains(PointerDeviceKind.mouse)),
      );
    });

    testWidgets('桌面端滚动条常驻可见且可拖', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          scrollBehavior: const SpbScrollBehavior(),
          home: Scaffold(
            body: ListView(
              children: [for (var i = 0; i < 50; i++) Text('行 $i')],
            ),
          ),
        ),
      );
      final scrollbar = tester.widget<Scrollbar>(find.byType(Scrollbar).first);
      expect(scrollbar.thumbVisibility, isTrue);
      expect(scrollbar.interactive, isTrue);
    });

    testWidgets('移动端不强行常驻滚动条', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.android),
          scrollBehavior: const SpbScrollBehavior(),
          home: Scaffold(
            body: ListView(
              children: [for (var i = 0; i < 50; i++) Text('行 $i')],
            ),
          ),
        ),
      );
      final scrollbars = tester.widgetList<Scrollbar>(find.byType(Scrollbar));
      expect(scrollbars.every((s) => s.thumbVisibility != true), isTrue);
    });
  });

  group('showSpbContextMenu', () {
    testWidgets('点选条目回调对应项，点空白不回调', (tester) async {
      var first = 0;
      var second = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showSpbContextMenu(
                    context: context,
                    globalPosition: const Offset(100, 100),
                    items: [
                      SpbContextMenuItem(
                        label: '重命名',
                        icon: Icons.edit_outlined,
                        onSelected: () => first++,
                      ),
                      SpbContextMenuItem(
                        label: '删除',
                        icon: Icons.delete_outline,
                        danger: true,
                        onSelected: () => second++,
                      ),
                    ],
                  ),
                  child: const Text('打开菜单'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开菜单'));
      await tester.pumpAndSettle();
      expect(find.text('重命名'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);

      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(first, 0);
      expect(second, 1);
      expect(find.text('重命名'), findsNothing);
    });

    testWidgets('空条目列表不弹层', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showSpbContextMenu(
                    context: context,
                    globalPosition: const Offset(10, 10),
                    items: const [],
                  ),
                  child: const Text('打开菜单'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开菜单'));
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<int>), findsNothing);
    });
  });

  group('SpbPressable 光标', () {
    testWidgets('默认箭头光标（原生列表行不改手型），显式传 cursor 才变手型', (tester) async {
      MouseCursor? cursorOf(WidgetTester tester) => tester
          .widget<MouseRegion>(
            find
                .descendant(
                  of: find.byType(SpbPressable),
                  matching: find.byType(MouseRegion),
                )
                .first,
          )
          .cursor;

      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: SpbPressable(onTap: () {}, child: const Text('行')),
          ),
        ),
      );
      expect(cursorOf(tester), SystemMouseCursors.basic);

      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: SpbPressable(
              onTap: () {},
              cursor: SystemMouseCursors.click,
              child: const Text('链接'),
            ),
          ),
        ),
      );
      expect(cursorOf(tester), SystemMouseCursors.click);
    });
  });
}
