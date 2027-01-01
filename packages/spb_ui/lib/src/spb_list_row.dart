import 'package:flutter/material.dart';

/// 标准列表行。沿用 ListTileTheme 的平台密度、间距和字号，保留原生交互语义。
class SpbListRow extends ListTile {
  const SpbListRow({
    super.key,
    required Widget super.title,
    super.leading,
    super.subtitle,
    super.trailing,
    super.isThreeLine,
    super.dense,
    super.enabled,
    super.selected,
    super.focusNode,
    super.autofocus,
    super.shape,
    super.minTileHeight,
    super.contentPadding,
    super.onTap,
  });
}
