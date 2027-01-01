import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 一次性提示的语义等级。
enum HintKind { info, warn, error }

/// 一次性提示内容。
///
/// ## 为什么是「数据 + 独立渲染组件」而不是一个 Widget
///
/// 提示文案是在**异步回调里**产生的（提交成功/失败、附件超限），而那时不该
/// 直接构造 Widget——页面只需要记下「当前该显示什么」，渲染交给 build。
/// 把文案与等级抽成一个不可变值对象，页面状态里就能只存 `Hint?`。
///
/// 上提前本仓库有两份**逐字节相同**的私有实现（悬浮输入窗 / 快速提交页），
/// 各 98 字节——这是本次上提里唯一真正的重复代码。
class Hint {
  const Hint(this.text, this.kind, {this.icon, this.shortLabel});

  final String text;
  final HintKind kind;

  /// 可选的具体图标；null 时由渲染组件按 [kind] 选默认图标。
  final IconData? icon;

  /// 助手页用的紧凑标签；完整语义仍由 [text] 承担。
  final String? shortLabel;
}

/// 内联提示行：图标 + 省略文本，颜色随 [HintKind] 变化。
///
/// ## 为什么整行是一个 `liveRegion` 语义节点
///
/// 提示是**异步结果**（提交失败、附件超限、网络不可用），出现时用户的目光
/// 多半还在输入框或按钮上。屏幕阅读器若不播报，视障用户只会发现「点了发送
/// 什么都没发生」。图标只是装饰，语义由整行文案承担，故合并成一个节点。
class HintLine extends StatelessWidget {
  const HintLine({
    super.key,
    required this.hint,
    this.maxLines,
    this.textStyle,
  });

  final Hint hint;

  /// 文本行数上限；null（默认）表示不限制，保持既有渲染。
  ///
  /// 需要封顶的宿主是**高度贴合内容**的窗口（悬浮输入窗）：那里一条不封顶的
  /// 长错误会把窗口撑高一截，下次成功又缩回去，表现为「窗口自己跳」。
  final int? maxLines;

  /// 文本样式覆盖；null（默认）沿用 `bodySmall`。
  ///
  /// 只给「提示即唯一错误出口」的宿主调大（悬浮输入窗），默认层级不变——
  /// 提示在聊天页只是旁注，在悬浮窗里是「为什么发不出去」的全部说明。
  /// 颜色始终由 [HintKind] 决定，传入样式的 `color` 会被覆盖。
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = SpbStatusColors.of(context);
    final textTheme = Theme.of(context).textTheme;

    // 三个等级各自的图标与颜色。`warn` 走 `warning`、`info` 走 `info`：
    // 上提前 `warn` 在本组件用 `secondary`、在 `assistant_page` 用 `tertiary`，
    // 同一语义两处不同色（`tertiary` 同时背着「正向」与「警告」，见
    // [SpbStatusColors] 类文档）。
    final (IconData defaultIcon, Color color) = switch (hint.kind) {
      HintKind.info => (Icons.info_outline, status.info),
      HintKind.warn => (Icons.warning_amber_outlined, status.warning),
      HintKind.error => (Icons.error_outline, scheme.error),
    };
    final icon = hint.icon ?? defaultIcon;

    return Semantics(
      // 整行播报（见类文档）：`excludeSemantics` 让图标不单独成一个节点。
      liveRegion: true,
      label: hint.text,
      excludeSemantics: true,
      child: Row(
        children: [
          Icon(icon, size: SpbSpacing.lg, color: color),
          const SizedBox(width: SpbSpacing.xs),
          Expanded(
            child: Text(
              hint.text,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: (textStyle ?? textTheme.bodySmall)?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
