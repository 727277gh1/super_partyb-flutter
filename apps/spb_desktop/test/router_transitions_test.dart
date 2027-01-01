import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_desktop/router.dart';

import 'support/desktop_harness.dart';

/// 桌面端页面转场与动效档位（回滚 §6.96 的「零过渡 + 全局关动效」）。
///
/// ## 这组用例防的是什么
///
/// 1. **不许回到 `builder:`**：go_router 会生成 `MaterialPage`，在 Windows 上
///    拿到 `ZoomPageTransitionsBuilder`——它每帧做整页离屏快照 + 全窗缩放混合
/// （450ms），那才是 §6.96 真正要躲的成本。
/// 2. **过渡必须真的在播，且是轻量那一档**：时长取 `SpbDuration.fast`（150ms），
///    只包 `FadeTransition` / `SlideTransition`（合成层）。若有人改回
///    `NoTransitionPage`，用例 2 立刻红；若改成整页快照那类，用例 3 红。
/// 3. **远端会话是「降档」不是「假扮减少动效」**：`SpbMotionTierScope` 给
///    `reduced`（停常驻循环动画），`MediaQuery.disableAnimations` 保持原值
///    （那是用户的无障碍偏好，不该被我们改写）。
void main() {
  group('桌面路由：shared-axis 转场（降档回退单页淡入）', () {
    /// 递归收集路由树里的所有 [GoRoute]。
    List<GoRoute> collectGoRoutes(List<RouteBase> routes) {
      final out = <GoRoute>[];
      for (final route in routes) {
        if (route is GoRoute) {
          out.add(route);
          out.addAll(collectGoRoutes(route.routes));
        }
      }
      return out;
    }

    test('每一条页面路由都用 pageBuilder，且没有任何 builder', () {
      final routes = collectGoRoutes(buildDesktopRoutes());
      expect(routes, isNotEmpty, reason: '路由表空说明收集逻辑坏了，不是产品结论');

      for (final route in routes) {
        expect(
          route.builder,
          isNull,
          reason:
              '`${route.path}` 用了 `builder:`——go_router 会生成 MaterialPage，'
              '在 Windows 上拿到 ZoomPageTransitionsBuilder（整页离屏快照 + 每帧'
              '整窗缩放混合）。请改用 `pageBuilder: desktopPage(...)`。',
        );
        // 纯重定向路由（`/settings/sync`）本来就没有页面；其余必须有。
        if (route.pageBuilder == null) {
          expect(
            route.redirect,
            isNotNull,
            reason:
                '`${route.path}` 既没有 pageBuilder 也没有 redirect——这条路由永远渲染不出东西',
          );
        }
      }
    });

    testWidgets('推入的路由用 SpbDuration.fast，且真的播转场', (tester) async {
      final spy = _RouteSpy();
      final h = await pumpApp(tester, observer: spy);

      expect(spy.pushed, isNotEmpty);
      // 第一个是桌面壳的外壳页（`NoTransitionPage`，常驻框架不播转场）。
      expect(spy.pushed.first, isA<PageRoute<dynamic>>());
      expect(
        (spy.pushed.first as PageRoute<dynamic>).transitionDuration,
        Duration.zero,
        reason: '外壳页是常驻框架，不该播转场（Windows 上会拿到 450ms 的 Zoom）',
      );

      // 内容页在 ShellRoute 的内层 Navigator 上（不经过根 observer），
      // 故从页面元素的 ModalRoute 读时长。
      _expectFastTransition(
        ModalRoute.of(tester.element(find.byType(GroupListPage)))!,
        '首个页面',
      );

      h.router.go(SpbRoutes.settings);
      await tester.pumpAndSettle();
      _expectFastTransition(
        ModalRoute.of(tester.element(find.byType(SettingsPage)))!,
        SpbRoutes.settings,
      );

      // 换对话同样是一次新的 pageKey（go_router 按 location 生成）——
      // 侧边栏切对话是最高频的切页来源，它必须同样有转场。
      h.router.go(SpbRoutes.chat('grp_1'));
      await tester.pumpAndSettle();
      _expectFastTransition(
        ModalRoute.of(tester.element(find.byType(ConversationPage)))!,
        SpbRoutes.chat('grp_1'),
      );
    });

    testWidgets('转场只用 Fade/Slide，不做整页快照与缩放', (tester) async {
      final h = await pumpApp(tester);
      h.router.go(SpbRoutes.settings);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));

      expect(
        find.byType(FadeTransition),
        findsWidgets,
        reason: '转场必须是合成层的淡入（FadeTransition）',
      );
      expect(
        find.byType(SnapshotWidget),
        findsNothing,
        reason:
            '整页离屏快照（SnapshotWidget）是 ZoomPageTransitionsBuilder 的成本来源，'
            '不能用回来',
      );
      await tester.pumpAndSettle();
    });

    testWidgets('减少动效 → transitionsBuilder 原样返回 child（一帧到位）', (tester) async {
      Widget? built;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              built = desktopTransitionBuilder(
                context,
                const AlwaysStoppedAnimation<double>(0.5),
                const AlwaysStoppedAnimation<double>(0),
                const SizedBox(key: ValueKey('page-child')),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(
        built,
        isA<SizedBox>(),
        reason:
            '减少动效时不包 FadeTransition/SlideTransition——连那一层合成都不该付，'
            '一帧就到到位',
      );
    });

    testWidgets('本机全量档：shared-axis X（横向滑入 + 退出页向左微移）', (tester) async {
      final animation = AnimationController(
        vsync: const TestVSync(),
        duration: SpbDuration.fast,
      )..value = 0.5;
      addTearDown(animation.dispose);
      final secondary = AnimationController(
        vsync: const TestVSync(),
        duration: SpbDuration.fast,
      )..value = 0.5;
      addTearDown(secondary.dispose);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: Builder(
            builder: (context) => desktopTransitionBuilder(
              context,
              animation,
              secondary,
              const SizedBox(key: ValueKey('page-child')),
            ),
          ),
        ),
      );

      final slides = tester
          .widgetList<SlideTransition>(find.byType(SlideTransition))
          .toList();
      expect(slides, hasLength(2), reason: '进入页与退出页各一条滑轨');
      expect(
        slides.every((s) => s.position.value.dy == 0),
        isTrue,
        reason: 'shared-axis X 只走横轴',
      );
      expect(
        slides.any((s) => s.position.value.dx > 0),
        isTrue,
        reason: '进入页从右侧滑入',
      );
      expect(
        slides.any((s) => s.position.value.dx < 0),
        isTrue,
        reason: '退出页向左交接',
      );
      expect(find.byType(SnapshotWidget), findsNothing);
      await tester.pumpAndSettle();
    });

    testWidgets('远端降档：回退到单页淡入 + 竖微位移（不做双页混合）', (tester) async {
      final animation = AnimationController(
        vsync: const TestVSync(),
        duration: SpbDuration.fast,
      )..value = 0.5;
      addTearDown(animation.dispose);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: SpbMotionTierScope(
            tier: SpbMotionTier.reduced,
            child: Builder(
              builder: (context) => desktopTransitionBuilder(
                context,
                animation,
                const AlwaysStoppedAnimation<double>(0),
                const SizedBox(key: ValueKey('page-child')),
              ),
            ),
          ),
        ),
      );

      final slides = tester
          .widgetList<SlideTransition>(find.byType(SlideTransition))
          .toList();
      expect(slides, hasLength(1), reason: '降档只包进入页，不包退出页');
      expect(slides.single.position.value.dx, 0);
      expect(slides.single.position.value.dy, greaterThan(0));
      expect(
        find.byType(FadeTransition),
        findsOneWidget,
        reason: '降档仍然播短促淡入（不是一帧到位）',
      );
      await tester.pumpAndSettle();
    });
  });

  group('键盘快捷键速查', () {
    testWidgets('F1 打开速查页，页面列出已注册的快捷键', (tester) async {
      final h = await pumpApp(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.f1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f1);
      await tester.pumpAndSettle();

      expect(
        h.router.routerDelegate.state.uri.path,
        SpbRoutes.shortcuts,
        reason: 'F1 必须能打开速查页——否则这些快捷键等于不存在',
      );
      expect(find.text('键盘快捷键'), findsOneWidget);
      expect(find.text('返回上一页'), findsOneWidget);
    });
  });

  group('远端会话（RDP）：降档而非假扮减少动效', () {
    testWidgets('remoteSession=true → 动效档位 reduced，且不改用户的无障碍偏好', (
      tester,
    ) async {
      await pumpApp(tester, remoteSession: true);

      expect(
        SpbMotion.tier(tester.element(find.byType(Navigator).first)),
        SpbMotionTier.reduced,
        reason: '远端会话只该停常驻循环动画（spinner / shimmer / 流式光标）',
      );
      expect(
        MediaQuery.disableAnimationsOf(
          tester.element(find.byType(Navigator).first),
        ),
        isFalse,
        reason:
            '`disableAnimations` 是用户的「减少动效」偏好，不该被运行期成本开关改写'
            '（旧口径把两者压成一个布尔，连 150ms 淡入与 hover 底色都一起禁了）',
      );
    });

    testWidgets('remoteSession=false → 档位 full', (tester) async {
      await pumpApp(tester);

      expect(
        SpbMotion.tier(tester.element(find.byType(Navigator).first)),
        SpbMotionTier.full,
      );
    });

    testWidgets('系统已开启「减少动效」→ 保持 true（不因本地会话而复位）', (tester) async {
      // 引擎会把 Windows「减少动效」/ iOS「减弱动态效果」映射到
      // `disableAnimations`。这条钉住「我们只做加法」：本地会话时不能把它
      // 改回 false。
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      await pumpApp(tester);

      expect(
        MediaQuery.disableAnimationsOf(
          tester.element(find.byType(Navigator).first),
        ),
        isTrue,
      );
      expect(
        SpbMotion.tier(tester.element(find.byType(Navigator).first)),
        SpbMotionTier.full,
        reason: '系统偏好与运行期档位是两条独立的轴',
      );
    });
  });
}

/// 断言这条路由播的是轻量转场：`SpbDuration.fast`，不是零时长。
void _expectFastTransition(Route<dynamic> route, String label) {
  expect(
    route,
    isA<PageRoute<dynamic>>(),
    reason: '$label 不是 PageRoute——路由表形态变了，这条断言的前提失效',
  );
  final page = route as PageRoute<dynamic>;
  expect(
    page.transitionDuration,
    SpbDuration.fast,
    reason:
        '$label 的转场时长是 ${page.transitionDuration}：'
        '应为 150ms 的淡入（`SpbDuration.fast`）。零时长是旧口径（§6.96），'
        '450ms 是 Zoom 全窗缩放（更早的问题）。',
  );
  expect(
    page.reverseTransitionDuration,
    SpbDuration.fast,
    reason: '$label 的返回过渡也应是 150ms',
  );
}

/// 记录推入过的路由（路由对象由 Navigator 持有，只能从事件里拿）。
class _RouteSpy extends NavigatorObserver {
  final pushed = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route);
  }
}
