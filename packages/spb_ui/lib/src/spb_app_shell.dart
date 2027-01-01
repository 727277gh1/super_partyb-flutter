import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

import 'spb_sidebar.dart';

/// 应用外壳：常驻侧栏 + 内容区。
///
/// ## 它做什么
///
/// 桌面端把导航从「每个页面 AppBar 里的一堆入口」提到**壳层**：左侧一列
/// 导航目的地常驻，右侧是当前路由页面。这对应 macOS 的 sidebar、Windows
/// `NavigationView PaneDisplayMode="Left"`、GNOME 的侧栏。
///
/// ## 窄窗为什么折叠成窄轨而不是抽屉
///
/// 桌面窗口最小宽度是 860（`WindowSpec.main.minWidth`），但用户可能把它拖到
/// 更窄 / 分屏一半。这时若改成抽屉，就必须给每个页面的 AppBar 加汉堡按钮
/// （20 个页面 × 两个端），而且桌面用户没有「从边缘滑出」的手势预期。
/// 折叠成图标窄轨（[SpbSidebar.collapsed]）不需要改任何页面，也与 Windows
/// NavigationView 的 compact 模式一致。
///
/// 移动端的手势抽屉是另一套壳（移动端没有常驻侧栏的位置），见
/// `docs/design-decisions/platform-style.md` 的 P4。
///
/// ## 为什么给内容区改写 `MediaQuery.size`
///
/// 页面用 `MediaQuery.sizeOf(context).width` 判分档（AppBar 动作分档、两栏
/// 布局）。侧栏占掉的宽度**不属于页面可用宽度**：不扣掉的话页面会以为还有
/// 全窗口那么宽，于是在「侧栏 + 内容」的窄内容区里按宽屏排版。
class SpbAppShell extends StatelessWidget {
  const SpbAppShell({
    required this.child,
    required this.destinations,
    required this.selectedId,
    required this.onSelected,
    this.showSidebar = true,
    this.sidebarWidth = 224,
    this.sidebarBreakpoint = SpbWindowSizeClass.expanded,
    this.sidebarHeader,
    this.sidebarFooter,
    super.key,
  });

  /// 当前路由页面。
  final Widget child;

  final List<SpbSidebarDestination> destinations;
  final String selectedId;
  final ValueChanged<String> onSelected;

  /// 是否显示侧栏。沉浸式页面（登录、悬浮输入、免手、快捷键速查）传 false。
  final bool showSidebar;

  final double sidebarWidth;

  /// 低于该窗口宽度档位时把侧栏折叠成图标窄轨。
  final SpbWindowSizeClass sidebarBreakpoint;

  final Widget? sidebarHeader;
  final Widget? sidebarFooter;

  @override
  Widget build(BuildContext context) {
    if (!showSidebar) return child;
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final collapsed = !SpbWindowSizeClass.fromWidth(constraints.maxWidth)
            .isAtLeast(sidebarBreakpoint);
        final sidebarExtent = collapsed
            ? SpbSidebar.collapsedWidth
            : sidebarWidth;
        // 1px 分隔线也要扣掉，否则内容区比实际可用宽度多 1px。
        final contentWidth = (constraints.maxWidth - sidebarExtent - 1).clamp(
          0.0,
          double.infinity,
        );
        final media = MediaQuery.of(context);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SpbSidebar(
              destinations: destinations,
              selectedId: selectedId,
              onSelected: onSelected,
              collapsed: collapsed,
              width: sidebarWidth,
              header: sidebarHeader,
              footer: sidebarFooter,
            ),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: SpbLine.hairline(scheme),
            ),
            Expanded(
              child: MediaQuery(
                data: media.copyWith(
                  size: Size(contentWidth, media.size.height),
                ),
                child: child,
              ),
            ),
          ],
        );
      },
    );
  }
}
