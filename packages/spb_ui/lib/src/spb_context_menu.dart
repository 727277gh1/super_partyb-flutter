import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

import 'spb_overlay.dart';

/// 上下文菜单的一项。
@immutable
class SpbContextMenuItem {
  const SpbContextMenuItem({
    required this.label,
    required this.onSelected,
    this.icon,
    this.enabled = true,
    this.danger = false,
  });

  /// 菜单文案。
  final String label;

  /// 选中后的回调。
  final VoidCallback onSelected;

  /// 可选的前置图标。
  final IconData? icon;

  /// 是否可用（false 时灰显且不可点）。
  final bool enabled;

  /// 是否危险操作（用 `error` 色标出）。
  final bool danger;
}

/// 在指针位置弹出上下文菜单（桌面右键 / 移动端长按）。
///
/// ## 为什么收成一个入口
///
/// 右键菜单此前散落在 `SpbPressable.onSecondaryTapDown` 的调用点，每处各自
/// 拼 `showMenu` 的定位、动画与条目样式。收口后：
/// - 定位统一按指针位置（[globalPosition]）；
/// - 打开动画统一走 [spbOverlayAnimationStyle]（与其它弹层同节奏）；
/// - 条目样式统一（图标尺寸令牌、危险项用 `error` 色）。
///
/// 平台判据在 [SpbPlatformStyle.contextMenuOnSecondaryTap]：桌面端右键触发，
/// 移动端由调用方接长按（`SpbPressable.onLongPressStart`）。
Future<void> showSpbContextMenu({
  required BuildContext context,
  required Offset globalPosition,
  required List<SpbContextMenuItem> items,
}) async {
  if (items.isEmpty) return;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final scheme = Theme.of(context).colorScheme;

  final selected = await showMenu<int>(
    context: context,
    // 以指针位置为锚点：菜单左上角贴指针（超出屏幕时由 showMenu 自行夹回）。
    position: RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
      Offset.zero & overlay.size,
    ),
    popUpAnimationStyle: spbOverlayAnimationStyle(context),
    items: [
      for (final (index, item) in items.indexed)
        PopupMenuItem<int>(
          value: index,
          enabled: item.enabled,
          child: Row(
            children: [
              if (item.icon != null) ...[
                Icon(
                  item.icon,
                  size: SpbIconSize.list,
                  color: item.danger ? scheme.error : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: SpbSpacing.sm),
              ],
              Text(
                item.label,
                style: TextStyle(color: item.danger ? scheme.error : null),
              ),
            ],
          ),
        ),
    ],
  );
  if (selected == null || selected < 0 || selected >= items.length) return;
  items[selected].onSelected();
}
