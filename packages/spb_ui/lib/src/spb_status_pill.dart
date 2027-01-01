import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_spring_scale.dart';

/// 胶囊的语气（背景 / 前景角色对）。
///
/// 语气名描述的是**角色**而不是颜色名：主题换掉时调用方不需要改。
enum SpbPillTone {
  /// 中性：归档、未知值、「没什么特别的」。
  neutral,

  /// 次要强调：`secondaryContainer` 那一对（如工作详情的状态胶囊）。
  secondary,

  /// 主要强调：主色容器（进行中、当前项）。
  emphasized,

  /// 正向：完成 / 成功（走 [SpbStatusColors] 的 success 组）。
  positive,

  /// 警告：等你处理 / 即将过期 / 阻塞（走 [SpbStatusColors] 的 warning 组）。
  warning,

  /// 危险：失败（`errorContainer`）。
  danger,
}

(Color, Color) _toneColors(BuildContext context, SpbPillTone tone) {
  final scheme = Theme.of(context).colorScheme;
  final status = SpbStatusColors.of(context);
  return switch (tone) {
    SpbPillTone.neutral => (
      scheme.surfaceContainerHighest,
      scheme.onSurfaceVariant,
    ),
    SpbPillTone.secondary => (
      scheme.secondaryContainer,
      scheme.onSecondaryContainer,
    ),
    SpbPillTone.emphasized => (
      scheme.primaryContainer,
      scheme.onPrimaryContainer,
    ),
    SpbPillTone.positive => (
      status.successContainer,
      status.onSuccessContainer,
    ),
    SpbPillTone.warning => (status.warningContainer, status.onWarningContainer),
    SpbPillTone.danger => (scheme.errorContainer, scheme.onErrorContainer),
  };
}

/// 状态标签胶囊：一行短文字（可带图标），按 [tone] 取底色与前景色。
///
/// ## 为什么上提
///
/// 上提前仓里有 6 处各自手写的同形胶囊（`group_list_tile` 的状态徽标、
/// `twin_common` 的 `TwinStatusChip`、`works_page` / `work_detail_page` 的
/// 状态胶囊…），内边距还不一致。上提后**一处改样式全局生效**，且语气到
/// 颜色的映射只有这一份。
///
/// ## 语义
///
/// 胶囊文字本身就是语义。若视觉文本会被省略号截断（服务端可能下发未知状态
/// 的原始 wire 值），传 [semanticsLabel] 把完整值交给读屏——`excludeSemantics`
/// 保证不重复朗读（`works_page` / `work_detail_page` 原有行为）。
class SpbStatusPill extends StatelessWidget {
  const SpbStatusPill({
    required this.label,
    this.tone = SpbPillTone.neutral,
    this.icon,
    this.semanticsLabel,
    super.key,
  });

  final String label;
  final SpbPillTone tone;

  /// 可选的前导图标（用 [SpbIconSize.inline]）。
  final IconData? icon;

  /// 非空时作为整块胶囊的读屏标签（并排除内部文本的语义）。
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = _toneColors(context, tone);
    final textTheme = Theme.of(context).textTheme;
    final style = SpbType.badge(textTheme)?.copyWith(color: fg);
    final labelWidget = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );

    final Widget pill = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SpbSpacing.sm,
        vertical: SpbSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(SpbRadius.pill),
      ),
      child: icon == null
          ? labelWidget
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: SpbIconSize.inline, color: fg),
                const SizedBox(width: SpbSpacing.xxs),
                labelWidget,
              ],
            ),
    );

    final semantics = semanticsLabel;
    if (semantics == null) return pill;
    return Semantics(label: semantics, excludeSemantics: true, child: pill);
  }
}

/// 计数徽标：更窄的内边距 + 等宽数字字号（`SpbType.badgeCount`）。
///
/// 与 [SpbStatusPill] 分开是因为两者是**不同的一族**：状态标签用
/// `SpbType.badge`（12 / w500）、内边距 `sm/xxs`；计数徽标用
/// `SpbType.badgeCount`（12 / w500 + 零字距）、内边距 `xs/1`，且有最小宽度
/// 保证单个数字也是圆的。把它们塞进一个 `dense` 开关只会让两处都变难读。
class SpbCountBadge extends StatelessWidget {
  const SpbCountBadge({
    required this.label,
    this.tone = SpbPillTone.secondary,
    super.key,
  });

  final String label;
  final SpbPillTone tone;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = _toneColors(context, tone);
    return SpbSpringPop(
      // 计数变化时弹一下（低频强调）；首次挂载不播。
      trigger: label,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.xs,
          // 半档（1px）：胶囊高度靠字高撑，多一分就显胖。
          vertical: SpbSpacing.xxs / 2,
        ),
        constraints: const BoxConstraints(minWidth: SpbSpacing.lg),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(SpbRadius.pill),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: SpbType.badgeCount(Theme.of(context).textTheme)
              ?.copyWith(color: fg),
        ),
      ),
    );
  }
}
