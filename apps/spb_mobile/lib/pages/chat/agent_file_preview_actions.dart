import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart'
    show MediaFileCache, MediaCacheLimitException;

import '../../providers.dart';

class AgentFilePreviewActions {
  const AgentFilePreviewActions(this.ref, this.groupId);

  final WidgetRef ref;
  final String groupId;

  /// 预览能力打包（时间线卡片 / 交付物弹层**共用同一份**）。
  ///
  /// ## 为什么抽成方法
  ///
  /// 两个入口（`ConversationPage.onPreviewAgentFile` 与
  /// `GroupDeliverablesPanel.onPreview`）必须给出**同一套**能力：取字节、
  /// 缩略图占位、外部通道、地图跳转。各自内联一份构造的后果不是编译错误，
  /// 而是「时间线里能预览、交付物弹层里点预览没反应」这类只在真机上才
  /// 能看出的差异（判据同 `tools/check_wiring_parity.sh` 守的接线一致）。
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
    // map spec 的地点行：跳高德。移动端本就是「跳出去打开」的语义，
    // 故这里与 `openExternal` 用同一个 `url_launcher` 入口。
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

  /// 拉取 agent 文件缩略图（仅图片类）。详见桌面端同名方法。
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
      final root = await ref.read(syncLocalRootProvider.future);
      if (root != null && root.trim().isNotEmpty) {
        final stateStore = ref.read(syncStateStoreProvider);
        final workspace = await stateStore.load(workspaceStateKey);
        final workspaceRel = resolveLocalDeliverablePath(
          workspace,
          groupId,
          entry.path,
        );
        if (workspaceRel != null &&
            syncedFileMatchesAgentRevision(
              workspace.files[workspaceRel]!,
              file,
            )) {
          final path = p.join(root, workspaceRel);
          if (await File(path).exists()) return path;
        }

        final singleGroup = await stateStore.load(groupId);
        final singleRel = resolveLocalDeliverablePath(
          singleGroup,
          groupId,
          entry.path,
          layout: DeliverableSyncLayout.singleGroup,
        );
        if (singleRel != null &&
            syncedFileMatchesAgentRevision(
              singleGroup.files[singleRel]!,
              file,
            )) {
          final path = p.join(root, singleRel);
          if (await File(path).exists()) return path;
        }
      }
    } on Object catch (e) {
      SpbLog.debug('读取移动端同步副本失败，继续查下载记录', {'error': '$e'});
    }
    return ref.read(downloadedFileStoreProvider).localPath(groupId, entry);
  }

  /// 在高德地图打开一个地点（map spec 的地点行，issue #12）。
  ///
  /// URL 拼接留在装配层（页面不掌握高德 URI 形状）；与
  /// `_openAgentFileExternal` 共用 `url_launcher`，只是目标域名不同。
  Future<bool> _openMapMarker(MapMarker marker) async {
    final url = Uri.parse(amapMarkerUrl(marker));
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on Object catch (e) {
      SpbLog.warn('打开高德地图失败', {'error': '$e'});
      return false;
    }
  }

  /// 在系统浏览器中打开 UFS 预览面（external 类）。
  ///
  /// 与桌面端的差异只有「用哪个打开器」：移动端用 `url_launcher` 而非
  /// `openInBrowser`（后者在 `spb_platform` 里只实现桌面三平台）。这与
  /// `onOpenLink` 的做法一致。
  ///
  /// 三条物理通道与判据**与桌面端完全相同**（判型在领域层的
  /// [resolveExternalPreviewChannel]，镜像小程序 `previewMode()`）：
  /// - html/xhtml/svg → 一次性预览会话（浏览器免登录）；
  /// - 图片/音视频/PDF → 媒体签名 URL（原生播放器带不了 `Authorization`）；
  /// - Office/压缩包/未知 → 旧预览页（需浏览器侧网关登录会话）。
  ///
  /// 各通道凭证都短期（ticket 2m / 媒体签名 30m），故每次点击现取、不缓存。
  ///
  /// URL 拼接同样留在装配层（页面不掌握 UFS 基地址与预览页路由）；ticket 与
  /// 媒体 URL 由服务端按 `PREVIEW_PUBLIC_BASE_URL` / `UFS_MEDIA_PUBLIC_BASE_URL`
  /// 生成，不在此拼。
  Future<bool> _openAgentFileExternal(AgentFileItem file) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return false;
    final url = Uri.parse(await _agentFilePreviewUrl(file, fileId));
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on Object catch (e) {
      SpbLog.warn('打开 UFS 预览页失败', {'error': '$e'});
      return false;
    }
  }

  /// 解析预览入口地址：按通道建，失败回落旧预览页。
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
}
