import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 消息级操作条。
///
/// 主操作（复制）始终显示，保证旧入口与触屏可达；次要操作在桌面端随
/// hover / 键盘聚焦出现，在移动端常驻，避免长按与文本选择手势冲突。
class MessageActionBar extends StatelessWidget {
  const MessageActionBar({
    super.key,
    required this.primary,
    required this.secondary,
    this.reveal = true,
    this.alignment = MainAxisAlignment.start,
  });

  final List<Widget> primary;
  final List<Widget> secondary;

  /// 是否显示次要操作；桌面端由 [MessageActionSurface] 根据 hover/focus 传入。
  final bool reveal;
  final MainAxisAlignment alignment;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: alignment,
      children: [...primary, if (reveal) ...secondary],
    );
  }
}

/// 为消息内容提供桌面端 hover / 键盘聚焦揭示状态。
///
/// 只在桌面主题下需要悬停或聚焦才显示次要操作；移动端直接 reveal=true。
class MessageActionSurface extends StatefulWidget {
  const MessageActionSurface({super.key, required this.builder});

  final Widget Function(BuildContext context, bool reveal) builder;

  @override
  State<MessageActionSurface> createState() => _MessageActionSurfaceState();
}

class _MessageActionSurfaceState extends State<MessageActionSurface> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final desktop = SpbTheme.isDesktopPlatform(context);
    final reveal = !desktop || _hovered || _focused;
    if (!desktop) return widget.builder(context, true);
    return Focus(
      canRequestFocus: true,
      onFocusChange: (value) {
        if (_focused != value) setState(() => _focused = value);
      },
      child: MouseRegion(
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: Builder(builder: (context) => widget.builder(context, reveal)),
      ),
    );
  }
}
