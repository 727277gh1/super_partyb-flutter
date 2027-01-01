// GENERATED — 由 tools/sync_webapp_colors.sh 从 webapp globals.css 生成，勿手改。
//
// 真源：super_partyb/apps/webapp/src/app/globals.css 的 :root / .dark。
// 修改流程：改 webapp 样式 → 跑 tools/sync_webapp_colors.sh → 跑
// packages/spb_design 测试与 golden。
//
// `*Container` / `on*Container` 是 M3 角色的派生值（webapp 用 alpha 混合
// 表达容器底），推导规则写在同一脚本的文件头注释里。
import 'package:flutter/painting.dart';

/// webapp 色彩真源（明暗两套）的生成令牌。
///
/// 字段对应 CSS 变量（`--ai-agent` → [aiAgent]），派生色见 [primaryContainer]
/// 等。`spb_design` 的 [SpbTheme] 把它映射到 Material 3 的 ColorScheme，
/// `SpbStatusColors` / `SpbBrandColors` 承载 M3 没有槽位的语义色。
class SpbWebappPalette {
  const SpbWebappPalette({
    required this.accent,
    required this.accentForeground,
    required this.aiAgent,
    required this.aiAgentContainer,
    required this.aiAgentForeground,
    required this.background,
    required this.border,
    required this.borderStrong,
    required this.card,
    required this.cardForeground,
    required this.chart1,
    required this.chart2,
    required this.chart3,
    required this.chart4,
    required this.chart5,
    required this.chart6,
    required this.chart7,
    required this.chart8,
    required this.chartAxis,
    required this.chartGrid,
    required this.chartMuted,
    required this.destructive,
    required this.destructiveForeground,
    required this.errorContainer,
    required this.foreground,
    required this.foregroundDisabled,
    required this.foregroundSecondary,
    required this.foregroundSubtle,
    required this.highlight,
    required this.highlightContainer,
    required this.highlightForeground,
    required this.info,
    required this.infoContainer,
    required this.infoForeground,
    required this.input,
    required this.muted,
    required this.mutedForeground,
    required this.onAiAgentContainer,
    required this.onErrorContainer,
    required this.onHighlightContainer,
    required this.onInfoContainer,
    required this.onPrimaryContainer,
    required this.onReasoningContainer,
    required this.onSecondaryContainer,
    required this.onSuccessContainer,
    required this.onTertiary,
    required this.onWarningContainer,
    required this.popover,
    required this.popoverForeground,
    required this.primary,
    required this.primaryContainer,
    required this.primaryForeground,
    required this.reasoning,
    required this.reasoningContainer,
    required this.reasoningForeground,
    required this.ring,
    required this.scrim,
    required this.scrimStrong,
    required this.secondary,
    required this.secondaryContainer,
    required this.secondaryForeground,
    required this.success,
    required this.successContainer,
    required this.successForeground,
    required this.surfaceSunken,
    required this.tertiary,
    required this.warning,
    required this.warningContainer,
    required this.warningForeground,
  });

  final Color accent;
  final Color accentForeground;
  final Color aiAgent;
  final Color aiAgentContainer;
  final Color aiAgentForeground;
  final Color background;
  final Color border;
  final Color borderStrong;
  final Color card;
  final Color cardForeground;
  final Color chart1;
  final Color chart2;
  final Color chart3;
  final Color chart4;
  final Color chart5;
  final Color chart6;
  final Color chart7;
  final Color chart8;
  final Color chartAxis;
  final Color chartGrid;
  final Color chartMuted;
  final Color destructive;
  final Color destructiveForeground;
  final Color errorContainer;
  final Color foreground;
  final Color foregroundDisabled;
  final Color foregroundSecondary;
  final Color foregroundSubtle;
  final Color highlight;
  final Color highlightContainer;
  final Color highlightForeground;
  final Color info;
  final Color infoContainer;
  final Color infoForeground;
  final Color input;
  final Color muted;
  final Color mutedForeground;
  final Color onAiAgentContainer;
  final Color onErrorContainer;
  final Color onHighlightContainer;
  final Color onInfoContainer;
  final Color onPrimaryContainer;
  final Color onReasoningContainer;
  final Color onSecondaryContainer;
  final Color onSuccessContainer;
  final Color onTertiary;
  final Color onWarningContainer;
  final Color popover;
  final Color popoverForeground;
  final Color primary;
  final Color primaryContainer;
  final Color primaryForeground;
  final Color reasoning;
  final Color reasoningContainer;
  final Color reasoningForeground;
  final Color ring;
  final Color scrim;
  final Color scrimStrong;
  final Color secondary;
  final Color secondaryContainer;
  final Color secondaryForeground;
  final Color success;
  final Color successContainer;
  final Color successForeground;
  final Color surfaceSunken;
  final Color tertiary;
  final Color warning;
  final Color warningContainer;
  final Color warningForeground;

