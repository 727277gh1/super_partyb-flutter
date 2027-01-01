import 'package:flutter/material.dart';

/// 间距令牌（8pt 栅格）。
///
/// WHY 用 4 的倍数：与 Material 3 对齐，且能整除常见屏幕宽度，
/// 避免布局出现 0.5px 累积误差。
class SpbSpacing {
  const SpbSpacing._();

  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;

  /// 对话气泡内边距。
  static const EdgeInsets bubblePadding = EdgeInsets.symmetric(
    horizontal: md,
    vertical: sm,
  );

  /// 页面内容边距。
  static const EdgeInsets pagePadding = EdgeInsets.all(lg);

  /// 卡片内边距。
  static const EdgeInsets cardPadding = EdgeInsets.all(md);
}

/// 圆角令牌。
class SpbRadius {
  const SpbRadius._();

  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double pill = 999;

  static const BorderRadius xsAll = BorderRadius.all(Radius.circular(xs));
  static const BorderRadius cardAll = BorderRadius.all(Radius.circular(md));
  static const BorderRadius bubbleAll = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius inputAll = BorderRadius.all(Radius.circular(sm));
}

/// 动画时长令牌。
///
/// 桌面端动画应比移动端**更快**：鼠标操作无「手指抬起」延迟，
/// 沿用移动端时长会显得拖沓。
class SpbDuration {
  const SpbDuration._();

  static const Duration instant = Duration(milliseconds: 80);
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 320);

  /// 循环指示的一个完整周期（三点脉动 / 呼吸灯）。
  ///
  /// 与上面几个**不是同类**：它们是一次过渡的时长，本项是**循环**周期——
  /// 1200ms 一圈在「看得出在动」与「不烦人」之间，比 `slow`（320）长得多。
  static const Duration pulse = Duration(milliseconds: 1200);

  /// 列表错峰入场的**步长**（不是一次过渡的时长，故不属于上面的递增序列）。
  ///
  /// 首项不动、后续每项推迟一个步长，最多 4 档（上限 160ms）——比一次 220ms
  /// 的淡入看起来「一个接一个」而不是「一整块同时出现」，总时长仍受
  /// `normal` 约束（区间起点被封顶在 0.8）。
  static const Duration stagger = Duration(milliseconds: 40);

  /// 「已复制」反馈的保持时长。
  ///
  /// 与上面几个**不是同类**：它们描述动画时长，本项描述「状态显示多久」。
  /// 放这里而非写在使用处，是因为它是一条**跨端一致**的交互约定——两端若各写
  /// 一个数，同一次操作在两端的反馈节奏就会不同。
  static const Duration copyFeedback = Duration(seconds: 2);

  /// 角色表演与通用 UI 过渡分开；较长的装饰动作不阻塞状态反馈。
  static const avatarReaction = Duration(milliseconds: 400);
  static const avatarFace = Duration(milliseconds: 480);
  static const avatarBlink = Duration(milliseconds: 280);
  static const avatarBody = Duration(milliseconds: 800);
  static const avatarHighlight = Duration(milliseconds: 1000);
  static const avatarRingTravel = Duration(milliseconds: 1500);
}

/// 缓动曲线令牌。
///
/// ## 为什么单列一组曲线，而不是各处写 `Curves.easeOut`
///
/// 曲线与时长是**两个维度**：`SpbDuration` 决定「多久」，本类决定「怎么走」。
/// 此前全仓 17 处 `Curves.easeOut`、6 处 `easeIn`、1 处 `easeOutBack` 各写各的，
/// 于是同一件「内容进场」在不同页面走的是不同曲线；而需要回弹的地方没有令牌
/// 可用，只能临时挑 `Curves.elasticOut`（周期太长，桌面端拖沓）或干脆不要——
/// 后者是所有反馈都退化成线性淡入、读起来像网页 `transition: opacity` 的
/// 直接原因。
///
/// ## 为什么过冲很小
///
/// 桌面端鼠标操作频繁，曲线必须**收得快、回弹小**。[overshoot] 取
/// `Curves.easeOutBack`（过冲约 10%）：对 0.985→1 的缩放是 1.5% 的可见回弹，
/// 对阴影/尺寸变化是轻微的「落地」感，不晃眼。移动端的弹性动效周期在
/// 300ms 以上，与 `SpbDuration` 的桌面节奏（≤320ms）冲突，故不采用。
class SpbCurves {
  const SpbCurves._();

