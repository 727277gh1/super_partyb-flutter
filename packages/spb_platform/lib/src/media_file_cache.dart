import 'dart:async';
import 'dart:io';

/// 一次媒体预览拥有一个缓存；只保存当前及下一段，关闭预览即取消下载并删除。
/// 文件名由本地产生，远端路径不能成为磁盘路径。
class MediaFileCache {
  MediaFileCache({this.maxBytes = 512 * 1024 * 1024});

  final int maxBytes;
  final Map<String, Future<String>> _loads = {};
  final Map<String, int> _sizes = {};
  final Map<String, StreamIterator<List<int>>> _readers = {};
  final Map<String, String> _paths = {};
  Future<Directory>? _directory;
  bool _closed = false;
  int _bytes = 0;
  int _sequence = 0;

  Future<String> load({
    required String key,
    required String extension,
    required Future<Stream<List<int>>> Function() download,
  }) {
    if (_closed) return Future.error(StateError('媒体预览已关闭'));
    return _loads.putIfAbsent(key, () => _load(key, extension, download));
  }

  Future<String> _load(
    String key,
    String extension,
    Future<Stream<List<int>>> Function() download,
  ) async {
    _directory ??= Directory.systemTemp.createTemp('spb-media-');
    final directory = await _directory!;
    final ext = RegExp(r'^\.[a-zA-Z0-9]{1,8}$').hasMatch(extension)
        ? extension
        : '.bin';
    final path = '${directory.path}${Platform.pathSeparator}${_sequence++}$ext';
    _paths[key] = path;
    final partial = File('$path.part');
    IOSink? sink;
    StreamIterator<List<int>>? reader;
    try {
      if (_closed) throw StateError('媒体预览已关闭');
      final stream = await download();
      reader = StreamIterator(stream);
      _readers[key] = reader;
      if (_closed) throw StateError('媒体预览已关闭');
      sink = partial.openWrite();
      // 立即监听写入错误，避免磁盘满时产生未处理的异步异常。
      final written = sink.done;
      unawaited(
        written.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
      while (await reader.moveNext()) {
        if (_closed) throw StateError('媒体预览已关闭');
        final chunk = reader.current;
        if (_bytes + chunk.length > maxBytes) {
          throw const MediaCacheLimitException();
        }
        _bytes += chunk.length;
        _sizes[key] = (_sizes[key] ?? 0) + chunk.length;
        sink.add(chunk);
        // 对磁盘施加背压，视频不能在 Dart 堆内积成整份文件。
        await sink.flush();
      }
      await sink.close();
      sink = null;
      if (_closed) throw StateError('媒体预览已关闭');
      if ((_sizes[key] ?? 0) == 0) throw StateError('媒体文件为空');
      await partial.rename(path);
      return path;
    } catch (_) {
      // 回滚未完成下载的缓存账目，原始错误继续交给预览页处理。
      final _ = _loads.remove(key);
      _paths.remove(key);
      _bytes -= _sizes.remove(key) ?? 0;
      rethrow;
    } finally {
      _readers.remove(key);
      await reader?.cancel();
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          /* 原始写入错误由 load 报告。 */
        }
      }
      if (await partial.exists()) await partial.delete();
    }
  }

  /// 只在播放器不再使用上一段后回收它；保留下一段预取结果。
  Future<void> retain(Set<String> keys) async {
    for (final key in _loads.keys.toList()) {
      if (keys.contains(key)) continue;
      final load = _loads.remove(key)!;
      await _readers[key]?.cancel();
      try {
        await load;
      } catch (_) {
        /* 失败任务也必须回收。 */
      }
      _bytes -= _sizes.remove(key) ?? 0;
      final path = _paths.remove(key);
      if (path != null && await File(path).exists()) await File(path).delete();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await Future.wait(_readers.values.toList().map((r) => r.cancel()));
    for (final load in _loads.values.toList()) {
      try {
        await load;
      } catch (_) {
        /* 关闭导致的取消不再反馈给已退出页面。 */
      }
    }
    final directory = await _directory;
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
    _loads.clear();
    _paths.clear();
    _sizes.clear();
    _bytes = 0;
  }
}

class MediaCacheLimitException implements Exception {
  const MediaCacheLimitException();
}
