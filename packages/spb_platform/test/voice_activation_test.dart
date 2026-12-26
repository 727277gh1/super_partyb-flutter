import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

class FakePcmSource implements PcmAudioSource {
  StreamController<Uint8List>? stream;
  Completer<void>? startBarrier;
  int starts = 0;
  int stops = 0;
  bool active = false;
  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    await startBarrier?.future;
    active = true;
    stream = StreamController<Uint8List>(sync: true);
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    active = false;
    stops++;
    unawaited(stream?.close());
    stream = null;
  }

  @override
  Future<void> dispose() => stop();

  void feed(List<Uint8List> frames, {bool oddChunks = false}) {
    for (final frame in frames) {
      if (oddChunks) {
        stream!.add(Uint8List.sublistView(frame, 0, 1));
        stream!.add(Uint8List.sublistView(frame, 1));
      } else {
        stream!.add(frame);
      }
    }
  }
}

List<Uint8List> phrase({bool reverse = false}) {
  final frequencies = [260.0, 1100.0, 480.0, 2100.0, 720.0];
  return [
    for (final frequency in reverse ? frequencies.reversed : frequencies)
      for (var frame = 0; frame < 10; frame++)
        encode(
          List.generate(320, (i) {
            final t = (frame * 320 + i) / 16000;
            return 0.2 * math.sin(2 * math.pi * frequency * t) +
                0.08 * math.sin(2 * math.pi * frequency * 1.8 * t);
          }),
        ),
  ];
}

Uint8List encode(List<double> samples) {
  final bytes = Uint8List(samples.length * 2);
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(i * 2, (samples[i] * 32767).round(), Endian.little);
  }
  return bytes;
}

List<Uint8List> silence(int frames) =>
    List.generate(frames, (_) => Uint8List(640));

List<Uint8List> shortPhrase({double detune = 1}) => List.generate(20, (frame) {
  final frequency = (200 + 3300 * frame / 20) * detune;
  return encode(
    List.generate(320, (i) {
      final t = (frame * 320 + i) / 16000;
      return .2 * math.sin(2 * math.pi * frequency * t) +
          .08 * math.sin(2 * math.pi * frequency * 1.8 * t);
    }),
  );
});

List<Uint8List> gain(List<Uint8List> frames, double value) =>
    frames.map((bytes) {
      final data = ByteData.sublistView(bytes);
      return encode(
        List.generate(
          320,
          (i) => data.getInt16(i * 2, Endian.little) / 32768 * value,
        ),
      );
    }).toList();

String templatesJson([List<Uint8List>? frames]) {
  final mfcc = WakeWordMfcc();
  final raw = (frames ?? phrase()).map((bytes) {
    final data = ByteData.sublistView(bytes);
    return mfcc.extract(
      List.generate(320, (i) => data.getInt16(i * 2, Endian.little) / 32768),
    );
  }).toList();
  final features = WakeWordFeatures.normalize(raw);
  return jsonEncode(
    List.generate(3, (_) => WakeWordTemplate(features).toJson()),
  );
}

Future<void> flush() => Future<void>.delayed(Duration.zero);

class _ManualRecorder implements VoiceRecorder {
  _ManualRecorder(this.source);
  final FakePcmSource source;
  bool failStart = false;
  @override
  Future<void> start() async {
    expect(source.active, isFalse, reason: '手动录音开始前必须释放监听设备');
    if (failStart) throw StateError('manual recorder failed');
  }

  @override
  Future<VoiceRecording> stop() async => VoiceRecording(
    bytes: Uint8List(44),
    filename: 'manual.wav',
    contentType: 'audio/wav',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  late FakePcmSource source;
  late VoiceActivationController controller;
  late String? saved;
  late List<VoiceRecording> uploads;
  late int wakes;
  Completer<String>? transcription;

  setUp(() {
    source = FakePcmSource();
    saved = templatesJson();
    uploads = [];
    wakes = 0;
    transcription = null;
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => saved,
      saveTemplates: (value) async {
        saved = value;
      },
      transcribe: (recording) async {
        uploads.add(recording);
        return transcription == null ? '识别出的指令' : transcription!.future;
      },
      onWake: () async {
        wakes++;
      },
    );
  });
  tearDown(() async {
    controller.dispose();
    await flush();
  });

