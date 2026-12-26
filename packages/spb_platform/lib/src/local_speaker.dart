import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'speech_record_config.dart';

typedef SpeakerExtractor = Future<List<double>> Function(Uint8List pcm);

/// The PCM and timing used for speaker verification after removing only
/// clear leading and trailing silence. The original recording is unchanged.
class SpeakerPcmSegment {
  const SpeakerPcmSegment(this.pcm, this.duration, this.voicedDuration);

  final Uint8List pcm;

  /// Span of the returned PCM, including its context frames and internal pauses.
  final Duration duration;

  /// Time represented by RMS-active 20 ms frames; excludes pauses and context.
  final Duration voicedDuration;
}

/// Removes clear edge silence while retaining one frame of context on either
/// side. This is only for embedding extraction; the original recording still
/// goes to ASR unchanged.
SpeakerPcmSegment prepareSpeakerPcm(Uint8List pcm) {
  const frameBytes = 640; // 16 kHz, 20 ms, mono PCM16.
  final frameCount = pcm.length ~/ frameBytes;
  if (frameCount == 0) {
    return SpeakerPcmSegment(Uint8List(0), Duration.zero, Duration.zero);
  }

  final data = ByteData.sublistView(pcm);
  final rms = List<double>.generate(frameCount, (frame) {
    var energy = 0.0;
    for (var i = 0; i < frameBytes ~/ 2; i++) {
      final sample = data.getInt16(frame * frameBytes + i * 2, Endian.little);
      final normalized = sample / 32768.0;
      energy += normalized * normalized;
    }
    return math.sqrt(energy / (frameBytes ~/ 2));
  });
  final peak = rms.reduce((a, b) => math.max(a, b));
  final edgeFloor = math.max(0.0005, peak * 0.05);
  final active = <int>[
    for (var i = 0; i < rms.length; i++)
      if (rms[i] > edgeFloor) i,
  ];
  if (active.isEmpty) {
    return SpeakerPcmSegment(Uint8List(0), Duration.zero, Duration.zero);
  }

  final first = math.max(0, active.first - 1);
  final last = math.min(frameCount - 1, active.last + 1);
  final end = (last + 1) * frameBytes;
  final segment = Uint8List.sublistView(pcm, first * frameBytes, end);
  return SpeakerPcmSegment(
    segment,
    Duration(microseconds: (last - first + 1) * 20000),
    Duration(microseconds: active.length * 20000),
  );
}

/// Initial duration-binned operating points for the CAM++ profile.
///
/// These are calibration starting points, not probabilities or an identity
/// guarantee. Short audio has too little speaker evidence; longer audio can
/// use a stricter threshold to reduce false acceptance. Recalibrate with
/// target-device recordings before treating the filter as security-sensitive.
double speakerVerificationThresholdForDuration(Duration duration) {
  final seconds = duration.inMicroseconds / Duration.microsecondsPerSecond;
  if (seconds < 1.0) return 0.45;
  if (seconds < 3.0) return 0.60;
  return 0.72;
}

/// 移动端采集处理（系统语音路径 + AEC/NS）变更时递增，用来识别旧声纹参考。
const int speakerCaptureVersion = 1;

/// 注册时的采集环境快照（只含版本与设备标签，不含音频或声纹向量）。
class SpeakerCaptureInfo {
  const SpeakerCaptureInfo({
    required this.version,
    required this.enrolledAt,
    this.inputDevice,
    this.aecStatus,
  });

  final int version;
  final DateTime enrolledAt;

  /// 注册时选中的耳机麦克风名称；null 表示系统默认输入。
  final String? inputDevice;
  final AecStatus? aecStatus;

  Map<String, dynamic> toJson() => {
    'version': version,
    'at': enrolledAt.toIso8601String(),
    'input': inputDevice,
    'aec': aecStatus?.name,
  };

  static SpeakerCaptureInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['version'];
    final at = raw['at'];
    if (version is! int || at is! String) return null;
    final enrolledAt = DateTime.tryParse(at);
    if (enrolledAt == null) return null;
    final input = raw['input'];
    AecStatus? aec;
    final aecName = raw['aec'];
    if (aecName is String) {
      for (final status in AecStatus.values) {
        if (status.name == aecName) {
          aec = status;
          break;
        }
      }
    }
    return SpeakerCaptureInfo(
      version: version,
      enrolledAt: enrolledAt,
      inputDevice: input is String ? input : null,
      aecStatus: aec,
    );
  }
}

