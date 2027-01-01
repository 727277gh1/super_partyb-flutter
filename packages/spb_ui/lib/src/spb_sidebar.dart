import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

import 'spb_pressable.dart';
import 'spb_status_pill.dart';
import 'vertical_list_focus.dart';

/// 侧栏导航项。
@immutable
class SpbSidebarDestination {
  const SpbSidebarDestination({
    required this.id,
    required this.label,
    required this.icon,
    this.selectedIcon,
    this.badgeLabel,
    this.group,
  });

  /// 稳定标识（选中判定与回调都按它比对，不用 index）。
  final String id;

  /// 文案（折叠成窄轨时进 tooltip / 无障碍标签）。
  final String label;

  final IconData icon;

  /// 选中态图标；null 时沿用 [icon]。
  final IconData? selectedIcon;

  /// 角标文案（例如待确认计数）；null 不显示。
  final String? badgeLabel;

  /// 分组标题（例如「会话」「工作」）；null 表示该条目不归入带标题的分组。
  ///
  /// 相邻且标题相同的条目合成一段：段首画小标题，段与段之间画分隔线。
  /// 整张表**没有任何**条目带分组时保持扁平列表（桌面侧栏原样）。
  final String? group;
}

/// 桌面侧栏：一列导航目的地，选中态用 `secondaryContainer`。
///
/// ## 为什么不用 `NavigationRail` / `NavigationDrawer`
///
/// 两者都是 Material 组件：`NavigationRail` 强制 72dp 窄轨且选中指示器是
/// pill（M3 触屏语言），`NavigationDrawer` 是移动端抽屉的样式。桌面原生侧栏
/// （macOS Source List / Windows NavigationView / GNOME 侧栏）是「整行浅底
/// 高亮 + 左对齐图标文字」，故自建，只借用本仓的 [SpbPressable] 反馈。
///
/// 折叠（[collapsed]）时只留图标并挂 [Tooltip]：窄窗下仍可导航，不需要汉堡
/// 按钮去改每个页面的 AppBar。
class SpbSidebar extends StatelessWidget {
  const SpbSidebar({
    required this.destinations,
    required this.selectedId,
    required this.onSelected,
    this.collapsed = false,
    this.width = 224,
    this.header,
    this.footer,
    this.contentPadding = EdgeInsets.zero,
    this.rowMinHeight,
    super.key,
  });

  final List<SpbSidebarDestination> destinations;
  final String selectedId;
  final ValueChanged<String> onSelected;

  /// 折叠成图标窄轨（宽度取 [collapsedWidth]）。
  final bool collapsed;

  /// 展开时的宽度。
  final double width;

  /// 顶部附加区（如品牌/工作区切换）。
  final Widget? header;

  /// 底部附加区（如账号/版本）。
  final Widget? footer;

  /// 内容安全边距（背景仍铺满整块侧栏/抽屉面板）。
  ///
  /// 移动抽屉用系统安全区（状态栏 / 手势条）传它：面板底色要延伸到屏幕
  /// 顶底（不能露一条内容缝），但第一项不能压在状态栏下面。
  final EdgeInsetsGeometry contentPadding;

  /// 单行最小高度；null 用内边距自然高度（桌面密度）。
  ///
  /// 移动端抽屉传 48：触屏命中区不该小于 Material 的最小触控尺寸。
  final double? rowMinHeight;

