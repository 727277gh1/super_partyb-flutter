import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 块级内容切换时的一次性淡入（+ 轻微上移）。
///
/// ## 用在哪、不用在哪
///
/// **用于**「一整块内容被换掉」：对话列表切换过滤条件、搜索结果换了一批。
/// 硬切会让新内容「啪」地出现，看不出是「同一块区域换了内容」。
///
/// **不要**用于对话页的行根节点：那里包一层 `Opacity` 会把行的
/// 根渲染对象从 `RenderRepaintBoundary` 换成 `RenderOpacity`（长对话滚动的
/// 重绘边界随之失效），还会插进 `TimelineRowMeasure` 与 `SelectionContainer`
/// 的注册顺序之间。列表的错峰入场请用 [SpbEntranceFade]。
///
/// ## 判据
///
/// - 减少动效（`SpbMotion.duration` 归零）时**直接返回 child**；
/// - 只做 opacity + 位移（合成层，不触发布局与绘制）——调用方负责给**稳定
///   key**（内容标识），这样内容没换时不会重播。
class SpbFadeIn extends StatelessWidget {
  const SpbFadeIn({required this.child, this.slide = SpbSpacing.xs, super.key});

  final Widget child;

  /// 起始下移量（像素），到 0 结束。
  final double slide;

  @override
  Widget build(BuildContext context) {
    final duration = SpbMotion.duration(context, SpbDuration.normal);
    if (duration == Duration.zero) return child;

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: SpbCurves.standard,
      child: child,
      builder: (context, value, child) => Opacity(
        opacity: value,
        // 动画期间（opacity 0）也要保留语义：`RenderOpacity` 默认在 0 时把子树
        // 的语义整个摘掉，读屏用户会在淡入期间读不到任何内容（实测
        // `accessibility_test` 的 customSemanticsActions 断言因此失败）。
        alwaysIncludeSemantics: true,
        child: Transform.translate(
          offset: Offset(0, (1 - value) * slide),
          child: child,
        ),
      ),
    );
  }
}
