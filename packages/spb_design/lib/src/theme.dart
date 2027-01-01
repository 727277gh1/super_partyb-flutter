import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'brand_colors.dart';
import 'fonts.dart';
import 'platform_style.dart';
import 'status_colors.dart';
import 'tokens.dart';
import 'type.dart';
import 'webapp_palette.dart';

/// 应用主题。
///
/// ## 色彩真源：webapp 的 `globals.css`
///
/// 明暗两套色值全部来自 [SpbWebappPalette]（由
/// `tools/sync_webapp_colors.sh` 从 webapp 的 `:root` / `.dark` 生成），
/// **不用 `ColorScheme.fromSeed`**：它按 tonal palette 重算一切，`fidelity`
/// 也只保证 container 尽量保留种子，`scheme.primary` 并不等于 webapp 的
/// `--primary`。旧版本用的是过期种子 `#5B6ABF`（注释「取自 webapp 的
/// accent」）——那是旧 webapp 的蓝紫，与 webapp 现品牌色墨青
/// `hsl(189 100% 24%)`、logo 蓝 `#1a5cd7` 三套并存（logo 底色现已并入
/// `--primary`）。
///
/// 改色流程：改 webapp 样式 → `bash tools/sync_webapp_colors.sh` →
/// 跑 `packages/spb_design` 测试与 golden。漂移由
/// `packages/spb_design/test/webapp_palette_test.dart` 守卫。
///
/// M3 没有槽位的语义色（`highlight` / `reasoning` / `ai-agent` / 三级文字 /
/// 图表色 / 遮罩）走 [SpbBrandColors]，状态色走 [SpbStatusColors]。
///
/// ## 字体：显式指定 CJK 字体（不依赖引擎隐式回退）
///
/// 见 [SpbFonts] 的文档——这是 2026-10 修的一个**真实字形缺陷**。
///
/// ## 组件主题覆盖
///
/// 除了页面直接用到的组件主题，本类还覆盖了 BottomSheet / Switch / Checkbox /
/// Radio / Slider / SegmentedButton / Menu（MenuAnchor 与 PopupMenuButton 两套）/
/// ExpansionTile 与页面切换动效。判据与 同一条：**主题一次生效，页面
/// 不再各自 `copyWith`**。
///
/// ⚠️ `navigationRailTheme` / `navigationBarTheme` / `searchBarTheme` **有意不设**：
/// 本仓当前没有任何 `NavigationRail` / `NavigationBar` / `SearchBar` 实例（`≡` 菜单
/// 与桌面侧栏是自绘组件）。没有调用方的主题只是死配置，等页面真的采用这些
/// 组件时再补——那时才有真实宿主可以验证。
class SpbTheme {
  const SpbTheme._();

  /// 当前亮度的 webapp 真源调色板。
  static SpbWebappPalette _palette(Brightness brightness) =>
      brightness == Brightness.dark
      ? SpbWebappPalette.dark
      : SpbWebappPalette.light;

  /// 显式映射 M3 角色到 webapp 语义（不用 `fromSeed`，见类文档）。
  ///
  /// | M3 角色 | webapp 变量 |
  /// |---|---|
  /// | `primary` / `onPrimary` | `--primary` / `--primary-foreground` |
  /// | `secondary` / `onSecondary` | `--muted-foreground` / `--background` |
  /// | `secondaryContainer` / `onSecondaryContainer` | `--secondary` / `--foreground` |
  /// | `tertiary` / `onTertiary` | 派生的可读 highlight / `--highlight-foreground` |
  /// | `tertiaryContainer` / `onTertiaryContainer` | 派生 highlightContainer / 派生 onHighlightContainer |
  /// | `error` / `onError` | `--destructive` / `--destructive-foreground` |
  /// | `surface` / `onSurface` | `--background` / `--foreground` |
  /// | `onSurfaceVariant` | `--muted-foreground` |
  /// | `outline` / `outlineVariant` | `--input` / `--border` |
  /// | `surfaceContainerLowest` | `--surface-sunken` |
  /// | `surfaceContainerLow` | `--muted` |
  /// | `surfaceContainer` / `surfaceContainerHigh` | `--card` |
  /// | `surfaceContainerHighest` | `--secondary` |
  /// | `inverseSurface` / `onInverseSurface` | `--foreground` / `--background` |
  /// | `scrim` | `--scrim` |
  ///
  /// `*Container` / `on*Container` 是 webapp 没有的 M3 角色，由生成脚本
  /// 从 `background` 与语义色按 alpha 混合派生（light 0.08 / dark 0.18）。
  static ColorScheme _colorScheme(Brightness brightness) {
    final p = _palette(brightness);
    final opposite = _palette(
      brightness == Brightness.dark ? Brightness.light : Brightness.dark,
    );
    return ColorScheme(
      brightness: brightness,
      primary: p.primary,
      onPrimary: p.primaryForeground,
      primaryContainer: p.primaryContainer,
      onPrimaryContainer: p.onPrimaryContainer,
      secondary: p.mutedForeground,
      onSecondary: p.background,
      secondaryContainer: p.secondaryContainer,
      onSecondaryContainer: p.onSecondaryContainer,
      tertiary: p.tertiary,
      onTertiary: p.onTertiary,
      tertiaryContainer: p.highlightContainer,
      onTertiaryContainer: p.onHighlightContainer,
      error: p.destructive,
      onError: p.destructiveForeground,
      errorContainer: p.errorContainer,
      onErrorContainer: p.onErrorContainer,
      surface: p.background,
      onSurface: p.foreground,
      onSurfaceVariant: p.mutedForeground,
      surfaceDim: p.background,
      surfaceBright: p.card,
      surfaceContainerLowest: p.surfaceSunken,
      surfaceContainerLow: p.muted,
      surfaceContainer: p.card,
      surfaceContainerHigh: p.card,
      surfaceContainerHighest: p.secondary,
      outline: p.input,
      outlineVariant: p.border,
      shadow: const Color(0xFF000000),
      scrim: p.scrim,
      inverseSurface: p.foreground,
      onInverseSurface: p.background,
      inversePrimary: opposite.primary,
      surfaceTint: p.primary,
    );
  }

