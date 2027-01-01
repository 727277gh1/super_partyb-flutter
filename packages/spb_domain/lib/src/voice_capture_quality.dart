/// 一次语音采集的质量元数据（纯 Dart，采集端计算，页面只做提示）。
///
/// 只描述**可测的音频属性**：格式、时长、全零帧比例、削波比例和平均能量。
/// 不包含置信度、说话人结论或「是否本人」——低能量只能提示用户，不能据此
/// 丢弃录音或判定非本人；这些判断需要真实音频评测与独立声纹方案。
class VoiceCaptureQuality {
  const VoiceCaptureQuality({
    required this.durationMs,
    required this.zeroRatio,
    required this.clippedRatio,
    required this.meanRms,
    this.sampleRate = 16000,
    this.channels = 1,
    this.bitsPerSample = 16,
  });

  /// 采集格式：PCM16 小端、16 kHz、单声道（与服务端 ASR 一致）。
  final int sampleRate;
  final int channels;
  final int bitsPerSample;

  /// 本句有效采集时长（20 ms 帧计数）。
  final int durationMs;

  /// 全零帧占本句比例（0..1）。
  final double zeroRatio;

  /// 削波帧比例（帧内出现 |sample| >= 0.985，0..1）。
  final double clippedRatio;

  /// 帧 RMS 均值；仅用于提示音量和诊断，不是概率。
  final double meanRms;

  /// 平均能量偏低（< 0.01）。只是提示，不改变追加/失败语义。
  bool get lowEnergy => meanRms > 0 && meanRms < 0.01;

  /// 几乎全静音（> 90% 帧为全零）。
  bool get mostlySilent => zeroRatio > 0.9;

  /// 削波明显（> 10% 帧）。
  bool get heavilyClipped => clippedRatio > 0.1;
}
