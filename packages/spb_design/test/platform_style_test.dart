import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';

void main() {
  group('SpbPlatformId', () {
    test('把 fuchsia 归到 android（没有独立交互语法）', () {
      expect(SpbPlatformId.of(TargetPlatform.fuchsia), SpbPlatformId.android);
      expect(SpbPlatformId.of(TargetPlatform.android), SpbPlatformId.android);
      expect(SpbPlatformId.of(TargetPlatform.iOS), SpbPlatformId.iOS);
      expect(SpbPlatformId.of(TargetPlatform.macOS), SpbPlatformId.macOS);
      expect(SpbPlatformId.of(TargetPlatform.windows), SpbPlatformId.windows);
      expect(SpbPlatformId.of(TargetPlatform.linux), SpbPlatformId.linux);
    });
  });

  group('SpbWindowSizeClass', () {
    test('按 Material 3 边界取档（含下界）', () {
      expect(SpbWindowSizeClass.fromWidth(0), SpbWindowSizeClass.compact);
      expect(SpbWindowSizeClass.fromWidth(599.9), SpbWindowSizeClass.compact);
      expect(SpbWindowSizeClass.fromWidth(600), SpbWindowSizeClass.medium);
      expect(SpbWindowSizeClass.fromWidth(840), SpbWindowSizeClass.expanded);
      expect(SpbWindowSizeClass.fromWidth(1200), SpbWindowSizeClass.large);
      expect(SpbWindowSizeClass.fromWidth(1600), SpbWindowSizeClass.extraLarge);
      expect(SpbWindowSizeClass.fromWidth(4000), SpbWindowSizeClass.extraLarge);
    });

    test('isCompact / isAtLeast', () {
      expect(SpbWindowSizeClass.compact.isCompact, isTrue);
      expect(SpbWindowSizeClass.medium.isCompact, isFalse);
      expect(
        SpbWindowSizeClass.expanded.isAtLeast(SpbWindowSizeClass.medium),
        isTrue,
      );
      expect(
        SpbWindowSizeClass.compact.isAtLeast(SpbWindowSizeClass.medium),
        isFalse,
      );
    });
  });

  group('SpbWindowHeightClass', () {
    test('按 Material 3 高度边界取档（含下界）', () {
      expect(
        SpbWindowHeightClass.fromHeight(479),
        SpbWindowHeightClass.compact,
      );
      expect(SpbWindowHeightClass.fromHeight(480), SpbWindowHeightClass.medium);
      expect(
        SpbWindowHeightClass.fromHeight(900),
        SpbWindowHeightClass.expanded,
      );
      expect(SpbWindowHeightClass.compact.isCompact, isTrue);
      expect(SpbWindowHeightClass.medium.isCompact, isFalse);
    });
  });

  group('SpbPlatformStyle 平台矩阵', () {
    test('macOS：侧栏 + 工具栏 + 全局菜单栏 + 左侧窗口控制 + 玻璃 + Cmd', () {
      final style = SpbPlatformStyle.forPlatform(TargetPlatform.macOS);
      expect(style.platformId, SpbPlatformId.macOS);
      expect(style.navAffordance, SpbNavAffordance.sidebar);
      expect(style.topBarStyle, SpbTopBarStyle.toolbar);
      expect(style.menuStyle, SpbMenuStyle.globalMenuBar);
      expect(style.windowControlsSide, SpbWindowControlsSide.left);
      expect(style.surfaceMaterial, SpbSurfaceMaterial.glass);
      expect(style.pageTransition, SpbPageTransitionKind.cupertino);
      expect(style.shortcutModifier, SpbShortcutModifier.meta);
      expect(style.scrollbarsAlwaysVisible, isTrue);
      expect(style.contextMenuOnSecondaryTap, isTrue);
    });

    test('Windows：侧栏 + 工具栏 + 窗口菜单 + 右侧 caption + Mica + Ctrl', () {
      final style = SpbPlatformStyle.forPlatform(TargetPlatform.windows);
      expect(style.platformId, SpbPlatformId.windows);
      expect(style.navAffordance, SpbNavAffordance.sidebar);
      expect(style.topBarStyle, SpbTopBarStyle.toolbar);
      expect(style.menuStyle, SpbMenuStyle.windowMenu);
      expect(style.windowControlsSide, SpbWindowControlsSide.right);
      expect(style.surfaceMaterial, SpbSurfaceMaterial.mica);
      expect(style.pageTransition, SpbPageTransitionKind.fluent);
      expect(style.shortcutModifier, SpbShortcutModifier.control);
    });

    test('Linux：侧栏 + HeaderBar + HeaderBar 菜单 + Adwaita', () {
      final style = SpbPlatformStyle.forPlatform(TargetPlatform.linux);
      expect(style.platformId, SpbPlatformId.linux);
      expect(style.navAffordance, SpbNavAffordance.sidebar);
      expect(style.topBarStyle, SpbTopBarStyle.headerBar);
      expect(style.menuStyle, SpbMenuStyle.headerBarMenu);
      expect(style.surfaceMaterial, SpbSurfaceMaterial.adwaita);
      expect(style.pageTransition, SpbPageTransitionKind.gnome);
    });

    test('移动端导航统一是抽屉（侧边栏），由边缘手势开启', () {
      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        final style = SpbPlatformStyle.forPlatform(platform);
        expect(style.navAffordance, SpbNavAffordance.drawer);
        expect(style.menuStyle, SpbMenuStyle.overflow);
        expect(style.windowControlsSide, SpbWindowControlsSide.none);
        expect(style.scrollbarsAlwaysVisible, isFalse);
        expect(style.contextMenuOnSecondaryTap, isFalse);
      }
    });

    test('Android 用 Material 顶栏 + 动态色 + 预测式返回', () {
      final style = SpbPlatformStyle.forPlatform(TargetPlatform.android);
      expect(style.topBarStyle, SpbTopBarStyle.appBar);
      expect(style.surfaceMaterial, SpbSurfaceMaterial.dynamicColor);
      expect(style.pageTransition, SpbPageTransitionKind.predictiveBack);
      expect(style.shortcutModifier, SpbShortcutModifier.control);
    });

    test('iOS 用大标题 + Cupertino 转场 + Cmd', () {
      final style = SpbPlatformStyle.forPlatform(TargetPlatform.iOS);
      expect(style.topBarStyle, SpbTopBarStyle.largeTitle);
      expect(style.pageTransition, SpbPageTransitionKind.cupertino);
      expect(style.shortcutModifier, SpbShortcutModifier.meta);
    });

    test('任何平台都不给列表行加手型光标（web 惯例，不是原生）', () {
      for (final platform in TargetPlatform.values) {
        expect(
          SpbPlatformStyle.forPlatform(platform).pointerCursorOnRows,
          isFalse,
          reason: '$platform',
        );
      }
    });

    test('systemAccent 透传；未传时为 null', () {
      expect(
        SpbPlatformStyle.forPlatform(TargetPlatform.macOS).systemAccent,
        isNull,
      );
      expect(
        SpbPlatformStyle.forPlatform(
          TargetPlatform.macOS,
          systemAccent: const Color(0xFF112233),
        ).systemAccent,
        const Color(0xFF112233),
      );
    });
  });

  group('外壳表面色（chromeSurface）', () {
    test('chromeSurface 透传；未传时为 null（回退品牌表面）', () {
      expect(
        SpbPlatformStyle.forPlatform(TargetPlatform.macOS).chromeSurface,
        isNull,
      );
      expect(
        SpbPlatformStyle.forPlatform(
          TargetPlatform.macOS,
          chromeSurface: const Color(0xFFECECEC),
        ).chromeSurface,
        const Color(0xFFECECEC),
      );
    });

    test('chromeBackground / chromeLabel：有系统色时用它，否则回退品牌', () {
      final scheme = SpbTheme.light().colorScheme;
      final brand = SpbPlatformStyle.forPlatform(TargetPlatform.linux);
      expect(brand.chromeBackground(scheme), scheme.surfaceContainerLow);
      expect(brand.chromeLabel(scheme), scheme.onSurfaceVariant);

      final chrome = SpbPlatformStyle.forPlatform(
        TargetPlatform.macOS,
        chromeSurface: const Color(0xFFECECEC),
      );
      expect(chrome.chromeBackground(scheme), const Color(0xFFECECEC));
      expect(
        chrome.chromeLabel(scheme),
        isNot(scheme.onSurfaceVariant),
        reason: '系统外壳色下未选中标签要压深一档（macOS #ECECEC 只有 4.49:1）',
      );
    });

    test('四端典型外壳色下，侧栏文字对比度 ≥ 4.5:1', () {
      // 各平台真实取值（与四端原生实现同源）：
      // macOS windowBackgroundColor / Windows Mica 基色 /
      // Android system_neutral1_50|900 / iOS secondarySystemBackgroundColor。
      const lightChrome = [
        Color(0xFFECECEC),
        Color(0xFFF3F3F3),
        Color(0xFFF7F7F9),
        Color(0xFFF2F2F7),
      ];
      const darkChrome = [
        Color(0xFF1E1E1E),
        Color(0xFF202020),
        Color(0xFF121212),
        Color(0xFF1C1C1E),
      ];
      double ratio(Color a, Color b) {
        final la = a.computeLuminance();
        final lb = b.computeLuminance();
        final hi = la > lb ? la : lb;
        final lo = la > lb ? lb : la;
        return (hi + 0.05) / (lo + 0.05);
      }

      for (final chrome in lightChrome) {
        final scheme = SpbTheme.light().colorScheme;
        final style = SpbPlatformStyle.forPlatform(
          TargetPlatform.macOS,
          chromeSurface: chrome,
        );
        final r = ratio(
          style.chromeLabel(scheme),
          style.chromeBackground(scheme),
        );
        expect(
          r,
          greaterThanOrEqualTo(4.5),
          reason: '亮色外壳 $chrome 上的侧栏标签只有 ${r.toStringAsFixed(2)}:1',
        );
      }
      for (final chrome in darkChrome) {
        final scheme = SpbTheme.dark().colorScheme;
        final style = SpbPlatformStyle.forPlatform(
          TargetPlatform.macOS,
          chromeSurface: chrome,
        );
        final r = ratio(
          style.chromeLabel(scheme),
          style.chromeBackground(scheme),
        );
        expect(
          r,
          greaterThanOrEqualTo(4.5),
          reason: '暗色外壳 $chrome 上的侧栏标签只有 ${r.toStringAsFixed(2)}:1',
        );
      }
    });
  });

  group('SpbPlatformStyle 主题注入', () {
    test('SpbTheme.light/dark 注入扩展，平台取 defaultTargetPlatform', () {
      final theme = SpbTheme.light();
      final style = theme.extension<SpbPlatformStyle>();
      expect(style, isNotNull);
      expect(style!.platformId, SpbPlatformId.of(defaultTargetPlatform));
    });

    test('lightFor/darkFor 按注入平台给样式', () {
      expect(
        SpbTheme.lightFor(TargetPlatform.windows)
            .extension<SpbPlatformStyle>()!
            .platformId,
        SpbPlatformId.windows,
      );
      expect(
        SpbTheme.darkFor(TargetPlatform.linux)
            .extension<SpbPlatformStyle>()!
            .platformId,
        SpbPlatformId.linux,
      );
    });

    test('chromeSurface 进主题：只影响外壳，不改内容表面色板', () {
      final base = SpbTheme.lightFor(TargetPlatform.macOS);
      final withChrome = SpbTheme.lightFor(
        TargetPlatform.macOS,
        chromeSurface: const Color(0xFFECECEC),
      );
      expect(
        withChrome.extension<SpbPlatformStyle>()!.chromeSurface,
        const Color(0xFFECECEC),
      );
      // 内容表面（surface / surfaceContainerLow / card）一个都不动：
      // 色板是 webapp 真源，且对比度守卫只有 1.05–1.08 的余量。
      expect(withChrome.colorScheme.surface, base.colorScheme.surface);
      expect(
        withChrome.colorScheme.surfaceContainerLow,
        base.colorScheme.surfaceContainerLow,
      );
      expect(withChrome.cardTheme.color, base.cardTheme.color);
    });

    test('systemAccent 只改 focusColor，不改品牌主色', () {
      const accent = Color(0xFF1188FF);
      final base = SpbTheme.light();
      final withAccent = SpbTheme.light(systemAccent: accent);
      expect(base.focusColor, base.colorScheme.primary.withValues(alpha: 0.12));
      expect(withAccent.focusColor, accent.withValues(alpha: 0.12));
      expect(withAccent.colorScheme.primary, base.colorScheme.primary);
      expect(withAccent.extension<SpbPlatformStyle>()!.systemAccent, accent);
    });
  });

  group('SpbPlatformStyle.of 与 copyWith / lerp', () {
    testWidgets('主题没有注入扩展时按 ThemeData.platform 兜底', (tester) async {
      late SpbPlatformStyle style;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Builder(
            builder: (context) {
              style = SpbPlatformStyle.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(style.platformId, SpbPlatformId.windows);
    });

    test('copyWith 保留未指定字段', () {
      final base = SpbPlatformStyle.forPlatform(TargetPlatform.macOS);
      final next = base.copyWith(navAffordance: SpbNavAffordance.rail);
      expect(next.navAffordance, SpbNavAffordance.rail);
      expect(next.platformId, base.platformId);
      expect(next.topBarStyle, base.topBarStyle);
      expect(next.shortcutModifier, base.shortcutModifier);
    });

    test('lerp：离散字段在 t<0.5 取 this、≥0.5 取 other；强调色插值', () {
      final a = SpbPlatformStyle.forPlatform(
        TargetPlatform.macOS,
        systemAccent: const Color(0xFF000000),
      );
      final b = SpbPlatformStyle.forPlatform(
        TargetPlatform.windows,
        systemAccent: const Color(0xFFFFFFFF),
      );
      expect(a.lerp(b, 0.25).platformId, SpbPlatformId.macOS);
      expect(a.lerp(b, 0.75).platformId, SpbPlatformId.windows);
      final mid = a.lerp(b, 0.5).systemAccent!;
      expect(mid.r, closeTo(0.5, 0.02));
      expect(mid.a, 1.0);
    });
  });

  group('顶栏几何按平台', () {
    test('桌面顶栏比 M3 AppBar 矮，且不随滚动染色', () {
      final mac = SpbTheme.lightFor(TargetPlatform.macOS).appBarTheme;
      final win = SpbTheme.lightFor(TargetPlatform.windows).appBarTheme;
      final linux = SpbTheme.lightFor(TargetPlatform.linux).appBarTheme;
      expect(mac.toolbarHeight, 52);
      expect(win.toolbarHeight, 48);
      expect(linux.toolbarHeight, 46);
      expect(mac.scrolledUnderElevation, 0);
      expect(win.scrolledUnderElevation, 0);
      expect(linux.scrolledUnderElevation, 0);
      // macOS / GNOME 标题居中，Windows（Fluent）左对齐。
      expect(mac.centerTitle, isTrue);
      expect(linux.centerTitle, isTrue);
      expect(win.centerTitle, isFalse);
    });

    test('移动端保持 M3 默认：56 高、滚动染色保留', () {
      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        final bar = SpbTheme.lightFor(platform).appBarTheme;
        expect(bar.toolbarHeight, isNull, reason: '$platform 用框架默认 56');
        expect(bar.scrolledUnderElevation, 1);
        expect(bar.centerTitle, isFalse);
      }
    });
  });
}
