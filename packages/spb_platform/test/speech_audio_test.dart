import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/src/speech_audio.dart';

Uint8List _pcm(int lead, int voice, int tail, {int amplitude = 400}) {
  final pcm = Uint8List((lead + voice + tail) * 640);
  final data = ByteData.sublistView(pcm);
  for (var i = lead * 320; i < (lead + voice) * 320; i++) {
    data.setInt16(
      i * 2,
      (amplitude * math.sin(i * math.pi / 10)).round(),
      Endian.little,
    );
  }
  return pcm;
}

Uint8List _wav(Uint8List pcm, {bool extraChunks = false}) {
  final header = BytesBuilder();
  void tag(String tag) => header.add(tag.codeUnits);
  void u32(int value) => header.add(
    (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List(),
  );
  void u16(int value) => header.add(
    (ByteData(2)..setUint16(0, value, Endian.little)).buffer.asUint8List(),
  );
  tag('RIFF');
  u32(0);
  tag('WAVE');
  if (extraChunks) {
    tag('JUNK');
    u32(3);
    header.add([1, 2, 3, 0]);
  }
  tag('fmt ');
  u32(16);
  u16(1);
  u16(1);
  u32(16000);
  u32(32000);
  u16(2);
  u16(16);
  tag('data');
  u32(pcm.length);
  header.add(pcm);
  if (extraChunks) {
    tag('LIST');
    u32(2);
    header.add([42, 43]);
  }
  final wav = header.takeBytes();
  ByteData.sublistView(wav).setUint32(4, wav.length - 8, Endian.little);
  return wav;
}

void main() {
  test('首尾各保留 200ms，上下文和有声样本逐字节一致', () {
    final pcm = _pcm(50, 30, 50);
    final trimmed = trimSpeechPcm16(pcm);
    expect(trimmed, orderedEquals(pcm.sublist(40 * 640, 90 * 640)));
  });

  test('轻声、短音节和内部停顿保留；全静音不猜测有声', () {
    final quiet = _pcm(30, 3, 30, amplitude: 30);
    expect(
      trimSpeechPcm16(quiet),
      orderedEquals(quiet.sublist(20 * 640, 43 * 640)),
    );
    final pause = Uint8List.fromList([..._pcm(0, 10, 20), ..._pcm(0, 10, 0)]);
    expect(trimSpeechPcm16(pause), orderedEquals(pause));
    final silence = Uint8List(6400);
    expect(trimSpeechPcm16(silence), same(silence));
  });

  for (final extra in [false, true]) {
    test('WAV 重写长度并保留附加 chunk（extra=$extra）', () {
      final pcm = _pcm(40, 20, 40);
      final wav = _wav(pcm, extraChunks: extra);
      final trimmed = trimSpeechWav(wav);
      final expected = _wav(
        Uint8List.fromList(pcm.sublist(30 * 640, 70 * 640)),
        extraChunks: extra,
      );
      expect(trimmed, orderedEquals(expected));
      expect(
        ByteData.sublistView(trimmed).getUint32(4, Endian.little),
        trimmed.length - 8,
      );
    });
  }

  test('未知编码、损坏 chunk、非法 RIFF 长度和无边缘静音原样返回', () {
    final valid = _wav(_pcm(0, 20, 0));
    expect(trimSpeechWav(valid), same(valid));
    final float = _wav(_pcm(20, 20, 20));
    ByteData.sublistView(float).setUint16(20, 3, Endian.little);
    expect(trimSpeechWav(float), same(float));
    final malformed = _wav(_pcm(20, 20, 20));
    ByteData.sublistView(malformed).setUint32(40, 0xffffffff, Endian.little);
    expect(trimSpeechWav(malformed), same(malformed));
    final wrongSize = _wav(_pcm(20, 20, 20));
    ByteData.sublistView(wrongSize).setUint32(4, 0, Endian.little);
    expect(trimSpeechWav(wrongSize), same(wrongSize));
    final unknown = Uint8List.fromList([1, 2, 3]);
    expect(trimSpeechWav(unknown), same(unknown));
  });
}
