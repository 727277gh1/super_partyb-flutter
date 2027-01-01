import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

import '../../providers.dart';
import '../../auth_browser.dart';

class AgentFilePreviewActions {
  const AgentFilePreviewActions(this.ref, this.groupId);

  final WidgetRef ref;
  final String groupId;

  Future<String?> syncedAgentFilePath(
    AgentFileItem file,
    UfsFileEntry entry,
  ) async {
    final index = await ref.read(deliverableLocalIndexProvider(groupId).future);
    if (!index.hasRoot) return null;
    final workspaceRel = resolveLocalDeliverablePath(
      index.workspace,
      groupId,
      entry.path,
    );
    if (workspaceRel != null &&
        syncedFileMatchesAgentRevision(
          index.workspace.files[workspaceRel]!,
          file,
        )) {
      final path = p.join(index.localRoot!, workspaceRel);
      if (await File(path).exists()) return path;
    }
    final singleRel = resolveLocalDeliverablePath(
      index.singleGroup,
      groupId,
      entry.path,
      layout: DeliverableSyncLayout.singleGroup,
    );
    if (singleRel == null ||
        !syncedFileMatchesAgentRevision(
          index.singleGroup.files[singleRel]!,
          file,
        )) {
      return null;
    }
    final path = p.join(index.localRoot!, singleRel);
    return await File(path).exists() ? path : null;
  }

  /// 预览能力打包（时间线卡片 / 交付物侧栏**共用同一份**）。
  ///
  /// 两个入口（`ConversationPage.onPreviewAgentFile` 与
  /// `GroupDeliverablesPanel.onPreview`）必须给出**同一套**能力：取字节、
  /// 缩略图占位、外部通道、地图跳转。各自内联一份构造的后果不是编译错误，
  /// 而是「时间线里能预览、交付物侧栏里点预览没反应」这类只在真机上才
  /// 能看出的差异。
  ///
  /// 每次调用返回新对象：卡片/面板都不比较回调 identity（只按文件身份判
  /// 是否重拉），故不需要缓存。
  AgentFilePreviewCallbacks callbacks() => AgentFilePreviewCallbacks(
    loadBytes: _loadAgentFileBytes,
    loadMedia: _loadAgentMedia,
    createMediaPlayer: ref.read(mediaPlaybackFactoryProvider),
    // 图片先出 256px 缩略图占位、原图到位后替换（两段式）。
    // 复用卡片内联那条缩略图链路，不额外发明尺寸。
    loadThumbnail: (file) => _loadAgentFileThumbnail(file),
    openExternal: _openAgentFileExternal,
    // map spec 的地点行：跳高德（`uri.amap.com`，第三方链接）。
    // 与 `openExternal` 分开：后者拼的是**本服务**的 UFS 预览页，
    // 前者是外部地图服务（见 `OpenMapMarker` 的文档）。
    openMapMarker: _openMapMarker,
  );

