import 'dart:async';

import 'package:flutter/material.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_ui/spb_ui.dart';

/// 鉴权下载由 app 装配；缓存和原生播放只接收本地路径。
typedef LoadAgentMedia = Future<String?> Function(
  AgentFileItem file,
  MediaFileCache cache,
);

/// 从 UFS 拉取可播放媒体到缓存；TTS 自动播报与控制台预览共用同一规则。
///
/// 只接受未删除、带 UFS id 的文件；超过缓存上限时抛出
/// [MediaCacheLimitException]，由预览组件转成可读提示。
Future<String?> loadAgentMediaFromUfs({
  required UfsApi ufs,
  required AgentFileItem file,
  required MediaFileCache cache,
}) async {
  final fileId = file.ufsFileId;
  if (fileId == null || fileId.isEmpty || file.isDeleted) return null;
  if ((file.sizeBytes ?? 0) > cache.maxBytes) {
    throw const MediaCacheLimitException();
  }
  return cache.load(
    key: '$fileId:${file.contentRevision}',
    extension: fileExtensionOf(file.fileName),
    download: () async => (await ufs.downloadStream(fileId)).bytes,
  );
}

/// 宿主的明确重播请求；每次从队列首段开始，不重新取得回复或合成。
enum AgentMediaPlaybackEnd { completed, paused, failed, interrupted }

class AgentMediaPreviewController extends ChangeNotifier {
  Future<void> Function()? _stop;
  Future<void> Function(int index)? _playIndex;
  bool get attached => _stop != null;
  void replay() => notifyListeners();

  /// 跳到队列中的指定段（0-based）；越界或未挂载时为空操作。
  Future<void> playIndex(int index) =>
      _playIndex?.call(index) ?? Future<void>.value();
  Future<void> stop() => _stop?.call() ?? Future<void>.value();
}

/// 音视频与 TTS 共用控制条。页面只在用户打开后创建一个播放器，关闭即释放。
class AgentMediaPreview extends StatefulWidget {
  const AgentMediaPreview({
    super.key,
    required this.file,
    required this.load,
    required this.createPlayer,
    this.siblings = const [],
    this.siblingUpdates,
    this.playbackActive,
    this.controller,
    this.beforePlayback,
    this.onPlaybackEnded,
    this.onPlaybackChanged,
    this.compactAudio = false,
    this.compactActions = const [],
    this.awaitingAudio = false,
    this.orderedTts = false,
  });
  final AgentFileItem file;
  final LoadAgentMedia load;
  final MediaPlaybackFactory createPlayer;
  final List<AgentFileItem> siblings;
  final Stream<List<AgentFileItem>>? siblingUpdates;

  /// 服务端仍可能追加音频，当前队列耗尽时等待，不通知整轮完成。
  final bool awaitingAudio;

  /// 免手页串联思考播报与正文，按宿主给定的顺序播放。
  final bool orderedTts;

  /// 可选宿主的明确重播入口，普通预览不注入。
  final AgentMediaPreviewController? controller;

  /// 可选宿主资格：免手页被覆盖或换账号后，在下载/播放器 await 返回处阻止出声。
  /// 普通媒体预览不注入，保持原有策略。
  final bool Function()? playbackActive;

  /// 仅免手回复注入：每次出声前等待关麦，终态在停止/释放媒体租约后通知。
  final Future<bool> Function()? beforePlayback;
  final ValueChanged<AgentMediaPlaybackEnd>? onPlaybackEnded;

  /// 播放状态/位置变化时通知宿主，供头像嘴巴与喇叭跟随真实播放进度。
  final void Function(bool playing, Duration position, Duration duration)?
  onPlaybackChanged;

  /// 音频可在窄屏滚动区域按内容长高，避免装饰图与固定播放器高度争抢空间。
  /// 普通媒体弹层及视频仍使用原有的有界布局。
  final bool compactAudio;
  final List<Widget> compactActions;

  @override
  State<AgentMediaPreview> createState() => _AgentMediaPreviewState();
}

