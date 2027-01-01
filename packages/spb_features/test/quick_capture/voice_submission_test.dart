import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

class _FakeSubmit {
  final calls = <String>[];
  final attempts = <SubmissionAttempt?>[];
  final guards = <bool Function()?>[];
  Completer<void>? gate;
  QuickCaptureEnqueueResult result = const QuickCaptureEnqueueResult(
    delivered: true,
  );
  int enqueues = 0;
  final files = <List<QuickCaptureAttachment>>[];
  SpbError? error;

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add(input);
    files.add(attachments);
    attempts.add(attempt);
    guards.add(canEnqueue);
    if (gate != null) await gate!.future;
    if (canEnqueue != null && !canEnqueue()) {
      return QuickCaptureEnqueueResult(
        delivered: false,
        error: const ValidationError('上下文已变化'),
        acceptance: SubmissionAcceptance.notSubmitted,
        attempt: attempt,
      );
    }
    enqueues++;
    if (error != null) throw error!;
    if (result.delivered) attempt?.markAccepted();
    if (result.status == SubmissionAcceptance.acceptanceUnknown) {
      attempt?.markUnknown();
    }
    return result;
  }
}

class _NoDrop implements DragDropCapability {
  @override
  bool get isSupported => false;

  @override
  Widget buildDropZone({
    required Widget child,
    required void Function(List<DroppedFile> files) onFiles,
    void Function(bool hovering)? onHoverChanged,
  }) => child;
}

SubmissionAttachment _attachment(String name) =>
    SubmissionAttachment(bytes: const [1, 2, 3], filename: name);

/// 真实用例 + 假 ChatApi：只用于“自动提交不得少附件发送”这一条。
class _FakeChatApi extends ChatApi {
  _FakeChatApi() : super(Dio());
  final uploads = <String>[];
  final enqueues = <List<String>>[];
  SpbError? uploadError;

  @override
  Future<QuickCaptureUpload> uploadQuickCaptureAttachment({
    List<int>? bytes,
    String? path,
    required String filename,
    String? contentType,
  }) async {
    uploads.add(filename);
    final failure = filename.contains('bad') ? uploadError : null;
    if (failure != null) throw failure;
    return QuickCaptureUpload(fileId: 'file_$filename', fileName: filename);
  }

  @override
  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) async {
    enqueues.add(attachments);
  }
}