/// 注册自检的告警门槛（同一设备/路由、同一句唤醒词下的启发式值，不是概率）。
const double speakerEnrollmentNaturalFloor = 0.40;
const double speakerEnrollmentWakeFloor = 0.35;
const double speakerEnrollmentReferenceFloor = 0.40;

/// 注册完成后的语音一致性自检（只含数值）。
class SpeakerEnrollmentCheck {
  const SpeakerEnrollmentCheck({
    required this.naturalToWake,
    required this.minWakeSimilarity,
    required this.minToReference,
  });

  final double naturalToWake;
  final double minWakeSimilarity;
  final double minToReference;

  bool get low =>
      naturalToWake < speakerEnrollmentNaturalFloor ||
      minWakeSimilarity < speakerEnrollmentWakeFloor ||
      minToReference < speakerEnrollmentReferenceFloor;

  String get summary =>
      '自然句↔唤醒 ${naturalToWake.toStringAsFixed(3)}；'
      '唤醒间最小 ${minWakeSimilarity.toStringAsFixed(3)}；'
      '最小↔参考 ${minToReference.toStringAsFixed(3)}'
      '${low ? '（偏低，建议重录）' : '（正常）'}';

  Map<String, dynamic> toJson() => {
    'naturalToWake': naturalToWake,
    'minWakeSimilarity': minWakeSimilarity,
    'minToReference': minToReference,
  };

  static SpeakerEnrollmentCheck? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final natural = raw['naturalToWake'];
    final wake = raw['minWakeSimilarity'];
    final reference = raw['minToReference'];
    if (natural is! num || wake is! num || reference is! num) return null;
    final values = [natural.toDouble(), wake.toDouble(), reference.toDouble()];
    if (values.any((v) => !v.isFinite)) return null;
    return SpeakerEnrollmentCheck(
      naturalToWake: values[0],
      minWakeSimilarity: values[1],
      minToReference: values[2],
    );
  }
}

/// 比较 3 段唤醒词与自然句的一致性，供注册后立即提示可能的信道/路由混用。
SpeakerEnrollmentCheck buildSpeakerEnrollmentCheck({
  required List<List<double>> wakeVectors,
  required List<double> naturalVector,
  required List<double> reference,
}) {
  if (wakeVectors.length < 2) throw const FormatException();
  final wakes = wakeVectors.map(unitSpeakerVector).toList(growable: false);
  final natural = unitSpeakerVector(naturalVector);
  final ref = unitSpeakerVector(reference);
  final mean = unitSpeakerVector(
    List.generate(
      wakes.first.length,
      (i) => wakes.fold<double>(0, (sum, v) => sum + v[i]) / wakes.length,
    ),
  );
  var minWake = 1.0;
  for (var i = 0; i < wakes.length; i++) {
    for (var j = i + 1; j < wakes.length; j++) {
      final similarity = speakerSimilarity(wakes[i], wakes[j]);
      if (similarity < minWake) minWake = similarity;
    }
  }
  var minReference = speakerSimilarity(ref, natural);
  for (final vector in wakes) {
    final similarity = speakerSimilarity(ref, vector);
    if (similarity < minReference) minReference = similarity;
  }
  return SpeakerEnrollmentCheck(
    naturalToWake: speakerSimilarity(mean, natural),
    minWakeSimilarity: minWake,
    minToReference: minReference,
  );
}

/// 最近一次声纹筛选结果（只含数值与状态，不含音频或声纹向量）。
class SpeakerMatchResult {
  const SpeakerMatchResult({
    required this.matched,
    this.similarity,
    this.threshold,
    this.voicedDuration = Duration.zero,
    this.failure,
  });

  final bool matched;
  final double? similarity;
  final double? threshold;

  /// RMS 活动帧累计的有声时长，阈值按它分档。
  final Duration voicedDuration;

  /// 未产生相似度的原因（全静音/提取失败/超时等）；有分数时为 null。
  final String? failure;

  /// 诊断事件与报告共用的单行摘要。
  String get summary {
    if (failure case final reason?) return '未匹配（$reason）';
    final seconds = voicedDuration.inMilliseconds / 1000;
    return '相似度 ${similarity!.toStringAsFixed(3)} '
        '${matched ? '≥' : '<'} 阈值 ${threshold!.toStringAsFixed(3)}'
        '（有声 ${seconds.toStringAsFixed(1)} 秒）${matched ? '通过' : '拒绝'}';
  }
}

