import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';
import 'auth_providers.dart';
import 'identity_providers.dart';
import 'quick_capture_providers.dart';
import 'storage_providers.dart';
import 'voice_intent_providers.dart';

/// 转写注入（可取消）：把平台的取消信号桥到真实 HTTP 取消令牌，并显式给出
/// 整次预算（[SpeechApi.transcriptionBudget]，是上限而非延迟承诺）。
///
/// 停止/切后台/设备抢占/离账号时控制器取消信号，请求随之中止；迟到的结果
/// 仍由控制器的 epoch 校验拦截。
VoiceTranscribeCancellable cancellableVoiceTranscribe(SpeechApi api) =>
    (recording, signal) async => (await api.transcribe(
      audio: recording.bytes,
      filename: recording.filename,
      contentType: recording.contentType,
      cancelToken: cancelTokenFor(signal),
      totalBudget: SpeechApi.transcriptionBudget,
    )).text;

/// 决策注入（可取消）：离页/停止连续听写/切账号时真正中止在途请求。
VoiceDecideCancellable cancellableVoiceDecide(VoiceDecisionApi api) =>
    (request, signal) => api.decide(
      request,
      cancelToken: cancelTokenFor(signal),
      totalBudget: request.resolveAction
          ? VoiceDecisionApi.actionBudget
          : VoiceDecisionApi.defaultBudget,
    );

/// 改写注入（可取消）：与决策同样的取消/预算语义。
VoiceDraftEditCancellable cancellableVoiceDraftEdit(VoiceDraftEditApi api) =>
    (request, signal) => api.edit(
      request,
      cancelToken: cancelTokenFor(signal),
      totalBudget: VoiceDraftEditApi.defaultBudget,
    );

/// 录音器只在 app 装配层创建；录音插件实例由 `spb_platform` 封装。
///
/// 默认不创建插件实例：Flutter widget test 没有原生录音 channel，惰性创建
/// 也会在页面装配阶段触发 `MissingPluginException`。生产由
/// [buildProductionOverrides] 注入真实录音器。
/// 测试默认不加载原生媒体库，生产注入真正的音视频播放器。
final mediaPlaybackFactoryProvider = Provider<MediaPlaybackFactory?>(
  (ref) => null,
);

/// 与语音控制器无关的真实前台状态，提交与播放资格共用。
final appForegroundProvider = Provider<AppForegroundState>((ref) {
  final state = AppForegroundState();
  ref.onDispose(state.dispose);
  return state;
});

/// 免手页活跃期间的屏幕常亮。
///
/// 默认 [NoopScreenAwake]：widget test 没有任何原生通道，真实实现会留下
/// `MissingPluginException`；生产由 [buildProductionOverrides] 注入
/// [WakelockScreenAwake]。默认空实现也保证测试不会真的尝试点亮屏幕。
final screenAwakeProvider = Provider<ScreenAwake>(
  (ref) => const NoopScreenAwake(),
);

/// 助手页状态提示语音（系统 TTS）。
///
/// 默认 [NoopSystemTts]：widget test 没有原生通道，真实实现会留下
/// `MissingPluginException`；生产由 [buildProductionOverrides] 注入平台实现
/// （移动端 `ChannelSystemTts`，桌面 `ProcessSystemTts`）。默认空实现也保证
/// 测试不会真的让机器念出声音。
final systemTtsProvider = Provider<SystemTts>((ref) => const NoopSystemTts());

/// 登录态变化释放旧播放租约，防止退出后继续出声或使用旧账号资源。
final mediaPlaybackCoordinatorProvider = Provider<MediaPlaybackCoordinator>((
  ref,
) {
  final auth = ref.watch(authStateProvider);
  if (auth.isAuthenticated) {
    ref.watch(currentUserIdProvider.select((user) => user.value));
  }
  VoiceActivationController? wake;
  final coordinator = MediaPlaybackCoordinator(
    suspendWake: () async {
      wake = ref.read(voiceActivationProvider);
      await wake?.pauseForManualRecording();
    },
    suspendWakeForPlayback: (handsFreeReply) async {
      wake = ref.read(voiceActivationProvider);
      await wake?.pauseForManualRecording(forHandsFreeReply: handsFreeReply);
    },
    resumeWake: () async {
      final paused = wake;
      wake = null;
      await paused?.resumeAfterManualRecording();
    },
  );
  ref.onDispose(() => unawaited(coordinator.close()));
  return coordinator;
});

