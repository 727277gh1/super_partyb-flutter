import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_mobile/providers.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

class _Auth extends AuthStateNotifier {
  @override
  AuthState build() => AuthState.unauthenticated;
  void authenticate() {
    state = AuthState.authenticated;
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
  TestWidgetsFlutterBinding.ensureInitialized();

  test('移动端装配隔离账号模板，调用 ASR，登出销毁采集', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final preferences = PreferencesStore(db);
    final speech = _Speech();
    final devices = <_Audio>[];
    var user = 'user-a';
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => user),
        preferencesStoreProvider.overrideWithValue(preferences),
        speechApiProvider.overrideWithValue(speech),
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
      await preferences.setString(
        'voice.wake_templates.v1.user-a',
        jsonEncode(
          List.generate(3, (_) => WakeWordTemplate(features).toJson()),
        ),
      );
      expect(container.read(voiceActivationProvider), isNull);
      expect(devices, isEmpty);
      await container.read(currentUserIdProvider.future);
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      final first = container.read(voiceActivationProvider)!;
      await first.initialize();
      expect(first.foregroundOnly, isTrue);
      expect(
        first.transcribeCancellable,
        isNotNull,
        reason: '移动端生产装配必须注入可取消转写（切后台/离页要能中止请求）',
      );
      expect(first.templates, hasLength(3));
      expect(devices.single.starts, 0);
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
      expect(container.read(voiceWakeRequestProvider), 1);
      final result = await first.transcribe(
        VoiceRecording(
          bytes: Uint8List.fromList([1, 2, 3]),
          filename: 'voice.wav',
          contentType: 'audio/wav',
        ),
      );
      expect(result, '后端转写');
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

  test('回前台自动恢复监听偏好按账号存放，默认关闭', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final preferences = PreferencesStore(db);
    var user = 'user-a';
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => user),
        preferencesStoreProvider.overrideWithValue(preferences),
        speechApiProvider.overrideWithValue(_Speech()),
        pcmAudioSourceProvider.overrideWithValue(_Audio.new),
      ],
    );
    final subscription = container.listen(voiceActivationProvider, (_, _) {});
    try {
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      await container.read(currentUserIdProvider.future);
      final first = container.read(voiceActivationProvider)!;
      await first.initialize();
      expect(first.resumeOnForeground, isFalse, reason: '默认不能在回前台时自动开麦');
      expect(first.muteDuringPlayback, isFalse);
      await first.setMuteDuringPlayback(true);
      expect(
        await preferences.getBool(
          'voice.mute_during_playback.v1.user-a',
          defaultValue: false,
        ),
        isTrue,
      );
      await first.setResumeOnForeground(true);
      expect(first.resumeOnForeground, isTrue);
      expect(
        await preferences.getBool(
          'voice.resume_on_foreground.v1.user-a',
          defaultValue: false,
        ),
        isTrue,
      );
      // 同账号刷新后控制器保留，偏好也还在。
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      expect(container.read(voiceActivationProvider), same(first));
      expect(first.resumeOnForeground, isTrue);
      // 换账号：新控制器读自己的键，不能沿用上一个账号的选择。
      user = 'user-b';
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      final second = container.read(voiceActivationProvider)!;
      await second.initialize();
      expect(second.muteDuringPlayback, isFalse);
      expect(second.resumeOnForeground, isFalse);
      expect(
        await preferences.getBool(
          'voice.resume_on_foreground.v1.user-b',
          defaultValue: false,
        ),
        isFalse,
      );
    } finally {
      subscription.close();
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      await db.close();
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

  test('临时分享 engine 不创建唤醒设备', () {
    var sources = 0;
    final container = ProviderContainer(
      overrides: [
        externalQuickCaptureProvider.overrideWithValue(
          const ExternalQuickCapture(text: '分享文字', files: []),
        ),
        pcmAudioSourceProvider.overrideWithValue(() {
          sources++;
          return _Audio();
        }),
      ],
    );
    expect(container.read(voiceActivationProvider), isNull);
    expect(sources, 0);
    container.dispose();
  });

  test('移动端转写/决策注入桥接取消，并显式给出预算', () async {
    final recording = VoiceRecording(
      bytes: Uint8List.fromList([1, 2, 3]),
      filename: 'voice.wav',
      contentType: 'audio/wav',
    );
    final speech = _CancellingSpeech();
    final transcribe = cancellableVoiceTranscribe(speech);
    final signal = CancelSignal();
    expect(await transcribe(recording, signal), '可取消转写');
    expect(speech.token!.isCancelled, isFalse);
    expect(speech.budget, SpeechApi.transcriptionBudget);

    signal.cancel('切后台');
    await transcribe(recording, signal);
    expect(speech.token!.isCancelled, isTrue, reason: '取消要传到网络请求');

    final decisionApi = _CancellingDecisionApi();
    await expectLater(
      cancellableVoiceDecide(decisionApi)(
        const VoiceDecisionRequest(
          sessionId: 's1',
          utteranceId: 'u1',
          baseRevision: 0,
          draftText: '',
          latestText: '发送',
          allowedIntents: [VoiceIntent.send],
        ),
        CancelSignal()..cancel('离页'),
      ),
      throwsA(isA<VoiceApiException>()),
    );
    expect(decisionApi.token!.isCancelled, isTrue);
    expect(decisionApi.budget, VoiceDecisionApi.defaultBudget);
  });
}
