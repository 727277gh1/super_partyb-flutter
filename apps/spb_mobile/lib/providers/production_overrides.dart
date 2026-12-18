import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:spb_platform/spb_platform.dart';

import '../background_notifications.dart';
import '../biometric_gate.dart';
import 'biometric_providers.dart';
import 'notification_providers.dart';
import 'voice_providers.dart';

/// 生产装配的 Provider override 清单——**唯一**来源。
///
/// `main.dart` 只负责把它传给 `ProviderContainer`，不再自己列条目。
/// 理由见桌面端同名函数（「漏挂 override 是零报错的静默失效」）。
List<Override> buildProductionOverrides() {
  return [
    // 本地通知（issue #21）。漏了这一行 = 通知功能整条静默失效。
    notificationSinkProvider.overrideWithValue(LocalNotificationSink()),
    pcmAudioSourceProvider.overrideWithValue(RecordPcmAudioSource.new),
    mediaPlaybackFactoryProvider.overrideWith((ref) {
      final coordinator = ref.watch(mediaPlaybackCoordinatorProvider);
      return () => MediaKitPlayback(coordinator);
    }),
    // 免手页会临时保持亮屏；漏挂这一行会静默变成「页面亮屏但不阻止系统熄屏」。
    screenAwakeProvider.overrideWithValue(const WakelockScreenAwake()),
    // 助手页状态提示的系统语音；漏挂这一行会静默变成「开关打开但不出声」。
    systemTtsProvider.overrideWithValue(const ChannelSystemTts()),
    voiceRecorderProvider.overrideWith((ref) {
      final recorder = PlaybackAwareVoiceRecorder(
        WakeAwareVoiceRecorder(
          RecordVoiceRecorder(),
          () => ref.read(voiceActivationProvider),
        ),
        ref.watch(mediaPlaybackCoordinatorProvider),
      );
      ref.onDispose(() => unawaited(recorder.dispose()));
      return recorder;
    }),
    // 生物识别门禁（issue #94）。漏了这一行 = 设置页的开关打开后永远
    // 「设备不可用」，门禁静默失效（默认实现是 `UnsupportedBiometricGate`）。
    biometricGateProvider.overrideWithValue(LocalAuthBiometricGate()),
    notificationPollingSchedulerProvider.overrideWithValue(
      WorkmanagerNotificationScheduler(),
    ),
  ];
}
