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
import 'platform_providers.dart';
import 'storage_providers.dart';

// ==================== 交付物侧边栏 ====================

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

/// 清理当前账号选中的本机副本，并刷新对话面板的本地路径快照。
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
/// 侧边栏要展示完整的目录树与准确的计数。只拉第一页会让「reports 目录 12 个
/// 文件」变成「只看到 20 条里的那部分」，且目录聚合数会偏小——一个**看起来
/// 正常但错误**的结果。
///
/// ## 为什么按 `path_prefix` 而不是按 group 过滤
///
/// UFS 的 `path_prefix` 让服务端只返回该子树下的条目（对齐 webapp
/// `listGroupWorkspaceFiles`）。客户端过滤需要先拉全量（生产 workspace 实测
/// 5666 条），流量与延迟都不可接受。
///
/// ## 为什么是 autoDispose
///
/// 侧边栏只在一个对话页可见。`autoDispose` 让离开该 group 后释放缓存，
/// 避免长时间挂着每个打开过的 group 的清单。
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

/// 用系统默认程序打开已下载的交付物。
///
/// 入参是**绝对路径**（由 [resolveLocalDeliverableProvider] 或面板的下载记录
/// 产出），本 Provider 只负责把它交给平台层。
final openDeliverableProvider = Provider<OpenLocalDeliverable>((ref) {
  return (String path) => ref.read(desktopCapabilitiesProvider).openFile(path);
});

/// 在系统文件管理器中定位已下载的交付物。
final revealDeliverableProvider = Provider<RevealLocalDeliverable>((ref) {
  return (String path) =>
      ref.read(desktopCapabilitiesProvider).revealPath(path);
});

/// 交付物同步的本地索引快照（打开 / 定位用）。
///
/// ## 为什么同时装 workspace 与单 group 两种状态
///
/// 用户选过的同步范围决定了本地落盘布局（见 `DeliverableSyncLayout`）：
///
/// | 范围 | 状态键 | 相对路径 |
/// |---|---|---|
/// | 全部 / 选中若干 | `__workspace__` | `{gid}/reports/a.md` |
/// | 单个 group | `groupId` | `reports/a.md` |
///
/// 两种都是合法配置（后者只能程序化产出，见 `SyncScopeConfig.toScope`），
/// 而**查询时无法从库里反推**用户当时用的是哪种。故两种都查：命中哪个用哪个。
/// 两者都查不到 → 该文件确实没同步过。
///
/// ## 为什么把 root 与状态装在一起
///
/// 它们是同一个问题的两半（「文件在哪」+「本地有哪些文件」）。分开两个
/// provider 会让调用方必须同时等两者就绪，且容易出现「用新状态配旧目录」的
/// 错配（那会指向一个不存在的位置）。
class DeliverableLocalIndex {
  const DeliverableLocalIndex({
    required this.localRoot,
    required this.workspace,
    required this.singleGroup,
  });

  /// 用户选的同步目录；null/空 = 尚未选过，此时不可能有已同步文件。
  final String? localRoot;

  /// `__workspace__` 状态键下的状态。
  final SyncState workspace;

  /// `groupId` 状态键下的状态（单 group 范围）。
  final SyncState singleGroup;

  bool get hasRoot => localRoot != null && localRoot!.trim().isNotEmpty;

  /// 「尚未配置同步目录」的空索引。
  static const none = DeliverableLocalIndex(
    localRoot: null,
    workspace: SyncState.empty,
    singleGroup: SyncState.empty,
  );

  /// 该 UFS 路径在同步目录内的**相对**路径；未同步返回 null。
  ///
  /// 先试 workspace 布局再试单 group 布局（见类文档）。两种布局的相对路径
  /// 形态不同（一个带 `{gid}/`、一个不带），不会互相误命中。
  String? relativePathOf(String groupId, String ufsPath) =>
      resolveLocalDeliverablePath(workspace, groupId, ufsPath) ??
      resolveLocalDeliverablePath(
        singleGroup,
        groupId,
        ufsPath,
        layout: DeliverableSyncLayout.singleGroup,
      );
}

/// 读取交付物同步索引（供 [resolveLocalDeliverableProvider] 与页面 watch）。
///
/// `autoDispose.family(groupId)`：只有打开侧边栏的对话页会读它，且只需当前
/// group 的状态。离开该 group 后释放，不把每个访问过的 group 的状态挂在内存。
final deliverableLocalIndexProvider = FutureProvider.autoDispose
    .family<DeliverableLocalIndex, String>((ref, groupId) async {
      final store = ref.watch(syncStateStoreProvider);
      final root = await store.boundLocalRoot();
      if (root == null || root.trim().isEmpty) {
        return DeliverableLocalIndex.none;
      }
      // 两个键各查一次。不合并成一次全表扫描：DriftSyncStateStore 的公开
      // 接口只有按 key 读，且这里最多两次查询（状态表按 state_key 有索引）。
      final workspace = await store.load(workspaceStateKey);
      final single = await store.load(groupId);
      return DeliverableLocalIndex(
        localRoot: root,
        workspace: workspace,
        singleGroup: single,
      );
    });

