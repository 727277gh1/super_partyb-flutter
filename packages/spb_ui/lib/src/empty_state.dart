import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_gradient_orb.dart';
import 'status_surface.dart';

/// 空状态：居中图标 + 文案。
///
/// ## 为什么上提到这里（issue #22）
///
/// 上提前仓库里有 3 份私有实现（对话页 `_EmptyHint`、对话列表页 `_EmptyState`、
/// 搜索页 `_EmptyState`），各自的图标尺寸、间距、文字颜色**互不相同**——用户
/// 在三个页面看到三种观感。本组件统一「居中 + 可选图标 + 弱化色文案」这一结构。
///
/// ## 为什么只收结构与样式，不收文案
///
/// 文案是**页面语义**（「还没有对话」vs「输入关键字搜索消息内容」vs「没有找到
/// 『X』」），属 `spb_features`。组件库不该知道这些，否则每加一个页面就要往
/// 这里塞一个字符串常量。
///
/// ## [icon] 可空
///
/// 对话页的空提示（「还没有对话，输入消息开始吧」）刻意不带图标——它出现在
/// 输入框正上方，加图标会让「引导输入」看起来像「页面出错」。故图标可选。
///
/// ## [action] 可空：主操作 CTA
///
/// 空态不只是「告诉用户这里空」，还应当给出**下一步动作**（新建 / 刷新）。
/// 动作由调用方传入（如 `FilledButton.tonal`，与 `ErrorState` 的重试按钮一致），
/// 组件不自己造按钮：文案与语义都是页面级的，且覆盖矩阵与 `ErrorState`
/// 的 `onRetry` 一致——**不传就不渲染**，所以既有 golden 逐像素不变。
///
/// ## 大字号 / 窄屏不溢出（#126）
///
/// 布局交给 [StatusSurface]：有界高度下居中且可滚，无界高度下按内容自然
/// 布局（嵌在 `ListView` 里时由外层滚动）。理由见该类的文档。
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.message, this.icon, this.action});

  /// 空状态文案。
  final String message;

  /// 图标。null 时只渲染文案。
  ///
  /// 起图标画在一个品牌渐变圆球里（[SpbGradientOrb]）：空状态不是
  /// 错误，但也不应该只是一个没有体积的灰色符号。
  final IconData? icon;

  /// 主操作 CTA（如「新建对话」）。null 时完全不渲染。
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StatusSurface(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            // ：空状态从「裸灰色图标」升为渐变圆球（代码绘制的插画位）。
            SpbGradientOrb(icon: icon, size: SpbSpacing.xxxl * 2),
            const SizedBox(height: SpbSpacing.md),
          ],
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (action != null) ...[
            const SizedBox(height: SpbSpacing.lg),
            action!,
          ],
        ],
      ),
    );
  }
}
