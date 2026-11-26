import 'dart:convert';
import 'dart:io';

import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

/// 两个下载入口共用持久化记录；只记录成功落盘的文件，不参与同步游标。
class DownloadedFileStore {
  DownloadedFileStore(this._downloadsDirectory);

  final Future<Directory> Function() _downloadsDirectory;
  final _entries = <String, Map<String, UfsFileEntry>>{};
  final _unrecoverableIndexes = <String>{};
  Future<void> _writes = Future<void>.value();

  bool _validGroupId(String groupId) =>
      isValidPathSegment(groupId) && !groupId.contains('/');

  File _child(Directory root, String relativePath) => File.fromUri(
    root.uri.resolve(
      relativePath.split('/').map(Uri.encodeComponent).join('/'),
    ),
  );

  Future<Map<String, UfsFileEntry>> _readIndex(
    File index,
    String groupId,
  ) async {
    final decoded = jsonDecode(await index.readAsString()) as List<dynamic>;
    final entries = <String, UfsFileEntry>{};
    for (final value in decoded) {
      final file = UfsFileEntry.fromJson(value as Map<String, dynamic>);
      if (file.id.isNotEmpty && groupRelativePath(file.path, groupId) != null) {
        entries[file.id] = file;
      }
    }
    return entries;
  }

  Future<Map<String, UfsFileEntry>> _load(String groupId) async {
    if (!_validGroupId(groupId)) return {};
    final cached = _entries[groupId];
    if (cached != null) return cached;
    final root = await _downloadsDirectory();
    final index = _child(root, '.index/$groupId.json');
    final backup = _child(root, '.index/$groupId.json.bak');
    try {
      if (await index.exists()) {
        return _entries[groupId] = await _readIndex(index, groupId);
      }
      return _entries[groupId] = await backup.exists()
          ? await _readIndex(backup, groupId)
          : <String, UfsFileEntry>{};
    } on Object catch (e) {
      if (await backup.exists()) {
        try {
          final recovered = await _readIndex(backup, groupId);
          SpbLog.warn('下载索引损坏，已从备份恢复', {'group': groupId});
          return _entries[groupId] = recovered;
        } on Object catch (backupError) {
          SpbLog.warn('下载索引及备份均不可读', {
            'group': groupId,
            'error': '$e',
            'backup_error': '$backupError',
          });
        }
      } else {
        SpbLog.warn('读取下载索引失败', {'group': groupId, 'error': '$e'});
      }
      _unrecoverableIndexes.add(groupId);
      return <String, UfsFileEntry>{};
    }
  }

  /// 保留 group 内目录结构，并串行提交索引，避免同时下载时互相覆盖记录。
  Future<String> save(
    String groupId,
    UfsFileEntry file,
    List<int> bytes, {
    String? etag,
  }) => _save(
    groupId,
    file,
    etag: etag,
    write: (part) async {
      await part.writeAsBytes(bytes, flush: true);
      return bytes.length;
    },
  );

  /// 流式落盘，峰值内存限制为传输块大小。
  Future<String> saveStream(
    String groupId,
    UfsFileEntry file,
    Stream<List<int>> bytes, {
    String? etag,
  }) => _save(
    groupId,
    file,
    etag: etag,
    write: (part) async {
      var size = 0;
      final sink = part.openWrite();
      try {
        await sink.addStream(
          bytes.map((chunk) {
            size += chunk.length;
            return chunk;
          }),
        );
        await sink.flush();
      } on Object {
        try {
          await sink.close();
        } on Object {
          // 保留导致流失败的原始错误。
        }
        rethrow;
      }
      await sink.close();
      return size;
    },
  );

  Future<String> _save(
    String groupId,
    UfsFileEntry file, {
    required String? etag,
    required Future<int> Function(File part) write,
  }) async {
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
      if (_unrecoverableIndexes.contains(groupId)) {
        throw const FileSystemException('下载索引损坏，拒绝覆盖现有记录');
      }
      final root = await _downloadsDirectory();
      final target = _child(root, 'deliverables/$groupId/$rel');
      await target.parent.create(recursive: true);
      final part = File('${target.path}.part');
      late final int size;
      try {
        size = await write(part);
        await part.rename(target.path);
      } on Object {
        try {
          if (await part.exists()) await part.delete();
        } on Object {
          // 保留原始下载错误；下次写入仍会覆盖残留的 .part。
        }
        rethrow;
      }
      // 同路径换了 UFS id 时，旧身份不能再读到新文件的内容。
      final savedFile = _copyEntry(file, size: size, etag: etag ?? file.etag);
      final updated = Map<String, UfsFileEntry>.of(entries)
        ..removeWhere(
          (_, entry) => groupRelativePath(entry.path, groupId) == rel,
        )
        ..[file.id] = savedFile;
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
              'etag': entry.etag,
              'created_at': entry.createdAt?.toIso8601String(),
              'updated_at':
                  entry.updatedAtRaw ?? entry.updatedAt?.toIso8601String(),
              'metadata_json': entry.metadata,
            },
        ]),
        flush: true,
      );
      // 先提交一份完整备份，索引切换中断时仍能恢复上一条有效状态。
      final backupPart = File('${index.path}.bak.part');
      await indexPart.copy(backupPart.path);
      await backupPart.rename('${index.path}.bak');
      await indexPart.rename(index.path);
      _entries[groupId] = updated;
      _unrecoverableIndexes.remove(groupId);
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

  /// 只读当前账号索引并核对远端版本；旧版无账号归属的缓存不自动复用。
  Future<String?> localPath(String groupId, UfsFileEntry file) async {
    if (file.isDeleted || file.id.isEmpty) return null;
    final rel = groupRelativePath(file.path, groupId);
    if (rel == null || !_validGroupId(groupId)) return null;
    try {
      final entries = await _load(groupId);
      final entry = entries[file.id];
      if (entry == null || !_matchesVersion(entry, file)) return null;
      final root = await _downloadsDirectory();
      final savedRel = groupRelativePath(entry.path, groupId);
      if (savedRel == null) return null;
      final target = _child(root, 'deliverables/$groupId/$savedRel');
      if (await target.exists()) return target.path;
    } on Object catch (e) {
      SpbLog.debug('本地下载副本不可用', {'error': '$e'});
    }
    return null;
  }

  Future<List<int>?> read(
    String groupId,
    UfsFileEntry file, {
    int? maxBytes,
  }) async {
    final path = await localPath(groupId, file);
    if (path == null) return null;
    try {
      final local = File(path);
      if (maxBytes != null && await local.length() > maxBytes) return null;
      return await local.readAsBytes();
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

  bool _matchesVersion(UfsFileEntry saved, UfsFileEntry current) {
    return downloadedFileMatchesVersion(saved, current);
  }

  UfsFileEntry _copyEntry(
    UfsFileEntry file, {
    required int size,
    required String? etag,
  }) => UfsFileEntry(
    id: file.id,
    path: file.path,
    name: file.name,
    parentId: file.parentId,
    mimeType: file.mimeType,
    isDirectory: file.isDirectory,
    etag: etag,
    updatedAt: file.updatedAt,
    updatedAtRaw: file.updatedAtRaw ?? file.updatedAt?.toIso8601String(),
    createdAt: file.createdAt,
    deletedAt: file.deletedAt,
    ownerType: file.ownerType,
    ownerId: file.ownerId,
    metadata: file.metadata,
    raw: file.raw,
    size: size,
  );
}