  /// 按亮度构建主题。
  ///
  /// [systemAccent] 是装配层从平台通道读到的系统强调色（读不到传 null）；
  /// 它只影响焦点/选区类语义，不覆盖品牌主色。
  ///
  /// [chromeSurface] 是平台外壳表面色（见 `SpbSystemAppearance.chrome`）：
  /// 只用于侧栏/抽屉底，读不到传 null（回退品牌表面色，逐像素不变）。
  static ThemeData light({Color? systemAccent, Color? chromeSurface}) => _build(
    Brightness.light,
    systemAccent: systemAccent,
    chromeSurface: chromeSurface,
  );
  static ThemeData dark({Color? systemAccent, Color? chromeSurface}) => _build(
    Brightness.dark,
    systemAccent: systemAccent,
    chromeSurface: chromeSurface,
  );

  /// 按平台构建主题（测试用；生产走 [light] / [dark]，平台取
  /// `defaultTargetPlatform`）。
  @visibleForTesting
  static ThemeData lightFor(
    TargetPlatform platform, {
    Color? systemAccent,
    Color? chromeSurface,
  }) => _build(
    Brightness.light,
    platform: platform,
    systemAccent: systemAccent,
    chromeSurface: chromeSurface,
  );

  @visibleForTesting
  static ThemeData darkFor(
    TargetPlatform platform, {
    Color? systemAccent,
    Color? chromeSurface,
  }) => _build(
    Brightness.dark,
    platform: platform,
    systemAccent: systemAccent,
    chromeSurface: chromeSurface,
  );

  /// 当前主题是否为**桌面端**（与 [ThemeData.visualDensity] 的分支同源）。
  ///
  /// ## 为什么读主题而不是 `dart:io` / `SpbEnv`
  ///
  /// 平台由**装配层**注入（`SpbTheme.lightFor(TargetPlatform.linux)` 可测），
  /// 而 `flutter test` 里 `defaultTargetPlatform` 恒为 android（的同一
  /// 判据）。若改读真实宿主（测试机是 linux），「桌面专属入口」会出现在**移动
  /// 端用例**里，而任何断言都不会因此变红——这正是「多端差异靠人记得」的
  /// 老问题。
  ///
  /// 用途：只在**本端真的具备该能力**时才渲染入口（例如桌面端的「刷新」
  /// 按钮——鼠标滚轮拖不出 `RefreshIndicator` 需要的 overscroll）。
  static bool isDesktopPlatform(BuildContext context) =>
      isDesktopTheme(Theme.of(context));

  /// [isDesktopPlatform] 的 `ThemeData` 版本（手里只有 `ThemeData`、没有
  /// `BuildContext` 的布局函数用）。
  static bool isDesktopTheme(ThemeData theme) => switch (theme.platform) {
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux => true,
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => false,
  };

