import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_surface.dart';

/// 玻璃表面：浮在内容之上的半透明面板（背景模糊 + 透出下层内容）。
///
/// ## 为什么按档位分叉
///
/// `BackdropFilter` 每帧要对面板覆盖的**整块区域**做离屏模糊 + 混合，是本仓
/// 最贵的一类绘制（与 `docs/design-decisions/chat.md` §6.74 里整窗转场被裁的
/// 成本同源）。故只在**本机全量档**（[SpbMotion.allowExpressiveMotion]）启用；
/// 远端降档 / 减少动效回退为**不透明表面**——形状、圆角、阴影都不变，只少模糊。
///
/// ## 与 [SpbSurface] 的分工
///
/// [SpbSurface] 是不透明的页面内表面（卡片 / 嵌套 / 浮层）；
/// 本组件是**浮在动态内容上方**的玻璃表面（轮次刻度面板、命令面板式弹层）。
/// 两者共用 [SpbSurfaceLevel] 决定阴影档位。
class SpbGlassSurface extends StatelessWidget {
  const SpbGlassSurface({
    required this.child,
    this.level = SpbSurfaceLevel.overlay,
    this.borderRadius = SpbRadius.cardAll,
    this.color,
    this.opacity = 0.88,
    this.blurSigma = 18,
    this.padding,
    this.margin,
    this.border,
    super.key,
  });

  final Widget child;

  /// 阴影档位（`card` 轻投影 / `nested` 无投影 / `overlay` 浮层投影）。
  final SpbSurfaceLevel level;

  final BorderRadius borderRadius;

  /// 玻璃底色（不透明基准色）；默认 `surfaceContainerHigh`。
  final Color? color;

  /// 全量档下底色保留的不透明度；1.0 等于不透明。
  final double opacity;

  /// 背景模糊半径（σ）。越大越「毛玻璃」，成本也越高。
  final double blurSigma;

  final EdgeInsetsGeometry? padding;

  final EdgeInsetsGeometry? margin;

  final BoxBorder? border;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = color ?? scheme.surfaceContainerHigh;
    final expressive = SpbMotion.allowExpressiveMotion(context);
    final shadows = switch (level) {
      SpbSurfaceLevel.card => SpbElevation.low(scheme),
      SpbSurfaceLevel.nested => const <BoxShadow>[],
      SpbSurfaceLevel.overlay => SpbElevation.high(scheme),
    };

    Widget content = padding == null
        ? child
        : Padding(padding: padding!, child: child);

    // 底色必须画在 **Material 自己身上**，不能另包一层 ColoredBox：
    // `ListTile` 会把 ink 画到最近的 `Material` 上，中间夹一层 ColoredBox
    // 会遮住 ink，框架直接断言「ink 可能看不见」。
    final Widget material = Material(
      color: expressive ? base.withValues(alpha: opacity) : base,
      child: content,
    );
    if (expressive) {
      content = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: material,
      );
    } else {
      content = material;
    }

    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: shadows,
        border: border,
      ),
      // 阴影画在 ClipRRect **外面**，否则投影会被裁掉；模糊层在**里面**，
      // 否则模糊会溢出圆角。
      child: ClipRRect(borderRadius: borderRadius, child: content),
    );

    if (margin != null) {
      surface = Padding(padding: margin!, child: surface);
    }

    return surface;
  }
}