void main() {
  late SubmissionAttemptStore store;

  setUp(() => store = SubmissionAttemptStore());

  Widget build(
    _FakeSubmit submit, {
    String initialText = '明天下午三点开会',
    String Function()? account,
    bool handsFree = false,
    List<DroppedFile> initialFiles = const [],
  }) {
    final home = handsFree
        ? AssistantPage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            initialText: initialText,
            initialFiles: initialFiles,
            submissionStore: store,
            submissionAccountId: account ?? () => 'user-a',
            submissionActive: () => true,
          )
        : OverlayQuickCapturePage(
            submit: submit.call,
            dragDrop: _NoDrop(),
            initialText: initialText,
            initialFiles: initialFiles,
            submissionStore: store,
            submissionAccountId: account ?? () => 'user-a',
            submissionActive: () => true,
          );
    return MaterialApp(home: home);
  }

  testWidgets('Enter/双击只认领一次，成功清空对应版本', (tester) async {
    final submit = _FakeSubmit()..gate = Completer<void>();
    await tester.pumpWidget(build(submit));
    final attemptBefore = store.claim(
      accountId: 'user-a',
      sessionId: 'pre',
      revision: 0,
      input: '明天下午三点开会',
      attachments: const [],
    );
    final id = attemptBefore.requestId;

    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pump();
    expect(submit.calls, hasLength(1), reason: '双击不能发起第二个事务');
    expect(submit.attempts.single!.requestId, id);

    submit.gate!.complete();
    await tester.pumpAndSettle();
    expect(submit.enqueues, 1);
    expect(store.attemptFor('user-a'), isNull, reason: '成功只清理对应版本');
  });

  testWidgets('账号变化阻止尚未发出的 enqueue', (tester) async {
    final submit = _FakeSubmit()..gate = Completer<void>();
    var account = 'user-a';
    await tester.pumpWidget(build(submit, account: () => account));
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pump();
    expect(submit.calls, hasLength(1));

    account = 'user-b';
    submit.gate!.complete();
    await tester.pumpAndSettle();
    expect(submit.enqueues, 0, reason: '切账号后不得发出旧账号的 enqueue');
    expect(find.text('明天下午三点开会'), findsOneWidget, reason: '草稿必须保留');
  });

  testWidgets('版本失效的旧成功结果不清空新草稿', (tester) async {
    final submit = _FakeSubmit()..gate = Completer<void>();
    await tester.pumpWidget(build(submit));
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pump();

    // 提交中输入框是禁用的；语音追加/程序化改写仍会改控制器，这里模拟它。
    final controller = tester
        .widget<TextField>(find.byKey(const ValueKey('overlay-input')))
        .controller!;
    controller.text = '明天下午四点开会';
    await tester.pump();
    submit.gate!.complete();
    await tester.pumpAndSettle();

    expect(find.text('明天下午四点开会'), findsOneWidget, reason: '旧版本成功的清理不能吞掉新草稿');
  });

  testWidgets('未知受理重试复用同一请求键', (tester) async {
    final submit = _FakeSubmit()
      ..result = const QuickCaptureEnqueueResult(
        delivered: false,
        error: NetworkError('连接中断'),
        acceptance: SubmissionAcceptance.acceptanceUnknown,
      );
    await tester.pumpWidget(build(submit));
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    final first = submit.attempts.single!;
    expect(find.textContaining('受理结果未知'), findsOneWidget);
    expect(find.text('明天下午三点开会'), findsOneWidget);

    submit.result = const QuickCaptureEnqueueResult(delivered: true);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    expect(submit.attempts.last!.requestId, first.requestId);
  });

  for (final throwsError in [false, true]) {
    testWidgets('免手提交失败（异常=$throwsError）保留草稿及附件，等待显式重试', (tester) async {
      final submit = _FakeSubmit()
        ..result = const QuickCaptureEnqueueResult(
          delivered: false,
          error: NetworkError('暂时断网'),
          acceptance: SubmissionAcceptance.notSubmitted,
        );
      if (throwsError) submit.error = const NetworkError('暂时断网');
      await tester.pumpWidget(
        build(
          submit,
          handsFree: true,
          initialFiles: [
            DroppedFile.fromBytes(name: 'note.txt', bytes: const [1, 2, 3]),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();
      expect(find.text('明天下午三点开会'), findsOneWidget);
      expect(submit.calls, hasLength(1));
      expect(submit.files.single.single.filename, 'note.txt');
      await tester.pump(const Duration(seconds: 1));
      expect(submit.calls, hasLength(1), reason: '失败不能自动重发');
      submit.error = null;
      submit.result = const QuickCaptureEnqueueResult(delivered: true);
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();
      expect(submit.attempts.last!.requestId, submit.attempts.first!.requestId);
      expect(submit.files.last.single.filename, 'note.txt');
      expect(submit.files.last.single.bytes, [1, 2, 3]);
    });
  }

  testWidgets('免手未知受理后修改草稿仍只重试原事务原载荷，不清新稿', (tester) async {
    final submit = _FakeSubmit()
      ..result = const QuickCaptureEnqueueResult(
        delivered: false,
        error: NetworkError('连接中断'),
        acceptance: SubmissionAcceptance.acceptanceUnknown,
      );
    await tester.pumpWidget(
      build(
        submit,
        handsFree: true,
        initialFiles: [
          DroppedFile.fromBytes(name: 'original.txt', bytes: const [1, 2, 3]),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    final first = submit.attempts.single!;
    expect(first.isUnknown, isTrue);
    expect(first.attachments.single.bytes, [1, 2, 3]);
    await tester.enterText(find.byKey(const ValueKey('overlay-input')), '新的草稿');
    await tester.pumpAndSettle();
    expect(submit.calls, hasLength(1));
    submit.result = const QuickCaptureEnqueueResult(delivered: true);
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    expect(submit.attempts.last, same(first));
    expect(submit.calls.last, '明天下午三点开会');
    expect(submit.files.last, isEmpty, reason: '冻结事务不重新读文件/上传');
    expect(submit.guards.last!(), isTrue, reason: '显式原事务重试绑定点击时的现稿版本');
    expect(find.text('新的草稿'), findsOneWidget, reason: '原事务成功不清理后来改的稿');
  });

  testWidgets('自动提交在附件失败时保持未发送（不少附件发出）', (tester) async {
    // 页面自动提交路径把 requireAllAttachments 写进事务；这里直接用真实用例
    // 验证同一事务：缺附件时必须停在 notSubmitted，enqueue 调用为零。
    final chat = _FakeChatApi();
    final useCase = QuickCaptureEnqueueUseCase(chat);
    final attempt = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 1,
      input: '两个文件',
      attachments: [_attachment('ok.png'), _attachment('bad.png')],
      requiresAllAttachments: true,
    );
    chat.uploadError = const ValidationError('文件过大');
    final first = await useCase.submit(attempt: attempt);
    expect(first.status, SubmissionAcceptance.notSubmitted);
    expect(chat.enqueues, isEmpty);
    expect(first.failedUploads, hasLength(1));
  });
}
