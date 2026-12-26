import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:spb_platform/spb_platform.dart';

import 'notification_providers.dart';
import 'platform_providers.dart';
import 'quick_capture_providers.dart';
import 'voice_providers.dart';

/// 生产装配的 Provider override 清单——**唯一**来源。
///
/// `main.dart` 只负责把它挂到 `ProviderScope(overrides: ...)` 上，不再自己列条目。
///
/// ## 为什么抽成函数
///
/// 「override 漏挂」是**编译器不管、页面测试也测不到**的静默失效：provider 有
/// 一个合理的默认值（Noop），漏挂后功能整条不再执行、却零报错。通知 sink 就
/// 这么丢过一次（见 [notificationSinkProvider] 的文档）。抽成函数后，测试能
/// 拿到「生产实际会用的那套 override」并断言里面到底是什么实现。
///
/// ## 为什么 `capabilities` 是参数而不是在这里构造
///
/// 桌面能力依赖平台通道，必须在 `WidgetsFlutterBinding` 就绪之后异步初始化
/// （`bootstrapDesktop`），拿不到就不该被 provider 惰性构造。
List<Override> buildProductionOverrides({
  required DesktopCapabilities capabilities,
}) {
  return [
    desktopCapabilitiesProvider.overrideWithValue(capabilities),
    // 拖拽能力仅在桌面端真实可用：移动端保留 provider 的默认
    // `NoopDragDropCapability`，UI 只需判 supports。
    dragDropCapabilityProvider.overrideWithValue(
      const DesktopDragDropCapability(),
    ),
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
    systemTtsProvider.overrideWithValue(ProcessSystemTts()),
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
  ];
}
