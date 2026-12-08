import 'dart:async';

import 'package:flutter/material.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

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
  bool get attached => _stop != null;
  void replay() => notifyListeners();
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
    this.compactAudio = false,
  });
  final AgentFileItem file;
  final LoadAgentMedia load;
  final MediaPlaybackFactory createPlayer;
  final List<AgentFileItem> siblings;
  final Stream<List<AgentFileItem>>? siblingUpdates;

  /// 可选宿主的明确重播入口，普通预览不注入。
  final AgentMediaPreviewController? controller;

  /// 可选宿主资格：免手页被覆盖或换账号后，在下载/播放器 await 返回处阻止出声。
  /// 普通媒体预览不注入，保持原有策略。
  final bool Function()? playbackActive;

  /// 仅免手回复注入：每次出声前等待关麦，终态在停止/释放媒体租约后通知。
  final Future<bool> Function()? beforePlayback;
  final ValueChanged<AgentMediaPlaybackEnd>? onPlaybackEnded;

  /// 音频可在窄屏滚动区域按内容长高，避免装饰图与固定播放器高度争抢空间。
  /// 普通媒体弹层及视频仍使用原有的有界布局。
  final bool compactAudio;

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
  bool _appending = false;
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller?.addListener(_replay);
    widget.controller?._stop = _stopPlayback;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = widget.playbackActive == null
        ? lifecycle == null || lifecycle == AppLifecycleState.resumed
        : lifecycle != AppLifecycleState.hidden &&
              lifecycle != AppLifecycleState.paused &&
              lifecycle != AppLifecycleState.detached;
    _queue = mediaPlaybackQueue(widget.file, widget.siblings);
    try {
      _player = widget.createPlayer()..addListener(_changed);
      // 只有 TTS 分段队列值得用播放列表：单段预览与视频保持原有单文件打开。
      _playlist = widget.file.ttsKind != null && _player!.supportsPlaylist;
      _player!.setHandsFreeReply(widget.beforePlayback != null);
      _interruptionRevision = _player!.interruptionRevision;
      _updates = widget.siblingUpdates?.listen(_updateQueue);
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
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_replay);
      oldWidget.controller?._stop = null;
      widget.controller?.addListener(_replay);
      widget.controller?._stop = _stopPlayback;
    }
  }

  void _replay() {
    if (!mounted || !_canPlay) return;
    _autoAdvance = true;
    unawaited(_open(0, resetPosition: true));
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
    final updated = mediaPlaybackQueue(widget.file, files);
    final index = updated.indexWhere((f) => f.id == current.id);
    if (index < 0) return;
    setState(() {
      _queue = updated;
      _index = index;
    });
    _prefetch();
    // 新片段晚于上一段完成时到达：只在用户未暂停且前台时继续。
    // 列表模式下追加进同一列表并由 [_appendAhead] 跳到新段，不重新打开。
    if (_player?.completed == true &&
        _autoAdvance &&
        _canPlay &&
        !_loading &&
        _index + 1 < _queue.length) {
      unawaited(_playlist ? _appendAhead(_epoch) : _open(_index + 1));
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
    _endedCallback = widget.onPlaybackEnded;
    setState(() {
      _index = index;
      _loading = true;
      _opened = false;
      _completionHandled = true;
      _error = null;
    });
    final file = _file;
    try {
      await _serial(() async {
        await _player?.stop();
      });
      // 回收上一段后再下载。单段播放只留当前与下一段；列表模式必须保留
      // 已追加进原生列表的段，否则后续段播放时文件已被删除。
      await _cache.retain(_retainedKeys(index));
      final path = await widget.load(file, _cache);
      if (!mounted || epoch != _epoch) return;
      if (path == null) throw StateError('媒体文件不可用');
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
        });
      }
      if (!mounted || epoch != _epoch) return;
      setState(() => _loading = false);
      _prefetch();
      if (_playlist) unawaited(_appendAhead(epoch));
    } catch (error) {
      if (!mounted || epoch != _epoch) return;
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
    if (!mounted || !_canPlay || _index + 1 >= _queue.length) return;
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

  /// 列表模式下需要保留的缓存键：从当前段到已追加末端，多留一段预热。
  Set<String> _retainedKeys(int index) {
    if (!_playlist) {
      return {
        _cacheKey(_queue[index]),
        if (index + 1 < _queue.length) _cacheKey(_queue[index + 1]),
      };
    }
    final end = _appended > index + 1 ? _appended : index + 2;
    return {
      for (var i = index; i < end && i < _queue.length; i++)
        _cacheKey(_queue[i]),
    };
  }

  /// 顺序把后续分段追加进原生播放列表。段间由解码器直接接续，不重新打开，
  /// 因此接缝处没有 stop/open 的起播延迟；下载失败就留给下一次更新重试，
  /// 不打断正在出声的段。
  Future<void> _appendAhead(int epoch) async {
    if (_appending) return;
    _appending = true;
    try {
      while (mounted &&
          epoch == _epoch &&
          _playlist &&
          _appended < _queue.length) {
        final file = _queue[_appended];
        String? path;
        try {
          path = await widget.load(file, _cache);
        } catch (_) {
          // 追加失败不打断正在出声的段：播放到该段前会由 _open 重试并给出提示。
          return;
        }
        if (!mounted || epoch != _epoch || !_playlist) return;
        final localPath = path;
        if (localPath == null) return;
        try {
          await _serial(() async {
            await _player?.appendToPlaylist(localPath);
          });
        } catch (_) {
          // 播放器拒绝追加时不在这里报错；真正播到该位置前会退回逐段打开。
          return;
        }
        if (!mounted || epoch != _epoch) return;
        _appended++;
        final player = _player;
        // 追加发生在列表已经播完之后：播放器停在末尾，跳到新段继续出声。
        if (player != null && player.completed && _autoAdvance && _canPlay) {
          await _serial(() async {
            await player.jump(_appended - 1 - _playlistBase);
            await player.play();
          });
        }
        _prefetch();
      }
    } finally {
      _appending = false;
    }
  }

  /// 队列里已有对应段时直接跳转（列表内跳段不重新下载）；否则交给 [_open]。
  bool _jumpTo(int index) {
    final player = _player;
    if (!_playlist || player == null || _loading) return false;
    if (index < _playlistBase || index >= _appended) return false;
    _autoAdvance = true;
    _completionHandled = false;
    setState(() => _index = index);
    unawaited(
      _command(() async {
        await player.jump(index - _playlistBase);
        if (_canPlay && !player.playing) await player.play();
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
        unawaited(_cache.retain(_retainedKeys(index)));
      }
    }
    if (!_loading && player.completed && !_completionHandled) {
      // 列表模式下队列还有段没追加：先追加并跳过去，不能当作整段播完。
      if (_playlist && _appended < _queue.length) {
        _completionHandled = true;
        unawaited(
          _appendAhead(_epoch).then((_) {
            if (!mounted || !_playlist) return;
            final current = _player;
            if (current == null) return;
            if (_appended < _queue.length && _appending) {
              // 追加仍在进行，等它跳到新段后再判断是否播完。
              _completionHandled = false;
              return;
            }
            if (current.completed && _autoAdvance && _canPlay) {
              unawaited(_end(AgentMediaPlaybackEnd.completed, _epoch));
            } else {
              _completionHandled = false;
            }
          }),
        );
        return;
      }
      _completionHandled = true;
      // 所有段都已在原生列表里：整个列表播完就是终态，不能再按「下一段」重开。
      if (_playlist) {
        if (_autoAdvance && _canPlay) {
          unawaited(_end(AgentMediaPlaybackEnd.completed, _epoch));
        }
        setState(() {});
        return;
      }
      if (_autoAdvance && _canPlay && _index + 1 < _queue.length) {
        unawaited(_open(_index + 1));
        return;
      }
      if (_index + 1 == _queue.length && _autoAdvance && _canPlay) {
        unawaited(_end(AgentMediaPlaybackEnd.completed, _epoch));
      }
    }
    setState(() {});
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
    return Padding(
      key: const ValueKey('agent-media-preview'),
      padding: const EdgeInsets.all(SpbSpacing.lg),
      child: Column(
        mainAxisSize: compactAudio ? MainAxisSize.min : MainAxisSize.max,
        children: [
          if (!compactAudio)
            Expanded(
              child: video && player != null
                  ? player.buildVideo()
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
          if (_queue.length > 1) Text('第 ${_index + 1} / ${_queue.length} 段'),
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
              final buttons = compactAudio
                  ? Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: controls
                          .map(
                            (control) => ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 48,
                              ),
                              child: control,
                            ),
                          )
                          .toList(),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: controls,
                    );
              final time = Text('${_time(position)} / ${_time(duration)}');
              return compact || compactAudio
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
