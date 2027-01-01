import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';

/// 动效策略（`SpbMotion`，issue #132）的契约测试。
///
/// ## 这个测试防的是什么
///
/// 「尊重减少动效」最容易的错法是**把时长写成 0 就收工**，而 `animateTo`
/// 恰恰不接受零时长（`ScrollPosition.animateTo` 里有
/// `assert(duration != Duration.zero)`）。那样改的下场是：开着「减少动效」
/// 的用户一追底就崩，正常用户却毫发无伤——不覆盖这条分支就永远发现不了。
///
/// 另一条同样隐蔽：**动效时长与「状态保持时长」混为一谈**。把
/// `SpbDuration.copyFeedback`（「已复制」的 2 秒提示）也一起归零，功能会坏掉。
/// 故这里显式钉住「减少动效只影响动效」。
void main() {
  /// 在指定偏好下读一次 `SpbMotion.duration`。
  Future<Duration?> readDuration(
    WidgetTester tester, {
    required bool disableAnimations,
    Duration? base,
  }) async {
    Duration? captured;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Builder(
          builder: (context) {
            captured = SpbMotion.duration(context, base ?? SpbDuration.normal);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return captured;
  }

  group('SpbMotion.duration', () {
    testWidgets('减少动效 → 零时长（`ensureVisible` / 隐式动画都接受零时长）', (tester) async {
      expect(
        await readDuration(tester, disableAnimations: true),
        Duration.zero,
      );
    });

    testWidgets('正常 → 令牌原值（不能顺手把全部动效吃掉）', (tester) async {
      expect(
        await readDuration(tester, disableAnimations: false),
        SpbDuration.normal,
      );
      expect(
        await readDuration(
          tester,
          disableAnimations: false,
          base: SpbDuration.fast,
        ),
        SpbDuration.fast,
        reason: 'base 参数必须被采纳（各处过渡的时长不同）',
      );
    });
  });

  group('SpbMotion.scrollTo', () {
    /// 造一个真能滚的 `ScrollController`。
    Future<ScrollController> pumpScrollable(
      WidgetTester tester, {
      required bool disableAnimations,
    }) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: MaterialApp(
            home: ListView.builder(
              controller: controller,
              itemCount: 50,
              itemBuilder: (_, i) =>
                  SizedBox(height: 48, child: Text('row $i')),
            ),
          ),
        ),
      );
      return controller;
    }

    testWidgets('减少动效 → 同一帧就到位（jumpTo，而不是 animateTo 零时长）', (tester) async {
      final controller = await pumpScrollable(tester, disableAnimations: true);
      final target = controller.position.maxScrollExtent;
      expect(target, greaterThan(0), reason: '场景前提：可滚动');

      await SpbMotion.scrollTo(
        tester.element(find.byType(ListView)),
        controller,
        target,
        duration: SpbDuration.fast,
      );

      expect(
        controller.position.pixels,
        target,
        reason:
            '`jumpTo` 同步生效。若改成 `animateTo(duration: Duration.zero)`，'
            '会先撞上 `assert(duration != Duration.zero)`——本用例以异常失败。',
      );
    });

    testWidgets('正常动效 → 传令牌时长做动画（第一帧还没到位）', (tester) async {
      final controller = await pumpScrollable(tester, disableAnimations: false);
      final target = controller.position.maxScrollExtent;

      // ⚠️ 不能 `await`：假时钟下动画只有 pump 才推进，直接 await 会一直等。
      unawaited(
        SpbMotion.scrollTo(
          tester.element(find.byType(ListView)),
          controller,
          target,
          duration: SpbDuration.fast,
        ),
      );
      await tester.pump();
      expect(controller.position.pixels, lessThan(target));

      await tester.pumpAndSettle();
      expect(controller.position.pixels, target);
    });

    testWidgets('没有 attached position 时空转（不抛异常）', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await expectLater(
        SpbMotion.scrollTo(
          tester.element(find.byType(SizedBox)),
          controller,
          0,
        ),
        completes,
        reason: '页面在 `await` 之后被重建/卸载时不能因未挂载的 controller 崩掉',
      );
    });
  });

  test('减少动效不波及「非动效」的令牌时长', () {
    // 「已复制」提示的 2 秒是**状态保持**，不是过渡动画。归零会让用户看不到
    // 反馈；网络超时与防抖同理（它们压根不在 `SpbMotion` 覆盖范围内）。
    expect(SpbDuration.copyFeedback, const Duration(seconds: 2));
    expect(SpbDuration.copyFeedback, isNot(Duration.zero));
  });

  group('SpbMotionTier（运行期档位与无障碍偏好分开）', () {
    Future<SpbMotionTier> readTier(
      WidgetTester tester, {
      SpbMotionTier? tier,
    }) async {
      late SpbMotionTier captured;
      final child = Builder(
        builder: (context) {
          captured = SpbMotion.tier(context);
          return const SizedBox.shrink();
        },
      );
      await tester.pumpWidget(
        tier == null ? child : SpbMotionTierScope(tier: tier, child: child),
      );
      return captured;
    }

    testWidgets('没有注入时默认 full（裸 MaterialApp 不会静默降档）', (tester) async {
      expect(await readTier(tester), SpbMotionTier.full);
    });

    testWidgets('注入 reduced 时读到 reduced', (tester) async {
      expect(
        await readTier(tester, tier: SpbMotionTier.reduced),
        SpbMotionTier.reduced,
      );
    });

    testWidgets('allowContinuousMotion：两条都满足才允许常驻动画', (tester) async {
      Future<bool> read({required bool disable, SpbMotionTier? tier}) async {
        late bool allowed;
        final child = Builder(
          builder: (context) {
            allowed = SpbMotion.allowContinuousMotion(context);
            return const SizedBox.shrink();
          },
        );
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: disable),
            child: tier == null
                ? child
                : SpbMotionTierScope(tier: tier, child: child),
          ),
        );
        return allowed;
      }

      expect(await read(disable: false), isTrue, reason: '默认全量');
      expect(
        await read(disable: true),
        isFalse,
        reason: '系统减少动效 → 常驻动画必须停（前庭敏感）',
      );
      expect(
        await read(disable: false, tier: SpbMotionTier.reduced),
        isFalse,
        reason: '远端会话降档 → 只停常驻循环动画',
      );
      expect(await read(disable: true, tier: SpbMotionTier.full), isFalse);
    });

    testWidgets('allowExpressiveMotion：远端降档关掉表现型整窗动效，本机全量允许', (tester) async {
      Future<bool> read({required bool disable, SpbMotionTier? tier}) async {
        late bool allowed;
        final child = Builder(
          builder: (context) {
            allowed = SpbMotion.allowExpressiveMotion(context);
            return const SizedBox.shrink();
          },
        );
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: disable),
            child: tier == null
                ? child
                : SpbMotionTierScope(tier: tier, child: child),
          ),
        );
        return allowed;
      }

      expect(await read(disable: false), isTrue, reason: '默认全量');
      expect(
        await read(disable: false, tier: SpbMotionTier.reduced),
        isFalse,
        reason: '远端降档 → 整窗双页混合 / 模糊回退到单页淡入',
      );
      expect(
        await read(disable: true, tier: SpbMotionTier.full),
        isFalse,
        reason: '系统减少动效 → 表现型动效同样归零',
      );
    });
  });

  group('SpbSpring（可打断、携带速度的弹簧令牌）', () {
    test('三档存在，且按下比面板定位更硬、bouncy 欠阻尼更明显', () {
      // 刚度越高到位越快；阻尼比 ζ = damping / (2√(stiffness·mass))。
      double zeta(SpringDescription s) =>
          s.damping / (2 * math.sqrt(s.stiffness * s.mass));

      expect(
        SpbSpring.press.stiffness,
        greaterThan(SpbSpring.settle.stiffness),
      );
      expect(zeta(SpbSpring.press), greaterThan(0.7), reason: '按下/松开不能明显回弹');
      expect(zeta(SpbSpring.settle), greaterThan(0.85), reason: '面板定位接近临界阻尼');
      expect(
        zeta(SpbSpring.bouncy),
        lessThan(0.7),
        reason: 'bouncy 才有一点点过冲，且只用于低频强调',
      );
    });
  });
}
