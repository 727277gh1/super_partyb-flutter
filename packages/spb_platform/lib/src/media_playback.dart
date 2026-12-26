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

  /// 底层是否支持原生播放列表：为 true 时 TTS 分段放进同一个列表连续出声，
  /// 段与段之间由解码器直接接续（mpv gapless），不再逐段 stop/open。
  bool get supportsPlaylist => false;

  /// 以播放列表打开（至少一段）。不支持列表的播放器退回单段 [open]。
  Future<void> openPlaylist(List<String> localPaths) => open(localPaths.first);

  /// 向当前播放列表尾部追加一段本地文件。
  Future<void> appendToPlaylist(String localPath) async {}

  /// 播放列表中的当前段序号（从 0 开始）；单段播放恒为 0。
  int get playlistIndex => 0;

  /// 跳到播放列表中的指定段；不支持列表的播放器忽略该调用。
  Future<void> jump(int index) async {}

  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);
  Widget buildVideo();
  Future<void> close();

  /// 只有免手回复播放器标记此用途；普通预览仍按外部媒体抢占处理。
  void setHandsFreeReply(bool value) {}
  int get interruptionRevision => 0;
}

typedef MediaPlaybackFactory = MediaPlayback Function();

/// 全应用只允许一个媒体出声，手动录音优先；播放页面持有唤醒暂停租约。
/// 进入录音、退出登录或进入后台后不自动恢复播放，需用户主动点击。
class MediaPlaybackCoordinator {
  MediaPlaybackCoordinator({
    required this.suspendWake,
    required this.resumeWake,
    this.suspendWakeForPlayback,
  });
  final Future<void> Function() suspendWake;
  final Future<void> Function(bool handsFreeReply)? suspendWakeForPlayback;
  final Future<void> Function() resumeWake;
  Future<void> _tail = Future.value();
  Object? _owner;
  Future<void> Function()? _pause;
  bool _wakeHeld = false;
  bool _replyWakeHeld = false;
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
    bool handsFreeReply = false,
  }) => _run(() async {
    if (_closed || _captures > 0) throw StateError('当前无法播放，请结束录音后重试');
    if (!identical(_owner, owner)) {
      await _pause?.call();
      if (_wakeHeld && _replyWakeHeld && !handsFreeReply) {
        // 普通媒体接替免手播报时，重新申请独占租约并关闭共享监听。
        await _release();
      }
      if (!_wakeHeld) {
        final suspend = suspendWakeForPlayback;
        if (suspend == null) {
          await suspendWake();
        } else {
          await suspend(handsFreeReply);
        }
        _wakeHeld = true;
        _replyWakeHeld = handsFreeReply;
      }
      _owner = owner;
      _pause = pause;
    }
    // 启动与录音/关闭操作串行，避免 acquire 后又被录音抢占时仍开始出声。
    try {
      await start?.call();
    } catch (_) {
      // 打开失败也可能已部分启动原生播放，先停止出声再恢复唤醒。
      await _pause?.call();
      await _release();
      rethrow;
    }
  });

  /// 暂停/停止/销毁与播放启动串行，不能在新播放开始后才释放旧租约。
  Future<void> deactivate(Object owner, Future<void> Function() stop) =>
      _run(() async {
        await stop();
        if (identical(_owner, owner)) await _release();
      });

  Future<void> release(Object owner) => _run(() async {
    if (!identical(_owner, owner)) return;
    await _release();
  });

  /// 异步播放失败也必须先停止出声，再释放唤醒暂停租约。
  /// 旧播放器的迟到错误不能中断新播放器或结束正在进行的手动录音。
  Future<void> playbackFailed(Object owner) => _run(() async {
    if (!identical(_owner, owner)) return;
    await _pause?.call();
    await _release();
  });

  Future<void> _release() async {
    _owner = null;
    _pause = null;
    if (_wakeHeld) {
      _wakeHeld = false;
      _replyWakeHeld = false;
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
      // 抢占失败时录音尚未获得占用，回滚后将暂停错误上抛。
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
  bool _disposed = false;
  Future<void> _operations = Future.value();
  Future<void>? _closing;

  Future<T> _run<T>(Future<T> Function() action) {
    final next = _operations.then((_) => action());
    _operations = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  @override
  Future<void> start() {
    if (_disposed) return Future.error(StateError('录音器已释放'));
    if (_capturing) return Future.error(StateError('录音已经开始'));
    _capturing = true;
    return _run(() async {
      try {
        await coordinator.beginCapture();
        _captureAcquired = true;
        if (_disposed) throw StateError('录音器已释放');
        await recorder.start();
      } catch (_) {
        // 底层录音启动失败必须释放已获得的占用，再上抛给输入页。
        await _release();
        rethrow;
      }
    });
  }

  Future<void> _release() async {
    if (!_capturing) return;
    _capturing = false;
    if (!_captureAcquired) return;
    _captureAcquired = false;
    await coordinator.endCapture();
  }

  @override
  Future<VoiceRecording> stop() => _run(() async {
    try {
      return await recorder.stop();
    } finally {
      await _release();
    }
  });

  @override
  Future<void> cancel() => _run(() async {
    try {
      await recorder.cancel();
    } finally {
      await _release();
    }
  });

  @override
  Future<void> dispose() {
    _disposed = true;
    return _closing ??= _run(() async {
      try {
        await recorder.dispose();
      } finally {
        await _release();
      }
    });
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
      _player.stream.completed.listen((completed) {
        if (completed) {
          unawaited(
            coordinator.release(this).catchError((Object _) {
              _error = '语音唤醒恢复失败，请在设置中重新启用';
              _notify();
            }),
          );
        }
        _notify();
      }),
      _player.stream.error.listen((_) {
        // 不记录底层原始错误（可能包含源 URL 或本地路径）。
        _error = '媒体无法播放，请重试或下载后使用系统播放器打开';
        unawaited(
          coordinator.playbackFailed(this).catchError((Object _) {
            _error = '媒体播放失败，语音唤醒未恢复，请停止播放后在设置中重新启用';
            _notify();
          }),
        );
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
  bool _handsFreeReply = false;
  @override
  int interruptionRevision = 0;
  @override
  void setHandsFreeReply(bool value) => _handsFreeReply = value;

  Future<void> _pauseForTakeover() async {
    await _player.pause();
    interruptionRevision++;
    _notify();
  }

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
  bool get supportsPlaylist => true;

  @override
  int get playlistIndex => _player.state.playlist.index;

  @override
  Future<void> openPlaylist(List<String> localPaths) async {
    if (_closed) throw StateError('媒体播放已关闭');
    if (localPaths.isEmpty) throw StateError('播放列表为空');
    _error = null;
    await coordinator.acquire(
      this,
      _pauseForTakeover,
      handsFreeReply: _handsFreeReply,
      start: () async {
        if (!_closed) {
          await _player.open(
            Playlist([for (final path in localPaths) Media(path)]),
          );
        }
      },
    );
  }

  @override
  Future<void> appendToPlaylist(String localPath) async {
    if (_closed) throw StateError('媒体播放已关闭');
    // mpv 的 loadfile append：后续分段进入同一列表，跨段不重新初始化解码器。
    await _player.add(Media(localPath));
  }

  @override
  Future<void> jump(int index) async {
    if (_closed) throw StateError('媒体播放已关闭');
    await _player.jump(index);
  }

  @override
  Future<void> open(String localPath) async {
    if (_closed) throw StateError('媒体播放已关闭');
    _error = null;
    await coordinator.acquire(
      this,
      _pauseForTakeover,
      handsFreeReply: _handsFreeReply,
      start: () async {
        if (!_closed) await _player.open(Media(localPath));
      },
    );
  }

  @override
  Future<void> play() async {
    if (_closed) throw StateError('媒体播放已关闭');
    await coordinator.acquire(
      this,
      _pauseForTakeover,
      handsFreeReply: _handsFreeReply,
      start: () async {
        if (!_closed) await _player.play();
      },
    );
  }

  @override
  Future<void> pause() => coordinator.deactivate(this, _player.pause);

  @override
  Future<void> stop() => coordinator.deactivate(this, _player.stop);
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
      await coordinator.deactivate(this, () async {
        try {
          await _player.pause();
        } finally {
          await _player.dispose();
        }
      });
    } finally {
      super.dispose();
    }
  }
}
