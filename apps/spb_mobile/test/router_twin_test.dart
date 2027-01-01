import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:spb_mobile/routing/route_paths.dart';
import 'package:spb_mobile/shell/mobile_navigation.dart';

import 'support/mobile_harness.dart';

/// 用户孪生页的**移动端接线**：路由 + provider + 宿主页 + 设置页入口。
///
/// ## 这个测试防的是什么
///
/// 页面自己的 widget 测试（`spb_features` 的 `twin_page_test`）用手工回调，
/// 抓不到「router 忘了挂路由」「宿主页忘了把某个回调接上」「设置页入口点了
/// 不导航」——这三处漏接都不会让任何单测变红，但用户会看到空白页或死入口。
///
/// 故这里走真实路由与真实 `TwinApi`（只 mock HTTP）：
/// 1. `/twin` 直接进得去，且首屏按端点返回值渲染（开关、预算、收件箱条目）；
/// 2. 设置页与对话列表的「用户孪生」入口都真的导航到 `/twin`。
void main() {
  void mockTwin(DioAdapter adapter) {
    adapter.onGet(
      '/me/twin/settings',
      (server) => server.reply(200, {
        'available': true,
        'enabled': true,
        'profile_available': true,
        'profile_enabled': true,
        'daily_limit': 3,
        'active_limit': 1,
      }),
    );
    adapter.onGet(
      '/me/preferences',
      (server) => server.reply(200, {
        'reply_language': 'auto',
        'available_languages': ['auto'],
        'language_labels': {'auto': '跟随输入'},
        'twin_push_enabled': true,
        'twin_push_available': true,
      }),
    );
    adapter.onGet(
      '/me/twin/explorations',
      (server) => server.reply(200, {
        'items': [
          {
            'id': 'exp_1',
            'topic_key': 'weekly-report',
            'question': '要不要每周自动汇总一次？',
            'reason': '你最近三次都提到周报',
            'status': 'trial_ready',
            'created_at': '2026-12-01T10:00:00Z',
          },
        ],
        'available': true,
      }),
      queryParameters: {'limit': 50},
    );
    adapter.onGet(
      '/me/autonomy/preferences',
      (server) => server.reply(200, {
        'items': <dynamic>[],
        'data_version': 1,
        'available': true,
      }),
      queryParameters: {'limit': 50},
    );
  }

  testWidgets('直接进 /twin：首屏按端点渲染开关、预算与收件箱', (tester) async {
    final h = await pumpApp(tester, beforePump: mockTwin);
    await tester.pumpAndSettle();

    h.router.go(SpbRoutes.twin);
    await tester.pumpAndSettle();

    expect(find.text('用户孪生'), findsWidgets);
    expect(find.byKey(const ValueKey('twin-settings-card')), findsOneWidget);
    expect(find.textContaining('每日最多 3 次探索'), findsOneWidget);
    expect(find.text('要不要每周自动汇总一次？'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('twin-enabled-switch')),
          )
          .value,
      isTrue,
      reason: '宿主页必须把 loadSettings 接上（否则开关恒为关）',
    );
  });

  testWidgets('设置页「用户孪生」入口导航到 /twin', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final h = await pumpApp(tester, beforePump: mockTwin);
    await tester.pumpAndSettle();

    h.router.go(SpbRoutes.settings);
    await tester.pumpAndSettle();

    final entry = find.byKey(const ValueKey('settings-twin-entry'));
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(
      h.router.state.matchedLocation,
      SpbRoutes.twin,
      reason: '入口点了不导航等于摆设',
    );
    expect(find.byKey(const ValueKey('twin-settings-card')), findsOneWidget);
  });

  testWidgets('对话列表「用户孪生」入口导航到 /twin', (tester) async {
    final h = await pumpApp(tester, beforePump: mockTwin);
    await tester.pumpAndSettle();

    await tapDrawerDestination(tester, mobileNavTwin);

    expect(
      h.router.state.matchedLocation,
      SpbRoutes.twin,
      reason: '对话列表入口点了不导航等于摆设',
    );
    expect(find.byKey(const ValueKey('twin-settings-card')), findsOneWidget);
  });
}
