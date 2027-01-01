import 'package:flutter/material.dart';

/// 平台标识：把 [TargetPlatform] 收成 UI 关心的五类。
///
/// ## 为什么不让调用方直接用 [TargetPlatform] / `dart:io`
///
/// `TargetPlatform` 带 `fuchsia` 这种没有产品形态的值，而 `Platform.isWindows`
/// 来自 `dart:io`、测试里注入不了。本枚举是**唯一**平台判据来源：它由主题
/// 注入的 `ThemeData.platform` 决定（`SpbTheme.lightFor(platform)` 可测），
/// 页面与壳层不再各自读宿主。
enum SpbPlatformId {
  macOS,
  windows,
  linux,
  android,
  iOS;

  /// 把 Flutter 的平台枚举映射为产品关心的五类。
  ///
  /// `fuchsia` 按 Android 处理（Material 形态）——它没有独立的交互语法。
  static SpbPlatformId of(TargetPlatform platform) => switch (platform) {
    TargetPlatform.macOS => macOS,
    TargetPlatform.windows => windows,
    TargetPlatform.linux => linux,
    TargetPlatform.iOS => iOS,
    TargetPlatform.android || TargetPlatform.fuchsia => android,
  };
}

/// Material 3 窗口**宽度**档位。
///
/// ## 与 [SpbBreakpoints] 的关系
///
/// [SpbBreakpoints]（720 / 1000 / 1400）是历史的内容断点，页面布局已按它写死；
/// 本枚举是 Material 3 的窗口尺寸类（600 / 840 / 1200 / 1600），**壳层选
/// 导航形态**用它，两者暂时并存、互不覆盖。
enum SpbWindowSizeClass {
  compact(0),
  medium(600),
  expanded(840),
  large(1200),
  extraLarge(1600);

  const SpbWindowSizeClass(this.minWidth);

  /// 该档位的下界（含）。
  final double minWidth;

  /// 按窗口宽度取档位（边界取「含下界」：恰好 600 是 medium）。
  static SpbWindowSizeClass fromWidth(double width) {
    if (width >= extraLarge.minWidth) return extraLarge;
    if (width >= large.minWidth) return large;
    if (width >= expanded.minWidth) return expanded;
    if (width >= medium.minWidth) return medium;
    return compact;
  }

  /// 是否窄屏（手机竖屏）。
  bool get isCompact => this == compact;

  /// 是否至少达到 [other] 档（用于「≥ expanded 才用侧栏」这类判断）。
  bool isAtLeast(SpbWindowSizeClass other) => index >= other.index;
}

/// Material 3 窗口**高度**档位（横屏手机 / 矮窗）。
enum SpbWindowHeightClass {
  compact(0),
  medium(480),
  expanded(900);

  const SpbWindowHeightClass(this.minHeight);

  /// 该档位的下界（含）。
  final double minHeight;

  /// 按窗口高度取档位。
  static SpbWindowHeightClass fromHeight(double height) {
    if (height >= expanded.minHeight) return expanded;
    if (height >= medium.minHeight) return medium;
    return compact;
  }

  /// 是否矮窗（手机横屏）。
  bool get isCompact => this == compact;
}

/// 导航形态：壳层按窗口宽度 + 平台偏好二选一（见 [SpbPlatformStyle]）。
enum SpbNavAffordance {
  /// 全高侧栏（桌面宽窗）。
  sidebar,

  /// 窄轨（中等宽度）。
  rail,

  /// 抽屉：移动端由边缘手势开启；桌面窄窗也可退回抽屉。
  drawer,
}

/// 顶部栏形态。
enum SpbTopBarStyle {
  /// Material 顶栏（Android）。
  appBar,

  /// 工具栏（macOS：标题 + 控件内嵌标题栏）。
  toolbar,

  /// HeaderBar（GNOME：左/中/右三点对齐）。
  headerBar,

  /// 大标题导航栏（iOS）。
  largeTitle,
}

/// 应用菜单形态。
enum SpbMenuStyle {
  /// 常驻系统菜单栏（macOS）。
  globalMenuBar,

  /// 窗口菜单 + 右键菜单（Windows）。
  windowMenu,

  /// HeaderBar 菜单（GNOME，无全局菜单栏）。
  headerBarMenu,

