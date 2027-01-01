import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

class _Task extends Fake implements QuickCaptureReplyTask {
  final result = Completer<String>();
  bool cancelled = false;
  @override
  Future<String> run(String input, {void Function(String)? onProgress}) =>
      result.future;
  @override
  void cancel() => cancelled = true;
  @override
  void reset() {}
  @override
  void dispose() => cancelled = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const input = ExternalTextInput();
  const target = ExternalTextTarget(7);
  late List<String> calls;
  late Future<Object?> Function(MethodCall) handler;

  setUp(() {
    calls = [];
    handler = (call) async => call.method == 'capture' ? 7 : true;
    messenger.setMockMethodCallHandler(ExternalTextInput.channel, (call) async {
      calls.add(call.method);
      return handler(call);
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') calls.add('clipboard');
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(ExternalTextInput.channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('捕获编号、恢复焦点、校验、写剪贴板、粘贴的顺序', () async {
    expect((await input.capture())?.id, 7);
    expect(
      await input.insert(
        target,
        '中文\n多行',
        hideOverlay: () async {
          calls.add('hide');
        },
        isCurrent: () => true,
      ),
      isTrue,
    );
    expect(calls, [
      'capture',
      'canPaste',
      'hide',
      'activate',
      'validate',
      'clipboard',
      'paste',
    ]);
  });

  test('用户切换窗口导致 canPaste=false 时不抢焦点、不修改剪贴板', () async {
    handler = (_) async => false;
    expect(
      await input.insert(
        target,
        '回复',
        hideOverlay: () async {
          calls.add('hide');
        },
        isCurrent: () => true,
      ),
      isFalse,
    );
    expect(calls, ['canPaste']);
  });

  test('恢复窗口后控件焦点不同，不能修改剪贴板或发送按键', () async {
    handler = (call) async => call.method != 'validate';
    expect(
      await input.insert(
        target,
        '回复',
        hideOverlay: () async {},
        isCurrent: () => true,
      ),
      isFalse,
    );
    expect(calls, ['canPaste', 'activate', 'validate']);
  });

  test('校验在途时取消，迟到的 true 不能触发隐藏和粘贴', () async {
    final gate = Completer<bool>();
    handler = (_) => gate.future;
    var current = true;
    final result = input.insert(
      target,
      '回复',
      hideOverlay: () async {
        calls.add('hide');
      },
      isCurrent: () => current,
    );
    await Future<void>.delayed(Duration.zero);
    current = false;
    gate.complete(true);
    expect(await result, isFalse);
    expect(calls, ['canPaste']);
  });

  test('缺少原生实现时返回不可用', () async {
    messenger.setMockMethodCallHandler(ExternalTextInput.channel, null);
    expect(await input.capture(), isNull);
    expect(
      await input.insert(
        target,
        '回复',
        hideOverlay: () async {},
        isCurrent: () => true,
      ),
      isFalse,
    );
  });

  test('完整回答只插入一次，不能重复点击生成', () async {
    final task = _Task();
    final controller = QuickCaptureFillController(
      task: task,
      input: input,
      target: () => target,
      hideOverlay: () async {
        calls.add('hide');
      },
      restoreOverlay: () async {
        calls.add('restore');
      },
    );
    addTearDown(controller.dispose);
    final generating = controller.generate('需求');
    task.result.complete('完整回答');
    await generating;
    await controller.generate('需求');
    expect(controller.inserted, isTrue);
    expect(calls.where((call) => call == 'paste'), hasLength(1));
  });

  test('切换窗口后的结果保留供复制，悬浮窗不会重新抢焦点', () async {
    final task = _Task();
    handler = (_) async => false;
    final controller = QuickCaptureFillController(
      task: task,
      input: input,
      target: () => target,
      hideOverlay: () async {
        calls.add('hide');
      },
      restoreOverlay: () async {
        calls.add('restore');
      },
    );
    addTearDown(controller.dispose);
    final generating = controller.generate('需求');
    task.result.complete('保留的回答');
    await generating;
    expect(controller.reply, '保留的回答');
    expect(controller.inserted, isFalse);
    expect(calls, ['canPaste']);
  });

  test('离开页面后到达的回复不会粘贴', () async {
    final task = _Task();
    final controller = QuickCaptureFillController(
      task: task,
      input: input,
      target: () => target,
      hideOverlay: () async {},
      restoreOverlay: () async {},
    );
    final generating = controller.generate('需求');
    controller.dispose();
    task.result.complete('迟到的回答');
    await generating;
    expect(calls, isEmpty);
    expect(task.cancelled, isTrue);
  });
}
