part of 'assistant_avatar_painter.dart';

// 本文件承载头像的**规格与纯绘制助手**：调色板、五官/星环规格表、
// 星环几何与虚线/描边工具。绘制层（`AssistantAvatarPainter`）在库根文件。

/// 气泡勾勾的配色令牌（浅色 / 深色分离）。
@immutable
class AssistantAvatarPalette {
  const AssistantAvatarPalette({
    required this.bubble,
    required this.outline,
    required this.face,
    required this.ring,
    required this.toolRing,
    required this.error,
    required this.highlight,
    required this.highlightOpacity,
    required this.surface,
    required this.agentStroke,
    required this.agentText,
    required this.badgeBackground,
    required this.badgeBubble,
    required this.badgeEye,
  });

  final Color bubble;
  final Color outline;
  final Color face;
  final Color ring;
  final Color toolRing;
  final Color error;
  final Color highlight;
  final double highlightOpacity;
  final Color surface;
  final Color agentStroke;
  final Color agentText;
  final Color badgeBackground;
  final Color badgeBubble;
  final Color badgeEye;

  factory AssistantAvatarPalette.fromTheme(
    ThemeData theme, {
    Color? warmAccent,
  }) {
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final brand = scheme.primary;
    final surface = scheme.surface;
    final warm =
        warmAccent ??
        (dark ? const Color(0xFFF2C86C) : const Color(0xFFA94C0A));
    Color lighten(Color c, double t) => Color.lerp(c, Colors.white, t)!;
    Color darken(Color c, double t) => Color.lerp(c, Colors.black, t)!;
    // 主体（气泡、描边、五官、星环）永远使用品牌青；状态色只出现在星环
    // overlay（节点、小球、徽记、流线、辅助徽记）上，避免状态切换换主体。
    return AssistantAvatarPalette(
      bubble: dark ? lighten(brand, .78) : lighten(brand, .86),
      outline: dark ? darken(brand, .55) : brand,
      face: dark ? darken(brand, .66) : darken(brand, .35),
      ring: dark ? lighten(brand, .25) : brand,
      toolRing: dark
          ? Color.lerp(warm, const Color(0xFFC98F34), .55)!
          : darken(warm, .05),
      error: scheme.error,
      highlight: Colors.white,
      highlightOpacity: dark ? .55 : .55,
      surface: surface,
      agentStroke: dark ? lighten(scheme.outline, .18) : scheme.outline,
      agentText: dark ? lighten(brand, .35) : darken(brand, .12),
      badgeBackground: dark ? lighten(brand, .05) : brand,
      badgeBubble: dark ? scheme.surface : Colors.white,
      badgeEye: dark ? darken(brand, .15) : brand,
    );
  }
}

enum _EyeStyle { open, wide, up, upRight, side, happy, closed, sad }

enum _MouthStyle { smile, line, flat, think, o }

enum _RingGlyph { none, question, check, alert }

class _AvatarSpec {
  const _AvatarSpec({
    required this.eyes,
    required this.mouth,
    this.scan = false,
    this.flow = false,
    this.mic = false,
    this.waitingDots = false,
    this.loadingDots = false,
    this.speaker = false,
    this.glyph = _RingGlyph.none,
  });

  final _EyeStyle eyes;
  final _MouthStyle mouth;
  final bool scan;
  final bool flow;
  final bool mic;
  final bool waitingDots;
  final bool loadingDots;
  final bool speaker;
  final _RingGlyph glyph;
}

