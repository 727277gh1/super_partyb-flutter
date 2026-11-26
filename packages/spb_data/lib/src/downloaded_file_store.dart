import 'dart:convert';
import 'dart:io';

import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

/// 两个下载入口共用持久化记录；只记录成功落盘的文件，不参与同步游标。
class DownloadedFileStore {
  DownloadedFileStore(
    this._downloadsDirectory, {
    this.legacyDownloadsDirectory,
  });

  final Future<Directory> Function() _downloadsDirectory;
  final Future<Directory> Function()? legacyDownloadsDirectory;
  final _entries = <String, Map<String, UfsFileEntry>>{};
  Future<void> _writes = Future<void>.value();

  bool _validGroupId(String groupId) =>
      isValidPathSegment(groupId) && !groupId.contains('/');

  File _child(Directory root, String relativePath) => File.fromUri(
    root.uri.resolve(
      relativePath.split('/').map(Uri.encodeComponent).join('/'),
    ),
  );

  Future<Map<String, UfsFileEntry>> _load(String groupId) async {
    if (!_validGroupId(groupId)) return {};
    final cached = _entries[groupId];
    if (cached != null) return cached;
    final entries = <String, UfsFileEntry>{};
    try {
      final root = await _downloadsDirectory();
      final index = _child(root, '.index/$groupId.json');
      if (await index.exists()) {
        final decoded = jsonDecode(await index.readAsString()) as List<dynamic>;
        for (final value in decoded) {
          final file = UfsFileEntry.fromJson(value as Map<String, dynamic>);
          if (file.id.isNotEmpty &&
              groupRelativePath(file.path, groupId) != null) {
            entries[file.id] = file;
          }
        }
      }
    } on Object catch (e) {
      SpbLog.warn('读取下载记录失败', {'error': '$e'});
    }
    return _entries.putIfAbsent(groupId, () => entries);
  }

  /// 保留 group 内目录结构，并串行提交索引，避免同时下载时互相覆盖记录。
  Future<String> save(
    String groupId,
    UfsFileEntry file,
    List<int> bytes,
  ) async {
    final rel = groupRelativePath(file.path, groupId);
    if (!_validGroupId(groupId) ||
        rel == null ||
        file.id.isEmpty ||
        file.isDirectory ||
        file.isDeleted) {
      throw ArgumentError('无效的交付物下载路径');
    }
    final result = _writes.then((_) async {
      final entries = await _load(groupId);
      final root = await _downloadsDirectory();
      final target = _child(root, 'deliverables/$groupId/$rel');
      await target.parent.create(recursive: true);
      final part = File('${target.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(target.path);
      // 同路径换了 UFS id 时，旧身份不能再读到新文件的内容。
      final updated = Map<String, UfsFileEntry>.of(entries)
        ..removeWhere(
          (_, entry) => groupRelativePath(entry.path, groupId) == rel,
        )
        ..[file.id] = file;
      final index = _child(root, '.index/$groupId.json');
      await index.parent.create(recursive: true);
      final indexPart = File('${index.path}.part');
      await indexPart.writeAsString(
        jsonEncode([
          for (final entry in updated.values)
            {
              'id': entry.id,
              'path': entry.path,
              'name': entry.name,
              'size': entry.size,
              'mime_type': entry.mimeType,
              'created_at': entry.createdAt?.toIso8601String(),
              'updated_at':
                  entry.updatedAtRaw ?? entry.updatedAt?.toIso8601String(),
              'metadata_json': entry.metadata,
            },
        ]),
        flush: true,
      );
      await indexPart.rename(index.path);
      _entries[groupId] = updated;
      return target.path;
    });
    _writes = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        // 错误由本次调用方接收，不能让失败阻塞后续下载。
      },
    );
    return result;
  }

  /// 同时兼容升级前两个下载目录；索引存在时必须按 UFS id 匹配。
  Future<String?> localPath(String groupId, UfsFileEntry file) async {
    if (file.isDeleted || file.id.isEmpty) return null;
    final rel = groupRelativePath(file.path, groupId);
    if (rel == null || !_validGroupId(groupId)) return null;
    try {
      final entries = await _load(groupId);
      final entry = entries[file.id];
      if (entry == null &&
          entries.values.any(
            (e) => groupRelativePath(e.path, groupId) == rel,
          )) {
        return null;
      }
      final root = await _downloadsDirectory();
      final savedRel = entry == null
          ? rel
          : groupRelativePath(entry.path, groupId);
      if (savedRel == null) return null;
      final legacyDirectory = legacyDownloadsDirectory;
      final roots = [
        root,
        if (entry == null && legacyDirectory != null) await legacyDirectory(),
      ];
      for (final directory in roots) {
        for (final folder in ['deliverables', 'agent']) {
          final target = _child(directory, '$folder/$groupId/$savedRel');
          if (await target.exists()) return target.path;
        }
      }
    } on Object catch (e) {
      SpbLog.debug('本地下载副本不可用', {'error': '$e'});
    }
    return null;
  }

  Future<List<int>?> read(String groupId, UfsFileEntry file) async {
    final path = await localPath(groupId, file);
    if (path == null) return null;
    try {
      return await File(path).readAsBytes();
    } on FileSystemException catch (e) {
      SpbLog.debug('读取本地下载副本失败', {'error': '$e'});
      return null;
    }
  }

  /// 远端缺席不代表删除；同 id 或同路径由远端记录覆盖（包括软删除）。
  Future<List<UfsFileEntry>> merge(
    String groupId,
    List<UfsFileEntry> remote,
  ) async {
    final entries = await _load(groupId);
    final ids = remote.map((e) => e.id).toSet();
    final paths = remote.map((e) => groupRelativePath(e.path, groupId)).toSet();
    final local = <UfsFileEntry>[];
    for (final file in entries.values) {
      if (!ids.contains(file.id) &&
          !paths.contains(groupRelativePath(file.path, groupId)) &&
          await localPath(groupId, file) != null) {
        local.add(file);
      }
    }
    return [...remote, ...local];
  }
}