  Future<String?> _loadAgentMedia(
    AgentFileItem file,
    MediaFileCache cache,
  ) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return null;
    // 在 await 前捕获 API，退出页面后不再访问已释放的 WidgetRef。
    final ufs = ref.read(ufsApiProvider);
    final local = await _localAgentFilePath(
      file,
      agentFileDownloadEntry(file, groupId),
    );
    if (local != null) return local;
    if ((file.sizeBytes ?? 0) > cache.maxBytes) {
      throw const MediaCacheLimitException();
    }
    return cache.load(
      key: '$fileId:${file.contentRevision}',
      extension: fileExtensionOf(file.fileName),
      download: () async => (await ufs.downloadStream(fileId)).bytes,
    );
  }

  /// 拉取 agent 文件缩略图（仅图片类）。
  //
  // 返回 null 表示「无缩略图可渲染」，卡片退化为图标。两种来源：
  // - 文件不可用（无 id / 已删除）—— 与 `_downloadAgentFile` 同一套前置判据；
  // - 服务端未启用缩略图能力（501）或返回 304 —— 由 `UfsApi.thumbnail` 归一。
  Future<List<int>?> _loadAgentFileThumbnail(AgentFileItem file) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return null;
    return ref.read(ufsApiProvider).thumbnail(fileId);
  }

  /// 预览先读已下载的副本；本地不可读时再请求远端，不为预览额外落盘。
  Future<List<int>?> _loadAgentFileBytes(AgentFileItem file) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return null;
    final local = await _readLocalAgentFile(file);
    if (local != null) return local;
    return _loadInlinePreviewFromUfs(fileId);
  }

  Future<List<int>?> _loadInlinePreviewFromUfs(String fileId) async {
    final res = await ref.read(ufsApiProvider).downloadStream(fileId);
    if (res.notModified) return null;
    final builder = BytesBuilder(copy: false);
    var size = 0;
    await for (final chunk in res.bytes) {
      if (size + chunk.length > kMaxInlinePreviewBytes) return null;
      size += chunk.length;
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<List<int>?> _readLocalAgentFile(AgentFileItem file) async {
    final entry = agentFileDownloadEntry(file, groupId);
    final path = await _localAgentFilePath(file, entry);
    if (path == null) return null;
    final local = File(path);
    if (await local.length() > kMaxInlinePreviewBytes) return null;
    return local.readAsBytes();
  }

  Future<String?> _localAgentFilePath(
    AgentFileItem file,
    UfsFileEntry entry,
  ) async {
    try {
      final synced = await syncedAgentFilePath(file, entry);
      if (synced != null) return synced;
    } on Object catch (e) {
      SpbLog.debug('读取同步副本路径失败', {'error': '$e'});
    }
    return ref.read(downloadedFileStoreProvider).localPath(groupId, entry);
  }

  /// 在系统浏览器中打开该文件的预览面（external 类的唯一出路）。
  ///
  /// ## 三条物理通道（与小程序 `preview_mode` 同判据）
  ///
  /// `external` 不是一个面：判型在领域层（[resolveExternalPreviewChannel]，
  /// 镜像 `super_partyb/apps/go-api/internal/server/miniapp_artifacts.go` 的
  /// `previewMode()`），本方法只负责「按通道建 URL 再 open」：
  ///
  /// - **htmlSession**（html/xhtml/svg）→ `POST /api/files/{id}/preview-sessions`
  ///   换一次性 ticket：浏览器壳页兑换一次即得 host-only session cookie
  ///   （`Path=/preview/s/{id}/`），不再要求浏览器里的网关登录。
  /// - **mediaAccess**（图片/音视频/PDF）→ `POST /api/files/{id}/media-access`
  ///   铸短期 HMAC URL（`/ufs/media/s/…`，UFS 自验签、网关已放行）——浏览器与
  ///   系统播放器带不了 `Authorization`，这条是它们唯一的匿名入口。
  /// - **legacyPreviewPage**（Office/压缩包/未知）→ 旧预览页，需要浏览器侧的
  ///   网关登录会话（见 `docs/api-contract.md` §5.2）。
  ///
  /// ## 为什么失败就回落而不是报错
  ///
  /// 每条通道都可能「本部署没开 / 这把文件不适用」：预览会话对非 HTML 回
  /// **415**，媒体签名对 Office 回 **415**、对 service 上下文回 **403**。
  /// 这些是「这条链不适用」而不是失败，回落旧预览页会给出服务端的原始结论。
  //
  // ## URL 拼接为什么在这里而不在页面
  //
  // 页面只收集意图（「预览这个文件」），它不掌握 UFS 基地址，也不该知道
  // 预览页的路由形状（`/preview.html?file_id=…`）。把拼接留在装配层，
  // 将来换部署/换路由只改这一处。ticket / media URL **不在此拼接**——由服务端
  // 按 `PREVIEW_PUBLIC_BASE_URL` / `UFS_MEDIA_PUBLIC_BASE_URL` 生成。
  //
  // ## 为什么用 `SpbEndpoints.current.ufsBaseUrl` 而不是某个 provider
  //
  // 基地址由启动探测决定（`--dart-define=SPB_UFS_BASE_URL` 是编译期默认值，
  // 探测可达时会被升级到 IPv6 源站域名，见 `spb_core` 的 `endpoints.dart`），
  // 但它在整个会话内**不变**，故直接读静态持有者即可，不必为它建一个 provider。
  Future<bool> _openAgentFileExternal(AgentFileItem file) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return false;
    try {
      final channel = resolveExternalPreviewChannel(
        mimeType: file.mimeType,
        fileName: file.relativePath.isEmpty ? file.fileName : file.relativePath,
      );
      // HTML/SVG 是主动内容，继续使用隔离的预览域；其它外部类型优先打开本地副本。
      if (channel != ExternalPreviewChannel.htmlSession) {
        final entry = agentFileDownloadEntry(file, groupId);
        final path = await _localAgentFilePath(file, entry);
        if (path != null &&
            await ref.read(desktopCapabilitiesProvider).openFile(path)) {
          return true;
        }
      }
      final url = await _agentFilePreviewUrl(file, fileId);
      await openInBrowser(url);
      return true;
    } on Object catch (e) {
      SpbLog.warn('打开 UFS 预览页失败', {'error': '$e'});
      return false;
    }
  }

  /// 解析预览入口地址：按通道建，失败回落旧预览页。
  ///
  /// 各通道的凭证都**短期**（ticket 2m / 媒体签名 30m），故每次点击现取，
  /// 绝不缓存——缓存只会把「过期」变成用户可见的失败。
  Future<String> _agentFilePreviewUrl(AgentFileItem file, String fileId) async {
    final channel = resolveExternalPreviewChannel(
      mimeType: file.mimeType,
      fileName: file.relativePath.isEmpty ? file.fileName : file.relativePath,
    );
    try {
      final url = switch (channel) {
        ExternalPreviewChannel.htmlSession =>
          (await ref.read(ufsApiProvider).createPreviewSession(fileId)).url,
        ExternalPreviewChannel.mediaAccess => (await createPreviewMediaAccess(
          ref.read(ufsApiProvider),
          fileId: fileId,
          mimeType: file.mimeType,
          fileName: file.relativePath.isEmpty
              ? file.fileName
              : file.relativePath,
          sizeBytes: file.sizeBytes,
        )).url,
        ExternalPreviewChannel.legacyPreviewPage => _legacyAgentFilePreviewUrl(
          fileId,
        ),
      };
      // 服务端下发的 host 是**部署知识**（`UFS_PREVIEW_PUBLIC_BASE_URL` /
      // `UFS_MEDIA_PUBLIC_BASE_URL`），客户端不拼也不掌握备用域名。开页前探
      // 一次 TCP：不通就回落旧预览页（它挂在已被启动探测选中的 `ufsBaseUrl`
      // 上）。不探的话，用户只会在浏览器里看到一张死页面，而客户端拿到的
      // `openInBrowser` 返回值仍是 true。
      if (channel != ExternalPreviewChannel.legacyPreviewPage &&
          !await probeUrl(Uri.parse(url))) {
        SpbLog.info('预览域不可达，回落到旧预览页', {
          'file_id': fileId,
          'channel': channel.name,
          'host': Uri.parse(url).host,
        });
        return _legacyAgentFilePreviewUrl(fileId);
      }
      return url;
    } on Object catch (e) {
      // 415（本通道不适用于该类型）/403/5xx/网络都走这里：回落一次旧预览页。
      SpbLog.info('预览通道不可用，回落到旧预览页', {
        'file_id': fileId,
        'channel': channel.name,
        'error': '$e',
      });
      return _legacyAgentFilePreviewUrl(fileId);
    }
  }

  /// 旧预览页：需要浏览器侧的网关登录会话（见 `docs/api-contract.md` §5.2）。
  String _legacyAgentFilePreviewUrl(String fileId) =>
      '${SpbEndpoints.current.ufsBaseUrl}/preview.html'
      '?file_id=${Uri.encodeQueryComponent(fileId)}';

  /// 在系统浏览器中打开高德地图的 marker 链接（map spec 地点行）。
  ///
  /// ## 为什么走 `openInBrowser` 而不引入 `url_launcher`
  ///
  /// 桌面端的 `openInBrowser` 已经三平台分派（`spb_platform` 的
  /// `spawnSystemOpen`），与 OIDC 登录、Markdown 链接、UFS 预览页共用同一条
  /// 路径。为这一个场景再引一个插件会多一份平台实现与一份依赖。
  ///
  /// ## URL 拼接为什么在这里
  ///
  /// 同 `_openAgentFileExternal`：页面只收集「用户点了这个地点」这个意图，
  /// 它不该知道高德的 URI 形状（`uri.amap.com/marker?position=…`）。
  Future<bool> _openMapMarker(MapMarker marker) async {
    try {
      await openInBrowser(amapMarkerUrl(marker));
      return true;
    } on Object catch (e) {
      SpbLog.warn('打开高德地图失败', {'error': '$e'});
      return false;
    }
  }
}
