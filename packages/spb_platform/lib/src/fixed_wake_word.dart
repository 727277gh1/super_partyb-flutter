import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_command_model.dart';

abstract interface class FixedWakeDetector {
  static const phrase = '你好乙方';

  Future<bool> detect(Uint8List pcm);
  void close();
}

/// 一个监听会话独占一个后台 isolate，麦克风和界面线程只传递短 PCM 块。
class LocalWakeWordDetector implements FixedWakeDetector {
  LocalWakeWordDetector._(this._commands, this._responses);

  final SendPort _commands;
  final StreamIterator<dynamic> _responses;

  static Future<FixedWakeDetector> open() async {
    final dir = await LocalCommandModel.prepare();
    final port = ReceivePort();
    final responses = StreamIterator(port);
    try {
      await Isolate.spawn(_listen, (dir, port.sendPort), onExit: port.sendPort);
      if (!await responses.moveNext() || responses.current is! SendPort) {
        throw StateError('无法初始化本地唤醒模型');
      }
      return LocalWakeWordDetector._(responses.current as SendPort, responses);
    } catch (_) {
      // 初始化失败时回收通道，由控制器提示用户重试。
      port.close();
      await responses.cancel();
      LocalCommandModel.invalidate();
      rethrow;
    }
  }

  @override
  Future<bool> detect(Uint8List pcm) async {
    _commands.send(pcm);
    if (!await _responses.moveNext() || _responses.current is! bool) {
      throw StateError('本地唤醒检测已结束');
    }
    return _responses.current as bool;
  }

  @override
  void close() {
    _commands.send(null);
    unawaited(_responses.cancel());
  }

  static Future<void> _listen((String, SendPort) args) async {
    final (dir, replies) = args;
    final commands = ReceivePort();
    sherpa.KeywordSpotter? spotter;
    sherpa.OnlineStream? stream;
    try {
      sherpa.initBindings();
      const keywords = 'n ǐ h ǎo y ǐ f āng @wake\n';
      spotter = sherpa.KeywordSpotter(
        sherpa.KeywordSpotterConfig(
          model: LocalCommandModel.config(dir),
          keywordsBuf: keywords,
          keywordsBufSize: utf8.encode(keywords).length,
        ),
      );
      stream = spotter.createStream();
      replies.send(commands.sendPort);
      var quietSamples = 0;
      Float32List? quietTail;
      // 过长停顿须丢弃半个词的解码路径，避免把前后两句话拼成一次唤醒。
      const gapSamples = 12800;
      await for (final message in commands) {
        if (message == null) break;
        final data = ByteData.sublistView(message as Uint8List);
        final samples = Float32List(data.lengthInBytes ~/ 2);
        var power = 0.0;
        for (var i = 0; i < samples.length; i++) {
          samples[i] = data.getInt16(i * 2, Endian.little) / 32768;
          power += samples[i] * samples[i];
        }
        final wasQuiet = quietSamples >= gapSamples;
        quietSamples = power < samples.length * 0.002 * 0.002
            ? quietSamples + samples.length
            : 0;
        if (quietSamples >= gapSamples) {
          if (!wasQuiet) {
            stream!.free();
            stream = spotter.createStream();
          }
          quietTail = samples;
          replies.send(false);
          continue;
        }
        final active = stream!;
        if (quietTail != null) {
          active.acceptWaveform(samples: quietTail, sampleRate: 16000);
          quietTail = null;
        }
        active.acceptWaveform(samples: samples, sampleRate: 16000);
        var hit = false;
        while (spotter.isReady(active)) {
          spotter.decode(active);
          if (spotter.getResult(active).keyword == 'wake') {
            hit = true;
            // 下一轮从全新的音频上下文开始，避免重复触发。
            active.free();
            stream = spotter.createStream();
            break;
          }
        }
        replies.send(hit);
      }
    } catch (_) {
      // 主 isolate 把失败映射为可重试的监听错误。
      replies.send(null);
    } finally {
      stream?.free();
      spotter?.free();
      commands.close();
    }
  }
}
