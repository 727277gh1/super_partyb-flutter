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

      test('card 无描边：靠底色分层，控件边界仍靠 outline', () {
        expect(theme.cardTheme.shape, isA<RoundedRectangleBorder>());
        final shape = theme.cardTheme.shape! as RoundedRectangleBorder;
        expect(
          shape.side,
          BorderSide.none,
          reason: '描边是表单/表格的语言，卡片靠 SpbSurface 的底色 + 轻投影分层',
        );

        final cardColor = theme.cardTheme.color;
        expect(cardColor, scheme.surfaceContainerLow);
        // 卡片与页面底必须可辨（否则「浮起」无从谈起）。阈值沿用 的
        // surfaceContainerLow 对比（light 1.06 / dark 1.16 量级）。
        final ratio = _contrastRatio(cardColor!, scheme.surface);
        expect(
          ratio,
          greaterThan(1.02),
          reason:
              'surfaceContainerLow/surface = ${ratio.toStringAsFixed(3)}:1，'
              '卡片与页面底几乎同色就分不出层次了',
        );
      });

      test('控件边界 outline 对卡片底 ≥ 3:1（SC 1.4.11）', () {
        // webapp 的 `--input` 专为控件边界定档（注释：复选框/输入框不得
        // “几乎看不见”），映射到 M3 `outline`。
        final card = theme.cardTheme.color!;
        final ratio = _contrastRatio(scheme.outline, card);
        expect(
          ratio,
          greaterThanOrEqualTo(3.0),
          reason: 'outline/card = ${ratio.toStringAsFixed(3)}:1, below 3:1',
        );
      });
    });
  }
}
