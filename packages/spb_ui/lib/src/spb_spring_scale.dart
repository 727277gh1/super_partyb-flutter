import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'package:spb_design/spb_design.dart';

/// 弹簧驱动的缩放：**可打断、携带速度**的微交互缩放。
///
/// ## 为什么不是 `AnimatedScale`
///
/// `AnimatedScale`（`ImplicitlyAnimatedWidget`）只记「目标值」：目标一变，
/// 它从**当前值**重新开一条时长 + 曲线的 tween，速度归零。按下后立刻松手、
/// 或在收起过程中再次按下，画面会先「停一下」再走——指针/手指还在动，
/// 视觉却断了。这正是网页 `transition` 的手感来源。
///
/// 本组件用 `AnimationController.unbounded` + `SpringSimulation`：目标变化时
/// 以**当前值 + 当前速度**为初值换一条新轨迹（`animateWith`），速度连续，
/// 不跳帧。弹簧参数见 [SpbSpring]（默认 [SpbSpring.press]）。
///
/// ## 减少动效
///
/// `SpbMotion.reduceMotion` 为真时直接跳目标值（`stop` + 赋 `value`），
/// 不启动仿真——前庭敏感用户不该看到任何晃动。运行期从正常切到「减少动效」
/// 时，正在跑的仿真也会在 `didChangeDependencies` 里立刻收敛到目标。
///
/// 本组件只做缩放（合成层，不触发布局），不做尺寸/位置动画。
class SpbSpringScale extends StatefulWidget {
  const SpbSpringScale({
    required this.scale,
    required this.child,
    this.spring = SpbSpring.press,
    this.alignment = Alignment.center,
    super.key,
  });

  /// 目标缩放值（例如按下 0.985、静止 1）。
  final double scale;

  /// 弹簧参数；默认 [SpbSpring.press]（快、几乎不回弹）。
  final SpringDescription spring;

  final Alignment alignment;

  final Widget child;

  @override
  State<SpbSpringScale> createState() => _SpbSpringScaleState();
}

class _SpbSpringScaleState extends State<SpbSpringScale>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: widget.scale,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 系统偏好可能在动画途中翻成「减少动效」：立刻收敛到目标，别让仿真跑完。
    if (SpbMotion.reduceMotion(context) && _controller.isAnimating) {
      _controller.stop();
      _controller.value = widget.scale;
    }
  }

  @override
  void didUpdateWidget(covariant SpbSpringScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scale == widget.scale) return;
    _retarget(widget.scale);
  }

  void _retarget(double target) {
    if (SpbMotion.reduceMotion(context)) {
      _controller.stop();
      _controller.value = target;
      return;
    }
    // 关键：初值取**当前值 + 当前速度**。目标在飞行中变化时速度不归零，
    // 这是与 AnimatedScale 的本质区别。
    _controller.animateWith(
      SpringSimulation(
        widget.spring,
        _controller.value,
        target,
        _controller.velocity,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _controller,
      alignment: widget.alignment,
      child: widget.child,
    );
  }
}

/// 一次性「弹一下」：`trigger` 变化时从 [from] 弹到 1（默认 [SpbSpring.bouncy]）。
///
/// ## 为什么和 [SpbSpringScale] 分开
///
/// [SpbSpringScale] 描述的是「在 A、B 两个**目标值**之间切换」（按下 0.985 ↔
/// 松开 1），目标由调用方持续给出；本组件描述的是一次性**强调**（计数变化时
/// 徽标弹一下）：触发源是一个任意值（如徽标文案），动画自身从 [from] 起跳、
/// 回到 1，调用方不需要知道缩放值。
///
/// 只用于**低频**的一次性反馈（计数 / 状态变化）；列表滚动、悬停这类高频
/// 交互不要用（见 [SpbSpring.bouncy] 的取舍）。
///
/// 减少动效时原样返回 child（不包 ScaleTransition，也不启动仿真）。
class SpbSpringPop extends StatefulWidget {
  const SpbSpringPop({
    required this.trigger,
    required this.child,
    this.from = 0.85,
    this.spring = SpbSpring.bouncy,
    super.key,
  });

  /// 触发值：变化即从 [from] 弹到 1。首次挂载不播（首屏不该弹）。
  final Object? trigger;

  final Widget child;

  /// 起始缩放（越小弹得越明显）。
  final double from;

  final SpringDescription spring;

  @override
  State<SpbSpringPop> createState() => _SpbSpringPopState();
}

class _SpbSpringPopState extends State<SpbSpringPop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (SpbMotion.reduceMotion(context) && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant SpbSpringPop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trigger == widget.trigger) return;
    if (SpbMotion.reduceMotion(context)) {
      _controller.stop();
      _controller.value = 1;
      return;
    }
    _controller.value = widget.from;
    _controller.animateWith(SpringSimulation(widget.spring, widget.from, 1, 0));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (SpbMotion.reduceMotion(context)) return widget.child;
    return ScaleTransition(scale: _controller, child: widget.child);
  }
}
