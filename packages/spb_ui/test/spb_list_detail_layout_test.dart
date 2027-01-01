import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

Widget _host({
  required double width,
  bool hasSelection = true,
  Widget? placeholder,
  double listWidth = 240,
  ValueChanged<double>? onListWidthChanged,
  VoidCallback? onListWidthChangeEnd,
}) => MaterialApp(
  theme: SpbTheme.lightFor(TargetPlatform.linux),
  home: Scaffold(
    body: SizedBox(
      width: width,
      height: 600,
      child: SpbListDetailLayout(
        hasSelection: hasSelection,
        placeholder: placeholder,
        listWidth: listWidth,
        listMinWidth: 180,
        listMaxWidth: 320,
        onListWidthChanged: onListWidthChanged,
        onListWidthChangeEnd: onListWidthChangeEnd,
        list: const Text('列表'),
        detail: const Text('详情'),
      ),
    ),
  ),
);

/// 默认测试视图是 800×600，会把 SizedBox 夹到 800。
void _useLargeView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  group('SpbListDetailLayout', () {
    testWidgets('宽屏并排：列表定宽、详情占满剩余', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(_host(width: 900));
      expect(find.text('列表'), findsOneWidget);
      expect(find.text('详情'), findsOneWidget);
      expect(tester.getSize(find.text('列表')).width, greaterThan(0));
      final listBox = tester.getRect(find.byType(SpbListDetailLayout));
      expect(listBox.width, 900);
      // 列表 240 + 1px 分隔线，详情拿到剩下的 659。
      expect(
        tester
            .getSize(
              find
                  .ancestor(
                    of: find.text('列表'),
                    matching: find.byType(SizedBox),
                  )
                  .first,
            )
            .width,
        240,
      );
      expect(
        tester
            .getSize(
              find
                  .ancestor(
                    of: find.text('详情'),
                    matching: find.byType(Expanded),
                  )
                  .first,
            )
            .width,
        659,
      );
    });

    testWidgets('窄屏未选中：只显示列表，详情不构建', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(_host(width: 600, hasSelection: false));
      expect(find.text('列表'), findsOneWidget);
      expect(find.text('详情'), findsNothing);
    });

    testWidgets('窄屏已选中：只显示详情，列表不构建（不为它取数）', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(_host(width: 600));
      expect(find.text('详情'), findsOneWidget);
      expect(find.text('列表'), findsNothing);
    });

    testWidgets('宽屏未选中：右侧显示占位，不构建详情', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(
        _host(width: 900, hasSelection: false, placeholder: const Text('未选择')),
      );
      expect(find.text('列表'), findsOneWidget);
      expect(find.text('未选择'), findsOneWidget);
      expect(find.text('详情'), findsNothing);
    });

    testWidgets('跨断点来回拖动：选中态保留（详情始终在，宽屏补出列表）', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(_host(width: 600));
      expect(find.text('详情'), findsOneWidget);
      expect(find.text('列表'), findsNothing);

      await tester.pumpWidget(_host(width: 900));
      expect(find.text('详情'), findsOneWidget, reason: '变宽后详情不能被列表顶掉');
      expect(find.text('列表'), findsOneWidget);

      await tester.pumpWidget(_host(width: 600));
      expect(find.text('详情'), findsOneWidget, reason: '再变窄仍是选中项，不能退回列表');
      expect(find.text('列表'), findsNothing);
    });

    testWidgets('默认断点是 800（内容宽）', (tester) async {
      _useLargeView(tester);
      expect(SpbListDetailLayout.defaultBreakpoint, 800);
      await tester.pumpWidget(_host(width: 799));
      expect(find.text('列表'), findsNothing, reason: '799 < 800 → 单栏');
      await tester.pumpWidget(_host(width: 800));
      expect(find.text('列表'), findsOneWidget, reason: '800 起并排');
    });

    testWidgets('不给 onListWidthChanged：分隔线不可拖，宽度固定', (tester) async {
      _useLargeView(tester);
      await tester.pumpWidget(_host(width: 900));
      expect(find.byType(SpbResizeHandle), findsNothing);
      expect(find.byType(VerticalDivider), findsOneWidget);
    });

    testWidgets('给 onListWidthChanged：分隔线可拖，位移交回调用方且已夹取', (tester) async {
      _useLargeView(tester);
      final reported = <double>[];
      var ended = 0;
      // 真实用法是调用方持有宽度并重建布局，这里同样用 StatefulBuilder。
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                var width = 240.0;
                return StatefulBuilder(
                  builder: (context, setInner) {
                    return SizedBox(
                      width: 900,
                      height: 600,
                      child: SpbListDetailLayout(
                        listWidth: width,
                        listMinWidth: 180,
                        listMaxWidth: 320,
                        onListWidthChanged: (value) {
                          reported.add(value);
                          setInner(() => width = value);
                        },
                        onListWidthChangeEnd: () => ended++,
                        list: const Text('列表'),
                        detail: const Text('详情'),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      );
      final handle = find.byType(SpbResizeHandle);
      expect(handle, findsOneWidget);

      await tester.drag(handle, const Offset(40, 0));
      await tester.pump();
      expect(reported, isNotEmpty);
      expect(reported.last, 280, reason: '240 + 40');
      expect(ended, 1, reason: '松手才落盘（每帧写 prefs 是浪费）');

      // 拖出上界：夹在 listMaxWidth 320。
      await tester.drag(handle, const Offset(500, 0));
      await tester.pump();
      expect(reported.last, 320);

      // 拖出下界：夹在 listMinWidth 180。
      await tester.drag(handle, const Offset(-500, 0));
      await tester.pump();
      expect(reported.last, 180);
    });
  });

  group('SpbResizeHandle', () {
    testWidgets('光标是 resizeColumn，拖拽报告原始位移，松手回调一次', (tester) async {
      final deltas = <double>[];
      var ended = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                height: 200,
                child: SpbResizeHandle(
                  onDrag: deltas.add,
                  onDragEnd: () => ended++,
                ),
              ),
            ),
          ),
        ),
      );
      final mouse = tester.widget<MouseRegion>(
        find.descendant(
          of: find.byType(SpbResizeHandle),
          matching: find.byType(MouseRegion),
        ),
      );
      expect(mouse.cursor, SystemMouseCursors.resizeColumn);

      await tester.drag(find.byType(SpbResizeHandle), const Offset(-30, 0));
      await tester.pump();
      // 手柄只报告原始位移，不取反：向左拖 = 负值，由调用方决定谁变宽。
      expect(deltas.every((d) => d <= 0), isTrue);
      expect(deltas.fold<double>(0, (a, b) => a + b), closeTo(-30, 0.001));
      expect(ended, 1);
    });

    testWidgets('悬停时线变主色（否则用户不知道它能拖）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                height: 200,
                child: SpbResizeHandle(onDrag: (_) {}),
              ),
            ),
          ),
        ),
      );
      final scheme = SpbTheme.lightFor(TargetPlatform.linux).colorScheme;
      Color lineColor() =>
          tester.widget<VerticalDivider>(find.byType(VerticalDivider)).color!;
      expect(lineColor(), scheme.outlineVariant);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.byType(SpbResizeHandle)));
      await tester.pumpAndSettle();
      expect(lineColor(), scheme.primary);
    });
  });
}
