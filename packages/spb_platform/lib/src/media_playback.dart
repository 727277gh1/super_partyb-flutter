import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'voice_recorder.dart';

/// 上层不直接接触媒体插件，widget test 可注入无原生通道的播放器。
abstract class MediaPlayback extends ChangeNotifier {
  bool get playing;
  bool get buffering;
  bool get completed;
  Duration get position;
  Duration get duration;
  double get rate;
  String? get error;
  Future<void> open(String localPath);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);
  Widget buildVideo();
  Future<void> close();
}

typedef MediaPlaybackFactory = MediaPlayback Function();

/// 全应用只允许一个媒体出声，手动录音优先；播放页面持有唤醒暂停租约。
/// 进入录音、退出登录或进入后台后不自动恢复播放，需用户主动点击。
class MediaPlaybackCoordinator {
  MediaPlaybackCoordinator({
    required this.suspendWake,
    required this.resumeWake,
  });
  final Future<void> Function() suspendWake;
  final Future<void> Function() resumeWake;
  Future<void> _tail = Future.value();
  Object? _owner;
  Future<void> Function()? _pause;
  bool _wakeHeld = false;
  bool _closed = false;
  int _captures = 0;

  Future<void> _run(Future<void> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> acquire(
    Object owner,
    Future<void> Function() pause, {
    Future<void> Function()? start,
  }) => _run(() async {
    if (_closed || _captures > 0) throw StateError('当前无法播放，请结束录音后重试');
    if (!identical(_owner, owner)) {
      await _pause?.call();
      if (!_wakeHeld) {
        await suspendWake();
        _wakeHeld = true;
      }
      _owner = owner;
      _pause = pause;
    }
    // 启动与录音/关闭操作串行，避免 acquire 后又被录音抢占时仍开始出声。
    await start?.call();
  });

  Future<void> release(Object owner) => _run(() async {
    if (!identical(_owner, owner)) return;
    await _release();
  });

  Future<void> _release() async {
    _owner = null;
    _pause = null;
    if (_wakeHeld) {
      _wakeHeld = false;
      await resumeWake();
    }
  }

  Future<void> beginCapture() => _run(() async {
    if (_closed) throw StateError('媒体播放已关闭');
    _captures++;
    try {
      await _pause?.call();
      _owner = null;
      _pause = null;
      // 保持唤醒暂停直到手动录音结束，避免切换期间重新打开麦克风。
    } catch (_) {
      _captures--;
      rethrow;
    }
  });

  Future<void> endCapture() => _run(() async {
    if (_captures > 0) _captures--;
    if (_captures == 0 && _owner == null) await _release();
  });

  Future<void> close() => _run(() async {
    _closed = true;
    await _pause?.call();
    await _release();
  });
}

class PlaybackAwareVoiceRecorder implements VoiceRecorder {
  PlaybackAwareVoiceRecorder(this.recorder, this.coordinator);
  final VoiceRecorder recorder;
  final MediaPlaybackCoordinator coordinator;
  bool _capturing = false;
  bool _captureAcquired = false;

  @override
  Future<void> start() async {
    if (_capturing) throw StateError('录音已经开始');
    _capturing = true;
    try {
      await coordinator.beginCapture();
      _captureAcquired = true;
      await recorder.start();
    } catch (_) {
      await _release();
      rethrow;
    }
  }

  Future<void> _release() async {
    if (!_capturing) return;
    _capturing = false;
    if (!_captureAcquired) return;
    _captureAcquired = false;
    await coordinator.endCapture();
  }

  @override
  Future<VoiceRecording> stop() async {
    try {
      return await recorder.stop();
    } finally {
      await _release();
    }
  }

  @override
  Future<void> cancel() async {
    try {
      await recorder.cancel();
    } finally {
      await _release();
    }
  }

  @override
  Future<void> dispose() async {
    try {
      await recorder.dispose();
    } finally {
      await _release();
    }
  }
}

/// MediaKit 惰性初始化，缺少原生库时只影响播放入口，应用仍可启动。
class MediaKitPlayback extends MediaPlayback {
  MediaKitPlayback(this.coordinator) {
    MediaKit.ensureInitialized();
    _player = Player(
      configuration: const PlayerConfiguration(
        title: 'PartyB',
        // 下载完成的本地媒体不需要网络协议或播放列表中的远程资源。
        protocolWhitelist: ['file'],
        bufferSize: 8 * 1024 * 1024,
      ),
    );
    _video = VideoController(_player);
    _subscriptions.addAll([
      _player.stream.playing.listen((_) => _notify()),
      _player.stream.buffering.listen((_) => _notify()),
      _player.stream.position.listen((_) => _notify()),
      _player.stream.duration.listen((_) => _notify()),
      _player.stream.rate.listen((_) => _notify()),
      _player.stream.completed.listen((_) => _notify()),
      _player.stream.error.listen((_) {
        // 不记录底层原始错误（可能包含源 URL 或本地路径）。
        _error = '媒体无法播放，请重试或下载后使用系统播放器打开';
        _notify();
      }),
    ]);
  }

  final MediaPlaybackCoordinator coordinator;
  late final Player _player;
  late final VideoController _video;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  String? _error;
  bool _closed = false;
  void _notify() {
    if (!_closed) notifyListeners();
  }

  @override
  bool get playing => _player.state.playing;
  @override
  bool get buffering => _player.state.buffering;
  @override
  bool get completed => _player.state.completed;
  @override
  Duration get position => _player.state.position;
  @override
  Duration get duration => _player.state.duration;
  @override
  double get rate => _player.state.rate;
  @override
  String? get error => _error;

  @override
  Future<void> open(String localPath) async {
    if (_closed) return;
    _error = null;
    await coordinator.acquire(
      this,
      _player.pause,
      start: () async {
        if (!_closed) await _player.open(Media(localPath));
      },
    );
  }

  @override
  Future<void> play() async {
    await coordinator.acquire(
      this,
      _player.pause,
      start: () async {
        if (!_closed) await _player.play();
      },
    );
  }

  @override
  Future<void> pause() async {
    await _player.pause();
    await coordinator.release(this);
  }

  @override
  Future<void> stop() => _player.stop();
  @override
  Future<void> seek(Duration position) => _player.seek(position);
  @override
  Future<void> setRate(double rate) => _player.setRate(rate);
  @override
  Widget buildVideo() => Video(controller: _video, controls: null);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    try {
      await _player.pause();
    } finally {
      try {
        await _player.dispose();
      } finally {
        try {
          await coordinator.release(this);
        } finally {
          super.dispose();
        }
      }
    }
  }
}
