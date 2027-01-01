import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 一个**尊重系统「减少动效」**的忙碌指示器。
///
/// ## 为什么不能直接用 `CircularProgressIndicator`
///
/// `MediaQuery.disableAnimations` 只影响**有限时长**的过渡；框架**不会**停止
/// `CircularProgressIndicator` 的无限旋转（见 [SpbMotion] 的对照表最后一行）。
/// 前庭敏感用户看到的仍是一个永远转的圈。
///
/// 故减少动效时换成静态沙漏图标——与 `turn_status` / `dispatch_progress`
/// 既有的「spinner → 静态图标」分支同一取向（§6.96 /），这里只是把它
/// 收成一个组件，避免每个调用点各写一遍 `if`。
///
/// ## 尺寸
///
/// 默认 [SpbSpacing.lg]（16）+ 2px 描边：这是全仓最常见的尺寸（按钮内、
/// 行内、状态条内），与原先 `SizedBox(width: 16, height: 16, child:
/// CircularProgressIndicator(strokeWidth: 2))` 逐像素一致。其它尺寸显式传入。
///
/// 减少动效时**不创建**任何动画，故 `pumpAndSettle` 仍能收敛——这正是
/// 减少动效断言要验证的事（一帧到位 vs 仍在途中）。
///
/// 降档（[SpbMotionTier.reduced]，远端桌面）同样退化为静态图标：常驻旋转是
/// 唯一「一直有帧要传」的一类动效（[SpbMotion.allowContinuousMotion]）。
class SpbSpinner extends StatelessWidget {
  const SpbSpinner({
    this.size = SpbSpacing.lg,
    this.strokeWidth = 2,
    this.color,
    this.staticIcon = Icons.hourglass_empty,
    this.semanticsLabel,
    super.key,
  });

  /// 外框边长；同时是静态图标的 `size`。
  final double size;

  /// 仅作用于转圈；静态图标没有描边概念。
  final double strokeWidth;

  /// 为 null 时取 `ProgressIndicatorTheme.color`，再退到 `colorScheme.primary`
  /// （与 `CircularProgressIndicator` 的默认取色一致）。
  final Color? color;

  /// 减少动效时替代转圈的静态图标。
  final IconData staticIcon;

  /// 为 null 时不额外注入语义标签（保持与裸 `CircularProgressIndicator` 一致）。
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final resolvedColor =
        color ??
        ProgressIndicatorTheme.of(context).color ??
        theme.colorScheme.primary;

    final Widget child = SpbMotion.allowContinuousMotion(context)
        ? CircularProgressIndicator(strokeWidth: strokeWidth, color: color)
        : Icon(staticIcon, size: size, color: resolvedColor);

    final Widget boxed = SizedBox(width: size, height: size, child: child);
    final label = semanticsLabel;
    if (label == null) return boxed;
    return Semantics(label: label, child: boxed);
  }
}
