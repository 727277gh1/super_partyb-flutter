import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_pressable.dart';

/// 表面层级：三种「东西浮在页面上」的语义，决定底色、阴影与描边。
enum SpbSurfaceLevel {
  /// 顶层卡片：页面上的主要内容块。
  ///
  /// 底色 `surfaceContainerLow` + 一层几乎看不见的投影（[SpbElevation.low]），
  /// **不加描边**——描边是「表单 / 表格」的语言，投影才是「卡片浮起」的语言。
  card,

  /// 嵌套表面：卡片里的分组、分区。
  ///
  /// 底色 `surfaceContainer` + 1px 细线（`SpbLine.hairline`）描边，**无阴影**。
  /// 嵌套层不能再用阴影，否则同屏两层投影会把层次读成「谁在上面」。
  nested,

  /// 浮层：菜单 / 对话框 / popover / toast。
  ///
  /// 底色 `surfaceContainerHigh` + [SpbElevation.high]。
  overlay,
}

/// 一块「浮在页面上」的表面：统一底色、圆角、阴影与描边。
///
/// ## 为什么要有它
///
/// 之前所有表面都是「零 elevation + 1px 描边」，与 webapp 的
/// `border` 卡片同构（网页感来源之一）。本组件把「浮起」这件事收成一处：
/// 页面只说层级（[level]），不自己拼 `BoxDecoration` 的阴影参数，改阴影
/// 只改 [SpbElevation]。
///
/// ## 与 [SpbCard] 的关系
///
/// [SpbCard] 是它的历史包装（保留 `Card` 时代的参数名与语义）。新代码可以
/// 直接用 [SpbSurface]（尤其 [SpbSurfaceLevel.nested] / `overlay`）。
class SpbSurface extends StatefulWidget {
  const SpbSurface({
    required this.child,
    this.level = SpbSurfaceLevel.card,
    this.borderRadius = SpbRadius.cardAll,
    this.padding,
    this.color,
    this.margin,
    this.onTap,
    this.semanticContainer = true,
    super.key,
  });

  final Widget child;

  final SpbSurfaceLevel level;

  final BorderRadius borderRadius;

  final EdgeInsetsGeometry? padding;

  /// 覆盖默认底色（例如确认卡用 `secondaryContainer`）。只改颜色，层级决定的
  /// 阴影与描边不变。
  final Color? color;

  final EdgeInsetsGeometry? margin;

  /// 整块可点时传入：内部包 [SpbPressable]（hover / 焦点 / 按下反馈）。
  final VoidCallback? onTap;

  /// 是否作为一个语义容器（与 `Card.semanticContainer` 同义）。
  final bool semanticContainer;

  @override
  State<SpbSurface> createState() => _SpbSurfaceState();
}

class _SpbSurfaceState extends State<SpbSurface> {
  bool _hovered = false;

  /// 整块可点的卡片在桌面端悬停时抬升一层（`low → mid`）。
  ///
  /// 只对 `card` 档生效：`nested` 本来就没有阴影（嵌套层不能有投影），
  /// `overlay` 已经是最高档，再抬就与对话框抢层级。
  bool get _liftsOnHover =>
      widget.onTap != null &&
      widget.level == SpbSurfaceLevel.card &&
      SpbTheme.isDesktopPlatform(context);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final (
      Color resolved,
      List<BoxShadow> shadows,
      BorderSide? side,
    ) = switch (widget.level) {
      SpbSurfaceLevel.card => (
        scheme.surfaceContainerLow,
        _hovered && _liftsOnHover
            ? SpbElevation.mid(scheme)
            : SpbElevation.low(scheme),
        null,
      ),
      SpbSurfaceLevel.nested => (
        scheme.surfaceContainer,
        const <BoxShadow>[],
        BorderSide(color: SpbLine.hairline(scheme)),
      ),
      SpbSurfaceLevel.overlay => (
        scheme.surfaceContainerHigh,
        SpbElevation.high(scheme),
        null,
      ),
    };

    Widget content = widget.padding == null
        ? widget.child
        : Padding(padding: widget.padding!, child: widget.child);

    // 按下/悬停底色必须画在表面色**之上**：故 Pressable 放在 DecoratedBox
    // 内部（若放外面，它的半透明底色会被不透明的表面色盖住）。
    //
    // `hoverElevation: false`：本组件已经用 `DecoratedBox` 画了卡片自己的
    // 阴影，而且外层 `Material` 开了 `Clip.antiAlias`——内层
    // Pressable 再抬升一层阴影会被裁掉，只会白付一次绘制。
    if (widget.onTap != null) {
      content = SpbPressable(
        onTap: widget.onTap!,
        borderRadius: widget.borderRadius,
        hoverElevation: false,
        child: content,
      );
    }

    // `Material` 是必须的，不是摆设：`ListTile` / `InkWell` 的 ink 画在最近
    // 的 `Material` 上，而本组件用 `DecoratedBox` 画底色——没有 `Material`
    // 时框架会断言「ink 可能看不见」。用 transparent 而不另设颜色：表面色
    // 仍由 `DecoratedBox` 提供，一层就够。
    Widget surface = AnimatedContainer(
      duration: SpbMotion.duration(context, SpbDuration.fast),
      curve: SpbCurves.standard,
      decoration: BoxDecoration(
        color: widget.color ?? resolved,
        borderRadius: widget.borderRadius,
        boxShadow: shadows,
        border: side == null ? null : Border.fromBorderSide(side),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: widget.borderRadius,
        clipBehavior: Clip.antiAlias,
        child: content,
      ),
    );

    if (_liftsOnHover) {
      surface = MouseRegion(
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: surface,
      );
    }

    if (widget.margin != null) {
      surface = Padding(padding: widget.margin!, child: surface);
    }

    return Semantics(container: widget.semanticContainer, child: surface);
  }

  void _setHovered(bool hovered) {
    if (_hovered != hovered) setState(() => _hovered = hovered);
  }
}
