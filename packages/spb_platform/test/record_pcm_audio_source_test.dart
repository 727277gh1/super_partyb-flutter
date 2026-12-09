import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:spb_platform/spb_platform.dart';

import 'voice_activation_test.dart' as fixture;

class _RecordPlatform extends RecordPlatform {
  final states = StreamController<RecordState>.broadcast(sync: true);
  StreamController<Uint8List>? pcm;
  RecordConfig? requested;
  void Function(RecordConfig)? configChanged;
  bool recording = false;

  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async =>
      true;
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
    recording = true;
    states.add(RecordState.record);
    pcm = StreamController<Uint8List>();
    return pcm!.stream;
  }

  @override
  Future<String?> stop(String recorderId) async {
    recording = false;
    states.add(RecordState.stop);
    await pcm?.close();
    pcm = null;
    return null;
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
  late RecordPlatform previous;
  late _RecordPlatform platform;
  late RecordPcmAudioSource source;
  late VoiceActivationController activation;

  setUp(() {
    previous = RecordPlatform.instance;
    platform = _RecordPlatform();
    RecordPlatform.instance = platform;
    source = RecordPcmAudioSource();
    activation = VoiceActivationController(
      source: source,
      loadTemplates: () async => fixture.templatesJson(),
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
  });
  tearDown(() async {
    await activation.stop();
    activation.dispose();
    await fixture.flush();
    await platform.states.close();
    RecordPlatform.instance = previous;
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
