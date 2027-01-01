import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

import 'assistant_presence.dart';

part 'assistant_avatar_spec.dart';

class AssistantAvatarPainter extends CustomPainter {
  AssistantAvatarPainter({
    required this.size,
    required this.presence,
    this.previousPresence,
    required this.palette,
    required this.agentInitial,
    required this.inputLevel,
    this.activity = 0,
    required this.motion,
    this.overlayMotion = 1,
    this.bodyStage,
    this.bodyMotion = 1,
    this.highlightMotion = 1,
    this.eyesMotion = 1,
    this.mouthMotion = 1,
    this.tokens = const [],
    this.transition = 1,
    this.breath,
  });

  final double size;
  final AssistantPresence presence;
  final AssistantPresence? previousPresence;
  final AssistantAvatarPalette palette;
  final String agentInitial;
  final double inputLevel;

  /// 真实活动信号（流式正文长度/工具步骤变化）；只推动当前状态动效。
  final double activity;
  final double motion;

  /// 星环状态动效的进度（扫描/等待点/麦克风/喇叭/信息流），比主体更舒缓。
  final double overlayMotion;

  /// 入场动作按启动时的阶段收尾，表情和星环可先行切换。
  final AssistantPresenceStage? bodyStage;
  final double bodyMotion;

  // 正弦本身已有加减速，均匀推进相位让两侧峰值相距半个行程。
  double get bodySwing => math.sin(2 * math.pi * bodyMotion);

  /// 高光、眼睛、嘴巴各自独立的一次性局部动效；初始/减少动效时为 1。
  final double highlightMotion;
  final double eyesMotion;
  final double mouthMotion;

  /// 累积的活动小球（思考/工具）；减少动效时为空。
  final List<AssistantAvatarRingToken> tokens;

  /// 0 → 1：主阶段切换时用于五官形变的过渡（胶囊眼插值、线条眼先闭再开）。
  final double transition;

  /// 活动阶段持续期间的摆动标量，范围 [−1, 1]（约 4.8s 一个来回）；
  /// null = 静止。
  ///
  /// 与 [bodyMotion] 的一次性入场不同：它由心跳逐段续接，在两端点之间
  /// 平滑往返，不在每拍从零重起。减少动效时为 null。
  final double? breath;

  /// 持续摆动的当前偏移：-1 / +1 是两个端点，0 是中心。
  double get _sway => (breath ?? 0).clamp(-1.0, 1.0);

  double get _ease => _settleCurve.transform(motion.clamp(0.0, 1.0));

  /// 画布已随头像等比放大，64–180dp 之间只再补偿最多 25%。
  double get motionScale =>
      1 + .25 * ((size - 64) / (180 - 64)).clamp(0.0, 1.0);

  @override
  void paint(Canvas canvas, Size canvasSize) {
    final scale = canvasSize.shortestSide / 120;
    canvas.save();
    canvas.scale(scale);
    final spec = _specFor(presence.stage);
    if (size <= 36) {
      _paintBadge(canvas);
    } else if (size <= 48) {
      _paintSimple(canvas, spec);
    } else {
      _paintFull(canvas, spec);
    }
    canvas.restore();
  }

  /// 星环底色保持稳定；工具暖橙只体现在节点/小球上，避免整圈跳色。
  Color _ringColorOf(AssistantPresence value) => palette.ring;