  /// 页内溢出菜单（移动端）。
  overflow,
}

/// 窗口控制按钮（交通灯 / caption）所在侧。
enum SpbWindowControlsSide { left, right, none }

/// 窗口材质。
enum SpbSurfaceMaterial {
  /// 半透明玻璃（macOS / iOS；降档回退不透明）。
  glass,

  /// Mica / Acrylic（Windows 11）。
  mica,

  /// Adwaita 中性色（GNOME）。
  adwaita,

  /// Material You 动态色（Android 12+）。
  dynamicColor,

  /// 无平台材质（用品牌表面色）。
  none,
}

/// 页面转场类型。
enum SpbPageTransitionKind {
  /// iOS / macOS 的推入转场。
  cupertino,

  /// Windows Fluent（淡入 + 轻微上移）。
  fluent,

  /// GNOME（短促淡入，无位移）。
  gnome,

  /// Android 预测式返回。
  predictiveBack,

  /// 通用短促淡入。
  slide,
}

/// 主修饰键。
enum SpbShortcutModifier {
  /// `Cmd`（macOS / iOS 外接键盘）。
  meta,

  /// `Ctrl`（Windows / Linux / Android）。
  control,
}

/// 平台样式：一组**纯数据**的平台交互语法，作为 `ThemeExtension` 注入。
///
/// ## 为什么要有它
///
/// 「原生感」是平台相对的：同一套内容在 macOS 是侧栏 + 工具栏 + 菜单栏，
/// 在 Windows 是左栏 + 窗口菜单 + Mica，在 GNOME 是 HeaderBar + 侧栏，
/// 在移动端是抽屉 + 平台转场。此前这些判断散落在 `SpbTheme.isDesktopPlatform`
/// 与各页 `if` 里，加一个平台就要翻一遍页面。
///
/// 本类只回答「这个平台**偏好**什么」，不写分支逻辑、不持有 Widget：
/// - 壳层读 [navAffordance] / [topBarStyle] / [menuStyle]；
/// - 滚动/光标读 [scrollbarsAlwaysVisible] / [pointerCursorOnRows]；
/// - 菜单/快捷键读 [contextMenuOnSecondaryTap] / [shortcutModifier]；
/// - 视觉读 [surfaceMaterial] / [systemAccent]。
///
/// ## 与「共享 vs 分叉」的关系
///
/// 共享的是内容组件与信息架构；分叉的是本类描述的**外壳语法**。不要为了
/// 「统一」把 macOS 的侧栏/菜单栏搬到 Windows，也不要反过来。
@immutable
class SpbPlatformStyle extends ThemeExtension<SpbPlatformStyle> {
  const SpbPlatformStyle({
    required this.platformId,
    required this.navAffordance,
    required this.topBarStyle,
    required this.menuStyle,
    required this.windowControlsSide,
    required this.surfaceMaterial,
    required this.pageTransition,
    required this.scrollbarsAlwaysVisible,
    required this.pointerCursorOnRows,
    required this.contextMenuOnSecondaryTap,
    required this.shortcutModifier,
    this.systemAccent,
    this.chromeSurface,
  });

  final SpbPlatformId platformId;

  /// 宽窗（≥ expanded）下偏好的导航形态；窄窗一律退回抽屉。
  final SpbNavAffordance navAffordance;

  final SpbTopBarStyle topBarStyle;
  final SpbMenuStyle menuStyle;
  final SpbWindowControlsSide windowControlsSide;
  final SpbSurfaceMaterial surfaceMaterial;
  final SpbPageTransitionKind pageTransition;

  /// 桌面滚动条是否常驻可见、可拖。
  final bool scrollbarsAlwaysVisible;

  /// 可点列表行是否改成手型光标。
  ///
  /// 原生列表行**不**改光标（手型是 web 惯例），故各平台当前都是 false；
  /// 字段保留给将来需要显式开启的场景（例如文档内链接）。
  final bool pointerCursorOnRows;

  /// 右键是否弹上下文菜单（桌面 true；移动端用长按）。
  final bool contextMenuOnSecondaryTap;

  /// 主修饰键（`Cmd` / `Ctrl`）。
  final SpbShortcutModifier shortcutModifier;