final voiceRecorderProvider = Provider<VoiceRecorder?>((ref) => null);

/// 未装配时不创建录音插件；每个登录会话有独立的采集实例。
final pcmAudioSourceProvider = Provider<PcmAudioSource Function()?>(
  (ref) => null,
);

/// 前台模板唤醒。临时分享 engine 不装配，监听开关不跨重启保存。
final voiceActivationProvider = Provider<VoiceActivationController?>((ref) {
  final sourceFactory = ref.watch(pcmAudioSourceProvider);
  if (sourceFactory == null ||
      ref.watch(externalQuickCaptureProvider) != null ||
      !ref.watch(authStateProvider.select((auth) => auth.isAuthenticated))) {
    return null;
  }
  // 同账号的 loading/data 切换不能销毁正在监听的控制器。
  final userId = ref.watch(currentUserIdProvider.select((user) => user.value));
  if (userId == null || userId.isEmpty) return null;
  final preferences = ref.watch(preferencesStoreProvider);
  final api = ref.watch(speechApiProvider);
  final key = 'voice.wake_templates.v1.$userId';
  final muteKey = 'voice.mute_during_playback.v1.$userId';
  final fixedKey = 'voice.prefer_fixed_wake.v1.$userId';
  final resumeKey = 'voice.resume_on_foreground.v1.$userId';
  final controller = VoiceActivationController(
    source: sourceFactory(),
    speakerExtractor: LocalSpeakerExtractor.extract,
    openFixedWakeDetector: LocalWakeWordDetector.open,
    loadFixedWakePreference: () =>
        preferences.getBool(fixedKey, defaultValue: false),
    saveFixedWakePreference: (value) =>
        preferences.setBool(fixedKey, value: value),
    loadMuteDuringPlayback: () =>
        preferences.getBool(muteKey, defaultValue: false),
    saveMuteDuringPlayback: (value) =>
        preferences.setBool(muteKey, value: value),
    recognizeLocalCommand: LocalVoiceCommandRecognizer.recognize,
    loadTemplates: () => preferences.getString(key),
    saveTemplates: (value) => preferences.setString(key, value),
    // 回到前台自动恢复监听：仅移动端前台限制有意义，默认关闭。
    loadAutoResume: () => preferences.getBool(resumeKey, defaultValue: false),
    saveAutoResume: (value) => preferences.setBool(resumeKey, value: value),
    transcribe: (recording) async => (await api.transcribe(
      audio: recording.bytes,
      filename: recording.filename,
      contentType: recording.contentType,
    )).text,
    // 生产装配优先走可取消注入：停止/切后台/设备抢占能立刻中止在途请求。
    transcribeCancellable: cancellableVoiceTranscribe(api),
    onWake: () async => ref.read(voiceWakeRequestProvider.notifier).request(),
    foregroundOnly: true,
  );
  unawaited(
    controller.setForeground(ref.read(appForegroundProvider).isForeground),
  );
  ref.onDispose(controller.dispose);
  unawaited(controller.initialize());
  return controller;
});

/// 按账号保存的语音发送偏好；默认关闭，回前台/启动不会自动升级为授权。
final voiceSendPreferencesProvider =
    AsyncNotifierProvider<VoiceSendPreferencesNotifier, VoiceSendPreferences>(
      VoiceSendPreferencesNotifier.new,
      // 偏好只随当前账号变化；登出产生的 AuthError 不应触发自动重试。
      retry: (_, _) => null,
    );

