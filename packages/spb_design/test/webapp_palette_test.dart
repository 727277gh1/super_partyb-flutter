import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart';

/// 色彩真源守卫。
///
/// ## 这个测试防的是什么
///
/// 客户端与 webapp 曾有三套品牌色：webapp `--primary` 是墨青
/// `hsl(189 100% 24%)`，客户端 seed 还是旧 webapp 的蓝紫 `#5B6ABF`，logo
/// 又是 `#1a5cd7`。现在以 webapp `globals.css` 为唯一真源，经
/// `tools/sync_webapp_colors.sh` 生成 `SpbWebappPalette`。
///
/// 这个测试比对 vendored fixture（原始 CSS 值）与生成令牌，防：
///
/// 1. 有人改了 `webapp_palette.dart` 却没跑生成脚本（或反之）；
/// 2. 有人把 `SpbTheme` 改回 `fromSeed`（角色不再等于真源）；
/// 3. 派生容器色公式被改坏（对比度掉到 AA 以下）。
///
/// 跨仓库「webapp 改了但没同步」由 `tools/sync_webapp_colors.sh` 的刷新流程
/// 覆盖（CI 到不了内网，与 `sync_error_codes.sh` 同一取向）。

const _fixturePath = 'test/fixtures/webapp_colors.json';

/// 与生成脚本同规则：`--ai-agent` → `aiAgent`。
String _camel(String cssVar) {
  final name = cssVar.replaceFirst(RegExp(r'^--'), '');
  final parts = name.split('-');
  return parts.first +
      parts.skip(1).map((p) => p[0].toUpperCase() + p.substring(1)).join();
}

final _hsl = RegExp(
  r'^(-?\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)%\s+(\d+(?:\.\d+)?)%'
  r'(?:\s*/\s*([\d.]+))?$',
);

Color _parseCss(String value) {
  final m = _hsl.firstMatch(value.trim());
  if (m == null) throw StateError('无法解析 CSS 颜色：$value');
  final h = double.parse(m.group(1)!) % 360;
  final s = double.parse(m.group(2)!) / 100;
  final l = double.parse(m.group(3)!) / 100;
  final a = double.parse(m.group(4) ?? '1');
  return HSLColor.fromAHSL(a, h, s, l).toColor();
}

/// 通道容差比对（Python 与 Dart 的 HSL→RGB 取整可能差 1）。
void _expectColor(Color actual, Color expected, String label) {
  int ch(double v) => (v * 255).round();
  final diff = [
    (ch(actual.a) - ch(expected.a)).abs(),
    (ch(actual.r) - ch(expected.r)).abs(),
    (ch(actual.g) - ch(expected.g)).abs(),
    (ch(actual.b) - ch(expected.b)).abs(),
  ].reduce(math.max);
  expect(
    diff,
    lessThanOrEqualTo(2),
    reason:
        '$label 与真源不符：actual=0x${actual.toARGB32().toRadixString(16)} '
        'expected=0x${expected.toARGB32().toRadixString(16)}',
  );
}