class _AgentMediaPreviewState extends State<AgentMediaPreview>
    with WidgetsBindingObserver {
  final _cache = MediaFileCache();
  MediaPlayback? _player;
  StreamSubscription<List<AgentFileItem>>? _updates;
  late List<AgentFileItem> _queue;
  int _index = 0;
  int _epoch = 0;

  /// TTS 分段交给原生播放列表连续播放：段间由解码器直接接续，
  /// 不再每段 stop/open（那是分段之间「停半拍」的来源）。
  bool _playlist = false;

  /// 播放列表在队列中的起始序号（从中间某段开始播放时非 0）。
  int _playlistBase = 0;

  /// 已追加进原生播放列表的队列前缀末端（不含）。
  int _appended = 0;
  Future<void>? _appendTask;
  int? _appendEpoch;
  bool _loading = true;
  bool _foreground = true;
  bool _opened = false;
  bool _completionHandled = false;
  bool _autoAdvance = true;
  String? _error;
  Future<void> _operations = Future.value();
  int _endEpoch = -1;
  int _interruptionRevision = 0;
  ValueChanged<AgentMediaPlaybackEnd>? _endedCallback;

  bool get _canPlay => _foreground && (widget.playbackActive?.call() ?? true);

  AgentFileItem get _file => _queue[_index];
  String _cacheKey(AgentFileItem file) =>
      '${file.ufsFileId}:${file.contentRevision}';

  /// 把当前分段串联状态写进诊断探针。
  ///
  /// 非播放列表模式不维护 `_appended`，用「已加载到第几段」代替，
  /// 否则报告里恒为 0 会被误读成「一段都没加载」。
  void _trace(String stage, {String? outcome}) => MediaPlaybackTrace.record(
    stage: stage,
    queue: _queue.length,
    appended: _playlist ? _appended : _index + 1,
    index: _index,
    playlist: _playlist,
    outcome: outcome,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller?.addListener(_replay);
    widget.controller?._stop = _stopPlayback;
    widget.controller?._playIndex = _playIndex;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = widget.playbackActive == null
        ? lifecycle == null || lifecycle == AppLifecycleState.resumed
        : lifecycle != AppLifecycleState.hidden &&
              lifecycle != AppLifecycleState.paused &&
              lifecycle != AppLifecycleState.detached;
    _queue = mediaPlaybackQueue(
      widget.file,
      widget.siblings,
      orderedTts: widget.orderedTts,
    );
    try {
      _player = widget.createPlayer()..addListener(_changed);
      // 只有 TTS 分段队列值得用播放列表：单段预览与视频保持原有单文件打开。
      _playlist = widget.file.ttsKind != null && _player!.supportsPlaylist;
      _player!.setHandsFreeReply(widget.beforePlayback != null);
      _interruptionRevision = _player!.interruptionRevision;
      _updates = widget.siblingUpdates?.listen(_updateQueue);
      _trace('初始化');
      unawaited(_open(0));
    } catch (_) {
      // 初始化错误转换为页面提示，底层路径与平台错误不直接展示。
      _loading = false;
      _error = '无法初始化播放器，请下载文件后使用系统播放器打开';
      _endedCallback = widget.onPlaybackEnded;
      scheduleMicrotask(() => _end(AgentMediaPlaybackEnd.failed, _epoch));
    }
  }

  @override
  void didUpdateWidget(covariant AgentMediaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.awaitingAudio &&
        !widget.awaitingAudio &&
        _player?.completed == true &&
        _autoAdvance) {
      _completionHandled = false;
      scheduleMicrotask(_changed);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_replay);
      oldWidget.controller?._stop = null;
      oldWidget.controller?._playIndex = null;
      widget.controller?.addListener(_replay);
      widget.controller?._stop = _stopPlayback;
      widget.controller?._playIndex = _playIndex;
    }
  }

  void _replay() {
    if (!mounted || !_canPlay) return;
    _autoAdvance = true;
    unawaited(_open(0, resetPosition: true));
  }

  Future<void> _playIndex(int index) async {
    if (!mounted || !_canPlay || index < 0 || index >= _queue.length) return;
    _autoAdvance = true;
    if (_jumpTo(index)) return;
    await _open(index, resetPosition: true);
  }

  Future<void> _stopPlayback() async {
    ++_epoch;
    _autoAdvance = false;
    await _serial(() async {
      await _player?.stop();
    });
  }

  Future<void> _end(AgentMediaPlaybackEnd outcome, int epoch) async {
    if (!mounted ||
        epoch != _epoch ||
        _endEpoch == epoch ||
        _endedCallback == null) {
      return;
    }
    _endEpoch = epoch;
    _autoAdvance = false;
    _trace('结束', outcome: outcome.name);
    final callback = _endedCallback;
    try {
      await _serial(() async {
        await _player?.stop();
      });
    } catch (_) {
      // 停止失败不能自动开麦；宿主提供显式恢复入口。
      outcome = AgentMediaPlaybackEnd.failed;
    }
    if (mounted && epoch == _epoch) callback?.call(outcome);
  }

  void _updateQueue(List<AgentFileItem> files) {
    if (!mounted) return;
    final current = _file;
    final updated = mediaPlaybackQueue(
      widget.file,
      files,
      orderedTts: widget.orderedTts,
    );
    final index = updated.indexWhere((f) => f.id == current.id);
    if (index < 0) return;
    setState(() {
      _queue = updated;
      _index = index;
    });
    _trace('队列更新');
    _prefetch();
    if (_playlist && _opened && !_loading && _autoAdvance && _canPlay) {
      // 当前段仍在播放时就追加晚到分段；已经到列表末尾则等追加结果再判终态。
      if (_player?.completed == true) {
        _completionHandled = false;
        _changed();
      } else {
        unawaited(_appendAhead(_epoch));
      }
    } else if (!_playlist &&
        _player?.completed == true &&
        _autoAdvance &&
        _canPlay &&
        !_loading &&
        _index + 1 < _queue.length) {
      unawaited(_open(_index + 1));
    }
  }

  Future<void> _serial(Future<void> Function() action) {
    final task = _operations.then((_) => action());
    _operations = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<void> _open(int index, {bool resetPosition = false}) async {
    if (!mounted || index < 0 || index >= _queue.length) return;
    final epoch = ++_epoch;
    _autoAdvance = true;
    _endEpoch = -1;
    _endedCallback = widget.onPlaybackEnded;
    setState(() {
      _index = index;
      _loading = true;
      _opened = false;
      _completionHandled = true;
      _error = null;
    });
    final file = _file;
    final loadStarted = Stopwatch()..start();
    try {
      await _serial(() async {
        await _player?.stop();
      });
      // 原生列表的回跳仍依赖已经播过的文件，列表成员保留到关闭预览。
      // 缓存总量仍受 MediaFileCache 的 512 MiB 上限约束。
      await _cache.retain(_retainedKeys(index));
      final path = await widget.load(file, _cache);
      if (!mounted || epoch != _epoch) return;
      if (path == null || path.isEmpty) throw StateError('媒体文件不可用');
      // 首次出声延迟观测：从开始拉取到本地可播文件就绪的毫秒数。
      // 只记序号、队列长度与耗时，不记路径或文件名。
      SpbLog.debug('语音加载完成', {
        'index': index,
        'queue': _queue.length,
        'ms': loadStarted.elapsedMilliseconds,
      });
      if (_canPlay) {
        final ready =
            await (widget.beforePlayback?.call() ?? Future.value(true));
        if (!mounted || epoch != _epoch || !ready || !_canPlay) return;
        await _serial(() async {
          if (!mounted || epoch != _epoch || !_canPlay) return;
          if (_playlist) {
            await _player!.openPlaylist([path]);
            _playlistBase = index;
            _appended = index + 1;
          } else {
            await _player!.open(path);
          }
          if (!mounted || epoch != _epoch || !_canPlay) {
            await _player!.pause();
            return;
          }
          if (resetPosition) {
            await _player!.seek(Duration.zero);
            if (!mounted || epoch != _epoch || !_canPlay) {
              await _player!.pause();
              return;
            }
          }
          _opened = true;
          _completionHandled = false;
          _trace('起播');
        });
      }
      if (!mounted || epoch != _epoch) return;
      setState(() => _loading = false);
      _prefetch();
      if (_playlist) unawaited(_appendAhead(epoch));
    } catch (error) {
      if (!mounted || epoch != _epoch) return;
      _trace('起播失败', outcome: 'failed');
      setState(() {
        _loading = false;
        _error = error is MediaCacheLimitException
            ? '媒体缓存超过 512 MiB，请下载后使用系统播放器打开'
            : '媒体加载或播放失败，请重试或下载后打开';
      });
      unawaited(_end(AgentMediaPlaybackEnd.failed, epoch));
    }
  }

  void _prefetch() {
    if (_playlist || !mounted || !_canPlay || _index + 1 >= _queue.length) {
      return;
    }
    final next = _queue[_index + 1];
    unawaited(
      widget
          .load(next, _cache)
          .then<void>(
            (_) {},
            onError: (Object _, StackTrace _) {
              /* 下一段播放时提供重试反馈。 */
            },
          ),
    );
  }

  /// 单文件模式只留当前与下一段；原生列表保留全部成员以支持上一段/重播。
  Set<String> _retainedKeys(int index) {
    if (_playlist) return {for (final file in _queue) _cacheKey(file)};
    return {
      _cacheKey(_queue[index]),
      if (index + 1 < _queue.length) _cacheKey(_queue[index + 1]),
    };
  }

  /// 同一轮共享追加任务；重播的新轮不会被上一轮悬挂的下载吞掉触发。
  Future<void> _appendAhead(int epoch) {
    if (_appendEpoch == epoch && _appendTask != null) return _appendTask!;
    late final Future<void> task;
    task = _appendSegments(epoch).whenComplete(() {
      if (identical(_appendTask, task)) {
        _appendTask = null;
        _appendEpoch = null;
      }
    });
    _appendEpoch = epoch;
    _appendTask = task;
    return task;
  }

  Future<void> _appendSegments(int epoch) async {
    try {
      while (mounted &&
          epoch == _epoch &&
          _playlist &&
          _opened &&
          _autoAdvance &&
          _canPlay &&
          _appended < _queue.length) {
        final file = _queue[_appended];
        final loadStarted = Stopwatch()..start();
        final path = await widget.load(file, _cache);
        if (!mounted || epoch != _epoch) return;
        if (path == null || path.isEmpty) throw StateError('媒体文件不可用');
        SpbLog.debug('语音分段加载完成', {
          'part': _appended + 1,
          'queue': _queue.length,
          'ms': loadStarted.elapsedMilliseconds,
        });
        await _serial(() async {
          // stop/重播可能已排在下载之后；不能把旧段追加进新一轮列表。
          if (!mounted || epoch != _epoch) return;
          await _player!.appendToPlaylist(path);
        });
        if (!mounted || epoch != _epoch) return;
        _appended++;
        _trace('追加');
        // 段号标签要立刻反映「后续段已就位」；不能等播放器下一次状态回调。
        setState(() {});
        final player = _player!;
        if (player.completed && _autoAdvance && _canPlay) {
          await _serial(() async {
            if (!mounted || epoch != _epoch || !_autoAdvance || !_canPlay) {
              return;
            }
            await player.jump(_appended - 1 - _playlistBase);
            if (mounted && epoch == _epoch && _autoAdvance && _canPlay) {
              await player.play();
            }
          });
        }
        if (mounted && epoch == _epoch && _error != null) {
          setState(() => _error = null);
        }
      }
    } catch (error) {
      if (!mounted || epoch != _epoch) return;
      _trace('追加失败', outcome: 'failed');
      // 当前段可以继续出声；播到列表末尾后由 _finishPlaylist 上报失败，
      // 不能因未追加的段不存在于原生列表，就误报整轮播放完成。
      setState(() {
        _error = error is MediaCacheLimitException
            ? '媒体缓存超过 512 MiB，请下载后使用系统播放器打开'
            : '后续语音加载或播放失败，请重试';
      });
    }
  }

  Future<void> _finishPlaylist(int epoch) async {
    await _appendAhead(epoch);
    if (!mounted || epoch != _epoch || !_autoAdvance || !_canPlay) return;
    if (_player?.completed != true) {
      _completionHandled = false;
      return;
    }
    final complete = _appended == _queue.length && _error == null;
    _trace('播完', outcome: complete ? 'completed' : 'failed');
    if (complete && widget.awaitingAudio) return;
    if (!complete) {
      setState(() => _error ??= '后续语音加载或播放失败，请重试');
    }
    await _end(
      complete ? AgentMediaPlaybackEnd.completed : AgentMediaPlaybackEnd.failed,
      epoch,
    );
  }

  /// 队列里已有对应段时直接跳转（列表内跳段不重新下载）；否则交给 [_open]。
  bool _jumpTo(int index) {
    final player = _player;
    if (!_playlist || player == null || _loading || !_canPlay) return false;
    if (index < _playlistBase || index >= _appended) return false;
    final epoch = _epoch;
    _autoAdvance = true;
    _completionHandled = true;
    setState(() => _index = index);
    _trace('跳段');
    unawaited(
      _command(() async {
        if (!mounted || epoch != _epoch || !_canPlay) return;
        final ready =
            await (widget.beforePlayback?.call() ?? Future.value(true));
        if (!mounted || epoch != _epoch || !ready || !_canPlay) return;
        _endedCallback = widget.onPlaybackEnded;
        _endEpoch = -1;
        await player.jump(index - _playlistBase);
        if (!mounted || epoch != _epoch || !_canPlay) return;
        _completionHandled = false;
        if (!player.playing) await player.play();
        unawaited(_appendAhead(epoch));
      }),
    );
    return true;
  }

  void _changed() {
    if (!mounted) return;
    final player = _player!;
    if (player.interruptionRevision != _interruptionRevision) {
      _interruptionRevision = player.interruptionRevision;
      unawaited(_end(AgentMediaPlaybackEnd.interrupted, _epoch));
    } else if (player.error != null) {
      unawaited(_end(AgentMediaPlaybackEnd.failed, _epoch));
    }
    if (_playlist && !_loading) {
      // 列表内自动换段不会重新打开播放器，段序号要跟着原生列表走，
      // 否则「第 n / m 段」和缓存回收窗口会停在起播段。
      final index = _playlistBase + player.playlistIndex;
      if (index != _index && index >= 0 && index < _queue.length) {
        _index = index;
      }
    }
    if (!_loading && player.completed && !_completionHandled) {
      _completionHandled = true;
      if (_playlist) {
        unawaited(_finishPlaylist(_epoch));
        setState(() {});
        return;
      }
      if (_autoAdvance && _canPlay && _index + 1 < _queue.length) {
        unawaited(_open(_index + 1));
        return;
      }
      if (_index + 1 == _queue.length &&
          _autoAdvance &&
          _canPlay &&
          !widget.awaitingAudio) {
        unawaited(_end(AgentMediaPlaybackEnd.completed, _epoch));
      }
    }
    setState(() {});
    widget.onPlaybackChanged?.call(
      player.playing,
      player.position,
      player.duration,
    );
  }

  Future<void> _command(Future<void> Function() action) async {
    try {
      await _serial(action);
    } catch (_) {
      // 操作错误转换为可读提示，不把插件异常带进用户界面。
      if (mounted) setState(() => _error = '播放操作失败，请重试');
      unawaited(_end(AgentMediaPlaybackEnd.failed, _epoch));
    }
  }

  void _toggle() {
    final player = _player;
    if (player == null || _loading || !_canPlay) return;
    if (player.playing) {
      _autoAdvance = false;
      final epoch = _epoch;
      unawaited(
        _command(player.pause)
            .then((_) => _end(AgentMediaPlaybackEnd.paused, epoch)),
      );
    } else {
      _autoAdvance = true;
      if (!_opened || _error != null || player.error != null) {
        unawaited(_open(_index));
      } else {
        unawaited(
          _command(() async {
            if (!_canPlay) return;
            final ready =
                await (widget.beforePlayback?.call() ?? Future.value(true));
            if (!mounted || !ready || !_canPlay) return;
            _endedCallback = widget.onPlaybackEnded;
            _endEpoch = -1;
            if (player.completed) {
              // 列表播完后重播整段语音（回到列表首段），单文件回到零位。
              if (_playlist) {
                await player.jump(0);
              } else {
                await player.seek(Duration.zero);
              }
            }
            if (!_canPlay) return;
            _completionHandled = false;
            await player.play();
          }),
        );
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 免手页由宿主提供资格；inactive 只是过渡，保留上次状态。
    if (widget.playbackActive != null && state == AppLifecycleState.inactive) {
      return;
    }
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _autoAdvance = false;
      unawaited(
        _command(() async {
          await _player?.pause();
        }),
      );
    }
  }

  @override
  void dispose() {
    ++_epoch;
    WidgetsBinding.instance.removeObserver(this);
    widget.controller?.removeListener(_replay);
    widget.controller?._stop = null;
    widget.controller?._playIndex = null;
    unawaited(_updates?.cancel());
    final player = _player;
    player?.removeListener(_changed);
    // 必须先关播放器，再删除正在播放的文件（Windows 不允许删除打开中的文件）。
    unawaited(
      _operations.then((_) async {
        try {
          await player?.close();
        } finally {
          await _cache.close();
        }
      }),
    );
    super.dispose();
  }

  static String _time(Duration value) {
    final seconds = value.inSeconds;
    final minutes = seconds ~/ 60;
    return '$minutes:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final player = _player;
    final error = _error ?? player?.error;
    final video =
        resolvePlayableMedia(
          mimeType: _file.mimeType,
          fileName: _file.fileName,
        ) ==
        PlayableMediaKind.video;
    final compactAudio = widget.compactAudio && !video;
    final duration = player?.duration ?? Duration.zero;
    final position = player?.position ?? Duration.zero;
    final maximum = duration.inMilliseconds.toDouble();
    if (compactAudio) {
      final narration = _file.ttsKind == TtsStreamKind.narration;
      final segment = _queue.length > 1
          ? '第 ${_index + 1} / ${_queue.length} 段'
          : '';
      void jump(int index) {
        if (!_jumpTo(index)) unawaited(_open(index));
      }

      return Row(
        key: const ValueKey('agent-media-preview'),
        children: [
          IconButton(
            key: const ValueKey('media-play-pause'),
            tooltip: player?.playing == true ? '暂停播放' : '播放',
            onPressed: _loading || player == null ? null : _toggle,
            icon: Icon(
              player?.playing == true ? Icons.pause : Icons.play_arrow,
            ),
          ),
          Expanded(
            child: _loading || player?.buffering == true
                ? const LinearProgressIndicator()
                : Slider(
                    key: const ValueKey('media-seek'),
                    semanticFormatterCallback: (value) =>
                        '$segment ${_time(Duration(milliseconds: value.round()))}',
                    value: maximum > 0
                        ? position.inMilliseconds.toDouble().clamp(0, maximum)
                        : 0,
                    max: maximum > 0 ? maximum : 1,
                    onChanged: _opened && maximum > 0
                        ? (value) => unawaited(
                            _command(
                              () => player!.seek(
                                Duration(milliseconds: value.round()),
                              ),
                            ),
                          )
                        : null,
                  ),
          ),
          ...widget.compactActions,
          MenuAnchor(
            menuChildren: [
              MenuItemButton(
                onPressed: null,
                child: Text(
                  '${narration ? '思考旁白' : '回复语音'} $segment ${_time(position)} / ${_time(duration)}',
                  // 位置每秒变：等宽数字不让时间戳左右抖。
                  style: SpbType.numeric(textTheme),
                ),
              ),
              if (_queue.length > 1) ...[
                MenuItemButton(
                  key: const ValueKey('media-previous'),
                  onPressed: !_loading && _index > 0
                      ? () => jump(_index - 1)
                      : null,
                  child: const Text('上一段'),
                ),
                MenuItemButton(
                  key: const ValueKey('media-next'),
                  onPressed: !_loading && _index + 1 < _queue.length
                      ? () => jump(_index + 1)
                      : null,
                  child: const Text('下一段'),
                ),
              ],
              for (final rate in [0.75, 1.0, 1.25, 1.5, 2.0])
                MenuItemButton(
                  onPressed: player == null || _loading
                      ? null
                      : () => unawaited(_command(() => player.setRate(rate))),
                  child: Text('$rate×'),
                ),
            ],
            builder: (context, menu, _) => IconButton(
              key: const ValueKey('media-rate'),
              tooltip: '分段与播放速度',
              icon: const Icon(Icons.tune),
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
          ),
        ],
      );
    }
    return Padding(
      key: const ValueKey('agent-media-preview'),
      padding: const EdgeInsets.all(SpbSpacing.lg),
      child: Column(
        children: [
          Expanded(
            child: video && player != null
                ? player.buildVideo()
                // 图标守卫豁免：媒体占位块的中心图标，尺寸跟着占位块
                // 高度走（非令牌档位），改它要同时调占位块。
                : const Center(child: Icon(Icons.graphic_eq, size: 72)),
          ),
          if (_loading || player?.buffering == true)
            const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.all(SpbSpacing.sm),
              child: Text(error, key: const ValueKey('media-playback-error')),
            ),
          Text(
            _file.displayName.isEmpty ? _file.fileName : _file.displayName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (_queue.length > 1)
            Text(
              // 「已加载」只在原生列表下有意义：它落后于总段数时，说明后续
              // 分段还没下载/追加成功，这正是「只播了第一段」的现场证据。
              _playlist && _appended < _queue.length
                  ? '第 ${_index + 1} / ${_queue.length} 段 · 已加载 $_appended'
                  : '第 ${_index + 1} / ${_queue.length} 段',
              key: const ValueKey('media-segment-label'),
              style: SpbType.numeric(textTheme),
            ),
          Slider(
            key: const ValueKey('media-seek'),
            value: maximum > 0
                ? position.inMilliseconds.toDouble().clamp(0, maximum)
                : 0,
            max: maximum > 0 ? maximum : 1,
            onChanged: !_loading && _opened && maximum > 0
                ? (value) => unawaited(
                    _command(
                      () => player!.seek(Duration(milliseconds: value.round())),
                    ),
                  )
                : null,
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 420;
              final controls = [
                IconButton(
                  key: const ValueKey('media-previous'),
                  tooltip: '上一段',
                  onPressed: !_loading && _index > 0
                      ? () {
                          if (!_jumpTo(_index - 1)) {
                            unawaited(_open(_index - 1));
                          }
                        }
                      : null,
                  icon: const Icon(Icons.skip_previous),
                ),
                IconButton(
                  key: const ValueKey('media-play-pause'),
                  tooltip: player?.playing == true ? '暂停' : '播放',
                  onPressed: _loading || player == null ? null : _toggle,
                  icon: Icon(
                    player?.playing == true ? Icons.pause : Icons.play_arrow,
                  ),
                ),
                IconButton(
                  key: const ValueKey('media-next'),
                  tooltip: '下一段',
                  onPressed: !_loading && _index + 1 < _queue.length
                      ? () {
                          if (!_jumpTo(_index + 1)) {
                            unawaited(_open(_index + 1));
                          }
                        }
                      : null,
                  icon: const Icon(Icons.skip_next),
                ),
                PopupMenuButton<double>(
                  popUpAnimationStyle: spbOverlayAnimationStyle(context),
                  key: const ValueKey('media-rate'),
                  tooltip: '播放速度',
                  enabled: player != null && !_loading,
                  onSelected: (value) =>
                      unawaited(_command(() => player!.setRate(value))),
                  itemBuilder: (_) => [
                    for (final rate in [0.75, 1.0, 1.25, 1.5, 2.0])
                      PopupMenuItem(value: rate, child: Text('$rate×')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.all(SpbSpacing.sm),
                    child: Text('${player?.rate ?? 1.0}×'),
                  ),
                ),
              ];
              final buttons = Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: controls,
              );
              final time = Text(
                '${_time(position)} / ${_time(duration)}',
                style: SpbType.numeric(textTheme),
              );
              return compact
                  ? Column(children: [time, buttons])
                  : Row(children: [time, const Spacer(), buttons]);
            },
          ),
          if (error != null && player != null)
            TextButton(
              key: const ValueKey('media-retry'),
              onPressed: _loading ? null : () => unawaited(_open(_index)),
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }
}