/// 页面消费的同步视图：偏好未加载时按「关闭」处理。
final voiceSendSettingsProvider = Provider<VoiceSendSettings>((ref) {
  final prefs = ref.watch(voiceSendPreferencesProvider).asData?.value;
  return (prefs ?? const VoiceSendPreferences()).toSettings();
});

class VoiceSendPreferencesNotifier extends AsyncNotifier<VoiceSendPreferences> {
  @override
  Future<VoiceSendPreferences> build() async {
    final userId = await ref.watch(currentUserIdProvider.future);
    if (userId.isEmpty) return const VoiceSendPreferences();
    final store = ref.read(preferencesStoreProvider);
    return VoiceSendPreferences.fromStored(
      explicitMode: await store.getString(
        voiceSendModeChoicePreferenceKey(userId),
      ),
      mode: await store.getString(voiceSendModePreferenceKey(userId)),
      voiceprintFilterEnabled: await store.getBool(
        voiceSendVoiceprintPreferenceKey(userId),
        defaultValue: false,
      ),
      handsFreeWakeEnabled: await store.getBool(
        voiceHandsFreeWakePreferenceKey(userId),
        defaultValue: false,
      ),
      handsFreeTtsEnabled: await store.getBool(
        voiceHandsFreeTtsPreferenceKey(userId),
        defaultValue: false,
      ),
      handsFreeStatusTtsEnabled: await store.getBool(
        voiceHandsFreeStatusTtsPreferenceKey(userId),
        defaultValue: false,
      ),
      handsFreeDeliveryMode: await store.getString(
        voiceHandsFreeDeliveryPreferenceKey(userId),
      ),
    );
  }

  Future<void> setMode(VoiceSendMode mode) async {
    final userId = await ref.read(currentUserIdProvider.future);
    if (userId.isEmpty || !ref.mounted) return;
    await future;
    if (!ref.mounted ||
        ref.read(currentUserIdProvider).asData?.value != userId) {
      return;
    }
    final current = state.asData?.value;
    if (current == null || state.isLoading) return;
    final selected = mode == VoiceSendMode.strictConfirmation
        ? mode
        : VoiceSendMode.off;
    state = AsyncData(current.copyWith(mode: selected));
    await ref
        .read(preferencesStoreProvider)
        .setString(voiceSendModeChoicePreferenceKey(userId), selected.name);
  }

  Future<void> setHandsFreeWakeEnabled(bool enabled) async {
    final current = state.value ?? const VoiceSendPreferences();
    state = AsyncData(current.copyWith(handsFreeWakeEnabled: enabled));
    await _persist(userIdKey: voiceHandsFreeWakePreferenceKey, value: enabled);
  }

  Future<void> setHandsFreeTtsEnabled(bool enabled) async {
    final current = state.value ?? const VoiceSendPreferences();
    state = AsyncData(current.copyWith(handsFreeTtsEnabled: enabled));
    await _persist(userIdKey: voiceHandsFreeTtsPreferenceKey, value: enabled);
  }

  Future<void> setHandsFreeStatusTtsEnabled(bool enabled) async {
    final current = state.value ?? const VoiceSendPreferences();
    state = AsyncData(current.copyWith(handsFreeStatusTtsEnabled: enabled));
    await _persist(
      userIdKey: voiceHandsFreeStatusTtsPreferenceKey,
      value: enabled,
    );
  }

  Future<void> setHandsFreeDeliveryMode(VoiceHandsFreeDeliveryMode mode) async {
    final current = state.value ?? const VoiceSendPreferences();
    state = AsyncData(current.copyWith(handsFreeDeliveryMode: mode));
    await _persist(
      userIdKey: voiceHandsFreeDeliveryPreferenceKey,
      value: mode.name,
    );
  }

  Future<void> _persist({
    required String Function(String userId) userIdKey,
    required Object value,
  }) async {
    final userId = await ref.read(currentUserIdProvider.future);
    if (userId.isEmpty) return;
    final store = ref.read(preferencesStoreProvider);
    if (value is bool) {
      await store.setBool(userIdKey(userId), value: value);
    } else {
      await store.setString(userIdKey(userId), '$value');
    }
  }
}
