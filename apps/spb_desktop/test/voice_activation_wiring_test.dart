import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_desktop/providers.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

import 'support/desktop_harness.dart';

class _Auth extends AuthStateNotifier {
  @override
  AuthState build() => AuthState.unauthenticated;
  void authenticate() {
    state = const AuthState(status: AuthStatus.authenticated);
  }

  void leave() {
    state = AuthState.unauthenticated;
  }
}

class _Audio implements PcmAudioSource {
  int starts = 0;
  bool disposed = false;
  StreamController<Uint8List>? _stream;
  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    _stream = StreamController<Uint8List>();
    return _stream!.stream;
  }

  @override
  Future<void> stop() async {
    unawaited(_stream?.close());
    _stream = null;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await stop();
  }
}

class _CancellingSpeech extends SpeechApi {
  _CancellingSpeech() : super(Dio());
  CancelToken? token;
  Duration? budget;
  @override
  Future<SpeechTranscription> transcribe({
    required List<int> audio,
    required String filename,
    required String contentType,
    CancelToken? cancelToken,
    Duration? totalBudget,
  }) async {
    token = cancelToken;
    budget = totalBudget;
    return const SpeechTranscription(text: '可取消转写');
  }
}

class _CancellingDecisionApi extends VoiceDecisionApi {
  _CancellingDecisionApi() : super(Dio());
  CancelToken? token;
  Duration? budget;
  @override
  Future<VoiceDecisionResponse> decide(
    VoiceDecisionRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDecisionApi.defaultBudget,
  }) async {
    token = cancelToken;
    budget = totalBudget;
    throw const VoiceApiException(VoiceErrorCategory.canceled);
  }
}

class _CancellingEditApi extends VoiceDraftEditApi {
  _CancellingEditApi() : super(Dio());
  CancelToken? token;
  Duration? budget;
  @override
  Future<VoiceDraftEditResponse> edit(
    VoiceDraftEditRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = VoiceDraftEditApi.defaultBudget,
  }) async {
    token = cancelToken;
    budget = totalBudget;
    throw const VoiceApiException(VoiceErrorCategory.canceled);
  }
}

class _Speech extends SpeechApi {
  _Speech() : super(Dio());
  VoiceRecording? received;
  @override
  Future<SpeechTranscription> transcribe({
    required List<int> audio,
    required String filename,
    required String contentType,
    CancelToken? cancelToken,
    Duration? totalBudget,
  }) async {
    received = VoiceRecording(
      bytes: Uint8List.fromList(audio),
      filename: filename,
      contentType: contentType,
    );
    return const SpeechTranscription(text: '后端转写');
  }
}

