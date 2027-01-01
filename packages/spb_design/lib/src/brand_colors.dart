import 'package:flutter/material.dart';

import 'webapp_palette.dart';

/// 品牌与扩展语义色：webapp 有、但 Material 3 `ColorScheme` 没有槽位的颜色。
///
/// ## 为什么需要它
///
/// 色彩真源是 webapp 的 `globals.css`（[SpbWebappPalette] 与）。
/// M3 的 `ColorScheme` 只覆盖 primary/secondary/tertiary/error 与表面层级，
/// 而 webapp 还有：
///
/// - `--highlight`（品牌暖橙强调：徽章底、图标底、选中态点缀）；
/// - `--reasoning` / `--ai-agent`（两个相近紫，靠语义区分）；
/// - 三级文字（`--foreground-secondary` / `-subtle` / `-disabled`），M3 只有
///   `onSurface` / `onSurfaceVariant` 两级；
/// - `--border-strong`（交互边框）、`--surface-sunken`（下沉区）；
/// - `--accent`（中性交互底，**不是品牌色**——与 webapp 的注释同一条约定）；
/// - `--scrim` / `--scrim-strong`（两档遮罩）；
/// - `--chart-1..8` 与图表外围色（网格 / 坐标轴 / 弱化系列）。
///
/// 这些角色没有 M3 槽位，故以 `ThemeExtension` 承载，取值直接来自
/// [SpbWebappPalette]（生成物），明暗两套由 [SpbTheme] 注入。
@immutable
class SpbBrandColors extends ThemeExtension<SpbBrandColors> {
  const SpbBrandColors({
    required this.highlight,
    required this.onHighlight,
    required this.highlightContainer,
    required this.onHighlightContainer,
    required this.reasoning,
    required this.onReasoning,
    required this.reasoningContainer,
    required this.onReasoningContainer,
    required this.aiAgent,
    required this.onAiAgent,
    required this.aiAgentContainer,
    required this.onAiAgentContainer,
    required this.foregroundSecondary,
    required this.foregroundSubtle,
    required this.foregroundDisabled,
    required this.borderStrong,
    required this.surfaceSunken,
    required this.accent,
    required this.onAccent,
    required this.scrim,
    required this.scrimStrong,
    required this.chart,
    required this.chartGrid,
    required this.chartAxis,
    required this.chartMuted,
  });

  /// 品牌强调色（暖橙）：徽章底、图标圆底、选中态点缀。
  ///
  /// ⚠️ 浅色下对页面底只有 4.39:1（webapp 同样不把它当正文色），正文/标签用
  /// [onHighlight] 或 [highlightContainer] 上的 [onHighlightContainer]。
  final Color highlight;
  final Color onHighlight;
  final Color highlightContainer;
  final Color onHighlightContainer;

  /// 思考 / 推理语义色（紫）。
  final Color reasoning;
  final Color onReasoning;
  final Color reasoningContainer;
  final Color onReasoningContainer;

  /// AI / Agent 语义色（紫红）。
  final Color aiAgent;
  final Color onAiAgent;
  final Color aiAgentContainer;
  final Color onAiAgentContainer;

  /// 三级辅助文字（M3 只有 onSurface / onSurfaceVariant 两级）。
  final Color foregroundSecondary;
  final Color foregroundSubtle;

  /// 禁用态文字（**有意低于 AA**，与 webapp 一致：禁用不承载可读信息）。
  final Color foregroundDisabled;

  /// 交互边框（hover / 强调），对卡片底 ≥ 3:1（SC 1.4.11）。
  final Color borderStrong;

  /// 下沉表面（比页面底更沉一档）。
  final Color surfaceSunken;

  /// 中性交互底（hover / selected），与 webapp 的 `--accent` 同义。
  ///
  /// ⚠️ 不是品牌色：把品牌色塞进这里会让全站 hover 变成高饱和色。
  final Color accent;
  final Color onAccent;

  /// 两档遮罩（普通弹层 / 强模态）。
  final Color scrim;
  final Color scrimStrong;

  /// 图表 8 色系列（与 webapp `--chart-1..8` 逐项相同）。
  final List<Color> chart;
  final Color chartGrid;
  final Color chartAxis;
  final Color chartMuted;

  static final SpbBrandColors light = _from(SpbWebappPalette.light);
  static final SpbBrandColors dark = _from(SpbWebappPalette.dark);

  static SpbBrandColors _from(SpbWebappPalette p) => SpbBrandColors(
    highlight: p.highlight,
    onHighlight: p.highlightForeground,
    highlightContainer: p.highlightContainer,
    onHighlightContainer: p.onHighlightContainer,
    reasoning: p.reasoning,
    onReasoning: p.reasoningForeground,
    reasoningContainer: p.reasoningContainer,
    onReasoningContainer: p.onReasoningContainer,
    aiAgent: p.aiAgent,
    onAiAgent: p.aiAgentForeground,
    aiAgentContainer: p.aiAgentContainer,
    onAiAgentContainer: p.onAiAgentContainer,
    foregroundSecondary: p.foregroundSecondary,
    foregroundSubtle: p.foregroundSubtle,
    foregroundDisabled: p.foregroundDisabled,
    borderStrong: p.borderStrong,
    surfaceSunken: p.surfaceSunken,
    accent: p.accent,
    onAccent: p.accentForeground,
    scrim: p.scrim,
    scrimStrong: p.scrimStrong,
    chart: [
      p.chart1,
      p.chart2,
      p.chart3,
      p.chart4,
      p.chart5,
      p.chart6,
      p.chart7,
      p.chart8,
    ],
    chartGrid: p.chartGrid,
    chartAxis: p.chartAxis,
    chartMuted: p.chartMuted,
  );

