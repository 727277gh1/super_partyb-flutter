import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_resize_handle.dart';

/// 列表 + 详情的两栏布局（自建，不引 `material_layout`）。
///
/// 对应 macOS / Windows 的分栏（Mail、Messages、Finder）、GNOME 的
/// `NavigationSplitView`、Android 的 list-detail 自适应布局。
///
/// ## 宽窄两态的语义
///
/// - **宽**（`maxWidth >= breakpoint`）：列表与详情并排。有选中项时右侧是
///   [detail]，否则是 [placeholder]（宽屏下「还没选」不该是一片空白，也不该
///   把列表撑满整窗）。
/// - **窄**：一次只显示一栏——[hasSelection] 为真显示详情，否则显示列表。
///
/// ## 为什么窄屏**不**保留列表挂载（`Offstage`）
///
/// 保留挂载能省掉「返回列表」时的滚动位置，但代价是**一进详情页就为列表
/// 取数**：列表子树里的 `initState` 会立刻发请求，而窄屏用户可能一路在详情
/// 里操作完就退出了（`spb_features` 的面板与 `ChatSidebar` 都踩过这个坑，
/// issue #16）。列表状态由调用方持有（会话列表来自 provider / 缓存），
/// 重建不会丢选中态——选中项是**调用方传进来的 [hasSelection]**，不是布局
/// 内部状态，所以跨断点来回拖动窗口时选中项不会重置。
///
/// ## 列表宽度可拖
///
/// 传 [onListWidthChanged] 时列表右侧的分隔线变成 [SpbResizeHandle]（命中区
/// 6px，光标 `resizeColumn`）。布局负责夹取到 `[listMinWidth, listMaxWidth]`，
/// 调用方只需把值存下来；松手时回调 [onListWidthChangeEnd] 用于落盘（不要
/// 每帧写 prefs）。
///
/// ## 拖拽期间宽度由本组件自己累积
///
/// 指针事件比帧快（120Hz 鼠标 / 一个 vsync 里来两个 move 事件），若每次都用
/// `widget.listWidth + dx` 计算，调用方还没重建时那几帧的位移会被吞掉（拖 40
/// 只走了 20）。故按下时记下起点宽度，之后在内部累积并回调，松手才把控制权
/// 交回 [listWidth]。
class SpbListDetailLayout extends StatefulWidget {
  const SpbListDetailLayout({
    required this.list,
    required this.detail,
    this.hasSelection = false,
    this.placeholder,
    this.listWidth = 240,
    this.listMinWidth = 180,
    this.listMaxWidth = 400,
    this.onListWidthChanged,
    this.onListWidthChangeEnd,
    this.breakpoint = defaultBreakpoint,
    this.listKey,
    this.detailKey,
    super.key,
  });

  /// 内容宽低于它时进入单栏（窄）态。
  ///
  /// 800 而不是 `SpbBreakpoints.medium`（1000）：桌面壳上线后左侧导航侧栏
  /// （224）常驻，默认主窗口 1180 的内容宽只有 955。三栏（导航 224 + 列表
  /// 200 + 正文）在内容宽 800 时成立（正文仍有约 600）。
  static const double defaultBreakpoint = 800;

  final Widget list;
  final Widget detail;

  /// 是否已有选中项（决定窄屏显示哪一栏、宽屏右侧显示 [detail] 还是
  /// [placeholder]）。由调用方持有，布局不记。
  final bool hasSelection;

  /// 宽屏下未选中时的右侧占位（null = 空白）。
  final Widget? placeholder;

  final double listWidth;
  final double listMinWidth;
  final double listMaxWidth;

  /// 拖拽中回调（值已夹取）。null = 列表宽度固定，分隔线不可拖。
  final ValueChanged<double>? onListWidthChanged;

  /// 拖拽结束回调（落盘用）。
  final VoidCallback? onListWidthChangeEnd;

  final double breakpoint;

  /// 给列表 / 详情根节点挂 key（测试定位用；不改布局语义）。
  final Key? listKey;
  final Key? detailKey;

  @override
  State<SpbListDetailLayout> createState() => _SpbListDetailLayoutState();
}

class _SpbListDetailLayoutState extends State<SpbListDetailLayout> {
  /// 拖拽中的实时宽度（null = 没在拖，用 `widget.listWidth`）。
  double? _dragWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= widget.breakpoint;
        if (!wide) {
          return SizedBox.expand(
            child: widget.hasSelection
                ? KeyedSubtree(key: widget.detailKey, child: widget.detail)
                : KeyedSubtree(key: widget.listKey, child: widget.list),
          );
        }
        final scheme = Theme.of(context).colorScheme;
        final onWidthChanged = widget.onListWidthChanged;
        final width = _dragWidth ?? widget.listWidth;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: width,
              child: KeyedSubtree(key: widget.listKey, child: widget.list),
            ),
            if (onWidthChanged == null)
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: SpbLine.hairline(scheme),
              )
            else
              SpbResizeHandle(
                onDragStart: () => _dragWidth = widget.listWidth,
                onDrag: (dx) {
                  final next = ((_dragWidth ?? widget.listWidth) + dx).clamp(
                    widget.listMinWidth,
                    widget.listMaxWidth,
                  );
                  setState(() => _dragWidth = next);
                  onWidthChanged(next);
                },
                onDragEnd: () {
                  setState(() => _dragWidth = null);
                  widget.onListWidthChangeEnd?.call();
                },
              ),
            Expanded(
              child: KeyedSubtree(
                key: widget.detailKey,
                child: widget.hasSelection
                    ? widget.detail
                    : (widget.placeholder ?? const SizedBox.shrink()),
              ),
            ),
          ],
        );
      },
    );
  }
}