  void _paintBadge(Canvas canvas) {
    canvas.drawCircle(
      const Offset(60, 60),
      52,
      Paint()..color = palette.badgeBackground,
    );
    canvas.save();
    canvas.translate(16.8, 16.8);
    canvas.scale(.72);
    canvas.drawPath(_bubblePath(), Paint()..color = palette.badgeBubble);
    final eyePaint = Paint()..color = palette.badgeEye;
    for (final rect in const [
      Rect.fromLTWH(39, 45, 9, 13),
      Rect.fromLTWH(72, 45, 9, 13),
    ]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(4.5)),
        eyePaint,
      );
    }
    canvas.restore();
    if (presence.modifiers.turnCompleted) {
      _paintGlyph(
        canvas,
        const Offset(21, 21),
        13,
        _RingGlyph.check,
        ringColor: _ringColorOf(presence),
        scale: _ease,
      );
    }
    // 小尺寸不画嘴，保留眼睛作为角色识别。
  }

  void _paintSimple(Canvas canvas, _AvatarSpec spec) {
    _paintRingBaseBack(canvas);
    final prev = previousPresence;
    final hasPrev =
        prev != null && prev.stage != presence.stage && transition < 1;
    final bubblePose = _bodyPose();
    _paintBubbleWithPose(canvas, bubblePose);
    if (hasPrev) {
      _paintFaceTransition(
        canvas,
        _specFor(prev.stage),
        spec,
        transition,
        bubblePose,
        simple: true,
      );
    } else {
      _paintFaceWithPose(canvas, spec, 1, bubblePose, simple: true);
    }
    if (presence.modifiers.turnCompleted) {
      _paintGlyph(
        canvas,
        const Offset(21, 21),
        13,
        _RingGlyph.check,
        ringColor: _ringColorOf(presence),
        scale: _ease,
      );
    }
  }

  void _paintFull(Canvas canvas, _AvatarSpec spec) {
    final prev = previousPresence;
    final hasPrev =
        prev != null && prev.stage != presence.stage && transition < 1;
    _paintRingBaseBack(canvas);
    final bubblePose = _bodyPose();
    _paintBubbleWithPose(canvas, bubblePose);
    if (hasPrev) {
      _paintFaceTransition(
        canvas,
        _specFor(prev.stage),
        spec,
        transition,
        bubblePose,
      );
    } else {
      _paintFaceWithPose(canvas, spec, 1, bubblePose);
    }
    _paintRingBaseFront(canvas);
    if (hasPrev) {
      _paintRingOverlay(
        canvas,
        prev,
        _specFor(prev.stage),
        opacity: 1 - transition,
        nodeMotion: 1,
        flowMotion: 1,
      );
    }
    _paintRingOverlay(
      canvas,
      presence,
      spec,
      opacity: hasPrev ? transition : 1,
      nodeMotion: overlayMotion,
      flowMotion: overlayMotion,
      tokens: tokens,
    );
    _paintModifierCue(canvas, presence);
    if (size >= 64) _paintAgentBadge(canvas);
  }

  Path _bubblePath() => Path()
    ..moveTo(60, 12)
    ..cubicTo(84, 12, 102, 29, 102, 52)
    ..cubicTo(102, 75, 84, 91, 62, 91)
    ..cubicTo(54, 91, 47, 88, 41, 83)
    ..lineTo(24, 94)
    ..cubicTo(20, 97, 14, 93, 16, 88)
    ..lineTo(22, 73)
    ..cubicTo(17, 67, 14, 60, 14, 52)
    ..cubicTo(14, 29, 36, 12, 60, 12)
    ..close();

  Path _highlightPath() => Path()
    ..moveTo(35, 27)
    ..cubicTo(43, 20, 53, 17, 63, 18)
    ..cubicTo(52, 21, 43, 27, 38, 36)
    ..cubicTo(35, 35, 33, 31, 35, 27)
    ..close();

  /// 星环后景：固定几何、固定品牌色、固定线宽与透明度。
  void _paintRingBaseBack(Canvas canvas) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = kAssistantAvatarRingStyle.width
      ..color = palette.ring.withValues(
        alpha: kAssistantAvatarRingStyle.opacity,
      );
    _withRingTransform(canvas, (oval) => canvas.drawOval(oval, paint));
  }

  /// 星环前景：与后景同一套固定样式，叠在气泡与尾巴之上。
  void _paintRingBaseFront(Canvas canvas) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = kAssistantAvatarRingStyle.width
      ..color = palette.ring.withValues(
        alpha: kAssistantAvatarRingStyle.opacity,
      );
    _withRingTransform(canvas, (oval) {
      final front = Path()..arcTo(oval, 0, math.pi, true);
      canvas.drawPath(front, paint);
    });
  }

  void _paintScanArc(
    Canvas canvas, {
    required double opacity,
    required double progress,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final env = math.sin(math.pi * t);
    if (env <= .01) return;
    final level = inputLevel.clamp(0.0, 1.0);
    final start =
        (10 + 130 * Curves.easeInOutCubic.transform(t)) * math.pi / 180;
    const sweep = 42 * math.pi / 180;
    _withRingTransform(canvas, (oval) {
      final path = Path()..arcTo(oval, start, sweep, false);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 11 + 4 * level
          ..color = palette.ring.withValues(
            alpha: (.18 + .12 * level) * env * opacity,
          ),
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 4.8 + 1.2 * level
          ..color = palette.ring.withValues(alpha: .95 * env * opacity),
      );
    });
  }

  /// 等待/加载：对话气泡与 Agent 右侧的星环上三个小点依次闪动；
  /// 不在气泡后方的那段弧上。动画结束回到稳定可见。
  void _paintWaitingDots(
    Canvas canvas, {
    required double opacity,
    required double progress,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final env = math.sin(math.pi * t);
    const angles = [320.0, 340.0, 360.0];
    for (var i = 0; i < angles.length; i++) {
      final wave = .5 + .5 * math.cos(2 * math.pi * (t * 1.5 - i / 3));
      final strength = env * wave;
      final point = _ellipsePoint(angles[i]);
      final radius = 4.4 * (.9 + .22 * strength);
      final alpha = (.45 + .55 * strength) * opacity;
      canvas.drawCircle(
        point,
        radius + 2.6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = palette.ring.withValues(alpha: .2 * strength * opacity),
      );
      canvas.drawCircle(
        point,
        radius + 2.4,
        Paint()..color = palette.surface.withValues(alpha: opacity),
      );
      canvas.drawCircle(
        point,
        radius,
        Paint()..color = palette.ring.withValues(alpha: alpha),
      );
    }
  }

  void _paintStateBadgeBase(
    Canvas canvas,
    Offset center,
    double radius,
    double opacity,
  ) {
    canvas.drawCircle(
      center,
      radius,
      Paint()..color = palette.surface.withValues(alpha: opacity),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..color = palette.ring.withValues(alpha: opacity),
    );
  }

  void _paintMicBadge(
    Canvas canvas, {
    required double opacity,
    required double progress,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final ease = _settleCurve.transform(t);
    final pulse = math.sin(math.pi * Curves.easeInOutCubic.transform(t));
    final center = _ellipsePoint(210);
    final radius = 16 * (.86 + .14 * ease);
    final k = radius / 16;
    if (pulse > .01) {
      canvas.drawCircle(
        center,
        radius + 2.4 + 3.2 * pulse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = palette.ring.withValues(alpha: .28 * (1 - pulse) * opacity),
      );
    }
    _paintStateBadgeBase(canvas, center, radius, opacity);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 2.4
      ..color = palette.ring.withValues(alpha: opacity);
    final cx = center.dx;
    final cy = center.dy;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, cy - 2.6 * k),
          width: 5.2 * k,
          height: 8.4 * k,
        ),
        Radius.circular(2.6 * k),
      ),
      stroke,
    );
    canvas.drawArc(
      Rect.fromCircle(center: Offset(cx, cy - 1.8 * k), radius: 4.8 * k),
      0,
      math.pi,
      false,
      stroke,
    );
    canvas.drawLine(Offset(cx, cy + 2.8 * k), Offset(cx, cy + 5.4 * k), stroke);
    canvas.drawLine(
      Offset(cx - 3.4 * k, cy + 5.6 * k),
      Offset(cx + 3.4 * k, cy + 5.6 * k),
      stroke,
    );
    final tickAlpha = (.35 + .65 * pulse) * opacity;
    final tick = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2
      ..color = palette.ring.withValues(alpha: tickAlpha);
    canvas.drawLine(
      Offset(cx + 6.0 * k, cy - 2.8 * k),
      Offset(cx + 8.0 * k, cy - 4.0 * k),
      tick,
    );
    canvas.drawLine(
      Offset(cx + 6.2 * k, cy + .4 * k),
      Offset(cx + 8.4 * k, cy + 1.0 * k),
      tick,
    );
  }

  void _paintSpeakerBadge(
    Canvas canvas, {
    required double opacity,
    required double progress,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final ease = _settleCurve.transform(t);
    final pulse = math.sin(math.pi * Curves.easeInOutCubic.transform(t));
    final center = _ellipsePoint(210);
    final radius = 16 * (.86 + .14 * ease);
    final k = radius / 16;
    _paintStateBadgeBase(canvas, center, radius, opacity);
    final cx = center.dx;
    final cy = center.dy;
    final speaker = Path()
      ..moveTo(cx - 7.2 * k, cy - 2.4 * k)
      ..lineTo(cx - 4.0 * k, cy - 2.4 * k)
      ..lineTo(cx - .4 * k, cy - 5.8 * k)
      ..lineTo(cx - .4 * k, cy + 5.8 * k)
      ..lineTo(cx - 4.0 * k, cy + 2.4 * k)
      ..lineTo(cx - 7.2 * k, cy + 2.4 * k)
      ..close();
    canvas.drawPath(
      speaker,
      Paint()..color = palette.ring.withValues(alpha: opacity),
    );
    final wavePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.3
      ..color = palette.ring.withValues(alpha: (.45 + .55 * pulse) * opacity);
    for (var i = 0; i < 2; i++) {
      final r = (4.4 + i * 3.0 + 1.3 * pulse) * k;
      canvas.drawArc(
        Rect.fromCircle(center: Offset(cx + 1.0 * k, cy), radius: r),
        -0.72,
        1.44,
        false,
        wavePaint,
      );
    }
  }

  /// 星环上的状态动画层：麦克风/扫描/等待点/活动小球/喇叭、信息流、
  /// 监听光晕与加载/不可用虚线弧。星环本体不在这里重画。
  void _paintRingOverlay(
    Canvas canvas,
    AssistantPresence value,
    _AvatarSpec spec, {
    required double opacity,
    required double nodeMotion,
    required double flowMotion,
    List<AssistantAvatarRingToken> tokens = const [],
  }) {
    if (opacity <= 0) return;
    final ringColor = palette.ring;

    if (value.stage == AssistantPresenceStage.listening) {
      final level = inputLevel.clamp(0.0, 1.0);
      final glowPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2.5 + 3.5 * level
        ..color = ringColor.withValues(alpha: (.12 + .34 * level) * opacity);
      _withRingTransform(canvas, (oval) {
        final front = Path()..arcTo(oval, 0, math.pi, true);
        canvas.drawPath(front, glowPaint);
      });
    }

    final accent = switch (value.stage) {
      AssistantPresenceStage.awaitingUser => palette.toolRing,
      AssistantPresenceStage.error => palette.error,
      _ => null,
    };
    if (accent != null) {
      final accentPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 5.5
        ..color = accent.withValues(alpha: .28 * opacity);
      _withRingTransform(canvas, (oval) {
        final front = Path()..arcTo(oval, 0, math.pi, true);
        canvas.drawPath(front, accentPaint);
      });
    }

    if (value.stage == AssistantPresenceStage.unavailable) {
      _drawDashedOval(
        canvas,
        color: palette.outline,
        opacity: .42 * opacity,
        width: 3.2,
        dash: 5,
        gap: 7,
        phase: 0,
      );
    }

    final loading =
        value.modifiers.attachmentsLoading || value.modifiers.retrying;
    if (loading) {
      _drawDashedOval(
        canvas,
        color: ringColor,
        opacity: .82 * opacity,
        width: 3.2,
        dash: 4,
        gap: 6,
        phase: flowMotion * 12,
      );
    }

    if (spec.scan) {
      _paintScanArc(canvas, opacity: opacity, progress: nodeMotion);
    }
    if (spec.waitingDots || spec.loadingDots) {
      _paintWaitingDots(canvas, opacity: opacity, progress: nodeMotion);
    }

    if (spec.flow) {
      final partial = value.modifiers.partialTts;
      final flowPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = partial ? 5.5 : 6.5
        ..color = ringColor.withValues(alpha: .9 * opacity);
      _withRingTransform(canvas, (oval) {
        final flowPath = Path()
          ..arcTo(oval, 45 * math.pi / 180, 125 * math.pi / 180, true);
        _drawDashed(
          canvas,
          flowPath,
          flowPaint,
          dash: partial ? 3 : 2,
          gap: partial ? 8 : 12,
          phase: flowMotion * 14 + activity * 2.4,
        );
      });
    }

    _paintTokens(canvas, tokens, opacity: opacity);

    final glyph = value.modifiers.turnCompleted ? _RingGlyph.check : spec.glyph;
    if (glyph != _RingGlyph.none) {
      final glyphColor = switch (glyph) {
        _RingGlyph.alert => palette.error,
        _RingGlyph.question => palette.toolRing,
        _ => ringColor,
      };
      _paintGlyph(
        canvas,
        _ellipsePoint(210),
        16,
        glyph,
        ringColor: glyphColor,
        opacity: opacity,
        scale: .86 + .14 * _easeFor(nodeMotion),
      );
    } else if (spec.mic) {
      _paintMicBadge(canvas, opacity: opacity, progress: nodeMotion);
    } else if (spec.speaker) {
      _paintSpeakerBadge(canvas, opacity: opacity, progress: nodeMotion);
    }
  }

  void _paintTokens(
    Canvas canvas,
    List<AssistantAvatarRingToken> tokens, {
    required double opacity,
  }) {
    if (tokens.isEmpty || opacity <= 0) return;
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final p = token.progress.clamp(0.0, 1.0);
      // 从 Agent 右下侧沿前景环向左：先出现的小球走得更远，后来者跟在后面。
      final target = 118.0 - i * 20.0;
      final angle = 70.0 + (target - 70.0) * p;
      final point = _ellipsePoint(angle);
      final appear = Curves.easeOutCubic.transform((p / .25).clamp(0.0, 1.0));
      final fadeOut =
          1 - Curves.easeInCubic.transform(((p - .76) / .24).clamp(0.0, 1.0));
      final alpha = appear * fadeOut * opacity;
      if (alpha <= 0) continue;
      final color = token.kind == AssistantAvatarRingTokenKind.tooling
          ? palette.toolRing
          : palette.ring;
      // 滑动过程带一次有限的工作脉冲：光晕外扩、拖尾亮起；到达终点前淡出
      // 并移除，不在星环上留下常驻圆点。
      final working = math.sin(math.pi * p).clamp(0.0, 1.0);
      final radius =
          8.2 *
          (.62 + .38 * appear) *
          (1 + .08 * working) *
          (.6 + .4 * fadeOut);
      if (working > .02) {
        _withRingTransform(canvas, (oval) {
          final trailPath = Path()
            ..arcTo(
              oval,
              (angle - 14) * math.pi / 180,
              14 * math.pi / 180,
              false,
            );
          canvas.drawPath(
            trailPath,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..strokeWidth = 2.2
              ..color = color.withValues(alpha: .24 * working * alpha),
          );
        });
      }
      canvas.drawCircle(
        point,
        radius + 5.4 + 2.6 * working,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2 + .8 * working
          ..color = color.withValues(alpha: (.16 + .16 * working) * alpha),
      );
      canvas.drawCircle(
        point,
        radius + 2.2 + .6 * working,
        Paint()..color = palette.surface.withValues(alpha: alpha),
      );
      canvas.drawCircle(
        point,
        radius,
        Paint()..color = color.withValues(alpha: alpha),
      );
    }
  }

  void _paintGlyph(
    Canvas canvas,
    Offset center,
    double radius,
    _RingGlyph glyph, {
    required Color ringColor,
    double opacity = 1,
    double scale = 1,
  }) {
    if (opacity <= 0) return;
    final r = radius * scale;
    canvas.drawCircle(
      center,
      r,
      Paint()..color = palette.surface.withValues(alpha: opacity),
    );
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (radius >= 16 ? 3.2 : 2.4) * scale
        ..color = ringColor.withValues(alpha: opacity),
    );
    if (glyph == _RingGlyph.check) {
      final k = r / 16;
      final path = Path()
        ..moveTo(center.dx - 7.5 * k, center.dy)
        ..lineTo(center.dx - 2.7 * k, center.dy + 5.5 * k)
        ..lineTo(center.dx + 8 * k, center.dy - 6.5 * k);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = (radius >= 16 ? 7 : 4.5) * scale
          ..color = ringColor.withValues(alpha: opacity),
      );
      return;
    }
    final text = glyph == _RingGlyph.question ? '?' : '!';
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: ringColor.withValues(alpha: opacity),
          fontSize: SpbType.metaSize * (radius >= 16 ? 1.75 : 1.25) * scale,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
    );
  }

  void _paintModifierCue(Canvas canvas, AssistantPresence value) {
    final cue = value.modifiers.cue;
    if (cue == AssistantPresenceModifierCue.none) return;
    final appear = _ease;
    if (appear <= 0) return;
    const center = Offset(99, 28);
    const radius = 11.5;
    final scale = .76 + .24 * appear;
    final alpha = appear;
    final isWarm =
        cue == AssistantPresenceModifierCue.needsConfirmation ||
        cue == AssistantPresenceModifierCue.needsChoice;
    final isError = cue == AssistantPresenceModifierCue.oversizedAttachment;
    final accent = isError
        ? palette.error
        : isWarm
        ? palette.toolRing
        : cue == AssistantPresenceModifierCue.muted
        ? palette.outline
        : _ringColorOf(value);
    final r = radius * scale;
    canvas.drawCircle(
      center,
      r,
      Paint()..color = palette.surface.withValues(alpha: alpha),
    );
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4 * scale
        ..color = accent.withValues(alpha: alpha),
    );
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 2.4 * scale
      ..color = accent.withValues(alpha: alpha);
    final fill = Paint()..color = accent.withValues(alpha: alpha);
    switch (cue) {
      case AssistantPresenceModifierCue.muted:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: center.translate(0, -1),
              width: 5.5 * scale,
              height: 8 * scale,
            ),
            Radius.circular(3 * scale),
          ),
          stroke,
        );
        canvas.drawLine(
          center.translate(-5 * scale, 5 * scale),
          center.translate(5 * scale, -5 * scale),
          stroke,
        );
      case AssistantPresenceModifierCue.historyReview:
        canvas.drawCircle(center, 5 * scale, stroke);
        canvas.drawLine(center.translate(0, -3 * scale), center, stroke);
        canvas.drawLine(
          center,
          center.translate(3 * scale, 1.5 * scale),
          stroke,
        );
      case AssistantPresenceModifierCue.oversizedAttachment:
        canvas.drawLine(
          center.translate(0, -5 * scale),
          center.translate(0, 1.5 * scale),
          stroke,
        );
        canvas.drawCircle(center.translate(0, 4.8 * scale), 1.4 * scale, fill);
      case AssistantPresenceModifierCue.editPending:
        canvas.drawLine(
          center.translate(-4 * scale, 4 * scale),
          center.translate(3.5 * scale, -3.5 * scale),
          stroke,
        );
        canvas.drawLine(
          center.translate(3.5 * scale, -3.5 * scale),
          center.translate(5 * scale, -5 * scale),
          stroke,
        );
      case AssistantPresenceModifierCue.retrying:
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: 5 * scale),
          -math.pi * .25,
          math.pi * 1.5,
          false,
          stroke,
        );
        final tip = center.translate(3.8 * scale, -4.2 * scale);
        canvas.drawLine(tip, tip.translate(-3.4 * scale, -.8 * scale), stroke);
        canvas.drawLine(tip, tip.translate(.8 * scale, 3.2 * scale), stroke);
      case AssistantPresenceModifierCue.blockedByMainWindow:
        canvas.drawRect(
          Rect.fromCenter(center: center, width: 10 * scale, height: 8 * scale),
          stroke,
        );
        canvas.drawLine(
          center.translate(-4 * scale, -1.5 * scale),
          center.translate(4 * scale, -1.5 * scale),
          stroke,
        );
      case AssistantPresenceModifierCue.fillBusy:
      case AssistantPresenceModifierCue.attachmentsLoading:
      case AssistantPresenceModifierCue.partialTts:
        for (final dx in const [-4.0, 0.0, 4.0]) {
          canvas.drawCircle(center.translate(dx * scale, 0), 1.5 * scale, fill);
        }
      case AssistantPresenceModifierCue.needsConfirmation:
        canvas.drawCircle(center, 4.8 * scale, fill);
      case AssistantPresenceModifierCue.needsChoice:
        canvas.drawCircle(center.translate(-2.6 * scale, 0), 2.8 * scale, fill);
        canvas.drawCircle(center.translate(2.6 * scale, 0), 2.8 * scale, fill);
      case AssistantPresenceModifierCue.dragging:
        canvas.drawLine(
          center.translate(0, -5 * scale),
          center.translate(0, 4 * scale),
          stroke,
        );
        canvas.drawLine(
          center.translate(0, 4 * scale),
          center.translate(-3 * scale, 1 * scale),
          stroke,
        );
        canvas.drawLine(
          center.translate(0, 4 * scale),
          center.translate(3 * scale, 1 * scale),
          stroke,
        );
      case AssistantPresenceModifierCue.none:
        break;
    }
  }

  void _paintAgentBadge(Canvas canvas) {
    const center = Offset(98, 95);
    canvas.drawCircle(center, 13, Paint()..color = palette.surface);
    canvas.drawCircle(
      center,
      13,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = palette.agentStroke,
    );
    final text = agentInitial.isEmpty ? '助' : agentInitial.characters.first;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: palette.agentText,
          fontSize: SpbType.metaSize * 1.25,
          fontWeight: FontWeight.w700,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
    );
  }

  ({double dx, double dy, double scale, double rotation}) _bodyPose() {
    final stage = presence.stage;
    final ({double dx, double dy, double scale, double rotation}) base =
        switch (stage) {
          AssistantPresenceStage.paused => (
            dx: 0,
            dy: 2,
            scale: 1,
            rotation: 0,
          ),
          AssistantPresenceStage.listening => (
            dx: 0,
            dy: 0,
            // 电平主要反馈在星环，避免音量峰值带动整张脸跳动。
            scale: 1.02 + .006 * inputLevel.clamp(0.0, 1.0),
            rotation: 0,
          ),
          AssistantPresenceStage.thinking ||
          AssistantPresenceStage.waiting ||
          AssistantPresenceStage.tooling => (
            dx: 0,
            dy: 0,
            scale: 1,
            rotation: -2 * math.pi / 180,
          ),
          AssistantPresenceStage.speaking => (
            dx: 0,
            dy: 0,
            scale: 1,
            rotation: 1.5 * math.pi / 180,
          ),
          _ => (dx: 0, dy: 0, scale: 1, rotation: 0),
        };
    final micro = _microBodyPose(bodyStage ?? stage);
    final sway = _microSwayPose(stage);
    final m = motionScale;
    return (
      dx: base.dx + (micro.dx + sway.dx) * m,
      dy: base.dy + (micro.dy + sway.dy) * m,
      scale: base.scale * (1 + ((micro.scale - 1) + (sway.scale - 1)) * m),
      rotation: base.rotation + (micro.rotation + sway.rotation) * m,
    );
  }

  /// 活动阶段持续期间的轻摆（由 [breath] 驱动，幅度 ≤ 1.2 个单位）。
  ///
  /// 与一次性的 [_microBodyPose] 叠加：入场弹跳收住后由它接手，不断档、
  /// 也不每拍从零重起。静态阶段（暂停/错误/不可用）不摆。
  ({double dx, double dy, double scale, double rotation}) _microSwayPose(
    AssistantPresenceStage stage,
  ) {
    final s = _sway;
    const deg = math.pi / 180;
    return switch (stage) {
      AssistantPresenceStage.idle => (
        dx: 0,
        dy: -.9 * s,
        scale: 1 + .008 * s,
        rotation: 0,
      ),
      AssistantPresenceStage.connecting || AssistantPresenceStage.listening => (
        dx: 0,
        dy: -.6 * s,
        scale: 1 + .006 * s,
        rotation: 0,
      ),
      AssistantPresenceStage.transcribing || AssistantPresenceStage.sending => (
        dx: 0,
        dy: -1.1 * s,
        scale: 1,
        rotation: 0,
      ),
      AssistantPresenceStage.understanding => (
        dx: 1.2 * s,
        dy: -.3 * s,
        scale: 1,
        rotation: 1.2 * deg * s,
      ),
      AssistantPresenceStage.awaitingUser || AssistantPresenceStage.replying =>
        (dx: 0, dy: -.8 * s, scale: 1 + .006 * s, rotation: .8 * deg * s),
      AssistantPresenceStage.waiting ||
      AssistantPresenceStage.thinking ||
      AssistantPresenceStage.tooling => (
        dx: 0,
        dy: -.6 * s,
        scale: 1,
        rotation: 1.2 * deg * s,
      ),
      AssistantPresenceStage.preparingSpeech => (
        dx: 0,
        dy: -.4 * s,
        scale: 1 + .01 * s,
        rotation: 0,
      ),
      AssistantPresenceStage.speaking => (
        dx: 0,
        dy: -.5 * s,
        scale: 1 + .01 * s,
        rotation: 1.5 * deg * s,
      ),
      _ => (dx: 0, dy: 0, scale: 1, rotation: 0),
    };
  }

  /// 气泡主体的一次性微动效；t=1 时包络为 0，保证自然回到静止。
  ({double dx, double dy, double scale, double rotation}) _microBodyPose(
    AssistantPresenceStage stage,
  ) {
    final env = math.sin(math.pi * bodyMotion);
    final swing = bodySwing;
    const deg = math.pi / 180;
    return switch (stage) {
      AssistantPresenceStage.idle => (
        dx: 0,
        dy: -.6 * env,
        scale: 1 + .012 * env,
        rotation: 0,
      ),
      AssistantPresenceStage.connecting => (
        dx: 0,
        dy: -.4 * env,
        scale: 1 + .018 * env,
        rotation: 0,
      ),
      AssistantPresenceStage.listening => (
        dx: 0,
        dy: -.4 * env,
        scale: 1 + .012 * env,
        rotation: 0,
      ),
      AssistantPresenceStage.transcribing => (
        dx: 0,
        dy: -1.2 * env,
        scale: 1,
        rotation: 0,
      ),
      AssistantPresenceStage.understanding => (
        dx: 1.0 * swing,
        dy: 0,
        scale: 1,
        rotation: 1.2 * deg * swing,
      ),
      AssistantPresenceStage.awaitingUser => (
        dx: 0,
        dy: -2 * env,
        scale: 1 + .01 * env,
        rotation: 0,
      ),
      AssistantPresenceStage.sending => (
        dx: 0,
        dy: -2 * env,
        scale: 1,
        rotation: 0,
      ),
      AssistantPresenceStage.waiting => (
        dx: 0,
        dy: 0,
        scale: 1 + .01 * env,
        rotation: 0,
      ),
      AssistantPresenceStage.thinking => (
        dx: 0,
        dy: -1 * env,
        scale: 1,
        rotation: 1.5 * deg * swing,
      ),
      AssistantPresenceStage.tooling => (
        dx: 0,
        dy: -1.2 * env,
        scale: 1,
        rotation: .8 * deg * swing,
      ),
      AssistantPresenceStage.replying => (
        dx: 0,
        dy: -1.5 * env,
        scale: 1,
        rotation: 0,
      ),
      AssistantPresenceStage.preparingSpeech => (
        dx: 0,
        dy: 0,
        scale: 1 + .015 * env,
        rotation: 0,
      ),
      AssistantPresenceStage.speaking => (
        dx: 0,
        dy: 0,
        scale: 1 + .012 * env,
        rotation: 1.5 * deg * swing,
      ),
      _ => (dx: 0, dy: 0, scale: 1, rotation: 0),
    };
  }

  void _applyPose(
    Canvas canvas,
    ({double dx, double dy, double scale, double rotation}) pose,
  ) {
    if (pose.dx != 0 || pose.dy != 0) canvas.translate(pose.dx, pose.dy);
    if (pose.scale != 1) {
      canvas.translate(60, 60);
      canvas.scale(pose.scale);
      canvas.translate(-60, -60);
    }
    if (pose.rotation != 0) {
      canvas.translate(60, 60);
      canvas.rotate(pose.rotation);
      canvas.translate(-60, -60);
    }
  }

  void _paintBubbleWithPose(
    Canvas canvas,
    ({double dx, double dy, double scale, double rotation}) pose,
  ) {
    canvas.save();
    _applyPose(canvas, pose);
    final bubble = _bubblePath();
    canvas.drawPath(bubble, Paint()..color = palette.bubble);
    canvas.drawPath(
      bubble,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..strokeJoin = StrokeJoin.round
        ..color = palette.outline,
    );
    final highlightT = ((highlightMotion - .08) / .92).clamp(0.0, 1.0);
    final highlightEnv =
        math.sin(math.pi * Curves.easeInOutCubic.transform(highlightT)) *
        motionScale;
    final level = inputLevel.clamp(0.0, 1.0);
    // 高光随持续摆动一起呼吸：摆到哪一侧就亮一点，不单独每拍闪一次。
    final breathEnv = (_sway + 1) * .5;
    final highlightAlpha =
        (palette.highlightOpacity *
                (1 - .12 * highlightEnv) *
                (1 - .08 * breathEnv * motionScale) *
                (1 + .06 * level))
            .clamp(0.0, 1.0);
    canvas.save();
    canvas.translate(0, -.6 * highlightEnv);
    canvas.translate(49, 27);
    canvas.scale(1 + .015 * highlightEnv);
    canvas.translate(-49, -27);
    canvas.drawPath(
      _highlightPath(),
      Paint()..color = palette.highlight.withValues(alpha: highlightAlpha),
    );
    canvas.restore();
    canvas.restore();
  }

  void _paintFaceWithPose(
    Canvas canvas,
    _AvatarSpec spec,
    double opacity,
    ({double dx, double dy, double scale, double rotation}) pose, {
    bool simple = false,
  }) {
    if (opacity <= 0) return;
    canvas.save();
    _applyPose(canvas, pose);
    _paintEyes(canvas, spec.eyes, opacity);
    if (!simple) {
      _paintMouth(canvas, spec.mouth, opacity);
    }
    canvas.restore();
  }

  /// 主阶段切换时的五官过渡：胶囊眼插值位置与大小，线条眼（闭眼/笑眼/
  /// 下垂眼）或圆嘴这类无法插值的形状走「先闭后开」——在过渡中点换成新
  /// 形状。看起来是抬眼/眨眼后换表情，而不是两张脸透明度交叉。
  void _paintFaceTransition(
    Canvas canvas,
    _AvatarSpec from,
    _AvatarSpec to,
    double transition,
    ({double dx, double dy, double scale, double rotation}) pose, {
    bool simple = false,
  }) {
    final t = Curves.easeInOutCubic.transform(transition.clamp(0.0, 1.0));
    canvas.save();
    _applyPose(canvas, pose);
    final fromRects = _eyeRects(from.eyes);
    final toRects = _eyeRects(to.eyes);
    if (fromRects != null && toRects != null) {
      _paintEyeRects(canvas, fromRects, toRects, t, 1);
    } else {
      // 先闭后开：前半段把旧眼压成线，后半段把新眼从线里展开。
      const squashAxis = 49.0;
      if (t < .5) {
        final k = 1 - .92 * (t * 2);
        canvas.save();
        canvas.translate(0, squashAxis);
        canvas.scale(1, k);
        canvas.translate(0, -squashAxis);
        _paintEyes(canvas, from.eyes, 1);
        canvas.restore();
      } else {
        final k = .08 + .92 * ((t - .5) * 2);
        canvas.save();
        canvas.translate(0, squashAxis);
        canvas.scale(1, k);
        canvas.translate(0, -squashAxis);
        _paintEyes(canvas, to.eyes, 1);
        canvas.restore();
      }
    }
    if (!simple) _paintMouthTransition(canvas, from.mouth, to.mouth, t);
    canvas.restore();
  }

  /// 胶囊眼样式（填充圆角矩形）的几何；线条眼返回 null。
  List<Rect>? _eyeRects(_EyeStyle eyes) => switch (eyes) {
    _EyeStyle.wide => const [
      Rect.fromLTWH(38, 39, 11, 17),
      Rect.fromLTWH(71, 39, 11, 17),
    ],
    _EyeStyle.up => const [
      Rect.fromLTWH(40, 38, 9, 14),
      Rect.fromLTWH(71, 38, 9, 14),
    ],
    _EyeStyle.upRight => const [
      Rect.fromLTWH(44, 38, 9, 14),
      Rect.fromLTWH(75, 38, 9, 14),
    ],
    _EyeStyle.side => const [
      Rect.fromLTWH(44, 42, 9, 14),
      Rect.fromLTWH(75, 42, 9, 14),
    ],
    _EyeStyle.open => const [
      Rect.fromLTWH(40, 42, 9, 14),
      Rect.fromLTWH(71, 42, 9, 14),
    ],
    _EyeStyle.closed || _EyeStyle.happy || _EyeStyle.sad => null,
  };

  void _paintEyeRects(
    Canvas canvas,
    List<Rect> from,
    List<Rect> to,
    double t,
    double opacity,
  ) {
    final paint = Paint()..color = palette.face.withValues(alpha: opacity);
    for (var i = 0; i < 2; i++) {
      final a = from[i];
      final b = to[i];
      final rect = Rect.lerp(a, b, t)!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(rect.width / 2)),
        paint,
      );
    }
  }

  void _paintEyes(Canvas canvas, _EyeStyle eyes, double opacity) {
    final a = opacity.clamp(0.0, 1.0);
    final fill = Paint()..color = palette.face.withValues(alpha: a);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 4.5
      ..color = palette.face.withValues(alpha: a);
    void eye(double x, double y, double w, double h) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h),
          Radius.circular(w / 2),
        ),
        fill,
      );
    }

    final t = ((eyesMotion - .12) / .88).clamp(0.0, 1.0);
    final env = math
        .sin(math.pi * Curves.easeInOutCubic.transform(t))
        .clamp(0.0, 1.0);
    final envScaled = env * motionScale;
    final level = inputLevel.clamp(0.0, 1.0);
    var scaleX = 1.0;
    var scaleY = 1.0;
    switch (eyes) {
      case _EyeStyle.open:
      case _EyeStyle.side:
        // 阶段切换时只眯一下（真正的闭眼交给「先闭后开」过渡），
        // 不要每次换状态都整只眼睛眨没。
        scaleY = (1 - .3 * envScaled).clamp(.6, 1.0);
      case _EyeStyle.up:
      case _EyeStyle.upRight:
        scaleY = (1 - .18 * envScaled).clamp(.7, 1.0);
      case _EyeStyle.wide:
        scaleX = 1 + .02 * level;
        scaleY = 1 + .05 * envScaled + .04 * level;
      case _EyeStyle.happy:
        scaleY = (1 - .06 * envScaled).clamp(.85, 1.0);
      case _EyeStyle.closed:
      case _EyeStyle.sad:
        break;
    }
    canvas.save();
    if (scaleX != 1 || scaleY != 1) {
      canvas.translate(0, 49);
      canvas.scale(scaleX, scaleY);
      canvas.translate(0, -49);
    }

    switch (eyes) {
      case _EyeStyle.closed:
        final path = Path()
          ..moveTo(39, 49)
          ..quadraticBezierTo(44, 53, 49, 49)
          ..moveTo(71, 49)
          ..quadraticBezierTo(76, 53, 81, 49);
        canvas.drawPath(path, stroke);
      case _EyeStyle.wide:
        eye(38, 39, 11, 17);
        eye(71, 39, 11, 17);
      case _EyeStyle.up:
        eye(40, 38, 9, 14);
        eye(71, 38, 9, 14);
      case _EyeStyle.upRight:
        eye(44, 38, 9, 14);
        eye(75, 38, 9, 14);
      case _EyeStyle.side:
        eye(44, 42, 9, 14);
        eye(75, 42, 9, 14);
      case _EyeStyle.happy:
        final path = Path()
          ..moveTo(38, 50)
          ..quadraticBezierTo(44, 42, 50, 50)
          ..moveTo(70, 50)
          ..quadraticBezierTo(76, 42, 82, 50);
        canvas.drawPath(path, stroke);
      case _EyeStyle.sad:
        final path = Path()
          ..moveTo(39, 46)
          ..lineTo(49, 51)
          ..moveTo(71, 51)
          ..lineTo(81, 46);
        canvas.drawPath(path, stroke);
      case _EyeStyle.open:
        eye(40, 42, 9, 14);
        eye(71, 42, 9, 14);
    }
    canvas.restore();
  }

  /// 线条嘴统一成一段二次贝塞尔（起点 / 控制点 / 终点），便于在阶段
  /// 切换时直接插值；圆嘴（`o`）单独处理。
  (Offset, Offset, Offset)? _mouthPoints(_MouthStyle mouth) => switch (mouth) {
    _MouthStyle.smile => (
      const Offset(54, 62),
      const Offset(60, 67),
      const Offset(66, 62),
    ),
    _MouthStyle.line => (
      const Offset(55, 63),
      const Offset(60, 63),
      const Offset(65, 63),
    ),
    _MouthStyle.flat => (
      const Offset(56, 63),
      const Offset(60, 63),
      const Offset(64, 63),
    ),
    _MouthStyle.think => (
      const Offset(55, 64),
      const Offset(59, 61.2),
      const Offset(65, 62.8),
    ),
    _MouthStyle.o => null,
  };

  Paint _mouthPaint(double opacity) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..strokeWidth = 3.2
    ..color = palette.face.withValues(alpha: opacity.clamp(0.0, 1.0));

  void _paintMouthTransition(
    Canvas canvas,
    _MouthStyle from,
    _MouthStyle to,
    double t,
  ) {
    final a = _mouthPoints(from);
    final b = _mouthPoints(to);
    if (a != null && b != null) {
      Offset lerp(Offset p, Offset q) => Offset.lerp(p, q, t)!;
      final (p0, c0, p1) = a;
      final (q0, c1, q1) = b;
      canvas.drawPath(
        Path()
          ..moveTo(lerp(p0, q0).dx, lerp(p0, q0).dy)
          ..quadraticBezierTo(
            lerp(c0, c1).dx,
            lerp(c0, c1).dy,
            lerp(p1, q1).dx,
            lerp(p1, q1).dy,
          ),
        _mouthPaint(1),
      );
      return;
    }
    // 圆嘴无法与线条插值：前半段把旧嘴压成线，后半段把新嘴从线里展开。
    const axis = 64.0;
    final k = t < .5 ? 1 - (t * 2) : (t - .5) * 2;
    canvas.save();
    canvas.translate(60, axis);
    canvas.scale(1, math.max(.08, k));
    canvas.translate(-60, -axis);
    _paintMouth(canvas, t < .5 ? from : to, 1);
    canvas.restore();
  }

  void _paintMouth(Canvas canvas, _MouthStyle mouth, double opacity) {
    final stroke = _mouthPaint(opacity);
    final t = ((mouthMotion - .16) / .84).clamp(0.0, 1.0);
    final env = math
        .sin(math.pi * Curves.easeInOutCubic.transform(t))
        .clamp(0.0, 1.0);
    final envScaled = env * motionScale;
    var scaleX = 1.0;
    var scaleY = 1.0;
    switch (mouth) {
      case _MouthStyle.o:
        // 开合跟随星环包络（与喇叭声波同步），
        // 不再每收到一次播放进度就从零重开。
        final talk =
            math.sin(math.pi * overlayMotion.clamp(0.0, 1.0)).abs() *
            motionScale;
        scaleX = 1 - .06 * talk;
        scaleY = 1 + .28 * talk;
      case _MouthStyle.smile:
        scaleX = 1 + .05 * envScaled;
        scaleY = 1 + .03 * envScaled;
      case _MouthStyle.think:
        scaleX = 1 + .04 * envScaled;
        scaleY = 1 + .12 * envScaled;
      case _MouthStyle.line:
      case _MouthStyle.flat:
        break;
    }
    canvas.save();
    if (scaleX != 1 || scaleY != 1) {
      canvas.translate(60, 64);
      canvas.scale(scaleX, scaleY);
      canvas.translate(-60, -64);
    }
    switch (mouth) {
      case _MouthStyle.o:
        canvas.drawOval(
          Rect.fromCenter(center: const Offset(60, 64), width: 6, height: 7),
          stroke,
        );
      default:
        final (p0, c, p1) = _mouthPoints(mouth)!;
        canvas.drawPath(
          Path()
            ..moveTo(p0.dx, p0.dy)
            ..quadraticBezierTo(c.dx, c.dy, p1.dx, p1.dy),
          stroke,
        );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(AssistantAvatarPainter oldDelegate) =>
      oldDelegate.size != size ||
      oldDelegate.presence != presence ||
      oldDelegate.previousPresence != previousPresence ||
      oldDelegate.palette != palette ||
      oldDelegate.agentInitial != agentInitial ||
      oldDelegate.inputLevel != inputLevel ||
      oldDelegate.activity != activity ||
      oldDelegate.motion != motion ||
      oldDelegate.overlayMotion != overlayMotion ||
      oldDelegate.bodyStage != bodyStage ||
      oldDelegate.bodyMotion != bodyMotion ||
      oldDelegate.highlightMotion != highlightMotion ||
      oldDelegate.eyesMotion != eyesMotion ||
      oldDelegate.mouthMotion != mouthMotion ||
      oldDelegate.transition != transition ||
      oldDelegate.breath != breath ||
      !listEquals(oldDelegate.tokens, tokens);
}
