import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

import 'api_providers.dart';
import 'identity_providers.dart';
import 'storage_providers.dart';

// ==================== 交付物浏览 ====================
//
// 与桌面端同名同构（`apps/spb_desktop/lib/providers.dart` 的「交付物侧边栏」
// 一节），装配理由见那里的类文档。
//
// ## 为什么移动端也需要这两个 Provider（此前只有桌面端有）
//
// 移动端此前只有**同步页**（把 workspace 全量拉到沙箱目录），没有「按对话
// 浏览本次产出」的入口。两者用途不同：同步页回答「本地有哪些文件」，本组
// Provider 回答「这个对话产出了什么」——后者是手机上最常问的问题，且不必先
// 跑一轮全量同步。

/// 两个下载入口共用磁盘文件与下载记录，按账号隔离新下载。
final downloadedFileStoreProvider = Provider<DownloadedFileStore>((ref) {
  final userId = ref.watch(cachedUserIdProvider).value;
  return DownloadedFileStore(() async {
    if (userId == null || userId.isEmpty) throw StateError('尚未确认下载归属');
    final dir = await getApplicationSupportDirectory();
    return Directory(
      p.join(dir.path, 'downloads', base64Url.encode(utf8.encode(userId))),
    );
  });
});

/// 当前账号下载副本清单（包含索引外的落盘文件，供设置页核对占用）。
final loadDownloadedFilesProvider = Provider<LoadDownloadedFiles>((ref) {
  final store = ref.watch(downloadedFileStoreProvider);
  return store.inventory;
});

/// 清理当前账号选中的本机副本，并刷新对话弹层的本地路径快照。
final deleteDownloadedFilesProvider = Provider<DeleteDownloadedFiles>((ref) {
  final store = ref.watch(downloadedFileStoreProvider);
  return (files) async {
    final selected = files.toSet();
    final result = await store.removeFiles(selected);
    for (final groupId in selected.map((file) => file.groupId).toSet()) {
      ref.invalidate(groupDeliverablesProvider(groupId));
      ref.invalidate(downloadedFilePathsProvider(groupId));
    }
    return result;
  };
});

/// 预加载本地路径，列表构建期间只查内存。
final downloadedFilePathsProvider = FutureProvider.autoDispose
    .family<Map<String, ({UfsFileEntry file, String path})>, String>((
      ref,
      groupId,
    ) async {
      final store = ref.watch(downloadedFileStoreProvider);
      final files = await store.merge(groupId, const []);
      final paths = <String, ({UfsFileEntry file, String path})>{};
      for (final file in files) {
        final path = await store.localPath(groupId, file);
        if (path != null) paths[file.id] = (file: file, path: path);
      }
      return paths;
    });

/// 拉取当前 group 的 workspace 交付物清单（UFS `/api/files` 分页汇总）。
///
/// ## 为什么分页拉全量而不是只拉一页
///
/// 面板要展示完整的目录树与准确的计数。只拉第一页会让「reports 目录 12 个
/// 文件」变成「只看到 20 条里的那部分」，且目录聚合数会偏小——一个**看起来
/// 正常但错误**的结果。
///
/// ## 为什么按 `path_prefix` 而不是按 group 过滤
///
/// UFS 的 `path_prefix` 让服务端只返回该子树下的条目（对齐 webapp
/// `listGroupWorkspaceFiles`）。客户端过滤需要先拉全量（生产 workspace 实测
/// 5666 条），流量与延迟都不可接受——移动端尤其如此。
///
/// ## 为什么是 autoDispose
///
/// 弹层只在一个对话页可见。`autoDispose` 让离开该 group 后释放缓存，避免长
/// 时间挂着每个打开过的 group 的清单（移动端内存比桌面端更紧张）。
final groupDeliverablesProvider = FutureProvider.autoDispose
    .family<List<UfsFileEntry>, String>((ref, groupId) async {
      if (groupId.isEmpty) return const [];
      final ufs = ref.watch(ufsApiProvider);
      final downloads = ref.watch(downloadedFileStoreProvider);

      try {
        const pageSize = 100;
        final all = <UfsFileEntry>[];
        var page = 1;
        // 上限防御：即使服务端 total 异常（例如恒大于已拉数），也不会无限循环。
        // 单 group 的交付物远超 100 页（1 万条）在现实中不存在，触顶即停并记日志。
        const maxPages = 100;
        while (page <= maxPages) {
          final res = await ufs.listFiles(
            pathPrefix: '$workspaceGroupsPrefix$groupId',
            includeDeleted: true,
            page: page,
            pageSize: pageSize,
          );
          all.addAll(res.items);
          if (!res.hasMore(page: page, pageSize: pageSize)) break;
          page++;
        }
        if (page > maxPages) {
          SpbLog.warn('交付物分页达到上限，可能未拉全', {
            'group': groupId,
            'pages': maxPages,
            'count': all.length,
          });
        }
        return await downloads.merge(groupId, all);
      } on Object catch (e) {
        final local = await downloads.merge(groupId, const []);
        if (local.isEmpty) rethrow;
        SpbLog.warn('交付物清单暂不可用，显示本地下载', {'error': '$e'});
        return local;
      }
    });

