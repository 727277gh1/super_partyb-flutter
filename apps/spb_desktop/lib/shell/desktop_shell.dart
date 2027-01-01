import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_ui/spb_ui.dart';

import '../providers.dart';
import '../routing/route_paths.dart';
import 'desktop_navigation.dart';

/// 桌面壳：侧栏 + 当前路由页面。
///
/// ## 为什么由 `ShellRoute` 构建而不是塞在 `MaterialApp.builder` 里
///
/// `MaterialApp.builder` 包在 `Navigator` **外层**：那里的 widget 没有
/// `Overlay` 祖先，侧栏窄轨的 `Tooltip` 会直接抛「No Overlay widget found」
/// （实测，129 个用例同时红）。`ShellRoute` 的 shell 在根 Navigator 的
/// 页面之内，`Overlay` / `MediaQuery` / `Theme` 都是齐的，侧栏也能正常读
/// 路由状态。
///
/// 沉浸式路由（登录 / 悬浮输入 / 快捷键速查）**不放进这个 ShellRoute**
/// （见 `router.dart`），因此它们天然没有侧栏。
///
/// ## 个人助手为什么在壳内却偶尔不显侧栏
///
/// `/hands-free` 同时是免手悬浮窗的页面（`WindowSpec.handsFree` 420×640，
/// 主窗口临时变身）：那种形态必须整屏沉浸，不能挤进一列侧栏。主窗最小宽
/// 860，故以窗口宽度区分——窄于主窗最小宽时隐藏侧栏，主窗内则常驻。
class DesktopShell extends ConsumerWidget {
  const DesktopShell({required this.location, required this.child, super.key});

  /// 当前站内位置（含 query）：`/?view=work` 与 `/` 是两个目的地。
  final Uri location;

  /// 当前路由页面。
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 待确认角标：与移动抽屉同口径（`spbSidebarDestinations`）。
    final pending = ref.watch(pendingConfirmationsProvider);
    final badge = pending.hasValue
        ? spbPendingConfirmationsBadge(pending.requireValue)
        : null;
    final overlayHandsFree =
        location.path == SpbRoutes.handsFree &&
        MediaQuery.sizeOf(context).width < WindowSpec.main.minWidth;
    return SpbAppShell(
      showSidebar: !overlayHandsFree,
      selectedId: desktopNavSelectionFor(location),
      destinations: spbSidebarDestinations(pendingBadge: badge),
      onSelected: (id) {
        final destination = desktopNavDestinationById(id);
        if (destination != null) context.go(destination.route);
      },
      child: child,
    );
  }
}
