import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

Uint8List _frame({required int value}) {
  final bytes = Uint8List(640);
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i < 320; i++) {
    data.setInt16(i * 2, value, Endian.little);
  }
  return bytes;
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
}
