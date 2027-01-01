import 'package:flutter/material.dart';

import 'tokens.dart';

/// 动效档位：运行期可以整体降级动效**预算**，而不是假装用户开了「减少动效」。
///
/// ## 为什么要有这一层（而不是直接覆写 `MediaQuery.disableAnimations`）
///
/// 早先远端桌面（RDP / WARP）的降级做法是给子树 `MediaQuery.copyWith(
/// disableAnimations: true)`（§6.96）。它把两件不同的事压成了同一个布尔：
///
/// - **无障碍偏好**（前庭敏感用户）：所有动效归零，这是**必须**遵守的；
/// - **运行期成本**（远程桌面 / 软件光栅）：只该停掉**贵**的动效，
///   短促的有限过渡（hover 底色、状态切换）帧数少、一次就结束，没有理由一起禁掉。
///
/// 把两者分开后：`SpbMotion.reduceMotion` 仍只读系统偏好，`tier` 读本 scope。
///
/// ## 两档，且降档分两类成本
///
/// | 档位 | 常驻循环动画 | 表现型整窗过渡 / 富表面 |
/// |---|---|---|
/// | [full]（本机默认） | 允许 | 允许（shared-axis 转场、弹簧、模糊） |
/// | [reduced]（远端 / 软件光栅） | **停** | **回退**为短促淡入 + 微位移 |
///
/// 这两类成本不同，故由两个谓词分别回答：
/// [SpbMotion.allowContinuousMotion]（每帧都有帧要传）与
/// [SpbMotion.allowExpressiveMotion]（有限帧，但每帧整窗/大面混合）。
/// 降档**不是**视觉语言换一套：短促有限过渡照常播，只是换成成本更低的那一档。
enum SpbMotionTier {
  /// 全量动效：有限过渡、常驻循环动画与表现型整窗过渡都允许
  /// （仍受系统「减少动效」约束）。
  full,

  /// 降档（远端桌面 / 软件光栅）：停常驻循环动画、关闭表现型整窗过渡与
  /// 富表面效果，保留短促有限过渡（淡入 / 微位移 / hover 底色）。
  reduced,
}

/// 把 [SpbMotionTier] 注入子树。
///
/// 默认（没有祖先时）是 [SpbMotionTier.full]——测试与裸 `MaterialApp` 不会
/// 因为缺少注入而静默降档。
class SpbMotionTierScope extends InheritedWidget {
  const SpbMotionTierScope({
    required this.tier,
    required super.child,
    super.key,
  });

  final SpbMotionTier tier;

  static SpbMotionTier of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SpbMotionTierScope>()?.tier ??
      SpbMotionTier.full;

  @override
  bool updateShouldNotify(SpbMotionTierScope oldWidget) =>
      oldWidget.tier != tier;
}

/// 动效策略：把「系统要求减少动效」这条偏好落成**可用的 API**（issue #132）。
///
/// ## 为什么需要一个工具，而不是各处直接读 `MediaQuery`
///
/// `MediaQuery.disableAnimationsOf(context)` 本身不难读，但**每条调用点都要
/// 自己选对处置方式**，而这正是最容易做错的地方：
///
/// | 场景 | 正确处置 | 做错会怎样 |
/// |---|---|---|
/// | `Scrollable.ensureVisible` | `duration: Duration.zero` | 传零时长是合法的，无需分支 |
/// | `ScrollController.animateTo` | 改 `jumpTo` | **`animateTo` 不接受零时长**（断言失败），"把时长归零" 直接崩 |
/// | `AnimatedRotation` / `AnimatedSize` | `duration: Duration.zero` | 动画仍在跑，前庭敏感用户照样不适 |
/// | spinner（`CircularProgressIndicator`） | 换成静态图标 | 时长归零 ≠ 停止无限旋转 |
/// | 「已复制」反馈保持 2 秒、网络超时、防抖 | **不动** | 它们不是动效时长，归零会让功能坏掉 |
///
/// 本类只覆盖前三行。状态保持时长（[SpbDuration.copyFeedback]）、超时与防抖
/// 刻意**不**在这里，避免下一个人顺手把它们也一起归零。
///
/// ## 为什么 `scrollTo` 要单独给一个方法
///
/// 追底是最容易踩坑的一处：`animateTo` 的 `duration` 是必填且**必须 > 0**，
/// 所以「减少动效时把时长设成 0」不是可选方案。这里把「该跳还是该动画」
/// 收成一个调用，调用点不必记得这条区别。
class SpbMotion {
  const SpbMotion._();

  /// 系统是否要求减少动效（`MediaQueryData.disableAnimations`）。
  static bool reduceMotion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  /// 当前运行期的动效档位（默认 [SpbMotionTier.full]）。
  static SpbMotionTier tier(BuildContext context) =>
      SpbMotionTierScope.of(context);

  /// 是否允许**常驻 / 循环**动画（spinner、shimmer、流式光标、脉冲）。
  ///
  /// 两条都要满足：系统没有要求减少动效，且档位是 [SpbMotionTier.full]。
  /// 常驻动画是唯一「一直有帧要传」的动效，故它是降档时被停掉的第一类；
  /// 有限过渡走 [duration]，不受档位影响（减少动效时照样归零）。
  static bool allowContinuousMotion(BuildContext context) =>
      !reduceMotion(context) && tier(context) == SpbMotionTier.full;

