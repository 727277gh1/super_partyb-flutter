import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 孪生自建探索群的标识胶囊（对齐 webapp「孪生探索」）。
///
/// 服务端从 `e489d4b2` 起把 `metadata.kind=twin_exploration` 的群放进
/// `/chat/groups` 列表，与用户自己的群混排；不标识会让用户误以为是自己的群。
/// 判定与过滤在 `spb_domain`（`isTwinExplorationGroup` / `twinTargetGroups`），
/// 这里只负责展示。
class TwinExplorationTag extends StatelessWidget {
  const TwinExplorationTag({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      key: const ValueKey('twin-exploration-tag'),
      padding: const EdgeInsets.symmetric(
        horizontal: SpbSpacing.sm,
        vertical: SpbSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(SpbRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.auto_awesome,
            size: SpbSpacing.md,
            color: scheme.onTertiaryContainer,
          ),
          const SizedBox(width: SpbSpacing.xs),
          Text(
            '孪生探索',
            style: SpbType.badge(theme.textTheme)
                ?.copyWith(color: scheme.onTertiaryContainer),
          ),
        ],
      ),
    );
  }
}
