import 'speech_record_config.dart';

/// 仅包含本地状态和数值，不包含音频、模板特征、转写或账号信息。
class VoiceActivationDiagnostics {
  const VoiceActivationDiagnostics({
    this.phase = 'off',
    this.enabled = false,
    this.foreground = true,
    this.templateCount = 0,
    this.fixedWake = false,
    this.threshold = 0.06,
    this.packets = 0,
    this.emptyPackets = 0,
    this.validFrames = 0,
    this.zeroFrames = 0,
    this.rms = 0,
    this.noiseFloor = 0.002,
    this.energyThreshold = 0.002,
    this.speech = false,
    this.distance,
    this.bestDistance,
    this.candidateHits = 0,
    this.wakes = 0,
    this.lastFrameAgeMs,
    this.reason = '监听未开启',
    this.lastAecStatus,
    this.events = const [],
  });

  final String phase;
  final bool enabled;
  final bool foreground;
  final int templateCount;
  final bool fixedWake;
  final double threshold;
  final int packets;
  final int emptyPackets;
  final int validFrames;
  final int zeroFrames;
  final double rms;
  final double noiseFloor;
  final double energyThreshold;
  final bool speech;
  final double? distance;
  final double? bestDistance;
  final int candidateHits;
  final int wakes;
  final int? lastFrameAgeMs;
  final String reason;
  final AecStatus? lastAecStatus;
  final List<String> events;

  static String score(double? value) => value?.toStringAsFixed(4) ?? '尚无有效路径';

  String get report => [
    '语音唤醒诊断 v1（仅状态与数值）',
    '状态：$phase；监听开关：$enabled；前台：$foreground',
    if (fixedWake)
      '唤醒方式：固定词（本地关键词检测）'
    else
      '模板：$templateCount；DTW 阈值：${threshold.toStringAsFixed(3)}',
    if (lastAecStatus case final status?) '最近一次采集的回声消除：${status.label}（效果需实测）',
    '音频包：$packets；空包：$emptyPackets',
    '有效帧：$validFrames；全零帧：$zeroFrames（每帧 20 ms）',
    '最近有效帧：${lastFrameAgeMs == null ? '尚未收到' : '$lastFrameAgeMs ms 前'}',
    'RMS：${rms.toStringAsFixed(5)}；噪声估计：${noiseFloor.toStringAsFixed(5)}',
    '能量门槛：${energyThreshold.toStringAsFixed(5)}；有声：$speech',
    if (!fixedWake) '当前 DTW 距离：${score(distance)}；本次最佳：${score(bestDistance)}',
    if (fixedWake) '本次唤醒：$wakes' else '连续候选：$candidateHits；本次唤醒：$wakes',
    '判定：$reason',
    if (events.isNotEmpty) '最近事件：\n${events.join('\n')}',
  ].join('\n');
}
