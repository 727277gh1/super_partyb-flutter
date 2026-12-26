import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// A fixed-size loading placeholder for content with a known layout.
///
/// The caller supplies the dimensions so the placeholder reserves the same
/// space as the real content. The visual is excluded from the semantics tree;
/// loading regions should provide one meaningful busy announcement around a
/// group of placeholders instead of making every block speak.
class SpbSkeleton extends StatefulWidget {
  const SpbSkeleton({
    required this.width,
    required this.height,
    this.borderRadius = SpbRadius.inputAll,
    super.key,
  });

  final double width;
  final double height;
  final BorderRadius borderRadius;

  @override
  State<SpbSkeleton> createState() => _SpbSkeletonState();
}

class _SpbSkeletonState extends State<SpbSkeleton>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  bool? _reducedMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reducedMotion = SpbMotion.reduceMotion(context);
    if (_reducedMotion == reducedMotion) return;

    _reducedMotion = reducedMotion;
    _controller?.dispose();
    _controller = null;
    if (!reducedMotion) {
      _controller = AnimationController(
        vsync: this,
        duration: SpbMotion.duration(context, SpbDuration.normal),
      )..repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final baseColor = scheme.surfaceContainerLow;
    final highlightColor = scheme.surfaceContainer;

    Widget buildSurface(Color color) => SizedBox(
      width: widget.width,
      height: widget.height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: widget.borderRadius,
        ),
      ),
    );

    final controller = _controller;
    if (controller == null) {
      return ExcludeSemantics(child: buildSurface(baseColor));
    }

    return ExcludeSemantics(
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, child) => buildSurface(
          Color.lerp(baseColor, highlightColor, controller.value)!,
        ),
      ),
    );
  }
}
