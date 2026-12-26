import 'dart:async';
import 'dart:typed_data';

import 'support/hands_free_journey.dart';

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
  void authenticate() => state = AuthState.authenticated;
}

class _Audio implements PcmAudioSource {
  int starts = 0;
  StreamController<Uint8List>? stream;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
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

void main() {
  registerHandsFreeJourneys();
  TestWidgetsFlutterBinding.ensureInitialized();

  test('后台/锁屏失效采集，回前台不恢复监听也不产生发送授权', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final preferences = PreferencesStore(db);
    final audio = _Audio();
    var user = 'user-a';
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(_Auth.new),
        currentUserIdProvider.overrideWith((ref) async => user),
        preferencesStoreProvider.overrideWithValue(preferences),
        speechApiProvider.overrideWithValue(_Speech()),
        pcmAudioSourceProvider.overrideWithValue(() => audio),
      ],
    );
    final subscription = container.listen(voiceActivationProvider, (_, _) {});
    try {
      final auth = container.read(authStateProvider.notifier) as _Auth;
      auth.authenticate();
      await container.read(currentUserIdProvider.future);
      final voice = container.read(voiceActivationProvider)!;
      await voice.initialize();
      await voice.startContinuousListening();
      expect(voice.continuousMode, isTrue);
      final starts = audio.starts;

      // 后台/锁屏：控制器停止采集，连续会话结束。
      await voice.setForeground(false);
      expect(voice.phase, VoiceActivationPhase.off);
      expect(voice.continuousMode, isFalse);

      // 回前台：默认不自动开麦，也不产生任何发送事务。
      await voice.setForeground(true);
      expect(audio.starts, starts, reason: '回前台不能自动恢复监听');
      expect(
        container.read(voiceSendSettingsProvider).enabled,
        isFalse,
        reason: '默认设置仍是关闭',
      );
      expect(
        container.read(submissionAttemptStoreProvider).attemptFor('user-a'),
        isNull,
        reason: '回前台不能凭空恢复发送授权',
      );

      // 保存严格模式只改偏好，仍需每次新确认；切账号按账号隔离。
      await container
          .read(voiceSendPreferencesProvider.notifier)
          .setMode(VoiceSendMode.strictConfirmation);
      expect(container.read(voiceSendSettingsProvider).enabled, isTrue);
      user = 'user-b';
      container.invalidate(currentUserIdProvider);
      await container.read(currentUserIdProvider.future);
      await container.read(voiceSendPreferencesProvider.future);
      expect(
        container.read(voiceSendSettingsProvider).enabled,
        isFalse,
        reason: 'B 不能继承 A 的发送模式',
      );
      final next = container.read(voiceActivationProvider)!;
      await next.initialize();
      expect(next.resumeOnForeground, isFalse);
    } finally {
      subscription.close();
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      await db.close();
    }
  });

  test('临时分享 engine 不装配语音控制器', () {
    final container = ProviderContainer(
      overrides: [
        externalQuickCaptureProvider.overrideWithValue(
          const ExternalQuickCapture(text: '分享', files: []),
        ),
        pcmAudioSourceProvider.overrideWithValue(_Audio.new),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(voiceActivationProvider), isNull);
    expect(
      container.read(voiceSendPreferencesProvider).value ??
          const VoiceSendPreferences(),
      const VoiceSendPreferences(),
    );
  });
}
