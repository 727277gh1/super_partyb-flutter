import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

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