  static const SpbWebappPalette light = SpbWebappPalette(
    accent: Color(0xFFEEF4F6),
    accentForeground: Color(0xFF191E1F),
    aiAgent: Color(0xFF7F40ED),
    aiAgentContainer: Color(0xFFEDEDFC),
    aiAgentForeground: Color(0xFFF8FAFC),
    background: Color(0xFFF7FCFD),
    border: Color(0xFFDBE0E1),
    borderStrong: Color(0xFF73838C),
    card: Color(0xFFFFFFFF),
    cardForeground: Color(0xFF191E1F),
    chart1: Color(0xFF00798F),
    chart2: Color(0xFF103EC6),
    chart3: Color(0xFF9B29C2),
    chart4: Color(0xFFB62078),
    chart5: Color(0xFFC52020),
    chart6: Color(0xFFAB8207),
    chart7: Color(0xFF4D7A1F),
    chart8: Color(0xFF1B7E55),
    chartAxis: Color(0xFF53656E),
    chartGrid: Color(0xFFDCE5EA),
    chartMuted: Color(0xFF98A6AE),
    destructive: Color(0xFFB41D1D),
    destructiveForeground: Color(0xFFF8FAFC),
    errorContainer: Color(0xFFF1EAEB),
    foreground: Color(0xFF191E1F),
    foregroundDisabled: Color(0xFF98A6AE),
    foregroundSecondary: Color(0xFF53656E),
    foregroundSubtle: Color(0xFF73838C),
    highlight: Color(0xFFA94C0A),
    highlightContainer: Color(0xFFF0EEEA),
    highlightForeground: Color(0xFFFFFFFF),
    info: Color(0xFF000B80),
    infoContainer: Color(0xFFE3E9F3),
    infoForeground: Color(0xFFF8FAFC),
    input: Color(0xFF7D8487),
    muted: Color(0xFFEEF4F6),
    mutedForeground: Color(0xFF547078),
    onAiAgentContainer: Color(0xFF7F40ED),
    onErrorContainer: Color(0xFFB41D1D),
    onHighlightContainer: Color(0xFF7D3E10),
    onInfoContainer: Color(0xFF000B80),
    onPrimaryContainer: Color(0xFF00687A),
    onReasoningContainer: Color(0xFF7D30E8),
    onSecondaryContainer: Color(0xFF191E1F),
    onSuccessContainer: Color(0xFF126D34),
    onTertiary: Color(0xFFFFFFFF),
    onWarningContainer: Color(0xFF895906),
    popover: Color(0xFFFFFFFF),
    popoverForeground: Color(0xFF191E1F),
    primary: Color(0xFF00687A),
    primaryContainer: Color(0xFFE3F0F3),
    primaryForeground: Color(0xFFFFFFFF),
    reasoning: Color(0xFF7D30E8),
    reasoningContainer: Color(0xFFEDECFB),
    reasoningForeground: Color(0xFFF8FAFC),
    ring: Color(0xFF00687A),
    scrim: Color(0x730B1114),
    scrimStrong: Color(0xCC0B1114),
    secondary: Color(0xFFEAEEF0),
    secondaryContainer: Color(0xFFEAEEF0),
    secondaryForeground: Color(0xFF191E1F),
    success: Color(0xFF126D34),
    successContainer: Color(0xFFE4F1ED),
    successForeground: Color(0xFFF8FAFC),
    surfaceSunken: Color(0xFFEDF4F8),
    tertiary: Color(0xFF85400F),
    warning: Color(0xFF895906),
    warningContainer: Color(0xFFEEEFE9),
    warningForeground: Color(0xFFF8FAFC),
  );

