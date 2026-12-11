import 'dart:math' as math;

import 'package:spb_domain/spb_domain.dart';
import 'package:test/test.dart';

List<List<double>> phrase(
  WakeWordMfcc mfcc, {
  int stretch = 1,
  double gain = 1,
  bool reverse = false,
}) {
  final frequencies = [260.0, 1100.0, 480.0, 2100.0, 720.0];
  return [
    for (final frequency in reverse ? frequencies.reversed : frequencies)
      for (var frame = 0; frame < 10 * stretch; frame++)
        mfcc.extract(
          List.generate(WakeWordMfcc.frameSamples, (i) {
            final t =
                (frame * WakeWordMfcc.frameSamples + i) /
                WakeWordMfcc.sampleRate;
            return gain *
                (0.2 * math.sin(2 * math.pi * frequency * t) +
                    0.08 * math.sin(2 * math.pi * frequency * 1.8 * t));
          }),
        ),
  ];
}

void main() {
  test('MFCC 音量缩放后保持相同频谱，静音有限值', () {
    final mfcc = WakeWordMfcc();
    final original = phrase(mfcc);
    final quiet = phrase(mfcc, gain: 0.25);
    for (var frame = 0; frame < original.length; frame++) {
      var cosine = 0.0;
      for (var c = 0; c < WakeWordMfcc.dimensions; c++) {
        cosine += original[frame][c] * quiet[frame][c];
      }
      expect(cosine, closeTo(1, 1e-8));
    }
    expect(mfcc.extract(List.filled(320, 0)).every((v) => v.isFinite), isTrue);
  });

  test('DTW 从背景音后找出变速模板；反序短语不命中', () {
    final mfcc = WakeWordMfcc();
    final template = WakeWordTemplate(phrase(mfcc));
    final matcher = WakeWordMatcher([template]);
    final background = mfcc.extract(
      List.generate(320, (i) => 0.1 * math.sin(i * 0.9)),
    );
    for (var i = 0; i < 100; i++) {
      expect(matcher.add(background, threshold: 0.015), isNull);
    }
    matcher.reset();
    final stretched = <List<double>>[];
    for (var i = 0; i < template.frames.length; i++) {
      stretched.add(template.frames[i]);
      if (i % 3 == 0) stretched.add(template.frames[i]);
    }
    expect(
      stretched
          .map((f) => matcher.add(f, threshold: 0.015))
          .whereType<WakeWordMatch>(),
      isNotEmpty,
    );
    matcher.reset();
    expect(
      phrase(
        mfcc,
        reverse: true,
      ).map((f) => matcher.add(f, threshold: 0.015)).whereType<WakeWordMatch>(),
      isEmpty,
    );
  });

  test('短模板每一帧的终点均可命中，距离即使未过阈值也可诊断', () {
    final mfcc = WakeWordMfcc();
    final frames = List.generate(20, (frame) {
      final frequency = 200 + 3300 * frame / 20;
      return mfcc.extract(
        List.generate(
          320,
          (i) =>
              .2 *
              math.sin(2 * math.pi * frequency * (frame * 320 + i) / 16000),
        ),
      );
    });
    final matcher = WakeWordMatcher([WakeWordTemplate(frames)]);
    final quiet = mfcc.extract(List.filled(320, 0));
    for (var offset = 0; offset < 5; offset++) {
      matcher.reset();
      expect(matcher.lastDistance, double.infinity);
      for (var i = 0; i < offset; i++) {
        matcher.add(quiet, threshold: 1e-10);
      }
      WakeWordMatch? last;
      for (final frame in frames) {
        last = matcher.add(frame, threshold: 1e-10);
      }
      expect(last, isNotNull, reason: '终点不能受 100 ms 取样栅格限制');
      expect(last!.endFrame, 20 + offset);
      expect(matcher.lastDistance, closeTo(0, 1e-10));
      expect(matcher.add(quiet, threshold: -1), isNull);
      expect(matcher.lastDistance.isFinite, isTrue);
    }
  });

  test('重置后旧模板匹配状态不触发；模板 JSON 拒绝损坏与未知版本', () {
    final template = WakeWordTemplate(phrase(WakeWordMfcc()));
    final restored = WakeWordTemplate.fromJson(template.toJson());
    expect(restored.frames, template.frames);
    expect(
      () =>
          WakeWordTemplate.fromJson({'version': 2, 'frames': template.frames}),
      throwsFormatException,
    );
    expect(
      () => WakeWordTemplate(
        List.generate(20, (_) => List.filled(13, double.nan)),
      ),
      throwsFormatException,
    );
    final matcher = WakeWordMatcher([template]);
    for (final f in template.frames.take(40)) {
      matcher.add(f, threshold: 0.015);
    }
    matcher.reset();
    for (final f in template.frames.skip(40)) {
      expect(matcher.add(f, threshold: 0.015), isNull);
    }
  });
}
