import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 规则标题的共享元素（列表卡片 → 执行记录页 AppBar）。
///
/// ## 为什么要自定义 `flightShuttleBuilder`
///
/// 两处标题的字号不是同一档：列表行是 [SpbType.rowTitle]（桌面 14 / 移动 16），
/// 页面标题是 [SpbType.pageTitle]（桌面 28 / 移动 26）。默认的 Hero 飞行
/// shuttle 直接拿目标 child 渲染，字号会在起飞那一帧**跳变**，看起来像
/// 「字突然放大」而不是「飞过去」。故飞行中用 `TextStyle.lerp` 按动画插值
/// 两端的样式（字号 / 字重 / 颜色一起过渡）。
///
/// ## 减少动效
///
/// 飞行同样属于表现型动效：`SpbMotion.reduceMotion` 为真时**不包 Hero**，
/// 直接返回 `Text`——路由切换本身已由平台/主题处理。
class HabitTitleHero extends StatelessWidget {
  const HabitTitleHero({
    required this.habitId,
    required this.label,
    required this.style,
    super.key,
  });

  /// 规则 id（用于生成跨路由一致的 Hero tag）。
  final String habitId;

  /// 展示文本（`topic_key` 换分隔符后的标签）。
  final String label;

  /// 两端各自的标题样式（显式传入，飞行时按它插值）。
  final TextStyle? style;

  /// 两端必须用同一个 tag 才会配对飞行。
  static Object tagOf(String habitId) => ('habit-title', habitId);

  @override
  Widget build(BuildContext context) {
    final text = Text(
      label,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    if (SpbMotion.reduceMotion(context)) return text;
    return Hero(
      tag: tagOf(habitId),
      flightShuttleBuilder:
          (flightContext, animation, direction, fromContext, toContext) {
            final from = _styleOf(fromContext) ?? const TextStyle();
            final to = _styleOf(toContext) ?? from;
            return Material(
              type: MaterialType.transparency,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle.lerp(from, to, animation.value),
                ),
              ),
            );
          },
      child: Material(type: MaterialType.transparency, child: text),
    );
  }

  /// 从 Hero 的 child（本组件固定为 `Material(child: Text)`）读回显式样式。
  static TextStyle? _styleOf(BuildContext heroContext) {
    final widget = heroContext.widget;
    if (widget is! Hero) return null;
    final child = widget.child;
    if (child is Material && child.child is Text) {
      return (child.child! as Text).style;
    }
    return null;
  }
}
