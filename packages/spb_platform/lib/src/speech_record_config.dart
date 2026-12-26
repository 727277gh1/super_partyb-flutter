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

bool get _isAndroid =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool get _isMobile =>
    _isAndroid || (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

/// 耳机类输入设备的优先顺序（越靠前越优先）。
///
/// A2DP 只有输出没有输入，`lineIn`/`hdmi`/`airPlay` 不是耳麦，内置麦是回退项，
/// 都不在这里。桌面端不用这份优先级，保持系统默认输入。
const speechHeadsetInputTypes = [
  InputDeviceType.wiredHeadset,
  InputDeviceType.usb,
  InputDeviceType.bluetoothLe,
  InputDeviceType.bluetoothSco,
];

/// 在输入设备列表里挑耳机麦克风；没有耳机返回 null（交给系统默认）。
InputDevice? pickHeadsetInputDevice(List<InputDevice> devices) {
  for (final type in speechHeadsetInputTypes) {
    for (final device in devices) {
      if (device.type == type) return device;
    }
  }
  return null;
}

/// 移动端开麦前查询并优先选耳机麦克风；桌面端始终返回 null（系统默认输入）。
///
/// 枚举失败或通道异常时回退系统默认，不让设备查询挡住开麦。
Future<InputDevice?> preferredSpeechInputDevice(AudioRecorder recorder) async {
  if (!_isMobile) return null;
  try {
    return pickHeadsetInputDevice(await recorder.listInputDevices());
  } catch (_) {
    // 设备枚举失败（权限/通道/驱动）不影响开麦：回退系统默认输入。
    return null;
  }
}

bool _isBluetoothInput(InputDevice? device) =>
    device != null &&
    (device.type == InputDeviceType.bluetoothSco ||
        device.type == InputDeviceType.bluetoothLe);

/// 注册、唤醒、指令与文件听写共用移动端采集策略，接管时无需重开设备。
///
/// `record_darwin 2.0.0` 忽略 noiseSuppress；echoCancel 才会打开 iOS
/// Voice Processing，并由插件显式关闭 AGC。Android 选择语音通信输入并
/// 请求 AEC/NS，不强制扬声器路由。音效由设备尽力提供。
///
/// 移动端传入 [device] 时用显式输入设备（耳机优先，见
/// [preferredSpeechInputDevice]）；Android 只有选到蓝牙耳机才切通信模式，
/// 否则保持 `modeNormal`，避免有线/内置麦长时间监听时改变全局音频模式。
/// 桌面保持既有行为：仅连续听写请求 NS，不开启 AEC/AGC，不指定输入设备。
RecordConfig speechRecordConfig({
  required AudioEncoder encoder,
  bool desktopNoiseSuppress = false,
  InputDevice? device,
}) {
  final android = _isAndroid;
  final mobile = _isMobile;
  final selected = mobile ? device : null;
  return RecordConfig(
    encoder: encoder,
    sampleRate: 16000,
    numChannels: 1,
    device: selected,
    autoGain: false,
    echoCancel: mobile,
    noiseSuppress: mobile || desktopNoiseSuppress,
    iosConfig: mobile
        ? const IosRecordConfig(
            categoryOptions: [
              IosAudioCategoryOption.defaultToSpeaker,
              // HFP 输入让蓝牙耳机可录音；保留 A2DP 输出，未选耳机时仍走高音质。
              IosAudioCategoryOption.allowBluetooth,
              IosAudioCategoryOption.allowBluetoothA2DP,
            ],
          )
        : const IosRecordConfig(),
    androidConfig: android
        ? AndroidRecordConfig(
            audioSource: AndroidAudioSource.voiceCommunication,
            // 蓝牙耳机的通信设备/SCO 路由要通信模式才生效；插件停止时恢复原模式。
            audioManagerMode: _isBluetoothInput(selected)
                ? AudioManagerMode.modeInCommunication
                : AudioManagerMode.modeNormal,
          )
        : const AndroidRecordConfig(),
    audioInterruption: AudioInterruptionMode.pause,
    audioRouteChange: AudioRouteChangeMode.pause,
  );
}
