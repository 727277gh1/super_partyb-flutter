import 'package:flutter/material.dart';

/// 品牌渐变：**同色系**（`primary` → 提亮变体），只用于 hero 区域。
///
/// ## 为什么从 `primary` 派生，而不是写死色值
///
/// 颜色真源仍是 webapp 的 `globals.css`。渐变若写死两个色值，
/// 改品牌色时这里会静默漂移；从 `ColorScheme.primary` 派生则明暗两套自动成立。
///
/// ## 为什么是「同色系」而不是双色对撞
///
/// 品牌色里有青（`primary`）、橙（`highlight`）、紫（`aiAgent`）三组，两两
/// 相撞会变成促销横幅的语言。同色系渐变（明度差一档）只在「hero 区域」给
/// 一点体积感，不改变品牌调性。
///
/// ## 使用边界（判据，不是建议）
///
/// - **只用于 hero 区域**：登录页、空状态插画底、结果页主标题区；
/// - **不进列表、不进卡片、不做页面整屏背景**——大面积渐变会与「颜色只承担
///   状态语义」（T11）冲突，且每帧重绘（不是合成层）；
/// - 使用时用 `RepaintBoundary` 包一层（渐变是绘制成本，不是合成成本）。
class SpbGradients {
  const SpbGradients._();

  /// 品牌主渐变：`primary` → 提亮 12% 的同色系。`topLeft → bottomRight`。
  static LinearGradient brand(ColorScheme scheme) => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [scheme.primary, lighter(scheme.primary, 0.12)],
  );

  /// 背景光斑：`primary` 18% → 透明（径向）。用于登录页这类单屏 hero 的
  /// 「光晕」——它给页面一点深度，但不会让底色偏离表面色。
  static RadialGradient glow(ColorScheme scheme) => RadialGradient(
    colors: [
      scheme.primary.withValues(alpha: 0.18),
      scheme.primary.withValues(alpha: 0),
    ],
  );

  /// 把 [color] 的明度抬高 [amount]（0–1），保留色相与饱和度。
  ///
  /// 不用 `Color.lerp(color, white, t)`：深色主题下 `onPrimary` 是深色，
  /// 混合会把「提亮」变成「变暗」；HSL 的明度操作对两套主题方向一致。
  static Color lighter(Color color, double amount) {
    final hsl = HSLColor.fromColor(color);
    return hsl
        .withLightness((hsl.lightness + amount).clamp(0.0, 1.0))
        .toColor();
  }
}
