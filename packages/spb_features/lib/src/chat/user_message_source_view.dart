import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';

/// 群聊 `user_message` 来源的展示辅助（图标 / Tooltip / 小徽标）。
///
/// 来源真源是 `ChatEvent.source`，归约到 [UserMessageItem.inputSource]；
/// 这里只做展示映射，不在归约层引入 Flutter 依赖。普通 `user` 不展示徽标
/// （见 [UserMessageInputSource.needsLabel]），避免每条用户消息多一行噪音。
IconData userMessageSourceIcon(UserMessageInputSource source) =>
    switch (source) {
      UserMessageInputSource.twin => Icons.auto_awesome,
      UserMessageInputSource.system => Icons.info_outline,
      UserMessageInputSource.schedule => Icons.schedule,
      UserMessageInputSource.user => Icons.person_outline,
    };

String userMessageSourceTooltip(UserMessageInputSource source) =>
    switch (source) {
      UserMessageInputSource.twin => '由孪生自动生成，不是你本人发送',
      UserMessageInputSource.system => '由系统生成',
      UserMessageInputSource.schedule => '由排程自动触发',
      UserMessageInputSource.user => '用户本人输入',
    };

String userMessageSourceDetailTitle(UserMessageInputSource source) =>
    switch (source) {
      UserMessageInputSource.twin => '孪生输入',
      UserMessageInputSource.system => '系统输入',
      UserMessageInputSource.schedule => '自动输入',
      UserMessageInputSource.user => '用户输入',
    };

String userMessageSourceMessageLabel(UserMessageInputSource source) =>
    switch (source) {
      UserMessageInputSource.twin => '孪生消息',
      UserMessageInputSource.system => '系统消息',
      UserMessageInputSource.schedule => '自动消息',
      UserMessageInputSource.user => '用户消息',
    };

/// 紧凑的来源徽标：图标 + 短标签（“孪生” / “系统” / “自动”）。
///
/// 用于气泡、轮次导航、待办轮次头等位置；调用方按需决定是否只在
/// [UserMessageInputSource.needsLabel] 时渲染。
class UserMessageSourceBadge extends StatelessWidget {
  const UserMessageSourceBadge({super.key, required this.source, this.color});

  final UserMessageInputSource source;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final effectiveColor = color ?? theme.colorScheme.onSurfaceVariant;
    final badge = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          userMessageSourceIcon(source),
          // 图标守卫豁免：与 12px 元数据文字同行，13px 才视觉等高（与归属徽标
          // 同一取向；用 SpbIconSize.inline=16 会把气泡/行内提示撑高）。
          size: 13,
          color: effectiveColor,
        ),
        const SizedBox(width: SpbSpacing.xxs),
        Text(
          source.label,
          style: SpbType.listMeta(theme.textTheme)
              ?.copyWith(color: effectiveColor),
        ),
      ],
    );
    return Tooltip(message: userMessageSourceTooltip(source), child: badge);
  }
}
