import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_pulse.dart';

/// 脉动表面：按 0→1→0 的相位往复，调用方用 [builder] 把相位插成颜色/透明度。
///
/// ## 为什么单独成一个组件
///
/// `SpbSkeleton` 的脉动原先只服务于骨架占位。同一「有东西在加载 /
/// 在动」的语义在别处（进度条、流式指示、图片占位）也要用，若各处自己写
/// `AnimationController`，就会各自决定「减少动效时怎么办」——那正是
/// 点过名的错法。这里把循环动画的**唯一判据**
/// （[SpbMotion.allowContinuousMotion]）收进组件内部，调用点不写分支。
///
/// 减少动效或降档（[SpbMotionTier.reduced]）时：**不订阅**相位源，直接给
/// `t = 0`，`pumpAndSettle` 能收敛，也不产生常驻帧。
///
/// ## 为什么相位来自共享源，而不是每个块一个 controller
///
/// 一屏骨架有十几个块（6 行 × 2 条线，加上列表行），若各自持有一个
/// `AnimationController`：相位不统一（懒加载 / 滚回的行从 t=0 重新起步，
/// 整片骨架明暗错开，滚动时像噪点闪），ticker 数量也随块数线性增长。
/// 相位源见 [SpbPulse]：全进程共享一个 [Ticker] + 一个相位，
/// 所有块同一帧同明同暗；没有订阅者时 ticker 停止。
///
/// ## 为什么周期用 [SpbDuration.pulse]，而不是 `SpbDuration.normal`
///
/// 早先这里把 `SpbDuration.normal`（220ms）当半周期用（`repeat(reverse: true)`），
/// 全周期只有 440ms——比设计令牌给循环动画的 [SpbDuration.pulse]（1200ms）
/// 快 2.7 倍，观感是闪灯而不是呼吸。另外相位用**余弦**而不是线性三角波：
/// 后者在 0 / 1 两端速度瞬间反向，看起来一顿一顿。
class SpbShimmer extends StatefulWidget {
  const SpbShimmer({required this.builder, super.key});

  /// 用插值系数（0 → 1 → 0）构建子组件。
  final Widget Function(BuildContext context, double t) builder;

  @override
  State<SpbShimmer> createState() => _SpbShimmerState();
}

class _SpbShimmerState extends State<SpbShimmer> {
  bool? _animated;
  bool _subscribed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // TickerMode 也要看：被覆盖的后台路由不该继续驱动共享相位。
    // 两者都是 InheritedWidget 依赖，变化会重新走本方法。
    final animated =
        SpbMotion.allowContinuousMotion(context) &&
        TickerMode.valuesOf(context).enabled;
    if (_animated == animated) return;

    _animated = animated;
    if (animated) {
      if (!_subscribed) {
        SpbPulse.attach();
        _subscribed = true;
      }
    } else if (_subscribed) {
      SpbPulse.detach();
      _subscribed = false;
    }
  }

  @override
  void dispose() {
    if (_subscribed) {
      SpbPulse.detach();
      _subscribed = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_animated != true) return widget.builder(context, 0);

    return AnimatedBuilder(
      animation: SpbPulse.phase,
      builder: (context, _) =>
          widget.builder(context, SpbPulse.wave(SpbPulse.phase.value)),
    );
  }
}
