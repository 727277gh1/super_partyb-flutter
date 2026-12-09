import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

enum LocalVoiceCommand { replay, skip, pause }

/// 仅接受整句的音节序列。开放解码保留前后词，避免把「不要暂停听写」
/// 或「他说跳过这句」里的关键词当成命令。发送不属于这个集合。
class LocalVoiceCommandRecognizer {
  static const _files = {
    'encoder.int8.onnx': 3990821,
    'decoder.onnx': 675349,
    'joiner.int8.onnx': 65242,
    'tokens.txt': 1627,
  };

  static Future<String>? _model;
  static bool _busy = false;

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

  static Future<LocalVoiceCommand?> recognize(Uint8List pcm) async {
    // 超时的推理可能仍在释放原生资源；新录音可立即走服务端。
    if (_busy) return null;
    _busy = true;
    try {
      final dir = await (_model ??= _prepare());
      return await Isolate.run(() => _decode(dir, pcm));
    } catch (_) {
      // 缓存可能被系统清理，允许下一次重新准备；调用方负责回退。
      _model = null;
      rethrow;
    } finally {
      _busy = false;
    }
  }

  static LocalVoiceCommand? _decode(String dir, Uint8List pcm) {
    // 原生推理只能接收完整的模型路径；系统可能已在缓存就绪后清理了文件。
    for (final entry in _files.entries) {
      if (File('$dir/${entry.key}').lengthSync() != entry.value) {
        throw const FormatException('口令模型缓存不完整');
      }
    }
    sherpa.initBindings();
    final recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: '$dir/encoder.int8.onnx',
            decoder: '$dir/decoder.onnx',
            joiner: '$dir/joiner.int8.onnx',
          ),
          tokens: '$dir/tokens.txt',
          modelType: 'zipformer2',
          numThreads: 1,
          debug: false,
        ),
        enableEndpoint: false,
        decodingMethod: 'modified_beam_search',
      ),
    );
    try {
      final stream = recognizer.createStream();
      try {
        final data = ByteData.sublistView(pcm);
        // 尾部静音补足模型右侧上下文，仅用于本地解码。
        final samples = Float32List(pcm.length ~/ 2 + 8000);
        for (var i = 0; i < pcm.length ~/ 2; i++) {
          samples[i] = data.getInt16(i * 2, Endian.little) / 32768;
        }
        stream.acceptWaveform(samples: samples, sampleRate: 16000);
        stream.inputFinished();
        while (recognizer.isReady(stream)) {
          recognizer.decode(stream);
        }
        // 轻重音会改变单字声调的解码结果。仍要求整句的每个声母、韵母一致。
        final phones = recognizer
            .getResult(stream)
            .tokens
            .join(' ')
            .replaceAll(RegExp('[āáǎà]'), 'a')
            .replaceAll(RegExp('[ēéěè]'), 'e')
            .replaceAll(RegExp('[īíǐì]'), 'i')
            .replaceAll(RegExp('[ōóǒò]'), 'o')
            .replaceAll(RegExp('[ūúǔù]'), 'u');
        return switch (phones) {
          'ch ong b o h ui f u' => LocalVoiceCommand.replay,
          't iao g uo zh e j u' => LocalVoiceCommand.skip,
          'z an t ing t ing x ie' => LocalVoiceCommand.pause,
          _ => null,
        };
      } finally {
        stream.free();
      }
    } finally {
      recognizer.free();
    }
  }
}