/// Only the public, bundled model goes into the cache. PCM never touches disk.
class LocalSpeakerExtractor {
  static Future<String>? _copy;
  static SpeakerWorkerPool? _debugPool;

  static SpeakerWorkerPool get _pool =>
      _debugPool ??= SpeakerWorkerPool(_SpeakerWorker.start);

  /// 测试用：替换常驻 worker 工厂，验证复用与重建而不加载真实模型。
  @visibleForTesting
  static set debugPool(SpeakerWorkerPool? pool) => _debugPool = pool;

  @visibleForTesting
  static SpeakerWorkerPool? get debugPool => _debugPool;

  static Future<String> _model() async {
    try {
      return await (_copy ??= _copyModel());
    } catch (_) {
      // 模型准备失败时清掉缓存以允许重试，原异常继续交给调用方。
      _copy = null;
      rethrow;
    }
  }

  static Future<String> _copyModel() async {
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/spbf-campplus-e6af4d4c.onnx');
    if (await file.exists() && await file.length() == 28281139) {
      return file.path;
    }
    final data = await rootBundle.load(
      'packages/spb_platform/assets/speaker/campplus-cn.onnx',
    );
    // 首次启动时在支持目录内建临时目录，模型写完后再原子替换。
    await dir.create(recursive: true);
    final temp = await dir.createTemp('speaker-');
    try {
      // Stage on the destination filesystem so rename is atomic.
      final stage = File('${temp.path}/model.onnx');
      try {
        await stage.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
        await stage.rename(file.path);
      } finally {
        if (await stage.exists()) await stage.delete();
      }
    } finally {
      await temp.delete();
    }
    return file.path;
  }

  static Future<List<double>> extract(Uint8List pcm) => _pool.extract(pcm);
}

/// 常驻声纹推理 worker 的最小接口；单测可替换真实 isolate 验证复用与重建。
@visibleForTesting
abstract interface class SpeakerWorkerHandle {
  Future<List<double>> extract(Uint8List pcm);
  void close();
}

/// 进程内只保留一个常驻声纹推理线程：模型只加载一次，失效后才重建。
///
/// 与本地口令 worker 同一取向：每次校验都新建 isolate 并重新加载 ONNX，会让
/// 每句听写都付一次冷启动成本，短口令的 1 秒预算还会被模型加载吃掉而误拒。
@visibleForTesting
class SpeakerWorkerPool {
  SpeakerWorkerPool(this._start);

  final Future<SpeakerWorkerHandle> Function() _start;
  Future<SpeakerWorkerHandle>? _current;
  Future<void> _tail = Future<void>.value();
  int _starts = 0;

  /// 实际启动次数，用于验证模型只加载一次及失败后能重建。
  int get startCount => _starts;

  Future<List<double>> extract(Uint8List pcm) {
    // 单请求串行：常驻 worker 一次只处理一段 PCM，调用方按顺序等待结果。
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    return previous.then((_) async {
      try {
        return await _extractOnce(pcm);
      } finally {
        release.complete();
      }
    });
  }

  Future<List<double>> _extractOnce(Uint8List pcm) async {
    final pending = _ensure();
    final worker = await pending;
    try {
      return await worker.extract(pcm);
    } on FormatException {
      // 单段音频不合格（过短/静音）只拒绝本次，常驻模型继续复用。
      rethrow;
    } catch (_) {
      // 推理线程退出、超时或原生错误：销毁并清缓存，下一次请求重新加载。
      worker.close();
      if (identical(_current, pending)) _current = null;
      rethrow;
    }
  }

  Future<SpeakerWorkerHandle> _ensure() {
    final current = _current;
    if (current != null) return current;
    _starts++;
    final created = _start();
    _current = created;
    created.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        // 启动失败的 Future 不能缓存，下一次提取重新初始化。
        if (identical(_current, created)) _current = null;
      },
    );
    return created;
  }

  /// 释放常驻 worker（测试或需要回收内存时调用）。
  void close() {
    final current = _current;
    _current = null;
    if (current == null) return;
    unawaited(
      current.then<void>(
        (worker) => worker.close(),
        onError: (Object error, StackTrace stack) {
          // 启动已失败，没有可关闭的 worker。
        },
      ),
    );
  }
}

class _SpeakerWorker implements SpeakerWorkerHandle {
  _SpeakerWorker(this._commands, this._responses, this._port, this._isolate);

