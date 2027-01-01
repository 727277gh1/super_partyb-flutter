import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

/// 下拉刷新：**只在移动端**包 `RefreshIndicator`，桌面端原样返回 [child]。
///
/// ## 为什么桌面端不保留下拉刷新
///
/// 下拉刷新是触屏手势（手指把内容拉过顶部边界触发 overscroll）。桌面原生
/// 应用里鼠标拖拽是「滚动 / 框选」，不是 overscroll：在列表顶部继续往下拖
/// 触发整页刷新属于 web 惯性，而且会与「拖拽选中文本」抢手势。
///
/// 桌面端的刷新入口是工具栏按钮（列表页已有显式刷新按钮，见
/// `group_list_page.dart` 的 `_appBarActions`）与后续的菜单项 / 快捷键。
///
/// 判据走 [SpbTheme.isDesktopPlatform]（主题注入的平台，不是 `dart:io`）：
/// 测试默认平台是 android，故桌面分支要显式用桌面主题测。
class SpbRefreshIndicator extends StatelessWidget {
  const SpbRefreshIndicator({
    required this.onRefresh,
    required this.child,
    super.key,
  });

  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (SpbTheme.isDesktopPlatform(context)) return child;
    return RefreshIndicator(onRefresh: onRefresh, child: child);
  }
}
