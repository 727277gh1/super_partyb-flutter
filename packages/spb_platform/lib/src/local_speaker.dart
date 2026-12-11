import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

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

/// Only the public, bundled model goes into the cache. PCM never touches disk.
class LocalSpeakerExtractor {
  static Future<String>? _copy;
  static Future<String> _model() async {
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

  static Future<List<double>> extract(Uint8List pcm) async {
    late final String path;
    try {
      path = await (_copy ??= _model());
    } catch (_) {
      // 模型准备失败时清掉缓存以允许重试，原异常继续交给调用方。
      _copy = null;
      rethrow;
    }
    return Isolate.run(() => _extract(path, pcm));
  }

  static List<double> _extract(String path, Uint8List pcm) {
    sherpa.initBindings();
    final extractor = sherpa.SpeakerEmbeddingExtractor(
      config: sherpa.SpeakerEmbeddingExtractorConfig(
        model: path,
        numThreads: 1,
        debug: false,
      ),
    );
    try {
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
    } finally {
      extractor.free();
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