  Future<void> wake() async {
    await controller.setEnabled(true);
    controller.setThreshold(0.03);
    source.feed(silence(10));
    source.feed(phrase(), oddChunks: true);
    expect(wakes, 1);
    expect(controller.phase, VoiceActivationPhase.recording);
  }

  test('默认 DTW 阈值 0.25，调节范围覆盖 0.02～0.40', () {
    expect(controller.threshold, 0.25);
    controller.setThreshold(0.50);
    expect(controller.threshold, 0.40);
    controller.setThreshold(0.01);
    expect(controller.threshold, 0.02);
  });

  test('唤醒监听开启后进入连续模式，停止连续会回到待唤醒', () async {
    await controller.setEnabled(true);
    expect(controller.phase, VoiceActivationPhase.listening);

    await controller.startContinuousListening();
    expect(controller.continuousMode, isTrue);

    await controller.stopContinuous();
    expect(controller.continuousMode, isFalse);
    expect(controller.phase, VoiceActivationPhase.listening);
  });

  test('400 ms 模板说完就停顿，各音频对齐位置均唤醒一次', () async {
    final raw = shortPhrase();
    saved = templatesJson(raw);
    for (var offset = 0; offset < 5; offset++) {
      await controller.setEnabled(true);
      source.feed(silence(10 + offset));
      source.feed(raw, oddChunks: true);
      source.feed(silence(20));
      expect(wakes, offset + 1, reason: '不能要求用户拖长尾音或对齐 100 ms 栅格');
      expect(controller.phase, VoiceActivationPhase.recording);
      await controller.stop();
    }
    expect(uploads, isEmpty);
  });

  test('短语中间插入静音仍能唤醒，静音帧不进入匹配', () async {
    await controller.setEnabled(true);
    controller.setThreshold(0.06);
    final raw = phrase();
    source.feed(silence(10));
    source.feed(raw.sublist(0, 20));
    source.feed(silence(5));
    source.feed(raw.sublist(20));
    expect(wakes, 1, reason: controller.diagnosticSnapshot().report);
    expect(controller.phase, VoiceActivationPhase.recording);
  });

  test('环境噪声下同一短语仍能唤醒（整段 CMVN 抵消噪声偏移）', () async {
    await controller.setEnabled(true);
    controller.setThreshold(0.06);
    final random = math.Random(11);
    List<Uint8List> noisy(List<Uint8List> frames, double amplitude) =>
        frames.map((bytes) {
          final data = ByteData.sublistView(bytes);
          return encode(
            List.generate(
              320,
              (i) =>
                  data.getInt16(i * 2, Endian.little) / 32768 +
                  (random.nextDouble() * 2 - 1) * amplitude,
            ),
          );
        }).toList();
    // 先给一段同量级的噪声，再把带噪短语说完。
    source.feed(noisy(silence(60), 0.01));
    source.feed(noisy(phrase(), 0.01));
    expect(wakes, 1, reason: controller.diagnosticSnapshot().report);
    expect(controller.phase, VoiceActivationPhase.recording);
  });

  test('候选命中按语音段统计，取消录音回到监听后清零', () async {
    await controller.setEnabled(true);
    source.feed(phrase());
    expect(wakes, 1, reason: controller.diagnosticSnapshot().report);
    expect(controller.diagnosticSnapshot().candidateHits, greaterThan(0));
    controller.cancelRecording();
    expect(controller.diagnosticSnapshot().candidateHits, 0);
    expect(controller.phase, VoiceActivationPhase.listening);
  });

  test('旧版（v1）模板被拒绘并要求重录', () async {
    controller.dispose();
    await flush();
    source = FakePcmSource();
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => jsonEncode([
        for (var i = 0; i < 3; i++)
          {
            'version': 1,
            'frames': List.generate(30, (_) => List.filled(13, 0.0)),
          },
      ]),
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    await controller.initialize();
    expect(controller.templates, isEmpty);
    expect(controller.error, contains('重新录制'));
    await controller.setEnabled(true);
    expect(source.starts, 0);
  });

