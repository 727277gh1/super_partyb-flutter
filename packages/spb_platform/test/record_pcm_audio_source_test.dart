import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:spb_platform/spb_platform.dart';

import 'voice_activation_test.dart' as fixture;

class _RecordPlatform extends RecordPlatform {
  final states = StreamController<RecordState>.broadcast(sync: true);
  StreamController<Uint8List>? pcm;
  RecordConfig? requested;
  final requests = <RecordConfig>[];
  String? filePath;
  void Function(RecordConfig)? configChanged;
  bool recording = false;
  List<InputDevice> inputDevices = const [];
  bool failListInputDevices = false;

  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async =>
      true;
  @override
  Future<List<InputDevice>> listInputDevices(String recorderId) async {
    if (failListInputDevices) throw StateError('private-native-device-list');
    return inputDevices;
  }

  @override
  Stream<RecordState> onStateChanged(String recorderId) => states.stream;
  @override
  void setOnConfigChanged(
    String recorderId,
    void Function(RecordConfig)? handler,
  ) {
    configChanged = handler;
  }

  @override
  Future<Stream<Uint8List>> startStream(
    String recorderId,
    RecordConfig config,
  ) async {
    requested = config;
    requests.add(config);
    recording = true;
    states.add(RecordState.record);
    pcm = StreamController<Uint8List>();
    return pcm!.stream;
  }

  @override
  Future<void> start(
    String recorderId,
    RecordConfig config, {
    required String path,
  }) async {
    requested = config;
    requests.add(config);
    filePath = path;
    recording = true;
    await File(path).writeAsBytes(Uint8List(44));
    states.add(RecordState.record);
  }

  @override
  Future<String?> stop(String recorderId) async {
    recording = false;
    states.add(RecordState.stop);
    await pcm?.close();
    pcm = null;
    return filePath;
  }

  @override
  Future<bool> isRecording(String recorderId) async => recording;
  @override
  Future<void> dispose(String recorderId) async {}

