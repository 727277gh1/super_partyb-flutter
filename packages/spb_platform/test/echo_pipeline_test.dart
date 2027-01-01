import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

/// 记录调用的假实现：把每帧加 1 并回写（便于断言「确实过了一遍」）。
class _FakeCanceller implements EchoCanceller {
  @override
  int get frameSamples => kEchoFrameSamples;

  @override
  int get version => 159000;

  final List<Int16List> reversed = [];
  final List<int> delays = [];
  int captures = 0;
  bool disposed = false;

  @override
  void reverse(Int16List frame) => reversed.add(Int16List.fromList(frame));

  @override
  void capture(Int16List frame, Int16List output, {required int delayMs}) {
    captures++;
    delays.add(delayMs);
    for (var i = 0; i < frame.length; i++) {
      output[i] = frame[i] + 1;
    }
  }

  bool referenceStarted = false;
  bool referenceStopped = false;

  @override
  bool startReferenceCapture() {
    referenceStarted = true;
    return true;
  }

  @override
  void stopReferenceCapture() => referenceStopped = true;

  @override
  int get referenceErrorCode => kEchoRefErrNoEndpoint;

  @override
  EchoDelayEstimate? delayEstimate() =>
      const EchoDelayEstimate(delayMs: 80, confidence: 0.9);

  @override
  void reset() {}

  @override
  void dispose() => disposed = true;
}

Uint8List _pcmBytes(List<int> samples) {
  final bytes = Uint8List(samples.length * 2);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < samples.length; i++) {
    view.setInt16(i * 2, samples[i], Endian.little);
  }
  return bytes;
}

List<int> _samplesOf(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  return [
    for (var i = 0; i < bytes.length ~/ 2; i++)
      view.getInt16(i * 2, Endian.little),
  ];
}

void main() {
  test('按 10 ms 重切帧、过一遍 AEC，字节数守恒', () async {
    final canceller = _FakeCanceller();
    // 3 帧 + 半帧（尾部不足一帧应被丢弃）。
    final samples = List.generate(kEchoFrameSamples * 3 + 80, (i) => i % 1000);
    final out = await echoCancelledPcmStream(
      Stream.value(_pcmBytes(samples)),
      canceller: canceller,
      delayMs: 80,
    ).toList();

    expect(canceller.captures, 3);
    expect(canceller.delays, [80, 80, 80]);
    expect(out.map((c) => c.length), [320, 320, 320]);
    final processed = out.expand(_samplesOf).toList();
    expect(processed.length, kEchoFrameSamples * 3);
    expect(processed.first, samples.first + 1);
    expect(processed.last, samples[kEchoFrameSamples * 3 - 1] + 1);
  });

  test('字节块任意切分都能重组（跨帧边界）', () async {
    final canceller = _FakeCanceller();
    final samples = List.generate(kEchoFrameSamples * 2, (i) => i % 500);
    final bytes = _pcmBytes(samples);
    // 按 100 字节切（与 320 字节帧不对齐）。
    final chunks = <Uint8List>[
      for (var i = 0; i < bytes.length; i += 100)
        Uint8List.sublistView(
          bytes,
          i,
          i + 100 > bytes.length ? bytes.length : i + 100,
        ),
    ];
    final out = await echoCancelledPcmStream(
      Stream.fromIterable(chunks),
      canceller: canceller,
    ).toList();

    expect(canceller.captures, 2);
    expect(out.expand(_samplesOf).toList(), [for (final s in samples) s + 1]);
  });

  test('参考信号帧喂进 reverse；错帧长的参考帧被丢弃且不打断采集', () async {
    final canceller = _FakeCanceller();
    final far = StreamController<Int16List>();
    final input = StreamController<Uint8List>();
    final collected = echoCancelledPcmStream(
      input.stream,
      canceller: canceller,
      farEnd: far.stream,
    ).toList();

    far.add(Int16List.fromList(List.filled(kEchoFrameSamples, 3)));
    far.add(Int16List.fromList(List.filled(kEchoFrameSamples + 1, 9)));
    far.add(Int16List.fromList(List.filled(kEchoFrameSamples, 5)));
    await Future<void>.delayed(Duration.zero);
    input.add(_pcmBytes(List.filled(kEchoFrameSamples, 7)));
    await input.close();
    await far.close();

    expect(await collected, hasLength(1));
    expect(canceller.reversed.map((f) => f.first), [3, 5]);
  });

  test('上游错误传播到输出流', () async {
    final canceller = _FakeCanceller();
    final source = StreamController<Uint8List>();
    final errors = <Object>[];
    final sub = echoCancelledPcmStream(
      source.stream,
      canceller: canceller,
    ).listen((_) {}, onError: errors.add);

    source.addError(StateError('设备断开'));
    await source.close();
    await sub.cancel();

    expect(errors, hasLength(1));
    expect(errors.single, isA<StateError>());
  });

  test('取消订阅会同时取消采集与参考信号两侧', () async {
    final canceller = _FakeCanceller();
    final source = StreamController<Uint8List>();
    final far = StreamController<Int16List>();
    final sub = echoCancelledPcmStream(
      source.stream,
      canceller: canceller,
      farEnd: far.stream,
    ).listen((_) {});
    await sub.cancel();

    expect(source.hasListener, isFalse);
    expect(far.hasListener, isFalse);
    await source.close();
    await far.close();
  });

  test('非 Windows 上 RecordPcmAudioSource 自动降级（拿不到 AEC 也不抛）', () async {
    // 这条守的是「装配不写 if (Platform.isWindows)」：Linux/macOS 构造即直通。
    final source = RecordPcmAudioSource();
    await source.dispose();
  });
}
