import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

import 'spb_pressable.dart';

/// 默认由主题决定表面层级和描边。仅整卡可点时添加交互层。
///
/// [color] / [margin] / [shape] 只在语义表面需要偏离主题默认值时传入：
/// 例如确认卡的 `secondaryContainer` 或嵌套面板的紧凑间距。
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
    final theme = CardTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: margin ?? EdgeInsets.zero,
      elevation: 0,
      color: color ?? theme.color ?? scheme.surfaceContainer,
      shape:
          shape ??
          theme.shape ??
          RoundedRectangleBorder(
            borderRadius: SpbRadius.cardAll,
            side: BorderSide(color: scheme.outlineVariant),
          ),
      semanticContainer: _semanticContainer,
      child: onTap == null ? child : SpbPressable(onTap: onTap, child: child),
    );
  }
}
