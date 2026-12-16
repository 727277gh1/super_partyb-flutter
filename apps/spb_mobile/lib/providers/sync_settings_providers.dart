import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';
import 'storage_providers.dart';

/// 同步目录：移动端**固定**为应用支持目录下的 `deliverables/`。
///
/// ## 为什么不用数据库里的绑定值
///
/// 那个绑定是给「用户可选目录」的桌面端用的。移动端没有目录选择器，
/// 用户选不了，故目录恒定；若去读绑定表反而会出现「表为空 → 未选目录 →
/// 同步报错」的假故障。
final syncLocalRootProvider = FutureProvider<String?>((ref) async {
  final dir = await getApplicationSupportDirectory();
  return p.join(dir.path, 'deliverables');
});

/// 目录选择器：移动端**没有**该能力，恒返回 null（用户取消）。
///
/// 返回 null 而非抛异常：设置页把 null 当「用户取消」处理，于是按钮点了
/// 没有副作用——比抛异常后弹一个用户无法解决的错误要好。
final pickDirectoryProvider = Provider<PickSettingsDirectory>((ref) {
  return ({String? title}) async => null;
});

/// 偏好键（与桌面端保持一致，便于将来跨端迁移偏好）。
///
/// ## 为什么没有对应的「过滤配置」provider
///
/// 本文件曾有一个「同步过滤配置」provider（读这两个键拼成
/// `SyncFilterConfig`），但它**没有任何 watch 点**——只有
/// `saveSyncSettingsProvider` 里一句 `ref.invalidate`，而 invalidate 一个无人
/// 订阅的 provider 是空操作。真正同步走 [runSyncActionProvider]，它直接读
/// `loadSyncSettingsProvider` 的 `settings.filter`。
///
/// 过滤配置的真源就是 **`SyncSettings.filter`**。
const String includeMediaPrefKey = 'sync.include_media';

const String maxFileSizePrefKey = 'sync.max_file_size';

/// 偏好键：同步范围（JSON，见 `SyncScopeConfig.encode`）。
const String scopePrefKey = 'sync.scope';

/// 偏好键：拉取范围（天）。缺省 = 不限历史。
const String sinceDaysPrefKey = 'sync.since_days';

/// 偏好键：自动同步（JSON，见 `AutoSyncConfig.encode`）。
///
/// ## 移动端为什么也读写它
///
/// 移动端**不装配排程器**（后台定时器在 Android/iOS 上不可靠，系统会冻结
/// 或杀掉进程），设置页也不渲染该区块（`SettingsPage.showAutoSync` 为
/// false）。但仍然原样读写这个键：同一份 `SyncSettings` 会在两端之间被
/// 传递（例如用户先在桌面端开过自动同步），若这里把字段丢掉，一次移动端
/// 保存就会**静默清掉**桌面端的配置——而用户完全不知道发生了什么。
///
/// 即：移动端「不实现」不等于「可以破坏」。
const String autoSyncPrefKey = 'sync.auto';

// ==================== 设置页 ====================

/// 读取完整的同步设置（表单的初值）。
///
/// 与桌面端的差异：目录**不是**从数据库绑定读，而是恒定的沙箱路径
/// （移动端没有目录选择器）。见 [syncLocalRootProvider]。
final loadSyncSettingsProvider = Provider<LoadSyncSettings>((ref) {
  return () async {
    final prefs = ref.read(preferencesStoreProvider);
    final root = await ref.read(syncLocalRootProvider.future);

    return SyncSettings(
      localRoot: root,
      scope: SyncScopeConfig.decode(await prefs.getString(scopePrefKey)),
      filter: SyncFilterConfig(
        includeMedia: await prefs.getBool(
          includeMediaPrefKey,
          defaultValue: false,
        ),
        maxFileSize: await prefs.getInt(
          maxFileSizePrefKey,
          defaultValue: defaultMaxFileSize,
        ),
      ),
      sinceDays: await _readSinceDays(prefs),
      auto: AutoSyncConfig.decode(await prefs.getString(autoSyncPrefKey)),
    );
  };
});

/// 保存同步设置（**整份提交**）。
///
/// 移动端**不写目录**：目录是系统分配的，写了也不会生效（下次读仍从
/// `path_provider` 取）。其余字段正常落盘。
final saveSyncSettingsProvider = Provider<SaveSyncSettings>((ref) {
  return (SyncSettings settings) async {
    final prefs = ref.read(preferencesStoreProvider);

    await prefs.setString(scopePrefKey, settings.scope.encode());
    await prefs.setBool(
      includeMediaPrefKey,
      value: settings.filter.includeMedia,
    );
    await prefs.setInt(maxFileSizePrefKey, value: settings.filter.maxFileSize);

    final days = settings.sinceDays;
    if (days == null || days <= 0) {
      await prefs.remove(sinceDaysPrefKey);
    } else {
      await prefs.setInt(sinceDaysPrefKey, value: days);
    }

    // 原样写回（本端不消费它，但**不能丢**，见 [autoSyncPrefKey] 的说明）。
    await prefs.setString(autoSyncPrefKey, settings.auto.encode());

    // 无需 invalidate：过滤/范围/天数的真源是 `SyncSettings`，而
    // `loadSyncSettingsProvider` 是个普通 `Provider`（不是 FutureProvider），
    // 每次调用都现读偏好表。
    //
    // 尤其**不要** invalidate `syncLocalRootProvider`：移动端目录由系统分配
    // （`getApplicationSupportDirectory`），本方法从不写目录，invalidate 它
    // 只会白跑一次 IO。
  };
});

/// 读取可勾选的对话列表（同步范围用）。
final loadSyncGroupsProvider = Provider<LoadSyncGroups>((ref) {
  return () async {
    final api = ref.read(chatApiProvider);
    return api.listGroups(limit: 200);
  };
});

/// 扫描本地同步目录（清理与统计用）。
final scanLocalGroupsProvider = Provider<ScanLocalGroups>((ref) {
  return () async {
    final root = await ref.read(syncLocalRootProvider.future);
    if (root == null || root.trim().isEmpty) return const [];
    return scanLocalGroups(root);
  };
});

/// 执行清理计划。
final executePruneProvider = Provider<ExecutePrune>((ref) {
  return (PrunePlan plan) async {
    final root = await ref.read(syncLocalRootProvider.future);
    if (root == null || root.trim().isEmpty) {
      throw const PlatformError('未找到可用的同步目录');
    }
    return executePrunePlan(localRoot: root, plan: plan);
  };
});

/// 读取 `since_days`：缺失、非法、`<= 0` 都视为「不限」。
Future<int?> _readSinceDays(PreferencesStore prefs) async {
  final raw = await prefs.getString(sinceDaysPrefKey);
  if (raw == null) return null;
  final parsed = int.tryParse(raw);
  if (parsed == null) {
    SpbLog.warn('since_days 偏好不是合法整数，按「不限」处理', {'value': raw});
    return null;
  }
  return parsed > 0 ? parsed : null;
}
