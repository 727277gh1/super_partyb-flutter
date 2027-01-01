import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_design/spb_design.dart';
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
  group('SpbCollapsible', () {
    testWidgets('展开：高度从 0 过渡到完整，收起后卸载 child', (tester) async {
      await tester.pumpWidget(
        _host(const SpbCollapsible(expanded: false, child: _body)),
      );
      expect(find.byKey(const ValueKey('body')), findsNothing);
      expect(tester.getSize(find.byType(SpbCollapsible)).height, 0);

      await tester.pumpWidget(
        _host(const SpbCollapsible(expanded: true, child: _body)),
      );
      await tester.pump();
      await tester.pump(SpbDuration.normal ~/ 2);
      final mid = tester.getSize(find.byType(SpbCollapsible)).height;
      expect(mid, greaterThan(0), reason: '过渡中高度应已离开 0');
      expect(mid, lessThan(80), reason: '半程还没到位（不是一帧硬跳）');

      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(SpbCollapsible)).height, 80);
      expect(find.byKey(const ValueKey('body')), findsOneWidget);
    });

    testWidgets('收起：反向过渡，结束后不再挂载 child', (tester) async {
      await tester.pumpWidget(
        _host(const SpbCollapsible(expanded: true, child: _body)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('body')), findsOneWidget);

      await tester.pumpWidget(
        _host(const SpbCollapsible(expanded: false, child: _body)),
      );
      await tester.pump();
      await tester.pump(SpbDuration.normal ~/ 2);
      final mid = tester.getSize(find.byType(SpbCollapsible)).height;
      expect(mid, greaterThan(0));
      expect(mid, lessThan(80));

      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(SpbCollapsible)).height, 0);
      expect(
        find.byKey(const ValueKey('body')),
        findsNothing,
        reason: '完全收起后卸载：不再占布局、不跑内部 Future/动画',
      );
    });

    testWidgets('减少动效：一帧到位，不建过渡层', (tester) async {
      await tester.pumpWidget(
        _host(
          const SpbCollapsible(expanded: false, child: _body),
          disableAnimations: true,
        ),
      );
      expect(
        find.descendant(
          of: find.byType(SpbCollapsible),
          matching: find.byType(SizeTransition),
        ),
        findsNothing,
      );

      await tester.pumpWidget(
        _host(
          const SpbCollapsible(expanded: true, child: _body),
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(tester.getSize(find.byType(SpbCollapsible)).height, 80);
      expect(
        find.descendant(
          of: find.byType(SpbCollapsible),
          matching: find.byType(SizeTransition),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(SpbCollapsible),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
    });

    testWidgets('Semantics 带 expanded 标志', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(const SpbCollapsible(expanded: true, child: _body)),
      );
      await tester.pumpAndSettle();
      final expandedData = tester
          .getSemantics(find.byType(SpbCollapsible))
          .getSemanticsData();
      expect(expandedData.flagsCollection.isExpanded, Tristate.isTrue);

      await tester.pumpWidget(
        _host(const SpbCollapsible(expanded: false, child: _body)),
      );
      await tester.pumpAndSettle();
      final collapsedData = tester
          .getSemantics(find.byType(SpbCollapsible))
          .getSemanticsData();
      expect(collapsedData.flagsCollection.isExpanded, Tristate.isFalse);
      handle.dispose();
    });
  });
}
