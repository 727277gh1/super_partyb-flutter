import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';

/// 只查询已经启动的 PCM 流，不创建效果器，也不改变路由。
Future<AecStatus> probeSpeechAec() async {
  if (kIsWeb) return AecStatus.notRequested;
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    // record_darwin 2.0.0 的 EngineInput 在 setVoiceProcessingEnabled
    // 抛错时会拒绝启动。启动成功仍不能证明当前外放回声被有效消除。
    return AecStatus.voiceProcessing;
  }
  if (defaultTargetPlatform != TargetPlatform.android) {
    return AecStatus.notRequested;
  }
  const channel = MethodChannel('com.atjog.spb/voice_processing');
  try {
    final status = await channel
        .invokeMethod<String>('aecStatus')
        .timeout(const Duration(seconds: 1));
    return switch (status) {
      'reported' => AecStatus.reported,
      'available' => AecStatus.available,
      'unavailable' => AecStatus.unavailable,
      _ => AecStatus.unknown,
    };
  } catch (_) {
    // 平台通道不可用/超时只影响诊断标签，不改采集策略。
    return AecStatus.unknown;
  }
}

enum AecStatus {
  notRequested('未请求系统 AEC'),
  voiceProcessing('iOS Voice Processing 已启动'),
  reported('Android 匹配的录音路径报告了 AEC'),
  available('Android 支持 AEC，当前录音路径未确认'),
  unavailable('Android 未报告 AEC 支持'),
  unknown('已请求，系统状态未知');

  const AecStatus(this.label);
  final String label;
}

/// 注册、唤醒、指令与文件听写共用移动端采集策略，接管时无需重开设备。
///
/// `record_darwin 2.0.0` 忽略 noiseSuppress；echoCancel 才会打开 iOS
/// Voice Processing，并由插件显式关闭 AGC。Android 选择语音通信输入并
/// 请求 AEC/NS，但不切全局通信模式、不强制扬声器路由。音效由设备尽力提供。
/// 桌面保持既有行为：仅连续听写请求 NS，不开启 AEC/AGC。
RecordConfig speechRecordConfig({
  required AudioEncoder encoder,
  bool desktopNoiseSuppress = false,
}) {
  final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final mobile =
      android || (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);
  return RecordConfig(
    encoder: encoder,
    sampleRate: 16000,
    numChannels: 1,
    autoGain: false,
    echoCancel: mobile,
    noiseSuppress: mobile || desktopNoiseSuppress,
    androidConfig: android
        ? const AndroidRecordConfig(
            audioSource: AndroidAudioSource.voiceCommunication,
          )
        : const AndroidRecordConfig(),
    audioInterruption: AudioInterruptionMode.pause,
    audioRouteChange: AudioRouteChangeMode.pause,
  );
}
