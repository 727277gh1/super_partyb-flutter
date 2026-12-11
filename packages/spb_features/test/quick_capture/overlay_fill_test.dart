import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

class _Fill extends ChangeNotifier implements QuickCaptureFillController {
  @override
  bool busy = false;
  @override
  bool inserted = false;
  @override
  String status = '';
  @override
  String? reply;
  final instructions = <String>[];
  int cancels = 0;
  @override
  Future<void> generate(String instruction) async {
    instructions.add(instruction);
    busy = true;
    status = '正在生成回复…';
    notifyListeners();
  }

  void finish({bool success = false}) {
    busy = false;
    inserted = success;
    reply = '生成的中文回复';
    status = success ? '已向原输入框发送粘贴' : '请复制回复';
    notifyListeners();
  }

  @override
  void cancel() {
    cancels++;
    busy = false;
    notifyListeners();
  }

  @override
  void reset() {
    reply = null;
    inserted = busy = false;
    status = '';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('生成模式使用独立任务，等待时可停止，不经过普通投递回调', (tester) async {
    final fill = _Fill();
    final mode = ValueNotifier(true);
    var submissions = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: OverlayQuickCapturePage(
          fillController: fill,
          fillMode: mode,
          submit:
              ({
                required input,
                required attachments,
                onUploadProgress,
                SubmissionAttempt? attempt,
                bool Function()? canEnqueue,
              }) async {
                submissions++;
                throw StateError('不应进入普通投递');
              },
          dragDrop: const NoopDragDropCapability(),
        ),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('overlay-input')),
      '帮我写通知',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pump();
    expect(fill.instructions, ['帮我写通知']);
    expect(submissions, 0);
    expect(find.text('停止等待'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('overlay-cancel')));
    await tester.pump();
    expect(fill.cancels, 1);
    await tester.pumpWidget(const SizedBox());
    fill.dispose();
    mode.dispose();
  });

  testWidgets('填入失败保留正文并支持复制；离开页面停止在途自动填入', (tester) async {
    final fill = _Fill();
    final mode = ValueNotifier(true);
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: OverlayQuickCapturePage(
          fillController: fill,
          fillMode: mode,
          submit: ({
            required input,
            required attachments,
            onUploadProgress,
            SubmissionAttempt? attempt,
            bool Function()? canEnqueue,
          }) async => throw StateError('普通投递'),
          dragDrop: const NoopDragDropCapability(),
        ),
      ),
    );
    fill.finish();
    await tester.pump();
    expect(find.text('生成的中文回复'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('overlay-copy-reply')));
    await tester.pump();
    expect(clipboard, '生成的中文回复');
    fill.busy = true;
    await tester.pumpWidget(const SizedBox());
    expect(fill.cancels, 1);
    fill.dispose();
    mode.dispose();
  });

  testWidgets('成功填入后只关闭一次', (tester) async {
    final fill = _Fill();
    final mode = ValueNotifier(true);
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: OverlayQuickCapturePage(
          fillController: fill,
          fillMode: mode,
          onClose: () => closed++,
          submit: ({
            required input,
            required attachments,
            onUploadProgress,
            SubmissionAttempt? attempt,
            bool Function()? canEnqueue,
          }) async => throw StateError('普通投递'),
          dragDrop: const NoopDragDropCapability(),
        ),
      ),
    );
    fill.finish(success: true);
    await tester.pump();
    fill.finish(success: true);
    await tester.pump();
    expect(closed, 1);
    await tester.pumpWidget(const SizedBox());
    fill.dispose();
    mode.dispose();
  });
}