  static const SpbWebappPalette dark = SpbWebappPalette(
    accent: Color(0xFF162C30),
    accentForeground: Color(0xFFF0FBFF),
    aiAgent: Color(0xFFA273F2),
    aiAgentContainer: Color(0xFF221D35),
    aiAgentForeground: Color(0xFF0A0C10),
    background: Color(0xFF060A0C),
    border: Color(0xFF1E4651),
    borderStrong: Color(0xFF73838C),
    card: Color(0xFF111C1D),
    cardForeground: Color(0xFFF0FBFF),
    chart1: Color(0xFF09BDDC),
    chart2: Color(0xFF517FEC),
    chart3: Color(0xFFC67CDE),
    chart4: Color(0xFFE06CAF),
    chart5: Color(0xFFE36363),
    chart6: Color(0xFFEFC139),
    chart7: Color(0xFF97CB4D),
    chart8: Color(0xFF3BCE91),
    chartAxis: Color(0xFF98B4BD),
    chartGrid: Color(0xFF1E4651),
    chartMuted: Color(0xFF73838C),
    destructive: Color(0xFFE07B7B),
    destructiveForeground: Color(0xFF0A0C10),
    errorContainer: Color(0xFF2D1E20),
    foreground: Color(0xFFF0FBFF),
    foregroundDisabled: Color(0xFF53656E),
    foregroundSecondary: Color(0xFF98A6AE),
    foregroundSubtle: Color(0xFF73838C),
    highlight: Color(0xFFDE9663),
    highlightContainer: Color(0xFF2D231B),
    highlightForeground: Color(0xFF0A0C10),
    info: Color(0xFF7881DD),
    infoContainer: Color(0xFF1A1F31),
    infoForeground: Color(0xFF0A0C10),
    input: Color(0xFF26839D),
    muted: Color(0xFF162C30),
    mutedForeground: Color(0xFF98B4BD),
    onAiAgentContainer: Color(0xFFA273F2),
    onErrorContainer: Color(0xFFE07B7B),
    onHighlightContainer: Color(0xFFE3B592),
    onInfoContainer: Color(0xFF7881DD),
    onPrimaryContainer: Color(0xFF08ACC9),
    onReasoningContainer: Color(0xFFA871F4),
    onSecondaryContainer: Color(0xFFF0FBFF),
    onSuccessContainer: Color(0xFF3DDB77),
    onTertiary: Color(0xFF0A0C10),
    onWarningContainer: Color(0xFFF7B23B),
    popover: Color(0xFF111C1D),
    popoverForeground: Color(0xFFF0FBFF),
    primary: Color(0xFF08ACC9),
    primaryContainer: Color(0xFF06272E),
    primaryForeground: Color(0xFF0A0C10),
    reasoning: Color(0xFFA871F4),
    reasoningContainer: Color(0xFF231D35),
    reasoningForeground: Color(0xFF0A0C10),
    ring: Color(0xFF08ACC9),
    scrim: Color(0xA605090A),
    scrimStrong: Color(0xCC05090A),
    secondary: Color(0xFF18363B),
    secondaryContainer: Color(0xFF18363B),
    secondaryForeground: Color(0xFFF0FBFF),
    success: Color(0xFF3DDB77),
    successContainer: Color(0xFF10301F),
    successForeground: Color(0xFF0A0C10),
    surfaceSunken: Color(0xFF0B1114),
    tertiary: Color(0xFFDE9663),
    warning: Color(0xFFF7B23B),
    warningContainer: Color(0xFF312814),
    warningForeground: Color(0xFF0A0C10),
  );
}