void main() {
  test('桌面装配按登录用户隔离模板，复用 ASR 与悬浮窗，登出销毁采集', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final preferences = PreferencesStore(db);
    final speech = _Speech();
    final caps = FakeDesktopCapabilities();
    final devices = <_Audio>[];
    var user = 'user-a';
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => user),
        preferencesStoreProvider.overrideWithValue(preferences),
        speechApiProvider.overrideWithValue(speech),
        desktopCapabilitiesProvider.overrideWithValue(caps),
        pcmAudioSourceProvider.overrideWithValue(() {
          final device = _Audio();
          devices.add(device);
          return device;
        }),
      ],
    );
    final subscription = container.listen(voiceActivationProvider, (_, _) {});
    try {
      final features = List.generate(30, (_) => [1.0, ...List.filled(12, 0.0)]);
      final templates = jsonEncode(
        List.generate(3, (_) => WakeWordTemplate(features).toJson()),
      );
      await preferences.setString('voice.wake_templates.v1.user-a', templates);
      expect(container.read(voiceActivationProvider), isNull);
      expect(devices, isEmpty);
      await container.read(currentUserIdProvider.future);
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      final first = container.read(voiceActivationProvider)!;
      await first.initialize();
      expect(first.templates, hasLength(3));
      expect(
        first.transcribeCancellable,
        isNotNull,
        reason: '生产装配必须注入可取消转写，停止才能中止在途请求',
      );
      expect(devices.single.starts, 0, reason: '登录与加载模板不应打开麦克风');
      await first.setEnabled(true);
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      expect(
        container.read(voiceActivationProvider),
        same(first),
        reason: '同账号身份刷新不能销毁已开启的监听',
      );
      expect(first.enabled, isTrue);
      expect(devices.single.starts, 1);
      expect(devices.single.disposed, isFalse);
      await first.onWake();
      expect(caps.showWindowCalls.last, WindowRole.quickCapture);
      final text = await first.transcribe(
        VoiceRecording(
          bytes: Uint8List.fromList([1, 2, 3]),
          filename: 'voice.wav',
          contentType: 'audio/wav',
        ),
      );
      expect(text, '后端转写');
      expect(speech.received!.bytes, [1, 2, 3]);
      expect(speech.received!.contentType, 'audio/wav');
      auth.leave();
      expect(container.read(voiceActivationProvider), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(devices.first.disposed, isTrue);
      user = 'user-b';
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      auth.authenticate();
      final second = container.read(voiceActivationProvider)!;
      await second.initialize();
      expect(second.templates, isEmpty);
      expect(second.enabled, isFalse);
      expect(devices, hasLength(2));
    } finally {
      subscription.close();
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      await db.close();
    }
  });

  test('切换账号和登出会停止旧媒体，并拒绝旧预览重新播放', () async {
    var user = 'user-a';
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => user),
        voiceActivationProvider.overrideWithValue(null),
      ],
    );
    final subscription = container.listen(
      mediaPlaybackCoordinatorProvider,
      (_, _) {},
    );
    try {
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      await container.read(currentUserIdProvider.future);
      final first = container.read(mediaPlaybackCoordinatorProvider);
      var pauses = 0;
      await first.acquire(Object(), () async {
        pauses++;
      });
      user = 'user-b';
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      final second = container.read(mediaPlaybackCoordinatorProvider);
      await Future<void>.delayed(Duration.zero);
      expect(second, isNot(same(first)));
      expect(pauses, 1);
      await expectLater(first.acquire(Object(), () async {}), throwsStateError);
      await second.acquire(Object(), () async {
        pauses++;
      });
      auth.leave();
      container.read(mediaPlaybackCoordinatorProvider);
      await Future<void>.delayed(Duration.zero);
      expect(pauses, 2);
      await expectLater(
        second.acquire(Object(), () async {}),
        throwsStateError,
      );
    } finally {
      subscription.close();
      container.dispose();
    }
  });

  test('语音改写与决策/转写共用同一个登录态 Dio', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final dio = container.read(dioProvider);
    final decision = container.read(voiceDecisionApiProvider);
    final edit = container.read(voiceDraftEditApiProvider);
    expect(decision, isA<VoiceDecisionApi>());
    expect(edit, isA<VoiceDraftEditApi>());
    expect(
      identical(dio, container.read(dioProvider)),
      isTrue,
      reason: '换网/切账号时两条语音链路必须一起漂移',
    );
  });

  test('转写/决策/改写注入都桥接取消并显式给出预算', () async {
    final recording = VoiceRecording(
      bytes: Uint8List.fromList([1, 2, 3]),
      filename: 'voice.wav',
      contentType: 'audio/wav',
    );
    final speech = _CancellingSpeech();
    final transcribe = cancellableVoiceTranscribe(speech);
    final signal = CancelSignal();
    final text = await transcribe(recording, signal);
    expect(text, '可取消转写');
    expect(speech.token!.isCancelled, isFalse);
    expect(
      speech.budget,
      SpeechApi.transcriptionBudget,
      reason: '预算必须是明确参数，不能沿用默认 90/120 秒',
    );

    // 停止前先取消：桥接必须把信号变成已取消的网络令牌。
    signal.cancel('用户停止');
    await transcribe(recording, signal);
    expect(speech.token!.isCancelled, isTrue);

    final decideSignal = CancelSignal()..cancel('离页');
    await expectLater(
      cancellableVoiceDecide(_CancellingDecisionApi())(
        const VoiceDecisionRequest(
          sessionId: 's1',
          utteranceId: 'u1',
          baseRevision: 0,
          draftText: '',
          latestText: '改成四点',
          allowedIntents: [VoiceIntent.append],
        ),
        decideSignal,
      ),
      throwsA(isA<VoiceApiException>()),
    );

    final editSignal = CancelSignal()..cancel('停止连续听写');
    final editApi = _CancellingEditApi();
    await expectLater(
      cancellableVoiceDraftEdit(editApi)(
        const VoiceDraftEditRequest(
          sessionId: 's1',
          utteranceId: 'e1',
          baseRevision: 0,
          originalText: '三点开会',
          instruction: '改成四点',
        ),
        editSignal,
      ),
      throwsA(isA<VoiceApiException>()),
    );
    expect(editApi.token!.isCancelled, isTrue);
    expect(editApi.budget, VoiceDraftEditApi.defaultBudget);
  });
}