  /// 系统强调色（ARGB）。null = 未读到 / 平台不提供，回退品牌主色。
  final Color? systemAccent;

  /// 平台**外壳**表面色（窗口/侧栏底）。null = 未读到，回退品牌
  /// `surfaceContainerLow`。
  ///
  /// 只用于外壳（[SpbSidebar] / 移动抽屉），**不**碰内容表面：色板是 webapp
  /// 真源，且 `surface_contrast_test` 守卫的 tonal 差只有 1.05–1.08，动态中性
  /// 色阶不保证满足。详见 `docs/design-decisions/platform-style.md` 的
  /// 「表面/中性色（P5）的取舍」。
  final Color? chromeSurface;

  /// 外壳底色：系统外壳色优先，读不到回退品牌表面色。
  Color chromeBackground(ColorScheme scheme) =>
      chromeSurface ?? scheme.surfaceContainerLow;

  /// 外壳上的次要文字色（未选中导航项）。
  ///
  /// 有系统外壳色时要压深一档：macOS 浅色 `windowBackgroundColor`(#ECECEC)
  /// 与品牌 `onSurfaceVariant`(#547078) 只有 4.49:1，差一点跌破 AA 4.5。
  /// 压深 40% 后 7.27:1，仍明显浅于 `onSurface`（层次不变）。
  Color chromeLabel(ColorScheme scheme) => chromeSurface == null
      ? scheme.onSurfaceVariant
      : (Color.lerp(scheme.onSurfaceVariant, scheme.onSurface, 0.4) ??
            scheme.onSurface);

  /// 按平台取默认样式矩阵。
  ///
  /// [systemAccent] 由装配层从平台通道读入（见 `SpbSystemAppearance`）；
  /// 读不到传 null。
  static SpbPlatformStyle forPlatform(
    TargetPlatform platform, {
    Color? systemAccent,
    Color? chromeSurface,
  }) => switch (SpbPlatformId.of(platform)) {
    SpbPlatformId.macOS => SpbPlatformStyle(
      platformId: SpbPlatformId.macOS,
      navAffordance: SpbNavAffordance.sidebar,
      topBarStyle: SpbTopBarStyle.toolbar,
      menuStyle: SpbMenuStyle.globalMenuBar,
      windowControlsSide: SpbWindowControlsSide.left,
      surfaceMaterial: SpbSurfaceMaterial.glass,
      pageTransition: SpbPageTransitionKind.cupertino,
      scrollbarsAlwaysVisible: true,
      pointerCursorOnRows: false,
      contextMenuOnSecondaryTap: true,
      shortcutModifier: SpbShortcutModifier.meta,
      systemAccent: systemAccent,
      chromeSurface: chromeSurface,
    ),
    SpbPlatformId.windows => SpbPlatformStyle(
      platformId: SpbPlatformId.windows,
      navAffordance: SpbNavAffordance.sidebar,
      topBarStyle: SpbTopBarStyle.toolbar,
      menuStyle: SpbMenuStyle.windowMenu,
      windowControlsSide: SpbWindowControlsSide.right,
      surfaceMaterial: SpbSurfaceMaterial.mica,
      pageTransition: SpbPageTransitionKind.fluent,
      scrollbarsAlwaysVisible: true,
      pointerCursorOnRows: false,
      contextMenuOnSecondaryTap: true,
      shortcutModifier: SpbShortcutModifier.control,
      systemAccent: systemAccent,
      chromeSurface: chromeSurface,
    ),
    SpbPlatformId.linux => SpbPlatformStyle(
      platformId: SpbPlatformId.linux,
      navAffordance: SpbNavAffordance.sidebar,
      topBarStyle: SpbTopBarStyle.headerBar,
      menuStyle: SpbMenuStyle.headerBarMenu,
      windowControlsSide: SpbWindowControlsSide.right,
      surfaceMaterial: SpbSurfaceMaterial.adwaita,
      pageTransition: SpbPageTransitionKind.gnome,
      scrollbarsAlwaysVisible: true,
      pointerCursorOnRows: false,
      contextMenuOnSecondaryTap: true,
      shortcutModifier: SpbShortcutModifier.control,
      systemAccent: systemAccent,
      chromeSurface: chromeSurface,
    ),
    // 移动端导航统一用抽屉（侧边栏），由边缘手势开启——个人助理等页面
    // 入口多，底部标签栏放不下。
    SpbPlatformId.android => SpbPlatformStyle(
      platformId: SpbPlatformId.android,
      navAffordance: SpbNavAffordance.drawer,
      topBarStyle: SpbTopBarStyle.appBar,
      menuStyle: SpbMenuStyle.overflow,
      windowControlsSide: SpbWindowControlsSide.none,
      surfaceMaterial: SpbSurfaceMaterial.dynamicColor,
      pageTransition: SpbPageTransitionKind.predictiveBack,
      scrollbarsAlwaysVisible: false,
      pointerCursorOnRows: false,
      contextMenuOnSecondaryTap: false,
      shortcutModifier: SpbShortcutModifier.control,
      systemAccent: systemAccent,
      chromeSurface: chromeSurface,
    ),
    SpbPlatformId.iOS => SpbPlatformStyle(
      platformId: SpbPlatformId.iOS,
      navAffordance: SpbNavAffordance.drawer,
      topBarStyle: SpbTopBarStyle.largeTitle,
      menuStyle: SpbMenuStyle.overflow,
      windowControlsSide: SpbWindowControlsSide.none,
      surfaceMaterial: SpbSurfaceMaterial.glass,
      pageTransition: SpbPageTransitionKind.cupertino,
      scrollbarsAlwaysVisible: false,
      pointerCursorOnRows: false,
      contextMenuOnSecondaryTap: false,
      shortcutModifier: SpbShortcutModifier.meta,
      systemAccent: systemAccent,
      chromeSurface: chromeSurface,
    ),
  };

