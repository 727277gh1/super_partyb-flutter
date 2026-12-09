import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

import 'voice_activation_test.dart' as f;

class _Detector implements FixedWakeDetector {
  final result = Completer<bool>();
  var closes = 0;

  @override
  Future<bool> detect(Uint8List pcm) => result.future;
  @override
  void close() => closes++;
}

void main() {
  late f.FakePcmSource source;
  late _Detector detector;
  late VoiceActivationController controller;
  final uploads = <VoiceRecording>[];
  var wakes = 0;
  var opens = 0;

  VoiceActivationController create({
    String? templates,
    Future<FixedWakeDetector> Function()? open,
    bool preferFixed = false,
  }) => VoiceActivationController(
    source: source,
    loadTemplates: () async => templates,
    saveTemplates: (_) async {},
    openFixedWakeDetector:
        open ??
        () async {
          opens++;
          return detector;
        },
    loadFixedWakePreference: () async => preferFixed,
    transcribe: (recording) async {
      uploads.add(recording);
      return '记一下明天的会议';
    },
    onWake: () async {
      wakes++;
    },
  );

  setUp(() {
    source = f.FakePcmSource();
    detector = _Detector();
    wakes = opens = 0;
    uploads.clear();
  });
  tearDown(() => controller.dispose());

  test('免注册唤醒，推理中的正文按原顺序并入免手页，麦克风只打开一次', () async {
    controller = create();
    await controller.setEnabled(true);
    expect(controller.usesFixedWake, isTrue);
    final frames = f.phrase();
    source.feed(frames.take(16).toList(), oddChunks: true);
    expect(uploads, isEmpty);
    detector.result.complete(true);
    await f.flush();
    expect(wakes, 1);
    await controller.startContinuousListening();
    source.feed(frames.skip(16).toList());
    await controller.finishRecording();
    expect(
      uploads.single.bytes.sublist(44),
      orderedEquals(frames.expand((f) => f)),
    );
    expect(source.starts, 1);
    expect(detector.closes, 1);
  });

  test('后台收回在途检测，旧命中不会打开页面或上传', () async {
    controller = create();
    await controller.setEnabled(true);
    source.feed(f.phrase().take(8).toList());
    await controller.setForeground(false);
    detector.result.complete(true);
    await f.flush();
    expect(wakes, 0);
    expect(uploads, isEmpty);
    expect(source.active, isFalse);
    expect(detector.closes, 1);
  });

  test('准备模型期间关闭监听会释放迟到的检测器，麦克风不开启', () async {
    final starting = Completer<FixedWakeDetector>();
    controller = create(open: () => starting.future);
    final enabling = controller.setEnabled(true);
    await f.flush();
    final stopping = controller.stop();
    starting.complete(detector);
    await Future.wait([enabling, stopping]);
    expect(detector.closes, 1);
    expect(source.starts, 0);
  });

  test('已注册的模板默认沿用，可显式切换固定词并保留模板', () async {
    controller = create(templates: f.templatesJson());
    await controller.setEnabled(true);
    expect(opens, 0);
    source.feed(f.phrase());
    expect(wakes, 1);
    await controller.stop();
    await controller.setFixedWakePreference(true);
    await controller.setEnabled(true);
    expect(opens, 1);
    expect(controller.templates, hasLength(3));
  });

  test('损坏的已有档案不会被当作首次安装而开启固定词', () async {
    controller = create(templates: '{');
    await controller.setEnabled(true);
    expect(opens, 0);
    expect(source.starts, 0);
    expect(controller.error, contains('模板'));
    await controller.clearTemplates();
    await controller.setEnabled(true);
    expect(opens, 1);
  });

  test('模型初始化失败可重试，不开启麦克风', () async {
    controller = create(
      open: () async {
        if (opens++ == 0) throw StateError('无法准备模型');
        return detector;
      },
    );
    await controller.setEnabled(true);
    expect(controller.phase, VoiceActivationPhase.error);
    expect(controller.error, contains('唤醒模型'));
    expect(source.starts, 0);
    await controller.setEnabled(true);
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(source.starts, 1);
  });
}