// ==================== 对话列表卡片的本地交付物统计 ====================
//
// `GroupListPage.groupFileSummary` 的数据源：把同步状态库的记录按 group
// 聚合成「N 个文件 · 体积 · 同步时间」。纯逻辑在 domain（`groupFileSummaryOf`），
// 这里只做「读库 + 缓存快照」。

/// 全部 group 的本地交付物统计快照（groupId → 统计）。
///
/// ## 为什么是**一次性快照**而不是 family(groupId)
///
/// 列表页一次渲染几十个 group。若每行一个 `family(groupId)` 查询，就会变成
/// 「每行两次 SELECT」× 几十行——而两个状态键的读取本来就是整键加载
/// （`load(stateKey)` 返回全部记录），一次读完再在内存里按 group 分组，
/// 成本从 O(2N) 次查询降到 O(2) 次。
///
/// ## 为什么返回空 Map 而不是让页面判 null
///
/// 页面逐行查 Map：查不到 = 不显示文件条。空 Map 与「未加载完」在页面上
/// 都是「不显示」，无需区分——加载完成后页面重建，文件条自然出现。
final groupFileSummariesProvider =
    FutureProvider<Map<String, GroupFileSummary>>((ref) async {
      final store = ref.watch(syncStateStoreProvider);
      // 两个键各读一次（同 `deliverableLocalIndexProvider` 的策略）：
      // workspace 布局记录带 `{gid}/` 前缀，单 group 布局的记录键就是 groupId
      // 本身。目录未绑定时状态表必然为空（绑定与状态清空在同一事务里，
      // 见 `DriftSyncStateStore.bindLocalRoot`），读出来就是空状态，无需特判。
      final workspace = await store.load(workspaceStateKey);
      // 单 group 布局的状态键 = groupId 本身，无法枚举（没有「列出全部键」的
      // 接口）。但定向同步与全量同步写的是**同一个** workspace 键（见
      // `SyncSingleGroupScope` 共用 [workspaceStateKey] 的设计），单 group 键
      // 只能由程序化配置产出（`SyncScopeConfig.toScope` 的注释），列表场景
      // 暂不覆盖它——文件条在那种配置下不显示，属可接受降级。
      return groupFileSummariesFromStates(workspaceState: workspace);
    }, name: 'groupFileSummaries');

/// 把 workspace 键的记录聚合成逐 group 统计（供上方 provider；独立函数便于单测）。
Map<String, GroupFileSummary> groupFileSummariesFromStates({
  required SyncState workspaceState,
}) {
  // 按 groupId 归并：workspace 布局的记录带 `{gid}/` 前缀，首段即 groupId。
  // 首段不是合法 groupId 形状的行（防御）也交给聚合函数——它会按空/非法
  // group id 的路径返回 null，自然丢弃。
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

/// 查询某个交付物在**同步目录**里的本地绝对路径（未同步返回 null）。
///
/// 装配给 `GroupDeliverablesPanel.resolveLocalPath`。
///
/// ## 为什么是同步回调（不返回 Future）
///
/// 面板在 `build` 期间对每个可见文件调用它，以决定「打开 / 定位」是否可用。
/// 若它返回 Future，面板就得为每一行维护一个「正在查询」的中间态（或先全部
/// 渲染成不可用再逐行点亮），徒增复杂度与闪烁。故这里用 `ref.watch` 读**已
/// 加载好**的快照：状态变化时页面自然重建（见 [_ChatPage] 对 index 的 watch）。
///
/// ## 为什么要校验文件真的在磁盘上
///
/// 索引记录的是「**曾经**同步过」。用户可能手动删掉了同步目录里的文件（或
/// 换了目录后状态未清）。若不做校验，面板会把「打开」置为可用，点下去却报
/// 「无法打开文件」——比一开始就禁用更让人困惑。
///
/// `existsSync` 只对可见行执行（几十个），代价可忽略；换来的是「能点就一定能
/// 打开」这条确定性。
///
/// 索引**未加载完**（`value` 为 null）时一律返回 null（视为未同步）：宁可先
/// 显示为不可用，也不要短暂指向一个可能不存在的路径。加载完成后页面重建，
/// 可用状态自然出现。
final resolveLocalDeliverableProvider = Provider.autoDispose
    .family<ResolveLocalDeliverable, String>((ref, groupId) {
      final index = ref.watch(deliverableLocalIndexProvider(groupId)).value;
      final downloads = ref.watch(downloadedFilePathsProvider(groupId)).value;
      return (UfsFileEntry file) {
        if (index != null && index.hasRoot) {
          final rel = index.relativePathOf(groupId, file.path);
          if (rel != null) {
            final path = p.join(index.localRoot!, rel);
            if (File(path).existsSync()) return path;
          }
        }
        final downloaded = downloads?[file.id];
        if (downloaded == null ||
            !downloadedFileMatchesVersion(downloaded.file, file)) {
          return null;
        }
        return downloaded.path;
      };
    });
