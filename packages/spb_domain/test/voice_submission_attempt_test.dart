import 'package:dio/dio.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:test/test.dart';

class _EnqueueCall {
  const _EnqueueCall(
    this.input,
    this.attachments,
    this.requestId,
    this.enableGroupTts,
  );

  final String input;
  final List<String> attachments;
  final String? requestId;
  final bool enableGroupTts;
}

/// 只实现本测试关心的两个端点；不碰真实 Dio 适配器。
class _FakeChatApi extends ChatApi {
  _FakeChatApi() : super(Dio());

  final uploads = <String>[];
  final enqueues = <_EnqueueCall>[];
  final uploadErrors = <String, SpbError>{};
  SpbError? enqueueError;
  int uploadSeq = 0;

  @override
  Future<QuickCaptureUpload> uploadQuickCaptureAttachment({
    List<int>? bytes,
    String? path,
    required String filename,
    String? contentType,
  }) async {
    uploads.add(filename);
    final failure = uploadErrors[filename];
    if (failure != null) throw failure;
    return QuickCaptureUpload(
      fileId: 'file_${uploadSeq++}',
      fileName: filename,
    );
  }

  @override
  Future<void> enqueueQuickCapture({
    String input = '',
    List<String> attachments = const [],
    String? clientRequestId,
    bool enableGroupTts = false,
  }) async {
    enqueues.add(
      _EnqueueCall(input, attachments, clientRequestId, enableGroupTts),
    );
    final failure = enqueueError;
    if (failure != null) throw failure;
  }
}

SubmissionAttachment _attachment(String name) =>
    SubmissionAttachment(bytes: const [1, 2, 3], filename: name);

