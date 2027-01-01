import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  Widget host(
    Widget child, {
    TargetPlatform platform = TargetPlatform.android,
  }) {
    return MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(body: child),
    );
  }

  testWidgets('移动端常驻展示继续/重新生成/反馈并回传选择', (tester) async {
    var continued = 0;
    var regenerated = 0;
    final feedback = <bool>[];
    await tester.pumpWidget(
      host(
        AssistantMessageBubble(
          text: '回复正文',
          interrupted: true,
          onContinue: () => continued++,
          onRegenerate: () => regenerated++,
          onFeedback: feedback.add,
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('assistant-continue')));
    await tester.tap(find.byKey(const ValueKey('assistant-regenerate')));
    await tester.tap(find.byKey(const ValueKey('assistant-feedback-up')));
    await tester.tap(find.byKey(const ValueKey('assistant-feedback-down')));
    expect(continued, 1);
    expect(regenerated, 1);
    expect(feedback, [true, false]);
  });

  testWidgets('桌面端悬停后显示次要操作', (tester) async {
    var edited = 0;
    await tester.pumpWidget(
      host(
        UserMessageBubble(text: '用户消息', onEdit: () => edited++),
        platform: TargetPlatform.linux,
      ),
    );

    expect(find.byTooltip('编辑提示词'), findsNothing);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: Offset.zero);
    await gesture.moveTo(tester.getCenter(find.byType(UserMessageBubble)));
    await tester.pumpAndSettle();

    expect(find.byTooltip('编辑提示词'), findsOneWidget);
    await tester.tap(find.byTooltip('编辑提示词'));
    expect(edited, 1);
  });

  testWidgets('桌面端键盘聚焦消息后显示次要操作', (tester) async {
    await tester.pumpWidget(
      host(
        UserMessageBubble(text: '用户消息', onEdit: () {}),
        platform: TargetPlatform.linux,
      ),
    );

    expect(find.byTooltip('编辑提示词'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(find.byTooltip('编辑提示词'), findsOneWidget);
  });

  testWidgets('移动端用户消息直接显示编辑入口', (tester) async {
    var edited = 0;
    await tester.pumpWidget(
      host(UserMessageBubble(text: '用户消息', onEdit: () => edited++)),
    );
    expect(find.byTooltip('编辑提示词'), findsOneWidget);
    await tester.tap(find.byTooltip('编辑提示词'));
    expect(edited, 1);
  });

  testWidgets('减少动效时流式 Markdown 关闭 reveal 动画', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: AssistantMessageBubble(text: '正在生成', isStreaming: true),
          ),
        ),
      ),
    );
    final md = tester.widget<GptMarkdown>(find.byType(GptMarkdown));
    expect(md.animation, GptMarkdownAnimation.none);
    expect(md.blockAnimation, GptMarkdownBlockAnimation.none);
  });

  testWidgets('完成后提供独立的完成播报节点', (tester) async {
    await tester.pumpWidget(host(const AssistantMessageBubble(text: '完成')));
    final semantics = tester.getSemantics(find.bySemanticsLabel('回复已完成'));
    expect(semantics.label, '回复已完成');
  });
}