  /// 从当前主题取平台样式；主题没有注入时按 `ThemeData.platform` 兜底。
  ///
  /// 兜底保证裸 `MaterialApp`（测试、故事页）不会因为缺扩展而抛异常。
  static SpbPlatformStyle of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<SpbPlatformStyle>() ?? forPlatform(theme.platform);
  }

  @override
  SpbPlatformStyle copyWith({
    SpbPlatformId? platformId,
    SpbNavAffordance? navAffordance,
    SpbTopBarStyle? topBarStyle,
    SpbMenuStyle? menuStyle,
    SpbWindowControlsSide? windowControlsSide,
    SpbSurfaceMaterial? surfaceMaterial,
    SpbPageTransitionKind? pageTransition,
    bool? scrollbarsAlwaysVisible,
    bool? pointerCursorOnRows,
    bool? contextMenuOnSecondaryTap,
    SpbShortcutModifier? shortcutModifier,
    Color? systemAccent,
    Color? chromeSurface,
  }) => SpbPlatformStyle(
    platformId: platformId ?? this.platformId,
    navAffordance: navAffordance ?? this.navAffordance,
    topBarStyle: topBarStyle ?? this.topBarStyle,
    menuStyle: menuStyle ?? this.menuStyle,
    windowControlsSide: windowControlsSide ?? this.windowControlsSide,
    surfaceMaterial: surfaceMaterial ?? this.surfaceMaterial,
    pageTransition: pageTransition ?? this.pageTransition,
    scrollbarsAlwaysVisible:
        scrollbarsAlwaysVisible ?? this.scrollbarsAlwaysVisible,
    pointerCursorOnRows: pointerCursorOnRows ?? this.pointerCursorOnRows,
    contextMenuOnSecondaryTap:
        contextMenuOnSecondaryTap ?? this.contextMenuOnSecondaryTap,
    shortcutModifier: shortcutModifier ?? this.shortcutModifier,
    systemAccent: systemAccent ?? this.systemAccent,
    chromeSurface: chromeSurface ?? this.chromeSurface,
  );

  /// 离散字段不做插值（中途切换平台没有意义）；强调色按线性插值。
  @override
  SpbPlatformStyle lerp(
    covariant ThemeExtension<SpbPlatformStyle>? other,
    double t,
  ) {
    if (other is! SpbPlatformStyle) return this;
    if (t < 0.5) return this;
    return other.copyWith(
      systemAccent: Color.lerp(systemAccent, other.systemAccent, t),
      chromeSurface: Color.lerp(chromeSurface, other.chromeSurface, t),
    );
  }
}