double _luminance(Color c) {
  double channel(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
}

double _contrast(Color a, Color b) {
  final la = _luminance(a), lb = _luminance(b);
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  final fixture =
      jsonDecode(File(_fixturePath).readAsStringSync()) as Map<String, dynamic>;

  group('webapp 真源 → SpbWebappPalette 逐项一致', () {
    for (final brightness in ['light', 'dark']) {
      final css = (fixture[brightness] as Map).cast<String, dynamic>();
      final palette = brightness == 'light'
          ? SpbWebappPalette.light
          : SpbWebappPalette.dark;

      test('$brightness：每个 CSS 变量都能在 Dart 令牌里找到同值字段', () {
        for (final entry in css.entries) {
          final field = _camel(entry.key);
          final expected = _parseCss(entry.value as String);
          final actual = _fieldOf(palette, field);
          _expectColor(actual, expected, '$brightness ${entry.key} → $field');
        }
      });
    }
  });

  group('派生容器色（脚本推导规则）', () {
    for (final brightness in ['light', 'dark']) {
      final palette = brightness == 'light'
          ? SpbWebappPalette.light
          : SpbWebappPalette.dark;
      final alpha = brightness == 'light' ? 0.08 : 0.18;

      test('$brightness：*Container = lerp(background, color, $alpha)', () {
        final pairs = <String, (Color, Color)>{
          'primaryContainer': (palette.background, palette.primary),
          'errorContainer': (palette.background, palette.destructive),
          'highlightContainer': (palette.background, palette.highlight),
          'successContainer': (palette.background, palette.success),
          'warningContainer': (palette.background, palette.warning),
          'infoContainer': (palette.background, palette.info),
          'reasoningContainer': (palette.background, palette.reasoning),
          'aiAgentContainer': (palette.background, palette.aiAgent),
        };
        pairs.forEach((name, pair) {
          final expected = Color.lerp(pair.$1, pair.$2, alpha)!;
          _expectColor(_fieldOf(palette, name), expected, '$brightness $name');
        });
        _expectColor(
          palette.secondaryContainer,
          palette.secondary,
          '$brightness secondaryContainer',
        );
        _expectColor(
          palette.onSecondaryContainer,
          palette.foreground,
          '$brightness onSecondaryContainer',
        );
      });

      test('$brightness：on*Container 前景对比度 ≥ 4.5:1', () {
        final pairs = <String, (Color, Color)>{
          'onPrimaryContainer/primaryContainer': (
            palette.onPrimaryContainer,
            palette.primaryContainer,
          ),
          'onErrorContainer/errorContainer': (
            palette.onErrorContainer,
            palette.errorContainer,
          ),
          'onHighlightContainer/highlightContainer': (
            palette.onHighlightContainer,
            palette.highlightContainer,
          ),
          'onSuccessContainer/successContainer': (
            palette.onSuccessContainer,
            palette.successContainer,
          ),
          'onWarningContainer/warningContainer': (
            palette.onWarningContainer,
            palette.warningContainer,
          ),
          'onInfoContainer/infoContainer': (
            palette.onInfoContainer,
            palette.infoContainer,
          ),
          'onReasoningContainer/reasoningContainer': (
            palette.onReasoningContainer,
            palette.reasoningContainer,
          ),
          'onAiAgentContainer/aiAgentContainer': (
            palette.onAiAgentContainer,
            palette.aiAgentContainer,
          ),
        };
        pairs.forEach((label, pair) {
          expect(
            _contrast(pair.$1, pair.$2),
            greaterThanOrEqualTo(4.5),
            reason: '$brightness $label 对比度不足',
          );
        });
      });
    }
  });

  group('SpbTheme 的 M3 角色等于真源（不是 fromSeed）', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      final p = brightness == Brightness.light
          ? SpbWebappPalette.light
          : SpbWebappPalette.dark;
      final scheme =
          (brightness == Brightness.light ? SpbTheme.light() : SpbTheme.dark())
              .colorScheme;

      test('${brightness.name}：关键角色逐项映射', () {
        final expected = <String, (Color, Color)>{
          'primary': (scheme.primary, p.primary),
          'onPrimary': (scheme.onPrimary, p.primaryForeground),
          'primaryContainer': (scheme.primaryContainer, p.primaryContainer),
          'onPrimaryContainer': (
            scheme.onPrimaryContainer,
            p.onPrimaryContainer,
          ),
          'secondary': (scheme.secondary, p.mutedForeground),
          'onSecondary': (scheme.onSecondary, p.background),
          'secondaryContainer': (
            scheme.secondaryContainer,
            p.secondaryContainer,
          ),
          'onSecondaryContainer': (
            scheme.onSecondaryContainer,
            p.onSecondaryContainer,
          ),
          'tertiary': (scheme.tertiary, p.tertiary),
          'onTertiary': (scheme.onTertiary, p.onTertiary),
          'error': (scheme.error, p.destructive),
          'onError': (scheme.onError, p.destructiveForeground),
          'surface': (scheme.surface, p.background),
          'onSurface': (scheme.onSurface, p.foreground),
          'onSurfaceVariant': (scheme.onSurfaceVariant, p.mutedForeground),
          'outline': (scheme.outline, p.input),
          'outlineVariant': (scheme.outlineVariant, p.border),
          'surfaceContainerLowest': (
            scheme.surfaceContainerLowest,
            p.surfaceSunken,
          ),
          'surfaceContainerLow': (scheme.surfaceContainerLow, p.muted),
          'surfaceContainer': (scheme.surfaceContainer, p.card),
          'surfaceContainerHigh': (scheme.surfaceContainerHigh, p.card),
          'surfaceContainerHighest': (
            scheme.surfaceContainerHighest,
            p.secondary,
          ),
          'inverseSurface': (scheme.inverseSurface, p.foreground),
          'onInverseSurface': (scheme.onInverseSurface, p.background),
          'scrim': (scheme.scrim, p.scrim),
        };
        expected.forEach((name, pair) {
          expect(
            pair.$1,
            pair.$2,
            reason: '${brightness.name} scheme.$name 不等于 webapp 真源',
          );
        });
      });

      test('${brightness.name}：M3 前景/背景对比度 ≥ 4.5:1', () {
        final pairs = <String, (Color, Color)>{
          'onPrimary/primary': (scheme.onPrimary, scheme.primary),
          'onSecondary/secondary': (scheme.onSecondary, scheme.secondary),
          'onTertiary/tertiary': (scheme.onTertiary, scheme.tertiary),
          'onError/error': (scheme.onError, scheme.error),
          'onSurface/surface': (scheme.onSurface, scheme.surface),
          'onSurfaceVariant/surface': (scheme.onSurfaceVariant, scheme.surface),
          'onPrimaryContainer/primaryContainer': (
            scheme.onPrimaryContainer,
            scheme.primaryContainer,
          ),
          'onSecondaryContainer/secondaryContainer': (
            scheme.onSecondaryContainer,
            scheme.secondaryContainer,
          ),
          'onTertiaryContainer/tertiaryContainer': (
            scheme.onTertiaryContainer,
            scheme.tertiaryContainer,
          ),
          'onErrorContainer/errorContainer': (
            scheme.onErrorContainer,
            scheme.errorContainer,
          ),
          'onInverseSurface/inverseSurface': (
            scheme.onInverseSurface,
            scheme.inverseSurface,
          ),
        };
        pairs.forEach((label, pair) {
          expect(
            _contrast(pair.$1, pair.$2),
            greaterThanOrEqualTo(4.5),
            reason: '${brightness.name} $label 对比度不足',
          );
        });
      });
    }
  });

  group('SpbBrandColors 与真源一致', () {
    test('light / dark 扩展注入且取真源值', () {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        final p = brightness == Brightness.light
            ? SpbWebappPalette.light
            : SpbWebappPalette.dark;
        final theme = brightness == Brightness.light
            ? SpbTheme.light()
            : SpbTheme.dark();
        final brand = theme.extension<SpbBrandColors>();
        expect(brand, isNotNull);
        expect(brand!.highlight, p.highlight);
        expect(brand.reasoning, p.reasoning);
        expect(brand.aiAgent, p.aiAgent);
        expect(brand.foregroundSecondary, p.foregroundSecondary);
        expect(brand.borderStrong, p.borderStrong);
        expect(brand.surfaceSunken, p.surfaceSunken);
        expect(brand.chart, [
          p.chart1,
          p.chart2,
          p.chart3,
          p.chart4,
          p.chart5,
          p.chart6,
          p.chart7,
          p.chart8,
        ]);
      }
    });

    test('语义色彼此可区分（highlight / reasoning / aiAgent / status）', () {
      for (final theme in [SpbTheme.light(), SpbTheme.dark()]) {
        final brand = theme.extension<SpbBrandColors>()!;
        final status = theme.extension<SpbStatusColors>()!;
        final colors = {
          brand.highlight,
          brand.reasoning,
          brand.aiAgent,
          status.success,
          status.warning,
          status.info,
        };
        expect(colors, hasLength(6));
      }
    });
  });
}

