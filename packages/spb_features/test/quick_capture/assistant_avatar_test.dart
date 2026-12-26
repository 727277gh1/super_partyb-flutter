import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/spb_features.dart';

Widget _host(
  AssistantAvatarMood mood, {
  bool reduceMotion = false,
  AssistantAvatarReaction? reaction,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Center(
      child: AssistantAvatar(
        initial: 'P',
        mood: mood,
        size: 96,
        reaction: reaction,
      ),
    ),
  ),
);

BoxDecoration _decoration(WidgetTester tester) {
  final container = tester.widget<Container>(
    find
        .descendant(
          of: find.byType(AssistantAvatar),
          matching: find.byType(Container),
        )
        .first,
  );
  return container.decoration! as BoxDecoration;
}

void main() {
  testWidgets('思考 / 回答 / 出错的状态环有轻重之分（§11.47）', (tester) async {
    double width() => (_decoration(tester).border! as Border).top.width;
    double alpha() => (_decoration(tester).border! as Border).top.color.a;

    await tester.pumpWidget(_host(AssistantAvatarMood.thinking));
    expect(width(), 2.5);
    final thinkingAlpha = alpha();

    await tester.pumpWidget(_host(AssistantAvatarMood.speaking));
    expect(width(), 2.5);
    expect(
      alpha(),
      greaterThan(thinkingAlpha),
      reason: '回答中要压过思考中：环更实，用户不读状态文字也看得出来',
    );
    expect(alpha(), lessThanOrEqualTo(1));

    await tester.pumpWidget(_host(AssistantAvatarMood.error));
    expect(width(), 2.5);

    await tester.pumpWidget(_host(AssistantAvatarMood.idle));
    expect(width(), 2.0);
    await tester.pumpAndSettle();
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
}
