import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

typedef SpeakerExtractor = Future<List<double>> Function(Uint8List pcm);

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
