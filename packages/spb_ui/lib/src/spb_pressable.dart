import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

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

  @override
  State<SpbPressable> createState() => _SpbPressableState();
}

class _SpbPressableState extends State<SpbPressable> {
  bool _hovered = false;
  bool _focused = false;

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
    final background = _hovered && _enabled
        ? widget.hoverColor ?? theme.colorScheme.primary.withValues(alpha: 0.08)
        : widget.backgroundColor ?? Colors.transparent;

    return SpbFocusRing(
      focused: _focused && _enabled,
      borderRadius: widget.borderRadius,
      child: MouseRegion(
        cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: _enabled ? (_) => setState(() => _hovered = true) : null,
        onExit: _enabled ? (_) => setState(() => _hovered = false) : null,
        child: GestureDetector(
          onLongPressStart: _enabled ? widget.onLongPressStart : null,
          onSecondaryTapDown: _enabled ? widget.onSecondaryTapDown : null,
          child: AnimatedContainer(
            duration: SpbMotion.duration(context, SpbDuration.fast),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: background,
              borderRadius: widget.borderRadius,
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: _enabled ? widget.onTap : null,
                onTapDown: _enabled ? widget.onTapDown : null,
                onLongPress: _enabled ? widget.onLongPress : null,
                onFocusChange: (focused) {
                  if (_focused != focused) setState(() => _focused = focused);
                },
                focusNode: widget.focusNode,
                autofocus: widget.autofocus,
                canRequestFocus: _enabled,
                borderRadius: widget.borderRadius,
                hoverColor: Colors.transparent,
                focusColor: Colors.transparent,
                splashColor: theme.colorScheme.primary.withValues(alpha: 0.12),
                child: Padding(padding: widget.padding, child: widget.child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
