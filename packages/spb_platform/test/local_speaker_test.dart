import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/src/local_speaker.dart';
import 'package:spb_platform/src/speech_record_config.dart';

Uint8List _frame({required int value}) {
  final bytes = Uint8List(640);
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i < 320; i++) {
    data.setInt16(i * 2, value, Endian.little);
  }
  return bytes;
}

List<double> _vector() => List<double>.filled(192, 0.0)..[0] = 1.0;

class _FakeSpeakerWorker implements SpeakerWorkerHandle {
  _FakeSpeakerWorker(this._onExtract);

  final Future<List<double>> Function(Uint8List pcm) _onExtract;
  int closes = 0;

  @override
  Future<List<double>> extract(Uint8List pcm) => _onExtract(pcm);

  @override
  void close() => closes++;
}

void main() {
  test('声纹提取只裁掉首尾静音，保留一帧上下文', () {
    final pcm = Uint8List.fromList([
      ..._frame(value: 0),
      ..._frame(value: 0),
      ..._frame(value: 3000),
      ..._frame(value: 6000),
      ..._frame(value: 0),
      ..._frame(value: 0),
    ]);

    final segment = prepareSpeakerPcm(pcm);

    expect(segment.duration, const Duration(milliseconds: 80));
    expect(segment.voicedDuration, const Duration(milliseconds: 40));
    expect(segment.pcm.length, 640 * 4);
    expect(segment.pcm, orderedEquals(pcm.sublist(640, 640 * 5)));
    expect(pcm.length, 640 * 6, reason: '原始录音不应被裁剪');
  });

  test('分档使用累计有声时长，不把内部停顿算入声纹时长', () {
    final pcm = Uint8List.fromList([
      for (var i = 0; i < 50; i++) ..._frame(value: 3000),
      for (var i = 0; i < 60; i++) ..._frame(value: 0),
      for (var i = 0; i < 50; i++) ..._frame(value: 3000),
    ]);

    final segment = prepareSpeakerPcm(pcm);

    expect(segment.duration, const Duration(milliseconds: 3200));
    expect(segment.voicedDuration, const Duration(seconds: 2));
    expect(
      speakerVerificationThresholdForDuration(segment.voicedDuration),
      0.60,
    );
    expect(
      speakerVerificationThresholdForDuration(segment.duration),
      0.72,
      reason: '证明当前阈值按有声时长而不是含停顿的片段跨度选择',
    );
  });

  test('全静音不产生声纹输入', () {
    final segment = prepareSpeakerPcm(Uint8List(640 * 5));

    expect(segment.pcm, isEmpty);
    expect(segment.duration, Duration.zero);
    expect(segment.voicedDuration, Duration.zero);
  });

  test('声纹阈值按有效语音时长分档', () {
    expect(
      speakerVerificationThresholdForDuration(
        const Duration(milliseconds: 999),
      ),
      0.45,
    );
    expect(
      speakerVerificationThresholdForDuration(const Duration(seconds: 1)),
      0.60,
    );
    expect(
      speakerVerificationThresholdForDuration(
        const Duration(milliseconds: 2999),
      ),
      0.60,
    );
    expect(
      speakerVerificationThresholdForDuration(const Duration(seconds: 3)),
      0.72,
    );
  });

  test('声纹结果摘要只输出数值与状态', () {
    expect(
      const SpeakerMatchResult(
        matched: true,
        similarity: 0.732,
        threshold: 0.6,
        voicedDuration: Duration(milliseconds: 1800),
      ).summary,
      '相似度 0.732 ≥ 阈值 0.600（有声 1.8 秒）通过',
    );
    expect(
      const SpeakerMatchResult(
        matched: false,
        similarity: 0.412,
        threshold: 0.72,
        voicedDuration: Duration(milliseconds: 3200),
      ).summary,
      '相似度 0.412 < 阈值 0.720（有声 3.2 秒）拒绝',
    );
    expect(
      const SpeakerMatchResult(matched: false, failure: '声纹提取失败').summary,
      '未匹配（声纹提取失败）',
    );
  });

  test('注册自检：同一说话人高分，自然句离群时标记偏低', () {
    final e0 = List<double>.filled(192, 0.0)..[0] = 1.0;
    final e1 = List<double>.filled(192, 0.0)..[1] = 1.0;
    final ok = buildSpeakerEnrollmentCheck(
      wakeVectors: [e0, e0, e0],
      naturalVector: e0,
      reference: e0,
    );
    expect(ok.naturalToWake, closeTo(1.0, 1e-9));
    expect(ok.minWakeSimilarity, closeTo(1.0, 1e-9));
    expect(ok.minToReference, closeTo(1.0, 1e-9));
    expect(ok.low, isFalse);
    expect(ok.summary, contains('正常'));

    final refMix = unitSpeakerVector(
      List.generate(192, (i) => i == 0 || i == 1 ? 1.0 : 0.0),
    );
    final bad = buildSpeakerEnrollmentCheck(
      wakeVectors: [e0, e0, e0],
      naturalVector: e1,
      reference: refMix,
    );
    expect(bad.naturalToWake, closeTo(0.0, 1e-9));
    expect(bad.minWakeSimilarity, closeTo(1.0, 1e-9));
    expect(bad.minToReference, closeTo(0.70710678, 1e-6));
    expect(bad.low, isTrue);
    expect(bad.summary, contains('偏低'));
  });

  test('注册采集与自检可序列化往返，旧版字段缺失返回 null', () {
    final at = DateTime.utc(2026, 1, 2, 3, 4, 5);
    final capture = SpeakerCaptureInfo(
      version: speakerCaptureVersion,
      enrolledAt: at,
      inputDevice: 'Wired headset',
      aecStatus: AecStatus.reported,
    );
    final roundTrip = SpeakerCaptureInfo.fromJson(capture.toJson())!;
    expect(roundTrip.version, speakerCaptureVersion);
    expect(roundTrip.enrolledAt, at);
    expect(roundTrip.inputDevice, 'Wired headset');
    expect(roundTrip.aecStatus, AecStatus.reported);
    expect(SpeakerCaptureInfo.fromJson(null), isNull);
    expect(SpeakerCaptureInfo.fromJson({'version': 1}), isNull);

    const check = SpeakerEnrollmentCheck(
      naturalToWake: 0.7,
      minWakeSimilarity: 0.8,
      minToReference: 0.6,
    );
    final checkRoundTrip = SpeakerEnrollmentCheck.fromJson(check.toJson())!;
    expect(checkRoundTrip.naturalToWake, 0.7);
    expect(checkRoundTrip.minWakeSimilarity, 0.8);
    expect(checkRoundTrip.minToReference, 0.6);
    expect(SpeakerEnrollmentCheck.fromJson(null), isNull);
  });

  test('常驻声纹 worker 只启动一次并串行复用', () async {
    var starts = 0;
    var concurrent = 0;
    var peak = 0;
    final lengths = <int>[];
    final gate = Completer<void>();
    final pool = SpeakerWorkerPool(() async {
      starts++;
      return _FakeSpeakerWorker((pcm) async {
        concurrent++;
        if (concurrent > peak) peak = concurrent;
        lengths.add(pcm.length);
        if (pcm.length == 640) await gate.future;
        concurrent--;
        return _vector();
      });
    });
    addTearDown(pool.close);

    final first = pool.extract(Uint8List(640));
    final second = pool.extract(Uint8List(1280));
    gate.complete();
    expect((await first).length, 192);
    expect((await second).length, 192);
    expect(starts, 1, reason: '多次提取复用同一个常驻模型');
    expect(peak, 1, reason: '同一常驻 worker 串行处理请求');
    expect(lengths, [640, 1280]);
  });

  test('单段音频不合格不重建常驻声纹模型', () async {
    var starts = 0;
    final pool = SpeakerWorkerPool(() async {
      starts++;
      return _FakeSpeakerWorker((pcm) async {
        if (pcm.isEmpty) throw const FormatException();
        return _vector();
      });
    });
    addTearDown(pool.close);

    await expectLater(pool.extract(Uint8List(0)), throwsFormatException);
    expect((await pool.extract(Uint8List(640))).length, 192);
    expect(starts, 1, reason: '格式失败只拒绝本次，不重新加载模型');
  });

  test('声纹 worker 失效后销毁并在下一次请求重建', () async {
    var starts = 0;
    var fail = true;
    final workers = <_FakeSpeakerWorker>[];
    final pool = SpeakerWorkerPool(() async {
      starts++;
      final worker = _FakeSpeakerWorker((_) async {
        if (fail) throw StateError('推理线程退出');
        return _vector();
      });
      workers.add(worker);
      return worker;
    });
    addTearDown(pool.close);

    await expectLater(pool.extract(Uint8List(640)), throwsStateError);
    expect(workers.single.closes, 1);
    fail = false;
    expect((await pool.extract(Uint8List(640))).length, 192);
    expect(starts, 2, reason: '失效 worker 不缓存，下一次重新启动');
    expect(workers.length, 2);
  });

  test('声纹 worker 启动失败不缓存，下一次可重试', () async {
    var starts = 0;
    final pool = SpeakerWorkerPool(() async {
      starts++;
      if (starts == 1) throw StateError('模型不可用');
      return _FakeSpeakerWorker((_) async => _vector());
    });
    addTearDown(pool.close);

    await expectLater(pool.extract(Uint8List(640)), throwsStateError);
    expect((await pool.extract(Uint8List(640))).length, 192);
    expect(starts, 2);
  });

  test('LocalSpeakerExtractor.extract 复用同一个常驻 worker', () async {
    var starts = 0;
    final pool = SpeakerWorkerPool(() async {
      starts++;
      return _FakeSpeakerWorker((_) async => _vector());
    });
    LocalSpeakerExtractor.debugPool = pool;
    addTearDown(() {
      pool.close();
      LocalSpeakerExtractor.debugPool = null;
    });

    expect((await LocalSpeakerExtractor.extract(Uint8List(640))).length, 192);
    expect((await LocalSpeakerExtractor.extract(Uint8List(1280))).length, 192);
    expect(starts, 1);
  });
}
