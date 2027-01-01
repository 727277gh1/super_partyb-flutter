import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_features/src/quick_capture/capture_submission.dart';

void main() {
  late CaptureSubmission submission;
  late SubmissionAttemptStore store;
  late List<CaptureSubmissionResult> results;
  late Completer<void> prepared;
  late Completer<void> submitted;
  late List<void Function(int, int)> progress;
  late List<bool Function()> guards;
  late int revision;
  late int activity;
  late int attachmentRevision;
  late List<DroppedFile> files;

  setUp(() {
    submission = CaptureSubmission();
    store = SubmissionAttemptStore();
    results = [];
    prepared = Completer<void>();
    submitted = Completer<void>();
    progress = [];
    guards = [];
    revision = 0;
    activity = 0;
    attachmentRevision = 0;
    files = [];
  });

  Future<void> send({
    bool withStore = true,
    SubmissionAcceptance status = SubmissionAcceptance.accepted,
  }) => submission.run(
    text: ' 消息 ',
    files: files,
    automatic: false,
    enableGroupTts: false,
    store: withStore ? store : null,
    scope: () => (
      account: 'a',
      session: 's',
      revision: revision,
      attachmentRevision: attachmentRevision,
      activity: activity,
      active: true,
    ),
    prepare: (_) => prepared.future,
    submit:
        ({
          required input,
          required attachments,
          onUploadProgress,
          attempt,
          canEnqueue,
        }) async {
          progress.add(onUploadProgress!);
          guards.add(canEnqueue!);
          await submitted.future;
          attempt?.acceptance = status;
          return QuickCaptureEnqueueResult(
            delivered: status == SubmissionAcceptance.accepted,
            acceptance: status,
          );
        },
    onComplete: results.add,
  );

  test('停采集前认领且阻止重入，后台再返回也不能继续旧请求', () async {
    final pending = send();
    expect(store.attemptFor('a')?.input, '消息');
    expect(submission.busy, isTrue);
    await send();
    activity++;
    prepared.complete();
    await pending;
    expect(guards, isEmpty);
    expect(results.single.result.delivered, isFalse);
    expect(submission.busy, isFalse);
    submission.dispose();
  });

  test('销毁后关闭入队资格并忽略迟到的进度和结果', () async {
    prepared.complete();
    final pending = send();
    await pumpEventQueue();
    expect(guards.single(), isTrue);
    submission.dispose();
    expect(guards.single(), isFalse);
    progress.single(1, 2);
    submitted.complete();
    await pending;
    expect(results, isEmpty);
    expect(submission.progress, isNull);
  });

  test('前一次上传的进度不能覆盖新请求', () async {
    prepared.complete();
    submitted.complete();
    await send();
    expect(results.single.canClear, isTrue);
    submitted = Completer<void>();
    final pending = send();
    await pumpEventQueue();
    progress.last(1, 3);
    progress.first(2, 2);
    expect(submission.progress, (1, 3));
    submitted.complete();
    await pending;
    expect(submission.progress, isNull);
    submission.dispose();
  });

  for (final unknown in [false, true]) {
    test('同名替换附件后重试，原请求受理未知=$unknown', () async {
      prepared.complete();
      submitted.complete();
      files = [
        DroppedFile.fromBytes(name: 'a.txt', bytes: [1]),
      ];
      await send(
        status: unknown
            ? SubmissionAcceptance.acceptanceUnknown
            : SubmissionAcceptance.notSubmitted,
      );
      final first = store.attemptFor('a')!;
      expect(first.attachments.single.bytes, [1]);
      attachmentRevision++;
      files = [
        DroppedFile.fromBytes(name: 'a.txt', bytes: [2]),
      ];
      await send();
      expect(results.last.requestId == first.requestId, unknown);
      expect(results.last.canClear, !unknown);
      expect(results.last.fileCount, unknown ? 0 : 1);
      expect(first.attachments.single.bytes, [1]);
      submission.dispose();
    });
  }

  test('未注入事务表时入队后的迟到成功也不能清空新草稿', () async {
    prepared.complete();
    final pending = send(withStore: false);
    await pumpEventQueue();
    revision++;
    submitted.complete();
    await pending;
    expect(results.single.result.delivered, isTrue);
    expect(results.single.canClear, isFalse);
    expect(results.single.canContinue, isFalse);
    submission.dispose();
  });
}