/// 下载交付物并持久化记录；显式下载仍可取得远端最新内容。
/// 时间线与面板统一写入账号下载目录，保留 `{groupId}/<相对路径>`。
final downloadDeliverableProvider = Provider<DownloadDeliverable>((ref) {
  return (UfsFileEntry file) async {
    final rel = workspaceRelativePath(file.path);
    if (rel == null || file.id.isEmpty || file.isDirectory || file.isDeleted) {
      throw ArgumentError('无效的交付物下载路径');
    }
    final groupId = rel.split('/').first;
    final store = ref.read(downloadedFileStoreProvider);
    final res = await ref.read(ufsApiProvider).downloadStream(file.id);
    if (res.notModified) return '';
    final path = await store.saveStream(
      groupId,
      file,
      res.bytes,
      etag: res.etag,
    );
    ref.invalidate(groupDeliverablesProvider(groupId));
    ref.invalidate(downloadedFilePathsProvider(groupId));
    return path;
  };
});

// ==================== 对话列表卡片的本地交付物统计 ====================
//
// 与桌面端同名同构（装配逻辑见桌面端 providers.dart 的同名一节）：
// 把同步状态库的 workspace 键记录按 group 聚合成「N 个文件 · 体积 · 同步
// 时间」，供 `GroupListPage.groupFileSummary` 逐行查。
//
// ## 移动端为什么也需要它
//
// 移动端的同步目录是固定的沙箱路径（`syncLocalRootProvider`），同步页会把
// workspace 全量拉到本地——也就是说移动端**同样有「已同步到本地」的数据**，
// 文件条在手机上同样能兑现。同步从未跑过时状态表为空，文件条不显示。

/// 全部 group 的本地交付物统计快照（groupId → 统计；与桌面端同名同构）。
final groupFileSummariesProvider =
    FutureProvider<Map<String, GroupFileSummary>>((ref) async {
      final store = ref.watch(syncStateStoreProvider);
      // 单 group 布局的状态键无法枚举，与桌面端同一降级：只聚合 workspace 键。
      final workspace = await store.load(workspaceStateKey);
      return groupFileSummariesFromStates(workspaceState: workspace);
    }, name: 'groupFileSummaries');

/// 把 workspace 键的记录聚合成逐 group 统计（与桌面端同名同构；独立函数便于单测）。
Map<String, GroupFileSummary> groupFileSummariesFromStates({
  required SyncState workspaceState,
}) {
  final byGroup = <String, List<MapEntry<String, SyncedFile>>>{};
  workspaceState.files.forEach((relPath, file) {
    final slash = relPath.indexOf('/');
    if (slash <= 0) return;
    byGroup
        .putIfAbsent(relPath.substring(0, slash), () => [])
        .add(MapEntry(relPath.substring(slash + 1), file));
  });

  final out = <String, GroupFileSummary>{};
  byGroup.forEach((groupId, entries) {
    final s = groupFileSummaryOf(
      groupId: groupId,
      workspaceState: SyncState(
        files: {for (final e in entries) e.key: e.value},
      ),
    );
    if (s != null) out[groupId] = s;
  });
  return out;
}
