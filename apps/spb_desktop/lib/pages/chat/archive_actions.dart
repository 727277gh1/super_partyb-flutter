import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import '../../auth_browser.dart';

/// 在系统浏览器中打开归档结项站点（`GroupListPage.onOpenSnapshotSite` 的装配）。
///
/// ## 相对 URL 必须按当前 origin 补全
///
/// 后端未配置 `ARCHIVE_SNAPSHOT_SITE_BASE_URL` 时 `access_url` 是
/// `/_staging/ufs_sites/{slug}/` 这样的**相对路径**（见 Go
/// `archive_snapshot_dto.go`）。直接交给浏览器会得到 `file:///_staging/...`。
///
/// 补全基准用 [SpbEndpoints.current.ufsBaseUrl] 的 **origin**（scheme+host）：
/// 站点挂在网关域名下，与 UFS 基地址同源（生产都是 `dever.atjog.com`）。
/// 不用 API 基地址（带 `/pba` 前缀，拼出来是 `https://host/pba/_staging/...`）。
///
/// ## 为什么是顶层函数而不是 State 方法
///
/// 它不依赖 `ref`、`widget`、`context` 任何一样——只是「补 URL + 交给浏览器」。
/// 挂在 State 里会让调用方（`ConversationListHostPage.build`，一个 ConsumerWidget）够不到它，
/// 只能绕一圈拿 ref。
Future<bool> openSnapshotSite(ArchiveSnapshot snapshot) async {
  final raw = snapshot.site.accessUrl;
  if (raw == null || raw.isEmpty) return false;
  final uri = resolveArchiveSiteUrl(
    raw,
    ufsBaseUrl: SpbEndpoints.current.ufsBaseUrl,
  );
  if (uri == null) return false;
  final url = uri.toString();
  try {
    await openInBrowser(url);
    return true;
  } on Object catch (e) {
    SpbLog.warn('打开结项站点失败', {'error': '$e'});
    return false;
  }
}

/// 保存快照下载的字节（`GroupListPage.onSaveSnapshot` 的装配）。
///
/// 落地布局 `downloads/archive/<文件名>`：与 `downloads/agent/` 分开，
/// 避免结项记录与交付物混在一起（前者是历史存档，后者是工作产物）。
///
/// 文件名来自 `SnapshotDownloaded.suggestedFileName`（已清洗过非法字符），
/// 但仍做一次段级校验：防御层不该依赖上游「已经清洗过」。
Future<void> saveSnapshotFile(String fileName, List<int> bytes) async {
  // 只取 basename，杜绝 `../` 穿越（即便上游已清洗）。
  final safe = p.basename(fileName);
  if (safe.isEmpty || safe == '.' || safe == '..') {
    throw ArgumentError('非法的文件名：$fileName');
  }
  final dir = await getApplicationSupportDirectory();
  final root = Directory(p.join(dir.path, 'downloads', 'archive'));
  if (!await root.exists()) await root.create(recursive: true);
  await File(p.join(root.path, safe)).writeAsBytes(bytes, flush: true);
}