void main() {
  late _FakeChatApi api;
  late QuickCaptureEnqueueUseCase useCase;
  late SubmissionAttemptStore store;

  setUp(() {
    api = _FakeChatApi();
    useCase = QuickCaptureEnqueueUseCase(api);
    store = SubmissionAttemptStore();
  });

  test('认领生成合法 UUID，同身份复用、换版本换键', () {
    final a1 = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 3,
      input: '明天下午三点开会',
      attachments: const [],
    );
    expect(
      a1.requestId,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    final again = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 3,
      input: '明天下午三点开会',
      attachments: const [],
    );
    expect(again.requestId, a1.requestId);
    final edited = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 4,
      input: '明天下午三点开会',
      attachments: const [],
    );
    expect(edited.requestId, isNot(a1.requestId));
  });

  test('未知受理不新建事务，重试不重传且复用原键原载荷', () async {
    final attempt = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 5,
      input: '看这张图',
      enableGroupTts: true,
      attachments: [_attachment('a.png')],
    );
    api.enqueueError = const NetworkError('连接中断');
    final first = await useCase.submit(attempt: attempt);
    expect(first.status, SubmissionAcceptance.acceptanceUnknown);
    expect(first.delivered, isFalse);
    expect(api.uploads, ['a.png'], reason: '首次需要上传');
    expect(api.enqueues.single.requestId, attempt.requestId);

    // 即使草稿版本/正文都变了，未知事务也只能原样重试。
    final retry = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 6,
      input: '换一句',
      attachments: [_attachment('b.png')],
    );
    expect(retry.requestId, attempt.requestId);
    api.enqueueError = null;
    final second = await useCase.submit(attempt: retry);
    expect(second.status, SubmissionAcceptance.accepted);
    expect(api.uploads, ['a.png'], reason: '发出过 enqueue 后不再重传');
    expect(api.enqueues, hasLength(2));
    expect(api.enqueues.last.requestId, attempt.requestId);
    expect(api.enqueues.map((call) => call.enableGroupTts), [true, true]);
    expect(api.enqueues.last.input, '看这张图');
    expect(api.enqueues.last.attachments, ['file_0']);
  });

  for (final automatic in [true, false]) {
    test('读取失败的附件按失败项处理，自动发送=$automatic', () async {
      final attempt = store.claim(
        accountId: 'user-a',
        sessionId: 's1',
        revision: 0,
        input: '正文',
        attachments: [
          SubmissionAttachment(filename: 'missing.png'),
          _attachment('ok.png'),
        ],
        requiresAllAttachments: automatic,
      );
      final result = await useCase.submit(attempt: attempt);
      expect(result.delivered, !automatic);
      expect(result.failedUploads.single.filename, 'missing.png');
      expect(api.uploads, ['ok.png']);
      if (automatic) {
        expect(api.enqueues, isEmpty);
        attempt.attachments.first.attachBytes([1]);
        expect((await useCase.submit(attempt: attempt)).delivered, isTrue);
        expect(api.uploads, ['ok.png', 'missing.png']);
        expect(api.enqueues.single.attachments, ['file_1', 'file_0']);
      } else {
        expect(api.enqueues.single.attachments, ['file_0']);
      }
    });
  }

  test('确定未入队可补传失败附件，成功上传不重传', () async {
    final attempt = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 2,
      input: '两个文件',
      attachments: [_attachment('ok.png'), _attachment('bad.png')],
      requiresAllAttachments: true,
    );
    api.uploadErrors['bad.png'] = const ValidationError('文件过大');
    final first = await useCase.submit(attempt: attempt);
    expect(first.status, SubmissionAcceptance.notSubmitted);
    expect(api.enqueues, isEmpty, reason: '自动提交缺附件时不得少附件发出');
    expect(attempt.attachments[0].fileId, 'file_0');

    // 重试认领同一事务：只补传失败项。
    final retry = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 2,
      input: '两个文件',
      attachments: [_attachment('ok.png'), _attachment('bad.png')],
      requiresAllAttachments: true,
    );
    expect(retry.requestId, attempt.requestId);
    api.uploadErrors.clear();
    final second = await useCase.submit(attempt: retry);
    expect(second.status, SubmissionAcceptance.accepted);
    expect(api.uploads, ['ok.png', 'bad.png', 'bad.png']);
    expect(api.enqueues.single.requestId, attempt.requestId);
    expect(api.enqueues.single.attachments, ['file_0', 'file_1']);
  });

  test('异步上传后上下文失效：尚未 enqueue 且可重试', () async {
    var allowed = false;
    final attempt = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 7,
      input: '带一个附件',
      attachments: [_attachment('a.png')],
    );
    api.enqueueError = null;
    final result = await useCase.submit(
      attempt: attempt,
      canEnqueue: () => allowed,
    );
    expect(result.status, SubmissionAcceptance.notSubmitted);
    expect(api.enqueues, isEmpty, reason: '守卫失败时不得发出 enqueue');
    expect(result.error, isA<ValidationError>());

    // 页面稍后重试：同一事务、同一键。
    allowed = true;
    final retry = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 7,
      input: '带一个附件',
      attachments: [_attachment('a.png')],
    );
    expect(retry.requestId, attempt.requestId);
    final second = await useCase.submit(attempt: retry);
    expect(second.status, SubmissionAcceptance.accepted);
    expect(api.enqueues.single.requestId, attempt.requestId);
  });

  test('受理成功只清理对应版本', () async {
    final attempt = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 1,
      input: 'x',
      attachments: const [],
    );
    final result = await useCase.submit(attempt: attempt);
    expect(result.status, SubmissionAcceptance.accepted);
    expect(
      store.clearAccepted(
        accountId: 'user-a',
        requestId: attempt.requestId,
        revision: 2,
      ),
      isFalse,
      reason: '旧结果不能清理新版本事务',
    );
    expect(
      store.clearAccepted(
        accountId: 'user-a',
        requestId: attempt.requestId,
        revision: 1,
      ),
      isTrue,
    );
    expect(store.attemptFor('user-a'), isNull);
  });

  test('账号隔离：切到 B 不发送 A 的事务', () async {
    final a = store.claim(
      accountId: 'user-a',
      sessionId: 's1',
      revision: 0,
      input: 'A 的消息',
      attachments: const [],
    );
    final b = store.claim(
      accountId: 'user-b',
      sessionId: 's2',
      revision: 0,
      input: 'B 的消息',
      attachments: const [],
    );
    expect(b.requestId, isNot(a.requestId));
    expect(store.isCurrent(a), isTrue);
    expect(store.isCurrent(b), isTrue);
    await useCase.submit(attempt: b);
    expect(api.enqueues.single.input, 'B 的消息');
  });
}
