import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_surface.dart';

/// 卡片：页面上的主要内容块。
///
/// ## ：从「零 elevation + 描边」改成「分层 + 轻投影」
///
/// 旧实现是 `Card(elevation: 0, side: outlineVariant)`——与 webapp 的
/// `border` 卡片同构，是「网页感」最直接的一条。现在它委托给 [SpbSurface]
/// （`SpbSurfaceLevel.card`）：`surfaceContainerLow` + [SpbElevation.low]，
/// **不加描边**。需要描边的分组场景用 `SpbSurfaceLevel.nested`。
///
/// [shape] 仍被接受（历史参数）：只取其中的圆角，描边由层级决定。
class SpbCard extends StatelessWidget {
  const SpbCard({
    super.key,
    required this.child,
    this.onTap,
    this.color,
    this.margin,
    this.shape,
  }) : _semanticContainer = true;

  /// 卡内各行、开关或按钮独立响应，不把它们合并成整卡操作。
  const SpbCard.group({
    super.key,
    required this.child,
    this.color,
    this.margin,
    this.shape,
  }) : onTap = null,
       _semanticContainer = false;

  final Widget child;
  final VoidCallback? onTap;
  final Color? color;
  final EdgeInsetsGeometry? margin;
  final ShapeBorder? shape;
  final bool _semanticContainer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cardTheme = CardTheme.of(context);

    var radius = SpbRadius.cardAll;
    final effectiveShape = shape ?? cardTheme.shape;
    if (effectiveShape is RoundedRectangleBorder) {
      final borderRadius = effectiveShape.borderRadius;
      if (borderRadius is BorderRadius) radius = borderRadius;
    }

    return SpbSurface(
      level: SpbSurfaceLevel.card,
      color: color ?? cardTheme.color ?? scheme.surfaceContainerLow,
      margin: margin,
      borderRadius: radius,
      onTap: onTap,
      semanticContainer: _semanticContainer,
      child: child,
    );
  }
}
