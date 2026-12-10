import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_command_model.dart';

enum LocalVoiceCommand { replay, skip, pause, send }

/// 仅接受整句的音节序列。开放解码保留前后词，避免把「不要暂停听写」
/// 或「他说跳过这句」里的关键词当成命令。发送还需页面复核本轮草稿和语音发送资格。
class LocalVoiceCommandRecognizer {
  static bool _busy = false;

  static Future<LocalVoiceCommand?> recognize(Uint8List pcm) async {
    // 超时的推理可能仍在释放原生资源；新录音可立即走服务端。
    if (_busy) return null;
    _busy = true;
    try {
      final dir = await LocalCommandModel.prepare();
      return await Isolate.run(() => _decode(dir, pcm));
    } catch (_) {
      // 缓存可能被系统清理，允许下一次重新准备；调用方负责回退。
      LocalCommandModel.invalidate();
      rethrow;
    } finally {
      _busy = false;
    }
  }

  static LocalVoiceCommand? _decode(String dir, Uint8List pcm) {
    sherpa.initBindings();
    final recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: LocalCommandModel.config(dir),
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
        return matchTokens(recognizer.getResult(stream).tokens);
      } finally {
        stream.free();
      }
    } finally {
      recognizer.free();
    }
  }

  static LocalVoiceCommand? matchTokens(List<String> tokens) {
    final sequence = tokens.join(' ');
    // 短发送口令保留声调并匹配整段录音，未命中时仍可回退完整转写。
    if (const {
      'f ā s òng',
      'q uè r èn',
      'q üè r èn',
      'q uè r èn f ā s òng',
      'q üè r èn f ā s òng',
    }.contains(sequence)) {
      return LocalVoiceCommand.send;
    }
    // 播放和听写控制容许轻重音变化，仍要求整句的声母、韵母一致。
    final phones = sequence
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
  }
}
