import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 列表条目的错峰入场：淡入 + 轻微上移。
///
/// ## 判据（的「动效与减少动效」）
///
/// - 首项（`index == 0`）**不包动画**：它已经在屏幕上，再淡入一次只会让首屏
///   看起来「晚到」；
/// - 后续条目按 [SpbDuration.stagger] 错峰，最多 [maxStaggerSteps] 档
///   （上限 160ms），总时长仍取 `SpbDuration.normal`，区间起点封顶在 0.8；
/// - 减少动效时**直接返回 child**（不做一帧 0→1 的 Opacity）：没有动画就
///   不要付那一层的成本，`pumpAndSettle` 也能收敛。
///
/// ## 为什么只做 opacity + 位移
///
/// 两者都在合成层（`RenderOpacity` / `RenderTransform`），不触发布局与绘制；
/// 与 webapp 的 `transition`（每帧重绘样式）相比，这是 Flutter 侧的成本优势。
/// 不要在这里加 `ClipRect` / 模糊 / 阴影——那会让每个条目多一层 saveLayer。
///
/// 调用方负责给**稳定 key**（按条目 id），这样列表刷新时已入场的条目不会重播。
class SpbEntranceFade extends StatelessWidget {
  const SpbEntranceFade({
    required this.index,
    required this.child,
    this.maxStaggerSteps = 4,
    super.key,
  });

  /// 该条目在列表中的位置（0 起）。
  final int index;

  /// 错峰档数上限（每档 [SpbDuration.stagger]）。
  final int maxStaggerSteps;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (index <= 0) return child;
    final duration = SpbMotion.duration(context, SpbDuration.normal);
    if (duration == Duration.zero) return child;

    final steps = index.clamp(0, maxStaggerSteps);
    final stagger = SpbDuration.stagger * steps;
    final start = (stagger.inMicroseconds / duration.inMicroseconds).clamp(
      0.0,
      0.8,
    );

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Interval(start, 1, curve: SpbCurves.standard),
      child: child,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, (1 - value) * SpbSpacing.sm),
          child: child,
        ),
      ),
    );
  }
}