  for (final calibrated in [false, true]) {
    test('低增益麦克风${calibrated ? '背景估计后' : '刚开启时'}仍能唤醒', () async {
      await controller.setEnabled(true);
      if (calibrated) source.feed(silence(100));
      // 正常语句经低增益采集后，RMS 只有约 0.003 / 0.0015，均低于旧 0.008。
      final frames = gain(phrase(), calibrated ? .01 : .02);
      source.feed(frames, oddChunks: true);
      expect(wakes, 1, reason: controller.diagnosticSnapshot().report);
      expect(controller.phase, VoiceActivationPhase.recording);
      expect(uploads, isEmpty);
    });
  }

  test('放低能量门槛后，宽带噪声仍不会唤醒（DTW 仍是判据）', () async {
    await controller.setEnabled(true);
    // 先让背景估计收敛到下限，再用与轻声同量级的随机噪声考验门槛。
    source.feed(silence(120));
    final random = math.Random(77);
    source.feed(
      List.generate(
        200,
        (_) => encode(
          List.generate(320, (_) => (random.nextDouble() - .5) * .005),
        ),
      ),
    );
    expect(wakes, 0, reason: controller.diagnosticSnapshot().report);
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(uploads, isEmpty);
  });

  test('低噪声不会把轻声永久吞入噪声估计，默认阈值即可唤醒', () async {
    for (final threshold in [.06, .14]) {
      await controller.setEnabled(true);
      controller.setThreshold(threshold);
      source.feed(List.filled(250, gain([phrase().first], .045).first));
      expect(wakes, threshold == .06 ? 0 : 1, reason: '环境声本身不能唤醒');
      source.feed(gain(phrase(), .1));
      expect(wakes, threshold == .06 ? 1 : 2);
      expect(
        controller.diagnosticSnapshot().energyThreshold,
        lessThanOrEqualTo(.012),
      );
      await controller.stop();
    }
    expect(uploads, isEmpty);
  });

  test('重复开启与无配对的恢复不会重开麦克风或丢弃待消费草稿', () async {
    await wake();
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    expect(controller.phase, VoiceActivationPhase.review);
    final text = controller.transcript;
    await controller.setEnabled(true);
    await controller.resumeAfterManualRecording();
    expect(source.starts, 1);
    expect(controller.phase, VoiceActivationPhase.review);
    expect(controller.transcript, text);
  });

