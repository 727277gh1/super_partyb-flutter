import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

VoiceDraftEditResponse response(
  VoiceDraftEditRequest request, {
  String? sessionId,
  String? utteranceId,
  int? baseRevision,
}) => VoiceDraftEditResponse(
  sessionId: sessionId ?? request.sessionId,
  utteranceId: utteranceId ?? request.utteranceId,
  baseRevision: baseRevision ?? request.baseRevision,
  resultText: '明天四点开会',
  changes: const [],
  warnings: const [],
  modelVersion: 'test-model',
  policyVersion: 'test-policy',
);

void main() {
  late ContinuousVoiceSession voice;
  late VoiceDraftEditSession session;
  late VoiceDraftEditController editor;
  late VoiceDraftEditRequest request;
  late CancelSignal signal;
  late Completer<VoiceDraftEditResponse> held;

  Future<VoiceDraftEditResult> run({bool Function()? isCurrent}) => editor.run(
    sessionId: 's1',
    instruction: '改成四点',
    edit: (value, cancellation) {
      request = value;
      signal = cancellation;
      return held.future;
    },
    isCurrent: isCurrent ?? () => true,
  );

  setUp(() {
    voice = ContinuousVoiceSession(initialText: '明天三点开会');
    session = VoiceDraftEditSession(
      voice: voice,
      decisions: VoiceDecisionSession(voice: voice),
    );
    editor = VoiceDraftEditController(session);
    held = Completer<VoiceDraftEditResponse>();
  });

  test('返回结果后仍保持 busy，宿主消费并 finish 才释放', () async {
    final pending = run();
    expect(editor.isBusy, isTrue);
    held.complete(response(request));
    final result = await pending;
    expect(result, isA<VoiceDraftEditCompleted>());
    expect(editor.isBusy, isTrue);
    expect(voice.text, '明天三点开会', reason: '传输完成不能代替宿主页面资格校验');
    expect(
      session.apply((result as VoiceDraftEditCompleted).response),
      VoiceEditOutcome.applied,
    );
    expect(voice.text, '明天四点开会');
    expect(editor.finish(result), isTrue);
    expect(editor.isBusy, isFalse);
    expect(editor.finish(result), isFalse);
  });

  for (final failed in [false, true]) {
    test('取消后旧请求迟到${failed ? '失败' : '成功'}，不能完成或释放新请求', () async {
      final oldFuture = run();
      final oldRequest = request;
      final oldSignal = signal;
      final oldHeld = held;
      editor.cancel('手动修改草稿');
      expect(oldSignal.isCancelled, isTrue);
      expect(editor.isBusy, isFalse);
      session.invalidate('手动修改草稿');
      voice.setText('新的手写稿');
      held = Completer<VoiceDraftEditResponse>();
      final currentFuture = run();
      final currentRequest = request;
      expect(currentRequest.originalText, '新的手写稿');
      expect(currentRequest.utteranceId, isNot(oldRequest.utteranceId));

      if (failed) {
        oldHeld.completeError(
          const VoiceApiException(VoiceErrorCategory.timeout),
        );
      } else {
        oldHeld.complete(response(oldRequest));
      }
      final oldResult = await oldFuture;
      expect(oldResult, isA<VoiceDraftEditDiscarded>());
      expect(editor.isCurrent(oldResult), isFalse);
      expect(editor.finish(oldResult), isFalse);
      expect(editor.isBusy, isTrue);
      expect(session.hasPending, isTrue);
      expect(voice.text, '新的手写稿');

      held.complete(response(currentRequest));
      final currentResult = await currentFuture;
      expect(currentResult, isA<VoiceDraftEditCompleted>());
      expect(editor.isCurrent(currentResult), isTrue);
      expect(editor.finish(currentResult), isTrue);
      expect(editor.isBusy, isFalse);
    });
  }

  test('结果返回后取消并重启，旧消费回调也不能释放新请求', () async {
    final pending = run();
    held.complete(response(request));
    final result = await pending;
    editor.cancel('切账号');
    session.invalidate('切账号');
    held = Completer<VoiceDraftEditResponse>();
    final current = run();
    expect(editor.isCurrent(result), isFalse);
    expect(editor.finish(result), isFalse);
    expect(editor.isBusy, isTrue);
    held.complete(response(request));
    editor.finish(await current);
  });

  test('页面资格 getter 在返回时触发取消，也必须丢弃结果', () async {
    final pending = run(
      isCurrent: () {
        editor.cancel('账号 getter 检出切换');
        return true;
      },
    );
    held.complete(response(request));
    final result = await pending;
    expect(result, isA<VoiceDraftEditDiscarded>());
    expect(editor.isCurrent(result), isFalse);
    expect(signal.isCancelled, isTrue);
    expect(editor.isBusy, isFalse);
    expect(voice.text, '明天三点开会');
  });

  for (final field in ['session', 'utterance', 'revision']) {
    test('响应 $field 不匹配按无效输出处理，保留草稿和请求关联', () async {
      final pending = run();
      held.complete(
        response(
          request,
          sessionId: field == 'session' ? 'other-session' : null,
          utteranceId: field == 'utterance' ? 'other-utterance' : null,
          baseRevision: field == 'revision' ? request.baseRevision + 1 : null,
        ),
      );
      final result = await pending as VoiceDraftEditFailed;
      expect(
        result.error,
        isA<VoiceApiException>().having(
          (error) => error.category,
          'category',
          VoiceErrorCategory.invalidOutput,
        ),
      );
      expect(result.request.utteranceId, request.utteranceId);
      expect(voice.text, '明天三点开会');
      session.fail('invalidOutput');
      expect(session.retryInstruction, '改成四点');
      editor.finish(result);
    });
  }

  test('页面资格已撤回时不暴露旧失败', () async {
    final pending = run(isCurrent: () => false);
    held.completeError(const VoiceApiException(VoiceErrorCategory.timeout));
    final result = await pending;
    expect(result, isA<VoiceDraftEditDiscarded>());
    expect(editor.finish(result), isTrue);
    expect(editor.isBusy, isFalse);
    expect(voice.text, '明天三点开会');
  });

  test('重复发起被拒绝，拒绝结果不能释放已有请求', () async {
    final pending = run();
    final rejected = await run();
    expect(rejected, isA<VoiceDraftEditRejected>());
    expect(editor.finish(rejected), isFalse);
    expect(editor.isBusy, isTrue);
    held.complete(response(request));
    editor.finish(await pending);
  });
}