  /// 是否允许**表现型**动效与富表面效果：整窗 shared-axis 转场、弹簧动画、
  /// 模糊/背景滤镜这类「每帧大面积混合」的效果。
  ///
  /// 与 [allowContinuousMotion] 是两条不同的成本线：
  ///
  /// - 常驻循环动画的问题在**帧数**（一直有帧要传）；
  /// - 表现型效果的问题在**单帧面积**（整窗双页混合 / 大面模糊），帧数有限。
  ///
  /// 远端会话（[SpbMotionTier.reduced]）两样都关，但**不会**关掉短促淡入与
  /// hover 底色——那些走 [duration]，仍然生效。系统「减少动效」则一律归零。
  ///
  /// 判据：`!reduceMotion && tier == full`。
  static bool allowExpressiveMotion(BuildContext context) =>
      !reduceMotion(context) && tier(context) == SpbMotionTier.full;

  /// 过渡时长：减少动效时归零，否则用传入的令牌（默认 [SpbDuration.normal]）。
  ///
  /// 用于 `AnimatedRotation` / `AnimatedSize` / `Scrollable.ensureVisible`
  /// 这类**接受零时长**的 API。
  static Duration duration(
    BuildContext context, [
    Duration base = SpbDuration.normal,
  ]) => reduceMotion(context) ? Duration.zero : base;

  /// 把 [controller] 滚到 [offset]：减少动效时 `jumpTo`（瞬时到达），
  /// 否则沿用令牌时长做动画。
  ///
  /// ⚠️ **不要**改成 `animateTo(..., duration: Duration.zero)`：那会断言失败。
  ///
  /// 返回的 Future 在两种分支下语义一致（滚动完成/已定位），调用方无需分支。
  static Future<void> scrollTo(
    BuildContext context,
    ScrollController controller,
    double offset, {
    Duration duration = SpbDuration.fast,
    Curve curve = Curves.easeOut,
  }) {
    if (!controller.hasClients) return Future<void>.value();
    if (reduceMotion(context)) {
      controller.jumpTo(offset);
      return Future<void>.value();
    }
    return controller.animateTo(offset, duration: duration, curve: curve);
  }
}

/// 弹簧令牌：**可打断、携带速度**的动效参数。
///
/// ## 为什么除了 [SpbDuration] / [SpbCurves] 还要有弹簧
///
/// 时长 + 曲线描述的是「从 0 走到 1 用多久」，它没有**速度**这个状态：
/// 动画被打断后重新开始，只能从静止重新起步——手指/指针还在动，画面却先
/// 停一下，这就是「网页 transition」和原生手感的区别。
///
/// 弹簧用 `SpringSimulation` 推进：把**当前值 + 当前速度**作为初值，
/// 目标一变就换一条新轨迹（`AnimationController.animateWith`），速度连续、
/// 不跳帧。故 [SpbDuration] 的时长令牌在这里不适用：稳定时间是刚度/阻尼/
/// 初始速度共同决定的**涌现结果**，不是可写死的常量。
///
/// ## 三档的用法与取舍
///
/// | 令牌 | 场景 | 手感 |
/// |---|---|---|
/// | [press] | 按下 / 松开的缩放（`SpbPressable`） | 快、几乎不回弹：收得快，鼠标高频操作不拖沓 |
/// | [settle] | 面板 / 浮层的定位 | 临界阻尼附近：到位即停，不晃 |
/// | [bouncy] | 徽标 / 数字变化这类一次性强调 | 轻微过冲（约 10%），只用在低频反馈 |
///
/// 桌面端鼠标操作频繁，三档都取**高刚度 + 接近临界阻尼**；不要用移动端
/// 那种 300ms+ 的弹性周期（与 `SpbDuration` 的桌面节奏冲突）。
///
/// ⚠️ 弹簧动画同样必须遵守「减少动效」：调用方在 `reduceMotion` 为真时
/// 直接跳目标值，不要 `animateWith`（否则前庭敏感用户照样看到晃动）。
class SpbSpring {
  const SpbSpring._();

  /// 按下 / 松开的缩放：ζ ≈ 0.82，稳定约 0.2s，过冲 < 2%。
  ///
  /// 质量 1、刚度 600、阻尼 40：`ωn = √600 ≈ 24.5`，`ζ = 40 / (2√600) ≈ 0.82`。
  static const SpringDescription press = SpringDescription(
    mass: 1,
    stiffness: 600,
    damping: 40,
  );

  /// 面板 / 浮层定位：ζ ≈ 0.92，稳定约 0.25s，几乎无过冲。
  static const SpringDescription settle = SpringDescription(
    mass: 1,
    stiffness: 300,
    damping: 32,
  );

  /// 一次性强调（徽标 / 数字变化）：ζ ≈ 0.54，过冲约 10%，只用于低频反馈。
  static const SpringDescription bouncy = SpringDescription(
    mass: 1,
    stiffness: 420,
    damping: 22,
  );
}
