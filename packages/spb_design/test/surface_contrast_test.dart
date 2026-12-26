import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_design/spb_design.dart';

/// Relative luminance for an opaque sRGB color (WCAG 2.x formula).
double _linearChannel(double value) => value <= 0.04045
    ? value / 12.92
    : math.pow((value + 0.055) / 1.055, 2.4).toDouble();

double _relativeLuminance(Color color) =>
    0.2126 * _linearChannel(color.r) +
    0.7152 * _linearChannel(color.g) +
    0.0722 * _linearChannel(color.b);

double _contrastRatio(Color a, Color b) {
  final first = _relativeLuminance(a);
  final second = _relativeLuminance(b);
  final lighter = math.max(first, second);
  final darker = math.min(first, second);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  for (final brightness in [Brightness.light, Brightness.dark]) {
    final theme = brightness == Brightness.light
        ? SpbTheme.light()
        : SpbTheme.dark();
    final scheme = theme.colorScheme;

    group('${brightness.name} theme surface separation', () {
      test('surface 与 surfaceContainerLow 保持可辨的 tonal 差', () {
        // M3 decorative surfaces are not text or control boundaries, so WCAG's
        // 3:1 non-text threshold does not apply. These floors are intentionally
        // conservative and sit below the measured theme ratios (light 1.053,
        // dark 1.082), guarding against surfaces collapsing to the same tone.
        final minimum = brightness == Brightness.light ? 1.05 : 1.07;
        final ratio = _contrastRatio(
          scheme.surface,
          scheme.surfaceContainerLow,
        );
        expect(
          ratio,
          greaterThanOrEqualTo(minimum),
          reason:
              'surface/surfaceContainerLow = ${ratio.toStringAsFixed(3)}:1; '
              'minimum is $minimum:1',
        );
      });

      test('card 有 1px outlineVariant 边界，且边界与卡片底色可辨', () {
        expect(theme.cardTheme.shape, isA<RoundedRectangleBorder>());
        final shape = theme.cardTheme.shape! as RoundedRectangleBorder;
        expect(shape.side.style, BorderStyle.solid);
        expect(shape.side.width, 1);
        expect(shape.side.color, scheme.outlineVariant);

        final cardColor = theme.cardTheme.color;
        expect(cardColor, isNotNull);
        final ratio = _contrastRatio(shape.side.color, cardColor!);
        // M3 outlineVariant is a decorative card edge rather than text; use a
        // 1.4:1 design visibility floor rather than the WCAG text threshold.
        expect(
          ratio,
          greaterThanOrEqualTo(1.4),
          reason:
              'outlineVariant/card = ${ratio.toStringAsFixed(3)}:1, below 1.4:1',
        );
      });
    });
  }
}
