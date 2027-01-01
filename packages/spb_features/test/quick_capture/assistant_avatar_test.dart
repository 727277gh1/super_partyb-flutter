import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_design/spb_design.dart' show SpbDuration;
import 'package:spb_features/spb_features.dart';

Widget _host(
  AssistantAvatarMood mood, {
  AssistantPresence? presence,
  double size = 96,
  bool reduceMotion = false,
  AssistantAvatarReaction? reaction,
  ValueListenable<double>? level,
  double activity = 0,
  String initial = 'P',
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Center(
      child: AssistantAvatar(
        initial: initial,
        mood: mood,
        presence: presence,
        size: size,
        reaction: reaction,
        level: level,
        activity: activity,
      ),
    ),
  ),
);

dynamic avatarPainter(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(
    find
        .descendant(
          of: find.byType(AssistantAvatar),
          matching: find.byType(CustomPaint),
        )
        .first,
  );
  return paint.painter;
}

void main() {
  test('星环本体样式固定，不随主阶段或输入电平换主体', () {
    for (final stage in AssistantPresenceStage.values) {
      final style = assistantAvatarRingStyle(stage);
      expect(style, kAssistantAvatarRingStyle);
      expect(style.dashed, isFalse);
      final loud = assistantAvatarRingStyle(stage, inputLevel: 1);
      expect(loud, style);
    }
    expect(
      assistantAvatarRingStyle(AssistantPresenceStage.listening, inputLevel: 1),
      assistantAvatarRingStyle(AssistantPresenceStage.listening, inputLevel: 0),
    );
  });

  testWidgets('形态变化播一次有限脉冲，能自然静止', (tester) async {
    await tester.pumpWidget(_host(AssistantAvatarMood.listening));
    await tester.pumpWidget(_host(AssistantAvatarMood.thinking));
    // 脉冲期间有帧在排；有限动画结束后必须能 settle（不能无限循环）。
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    // 同一形态重建不再重播。
    await tester.pumpWidget(_host(AssistantAvatarMood.thinking));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('减少动效时形态脉冲与短反应都保持静止', (tester) async {
    await tester.pumpWidget(
      _host(AssistantAvatarMood.thinking, reduceMotion: true),
    );
    await tester.pumpWidget(
      _host(AssistantAvatarMood.speaking, reduceMotion: true),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        reduceMotion: true,
        reaction: const AssistantAvatarReaction(
          AssistantAvatarReactionType.modeSwitch,
          1,
        ),
      ),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('换形态的短反应是有限动画（§11.47）', (tester) async {
    await tester.pumpWidget(_host(AssistantAvatarMood.idle));
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        reaction: const AssistantAvatarReaction(
          AssistantAvatarReactionType.modeSwitch,
          2,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('开麦中与不可用是独立状态（§11.47）', (tester) async {
    await tester.pumpWidget(_host(AssistantAvatarMood.connecting));
    expect(
      tester.widget<AssistantAvatar>(find.byType(AssistantAvatar)).mood,
      AssistantAvatarMood.connecting,
    );
    await tester.pumpWidget(_host(AssistantAvatarMood.disabled));
    expect(
      tester.widget<AssistantAvatar>(find.byType(AssistantAvatar)).mood,
      AssistantAvatarMood.disabled,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('16 个主阶段与各档尺寸都能绘制且能自然静止', (tester) async {
    for (final stage in AssistantPresenceStage.values) {
      for (final size in const [
        36.0,
        48.0,
        64.0,
        72.0,
        96.0,
        120.0,
        144.0,
        180.0,
      ]) {
        await tester.pumpWidget(
          _host(
            AssistantAvatarMood.idle,
            presence: AssistantPresence(
              stage: stage,
              modifiers: AssistantPresenceModifiers(
                turnCompleted: stage == AssistantPresenceStage.idle,
              ),
            ),
            size: size,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(
          find.descendant(
            of: find.byType(AssistantAvatar),
            matching: find.byType(CustomPaint),
          ),
          findsWidgets,
        );
      }
    }
  });

  testWidgets('大尺寸头像同步放大局部动效幅度', (tester) async {
    Future<double> scaleAt(double size) async {
      await tester.pumpWidget(
        _host(
          AssistantAvatarMood.idle,
          presence: const AssistantPresence(stage: AssistantPresenceStage.idle),
          size: size,
        ),
      );
      await tester.pumpAndSettle();
      return avatarPainter(tester).motionScale as double;
    }

    expect(await scaleAt(64), 1);
    final compact = await scaleAt(72);
    final preview = await scaleAt(96);
    final hero = await scaleAt(120);
    final extraLarge = await scaleAt(144);
    final callStage = await scaleAt(180);
    expect(compact, greaterThan(1));
    expect(preview, greaterThan(compact));
    expect(hero, greaterThan(preview));
    expect(extraLarge, greaterThan(hero));
    expect(callStage, greaterThan(extraLarge));
    expect(callStage, 1.25);
    expect(await scaleAt(240), callStage);
  });

  testWidgets('180dp 主体入场匀速推进相位，两侧摆动峰值相隔 400ms', (tester) async {
    await tester.pumpWidget(_host(AssistantAvatarMood.idle, size: 180));
    await tester.pumpWidget(_host(AssistantAvatarMood.thinking, size: 180));
    for (final peak in [1.0, 0.0, -1.0, 0.0]) {
      await tester.pump(const Duration(milliseconds: 200));
      expect(avatarPainter(tester).bodySwing, closeTo(peak, .001));
    }
    expect(avatarPainter(tester).bodyMotion, 1);
    expect(avatarPainter(tester).highlightMotion, closeTo(.8, .001));
    await tester.pumpAndSettle();
  });

  testWidgets('监听电平变化只重绘头像，不产生无限动画', (tester) async {
    final level = ValueNotifier<double>(0);
    await tester.pumpWidget(_host(AssistantAvatarMood.listening, level: level));
    level.value = .8;
    await tester.pump(SpbDuration.pulse * 2);
    expect(avatarPainter(tester).inputLevel, .8);
    expect(avatarPainter(tester).breath, isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(
      _host(AssistantAvatarMood.listening, level: level, reduceMotion: true),
    );
    level.value = .2;
    await tester.pump();
    expect(avatarPainter(tester).inputLevel, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    level.dispose();
  });
  testWidgets('修饰位徽记可绘制，变化触发一次有限过渡', (tester) async {
    final cues = <AssistantPresenceModifiers>[
      const AssistantPresenceModifiers(muted: true),
      const AssistantPresenceModifiers(historyReview: true),
      const AssistantPresenceModifiers(oversizedAttachment: true),
      const AssistantPresenceModifiers(editPending: true),
      const AssistantPresenceModifiers(retrying: true),
      const AssistantPresenceModifiers(blockedByMainWindow: true),
      const AssistantPresenceModifiers(fillBusy: true),
      const AssistantPresenceModifiers(attachmentsLoading: true),
      const AssistantPresenceModifiers(partialTts: true),
      const AssistantPresenceModifiers(needsConfirmation: true),
      const AssistantPresenceModifiers(needsChoice: true),
      const AssistantPresenceModifiers(dragging: true),
      const AssistantPresenceModifiers(turnCompleted: true),
    ];
    for (final modifiers in cues) {
      expect(modifiers.any, isTrue);
      for (final size in const [48.0, 64.0, 96.0]) {
        await tester.pumpWidget(
          _host(
            AssistantAvatarMood.idle,
            presence: AssistantPresence(
              stage: AssistantPresenceStage.idle,
              modifiers: modifiers,
            ),
            size: size,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);
      }
    }
    expect(
      const AssistantPresenceModifiers(
        muted: true,
        oversizedAttachment: true,
      ).cue,
      AssistantPresenceModifierCue.muted,
    );
    expect(
      const AssistantPresenceModifiers(turnCompleted: true).cue,
      AssistantPresenceModifierCue.none,
    );

    await tester.pumpWidget(_host(AssistantAvatarMood.idle));
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.idle,
          modifiers: AssistantPresenceModifiers(turnCompleted: true),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('减少动效时修饰位变化保持静止', (tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        reduceMotion: true,
        presence: const AssistantPresence(stage: AssistantPresenceStage.idle),
      ),
    );
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        reduceMotion: true,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.idle,
          modifiers: AssistantPresenceModifiers(
            muted: true,
            partialTts: true,
            turnCompleted: true,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
  List<AssistantAvatarRingToken> ringTokens(WidgetTester tester) {
    final dynamic painter = avatarPainter(tester);
    final dynamic tokens = painter.tokens;
    return (tokens as List<Object?>).cast<AssistantAvatarRingToken>();
  }

  testWidgets('各活动主阶段都会触发局部微动效，静态阶段保持静止', (tester) async {
    const staticStages = {
      AssistantPresenceStage.unavailable,
      AssistantPresenceStage.paused,
      AssistantPresenceStage.error,
    };
    for (final stage in AssistantPresenceStage.values) {
      // 每个活动阶段都从静止阶段进入，避免把思考↔工具不重启的规则
      // 混进“每个阶段自身都能播放微动效”的验证里。
      final baseStage = staticStages.contains(stage)
          ? AssistantPresenceStage.idle
          : AssistantPresenceStage.paused;
      await tester.pumpWidget(
        _host(
          AssistantAvatarMood.idle,
          presence: AssistantPresence(stage: baseStage),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        _host(
          AssistantAvatarMood.idle,
          presence: AssistantPresence(stage: stage),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      final painter = avatarPainter(tester);
      if (staticStages.contains(stage)) {
        expect(painter.bodyMotion, 1, reason: '$stage 不应有主体微动效');
        expect(painter.highlightMotion, 1, reason: '$stage 不应有高光微动效');
        expect(painter.eyesMotion, 1, reason: '$stage 不应有眼睛微动效');
        expect(painter.mouthMotion, 1, reason: '$stage 不应有嘴巴微动效');
      } else {
        expect(painter.bodyMotion, greaterThan(0), reason: '$stage 主体微动效');
        expect(painter.bodyMotion, lessThan(1), reason: '$stage 主体微动效');
        expect(painter.highlightMotion, greaterThan(0), reason: '$stage 高光微动效');
        expect(painter.highlightMotion, lessThan(1), reason: '$stage 高光微动效');
        expect(painter.eyesMotion, greaterThan(0), reason: '$stage 眼睛微动效');
        expect(painter.eyesMotion, lessThan(1), reason: '$stage 眼睛微动效');
        expect(painter.mouthMotion, greaterThan(0), reason: '$stage 嘴巴微动效');
        expect(painter.mouthMotion, lessThan(1), reason: '$stage 嘴巴微动效');
      }
      await tester.pumpAndSettle();
      final settled = avatarPainter(tester);
      expect(settled.bodyMotion, 1);
      expect(settled.highlightMotion, 1);
      expect(settled.eyesMotion, 1);
      expect(settled.mouthMotion, 1);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }
  });

  testWidgets('等待切思考会重新触发姿态微动效', (tester) async {
    AssistantPresence presence(AssistantPresenceStage stage) =>
        AssistantPresence(stage: stage);
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: presence(AssistantPresenceStage.waiting),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));
    final before = avatarPainter(tester).bodyMotion as double;
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: presence(AssistantPresenceStage.thinking),
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));
    final after = avatarPainter(tester).bodyMotion as double;
    expect(after, lessThan(before), reason: '等待→思考应重新开始思考姿态微动效');
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('主体、高光、眼睛、嘴巴由独立控制器驱动并自然静止', (tester) async {
    await tester.pumpWidget(_host(AssistantAvatarMood.idle));
    await tester.pumpWidget(_host(AssistantAvatarMood.thinking));
    await tester.pump(const Duration(milliseconds: 120));

    var painter = avatarPainter(tester);
    final bodyMotion = painter.bodyMotion as double;
    final eyesMotion = painter.eyesMotion as double;
    expect(bodyMotion, greaterThan(0));
    expect(bodyMotion, lessThan(1));
    expect(painter.highlightMotion, greaterThan(0));
    expect(painter.highlightMotion, lessThan(1));
    expect(eyesMotion, greaterThan(0));
    expect(eyesMotion, lessThan(1));
    expect(painter.mouthMotion, greaterThan(0));
    expect(painter.mouthMotion, lessThan(1));
    expect(
      eyesMotion,
      isNot(closeTo(bodyMotion, .01)),
      reason: '眼睛使用更短的独立控制器，不应与主体晃动同步推进',
    );

    await tester.pumpAndSettle();
    painter = avatarPainter(tester);
    expect(painter.bodyMotion, 1);
    expect(painter.highlightMotion, 1);
    expect(painter.eyesMotion, 1);
    expect(painter.mouthMotion, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('思考/工具切换不重启主体局部动效', (tester) async {
    AssistantPresence presence(AssistantPresenceStage stage) =>
        AssistantPresence(stage: stage);
    await tester.pumpWidget(_host(AssistantAvatarMood.idle));
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.thinking),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));
    final before = avatarPainter(tester).bodyMotion as double;

    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.tooling),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    final after = avatarPainter(tester).bodyMotion as double;
    expect(after, greaterThan(before), reason: '思考↔工具只累积星环小球，不能把主体微动效重置回起点');
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('减少动效时主体、高光、眼睛、嘴巴保持静止', (tester) async {
    await tester.pumpWidget(
      _host(AssistantAvatarMood.idle, reduceMotion: true),
    );
    await tester.pumpWidget(
      _host(AssistantAvatarMood.speaking, reduceMotion: true),
    );
    await tester.pump();
    final painter = avatarPainter(tester);
    expect(painter.bodyMotion, 1);
    expect(painter.highlightMotion, 1);
    expect(painter.eyesMotion, 1);
    expect(painter.mouthMotion, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('思考/工具快速切换累积星环小球，进入数据流后跳过队列', (tester) async {
    AssistantPresence presence(AssistantPresenceStage stage) =>
        AssistantPresence(stage: stage);
    await tester.pumpWidget(_host(AssistantAvatarMood.idle));
    expect(ringTokens(tester), isEmpty);

    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.thinking),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    var tokens = ringTokens(tester);
    expect(tokens.length, 1);
    expect(tokens.single.kind, AssistantAvatarRingTokenKind.thinking);
    final thinkingProgress = tokens.single.progress;
    expect(thinkingProgress, greaterThan(0));
    expect(thinkingProgress, lessThan(1));

    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.tooling),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    tokens = ringTokens(tester);
    expect(tokens.map((t) => t.kind).toList(), [
      AssistantAvatarRingTokenKind.thinking,
      AssistantAvatarRingTokenKind.tooling,
    ]);
    expect(
      tokens.first.progress,
      greaterThan(thinkingProgress),
      reason: '加入工具小球不能把已经出发的思考小球重置回起点',
    );

    // 快速来回切换不重复累积，也不重启整段动画。
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.thinking),
      ),
    );
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.tooling),
      ),
    );
    await tester.pump();
    expect(ringTokens(tester).length, 2);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    // 输出数据流：跳过排队的中间动画，直接清空小球并进入回复流。
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        presence: presence(AssistantPresenceStage.replying),
      ),
    );
    await tester.pump();
    expect(ringTokens(tester), isEmpty);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('滑动小球到达终点前淡出并移除，不累积在星环上', (tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.thinking,
        ),
      ),
    );
    await tester.pump(SpbDuration.pulse);
    expect(ringTokens(tester).single.progress, greaterThan(.8));
    // 完成回调在到达终点后的第一帧执行。
    const frame = Duration(milliseconds: 16);
    await tester.pump(SpbDuration.avatarRingTravel - SpbDuration.pulse + frame);
    expect(ringTokens(tester), isEmpty);

    // 第二拍补发，期间没有真实信号也能持续提示工作中。
    await tester.pump(
      SpbDuration.pulse * 2 - SpbDuration.avatarRingTravel - frame,
    );
    expect(ringTokens(tester).length, 1);
    await tester.pump(SpbDuration.avatarRingTravel + frame);
    expect(ringTokens(tester), isEmpty);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('五官播完即切换最新状态，主体与高光不被重置也不阻塞反馈', (tester) async {
    AssistantPresence presence(AssistantPresenceStage stage) =>
        AssistantPresence(stage: stage);
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: presence(AssistantPresenceStage.idle),
      ),
    );
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.thinking),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      avatarPainter(tester).presence.stage,
      AssistantPresenceStage.thinking,
    );
    final thinkingMotion = avatarPainter(tester).bodyMotion as double;
    expect(thinkingMotion, greaterThan(0));
    expect(thinkingMotion, lessThan(1));

    // 当前 thinking 动效还没播完时快速经过 tooling 到 replying。
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: presence(AssistantPresenceStage.tooling),
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        presence: presence(AssistantPresenceStage.replying),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      avatarPainter(tester).presence.stage,
      AssistantPresenceStage.thinking,
      reason: 'thinking 的表情还没播完，不能跳到 replying',
    );
    final continuedMotion = avatarPainter(tester).bodyMotion as double;
    expect(
      continuedMotion,
      greaterThan(thinkingMotion),
      reason: '后续状态不能把当前动效重置回起点',
    );
    expect(continuedMotion, lessThan(1));

    // 480ms 表情到点就切换，不等 800ms 主体或 1000ms 高光。
    await tester.pump(const Duration(milliseconds: 279));
    expect(
      avatarPainter(tester).presence.stage,
      AssistantPresenceStage.thinking,
    );
    await tester.pump(const Duration(milliseconds: 17));
    expect(
      avatarPainter(tester).presence.stage,
      AssistantPresenceStage.replying,
      reason: '中间 tooling 未播就过去，应直接跳到最新 replying',
    );
    expect(avatarPainter(tester).transition, 0);
    expect(avatarPainter(tester).bodyStage, AssistantPresenceStage.thinking);
    expect(avatarPainter(tester).bodyMotion, closeTo(.62, .001));
    expect(avatarPainter(tester).highlightMotion, closeTo(.496, .001));
    await tester.pump(const Duration(milliseconds: 160));
    expect(avatarPainter(tester).transition, closeTo(1 / 3, .001));
    expect(avatarPainter(tester).bodyMotion, closeTo(.82, .001));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('活动状态持续期间心跳重复有限动效，离开状态后停止', (tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.preparingSpeech,
        ),
      ),
    );
    // 首拍从中心摆到一侧，星环单独走一拍，主体入场与高光不重播。
    await tester.pump(SpbDuration.pulse);
    expect(avatarPainter(tester).breath, closeTo(0, .001));
    expect(avatarPainter(tester).overlayMotion, 0);
    expect(avatarPainter(tester).bodyMotion, 1);
    expect(avatarPainter(tester).highlightMotion, 1);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(avatarPainter(tester).breath, closeTo(1, .001));
    expect(tester.binding.hasScheduledFrame, isFalse);

    // 第二拍开始完整单程；第三拍只续星环，不会让主体提前折返。
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 1090));
    expect(avatarPainter(tester).breath, closeTo(0, .001));
    await tester.pump(const Duration(milliseconds: 110));
    expect(avatarPainter(tester).breath, lessThan(0));
    expect(avatarPainter(tester).overlayMotion, 0);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(avatarPainter(tester).breath, closeTo(-1, .001));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(avatarPainter(tester).eyesMotion, 0);
    await tester.pump(SpbDuration.avatarBlink);
    expect(avatarPainter(tester).eyesMotion, 1);
    expect(avatarPainter(tester).breath, greaterThan(-1));

    // 离开活动状态后心跳取消，不再产生新帧。
    await tester.pumpWidget(_host(AssistantAvatarMood.idle));
    await tester.pumpAndSettle();
    await tester.pump(SpbDuration.pulse * 4);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(avatarPainter(tester).breath, isNull);
  });

  testWidgets('思考和工具切换共用心跳，运行中开启减少动效立即停止', (tester) async {
    Widget work(AssistantPresenceStage stage, {bool reduce = false}) => _host(
      AssistantAvatarMood.thinking,
      presence: AssistantPresence(stage: stage),
      reduceMotion: reduce,
    );
    await tester.pumpWidget(work(AssistantPresenceStage.thinking));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(work(AssistantPresenceStage.tooling));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 490));
    expect(avatarPainter(tester).breath, closeTo(.5, .001));
    await tester.pumpWidget(work(AssistantPresenceStage.thinking));
    await tester.pump(const Duration(milliseconds: 490));
    expect(avatarPainter(tester).breath, closeTo(1, .001));
    await tester.pumpWidget(
      work(AssistantPresenceStage.thinking, reduce: true),
    );
    await tester.pump(SpbDuration.pulse * 4);
    expect(avatarPainter(tester).breath, isNull);
    expect(ringTokens(tester), isEmpty);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('真实活动信号推进回复与工具动效', (tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.tooling,
        ),
        activity: 1,
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    final firstProgress = ringTokens(tester).single.progress;
    expect(firstProgress, greaterThan(0));
    expect(firstProgress, lessThan(1));

    // 真实步骤变化只在当前没有同类小球在途时才发新球；在途的小球继续
    // 走向终点，不被拉回起点（拉回起点看起来就是「跳一下」）。
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.tooling,
        ),
        activity: 2,
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(
      ringTokens(tester).single.progress,
      greaterThan(firstProgress),
      reason: '在途小球不能被步骤变化重置回起点',
    );
    await tester.pump(SpbDuration.avatarRingTravel);
    expect(ringTokens(tester), isEmpty);
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.tooling,
        ),
        activity: 3,
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(
      ringTokens(tester).single.kind,
      AssistantAvatarRingTokenKind.tooling,
    );
    await tester.pumpAndSettle();

    // 回复阶段：正文长度只推进信息流相位，不重置任何控制器。
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.replying,
        ),
        activity: 12,
      ),
    );
    await tester.pumpAndSettle();
    expect(avatarPainter(tester).activity, 12);
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.replying,
        ),
        activity: 40,
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(avatarPainter(tester).activity, 40);
    expect(
      avatarPainter(tester).bodyMotion as double,
      1,
      reason: '流式增量不能把主体入场重置回起点',
    );
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('播报状态的真实电平只进入绘制参数，不重启动效', (tester) async {
    final level = ValueNotifier<double>(0);
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.speaking,
        ),
        level: level,
      ),
    );
    await tester.pumpAndSettle();
    level.value = .6;
    await tester.pump();
    // 播放进度每个音频帧都在变；若用它重置嘴巴/主体，控制器永远停在
    // 起点附近，看起来就是随播放抖动。嘴形开合由星环包络驱动。
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(avatarPainter(tester).inputLevel as double, .6);
    expect(avatarPainter(tester).mouthMotion as double, 1);
    expect(avatarPainter(tester).bodyMotion as double, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    level.dispose();
  });

  testWidgets('五官切换是形变：胶囊眼插值，线条眼先闭后开', (tester) async {
    AssistantPresence presence(AssistantPresenceStage stage) =>
        AssistantPresence(stage: stage);
    // idle（圆眼）→ thinking（向上看）：两只胶囊眼从 (40,42) 移到 (40,38)。
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: presence(AssistantPresenceStage.idle),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: presence(AssistantPresenceStage.thinking),
      ),
    );
    await tester.pump(const Duration(milliseconds: 240));
    final painter = avatarPainter(tester);
    expect(painter.previousPresence?.stage, AssistantPresenceStage.idle);
    // 中段在形变，不是两张脸的透明度交叉。
    expect(painter.transition as double, greaterThan(0));
    expect(painter.transition as double, lessThan(1));
    await tester.pumpAndSettle();
    expect(avatarPainter(tester).transition as double, 1);

    // thinking → paused（闭眼）：线条眼走「先闭后开」，不插值。
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: presence(AssistantPresenceStage.paused),
      ),
    );
    await tester.pump(const Duration(milliseconds: 240));
    expect(
      avatarPainter(tester).previousPresence?.stage,
      AssistantPresenceStage.thinking,
    );
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('减少动效时快速状态切换直接显示最新状态', (tester) async {
    AssistantPresence presence(AssistantPresenceStage stage) =>
        AssistantPresence(stage: stage);
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        reduceMotion: true,
        presence: presence(AssistantPresenceStage.idle),
      ),
    );
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        reduceMotion: true,
        presence: presence(AssistantPresenceStage.thinking),
      ),
    );
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.speaking,
        reduceMotion: true,
        presence: presence(AssistantPresenceStage.replying),
      ),
    );
    await tester.pump();
    final painter = avatarPainter(tester);
    expect(painter.presence.stage, AssistantPresenceStage.replying);
    expect(painter.bodyMotion, 1);
    expect(painter.highlightMotion, 1);
    expect(painter.eyesMotion, 1);
    expect(painter.mouthMotion, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('等待回复只显示右侧等待点，不推思考圆点', (tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.idle,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.waiting,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(ringTokens(tester), isEmpty);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('减少动效时不创建星环累积小球', (tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAvatarMood.thinking,
        reduceMotion: true,
        presence: const AssistantPresence(
          stage: AssistantPresenceStage.thinking,
        ),
      ),
    );
    await tester.pump();
    expect(ringTokens(tester), isEmpty);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
