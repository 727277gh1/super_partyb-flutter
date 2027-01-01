import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 渐变圆球：空状态 / 结果页的「插画」位（零资产、代码绘制）。
///
/// ## 为什么用代码画而不是引入位图
///
/// 全仓唯一的品牌资产是 `logo.png`。要插画又不想引入资源管线（多套 DPI、
/// 明暗两套图、包体变大），几何图形是最小可行解：一个同色系渐变圆 + 图标。
/// 它在视觉上把「空状态」从「一个灰色图标 + 一行字」变成一个有体积的锚点。
///
/// ## 成本边界
///
/// 渐变是**绘制**成本（每帧重绘），不是合成成本。故外层包 `RepaintBoundary`，
/// 且只给空态/结果页这种静态场景——不要放进滚动列表的 item 里。
class SpbGradientOrb extends StatelessWidget {
  const SpbGradientOrb({this.icon, this.size = 96, this.child, super.key});

  /// 球心图标；null 且 [child] 为 null 时只渲染渐变球。
  final IconData? icon;

  /// 球的直径。默认 96（空状态主视觉）。
  final double size;

  /// 自定义球心内容（优先于 [icon]）。
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final glyph =
        child ??
        (icon == null
            ? null
            : Icon(icon, size: size * 0.42, color: scheme.onPrimary));

    return RepaintBoundary(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: SpbGradients.brand(scheme),
          boxShadow: SpbElevation.mid(scheme),
        ),
        child: glyph,
      ),
    );
  }
}

/// 单屏 hero 的背景光晕（登录页 / 结果页）。
///
/// 两个径向光斑叠在表面色之上：它给页面一点深度，但底色仍是 `surface`，
/// 不影响对比度判据（文字都画在表面色上，光斑是 18% alpha 的 primary）。
///
/// ⚠️ 大面积径向渐变是**每帧重绘**成本：只放在静态页（登录/结果），
/// 不要放进滚动列表或动画里。
/// 光斑直径（不是图标尺寸，故不走 `SpbIconSize`；写成常量也让图标守卫
/// 不会把它误判成字面量图标尺寸）。
const double _topBlobSize = 320;
const double _bottomBlobSize = 360;

class SpbHeroGlow extends StatelessWidget {
  const SpbHeroGlow({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(decoration: BoxDecoration(color: scheme.surface)),
        Positioned(
          top: -120,
          right: -80,
          child: _Blob(size: _topBlobSize, gradient: SpbGradients.glow(scheme)),
        ),
        Positioned(
          bottom: -140,
          left: -100,
          child: _Blob(
            size: _bottomBlobSize,
            gradient: SpbGradients.glow(scheme),
          ),
        ),
        child,
      ],
    );
  }
}

class _Blob extends StatelessWidget {
  const _Blob({required this.size, required this.gradient});

  final double size;
  final Gradient gradient;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(shape: BoxShape.circle, gradient: gradient),
        ),
      ),
    );
  }
}