  static ThemeData _build(
    Brightness brightness, {
    TargetPlatform? platform,
    Color? systemAccent,
    Color? chromeSurface,
  }) {
    final target = platform ?? defaultTargetPlatform;
    final scheme = _colorScheme(brightness);

    // 显式指定 CJK 字体，**不要**依赖引擎在 `Segoe UI` 缺字后的隐式回退。
    //
    // WHY 必须显式：`ThemeData(fontFamily: null)` 时 Flutter 按平台选
    // `Typography.material2021` 里写死的字体名——Windows 是 `Segoe UI`，
    // 纯拉丁字体。中文只能靠引擎的 last-resort 回退，那个字体**不可控也不可测**
    // （取决于目标机器装了什么），字形可能来自日文/繁体字体，甚至出现
    // 「门」被画成「框 + 正中一根竖」这类畸形字形。
    final fontFamily = SpbFonts.sansFor(target);
    final fallback = SpbFonts.sansFallbackFor(target);

    // 密度按平台分支：桌面端鼠标操作无「手指拍击」误差，控件密度
    // 高（一屏更多内容）；移动端触控需要 ≥48dp 的目标，standard 才能达标。
    // 测试环境（defaultTargetPlatform == android）自动落移动端分支。
    final desktop = switch (target) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };
    final density = desktop ? VisualDensity.compact : VisualDensity.standard;
    // M3 字号几何（titleSmall = 14/w500）。ThemeData 的 textTheme 在构造后
    // fontSize 为 null（几何由 Theme.of 经 localize 合并），拿不到现成样式，
    // 故直接从 typography 取几何主题（与 localize 用的同源）。
    //
    // ⚠️ 取的是**校正过 CJK 度量**的副本，不是 `Typography.material2021(...)`
    // 的原始几何——见 [_cjkTypography]。校正必须发生在这条 localize 链的源头上，
    // 否则 `Theme.of` 合并回来的还是拉丁参数。
    //
    // ⚠️ `platform` 用 `defaultTargetPlatform` 而不是本方法注入的 [target]：
    // `Typography` 除了几何还携带**平台字体回退链**（Linux 是
    // `blackHelsinki` 的 Ubuntu/Adwaita/Cantarell…）。测试环境
    // `defaultTargetPlatform == android`，若按 [target] 取 linux 的
    // `blackHelsinki`，golden 会在本机渲染出与 CI 不同的字形
    // （`fonts_test.dart` 有一条专门钉住这件事）。生产端两者相同。
    final typography = _cjkTypography(
      Typography.material2021(
        platform: defaultTargetPlatform,
        colorScheme: scheme,
      ),
      // 正文差一档：移动端触屏阅读距离更近、手指遮挡更多，正文比
      // 桌面大一号（14 → 15）。**只动正文**，不动元数据（12 是下界）与
      // 块标题（16）——层次顺序由 `tokens_test.dart` 钉住。
      mobile: !desktop,
    );
    final m3Geometry = typography.englishLike;
    final platformStyle = SpbPlatformStyle.forPlatform(
      target,
      systemAccent: systemAccent,
      chromeSurface: chromeSurface,
    );
    // 顶栏几何按平台：桌面工具栏比 M3 AppBar（56）矮、桌面标题居中（Windows
    // 除外，Fluent 标题左对齐），且桌面**没有**「滚到内容下面时顶栏染色」
    // （`scrolledUnderElevation`）——那是 M3 的语言，在 macOS/Windows/GNOME 上
    // 看起来像一条会突然出现的分隔带。移动端保持 M3 默认。
    final (
      double? topBarHeight,
      bool centerTitle,
    ) = switch (platformStyle.platformId) {
      SpbPlatformId.macOS => (52.0, true),
      SpbPlatformId.windows => (48.0, false),
      SpbPlatformId.linux => (46.0, true),
      _ => (null, false),
    };
    final buttonStyle = ButtonStyle(
      shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: SpbRadius.inputAll),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: SpbSpacing.md,
          vertical: SpbSpacing.sm,
        ),
      ),
      // 按钮文字钉在 `SpbType.label`（labelLarge 14/w500）：
      // 页面里手写的控件标签与本主题的按钮不会漂成两套。
      textStyle: WidgetStatePropertyAll(SpbType.label(m3Geometry)),
      animationDuration: SpbDuration.fast,
    );

    return ThemeData(
      useMaterial3: true,
      // 状态语义色（success / warning / info）——M3 的 `ColorScheme` 没有
      // success 角色，见 [SpbStatusColors] 类文档。
      extensions: <ThemeExtension<dynamic>>[
        brightness == Brightness.dark
            ? SpbStatusColors.dark
            : SpbStatusColors.light,
        brightness == Brightness.dark
            ? SpbBrandColors.dark
            : SpbBrandColors.light,
        platformStyle,
      ],
      // 把**注入的**平台写回主题（否则恒为 `defaultTargetPlatform`）。
      //
      // 不写会有一个假绿：测试里 `lightFor(TargetPlatform.linux)` 只改密度/字体，
      // 而 `Theme.of(context).platform` 仍是 android——于是所有「桌面端专属入口」
      // 的 widget 用例都测不到，且**不会红**（生产不受影响，因为生产注入的
      // [target] 就是 `defaultTargetPlatform`）。`SpbTheme.isDesktopPlatform`
      // 依赖这里。
      platform: target,
      colorScheme: scheme,
      typography: typography,
      fontFamily: fontFamily,
      fontFamilyFallback: fallback,
      // 桌面端：控件密度略高，一屏能放更多内容（移动端 standard，见上）。
      visualDensity: density,
      // 交互叠色：中性 hover/pressed 叠色与 `SpbPressable` 的 hover
      // 取值一致（`onSurface` 8%），让 ListTile / IconButton 这类走框架默认
      // overlay 的控件与自绘表面看起来是同一套反馈。
      hoverColor: scheme.onSurface.withValues(alpha: 0.08),
      highlightColor: scheme.onSurface.withValues(alpha: 0.08),
      // 焦点环/选区：有系统强调色时优先用它，读不到回退品牌主色。
      focusColor: (systemAccent ?? scheme.primary).withValues(alpha: 0.12),
      splashColor: scheme.primary.withValues(alpha: 0.12),
      // 桌面端用 M2 的 InkRipple 替代 M3 的 InkSparkle：闪光是为触屏点按设计的，
      // 鼠标单击时显得花哨，且会叠在 SpbPressable 已有的 hover 底色上。
      // 移动端留 null（沿用 M3 默认）。
      splashFactory: desktop ? InkRipple.splashFactory : null,
      appBarTheme: AppBarTheme(
        centerTitle: centerTitle,
        toolbarHeight: topBarHeight,
        elevation: 0,
        scrolledUnderElevation: desktop ? 0 : 1,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        // 页面标题走 `SpbType.pageTitle`：不设时标题吃 M3 原始
        // `titleLarge`——既未经 CJK 校正，也不受令牌层次约束。
        // 构造期拿不到 `Theme.of`，故直接从同一套 `m3Geometry` 取（同
        // `listTileTheme.titleTextStyle` 的取法），不漂移。
        titleTextStyle: SpbType.pageTitle(m3Geometry)
            ?.copyWith(color: scheme.onSurface),
      ),
      // ：卡片从「零 elevation + 1px 描边」改成「分层 + 轻投影」——
      // 描边是表单/表格的语言，投影才是「卡片浮起」的语言（见 `SpbSurface`）。
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLow,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(borderRadius: SpbRadius.cardAll),
        margin: EdgeInsets.zero,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        selectedColor: scheme.secondaryContainer,
        disabledColor: scheme.onSurface.withValues(alpha: 0.12),
        checkmarkColor: scheme.onSecondaryContainer,
        labelStyle: m3Geometry.labelLarge?.copyWith(color: scheme.onSurface),
        secondaryLabelStyle: m3Geometry.labelLarge?.copyWith(
          color: scheme.onSecondaryContainer,
        ),
        labelPadding: const EdgeInsets.symmetric(horizontal: SpbSpacing.sm),
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.xs,
          vertical: SpbSpacing.xxs,
        ),
        // 细线守卫豁免：chip 是可点控件，轮廓是它的边界（SC 1.4.11），不弱化。
        side: BorderSide(color: scheme.outlineVariant),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SpbRadius.pill),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerHigh,
        // 浮层用真阴影（不是描边）：elevation 走框架内置阴影，shadowColor
        // 换成品牌阴影色，并关掉 M3 的 surfaceTint 染色。
        elevation: 8,
        shadowColor: scheme.shadow.withValues(
          alpha: scheme.brightness == Brightness.light ? 0.14 : 0.55,
        ),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SpbRadius.lg),
        ),
        titleTextStyle: m3Geometry.titleLarge?.copyWith(
          color: scheme.onSurface,
        ),
        contentTextStyle: m3Geometry.bodyMedium?.copyWith(
          color: scheme.onSurface,
        ),
        actionsPadding: const EdgeInsets.fromLTRB(
          SpbSpacing.md,
          0,
          SpbSpacing.md,
          SpbSpacing.md,
        ),
        insetPadding: const EdgeInsets.all(SpbSpacing.xl),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: m3Geometry.bodyMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
        actionTextColor: scheme.inversePrimary,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SpbRadius.md),
        ),
        behavior: SnackBarBehavior.floating,
        insetPadding: const EdgeInsets.all(SpbSpacing.md),
      ),
      tooltipTheme: TooltipThemeData(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.sm,
          vertical: SpbSpacing.xs,
        ),
        margin: const EdgeInsets.all(SpbSpacing.xs),
        preferBelow: false,
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(SpbRadius.sm),
        ),
        textStyle: m3Geometry.labelMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
        waitDuration: SpbDuration.slow,
        showDuration: SpbDuration.copyFeedback,
        exitDuration: SpbDuration.fast,
      ),
      tabBarTheme: TabBarThemeData(
        indicatorColor: scheme.primary,
        indicatorSize: TabBarIndicatorSize.tab,
        dividerColor: SpbLine.hairline(scheme),
        dividerHeight: 1,
        labelColor: scheme.primary,
        labelPadding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
        unselectedLabelColor: scheme.onSurfaceVariant,
        splashBorderRadius: SpbRadius.cardAll,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbVisibility: const WidgetStatePropertyAll(false),
        thickness: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.dragged)
              ? SpbSpacing.sm
              : SpbSpacing.xs;
        }),
        radius: const Radius.circular(SpbRadius.pill),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          final alpha =
              states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.dragged)
              ? 0.72
              : 0.48;
          return scheme.onSurfaceVariant.withValues(alpha: alpha);
        }),
      ),
      filledButtonTheme: FilledButtonThemeData(style: buttonStyle),
      textButtonTheme: TextButtonThemeData(style: buttonStyle),
      outlinedButtonTheme: OutlinedButtonThemeData(style: buttonStyle),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.surfaceContainerHighest,
        linearMinHeight: SpbSpacing.xs,
        circularTrackColor: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(SpbRadius.sm),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        isDense: true,
        border: OutlineInputBorder(borderRadius: SpbRadius.inputAll),
        contentPadding: EdgeInsets.symmetric(
          horizontal: SpbSpacing.md,
          vertical: SpbSpacing.sm,
        ),
      ),
      // ⚠️ 不设 `dense: true`：M3 下它把标题硬压到 13px 且发生在
      // 显式 style **之后**的 copyWith（list_tile.dart:925）——连页面显式
      // 指定 bodyMedium(14) 都会被覆盖，官方也明确不建议（list_tile.dart:501）。
      // 桌面端的紧凑诉求改由 ListTile 级 visualDensity + 显式标题样式承担。
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
        // 只对 ListTile 补密度（行高 -8px），不碰字号——标题字号由下面
        // titleTextStyle 显式钉在 titleSmall(14)：裸 M3 默认是 bodyLarge(16)，
        // 对中文列表行偏大；显式声明后不再有「以为 14 实际 13」的落差。
        visualDensity: desktop ? VisualDensity.compact : null,
        // 桌面端行高再收紧到 44：compact 密度给的是 48，鼠标操作
        // 不需要触屏的 48dp 命中区，44 一屏能多放两行（桌面屏高有限）。
        // 移动端保持 null（48+，触屏命中区不能压）。
        minTileHeight: desktop ? SpbListDensity.desktopRowHeight : null,
        titleTextStyle: desktop
            ? m3Geometry.titleSmall?.copyWith(color: scheme.onSurface)
            : null,
      ),
      dividerTheme: DividerThemeData(
        space: 1,
        thickness: 1,
        color: SpbLine.hairline(scheme),
      ),
      // ── 组件主题补全─────────────────────────────────────────
      // 以下组件在 `spb_features` 里都有真实调用方，此前吃的是裸 M3 默认值：
      // 同一套颜色令牌下，裸默认值会带出自己的 elevation / 圆角 / 表面色，
      // 与 Card 的「零 elevation + 1px outlineVariant」不是一套语言。
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        modalBackgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(SpbRadius.lg),
          ),
        ),
        // 3 处调用方已显式传 `showDragHandle: true`；提为主题默认让其余 4 处
        // 的底部弹层也有同样的可拖拽提示（移动端 sheet 的标准抓手）。
        showDragHandle: true,
        // 细线守卫豁免：底部弹层的抓手是可拖拽提示，弱化就看不见了。
        dragHandleColor: scheme.outlineVariant,
        dragHandleSize: const Size(SpbSpacing.xxl, SpbSpacing.xs),
        clipBehavior: Clip.antiAlias,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          return states.contains(WidgetState.selected)
              ? scheme.onPrimary
              : scheme.outline;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.12);
          }
          return states.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.surfaceContainerHighest;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled) ||
              states.contains(WidgetState.selected)) {
            return Colors.transparent;
          }
          return scheme.outline;
        }),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.12);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return scheme.primary.withValues(alpha: 0.08);
          }
          return null;
        }),
        materialTapTargetSize: desktop
            ? MaterialTapTargetSize.shrinkWrap
            : null,
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return states.contains(WidgetState.selected)
                ? scheme.onSurface.withValues(alpha: 0.38)
                : Colors.transparent;
          }
          return states.contains(WidgetState.selected)
              ? scheme.primary
              : Colors.transparent;
        }),
        checkColor: WidgetStatePropertyAll(scheme.onPrimary),
        // 控件边界走 `outline`（对卡片底 ≥ 3:1，见 surface_contrast_test）。
        side: BorderSide(color: scheme.outline, width: 1.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SpbRadius.xs),
        ),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.12);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return scheme.primary.withValues(alpha: 0.08);
          }
          return null;
        }),
        materialTapTargetSize: desktop
            ? MaterialTapTargetSize.shrinkWrap
            : null,
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.38);
          }
          return states.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.outline;
        }),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.12);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return scheme.primary.withValues(alpha: 0.08);
          }
          return null;
        }),
        materialTapTargetSize: desktop
            ? MaterialTapTargetSize.shrinkWrap
            : null,
      ),
      sliderTheme: SliderThemeData(
        trackHeight: SpbSpacing.xs,
        activeTrackColor: scheme.primary,
        inactiveTrackColor: scheme.surfaceContainerHighest,
        thumbColor: scheme.primary,
        overlayColor: scheme.primary.withValues(alpha: 0.12),
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: SpbSpacing.sm,
        ),
        valueIndicatorColor: scheme.inverseSurface,
        valueIndicatorTextStyle: m3Geometry.labelMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
        disabledActiveTrackColor: scheme.onSurface.withValues(alpha: 0.38),
        disabledInactiveTrackColor: scheme.onSurface.withValues(alpha: 0.12),
        disabledThumbColor: scheme.onSurface.withValues(alpha: 0.38),
      ),
      // SegmentedButton 的整条外框由 `style.shape` 决定（内部再按段切分），
      // 故用与输入框/按钮同一档的圆角，而不是 M3 默认的 StadiumBorder。
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: SpbRadius.inputAll),
          ),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(
              horizontal: SpbSpacing.md,
              vertical: SpbSpacing.sm,
            ),
          ),
          textStyle: WidgetStatePropertyAll(m3Geometry.labelLarge),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.selected)
                ? scheme.secondaryContainer
                : Colors.transparent;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: 0.38);
            }
            return states.contains(WidgetState.selected)
                ? scheme.onSecondaryContainer
                : scheme.onSurface;
          }),
          // 细线守卫豁免：分段按钮是可点控件，轮廓是它的边界（SC 1.4.11）。
          side: WidgetStatePropertyAll(
            BorderSide(color: scheme.outlineVariant),
          ),
          animationDuration: SpbDuration.fast,
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
          shadowColor: WidgetStatePropertyAll(
            scheme.shadow.withValues(
              alpha: scheme.brightness == Brightness.light ? 0.14 : 0.55,
            ),
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          // 菜单是浮层：用阴影而不是描边。
          elevation: const WidgetStatePropertyAll(8),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(SpbRadius.md),
            ),
          ),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(vertical: SpbSpacing.xs),
          ),
          visualDensity: desktop ? VisualDensity.compact : null,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shadowColor: scheme.shadow.withValues(
          alpha: scheme.brightness == Brightness.light ? 0.14 : 0.55,
        ),
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SpbRadius.md),
        ),
        menuPadding: const EdgeInsets.symmetric(vertical: SpbSpacing.xs),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final disabled = states.contains(WidgetState.disabled);
          return m3Geometry.labelLarge?.copyWith(
            color: disabled
                ? scheme.onSurface.withValues(alpha: 0.38)
                : scheme.onSurface,
          );
        }),
      ),
      // ExpansionTile 默认展开时画上下两条分隔线、并带自己的表面色——
      // 25 处调用方基本都在 Card 里，两条线会与卡片描边叠成双线。
      expansionTileTheme: ExpansionTileThemeData(
        backgroundColor: Colors.transparent,
        collapsedBackgroundColor: Colors.transparent,
        textColor: scheme.onSurface,
        collapsedTextColor: scheme.onSurface,
        iconColor: scheme.onSurfaceVariant,
        collapsedIconColor: scheme.onSurfaceVariant,
        tilePadding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
        childrenPadding: const EdgeInsets.fromLTRB(
          SpbSpacing.md,
          0,
          SpbSpacing.md,
          SpbSpacing.md,
        ),
        shape: const Border(),
        collapsedShape: const Border(),
        expansionAnimationStyle: const AnimationStyle(
          duration: SpbDuration.fast,
          reverseDuration: SpbDuration.fast,
        ),
      ),
      // 页面切换：移动端保留各自平台默认（predictive back / Cupertino）；
      // 桌面端按平台分：Windows 用 Fluent（淡入 + 轻微上移），Linux/GNOME 用
      // 短促淡入，macOS 用 Cupertino 推入。都不用 M3 的触屏缩放。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: _SpbWindowsPageTransitionsBuilder(),
          TargetPlatform.linux: _SpbDesktopPageTransitionsBuilder(),
          TargetPlatform.fuchsia: _SpbDesktopPageTransitionsBuilder(),
        },
      ),
    );
  }

  /// CJK 度量校正：把 M3 的**拉丁文**字距/行高换成中文可读的那一套。
  ///
  /// ## 为什么改 `Typography`，而不是 `ThemeData.textTheme`
  ///
  /// 两处都能生效：`ThemeData.localize` 做的是
  /// `localTextGeometry.merge(baseTheme.textTheme)`，而 `TextStyle.merge`
  /// 的语义是「argument 的非空字段优先」——写进 `textTheme` 的几何会覆盖
  /// 合并回来的原始几何。但 `typography` 才是几何的**唯一真源**：
  ///
  /// - 它有三套（`englishLike` / `dense` / `tall`，由 locale 的
  ///   `scriptCategory` 选择），写 `textTheme` 只影响被 merge 的那一套，
  ///   中文 locale 走 `dense` 时校正就失效了；
  /// - 本类的 `listTileTheme.titleTextStyle` 也直接读 `typography.englishLike`
  ///   （见 `_build`），两处各写一遍必然漂移。
  ///
  /// 故校正在 `Typography` 层做一次，`Theme.of` 合并出来的一定是同一套值。
  ///
  /// ## 改了什么（两条，都只针对中文正文/标签/小标题）
  ///
  /// | 属性 | M3（拉丁） | 本类 | 为什么 |
  /// |---|---|---|---|
  /// | `letterSpacing` | 0.1–0.5（为拉丁小标签设计的 tracking） | **0** | 中文全角字形不需要补字距；12px 下 0.4 已是 3% 的额外字距，密排正文显得「松」 |
  /// | `height` | 1.33 / 1.43 / 1.50 | **≥1.5** | 中文笔画密度高、无 ascender/descender 的节奏，12px 给 16px 行高偏挤 |
  ///
  /// 只动 `body*` / `label*` / `title*`：
  ///
  /// - **`labelSmall` 一字不改**：它是 Flutter 组件（`Badge` 等）的内部槽位，
  /// 改它会外溢到没审计过的组件（的结论）。11px 的角标数字仍由
  ///   `SpbType.badgeCount` 在实例上归零字距。
  /// - **`headline*` / `display*` / `titleLarge` 不动**：它们是短的单行标题
  ///   （空态标题、登录短码），行高对可读性没有影响，动它只会扩大 golden 面。
  ///
  /// `dense` / `tall` 三套几何一起校正：`scriptCategory` 由 locale 决定，
  /// 中文 locale 落 `dense`，不跟着改会在真机上失效。
  ///
  /// ## 移动端正文再升一档
  ///
  /// 触屏阅读距离更近、手指遮挡更多，且移动端列表标题本来就是 M3 默认的
  /// 16（的取向）。仅把 `bodyMedium`（正文）从 14 抬到 **15**：
  /// 仍低于 16 的块标题/列表标题，令牌层次（12 < 15 < 16）不被打破。
  static Typography _cjkTypography(Typography base, {required bool mobile}) =>
      base.copyWith(
        englishLike: _cjkTextTheme(base.englishLike, mobile: mobile),
        dense: _cjkTextTheme(base.dense, mobile: mobile),
        tall: _cjkTextTheme(base.tall, mobile: mobile),
      );

  /// 对一套几何主题逐槽位校正；语义见 [_cjkTypography] 的表。
  static TextTheme _cjkTextTheme(TextTheme g, {required bool mobile}) =>
      g.copyWith(
        bodyLarge: _cjkStyle(g.bodyLarge),
        bodyMedium: _cjkStyle(g.bodyMedium, mobile: mobile),
        bodySmall: _cjkStyle(g.bodySmall),
        labelLarge: _cjkStyle(g.labelLarge),
        labelMedium: _cjkStyle(g.labelMedium),
        titleSmall: _cjkStyle(g.titleSmall),
        titleMedium: _cjkStyle(g.titleMedium),
        // 页面标题：桌面 28 / 移动 26，字距/行高同样校正。
        titleLarge: _cjkStyle(
          g.titleLarge,
          baseSize: _pageTitleSize,
          mobile: mobile,
          mobileBump: _mobileTitleBump,
        ),
        // Hero 标题：登录页 / 空态的主标题，同样做 CJK 校正。
        headlineLarge: _cjkStyle(g.headlineLarge),
      );

  /// 单条样式的校正：字距归零 + 行高抬到 1.5（已 ≥1.5 的槽位保持原值）。
  ///
  /// [mobile] 为真时按 [mobileBump] 升一档：正文 +1（默认值），
  /// 页面标题 +2（[pageTitle]）。**只有这两处传 true**——元数据（12 是下界）
  /// 与块标题（16）不参与缩放，层次顺序由 `tokens_test.dart` 钉住。
  static TextStyle? _cjkStyle(
    TextStyle? style, {
    bool mobile = false,
    double mobileBump = _mobileBodyBump,
    double? baseSize,
  }) {
    if (style == null) return null;
    final current = style.height ?? 1.0;
    final base = baseSize ?? style.fontSize;
    final size = base == null ? null : (mobile ? base + mobileBump : base);
    return style.copyWith(
      letterSpacing: 0,
      height: current < _cjkMinHeight ? _cjkMinHeight : current,
      // 行盒内上下留白均分：CJK 字形无 ascender/descender 的节奏，
      // 默认 `proportional` 把额外行高全堆在下方，胶囊/单行按钮/标题里的
      // 中文会看起来偏上。
      leadingDistribution: TextLeadingDistribution.even,
      fontSize: size,
    );
  }

  /// 中文正文的最小行高。改它要先看 `tokens_test.dart` 的行高断言。
  static const double _cjkMinHeight = 1.5;

  /// 移动端正文比桌面端大多少。改它要先看 `tokens_test.dart` 的
  /// 「移动端正文 15 / 桌面端 14」与令牌层次断言。
  static const double _mobileBodyBump = 1.0;

  /// 移动端页面标题比桌面端小多少：桌面 28 → 移动 26。
  ///
  /// 与正文（移动更大）方向相反：移动屏窄，28px 标题会把 AppBar 挤满；
  /// 桌面宽屏可以更大。改它要先看 `tokens_test.dart` 的「移动 26 / 桌面 28」断言。
  static const double _mobileTitleBump = -2.0;

  /// 页面标题的桌面基准字号。
  static const double _pageTitleSize = 28.0;
}

