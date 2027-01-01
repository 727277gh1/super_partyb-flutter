import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 加载态（骨架 / 脉动）的动效判据：周期、平滑、相位共享、占位宽度。
///
/// 从 `spb_ui_test.dart` 拆出（该文件已是登记在册的存量债务，不再堆用例）。
void main() {
  group('SpbShimmer 脉动节奏', () {
    testWidgets('周期是 SpbDuration.pulse，半周期到峰值、整周期回到最暗', (tester) async {
      double? latest;
      await tester.pumpWidget(
        _host(
          SpbShimmer(
            builder: (context, t) {
              latest = t;
              return const SizedBox(width: 10, height: 10);
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump(SpbDuration.pulse ~/ 2);
      expect(latest, closeTo(1, 0.02), reason: '半周期是余弦峰值（呼吸，不是闪灯）');
      await tester.pump(SpbDuration.pulse ~/ 2);
      expect(latest, closeTo(0, 0.02), reason: '一整个周期回到最暗');
    });

    testWidgets('多个实例共享同一相位（同一帧同明同暗）', (tester) async {
      final phases = <double>[];
      await tester.pumpWidget(
        _host(
          Column(
            children: [
              for (var i = 0; i < 4; i++)
                SpbShimmer(
                  builder: (context, t) {
                    phases.add(t);
                    return const SizedBox(width: 10, height: 10);
                  },
                ),
            ],
          ),
        ),
      );
      await tester.pump();
      phases.clear();
      await tester.pump(SpbDuration.pulse ~/ 4);

      expect(phases.length, greaterThanOrEqualTo(4));
      expect(
        phases.toSet().length,
        1,
        reason: '各自一个 controller 时相位会错开，整片骨架像噪点闪',
      );
    });
  });

  group('SpbSkeletonList 占位宽度', () {
    testWidgets('无界高度分支的行撑满可用宽度（不收缩居中）', (tester) async {
      await tester.pumpWidget(
        _host(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SizedBox(
              width: 400,
              child: Column(
                children: [SpbSkeletonList(itemCount: 2, itemHeight: 64)],
              ),
            ),
          ),
        ),
      );

      // 无界高度 → 走 Column 分支。每行必须占满可用宽度（减去 padding），
      // 而不是按最长条线收缩（约 0.78 × 可用宽）后居中。
      final available =
          400 - SpbSpacing.pagePadding.left - SpbSpacing.pagePadding.right;
      for (var i = 0; i < 2; i++) {
        expect(
          tester.getSize(find.byKey(ValueKey('spb-skeleton-row-$i'))).width,
          available,
        );
      }
      // 条线从左侧起（与 ListView 分支一致），不是居中。
      final title = find
          .descendant(
            of: find.byKey(const ValueKey('spb-skeleton-row-0')),
            matching: find.byType(SpbSkeleton),
          )
          .first;
      expect(tester.getTopLeft(title).dx, SpbSpacing.pagePadding.left);
    });
  });

  group('SpbSkeleton 颜色', () {
    testWidgets('骨架条用 onSurface 低 alpha，不与卡片/页面底色重合', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: const Scaffold(
            body: MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: SpbSkeleton(width: 120, height: 16),
            ),
          ),
        ),
      );
      final scheme = Theme.of(tester.element(find.byType(SpbSkeleton)))
          .colorScheme;
      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: find.byType(SpbSkeleton),
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as BoxDecoration;
      final color = decoration.color!;

      // 色相来自 onSurface（亮/暗两套自动成立），只调 alpha。
      expect(color.withValues(alpha: 1), scheme.onSurface);
      expect(color.a, closeTo(0.05, 0.001));
      // 不与任何表面角色重合：卡片/分组底色就是 surfaceContainerLow，
      // 早先骨架条在 t=0 与它相同（对比度 1.00）——条线会周期性消失。
      for (final surface in [
        scheme.surface,
        scheme.surfaceContainerLow,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
      ]) {
        expect(color, isNot(surface));
      }
    });
  });

  group('SpbSkeletonList 语义', () {
    testWidgets('整块骨架是 liveRegion 忙碌播报，文案可覆盖', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: Column(
              children: [
                SpbSkeletonList(itemCount: 2),
                SpbSkeletonList(itemCount: 2, semanticsLabel: '正在读取工作概览'),
              ],
            ),
          ),
        ),
      );

      final data = tester
          .getSemantics(find.bySemanticsLabel('正在加载'))
          .getSemanticsData();
      expect(data.flagsCollection.isLiveRegion, isTrue);
      expect(
        find.bySemanticsLabel('正在读取工作概览'),
        findsOneWidget,
        reason: '调用点可以换成更具体的文案',
      );
      expect(tester.takeException(), isNull);
      handle.dispose();
    });
  });

  group('SpbSkeletonList 默认行高对齐真实列表行', () {
    // 默认行高不是拍的：必须等于同平台下两行 `SpbListRow` 的实测高度，
    // 否则内容回来的一瞬列表会整体位移。主题改密度/字号导致两者漂移时，
    // 这里的对照用例会立刻失败。
    for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
      testWidgets('默认行高 == 两行 SpbListRow 高度（$platform）', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: SpbTheme.lightFor(platform),
            home: const Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SpbListRow(title: Text('标题'), subtitle: Text('副标题')),
                  SpbSkeletonList(itemCount: 1),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final real = tester.getSize(find.byType(SpbListRow)).height;
        final skeleton = tester
            .getSize(find.byKey(const ValueKey('spb-skeleton-row-0')))
            .height;
        expect(skeleton, real);
      });
    }
  });
}