  test('空包和不足一帧的字节不能绕过无音频检查', () async {
    controller.dispose();
    source = FakePcmSource();
    var now = DateTime(2026);
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => saved,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      now: () => now,
    );
    await controller.setEnabled(true);
    for (var i = 0; i < 3; i++) {
      source.stream!.add(Uint8List(0));
      source.stream!.add(Uint8List.fromList([1]));
      now = now.add(const Duration(seconds: 2));
    }
    // 用注入的时钟推进超时，只需等待一次真实的健康检查，避免
    // widget test 跨 zone 的设备 Future 影响状态关闭的完成顺序。
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    expect(
      controller.phase,
      VoiceActivationPhase.error,
      reason: controller.diagnosticSnapshot().report,
    );
    expect(controller.enabled, isFalse);
    expect(source.active, isFalse);
    final diagnostic = controller.diagnosticSnapshot();
    expect(diagnostic.validFrames, 0);
    expect(diagnostic.emptyPackets, 3);
    expect(diagnostic.lastFrameAgeMs, isNull);
  });

  test('本次最大 RMS 与过门槛帧数保留到重开，最近一秒会滑出旧峰值', () async {
    await controller.setEnabled(true);
    final pulse = Uint8List(640);
    ByteData.sublistView(pulse).setInt16(0, -32768, Endian.little);
    source.feed([pulse], oddChunks: true);
    final first = controller.diagnosticSnapshot();
    expect(first.peak, 1);
    expect(first.meanAbs, 1 / 320);
    expect(first.captureMaxRms, closeTo(math.sqrt(1 / 320), 1e-9));
    source.feed(silence(49));
    final window = controller.diagnosticSnapshot();
    expect(window.recentMaxRms, first.captureMaxRms);
    expect(window.recentAverageRms, closeTo(first.captureMaxRms / 50, 1e-9));
    source.feed(silence(1));
    final after = controller.diagnosticSnapshot();
    expect(after.recentMaxRms, 0);
    expect(after.captureMaxRms, first.captureMaxRms);
    expect(after.aboveThresholdFrames, 1);
    expect(after.report, contains('超过当时能量门槛：1 帧'));
    await controller.stop();
    await controller.setEnabled(true);
    expect(controller.diagnosticSnapshot().captureMaxRms, 0);
    expect(controller.diagnosticSnapshot().aboveThresholdFrames, 0);
  });

  test('诊断仅输出数值与固定状态，不泄漏模板、转写或原生错误', () async {
    await wake();
    final diagnostic = controller.diagnosticSnapshot();
    expect(diagnostic.validFrames, greaterThan(0));
    expect(diagnostic.wakes, 1);
    expect(diagnostic.bestDistance, isNotNull);
    expect(diagnostic.recentMaxRms, greaterThan(0));
    expect(diagnostic.peak, greaterThan(0));
    expect(diagnostic.meanAbs, greaterThan(0));
    expect(diagnostic.events.length, lessThanOrEqualTo(16));
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    final text = controller.transcript!;
    final report = controller.diagnosticSnapshot().report;
    expect(report, isNot(contains(text)));
    expect(report, isNot(contains(saved!)));
    controller.acknowledgeTranscript(controller.transcriptRevision);
    source.stream!.addError(StateError('private-native-path-and-user-content'));
    await flush();
    expect(
      controller.diagnosticSnapshot().report,
      isNot(contains('private-native-path-and-user-content')),
    );
  });

  testWidgets('诊断最多每 500 ms 刷新且不通知业务监听器，退出后停止刷新', (tester) async {
    var businessUpdates = 0;
    var diagnosticUpdates = 0;
    controller.addListener(() => businessUpdates++);
    controller.diagnostics.addListener(() => diagnosticUpdates++);
    controller.setDiagnosticsEnabled(true);
    final initial = diagnosticUpdates;
    await tester.pump(const Duration(milliseconds: 499));
    expect(diagnosticUpdates, initial);
    await tester.pump(const Duration(milliseconds: 1));
    expect(diagnosticUpdates, initial + 1);
    expect(businessUpdates, 0);
    controller.setDiagnosticsEnabled(false);
    final stopped = diagnosticUpdates;
    await tester.pump(const Duration(seconds: 2));
    expect(diagnosticUpdates, stopped);
  });

  test('输入电平随真实语音帧更新，停止与转写时归零', () async {
    await controller.initialize();
    await controller.startContinuousListening();
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.inputLevel.value, 0);
    source.feed(phrase());
    expect(
      controller.inputLevel.value,
      greaterThan(0),
      reason: '连续听写收到语音帧后应产生真实波形电平',
    );
    expect(controller.phase, VoiceActivationPhase.recording);
    await controller.stopContinuous();
    expect(controller.inputLevel.value, 0);

    // 转写开始时也要把电平归零，避免波形停在上一帧被误读为仍在录音。
    final pending = transcription = Completer<String>();
    await controller.startContinuousListening();
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    expect(controller.phase, VoiceActivationPhase.transcribing);
    expect(controller.inputLevel.value, 0);
    pending.complete('');
    await flush();
  });

  test('重置噪声只在监听时生效，不清除模板或影响指令录音', () async {
    await controller.setEnabled(true);
    final random = math.Random(29);
    source.feed(
      List.generate(
        250,
        (_) => encode(
          List.generate(320, (_) => (random.nextDouble() - .5) * .002),
        ),
      ),
    );
    expect(controller.diagnosticSnapshot().noiseFloor, lessThan(.0006));
    controller.resetNoiseEstimate();
    expect(controller.diagnosticSnapshot().noiseFloor, .0006);
    expect(source.starts, 1);
    expect(controller.templates, hasLength(3));
    source.feed(phrase());
    expect(wakes, 1);
    controller.resetNoiseEstimate();
    expect(controller.phase, VoiceActivationPhase.recording);
  });

  test('待机静音只报待机，采集近乎静音才提示检查输入', () async {
    await controller.setEnabled(true);
    final random = math.Random(7);
    Uint8List noise(double amplitude) => encode(
      List.generate(320, (_) => (random.nextDouble() - .5) * amplitude),
    );

    // 安静房间的正常底噪（RMS ≈ 0.0006）：停嘴只是待机，不能当成故障。
    source.feed(List.generate(120, (_) => noise(.002)));
    final standby = controller.diagnosticSnapshot();
    expect(standby.reason, '待机中，等待唤醒词', reason: standby.report);
    expect(standby.speech, isFalse);

    // 采集链路近乎静音（RMS ≈ 0.00009）：连续 2 秒后给出可操作提示。
    source.feed(List.generate(120, (_) => noise(.0003)));
    final silent = controller.diagnosticSnapshot();
    expect(silent.rms, lessThan(.0002), reason: silent.report);
    expect(silent.reason, contains('近乎静音'), reason: silent.report);
  });

  test('载入模板不打开麦克风，待机与反序短语不上传', () async {
    await controller.initialize();
    expect(controller.templates, hasLength(3));
    expect(source.starts, 0);
    await controller.setEnabled(true);
    controller.setThreshold(0.02);
    source.feed(silence(200));
    source.feed(phrase(reverse: true));
    expect(uploads, isEmpty);
    expect(wakes, 0);
    expect(controller.phase, VoiceActivationPhase.listening);
  });

  test('录制模板去掉首尾与内部静音；持久化特征，原始音频不上传', () async {
    saved = null;
    await controller.enroll();
    source.feed(silence(15));
    final raw = phrase();
    source.feed(raw.sublist(0, 20), oddChunks: true);
    source.feed(silence(5));
    source.feed(raw.sublist(20), oddChunks: true);
    source.feed(silence(30));
    await flush();
    expect(controller.phase, VoiceActivationPhase.off);
    expect(controller.templates.single.frames, hasLength(50));
    expect(source.active, isFalse);
    expect(uploads, isEmpty);
    expect(jsonDecode(saved!) as List, hasLength(1));
    await controller.setEnabled(true);
    expect(source.starts, 1, reason: '少于三个模板不能开启监听');
    await controller.clearTemplates();
    expect(saved, '[]');
    expect(controller.templates, isEmpty);
  });

  test('唤醒后同一音频流录指令，静音结束，WAV 上传一次且等草稿消费才恢复', () async {
    await wake();
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    expect(uploads, hasLength(1));
    expect(source.starts, 1, reason: '不重新打开麦克风，避免丢失指令开头');
    final bytes = uploads.single.bytes;
    final header = ByteData.sublistView(bytes);
    expect(ascii.decode(bytes.sublist(0, 4)), 'RIFF');
    expect(header.getUint32(24, Endian.little), 16000);
    expect(header.getUint32(40, Endian.little), bytes.length - 44);
    expect(bytes.length, greaterThan(44 + 50 * 640));
    expect(controller.transcript, '识别出的指令');
    expect(controller.phase, VoiceActivationPhase.review);
    source.feed(phrase());
    expect(wakes, 1);
    controller.acknowledgeTranscript(controller.transcriptRevision);
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.transcript, isNull);
  });

  test('停止监听后丢弃迟到 ASR；不恢复设备', () async {
    transcription = Completer<String>();
    await wake();
    source.feed(phrase());
    source.feed(silence(65));
    expect(controller.phase, VoiceActivationPhase.transcribing);
    await controller.stop();
    transcription!.complete('迟到结果');
    await flush();
    expect(controller.phase, VoiceActivationPhase.off);
    expect(controller.transcript, isNull);
    expect(source.active, isFalse);
  });

  test('失败保留录音以重试，不重复唤醒；取消后不上传', () async {
    transcription = Completer<String>();
    await wake();
    source.feed(phrase());
    source.feed(silence(65));
    transcription!.completeError(StateError('offline'));
    await flush();
    expect(controller.canRetry, isTrue);
    final original = uploads.single.bytes;
    transcription = null;
    await controller.retryTranscription();
    expect(uploads, hasLength(2));
    expect(uploads.last.bytes, same(original));
    controller.acknowledgeTranscript(controller.transcriptRevision);
    source.feed(silence(80));
    source.feed(phrase());
    source.feed(phrase().skip(40).toList());
    expect(controller.phase, VoiceActivationPhase.recording);
    controller.cancelRecording();
    source.feed(silence(80));
    expect(uploads, hasLength(2));
  });

  test('停止与异步打开竞争时最终关闭麦克风', () async {
    source.startBarrier = Completer<void>();
    final opening = controller.setEnabled(true);
    await flush();
    final stopping = controller.stop();
    source.startBarrier!.complete();
    await Future.wait([opening, stopping]);
    expect(source.active, isFalse);
    expect(controller.phase, VoiceActivationPhase.off);
  });

  test('手动录音暂停唤醒；用户关闭后不自动恢复', () async {
    await controller.setEnabled(true);
    await controller.pauseForManualRecording();
    expect(source.active, isFalse);
    expect(controller.phase, VoiceActivationPhase.paused);
    await controller.resumeAfterManualRecording();
    expect(source.active, isTrue);
    expect(controller.phase, VoiceActivationPhase.listening);
    await controller.pauseForManualRecording();
    await controller.setEnabled(false);
    await controller.resumeAfterManualRecording();
    expect(source.active, isFalse);
    expect(controller.phase, VoiceActivationPhase.off);
  });

  test('普通录音包装器在开始、结束与启动失败时正确交还麦克风', () async {
    await controller.setEnabled(true);
    final manual = _ManualRecorder(source);
    final recorder = WakeAwareVoiceRecorder(manual, () => controller);
    await recorder.start();
    expect(source.active, isFalse);
    final recording = await recorder.stop();
    expect(recording.filename, 'manual.wav');
    expect(source.active, isTrue);
    manual.failStart = true;
    await expectLater(recorder.start(), throwsStateError);
    expect(source.active, isTrue, reason: '普通录音启动失败仍须恢复监听');
    manual.failStart = false;
    await recorder.start();
    await controller.stop();
    await recorder.cancel();
    expect(source.active, isFalse);
    await recorder.dispose();
  });

  test('未说指令时有界等待返回监听，长指令最多录制 60 秒', () async {
    await controller.setEnabled(true);
    // 无须模拟墙上时钟，录制时长按实际 PCM 帧计数。
    controller.phase = VoiceActivationPhase.recording;
    source.feed(silence(405));
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(uploads, isEmpty);
    controller.phase = VoiceActivationPhase.recording;
    final tone = phrase().first;
    source.feed(List.filled(3005, tone));
    await flush();
    expect(uploads, hasLength(1));
    expect(uploads.single.bytes.length, lessThanOrEqualTo(44 + 3000 * 640));
  });

  test('离开前台释放麦克风，禁止后台录制，回来后必须手动开启', () async {
    await controller.setEnabled(true);
    expect(source.active, isTrue);
    await controller.setForeground(false);
    expect(source.active, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.foreground, isFalse);
    await controller.enroll();
    await controller.setEnabled(true);
    expect(source.starts, 1);
    await controller.setForeground(true);
    expect(controller.phase, VoiceActivationPhase.off);
    expect(source.starts, 1);
    await controller.setEnabled(true);
    expect(source.active, isTrue);
    expect(source.starts, 2);
  });

  test('打开麦克风途中离开前台，不会因迟到的设备返回继续采集', () async {
    source.startBarrier = Completer<void>();
    final opening = controller.enroll();
    await flush();
    expect(source.starts, 1);
    final leaving = controller.setForeground(false);
    source.startBarrier!.complete();
    await Future.wait([opening, leaving]);
    expect(source.active, isFalse);
    expect(controller.phase, VoiceActivationPhase.off);
    expect(saved, templatesJson());
  });

  test('转写途中切后台丢弃迟到结果，回前台不恢复上传或监听', () async {
    transcription = Completer<String>();
    await wake();
    source.feed(phrase());
    source.feed(silence(65));
    expect(controller.phase, VoiceActivationPhase.transcribing);
    await controller.setForeground(false);
    transcription!.complete('后台到达的结果');
    await flush();
    await controller.setForeground(true);
    expect(controller.transcript, isNull);
    expect(controller.canRetry, isFalse);
    expect(controller.phase, VoiceActivationPhase.off);
    expect(source.active, isFalse);
    expect(uploads, hasLength(1));
  });

  test('普通录音结束时若已切后台，不重开唤醒设备', () async {
    await controller.setEnabled(true);
    final recorder = WakeAwareVoiceRecorder(
      _ManualRecorder(source),
      () => controller,
    );
    await recorder.start();
    await controller.setForeground(false);
    await recorder.stop();
    expect(source.active, isFalse);
    expect(source.starts, 1);
    await recorder.dispose();
  });

  test('快捷入口不喊唤醒词也能录指令、转写并等待草稿消费', () async {
    await controller.initialize();
    await controller.startVoiceCommand();
    expect(wakes, 0, reason: '快捷入口不能走唤醒词路径');
    expect(source.active, isTrue);
    expect(controller.phase, VoiceActivationPhase.recording);
    expect(controller.status, contains('正在录制语音指令'));
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    expect(uploads, hasLength(1));
    expect(controller.phase, VoiceActivationPhase.review);
    expect(controller.transcript, '识别出的指令');
    expect(controller.enabled, isFalse, reason: '快捷入口不隐式开启监听');
    controller.acknowledgeTranscript(controller.transcriptRevision);
    await flush();
    expect(controller.phase, VoiceActivationPhase.off);
    expect(source.active, isFalse, reason: '完成指令后必须释放麦克风');
  });

  test('快捷入口无有效语音时释放设备并使用指令提示', () async {
    await controller.initialize();
    await controller.startVoiceCommand();
    source.feed(silence(400));
    await flush();
    expect(controller.phase, VoiceActivationPhase.off);
    expect(controller.error, '未听到完整指令，请重新开始语音输入');
    expect(source.active, isFalse);
    expect(wakes, 0);
  });

  test('开麦途中点快捷入口不被丢弃，最终按指令录音', () async {
    await controller.initialize();
    // 回前台自动恢复监听正在等设备返回：此时 phase == starting。
    source.startBarrier = Completer<void>();
    final enabling = controller.setEnabled(true);
    await flush();
    expect(controller.phase, VoiceActivationPhase.starting);
    final command = controller.startVoiceCommand();
    await flush();
    source.startBarrier!.complete();
    await Future.wait([enabling, command]);
    await flush();
    expect(
      controller.phase,
      VoiceActivationPhase.recording,
      reason: '快捷入口必须能插队，否则用户点了没反应',
    );
    expect(source.active, isTrue);
    // 旧会话必须已交还设备：只留一个订阅，指令照旧能录完并上传一次。
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    expect(uploads, hasLength(1));
    expect(controller.transcript, '识别出的指令');
  });

  test('已在录音、非前台或模板正在编辑时快捷入口不重开麦克风', () async {
    await controller.initialize();
    await controller.startVoiceCommand();
    final starts = source.starts;
    await controller.startVoiceCommand();
    expect(source.starts, starts, reason: '忙时不能叠加第二个采集会话');
    await controller.setForeground(false);
    await controller.startVoiceCommand();
    expect(source.active, isFalse);
    expect(source.starts, starts);
    await controller.setForeground(true);
    await controller.startVoiceCommand();
    expect(source.starts, starts + 1);
  });

  test('回前台自动恢复监听需显式偏好，默认关闭', () async {
    await controller.setEnabled(true);
    await controller.setForeground(false);
    expect(controller.enabled, isFalse);
    await controller.setForeground(true);
    await flush();
    expect(controller.enabled, isFalse, reason: '未开偏好时不能自动开麦');
    expect(source.active, isFalse);
  });

  test('开启偏好后回前台自动恢复监听，并持久化选择', () async {
    final savedPrefs = <bool>[];
    controller.dispose();
    await flush();
    source = FakePcmSource();
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => saved,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {
        wakes++;
      },
      loadAutoResume: () async => true,
      saveAutoResume: (value) async {
        savedPrefs.add(value);
      },
    );
    await controller.initialize();
    expect(controller.resumeOnForeground, isTrue, reason: '偏好必须从存储加载');
    await controller.setEnabled(true);
    await controller.setForeground(false);
    expect(controller.enabled, isFalse);
    expect(source.active, isFalse);
    await controller.setForeground(true);
    await flush();
    expect(controller.enabled, isTrue);
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(source.active, isTrue);
    await controller.setResumeOnForeground(false);
    expect(savedPrefs, [false]);
    await controller.setForeground(false);
    await controller.setForeground(true);
    await flush();
    expect(controller.enabled, isFalse, reason: '关掉偏好后不能再自动开麦');
  });

  test('模板不足时即使偏好开启也不在回前台自动开麦', () async {
    controller.dispose();
    await flush();
    source = FakePcmSource();
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => jsonEncode([
        WakeWordTemplate(
          List.generate(30, (_) => [1.0, ...List.filled(12, 0.0)]),
        ).toJson(),
      ]),
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
      loadAutoResume: () async => true,
      saveAutoResume: (_) async {},
    );
    await controller.initialize();
    expect(controller.templates, hasLength(1));
    await controller.setForeground(false);
    await controller.setForeground(true);
    await flush();
    expect(controller.enabled, isFalse);
    expect(source.starts, 0);
  });

  test('流中断清理状态；损坏模板不打开麦克风', () async {
    await controller.setEnabled(true);
    source.stream!.addError(StateError('device disconnected'));
    await flush();
    expect(controller.enabled, isFalse);
    expect(controller.phase, VoiceActivationPhase.error);
    expect(source.active, isFalse);
    controller.dispose();
    source = FakePcmSource();
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => '{broken',
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      onWake: () async {},
    );
    await controller.initialize();
    expect(controller.error, isNotNull);
    await controller.setEnabled(true);
    expect(source.starts, 0);
  });

  /// 在途转写：装配层注入可取消版回调时，控制器必须真的发出取消信号。
  VoiceActivationController cancellableController(
    List<CancelSignal> signals,
    Completer<String> pending,
  ) {
    controller.dispose();
    source = FakePcmSource();
    final next = VoiceActivationController(
      source: source,
      loadTemplates: () async => saved,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      transcribeCancellable: (recording, signal) {
        signals.add(signal);
        return pending.future;
      },
      onWake: () async {
        wakes++;
      },
    );
    return next;
  }

  Future<void> startTranscribing() async {
    await wake();
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    expect(controller.phase, VoiceActivationPhase.transcribing);
  }

  test('暂停连续听写会取消接管中的 ASR，恢复后不消费旧结果', () async {
    final signals = <CancelSignal>[];
    final pending = Completer<String>();
    controller = cancellableController(signals, pending);
    await controller.initialize();
    await startTranscribing();
    await controller.startContinuousListening();
    await controller.pauseContinuous();
    expect(signals.single.isCancelled, isTrue);
    expect(controller.phase, VoiceActivationPhase.paused);
    expect(source.active, isFalse);

    await controller.resumeContinuous();
    pending.complete('发送');
    await flush();
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.transcript, isNull);
    await controller.retryTranscription();
    expect(signals, hasLength(1), reason: '暂停丢弃的录音不能再被重试');
  });

  test('停止采集取消在途转写，迟到结果不生效', () async {
    final signals = <CancelSignal>[];
    final pending = Completer<String>();
    controller = cancellableController(signals, pending);
    await controller.initialize();
    await startTranscribing();
    expect(signals, hasLength(1));

    await controller.setForeground(false);
    expect(signals.single.isCancelled, isTrue, reason: '切后台必须中止请求');
    expect(controller.phase, VoiceActivationPhase.off);
    expect(source.active, isFalse);

    // 迟到的转写不得回填草稿，也不得把相位拉回 review。
    pending.complete('迟到的转写');
    await flush();
    expect(controller.transcript, isNull);
    expect(controller.phase, VoiceActivationPhase.off);
  });

  test('设备被手动录音抢占同样取消在途转写', () async {
    final signals = <CancelSignal>[];
    final pending = Completer<String>();
    controller = cancellableController(signals, pending);
    await controller.initialize();
    await startTranscribing();

    await controller.pauseForManualRecording();
    expect(signals.single.isCancelled, isTrue);
    expect(controller.phase, VoiceActivationPhase.paused);
    pending.complete('迟到的转写');
    await flush();
    expect(controller.transcript, isNull);
  });

  test('转写失败保留可重试音频：不重开麦克风、可原地重试', () async {
    transcription = Completer<String>();
    await wake();
    source.feed(phrase());
    source.feed(silence(65));
    await flush();
    expect(controller.phase, VoiceActivationPhase.transcribing);
    expect(uploads, hasLength(1));

    transcription!.completeError(StateError('连接中断'));
    await flush();
    expect(controller.phase, VoiceActivationPhase.error);
    expect(controller.canRetry, isTrue);
    expect(controller.error, contains('重试'), reason: '失败要说明可重试');

    // 重试复用已保留的有界音频，不重新录音。
    transcription = null;
    await controller.retryTranscription();
    await flush();
    expect(controller.phase, VoiceActivationPhase.review);
    expect(controller.transcript, '识别出的指令');
    expect(source.starts, 1, reason: '重试不得重开麦克风');
    expect(uploads, hasLength(2));
  });
}
