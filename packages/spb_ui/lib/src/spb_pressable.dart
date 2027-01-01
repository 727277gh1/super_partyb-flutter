import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_spring_scale.dart';

/// A shared keyboard-visible focus ring for interactive content.
class SpbFocusRing extends StatelessWidget {
  const SpbFocusRing({
    required this.focused,
    required this.child,
    this.borderRadius = SpbRadius.cardAll,
    super.key,
  });

  final bool focused;
  final Widget child;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    if (!focused) return child;

    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        border: Border.all(color: scheme.surface, width: SpbSpacing.xxs),
      ),
      child: Padding(
        padding: const EdgeInsets.all(SpbSpacing.xxs),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border.all(color: scheme.primary, width: SpbSpacing.xs / 2),
          ),
          child: Padding(
            padding: const EdgeInsets.all(SpbSpacing.xxs),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// A pressable surface with pointer hover feedback and a visible keyboard focus.
///
/// Hover only enhances the surface; [onTap] remains available to touch, keyboard,
/// and accessibility users.
class SpbPressable extends StatefulWidget {
  const SpbPressable({
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.onLongPressStart,
    this.onSecondaryTapDown,
    this.onTapDown,
    this.borderRadius = SpbRadius.cardAll,
    this.padding = EdgeInsets.zero,
    this.backgroundColor,
    this.hoverColor,
    this.focusNode,
    this.autofocus = false,
    this.enabled = true,
    this.hoverBorder,
    this.hoverElevation,
    this.cursor,
    super.key,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureLongPressStartCallback? onLongPressStart;
  final GestureTapDownCallback? onSecondaryTapDown;
  final GestureTapDownCallback? onTapDown;
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? hoverColor;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool enabled;

  /// 悬停时是否描一圈 `primary` 28% 的边。
  ///
  /// `null`（默认）= 跟平台：桌面端开启、移动端关闭——移动端没有鼠标悬停，
  /// 这层永远不会出现，开着只是白算一个 `Border.all`。
  final bool? hoverBorder;

  /// 悬停时是否抬升一层阴影。
  ///
  /// `null`（默认）= 跟平台：桌面端开启、移动端关闭。抬升是「可点块从页面上
  /// 浮起」的语言（与底色叠色 + 描边叠加，而不是替代它们）；按下时阴影落回
  /// 平面，回答「已经按到底了」。
  ///
  /// 不动 `SpbSurface` 已有的卡片阴影：静止态本组件不画阴影（叠在卡片上会
  /// 变成两层投影），只在悬停/按下这两个**瞬时态**上改层级。
  final bool? hoverElevation;

  /// 鼠标悬停时的光标。
  ///
  /// `null`（默认）= 跟平台：原生列表行**不**改手型光标（手型是 web 惯例），
  /// 故默认用箭头；需要显式手型时（例如文档内链接）传 [SystemMouseCursors.click]。
  final MouseCursor? cursor;

  @override
  State<SpbPressable> createState() => _SpbPressableState();
}

class _SpbPressableState extends State<SpbPressable> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  bool get _enabled =>
      widget.enabled &&
      (widget.onTap != null ||
          widget.onLongPress != null ||
          widget.onLongPressStart != null ||
          widget.onSecondaryTapDown != null ||
          widget.onTapDown != null);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // hover 用**中性**叠色（对应 webapp 的 `--accent`）：
    // 它表示「指针在这里」而不表示品牌强调，用 primary 会把每次 hover
    // 都染成品牌色。按下时叠得更深一档，与 hover 拉开层次。
    final scheme = theme.colorScheme;
    final Color background;
    if (!_enabled) {
      background = widget.backgroundColor ?? Colors.transparent;
    } else if (_pressed) {
      background =
          widget.hoverColor ?? scheme.onSurface.withValues(alpha: 0.16);
    } else if (_hovered) {
      background =
          widget.hoverColor ?? scheme.onSurface.withValues(alpha: 0.08);
    } else {
      background = widget.backgroundColor ?? Colors.transparent;
    }

    // 桌面端悬停时加一圈很淡的 primary 边：它比底色叠色更明确地
    // 回答「鼠标现在指在哪个可点块上」，而移动端没有悬停，不付这个成本。
    final showHoverBorder =
        widget.hoverBorder ?? SpbTheme.isDesktopPlatform(context);
    final hoverBorderColor = _hovered && _enabled
        ? scheme.primary.withValues(alpha: 0.28)
        : Colors.transparent;

    // 悬停抬升一层阴影、按下落回平面：只改「层级」不改布局，
    // 两者都画在同一个 BoxDecoration 里，由 AnimatedContainer 一次性过渡。
    // 静止态不画（否则叠在 SpbSurface 的卡片阴影上会变成两层投影）。
    final showHoverElevation =
        widget.hoverElevation ?? SpbTheme.isDesktopPlatform(context);
    final List<BoxShadow>? shadows = !showHoverElevation || !_enabled
        ? null
        : _hovered && !_pressed
        ? SpbElevation.low(scheme)
        : null;

    final pointerCursor =
        widget.cursor ??
        (SpbPlatformStyle.of(context).pointerCursorOnRows
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic);

    return SpbFocusRing(
      focused: _focused && _enabled,
      borderRadius: widget.borderRadius,
      child: MouseRegion(
        cursor: _enabled ? pointerCursor : SystemMouseCursors.basic,
        onEnter: _enabled ? (_) => setState(() => _hovered = true) : null,
        onExit: _enabled ? (_) => setState(() => _hovered = false) : null,
        child: Listener(
          // 用 Listener 而不是 GestureDetector 的 onTapDown：后者会与 InkWell
          // 内部的 TapGestureRecognizer 进同一个手势竞技场，可能抢掉 tap。
          // 原始指针事件不参与竞技场，只驱动按下态。
          onPointerDown: _enabled ? (_) => _setPressed(true) : null,
          onPointerUp: _enabled ? (_) => _setPressed(false) : null,
          onPointerCancel: _enabled ? (_) => _setPressed(false) : null,
          child: GestureDetector(
            onLongPressStart: _enabled ? widget.onLongPressStart : null,
            onSecondaryTapDown: _enabled ? widget.onSecondaryTapDown : null,
            child: SpbSpringScale(
              // 按下时轻微缩小（合成层，不触发布局）。用弹簧而不是
              // AnimatedScale：按下/松开在飞行中被打断时速度连续，
              // 「压下去 → 弹回来」不会先停一下再走（见 SpbSpringScale）。
              scale: _pressed && _enabled ? 0.985 : 1,
              child: AnimatedContainer(
                duration: SpbMotion.duration(context, SpbDuration.fast),
                curve: SpbCurves.standard,
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: widget.borderRadius,
                  boxShadow: shadows,
                  border: showHoverBorder
                      ? Border.all(color: hoverBorderColor)
                      : null,
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: _enabled ? widget.onTap : null,
                    onTapDown: _enabled ? widget.onTapDown : null,
                    onLongPress: _enabled ? widget.onLongPress : null,
                    onFocusChange: (focused) {
                      if (_focused != focused) {
                        setState(() => _focused = focused);
                      }
                    },
                    focusNode: widget.focusNode,
                    autofocus: widget.autofocus,
                    canRequestFocus: _enabled,
                    borderRadius: widget.borderRadius,
                    hoverColor: Colors.transparent,
                    focusColor: Colors.transparent,
                    splashColor: scheme.primary.withValues(alpha: 0.12),
                    child: Padding(
                      padding: widget.padding,
                      child: widget.child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _setPressed(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }
}
