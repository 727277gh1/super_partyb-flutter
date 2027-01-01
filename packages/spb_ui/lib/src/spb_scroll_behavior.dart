import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// 平台滚动行为：桌面端允许鼠标拖拽滚动 + 常驻可拖滚动条。
///
/// ## 为什么需要它
///
/// Flutter 默认 [ScrollBehavior.dragDevices] **不含鼠标**（`PointerDeviceKind.mouse`）：
/// 触屏 / 触控板能拖，鼠标只能滚轮。桌面原生应用的滚动条是**常驻可见、可拖**的，
/// 而 [MaterialScrollBehavior] 默认只挂一个 `thumbVisibility: false` 的
/// `Scrollbar`（悬停才出现）。
///
/// 这里只改这两点；滚动物理仍走 [MaterialScrollBehavior] 的平台默认
/// （iOS / macOS 弹性、其余夹紧），不覆盖。
///
/// ## 用法
///
/// `MaterialApp.scrollBehavior: const SpbScrollBehavior()`（两端都挂，移动端
/// 会自动退回父类默认行为，见 [dragDevices] / [buildScrollbar] 的平台判断）。
class SpbScrollBehavior extends MaterialScrollBehavior {
  const SpbScrollBehavior();

  /// 桌面端允许拖拽的设备：在默认集合（触屏/触控板/手写笔）上加鼠标。
  static const Set<PointerDeviceKind> _desktopDragDevices = {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.unknown,
  };

  static bool _isDesktop(TargetPlatform platform) => switch (platform) {
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux => true,
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => false,
  };

  @override
  Set<PointerDeviceKind> get dragDevices => _isDesktop(defaultTargetPlatform)
      ? _desktopDragDevices
      : super.dragDevices;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    // 平台读主题（`ThemeData.platform`），与 `SpbTheme.lightFor` 同源，
    // 测试可注入；不用 `defaultTargetPlatform`（`dragDevices` 拿不到 context）。
    if (!_isDesktop(getPlatform(context)) ||
        axisDirectionToAxis(details.direction) != Axis.vertical) {
      return super.buildScrollbar(context, child, details);
    }
    return Scrollbar(
      controller: details.controller,
      thumbVisibility: true,
      interactive: true,
      child: child,
    );
  }
}