  /// 折叠窄轨宽度（与 macOS / Windows 的 compact 侧栏同量级）。
  static const double collapsedWidth = 64;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 侧栏是**外壳**：有系统外壳色（macOS 窗口底色 / Windows Mica 基色 /
    // Android 动态中性色 / iOS 分组底）时用它，读不到回退品牌表面色。
    // 内容区仍是品牌色板——这是「外壳跟系统、内容跟品牌」的分界。
    final style = SpbPlatformStyle.of(context);
    // 只有真的带分组标题时才画分组装饰：桌面侧栏与既有调用方保持扁平列表。
    final grouped = !collapsed && destinations.any((d) => d.group != null);
    final children = <Widget>[];
    String? lastGroup;
    var firstSection = true;
    for (final (index, destination) in destinations.indexed) {
      if (grouped) {
        final group = destination.group;
        if (group != lastGroup) {
          if (!firstSection) {
            children.add(
              Divider(
                height: SpbSpacing.lg,
                thickness: 1,
                indent: SpbSpacing.md,
                endIndent: SpbSpacing.md,
                color: SpbLine.hairline(scheme),
              ),
            );
          }
          if (group != null) {
            children.add(
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  SpbSpacing.md,
                  SpbSpacing.xs,
                  SpbSpacing.md,
                  SpbSpacing.xs,
                ),
                child: Text(
                  group,
                  style: SpbType.badge(theme.textTheme)?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            );
          }
          lastGroup = group;
          firstSection = false;
        }
      }
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: SpbSpacing.xxs),
          child: SpbVerticalListFocus.item(
            context,
            key: ValueKey(('sidebar', destination.id)),
            index: index,
            builder: (focusNode) => _SidebarRow(
              destination: destination,
              selected: destination.id == selectedId,
              collapsed: collapsed,
              focusNode: focusNode,
              minHeight: rowMinHeight,
              onTap: () => onSelected(destination.id),
            ),
          ),
        ),
      );
    }
    return Material(
      color: style.chromeBackground(scheme),
      child: SizedBox(
        width: collapsed ? collapsedWidth : width,
        child: Padding(
          padding: contentPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (header != null) header!,
              Expanded(
                child: SpbVerticalListFocus(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SpbSpacing.sm,
                      vertical: SpbSpacing.sm,
                    ),
                    children: children,
                  ),
                ),
              ),
              if (footer != null) footer!,
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarRow extends StatelessWidget {
  const _SidebarRow({
    required this.destination,
    required this.selected,
    required this.collapsed,
    required this.focusNode,
    required this.minHeight,
    required this.onTap,
  });

  final SpbSidebarDestination destination;
  final bool selected;
  final bool collapsed;
  final FocusNode? focusNode;
  final double? minHeight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = SpbPlatformStyle.of(context);
    final chrome = style.chromeSurface;
    // 选中行底色：有系统外壳色时用强调色叠在**外壳色**上（原生侧栏的
    // 选区是强调色染的），否则沿用品牌 `secondaryContainer`。
    final selectedBackground = chrome == null
        ? scheme.secondaryContainer
        : Color.alphaBlend(scheme.primary.withValues(alpha: 0.16), chrome);
    final foreground = selected
        ? scheme.onSecondaryContainer
        : style.chromeLabel(scheme);
    final icon = Icon(
      selected
          ? (destination.selectedIcon ?? destination.icon)
          : destination.icon,
      size: SpbIconSize.list,
      color: foreground,
    );
    final row = SpbPressable(
      key: ValueKey(('sidebar-row', destination.id)),
      onTap: onTap,
      focusNode: focusNode,
      borderRadius: SpbRadius.cardAll,
      backgroundColor: selected ? selectedBackground : Colors.transparent,
      padding: EdgeInsets.symmetric(
        horizontal: collapsed ? 0 : SpbSpacing.md,
        vertical: SpbSpacing.xs,
      ),
      child: collapsed
          ? Center(child: icon)
          : Row(
              children: [
                icon,
                const SizedBox(width: SpbSpacing.md),
                Expanded(
                  child: Text(
                    destination.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SpbType.label(theme.textTheme)?.copyWith(
                      color: foreground,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (destination.badgeLabel != null) ...[
                  const SizedBox(width: SpbSpacing.sm),
                  SpbCountBadge(label: destination.badgeLabel!),
                ],
              ],
            ),
    );

    // 最小高度包在**外面**：之前放在 SpbPressable 的 child 里，内边距会
    // 叠加在 48 之上（实测移动抽屉每行 64，间距过大、一屏放不下几项）。
    // 放外层后总高就是 minHeight（移动 48 触控区；桌面不传 → 自然高度）。
    final sized = minHeight == null
        ? row
        : ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight!),
            child: row,
          );

    return Semantics(
      selected: selected,
      button: true,
      label: destination.label,
      child: collapsed
          ? Tooltip(message: destination.label, child: sized)
          : sized,
    );
  }
}
