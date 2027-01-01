import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_desktop/providers.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

import 'support/desktop_harness.dart';
import 'support/hands_free_journey.dart';

class _Auth extends AuthStateNotifier {
  @override
  AuthState build() => AuthState.unauthenticated;
  void authenticate() =>
      state = const AuthState(status: AuthStatus.authenticated);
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

class _Speech extends SpeechApi {
  _Speech() : super(Dio());

  @override
  Future<SpeechTranscription> transcribe({
    required List<int> audio,
    required String filename,
    required String contentType,
    CancelToken? cancelToken,
    Duration? totalBudget,
  }) async => const SpeechTranscription(text: '假转写');
}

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

  @override
  Future<void> generate(String instruction) async {
    instructions.add(instruction);
    busy = true;
    notifyListeners();
  }

  @override
  void cancel() {}
  @override
  void reset() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Submit {
  final inputs = <String>[];
  final attempts = <SubmissionAttempt?>[];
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
    inputs.add(input);
    attempts.add(attempt);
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

void main() {
  registerHandsFreeJourneys();
  test('桌面区分前台限制与麦克风租约：手动录音抢占结束连续会话', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final preferences = PreferencesStore(db);
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => 'user-a'),
        preferencesStoreProvider.overrideWithValue(preferences),
        speechApiProvider.overrideWithValue(_Speech()),
        desktopCapabilitiesProvider.overrideWithValue(
          FakeDesktopCapabilities(),
        ),
        pcmAudioSourceProvider.overrideWithValue(_Audio.new),
      ],
    );
    final subscription = container.listen(voiceActivationProvider, (_, _) {});
    try {
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      await container.read(currentUserIdProvider.future);
      final voice = container.read(voiceActivationProvider)!;
      await voice.initialize();
      expect(voice.foregroundOnly, isFalse, reason: '桌面不按移动端前台限制');
      await voice.startContinuousListening();
      expect(voice.continuousMode, isTrue);

      await voice.pauseForManualRecording();
      expect(voice.continuousMode, isFalse);
      expect(voice.phase, VoiceActivationPhase.paused);
      expect(voice.leaseLossReason, contains('麦克风'));
      expect(voice.leaseLossRevision, greaterThan(0));

      // 模式偏好默认关闭；租约丢失不产生发送授权。
      expect(container.read(voiceSendSettingsProvider).enabled, isFalse);
      expect(
        container.read(submissionAttemptStoreProvider).attemptFor('user-a'),
        isNull,
      );
    } finally {
      subscription.close();
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      await db.close();
    }
  });

  testWidgets('悬浮页关闭/重建复用原请求键', (tester) async {
    final store = SubmissionAttemptStore();
    final submit = _Submit();
    Widget page() => MaterialApp(
      home: OverlayQuickCapturePage(
        submit: submit.call,
        dragDrop: _NoDrop(),
        initialText: '明天下午三点开会',
        submissionStore: store,
        submissionAccountId: () => 'user-a',
        submissionActive: () => true,
      ),
    );

    await tester.pumpWidget(page());
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    final first = submit.attempts.single!.requestId;

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await tester.tap(find.byKey(const ValueKey('overlay-submit')));
    await tester.pumpAndSettle();
    expect(submit.attempts.last!.requestId, first);
  });

  testWidgets('生成并填入模式不被语音确认转成发送', (tester) async {
    final source = _Audio();
    final voice = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    addTearDown(voice.dispose);
    final fill = _Fill();
    final mode = ValueNotifier(true);
    final submit = _Submit()
      ..result = const QuickCaptureEnqueueResult(delivered: true);
    final store = SubmissionAttemptStore();

    await tester.pumpWidget(
      MaterialApp(
        home: OverlayQuickCapturePage(
          submit: submit.call,
          dragDrop: _NoDrop(),
          voiceActivation: voice,
          fillController: fill,
          fillMode: mode,
          submissionStore: store,
          submissionAccountId: () => 'user-a',
          submissionActive: () => true,
          voiceSendSettings: const VoiceSendSettings(enabled: true),
          initialText: '需求草稿',
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('overlay-continuous-voice')));
    await tester.pump();
    await tester.pump();
    voice
      ..phase = VoiceActivationPhase.transcribing
      ..notifyListeners();
    await tester.pump();
    await tester.pump();
    voice
      ..phase = VoiceActivationPhase.review
      ..transcript = '发送'
      ..transcriptRevision = voice.transcriptRevision + 1
      ..notifyListeners();
    await tester.pumpAndSettle();

    expect(fill.instructions, isEmpty, reason: '语音确认不得触发生成');
    expect(submit.inputs, isEmpty, reason: '生成模式不是 enqueue');
    expect(find.textContaining('需求草稿\n发送'), findsOneWidget);
    unawaited(voice.stop());
  });
}
