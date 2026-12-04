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

String templatesJson() {
  final mfcc = WakeWordMfcc();
  final features = phrase().map((bytes) {
    final data = ByteData.sublistView(bytes);
    return mfcc.extract(
      List.generate(320, (i) => data.getInt16(i * 2, Endian.little) / 32768),
    );
  }).toList();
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
    // 模板末尾保持一小段同音，覆盖二次连续命中的确认窗口。
    source.feed(phrase().skip(40).toList());
    expect(wakes, 1);
    expect(controller.phase, VoiceActivationPhase.recording);
  }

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

  test('录制模板去掉首尾静音；持久化特征，原始音频不上传', () async {
    saved = null;
    await controller.enroll();
    source.feed(silence(15));
    source.feed(phrase(), oddChunks: true);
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
}
