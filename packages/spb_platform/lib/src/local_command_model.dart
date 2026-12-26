import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// 唤醒和整句口令复用同一份模型文件，两者各自持有推理状态。
class LocalCommandModel {
  static const _files = {
    'encoder.int8.onnx': 3990821,
    'decoder.onnx': 675349,
    'joiner.int8.onnx': 65242,
    'tokens.txt': 1627,
  };

  static Future<String>? _model;
  static Future<String> prepare() async {
    try {
      return await (_model ??= _prepare());
    } catch (_) {
      // 失败的 Future 不能缓存，下次显式启动时重新准备。
      _model = null;
      rethrow;
    }
  }

  static void invalidate() => _model = null;

  static Future<String> _prepare() async {
    final root = await getApplicationSupportDirectory();
    final dir = Directory('${root.path}/spbf-commands-b812a043');
    await dir.create(recursive: true);
    for (final entry in _files.entries) {
      final dest = File('${dir.path}/${entry.key}');
      if (await dest.exists() && await dest.length() == entry.value) {
        continue;
      }
      final data = await rootBundle.load(
        'packages/spb_platform/assets/commands/${entry.key}',
      );
      if (data.lengthInBytes != entry.value) {
        throw const FormatException('口令模型不完整');
      }
      final stage = await dir.createTemp('stage-');
      try {
        final file = File('${stage.path}/${entry.key}');
        await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
        await file.rename(dest.path);
      } finally {
        await stage.delete(recursive: true);
      }
    }
    return dir.path;
  }

  static sherpa.OnlineModelConfig config(String dir) {
    // 原生推理只能接收完整的模型路径；系统可能已在缓存就绪后清理了文件。
    for (final entry in _files.entries) {
      if (File('$dir/${entry.key}').lengthSync() != entry.value) {
        throw const FormatException('口令模型缓存不完整');
      }
    }
    return sherpa.OnlineModelConfig(
      transducer: sherpa.OnlineTransducerModelConfig(
        encoder: '$dir/encoder.int8.onnx',
        decoder: '$dir/decoder.onnx',
        joiner: '$dir/joiner.int8.onnx',
      ),
      tokens: '$dir/tokens.txt',
      modelType: 'zipformer2',
      numThreads: 1,
      debug: false,
    );
  }
}