  // 未使用的录音文件、振幅等 API 被意外调用时直接使测试失败。
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.atjog.spb/voice_processing');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late RecordPlatform previous;
  late _RecordPlatform platform;
  late RecordPcmAudioSource source;
  late VoiceActivationController activation;
  late List<VoiceRecording> uploads;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    previous = RecordPlatform.instance;
    platform = _RecordPlatform();
    RecordPlatform.instance = platform;
    source = RecordPcmAudioSource();
    uploads = [];
    activation = VoiceActivationController(
      source: source,
      loadTemplates: () async => fixture.templatesJson(),
      saveTemplates: (_) async {},
      transcribe: (recording) async {
        uploads.add(recording);
        return '正文';
      },
      onWake: () async {},
    );
  });
  tearDown(() async {
    await activation.stop();
    activation.dispose();
    await fixture.flush();
    await platform.states.close();
    RecordPlatform.instance = previous;
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('Android 采集诊断区分路径报告、系统支持和未知状态，查询失败不影响监听', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final entry in {
      'reported': AecStatus.reported,
      'available': AecStatus.available,
      'unavailable': AecStatus.unavailable,
      'missing': AecStatus.unknown,
    }.entries) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'aecStatus');
        expect(call.arguments, isNull);
        if (entry.key == 'missing') {
          throw PlatformException(code: 'private-detail');
        }
        return entry.key;
      });
      await activation.setEnabled(true);
      await fixture.flush();
      final snapshot = activation.diagnosticSnapshot();
      expect(snapshot.lastAecStatus, entry.value);
      expect(snapshot.report, contains('效果需实测'));
      expect(snapshot.report, isNot(contains('private-detail')));
      expect(activation.phase, VoiceActivationPhase.listening);
      await activation.stop();
    }
  });

  test('真实采集封装按 PCM16 16 kHz 单声道启动，暂停立即关闭并解释原因', () async {
    await activation.setEnabled(true);
    expect(platform.requested!.noiseSuppress, isFalse);
    expect(platform.requested!.encoder, AudioEncoder.pcm16bits);
    expect(platform.requested!.sampleRate, 16000);
    expect(platform.requested!.numChannels, 1);
    platform.states.add(RecordState.pause);
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.error);
    expect(activation.enabled, isFalse);
    expect(activation.error, contains('蓝牙及耳机'));
    expect(platform.recording, isFalse);
  });

  test('系统主动停止及状态通道异常不会静默保持 listening 或泄露错误正文', () async {
    await activation.setEnabled(true);
    platform.states.add(RecordState.stop);
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.error);
    expect(activation.error, contains('系统停止'));
    await activation.setEnabled(true);
    platform.states.addError(StateError('private-native-device-detail'));
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.error);
    expect(
      activation.diagnosticSnapshot().report,
      isNot(contains('private-native-device-detail')),
    );
  });

  test('采样率或声道回退不能按错误格式继续匹配，普通设备路由变化不误报', () async {
    await activation.setEnabled(true);
    platform.configChanged!(platform.requested!);
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.listening);
    platform.configChanged!(platform.requested!.copyWith(sampleRate: 44100));
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.error);
    expect(activation.error, contains('实际格式'));
    await activation.setEnabled(true);
    platform.configChanged!(platform.requested!.copyWith(numChannels: 2));
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.error);
  });

  test('连续听写请求平台降噪，暂停恢复仍使用听写配置', () async {
    await activation.startContinuousListening();
    expect(platform.requested!.noiseSuppress, isTrue);
    await activation.pauseContinuous();
    await activation.resumeContinuous();
    expect(platform.requested!.noiseSuppress, isTrue);
  });

  for (final target in [
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    test('$target 保持桌面唤醒配置，听写仍单独请求降噪', () async {
      debugDefaultTargetPlatformOverride = target;
      await activation.setEnabled(true);
      await fixture.flush();
      expect(platform.requested!.noiseSuppress, isFalse);
      expect(platform.requested!.echoCancel, isFalse);
      expect(
        activation.diagnosticSnapshot().lastAecStatus,
        AecStatus.notRequested,
      );
      expect(platform.requested!.autoGain, isFalse);
      await activation.stop();
      await activation.startContinuousListening();
      expect(platform.requested!.noiseSuppress, isTrue);
      expect(platform.requested!.echoCancel, isFalse);
      expect(platform.requested!.autoGain, isFalse);
      expect(
        platform.requested!.androidConfig.audioSource,
        AndroidAudioSource.defaultSource,
      );
    });
  }

  for (final target in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('$target 注册、唤醒接管和文件录音使用相同语音处理，接管不重开麦', () async {
      debugDefaultTargetPlatformOverride = target;
      if (target == TargetPlatform.android) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw MissingPluginException(),
        );
      }
      try {
        await activation.enroll();
        final enrollmentConfig = platform.requested!;
        await activation.stop();
        await activation.setEnabled(true);
        await fixture.flush();
        expect(
          activation.diagnosticSnapshot().lastAecStatus,
          target == TargetPlatform.iOS
              ? AecStatus.voiceProcessing
              : AecStatus.unknown,
        );
        final startsBeforeWake = platform.requests.length;
        platform.pcm!.add(
          Uint8List.fromList([
            ...fixture.silence(10).expand((frame) => frame),
            ...fixture.phrase().expand((frame) => frame),
          ]),
        );
        await fixture.flush();
        expect(activation.phase, VoiceActivationPhase.recording);
        await activation.startContinuousListening();
        expect(activation.continuousMode, isTrue);
        expect(platform.requests.length, startsBeforeWake);
        platform.pcm!.add(
          Uint8List.fromList([
            ...fixture.phrase().expand((frame) => frame),
            ...fixture.silence(65).expand((frame) => frame),
          ]),
        );
        await fixture.flush();
        expect(uploads, hasLength(1));
        expect(uploads.single.bytes.length, greaterThan(44 + 50 * 640));
        expect(platform.requests.length, startsBeforeWake);
        await activation.stop();
        await activation.startVoiceCommand();
        await activation.stop();
        await activation.startContinuousListening();
        await activation.pauseContinuous();
        await activation.resumeContinuous();
        await activation.stop();

        final recorder = RecordVoiceRecorder();
        try {
          await recorder.start();
          final path = platform.filePath!;
          final recording = await recorder.stop();
          expect(recording.contentType, 'audio/wav');
          expect(await File(path).exists(), isFalse);
        } finally {
          await recorder.dispose();
        }
        expect(platform.requests.last.encoder, AudioEncoder.wav);
        for (final config in platform.requests) {
          expect(config.sampleRate, 16000);
          expect(config.numChannels, 1);
          expect(config.noiseSuppress, isTrue);
          expect(
            config.echoCancel,
            isTrue,
            reason: 'iOS 需要这个标志才开启 Voice Processing',
          );
          expect(config.autoGain, isFalse);
          expect(config.audioInterruption, AudioInterruptionMode.pause);
          expect(config.audioRouteChange, AudioRouteChangeMode.pause);
          expect(
            config.androidConfig.audioSource,
            enrollmentConfig.androidConfig.audioSource,
          );
          expect(
            config.androidConfig.audioManagerMode,
            AudioManagerMode.modeNormal,
          );
          expect(config.androidConfig.speakerphone, isFalse);
          expect(config.androidConfig.muteAudio, isFalse);
          expect(config.androidConfig.manageBluetooth, isTrue);
          expect(config.device, isNull);
        }
        if (target == TargetPlatform.android) {
          expect(
            enrollmentConfig.androidConfig.audioSource,
            AndroidAudioSource.voiceCommunication,
          );
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  test('耳机设备优先级：有线 > USB > 蓝牙 LE > 蓝牙 SCO，忽略内置与 A2DP', () {
    const builtIn = InputDevice(
      id: 'builtin',
      label: '内置',
      type: InputDeviceType.builtIn,
    );
    const a2dp = InputDevice(
      id: 'a2dp',
      label: '蓝牙立体声',
      type: InputDeviceType.bluetoothA2dp,
    );
    const sco = InputDevice(
      id: 'sco',
      label: '蓝牙耳机',
      type: InputDeviceType.bluetoothSco,
    );
    const usb = InputDevice(
      id: 'usb',
      label: 'USB 耳机',
      type: InputDeviceType.usb,
    );
    const wired = InputDevice(
      id: 'wired',
      label: '有线耳机',
      type: InputDeviceType.wiredHeadset,
    );
    expect(pickHeadsetInputDevice(const [builtIn, a2dp]), isNull);
    expect(
      pickHeadsetInputDevice(const [builtIn, sco, usb, wired])?.id,
      'wired',
    );
    expect(pickHeadsetInputDevice(const [builtIn, sco, usb])?.id, 'usb');
    expect(pickHeadsetInputDevice(const [builtIn, sco])?.id, 'sco');
  });

  test('移动端优先耳机麦克风，蓝牙切通信模式，桌面保持系统默认输入', () async {
    const builtIn = InputDevice(
      id: 'builtin',
      label: '内置',
      type: InputDeviceType.builtIn,
    );
    const wired = InputDevice(
      id: 'wired',
      label: '有线耳机',
      type: InputDeviceType.wiredHeadset,
    );
    const sco = InputDevice(
      id: 'sco',
      label: '蓝牙耳机',
      type: InputDeviceType.bluetoothSco,
    );

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    platform.inputDevices = const [builtIn, wired, sco];
    await activation.setEnabled(true);
    await fixture.flush();
    expect(platform.requested!.device?.id, 'wired');
    expect(
      platform.requested!.androidConfig.audioManagerMode,
      AudioManagerMode.modeNormal,
    );
    expect(activation.diagnosticSnapshot().report, contains('最近一次输入设备：有线耳机'));
    await activation.stop();

    platform.inputDevices = const [builtIn, sco];
    await activation.setEnabled(true);
    await fixture.flush();
    expect(platform.requested!.device?.id, 'sco');
    expect(
      platform.requested!.androidConfig.audioManagerMode,
      AudioManagerMode.modeInCommunication,
    );
    await activation.stop();

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await activation.setEnabled(true);
    await fixture.flush();
    expect(platform.requested!.device?.id, 'sco');
    expect(
      platform.requested!.iosConfig.categoryOptions,
      containsAll([
        IosAudioCategoryOption.defaultToSpeaker,
        IosAudioCategoryOption.allowBluetooth,
        IosAudioCategoryOption.allowBluetoothA2DP,
      ]),
    );
    await activation.stop();

    for (final target in [
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
    ]) {
      debugDefaultTargetPlatformOverride = target;
      await activation.setEnabled(true);
      await fixture.flush();
      expect(platform.requested!.device, isNull);
      await activation.stop();
    }
  });

  test('设备枚举失败回退系统默认输入，不影响开麦', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    platform.failListInputDevices = true;
    await activation.setEnabled(true);
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.listening);
    expect(platform.requested!.device, isNull);
    expect(
      platform.requested!.androidConfig.audioManagerMode,
      AudioManagerMode.modeNormal,
    );
    expect(
      activation.diagnosticSnapshot().report,
      isNot(contains('private-native-device-list')),
    );
  });

  test('用户停止不误报系统异常；迟到事件不重启设备', () async {
    await activation.setEnabled(true);
    await activation.stop();
    platform.states.add(RecordState.pause);
    await fixture.flush();
    expect(activation.phase, VoiceActivationPhase.off);
    expect(activation.enabled, isFalse);
    expect(platform.recording, isFalse);
    await activation.setEnabled(true);
    expect(activation.phase, VoiceActivationPhase.listening);
  });
}