  /// 标准过渡：进场与状态切换的默认曲线。
  static const Curve standard = Curves.easeOutCubic;

  /// 强调（回弹）：按下抬起、徽标变化这类「要有一点弹性」的地方。
  static const Curve overshoot = Curves.easeOutBack;

  /// 退场：内容离开 / 被替换（起步慢、收尾快，与 [standard] 相反）。
  static const Curve exit = Curves.easeInCubic;
}

/// 细线与描边令牌：把「1px 装饰性描边」和「控件边界」分开。
///
/// ## 为什么装饰性描边要半透明
///
/// 描边色 `outlineVariant` 映射 webapp 的 `--border`：浅色 `#DBE0E1`、
/// 深色 `#1E4651`（青绿）。浅色下它落在 `#F7FCFD` 上只有 1.29:1，几乎看不
/// 出来；深色下落在 `#060A0C` 上是 **1.94:1**，于是每一张卡片、每一条分区
/// 都描了一圈亮边——同一个颜色，两套亮度下差了一个量级。
///
/// 半透明（0.5）后深色降到 1.2:1 量级，与浅色一致：细线只做「分开相邻卡片
/// / 分区」这一件事，不参与层次（层次靠底色分层与 [SpbElevation]）。这与
/// `dividerTheme` 是同一个处理，故两边共用一个令牌。
///
/// ## 什么时候**不**用它
///
/// 控件边界（输入框、按钮、把手、拖放区）与数据标记（图表网格、轨道刻度）
/// 不是装饰：它们是可交互/可读的边界，弱化等于降低可发现性。那些地方继续
/// 用不透明的 `outline` / `outlineVariant`（SC 1.4.11 的非文本对比要求）。
class SpbLine {
  const SpbLine._();

  /// 1px 装饰性描边 / 分隔线：`outlineVariant` @ 0.5。
  static Color hairline(ColorScheme scheme) =>
      scheme.outlineVariant.withValues(alpha: 0.5);
}

/// 阴影令牌：把卡片与浮层从页面上「托」起来的那一层。
///
/// ## 为什么不用 `Card` 的 `elevation`
///
/// Flutter 的 `elevation` 走框架内置的 `kElevationToShadow`（固定几组阴影，
/// 不可调 alpha / blur），且 M3 会叠 `surfaceTint` 给表面上色——两者都与本仓
/// 「颜色只承担语义」（T11）的取向不符。故阴影写成显式 `BoxShadow`，颜色取
/// `colorScheme.shadow`（M3 的阴影角色）派生 alpha，明暗两套自动成立。
///
/// ## 为什么每档是**两层**（接触 + 环境）
///
/// 单层大 blur 的阴影没有贴边的一圈深色，在浅色底上读起来像「模糊描边」
/// （web 的 `box-shadow: 0 2px 12px` 就是这样）；真实光照下，离物体近的地方
/// 阴影浓、收紧（接触阴影），远的地方淡、扩散（环境阴影）。
///
/// 两层各司其职：
/// - **key**（第一层）：blur 小、dy 小、alpha 高 → 贴住物体边缘，给出「落地」感；
/// - **ambient**（第二层）：blur 大、dy 大、alpha 低 → 扩散到周围，给出「浮起」感。
///
/// 两层仍只用 `colorScheme.shadow` 派生，不引入色偏。
///
/// ## 深浅两档 alpha
///
/// 浅色底上 4–8% 的黑就看得见；深色底上同值几乎不可见（黑叠黑），故深色取
/// 高得多的 alpha（22–40%），但仍然只用来「分层」，不做发光。
///
/// ## 不要用在整页背景上
///
/// 阴影是绘制成本（每帧重绘、需 alpha 混合，两层比一层多一次模糊）。它只给
/// 卡片与浮层（小面积），整页背景靠 `surfaceSunken` / `surface` 的色差分层。
class SpbElevation {
  const SpbElevation._();

  /// 顶层卡片：几乎看不见的一层投影，只把卡片从页面底上托起。
  static List<BoxShadow> low(ColorScheme scheme) => _shadows(
    scheme,
    key: const _ShadowSpec(light: 0.05, dark: 0.28, blur: 3, dy: 1),
    ambient: const _ShadowSpec(light: 0.04, dark: 0.22, blur: 14, dy: 3),
  );

