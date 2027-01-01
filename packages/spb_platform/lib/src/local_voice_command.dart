import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_command_model.dart';

/// 本地（离线）口令闭集。
///
/// 哪些口令在哪个相位有效由页面决定（`_consumeLocalCommand`）：听写中认
/// `send/skip/pause/replay`，播报与等待回复期间只认后面的停止类口令与
/// `replyMuteOnce`，其余一律丢弃（§11.30）。
enum LocalVoiceCommand {
  replay,
  skip,
  pause,
  send,

  /// 「跳过」：跳过剩余播报，回到听。
  skipPlayback,

  /// 「停止」：停止播报并暂停监听。
  stopPlayback,

  /// 「算了」：停止等待回复（不撤回已发出的消息）。
  cancelWait,

  /// 「不播了」：本轮不再自动播报（只撤本轮，不改保存的偏好，§6.125 §11.18）。
  replyMuteOnce,

  /// 「做到哪了」：念一句当前进度（闭集短句，§6.125 §11.47）。
  progress,

  /// 「我能做什么」：打开「可用口令」清单。
  help,

  /// 「文字模式」：切到文字交付形态。
  modeText,

  /// 「通话模式」：切回语音交付形态。
  modeVoice,
}

class _LocalCommandWorker {
  _LocalCommandWorker(
    this._commands,
    this._responses,
    this._port,
    this._isolate,
  );

  final SendPort _commands;
  final StreamIterator<dynamic> _responses;
  final ReceivePort _port;
  final Isolate _isolate;
  Future<int>? _inFlight;
  int _nextId = 0;
  bool _closed = false;

  static Future<_LocalCommandWorker> start() async {
    final dir = await LocalCommandModel.prepare();
    final port = ReceivePort();
    final responses = StreamIterator<dynamic>(port);
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(LocalVoiceCommandRecognizer._listen, (
        dir,
        port.sendPort,
      ), onExit: port.sendPort);
      if (!await responses.moveNext() || responses.current is! SendPort) {
        throw StateError('无法初始化本地口令模型');
      }
      return _LocalCommandWorker(
        responses.current as SendPort,
        responses,
        port,
        isolate,
      );
    } catch (_) {
      // 初始化失败时没有可交付的命令结果；释放 isolate 与接收端后让上层回退。
      if (isolate != null) isolate.kill(priority: Isolate.immediate);
      port.close();
      await responses.cancel();
      rethrow;
    }
  }

  Future<int> recognize(Uint8List pcm) {
    final current = _inFlight;
    if (current != null) return Future<int>.value(-1);
    final request = _recognize(pcm);
    _inFlight = request;
    request.then<void>(
      (_) {
        if (identical(_inFlight, request)) _inFlight = null;
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_inFlight, request)) _inFlight = null;
      },
    );
    return request;
  }

  Future<int> _recognize(Uint8List pcm) async {
    if (_closed) return -2;
    final id = _nextId++;
    _commands.send([id, pcm]);
    return _waitForResponse(id)
        .timeout(const Duration(milliseconds: 1400), onTimeout: () => -2);
  }

  Future<int> _waitForResponse(int id) async {
    while (await _responses.moveNext()) {
      final message = _responses.current;
      if (message is List && message.length == 2 && message[0] == id) {
        return message[1] as int;
      }
    }
    return -2;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _commands.send(null);
    _isolate.kill(priority: Isolate.immediate);
    _port.close();
    unawaited(_responses.cancel());
  }
}

/// 仅接受整句的音节序列。开放解码保留前后词，避免把「不要暂停听写」
/// 或「他说跳过这句」里的关键词当成命令。发送还需页面复核本轮草稿和语音发送资格。
class LocalVoiceCommandRecognizer {
  static Future<_LocalCommandWorker>? _workerFuture;

  static Future<LocalVoiceCommand?> recognize(Uint8List pcm) async {
    if (pcm.isEmpty) return null;
    final worker = await _ensureWorker();
    final index = await worker.recognize(pcm);
    if (index == -2) {
      // 推理线程已经无法可靠复用，下一次识别重新初始化；调用方负责回退。
      worker.close();
      _workerFuture = null;
      LocalCommandModel.invalidate();
      throw StateError('本地口令模型推理失败');
    }
    return index < 0 ? null : LocalVoiceCommand.values[index];
  }

  static Future<_LocalCommandWorker> _ensureWorker() async {
    final current = _workerFuture;
    if (current != null) return current;
    final created = _LocalCommandWorker.start();
    _workerFuture = created;
    try {
      return await created;
    } catch (_) {
      // 当前请求只用于本地口令判定；启动失败交给调用方按既有回退路径处理。
      if (identical(_workerFuture, created)) _workerFuture = null;
      rethrow;
    }
  }

  static LocalVoiceCommand? _decode(
    sherpa.OnlineRecognizer recognizer,
    Uint8List pcm,
  ) {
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
  }

  static Future<void> _listen((String, SendPort) args) async {
    final (dir, replies) = args;
    sherpa.initBindings();
    final recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: LocalCommandModel.config(dir),
        enableEndpoint: false,
        decodingMethod: 'modified_beam_search',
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
          final command = _decode(recognizer, pcm);
          replies.send([id, command?.index ?? -1]);
        } catch (_) {
          // 单次音频解码失败只返回「未命中/不可用」，不能中断常驻 worker；
          // 上层收到 -2 后会销毁并在下一次请求时重建。
          replies.send([id, -2]);
        }
      }
    } finally {
      commands.close();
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
      // 播报/等待期三条：必须与上面四条整句区隔，不能互为前缀。
      't iao g uo' => LocalVoiceCommand.skipPlayback,
      't ing zh i' => LocalVoiceCommand.stopPlayback,
      's uan l e' => LocalVoiceCommand.cancelWait,
      // 「算了吧」比「算了」更常说，两者都收。
      's uan l e b a' => LocalVoiceCommand.cancelWait,
      // 「不播了」只收全部音节都已在表内的说法（b/u/b/o/l/e），避免为凑
      // 别名引入没在模型词表里验证过的韵母。
      'b u b o l e' => LocalVoiceCommand.replyMuteOnce,
      // 进度 / 口令清单 / 交付形态（§11.47）：每个音节都已在模型 tokens.txt
      // 词表内，且不与上面几条互为前缀。
      'z uo d ao n a l e' => LocalVoiceCommand.progress,
      'x ian z ai z uo d ao n a l e' => LocalVoiceCommand.progress,
      'n eng z uo sh en m e' => LocalVoiceCommand.help,
      'w o n eng z uo sh en m e' => LocalVoiceCommand.help,
      'w en z i m o sh i' => LocalVoiceCommand.modeText,
      'h uan ch eng w en z i' => LocalVoiceCommand.modeText,
      't ong h ua m o sh i' => LocalVoiceCommand.modeVoice,
      'h uan ch eng t ong h ua' => LocalVoiceCommand.modeVoice,
      _ => null,
    };
  }
}