  /// 取当前主题的扩展色。
  ///
  /// 主题未注入（裸 `MaterialApp`）时按亮度回退，**不返回 null**（同
  /// `SpbStatusColors.of`）。
  static SpbBrandColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<SpbBrandColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  SpbBrandColors copyWith({
    Color? highlight,
    Color? onHighlight,
    Color? highlightContainer,
    Color? onHighlightContainer,
    Color? reasoning,
    Color? onReasoning,
    Color? reasoningContainer,
    Color? onReasoningContainer,
    Color? aiAgent,
    Color? onAiAgent,
    Color? aiAgentContainer,
    Color? onAiAgentContainer,
    Color? foregroundSecondary,
    Color? foregroundSubtle,
    Color? foregroundDisabled,
    Color? borderStrong,
    Color? surfaceSunken,
    Color? accent,
    Color? onAccent,
    Color? scrim,
    Color? scrimStrong,
    List<Color>? chart,
    Color? chartGrid,
    Color? chartAxis,
    Color? chartMuted,
  }) => SpbBrandColors(
    highlight: highlight ?? this.highlight,
    onHighlight: onHighlight ?? this.onHighlight,
    highlightContainer: highlightContainer ?? this.highlightContainer,
    onHighlightContainer: onHighlightContainer ?? this.onHighlightContainer,
    reasoning: reasoning ?? this.reasoning,
    onReasoning: onReasoning ?? this.onReasoning,
    reasoningContainer: reasoningContainer ?? this.reasoningContainer,
    onReasoningContainer: onReasoningContainer ?? this.onReasoningContainer,
    aiAgent: aiAgent ?? this.aiAgent,
    onAiAgent: onAiAgent ?? this.onAiAgent,
    aiAgentContainer: aiAgentContainer ?? this.aiAgentContainer,
    onAiAgentContainer: onAiAgentContainer ?? this.onAiAgentContainer,
    foregroundSecondary: foregroundSecondary ?? this.foregroundSecondary,
    foregroundSubtle: foregroundSubtle ?? this.foregroundSubtle,
    foregroundDisabled: foregroundDisabled ?? this.foregroundDisabled,
    borderStrong: borderStrong ?? this.borderStrong,
    surfaceSunken: surfaceSunken ?? this.surfaceSunken,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
    scrim: scrim ?? this.scrim,
    scrimStrong: scrimStrong ?? this.scrimStrong,
    chart: chart ?? this.chart,
    chartGrid: chartGrid ?? this.chartGrid,
    chartAxis: chartAxis ?? this.chartAxis,
    chartMuted: chartMuted ?? this.chartMuted,
  );

  @override
  SpbBrandColors lerp(ThemeExtension<SpbBrandColors>? other, double t) {
    if (other is! SpbBrandColors) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    final chart = <Color>[
      for (var i = 0; i < this.chart.length; i++)
        c(this.chart[i], other.chart[i]),
    ];
    return SpbBrandColors(
      highlight: c(highlight, other.highlight),
      onHighlight: c(onHighlight, other.onHighlight),
      highlightContainer: c(highlightContainer, other.highlightContainer),
      onHighlightContainer: c(onHighlightContainer, other.onHighlightContainer),
      reasoning: c(reasoning, other.reasoning),
      onReasoning: c(onReasoning, other.onReasoning),
      reasoningContainer: c(reasoningContainer, other.reasoningContainer),
      onReasoningContainer: c(onReasoningContainer, other.onReasoningContainer),
      aiAgent: c(aiAgent, other.aiAgent),
      onAiAgent: c(onAiAgent, other.onAiAgent),
      aiAgentContainer: c(aiAgentContainer, other.aiAgentContainer),
      onAiAgentContainer: c(onAiAgentContainer, other.onAiAgentContainer),
      foregroundSecondary: c(foregroundSecondary, other.foregroundSecondary),
      foregroundSubtle: c(foregroundSubtle, other.foregroundSubtle),
      foregroundDisabled: c(foregroundDisabled, other.foregroundDisabled),
      borderStrong: c(borderStrong, other.borderStrong),
      surfaceSunken: c(surfaceSunken, other.surfaceSunken),
      accent: c(accent, other.accent),
      onAccent: c(onAccent, other.onAccent),
      scrim: c(scrim, other.scrim),
      scrimStrong: c(scrimStrong, other.scrimStrong),
      chart: chart,
      chartGrid: c(chartGrid, other.chartGrid),
      chartAxis: c(chartAxis, other.chartAxis),
      chartMuted: c(chartMuted, other.chartMuted),
    );
  }
}
