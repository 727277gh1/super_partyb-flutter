import 'echo_canceller.dart';
import 'local_speaker.dart';
import 'pcm_audio_source.dart';
import 'speech_record_config.dart';

/// 仅包含本地状态和数值，不包含音频、模板特征、转写或账号信息。
class VoiceActivationDiagnostics {
  const VoiceActivationDiagnostics({
    this.phase = 'off',
    this.enabled = false,
    this.foreground = true,
    this.templateCount = 0,
    this.fixedWake = false,
    this.threshold = 0.25,
    this.packets = 0,
    this.emptyPackets = 0,
    this.validFrames = 0,
    this.zeroFrames = 0,
    this.rms = 0,
    this.captureMaxRms = 0,
    this.aboveThresholdFrames = 0,
    this.peak = 0,
    this.meanAbs = 0,
    this.recentMaxRms = 0,
    this.recentAverageRms = 0,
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
    this.echoDelayEstimate,
    this.echoRuntime,
    this.lastInputDevice,
    this.lastSpeakerMatch,
    this.speakerReferenceStale = false,
    this.speakerModelChanged = false,
    this.enrollmentCapture,
    this.enrollmentCheck,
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
  final double captureMaxRms;
  final int aboveThresholdFrames;
  final double peak;
  final double meanAbs;
  final double recentMaxRms;
  final double recentAverageRms;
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

  /// 实测 render→capture 延迟（AEC 参考与采集互相关）；没有 AEC 或样本不足时为 null。
  final EchoDelayEstimate? echoDelayEstimate;

  /// AEC 运行时状态；采集源不报告时为 null（例如测试里的假设备）。
  final EchoRuntimeState? echoRuntime;

  /// 最近一次采集选中的耳机麦克风名称；null 表示系统默认输入。
  final String? lastInputDevice;

  /// 最近一次声纹筛选结果（仅数值与状态）；未开启「优先听本人」或尚未筛过时为 null。
  final SpeakerMatchResult? lastSpeakerMatch;

  /// 当前声纹参考是否来自旧版采集处理（缺少采集版本或版本不一致）。
  final bool speakerReferenceStale;

  /// 本地声纹模型已更新：旧模型的声纹参考不再适用，需重新注册。
  final bool speakerModelChanged;

  /// 注册时的采集环境快照；旧版档案没有该信息。
  final SpeakerCaptureInfo? enrollmentCapture;

  /// 注册完成后的语音一致性自检；旧版档案没有该信息。
  final SpeakerEnrollmentCheck? enrollmentCheck;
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
    if (echoRuntime case final runtime?)
      runtime.available
          ? '桌面端回声消除：WebRTC APM 已启用（facade ${runtime.version}）；'
                '参考信号：${runtime.referenceSelfCapture ? 'WASAPI loopback 自抓' : '未抓到（无参考，等于透传；原因：${echoReferenceErrorLabel(runtime.referenceErrorCode)}）'}'
          : '桌面端回声消除：不可用（采集直通，退回时间闸与能量闸）',
    if (echoDelayEstimate case final estimate?)
      '实测播报→采集延迟：${estimate.delayMs} ms（互相关置信度 '
          '${estimate.confidence.toStringAsFixed(2)}）',
    if (lastInputDevice case final label?) '最近一次输入设备：$label（实际采集路由以系统为准）',
    if (speakerModelChanged) '声纹模型：已更新（$speakerModelId），旧声纹参考不再适用，建议重新注册',
    if (enrollmentCapture case final capture?)
      '注册声纹：采集版本 v${capture.version}'
          '${speakerReferenceStale ? '（当前为 v$speakerCaptureVersion，建议重新注册）' : ''}'
          '；注册时间：${capture.enrolledAt.toIso8601String()}',
    if (speakerReferenceStale && enrollmentCapture == null)
      '注册声纹：旧版未记录采集版本，建议在当前设备/路由重新注册',
    if (enrollmentCapture case final capture?)
      '注册采集：输入设备=${capture.inputDevice ?? '系统默认'}；'
          '回声消除=${capture.aecStatus?.label ?? '未记录'}',
    if (enrollmentCheck case final check?) '注册自检：${check.summary}',
    if (lastSpeakerMatch case final match?) '最近一次声纹：${match.summary}',
    '音频包：$packets；空包：$emptyPackets',
    '有效帧：$validFrames；全零帧：$zeroFrames（每帧 20 ms）',
    '最近有效帧：${lastFrameAgeMs == null ? '尚未收到' : '$lastFrameAgeMs ms 前'}',
    'RMS：${rms.toStringAsFixed(5)}；最近 1 秒最大 RMS：${recentMaxRms.toStringAsFixed(5)}；最近 1 秒平均 RMS：${recentAverageRms.toStringAsFixed(5)}',
    '本次最大 RMS：${captureMaxRms.toStringAsFixed(5)}；超过当时能量门槛：$aboveThresholdFrames 帧',
    '峰值：${peak.toStringAsFixed(5)}；平均绝对值：${meanAbs.toStringAsFixed(5)}；噪声估计：${noiseFloor.toStringAsFixed(5)}',
    '能量门槛：${energyThreshold.toStringAsFixed(5)}；有声：$speech',
    if (!fixedWake) '当前 DTW 距离：${score(distance)}；本次最佳：${score(bestDistance)}',
    if (fixedWake) '本次唤醒：$wakes' else '候选命中：$candidateHits；本次唤醒：$wakes',
    '判定：$reason',
    if (events.isNotEmpty) '最近事件：\n${events.join('\n')}',
  ].join('\n');
}
