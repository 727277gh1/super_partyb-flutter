import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

Future<Future<bool?> Function()> _host(
  WidgetTester tester,
  TargetPlatform platform,
) async {
  bool? result;
  late StateSetter setOuter;
  await tester.pumpWidget(
    MaterialApp(
      theme: SpbTheme.lightFor(platform),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return Center(
              child: ElevatedButton(
                onPressed: () async {
                  final confirmed = await showSpbConfirmDialog(
                    context,
                    dialogKey: const ValueKey('confirm-dialog'),
                    title: '删除对话',
                    message: '删除后无法恢复。',
                    confirmLabel: '删除',
                    confirmKey: const ValueKey('confirm-ok'),
                    cancelKey: const ValueKey('confirm-cancel'),
                    destructive: true,
                  );
                  setOuter(() => result = confirmed);
                },
                child: const Text('打开'),
              ),
            );
          },
        ),
      ),
    ),
  );
  return () async => result;
}

void main() {
  group('showSpbConfirmDialog', () {
    testWidgets('Android/Linux/Windows：Material 弹层，确认返回 true', (tester) async {
      final read = await _host(tester, TargetPlatform.linux);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(CupertinoAlertDialog), findsNothing);
      expect(find.text('删除对话'), findsOneWidget);
      expect(find.text('删除后无法恢复。'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('confirm-ok')));
      await tester.pumpAndSettle();
      expect(await read(), isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('取消返回 false（默认安全）', (tester) async {
      final read = await _host(tester, TargetPlatform.android);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-cancel')));
      await tester.pumpAndSettle();
      expect(await read(), isFalse);
    });

    testWidgets('点遮罩关掉也算未确认（false）', (tester) async {
      final read = await _host(tester, TargetPlatform.android);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      // 点对话框外的遮罩区域。
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(await read(), isFalse);
    });

    testWidgets('iOS/macOS：Cupertino 弹层 + CupertinoDialogAction（含破坏性语气）', (
      tester,
    ) async {
      for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
        final read = await _host(tester, platform);
        await tester.pumpAndSettle();
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();

        expect(
          find.byType(CupertinoAlertDialog),
          findsOneWidget,
          reason: '$platform 要用系统弹窗，不是 Material 卡片',
        );
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(CupertinoDialogAction), findsNWidgets(2));
        expect(
          tester
              .widget<CupertinoDialogAction>(
                find.byKey(const ValueKey('confirm-ok')),
              )
              .isDestructiveAction,
          isTrue,
          reason: '破坏性动作在 Cupertino 弹窗里要标红',
        );

        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(await read(), isTrue);
      }
    });
  });
}