/// 按字段名读取 [SpbWebappPalette]（测试内反射式映射，避免为每个字段写一遍）。
Color _fieldOf(SpbWebappPalette p, String field) {
  final map = <String, Color>{
    'background': p.background,
    'foreground': p.foreground,
    'foregroundSecondary': p.foregroundSecondary,
    'foregroundSubtle': p.foregroundSubtle,
    'foregroundDisabled': p.foregroundDisabled,
    'card': p.card,
    'cardForeground': p.cardForeground,
    'popover': p.popover,
    'popoverForeground': p.popoverForeground,
    'primary': p.primary,
    'primaryForeground': p.primaryForeground,
    'secondary': p.secondary,
    'secondaryForeground': p.secondaryForeground,
    'muted': p.muted,
    'mutedForeground': p.mutedForeground,
    'accent': p.accent,
    'accentForeground': p.accentForeground,
    'highlight': p.highlight,
    'highlightForeground': p.highlightForeground,
    'destructive': p.destructive,
    'destructiveForeground': p.destructiveForeground,
    'border': p.border,
    'borderStrong': p.borderStrong,
    'surfaceSunken': p.surfaceSunken,
    'scrim': p.scrim,
    'scrimStrong': p.scrimStrong,
    'input': p.input,
    'ring': p.ring,
    'success': p.success,
    'successForeground': p.successForeground,
    'warning': p.warning,
    'warningForeground': p.warningForeground,
    'info': p.info,
    'infoForeground': p.infoForeground,
    'reasoning': p.reasoning,
    'reasoningForeground': p.reasoningForeground,
    'aiAgent': p.aiAgent,
    'aiAgentForeground': p.aiAgentForeground,
    'chart1': p.chart1,
    'chart2': p.chart2,
    'chart3': p.chart3,
    'chart4': p.chart4,
    'chart5': p.chart5,
    'chart6': p.chart6,
    'chart7': p.chart7,
    'chart8': p.chart8,
    'chartGrid': p.chartGrid,
    'chartAxis': p.chartAxis,
    'chartMuted': p.chartMuted,
    'primaryContainer': p.primaryContainer,
    'onPrimaryContainer': p.onPrimaryContainer,
    'secondaryContainer': p.secondaryContainer,
    'onSecondaryContainer': p.onSecondaryContainer,
    'errorContainer': p.errorContainer,
    'onErrorContainer': p.onErrorContainer,
    'highlightContainer': p.highlightContainer,
    'onHighlightContainer': p.onHighlightContainer,
    'successContainer': p.successContainer,
    'onSuccessContainer': p.onSuccessContainer,
    'warningContainer': p.warningContainer,
    'onWarningContainer': p.onWarningContainer,
    'infoContainer': p.infoContainer,
    'onInfoContainer': p.onInfoContainer,
    'reasoningContainer': p.reasoningContainer,
    'onReasoningContainer': p.onReasoningContainer,
    'aiAgentContainer': p.aiAgentContainer,
    'onAiAgentContainer': p.onAiAgentContainer,
    'tertiary': p.tertiary,
    'onTertiary': p.onTertiary,
  };
  final c = map[field];
  if (c == null) throw StateError('SpbWebappPalette 缺少字段 $field');
  return c;
}
