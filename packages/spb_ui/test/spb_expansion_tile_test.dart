import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_ui/spb_ui.dart';

Widget _host(Widget child, {bool disableAnimations = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: Scaffold(
      body: Align(alignment: Alignment.topLeft, child: child),
    ),
  ),
);

const _body = SizedBox(key: ValueKey('body'), height: 80, width: 120);

void main() {
  group('SpbExpansionTile', () {
    testWidgets('默认折叠：点标题展开，再点收起并卸载正文', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbExpansionTile(title: Text('标题'), children: <Widget>[_body]),
        ),
      );
      expect(find.text('标题'), findsOneWidget);
      expect(find.byKey(const ValueKey('body')), findsNothing);

      await tester.tap(find.text('标题'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('body')), findsOneWidget);

      await tester.tap(find.text('标题'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('body')),
        findsNothing,
        reason: '收起后正文卸载（maintainState 默认 false）',
      );
    });

    testWidgets('initiallyExpanded 首帧即展开', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbExpansionTile(
            title: Text('标题'),
            initiallyExpanded: true,
            children: <Widget>[_body],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('body')), findsOneWidget);
    });

    testWidgets('controller 程序性展开/收起会触发 onExpansionChanged', (tester) async {
      final controller = ExpansibleController();
      addTearDown(controller.dispose);
      final changes = <bool>[];
      await tester.pumpWidget(
        _host(
          SpbExpansionTile(
            title: const Text('标题'),
            controller: controller,
            onExpansionChanged: changes.add,
            children: const <Widget>[_body],
          ),
        ),
      );
      expect(changes, isEmpty, reason: '初始态不回调（同 ExpansionTile）');

      controller.expand();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('body')), findsOneWidget);
      expect(changes, [true]);

      controller.collapse();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('body')), findsNothing);
      expect(changes, [true, false]);
    });

    testWidgets('maintainState：收起后正文仍挂载（表单内容不丢）', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbExpansionTile(
            title: Text('标题'),
            maintainState: true,
            children: <Widget>[_body],
          ),
        ),
      );
      // `maintainState` 同 ExpansionTile：折叠态也构造正文（只是不可见）。
      expect(find.byKey(const ValueKey('body')), findsNothing);
      expect(
        find.byKey(const ValueKey('body'), skipOffstage: false),
        findsOneWidget,
      );

      await tester.tap(find.text('标题'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('body')), findsOneWidget);

      await tester.tap(find.text('标题'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('body'), skipOffstage: false),
        findsOneWidget,
        reason: 'maintainState 保留子树，收起只是裁到 0 高',
      );
      expect(
        find.byKey(const ValueKey('body')),
        findsNothing,
        reason: '不可见（仍在树上）',
      );
    });

    testWidgets('减少动效：正文一帧到位，不建过渡层', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbExpansionTile(title: Text('标题'), children: <Widget>[_body]),
          disableAnimations: true,
        ),
      );
      await tester.tap(find.text('标题'));
      await tester.pump();
      expect(find.byKey(const ValueKey('body')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SpbExpansionTile),
          matching: find.byType(SizeTransition),
        ),
        findsNothing,
      );
    });
  });
}
