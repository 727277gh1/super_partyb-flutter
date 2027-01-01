import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_mobile/router.dart';

import 'support/mobile_harness.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_mobile/providers.dart';
import 'package:spb_platform/spb_platform.dart';

class _FakeSubmit {
  final calls = <({String account, String requestId})>[];
  QuickCaptureEnqueueResult result = const QuickCaptureEnqueueResult(
    delivered: false,
    error: NetworkError('连接中断'),
    acceptance: SubmissionAcceptance.acceptanceUnknown,
  );

  Future<QuickCaptureEnqueueResult> call({
    required String input,
    required List<QuickCaptureAttachment> attachments,
    void Function(int done, int total)? onUploadProgress,
    SubmissionAttempt? attempt,
    bool Function()? canEnqueue,
  }) async {
    calls.add((
      account: attempt?.accountId ?? '',
      requestId: attempt?.requestId ?? '',
    ));
    if (result.delivered) attempt?.markAccepted();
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

class _Audio implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  @override
  Future<Stream<Uint8List>> start() async {
    stream = StreamController<Uint8List>();
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    unawaited(stream?.close());
    stream = null;
  }

  @override
  Future<void> dispose() => stop();
}

class _Decisions extends VoiceDecisionApi {
  _Decisions() : super(Dio());
  final requests = <VoiceDecisionRequest>[];
  Completer<VoiceDecisionResponse>? hold;
  CancelToken? token;

  VoiceDecisionResponse response(VoiceDecisionRequest request) =>
      VoiceDecisionResponse(
        sessionId: request.sessionId,
        utteranceId: request.utteranceId,
        baseRevision: request.baseRevision,
        decisionId: 'send',
        candidates: [
          for (final intent in VoiceIntent.values)
            VoiceIntentCandidate(
              intent: intent,
              score: intent == VoiceIntent.send ? 0.8 : 0.2 / 6,
            ),
        ],
        margin: 0.8 - 0.2 / 6,
        concentration: 0.8,
        negatedOrConditional: VoiceEvidence.no,
        compoundOrAmbiguous: VoiceEvidence.no,
        requiresClarification: false,
        modelVersion: 'test',
        policyVersion: 'test',
      );

  @override
  Future<VoiceDecisionResponse> decide(
    VoiceDecisionRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDecisionApi.defaultBudget,
  }) async {
    requests.add(request);
    token = cancelToken;
    return hold?.future ?? Future.value(response(request));
  }
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var frame = 0; frame < 5; frame++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  for (final background in [
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    testWidgets('生产路由与语音装配在 $background 收回迟到确认，回前台须新确认', (tester) async {
      final audio = _Audio();
      final decisions = _Decisions();
      var enqueued = 0;
      final harness = await pumpApp(
        tester,
        initialLocation: SpbRoutes.overlay,
        pcmAudioSource: () => audio,
        voiceDecisionApi: decisions,
        beforePump: (adapter) =>
            adapter.onPost('/me/quick-capture/enqueue', (server) {
              server.reply(202, {'accepted': true});
            }, data: Matchers.any),
      );
      harness.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.path == '/me/quick-capture/enqueue') enqueued++;
            handler.next(options);
          },
        ),
      );
      final voice = harness.container.read(voiceActivationProvider)!;
      await harness.container
          .read(voiceSendPreferencesProvider.notifier)
          .setMode(VoiceSendMode.strictConfirmation);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('overlay-input')),
        '周四开会',
      );
      await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
      await _pumpFrames(tester);
      final old = decisions.hold = Completer<VoiceDecisionResponse>();
      voice
        ..phase = VoiceActivationPhase.transcribing
        ..notifyListeners();
      await _pumpFrames(tester);
      voice
        ..phase = VoiceActivationPhase.review
        ..transcript = '确认发送'
        ..transcriptRevision = voice.transcriptRevision + 1
        ..notifyListeners();
      await _pumpFrames(tester);
      expect(decisions.requests, hasLength(1));
      final request = decisions.requests.single;
      final cancel = decisions.token!;
      final page = tester.widget<OverlayQuickCapturePage>(
        find.byType(OverlayQuickCapturePage),
      );
      expect(page.submissionActive!(), isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _pumpFrames(tester);
      expect(
        page.submissionActive!(),
        isTrue,
        reason: '权限弹窗的 inactive 保留原前台资格',
      );
      expect(cancel.isCancelled, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      if (background == AppLifecycleState.paused) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      }
      await _pumpFrames(tester);
      expect(page.submissionActive!(), isFalse);
      expect(cancel.isCancelled, isTrue);
      expect(voice.continuousMode, isFalse);
      if (background == AppLifecycleState.paused) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _pumpFrames(tester);
      expect(page.submissionActive!(), isFalse, reason: '后台途经 inactive 尚未恢复');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpFrames(tester);
      expect(page.submissionActive!(), isTrue);
      old.complete(decisions.response(request));
      await _pumpFrames(tester);
      expect(enqueued, 0);
      expect(voice.continuousMode, isFalse, reason: '回前台不自动恢复连续输入');
      expect(
        harness.container
            .read(submissionAttemptStoreProvider)
            .attemptFor('usr_TEST'),
        isNull,
      );
      decisions.hold = null;
      await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
      await _pumpFrames(tester);
      voice
        ..phase = VoiceActivationPhase.transcribing
        ..notifyListeners();
      await _pumpFrames(tester);
      voice
        ..phase = VoiceActivationPhase.review
        ..transcript = '确认发送'
        ..transcriptRevision = voice.transcriptRevision + 1
        ..notifyListeners();
      await tester.pumpAndSettle();
      expect(enqueued, 1, reason: '只有新一轮明确确认可提交');
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpFrames(tester);
    });
  }

  testWidgets('页面重建/关闭重开/切账号后未决事务仍复用原键且不跨账号', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final store = container.read(submissionAttemptStoreProvider);
    final submit = _FakeSubmit();
    var account = 'user-a';

    Widget page() => MaterialApp(
      home: OverlayQuickCapturePage(
        submit: submit.call,
        dragDrop: _NoDrop(),
        initialText: '明天下午三点开会',
        submissionStore: store,
        submissionAccountId: () => account,
        submissionActive: () => true,
      ),
    );

    Future<void> submitOnce() async {
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(page());
    await submitOnce();
    final first = submit.calls.single.requestId;
    expect(first, isNotEmpty);

    // 关闭重开（销毁 State）：同一账号同一草稿仍复用原请求键。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await submitOnce();
    expect(submit.calls.last.requestId, first);
    expect(submit.calls.last.account, 'user-a');

    // 切到 B：B 用自己的事务，不携带 A 的键。
    account = 'user-b';
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await submitOnce();
    expect(submit.calls.last.account, 'user-b');
    expect(submit.calls.last.requestId, isNot(first));

    // 回到 A：原未知事务还在，恢复原键。
    account = 'user-a';
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await submitOnce();
    expect(submit.calls.last.account, 'user-a');
    expect(submit.calls.last.requestId, first);
  });
}