  final SendPort _commands;
  final StreamIterator<dynamic> _responses;
  final ReceivePort _port;
  final Isolate _isolate;
  int _nextId = 0;
  bool _closed = false;

  static Future<_SpeakerWorker> start() async {
    final path = await LocalSpeakerExtractor._model();
    final port = ReceivePort();
    final responses = StreamIterator<dynamic>(port);
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(_SpeakerWorker._listen, (
        path,
        port.sendPort,
      ), onExit: port.sendPort);
      if (!await responses.moveNext() || responses.current is! SendPort) {
        throw StateError('无法初始化本地声纹模型');
      }
      return _SpeakerWorker(
        responses.current as SendPort,
        responses,
        port,
        isolate,
      );
    } catch (_) {
      // 初始化失败时没有可交付的声纹结果；释放 isolate 与接收端后让上层拒绝本次。
      if (isolate != null) isolate.kill(priority: Isolate.immediate);
      port.close();
      await responses.cancel();
      rethrow;
    }
  }

  @override
  Future<List<double>> extract(Uint8List pcm) async {
    if (_closed) throw StateError('本地声纹模型已关闭');
    final id = _nextId++;
    _commands.send([id, pcm]);
    final message = await _waitForResponse(id)
        .timeout(const Duration(seconds: 5), onTimeout: () => null);
    if (message == null) {
      close();
      throw StateError('本地声纹模型无响应');
    }
    final payload = message[1];
    if (payload is List) {
      return payload
          .map<double>((v) => (v as num).toDouble())
          .toList(growable: false);
    }
    final reason = message.length > 2 ? message[2] : null;
    if (reason == 'invalid') throw const FormatException('声纹音频不可用');
    close();
    throw StateError('本地声纹模型推理失败：${reason ?? '未知错误'}');
  }

  Future<List<dynamic>?> _waitForResponse(int id) async {
    while (await _responses.moveNext()) {
      final message = _responses.current;
      if (message is List && message.length >= 2 && message[0] == id) {
        return message;
      }
    }
    return null;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _commands.send(null);
    _isolate.kill(priority: Isolate.immediate);
    _port.close();
    unawaited(_responses.cancel());
  }

  static Future<void> _listen((String, SendPort) args) async {
    final (path, replies) = args;
    sherpa.initBindings();
    final extractor = sherpa.SpeakerEmbeddingExtractor(
      config: sherpa.SpeakerEmbeddingExtractorConfig(
        model: path,
        numThreads: 1,
        debug: false,
      ),
    );
    final commands = ReceivePort();
    replies.send(commands.sendPort);
    try {
      await for (final message in commands) {
        if (message == null) break;
        if (message is! List || message.length != 2) continue;
        final id = message[0] as int;
        final pcm = message[1] as Uint8List;
        try {
          replies.send([id, _embed(extractor, pcm)]);
        } on FormatException {
          // 单段音频不合格（过短或静音）只拒绝本次，常驻模型继续复用。
          replies.send([id, null, 'invalid']);
        } catch (error) {
          // 原生推理会话出错说明不可复用：回传后退出，由上层销毁并重建。
          replies.send([id, null, 'fatal', '$error']);
          break;
        }
      }
    } finally {
      commands.close();
      extractor.free();
    }
  }

  static List<double> _embed(
    sherpa.SpeakerEmbeddingExtractor extractor,
    Uint8List pcm,
  ) {
    final stream = extractor.createStream();
    try {
      final view = ByteData.sublistView(pcm);
      final samples = Float32List(pcm.length ~/ 2);
      for (var i = 0; i < samples.length; i++) {
        samples[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
      }
      stream.acceptWaveform(samples: samples, sampleRate: 16000);
      stream.inputFinished();
      if (!extractor.isReady(stream)) throw const FormatException();
      return unitSpeakerVector(extractor.compute(stream));
    } finally {
      stream.free();
    }
  }
}

List<double> unitSpeakerVector(List<double> values) {
  if (values.length != 192 || values.any((v) => !v.isFinite)) {
    throw const FormatException();
  }
  final norm = math.sqrt(values.fold<double>(0, (s, v) => s + v * v));
  if (!norm.isFinite || norm < 1e-8) throw const FormatException();
  return values.map((v) => v / norm).toList(growable: false);
}

double speakerSimilarity(List<double> reference, List<double> sample) {
  final v = unitSpeakerVector(sample);
  return List.generate(
    v.length,
    (i) => reference[i] * v[i],
  ).reduce((a, b) => a + b);
}