/// 桌面端页面切换：短促淡入，而不是 M3 默认的触屏缩放。
///
/// ## 为什么改曲线而不是改 route 时长
///
/// `MaterialPageRoute.transitionDuration` 是路由自己的常量（300ms），主题改不了；
/// 能改的只有「这段时间里动画怎么走」。把前进曲线压到 `Interval(0, 0.6)` 后，
/// 视觉上 180ms 就完成（落在 [SpbDuration.normal] 的 220ms 量级内），退场同理。
///
/// ⚠️ 退场的 `Interval(0.4, 1)` 不是笔误：`reverseCurve` 的输入从 1 走到 0，
/// 取 0.4→0 区间意味着淡出在退场动画的前 60% 内走完，剩下时间保持透明。
///
/// Linux / GNOME 用它（短促淡入、无位移）。Windows 用
/// [_SpbWindowsPageTransitionsBuilder]（Fluent：淡入 + 轻微上移）。
class _SpbDesktopPageTransitionsBuilder extends PageTransitionsBuilder {
  const _SpbDesktopPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // 首屏路由不做过渡：它没有「上一页」可淡出，淡入只会在冷启动时多闪一下。
    if (route.isFirst) return child;
    return FadeTransition(
      opacity: CurvedAnimation(
        parent: animation,
        curve: const Interval(0, 0.6, curve: Curves.easeOutCubic),
        reverseCurve: const Interval(0.4, 1, curve: Curves.easeInCubic),
      ),
      child: child,
    );
  }
}

/// Windows 桌面页面切换：Fluent 风格的淡入 + 轻微上移（无整页缩放/离屏快照）。
///
/// 曲线与时长沿用桌面端统一的压缩区间（前 60% 走完），只是多一个 1.2% 的
/// 竖向位移，与 GNOME 的纯淡入区分开。
class _SpbWindowsPageTransitionsBuilder extends PageTransitionsBuilder {
  const _SpbWindowsPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (route.isFirst) return child;
    final curved = CurvedAnimation(
      parent: animation,
      curve: const Interval(0, 0.6, curve: Curves.easeOutCubic),
      reverseCurve: const Interval(0.4, 1, curve: Curves.easeInCubic),
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.012),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}
