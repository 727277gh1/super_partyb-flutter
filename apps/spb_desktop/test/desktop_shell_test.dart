import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_desktop/routing/route_paths.dart';
import 'package:spb_desktop/shell/desktop_menus.dart';
import 'package:spb_desktop/shell/desktop_navigation.dart';
import 'package:spb_desktop/shell/window_geometry.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  group('desktopNavSelectionFor', () {
    test('顶层位置命中各自目的地（含工作概览的 query 视图）', () {
      String at(String location) => desktopNavSelectionFor(Uri.parse(location));
      expect(at('/'), desktopNavChats);
      expect(at('/?view=work'), desktopNavWorkOverview);
      expect(at(SpbRoutes.confirmations), desktopNavConfirmations);
      expect(at(SpbRoutes.myTurns), desktopNavMyTurns);
      expect(at(SpbRoutes.habits), desktopNavHabits);
      expect(at(SpbRoutes.memories), desktopNavMemories);
      expect(at(SpbRoutes.twin), desktopNavTwin);
      expect(at(SpbRoutes.works), desktopNavWorks);
      expect(at(SpbRoutes.handsFree), desktopNavAssistant);
      expect(at(SpbRoutes.settings), desktopNavSettings);
    });

    test('子页面高亮所属项（否则进对话后侧栏什么都不选中）', () {
      String at(String location) => desktopNavSelectionFor(Uri.parse(location));
      expect(at('/chat/g1'), desktopNavChats);
      expect(at('/work-overview/g1'), desktopNavChats);
      expect(at('/settings/notices'), desktopNavSettings);
      expect(at('/miniapp/works/w1'), desktopNavWorks);
    });

    test('搜索不是顶层目的地，高亮回落对话（入口在 AppBar）', () {
      expect(desktopNavSelectionFor(Uri.parse('/search?q=x')), desktopNavChats);
      expect(
        desktopNavDestinations.map((d) => d.id),
        isNot(contains('search')),
      );
    });

    test('未知路径回落到对话（与路由守卫 fallback 一致）', () {
      String at(String location) => desktopNavSelectionFor(Uri.parse(location));
      expect(at('/nope'), desktopNavChats);
      expect(at(''), desktopNavChats);
    });
  });

  group('侧栏目的地表', () {
    test('id 唯一且都能按 id 查回', () {
      final ids = desktopNavDestinations.map((d) => d.id).toList();
      expect(ids.toSet().length, ids.length);
      for (final destination in desktopNavDestinations) {
        expect(desktopNavDestinationById(destination.id), same(destination));
      }
      expect(desktopNavDestinationById('nope'), isNull);
    });

    test('每个目的地都能被 selection 函数选中（路由表与侧栏一致）', () {
      for (final destination in desktopNavDestinations) {
        expect(
          desktopNavSelectionFor(Uri.parse(destination.route)),
          destination.id,
          reason: destination.route,
        );
      }
    });

    test('共享目的地表带分组，待确认角标只挂在该项', () {
      final destinations = spbSidebarDestinations(pendingBadge: '3');
      final confirmations = destinations.firstWhere(
        (d) => d.id == desktopNavConfirmations,
      );
      expect(confirmations.badgeLabel, '3');
      expect(destinations.where((d) => d.badgeLabel != null).map((d) => d.id), [
        desktopNavConfirmations,
      ]);
      expect(destinations.map((d) => d.group).toSet(), {
        spbNavGroupConversations,
        spbNavGroupWork,
        spbNavGroupAssistant,
        spbNavGroupSystem,
      });
    });

    test('数字快捷键按 id 显式映射，互不重复', () {
      for (final destination in desktopNavDestinations) {
        expect(
          desktopNavShortcutKeyFor(destination.id),
          isNotNull,
          reason: destination.id,
        );
      }
      expect(
        desktopNavShortcutKeys.values.toSet().length,
        desktopNavShortcutKeys.length,
      );
      expect(
        desktopNavShortcutKeyFor(desktopNavSettings),
        LogicalKeyboardKey.digit0,
      );
    });
  });

  group('buildDesktopMenus', () {
    test('含应用 / 编辑 / 视图 / 帮助菜单，视图列出全部侧栏目的地', () {
      final menus = buildDesktopMenus(
        onNavigate: (_) {},
        onOpenShortcuts: () {},
      );
      final labels = menus.map((menu) => menu.label).toList();
      expect(labels, containsAll(<String>['Super PartyB', '编辑', '视图', '帮助']));

      final view = menus.firstWhere((menu) => menu.label == '视图');
      final viewItemLabels = view.menus
          .whereType<PlatformMenuItemGroup>()
          .expand((group) => group.members)
          .map((item) => item.label)
          .toList();
      for (final destination in desktopNavDestinations) {
        expect(viewItemLabels, contains(destination.label));
      }
      expect(viewItemLabels, contains('键盘快捷键…'));
    });

    test('视图项选中后回调对应路由', () {
      final routes = <String>[];
      final menus = buildDesktopMenus(
        onNavigate: routes.add,
        onOpenShortcuts: () {},
      );
      final view = menus.firstWhere((menu) => menu.label == '视图');
      final settingsItem = view.menus
          .whereType<PlatformMenuItemGroup>()
          .expand((group) => group.members)
          .firstWhere((item) => item.label == '设置');
      settingsItem.onSelected!.call();
      expect(routes, [SpbRoutes.settings]);
    });

    test('快捷键速查项触发回调', () {
      var opened = 0;
      final menus = buildDesktopMenus(
        onNavigate: (_) {},
        onOpenShortcuts: () => opened++,
      );
      final help = menus.firstWhere((menu) => menu.label == '帮助');
      help.menus.single.onSelected!.call();
      expect(opened, 1);
    });

    test('编辑菜单用标准文本意图（PlatformMenuBar 会替换主菜单，不能丢 Cmd+C/V）', () {
      final menus = buildDesktopMenus(
        onNavigate: (_) {},
        onOpenShortcuts: () {},
      );
      final edit = menus.firstWhere((menu) => menu.label == '编辑');
      final items = edit.menus
          .whereType<PlatformMenuItemGroup>()
          .expand((group) => group.members)
          .toList();
      final labels = items.map((item) => item.label).toList();
      expect(labels, containsAll(<String>['撤销', '重做', '剪切', '拷贝', '粘贴', '全选']));
      for (final item in items) {
        expect(item.onSelectedIntent, isNotNull, reason: item.label);
        expect(item.shortcut, isNotNull, reason: item.label);
      }
    });
  });

  group('restoreMainWindowGeometry', () {
    const work = Rect.fromLTWH(0, 0, 1920, 1040);

    test('没有保存过 → 用回退尺寸且不恢复位置（居中）', () {
      final restored = restoreMainWindowGeometry(
        saved: null,
        workAreas: const [work],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      expect(restored.width, 1180);
      expect(restored.height, 800);
      expect(restored.position, isNull);
    });

    test('保存的尺寸夹进 [最小尺寸, 最大工作区]', () {
      final tooSmall = restoreMainWindowGeometry(
        saved: const MainWindowGeometry(x: 10, y: 10, width: 300, height: 200),
        workAreas: const [work],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      expect(tooSmall.width, 860);
      expect(tooSmall.height, 600);

      final tooBig = restoreMainWindowGeometry(
        saved: const MainWindowGeometry(
          x: 10,
          y: 10,
          width: 4000,
          height: 3000,
        ),
        workAreas: const [work],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      expect(tooBig.width, 1920);
      expect(tooBig.height, 1040);
    });

    test('位置在工作区内 → 原样恢复', () {
      final restored = restoreMainWindowGeometry(
        saved: const MainWindowGeometry(
          x: 100,
          y: 80,
          width: 1000,
          height: 700,
        ),
        workAreas: const [work],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      expect(restored.position, const Offset(100, 80));
    });

    test('位置在已拔掉的副屏（完全在屏外）→ 丢弃位置', () {
      final restored = restoreMainWindowGeometry(
        saved: const MainWindowGeometry(
          x: 2500,
          y: 100,
          width: 1000,
          height: 700,
        ),
        workAreas: const [work],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      expect(restored.position, isNull);
      expect(restored.width, 1000);
    });

    test('标题栏只有一小条露在工作区里 → 夹回工作区（仍可拖回）', () {
      final restored = restoreMainWindowGeometry(
        saved: const MainWindowGeometry(
          x: 1800,
          // 标题栏 40 高，只露下半 20px（刚好达到「抓得住」的阈值）。
          y: 1020,
          width: 1000,
          height: 700,
        ),
        workAreas: const [work],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      final position = restored.position;
      expect(position, isNotNull);
      // 标题栏必须完整落在工作区内。
      expect(position!.dx, lessThanOrEqualTo(work.right - restored.width));
      expect(
        position.dy,
        lessThanOrEqualTo(work.bottom - kWindowTitleBarHeight),
      );
      expect(position.dx, greaterThanOrEqualTo(work.left));
      expect(position.dy, greaterThanOrEqualTo(work.top));
    });

    test('拿不到显示器信息 → 只恢复尺寸、位置丢弃', () {
      final restored = restoreMainWindowGeometry(
        saved: const MainWindowGeometry(
          x: 100,
          y: 80,
          width: 1000,
          height: 700,
        ),
        workAreas: const [],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      expect(restored.width, 1000);
      expect(restored.height, 700);
      expect(restored.position, isNull);
    });

    test('多屏：位置在第二块屏上也能恢复', () {
      const second = Rect.fromLTWH(1920, 0, 1920, 1040);
      final restored = restoreMainWindowGeometry(
        saved: const MainWindowGeometry(
          x: 2000,
          y: 100,
          width: 1000,
          height: 700,
        ),
        workAreas: const [work, second],
        minWidth: 860,
        minHeight: 600,
        fallbackWidth: 1180,
        fallbackHeight: 800,
      );
      expect(restored.position, const Offset(2000, 100));
    });
  });

  group('MainWindowGeometry.fromJson', () {
    test('合法 JSON 解析成功', () {
      final geometry = MainWindowGeometry.fromJson({
        'x': 1,
        'y': 2.5,
        'width': 1000,
        'height': 700,
      });
      expect(geometry, isNotNull);
      expect(geometry!.x, 1);
      expect(geometry.y, 2.5);
      expect(geometry.width, 1000);
      expect(geometry.height, 700);
    });

    test('缺字段 / 非数字 / 非正尺寸 / 非映射 → null（不抛）', () {
      expect(MainWindowGeometry.fromJson(null), isNull);
      expect(MainWindowGeometry.fromJson('nope'), isNull);
      expect(
        MainWindowGeometry.fromJson({'x': 1, 'y': 2, 'width': 0, 'height': 10}),
        isNull,
      );
      expect(
        MainWindowGeometry.fromJson({
          'x': 1,
          'y': 2,
          'width': 'wide',
          'height': 10,
        }),
        isNull,
      );
      expect(
        MainWindowGeometry.fromJson({
          'x': double.nan,
          'y': 2,
          'width': 10,
          'height': 10,
        }),
        isNull,
      );
    });
  });
}
