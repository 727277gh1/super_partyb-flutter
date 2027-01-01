import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_collapsible.dart';

/// 展开 / 折叠面板：语义与 `ExpansionTile` 对齐，动效走本仓库令牌。
///
/// ## 为什么不直接用 `ExpansionTile`
///
/// `ExpansionTile` 的时长可由 `expansionTileTheme.expansionAnimationStyle`
/// 覆盖，但**曲线**写死 `Curves.easeIn`（收尾发飘），内容也没有淡入——
/// 与仓库的 [SpbCurves.standard] + [SpbCollapsible] 不是一套节奏。
///
/// ## 与 `ExpansionTile` 的取舍
///
/// - 头部仍是 `ListTile`（`dense` / `tilePadding` / `leading` / `title` /
///   `subtitle` / `trailing` 与原来同义），所以密度与主题（`listTileTheme`）
///   自动沿用；
/// - 正文走 [SpbCollapsible]：220ms + [SpbCurves.standard]，收起后**卸载**
///   （[maintainState] 为 true 时保留，语义同 `ExpansionTile`）；
/// - 箭头用 `AnimatedRotation`（半圈）与正文同步；
/// - `PageStorage` 读写展开状态、[ExpansibleController] 程序性展开/收起、
///   `onExpansionChanged` 回调都与 `ExpansionTile` 一致。
///
/// 有意不做：`ExpansionTile` 的 `shape` / `collapsedShape` /
/// `backgroundColor` / `collapsedBackgroundColor` 等装饰参数（本仓库的
/// `expansionTileTheme` 已把它们统一成透明 + 无边框，调用方不需要再传）。
class SpbExpansionTile extends StatefulWidget {
  const SpbExpansionTile({
    this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.children = const <Widget>[],
    this.initiallyExpanded = false,
    this.controller,
    this.onExpansionChanged,
    this.maintainState = false,
    this.dense,
    this.tilePadding,
    this.childrenPadding,
    this.expandedCrossAxisAlignment,
    this.expandedAlignment,
    this.showTrailingIcon = true,
    super.key,
  });

  /// 头部标题（同 `ListTile.title`）。
  final Widget? title;

  /// 头部副标题（同 `ListTile.subtitle`）。
  final Widget? subtitle;

  /// 头部前置图标（同 `ListTile.leading`）。
  final Widget? leading;

  /// 自定义尾部控件；不传时用自带的旋转箭头（[showTrailingIcon] 为 false
  /// 时连箭头也不画）。
  final Widget? trailing;

  /// 展开后显示的内容。
  final List<Widget> children;

  /// 初始是否展开；**只在首帧生效**（之后由 [controller] 或点击决定）。
  final bool initiallyExpanded;

  /// 程序性展开 / 收起。不传时内部自持一个。
  final ExpansibleController? controller;

  /// 展开状态变化回调（点击与 [controller] 驱动都会调）。
  final ValueChanged<bool>? onExpansionChanged;

  /// 收起后是否保留正文（默认卸载，见 [SpbCollapsible.maintainState]）。
  final bool maintainState;

  /// 紧凑密度（同 `ListTile.dense`）。
  final bool? dense;

  /// 头部内边距；不传时用 `listTileTheme.contentPadding`。
  final EdgeInsetsGeometry? tilePadding;

  /// 正文内边距；不传时用 `ExpansionTileTheme.childrenPadding`。
  final EdgeInsetsGeometry? childrenPadding;

  /// 正文横向对齐；不传时居中（同 `ExpansionTile`）。
  final CrossAxisAlignment? expandedCrossAxisAlignment;

  /// 正文整体对齐；不传时居中（同 `ExpansionTile`）。
  final AlignmentGeometry? expandedAlignment;

  /// 是否画默认旋转箭头（传了 [trailing] 时以 [trailing] 为准）。
  final bool showTrailingIcon;

  @override
  State<SpbExpansionTile> createState() => _SpbExpansionTileState();
}

class _SpbExpansionTileState extends State<SpbExpansionTile> {
  ExpansibleController? _ownController;

  ExpansibleController get _controller => widget.controller ?? _ownController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) _ownController = ExpansibleController();
    // 首帧的展开态：PageStorage 里存过的优先（同 `Expansible`）。
    final saved = PageStorage.maybeOf(context)?.readState(context) as bool?;
    if (saved ?? widget.initiallyExpanded) _controller.expand();
    // 先定状态再挂监听：初始展开不算「用户操作」，不触发回调。
    _controller.addListener(_onExpansionChanged);
  }

  @override
  void didUpdateWidget(SpbExpansionTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller?.removeListener(_onExpansionChanged);
      _ownController?.dispose();
      _ownController = widget.controller == null
          ? ExpansibleController()
          : null;
      _controller.addListener(_onExpansionChanged);
    }
  }

  void _onExpansionChanged() {
    if (!mounted) return;
    setState(() {});
    PageStorage.maybeOf(context)?.writeState(context, _controller.isExpanded);
    widget.onExpansionChanged?.call(_controller.isExpanded);
  }

  @override
  void dispose() {
    _controller.removeListener(_onExpansionChanged);
    _ownController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expanded = _controller.isExpanded;
    final duration = SpbMotion.duration(context, SpbDuration.normal);
    final padding =
        widget.childrenPadding ??
        ExpansionTileTheme.of(context).childrenPadding ??
        EdgeInsets.zero;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          dense: widget.dense,
          contentPadding: widget.tilePadding,
          leading: widget.leading,
          title: widget.title,
          subtitle: widget.subtitle,
          onTap: _controller.toggle,
          trailing: widget.showTrailingIcon
              ? widget.trailing ??
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: duration,
                      curve: SpbCurves.standard,
                      child: const Icon(Icons.expand_more),
                    )
              : null,
        ),
        SpbCollapsible(
          expanded: expanded,
          maintainState: widget.maintainState,
          duration: SpbDuration.normal,
          child: Align(
            alignment: widget.expandedAlignment ?? Alignment.center,
            child: Padding(
              padding: padding,
              child: Column(
                crossAxisAlignment:
                    widget.expandedCrossAxisAlignment ??
                    CrossAxisAlignment.center,
                children: widget.children,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
