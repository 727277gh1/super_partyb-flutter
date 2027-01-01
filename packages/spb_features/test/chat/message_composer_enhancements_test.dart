import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  Future<void> pumpComposer(
    WidgetTester tester, {
    void Function(String)? onSubmit,
    String initialDraft = '',
    ValueChanged<String>? onDraftChanged,
    ValueNotifier<String>? replaceDraft,
    bool sending = false,
    bool autofocus = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              MessageComposer(
                onSubmit: onSubmit ?? (_) {},
                initialDraft: initialDraft,
                onDraftChanged: onDraftChanged,
                replaceDraft: replaceDraft,
                sending: sending,
                autofocus: autofocus,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('回填初始草稿并回调每次修改', (tester) async {
    final changes = <String>[];
    await pumpComposer(
      tester,
      initialDraft: '上次没发完',
      onDraftChanged: changes.add,
    );

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '上次没发完');
    expect(changes, isEmpty, reason: '初始回填不应反向写回');

    await tester.enterText(find.byType(TextField), '改了一点');
    expect(changes.last, '改了一点');
  });

  testWidgets('replaceDraft 整段替换草稿并聚焦', (tester) async {
    final replace = ValueNotifier<String>('');
    addTearDown(replace.dispose);
    await pumpComposer(tester, replaceDraft: replace);

    replace.value = '编辑后的提示词';
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '编辑后的提示词');
    expect(replace.value, isEmpty);
  });

  testWidgets('IME 组合输入期间 Enter 不发送，提交后恢复', (tester) async {
    final sent = <String>[];
    await pumpComposer(tester, onSubmit: sent.add, autofocus: true);

    final field = tester.widget<TextField>(find.byType(TextField));
    field.controller!.value = const TextEditingValue(
      text: 'ni',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, isEmpty, reason: '组合态 Enter 应交给输入法确认候选词');

    field.controller!.value = const TextEditingValue(
      text: '你好',
      selection: TextSelection.collapsed(offset: 2),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, ['你好']);
  });

  testWidgets('发送中禁用发送按钮并给出状态提示', (tester) async {
    await pumpComposer(
      tester,
      initialDraft: '正在发送',
      sending: true,
      onSubmit: (_) {},
    );

    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('composer-send')),
    );
    expect(button.onPressed, isNull);
    expect(button.tooltip, '发送中…');
    expect(find.byIcon(Icons.hourglass_empty), findsOneWidget);
  });

  testWidgets('空输入禁用发送时说明原因', (tester) async {
    await pumpComposer(tester);
    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('composer-send')),
    );
    expect(button.onPressed, isNull);
    expect(button.tooltip, '输入消息后可发送');
  });
}