_AvatarSpec _specFor(AssistantPresenceStage stage) => switch (stage) {
  AssistantPresenceStage.unavailable => const _AvatarSpec(
    eyes: _EyeStyle.closed,
    mouth: _MouthStyle.flat,
  ),
  AssistantPresenceStage.idle => const _AvatarSpec(
    eyes: _EyeStyle.open,
    mouth: _MouthStyle.smile,
  ),
  AssistantPresenceStage.connecting => const _AvatarSpec(
    eyes: _EyeStyle.open,
    mouth: _MouthStyle.line,
    mic: true,
  ),
  AssistantPresenceStage.listening => const _AvatarSpec(
    eyes: _EyeStyle.wide,
    mouth: _MouthStyle.smile,
  ),
  AssistantPresenceStage.transcribing => const _AvatarSpec(
    eyes: _EyeStyle.up,
    mouth: _MouthStyle.line,
    scan: true,
  ),
  AssistantPresenceStage.understanding => const _AvatarSpec(
    eyes: _EyeStyle.upRight,
    mouth: _MouthStyle.think,
  ),
  AssistantPresenceStage.awaitingUser => const _AvatarSpec(
    eyes: _EyeStyle.open,
    mouth: _MouthStyle.flat,
    glyph: _RingGlyph.question,
  ),
  AssistantPresenceStage.sending => const _AvatarSpec(
    eyes: _EyeStyle.upRight,
    mouth: _MouthStyle.think,
  ),
  AssistantPresenceStage.waiting => const _AvatarSpec(
    eyes: _EyeStyle.up,
    mouth: _MouthStyle.line,
    waitingDots: true,
  ),
  AssistantPresenceStage.thinking => const _AvatarSpec(
    eyes: _EyeStyle.up,
    mouth: _MouthStyle.line,
  ),
  AssistantPresenceStage.tooling => const _AvatarSpec(
    eyes: _EyeStyle.up,
    mouth: _MouthStyle.line,
  ),
  AssistantPresenceStage.replying => const _AvatarSpec(
    eyes: _EyeStyle.happy,
    mouth: _MouthStyle.smile,
    flow: true,
  ),
  AssistantPresenceStage.preparingSpeech => const _AvatarSpec(
    eyes: _EyeStyle.open,
    mouth: _MouthStyle.flat,
    loadingDots: true,
    speaker: true,
  ),
  AssistantPresenceStage.speaking => const _AvatarSpec(
    eyes: _EyeStyle.happy,
    mouth: _MouthStyle.o,
    speaker: true,
  ),
  AssistantPresenceStage.paused => const _AvatarSpec(
    eyes: _EyeStyle.closed,
    mouth: _MouthStyle.flat,
  ),
  AssistantPresenceStage.error => const _AvatarSpec(
    eyes: _EyeStyle.sad,
    mouth: _MouthStyle.flat,
    glyph: _RingGlyph.alert,
  ),
};

const double _ringCx = 60;
const double _ringCy = 64;
const double _ringRx = 56;
const double _ringRy = 24;
const double _ringRotation = 18;

Offset _ellipsePoint(double angleDeg) {
  final rad = angleDeg * math.pi / 180;
  const rot = _ringRotation * math.pi / 180;
  final cosA = math.cos(rad);
  final sinA = math.sin(rad);
  final cosR = math.cos(rot);
  final sinR = math.sin(rot);
  return Offset(
    _ringCx + _ringRx * cosA * cosR - _ringRy * sinA * sinR,
    _ringCy + _ringRx * cosA * sinR + _ringRy * sinA * cosR,
  );
}

void _withRingTransform(Canvas canvas, void Function(Rect oval) draw) {
  canvas.save();
  canvas.translate(_ringCx, _ringCy);
  canvas.rotate(_ringRotation * math.pi / 180);
  final oval = Rect.fromCenter(
    center: Offset.zero,
    width: _ringRx * 2,
    height: _ringRy * 2,
  );
  draw(oval);
  canvas.restore();
}

void _drawDashedOval(
  Canvas canvas, {
  required Color color,
  required double opacity,
  required double width,
  required double dash,
  required double gap,
  required double phase,
}) {
  final paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = width
    ..color = color.withValues(alpha: opacity);
  _withRingTransform(canvas, (oval) {
    final path = Path()..addOval(oval);
    _drawDashed(canvas, path, paint, dash: dash, gap: gap, phase: phase);
  });
}

void _drawDashed(
  Canvas canvas,
  Path path,
  Paint paint, {
  required double dash,
  required double gap,
  required double phase,
}) {
  final period = dash + gap;
  final offset = phase % period;
  for (final metric in path.computeMetrics()) {
    var distance = -offset;
    while (distance < metric.length) {
      final start = math.max(0.0, distance);
      final end = math.min(metric.length, distance + dash);
      if (end > start) {
        canvas.drawPath(metric.extractPath(start, end), paint);
      }
      distance += period;
    }
  }
}

double _easeFor(double value) => _settleCurve.transform(value.clamp(0.0, 1.0));

const Curve _settleCurve = Cubic(0.05, 0.7, 0.1, 1.0);