  /// 浮起一层（如悬停卡片、内嵌浮层）。
  static List<BoxShadow> mid(ColorScheme scheme) => _shadows(
    scheme,
    key: const _ShadowSpec(light: 0.06, dark: 0.32, blur: 6, dy: 2),
    ambient: const _ShadowSpec(light: 0.05, dark: 0.26, blur: 24, dy: 8),
  );

  /// 浮层：菜单 / 对话框 / popover / toast。
  static List<BoxShadow> high(ColorScheme scheme) => _shadows(
    scheme,
    key: const _ShadowSpec(light: 0.08, dark: 0.40, blur: 10, dy: 4),
    ambient: const _ShadowSpec(light: 0.06, dark: 0.32, blur: 40, dy: 16),
  );

  static List<BoxShadow> _shadows(
    ColorScheme scheme, {
    required _ShadowSpec key,
    required _ShadowSpec ambient,
  }) {
    final dark = scheme.brightness == Brightness.dark;
    BoxShadow build(_ShadowSpec spec) => BoxShadow(
      color: scheme.shadow.withValues(alpha: dark ? spec.dark : spec.light),
      blurRadius: spec.blur,
      offset: Offset(0, spec.dy),
    );
    return [build(key), build(ambient)];
  }
}

/// 单层阴影参数（明暗两套 alpha 共用同一组 blur / dy）。
class _ShadowSpec {
  const _ShadowSpec({
    required this.light,
    required this.dark,
    required this.blur,
    required this.dy,
  });

  final double light;
  final double dark;
  final double blur;
  final double dy;
}

/// 列表密度令牌。
///
/// 桌面端与移动端的列表行高不同：鼠标操作不需要触屏的 48dp 命中区，
/// 44 一屏能多放两行；移动端必须保留 48+（否则误触）。
class SpbListDensity {
  const SpbListDensity._();

  /// 桌面端 `ListTile` 的最小行高（`listTileTheme.minTileHeight`）。
  static const double desktopRowHeight = 44;
}

/// 图标尺寸令牌。
///
/// ## 为什么按**语义**分而不是按数字（`sm/md/lg`）
///
/// 本仓的 `SpbSpacing` 已经占用了 `lg = 16` / `xl = 24`，而图标又习惯写
/// `size: SpbSpacing.lg`。若图标令牌也叫 `lg`，两个 `lg` 分别是 16 和 20，
/// 读代码的人只能猜。故这里按「图标在哪儿用」命名。
///
/// ## 为什么 `compact` 与 `list` 都在（18 与 20）
///
/// 两个值都是**有意保留**的差异，不是没统一：
///
/// - [compact]（18）只给**高度受限的紧凑宿主**（悬浮输入窗的工具条）：那里
///   每多 2px 都直接吃掉正文行数；
/// - [list]（20）是列表前导 / 活动卡图标。
///
/// 若将来要合并成一个值，必须先看两处宿主的高度预算，别直接改数。
class SpbIconSize {
  const SpbIconSize._();

  /// 行内 / 按钮内 / 状态条：与正文同高。
  static const double inline = 16;

  /// 紧凑工具条（悬浮输入窗这类高度受限的宿主）。
  static const double compact = 18;

  /// 列表前导 / 活动卡图标。
  static const double list = 20;

  /// 独立图标（结果页 / 提示块）。
  static const double standalone = 24;

  /// 大图标（结果页 / 空态）。
  static const double hero = 48;

  /// 首屏主图标（锁屏页这类单图标居中页）。
  static const double display = 56;
}

/// 断点（响应式布局）。
///
/// 桌面端窗口可自由缩放，必须支持三档：
/// 窄（单栏）/ 中（列表 + 内容）/ 宽（列表 + 内容 + 详情）。
class SpbBreakpoints {
  const SpbBreakpoints._();

  static const double compact = 720;
  static const double medium = 1000;
  static const double expanded = 1400;

  static bool isCompact(double width) => width < compact;
  static bool isMedium(double width) => width >= compact && width < expanded;
  static bool isExpanded(double width) => width >= expanded;
}
