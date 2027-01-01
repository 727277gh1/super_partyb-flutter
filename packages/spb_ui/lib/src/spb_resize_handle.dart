import 'package:flutter/material.dart';

/// 分隔线 + 拖拽手柄（桌面端调整面板宽度）。
///
/// 视觉是 1px 的竖线，命中区给到 6px：1px 的线抓不住。光标是
/// `resizeColumn`，悬停时线变亮——否则用户不知道它可以拖。
///
/// ## 只管「报告位移」，不管「谁变宽」
///
/// 手柄不知道自己是列表右侧的分隔线（向右拖 = 列表变宽）还是侧栏左侧的
/// 分隔线（向左拖 = 侧栏变宽）。它只把原始 `dx` 交给调用方，由调用方决定
/// 加减与夹取区间——夹取区间属于调用方（列表 180–360、侧栏 240–480 各不
/// 相同），放在这里就要多传一套 min/max。
class SpbResizeHandle extends StatefulWidget {
  const SpbResizeHandle({
    super.key,
    required this.onDrag,
    this.onDragStart,
    this.onDragEnd,
    this.width = 6,
    this.semanticLabel,
  });

  /// 拖拽中的水平位移（原始 `dx`，未取反、未夹取）。
  final ValueChanged<double> onDrag;

  /// 开始拖拽（用于记下起点宽度）。
  final VoidCallback? onDragStart;

  /// 松手（用于把新宽度落盘，而不是每帧写一次）。
  final VoidCallback? onDragEnd;

  /// 命中区宽度（含 1px 视觉线）。
  final double width;

  /// 读屏标签；null 表示不提供。
  final String? semanticLabel;

  @override
  State<SpbResizeHandle> createState() => _SpbResizeHandleState();
}

class _SpbResizeHandleState extends State<SpbResizeHandle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final handle = MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => widget.onDragStart?.call(),
        onHorizontalDragUpdate: (details) => widget.onDrag(details.delta.dx),
        onHorizontalDragEnd: (_) => widget.onDragEnd?.call(),
        child: VerticalDivider(
          width: widget.width,
          thickness: 1,
          // 细线守卫豁免：分栏把手是可拖拽控件，弱化就抓不到了。
          color: _hovered ? scheme.primary : scheme.outlineVariant,
        ),
      ),
    );
    final label = widget.semanticLabel;
    if (label == null) return handle;
    return Semantics(label: label, child: handle);
  }
}
