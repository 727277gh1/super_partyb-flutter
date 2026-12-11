import 'dart:math' as math;
import 'dart:typed_data';

/// 以 20ms RMS 帧保守裁剪 PCM16 单声道首尾静音；各留 200ms 上下文。
///
/// 门槛与采集端最低有声能量一致（约 -66dBFS），避免截掉轻声和词尾。
/// 不裁内部停顿；全静音保留原样，由 ASR 返回 no_speech。
Uint8List trimSpeechPcm16(Uint8List pcm, {int sampleRate = 16000}) {
  if (sampleRate <= 0 || pcm.length.isOdd) return pcm;
  final frameSamples = math.max(1, sampleRate ~/ 50);
  final samples = pcm.length ~/ 2;
  final view = ByteData.sublistView(pcm);
  int? first;
  var last = 0;
  const floor = 32768 * 0.0005;
  for (var start = 0; start < samples; start += frameSamples) {
    final end = math.min(start + frameSamples, samples);
    var energy = 0.0;
    for (var i = start; i < end; i++) {
      final value = view.getInt16(i * 2, Endian.little);
      energy += value * value;
    }
    if (energy / (end - start) >= floor * floor) {
      first ??= start;
      last = end;
    }
  }
  if (first == null) return pcm;
  final contextSamples = sampleRate ~/ 5;
  final start = math.max(0, first - contextSamples) * 2;
  final end = math.min(samples, last + contextSamples) * 2;
  if (start == 0 && end == pcm.length) return pcm;
  return Uint8List.sublistView(pcm, start, end);
}

/// 裁剪录音插件生成的 PCM16 单声道 WAV，并重写 RIFF / data 长度。
/// WAV 可能包含 JUNK、LIST 等 chunk，不能假定音频始终从第 44 字节开始。
/// 未知格式、畸形头或空结果原样保留，避免改变无法验证的编码。
Uint8List trimSpeechWav(Uint8List wav) {
  if (wav.length < 12) return wav;
  final view = ByteData.sublistView(wav);
  bool tag(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      if (wav[offset + i] != value.codeUnitAt(i)) return false;
    }
    return true;
  }

  if (!tag(0, 'RIFF') ||
      !tag(8, 'WAVE') ||
      view.getUint32(4, Endian.little) != wav.length - 8) {
    return wav;
  }
  int? sampleRate;
  int? dataOffset;
  var dataLength = 0;
  var offset = 12;
  while (offset + 8 <= wav.length) {
    final length = view.getUint32(offset + 4, Endian.little);
    final body = offset + 8;
    final next = body + length + (length & 1);
    if (next > wav.length) return wav;
    if (tag(offset, 'fmt ')) {
      if (sampleRate != null ||
          length < 16 ||
          view.getUint16(body, Endian.little) != 1 ||
          view.getUint16(body + 2, Endian.little) != 1 ||
          view.getUint16(body + 12, Endian.little) != 2 ||
          view.getUint16(body + 14, Endian.little) != 16) {
        return wav;
      }
      sampleRate = view.getUint32(body + 4, Endian.little);
      if (sampleRate < 8000 || sampleRate > 192000) return wav;
    } else if (tag(offset, 'data')) {
      if (dataOffset != null || length.isOdd) return wav;
      dataOffset = body;
      dataLength = length;
    }
    offset = next;
  }
  if (offset != wav.length || sampleRate == null || dataOffset == null) {
    return wav;
  }
  final pcm = Uint8List.sublistView(wav, dataOffset, dataOffset + dataLength);
  final trimmed = trimSpeechPcm16(pcm, sampleRate: sampleRate);
  if (trimmed.length == dataLength) return wav;
  final result = Uint8List(wav.length - dataLength + trimmed.length);
  result.setRange(0, dataOffset, wav);
  result.setRange(dataOffset, dataOffset + trimmed.length, trimmed);
  result.setRange(
    dataOffset + trimmed.length,
    result.length,
    wav,
    dataOffset + dataLength,
  );
  final header = ByteData.sublistView(result);
  header.setUint32(4, result.length - 8, Endian.little);
  header.setUint32(dataOffset - 4, trimmed.length, Endian.little);
  return result;
}
