import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';
import 'platform_providers.dart';
import 'storage_providers.dart';

/// 当前同步目录（从数据库绑定读取，**未绑定时回落到默认目录**）。
///
/// ## 为什么目录绑定要单独读（而不是放偏好表）
///
/// 「换目录必须重置同步状态」这条规则要求**目录写入与状态清空在同一事务**里
/// 完成（见 `DriftSyncStateStore.bindLocalRoot`）。若目录存在偏好表、状态存在
/// 状态表，就会出现「目录已改、状态没清」的中间态——表现为「换目录后同步
/// 显示成功，但新目录是空的」。
///
/// ## 为什么要有默认值（`effectiveSyncLocalRoot` 的分工）
///
/// 此前 null = 「尚未选择，不能同步」——于是首次启动的用户必须先进设置页选
/// 目录，否则托盘「立即同步」是禁用的、进对话的按需同步被 `canSync` 跳过。
/// 用户报障原话是「同步目录如果没选的话给个默认设置」。判据见
/// `spb_domain` 的 `defaultSyncLocalRoot`（优先 `~/Documents/Super PartyB`，
/// 不可用时落到应用数据目录）。
final syncLocalRootProvider = FutureProvider<String?>((ref) async {
  final store = ref.watch(syncStateStoreProvider);
  final (root, _) = await effectiveSyncLocalRoot(store);
  return root;
});

/// 当前生效目录是否为**默认值**（用户从未绑定过目录）。
///
/// 与 [syncLocalRootProvider] 同源、同一次解析：设置页拿它区分
/// 「默认，可修改」与「已选择」。`false` = 用户绑定过目录（**含**后来
/// 又解绑/绑成空串的——此时两个 provider 一起回落到默认值， UI 会同时
/// 显示「默认，可修改」，两个读数说的是同一件事）。
final syncLocalRootIsDefaultProvider = FutureProvider<bool>((ref) async {
  final store = ref.watch(syncStateStoreProvider);
  final (_, isDefault) = await effectiveSyncLocalRoot(store);
  return isDefault;
});

/// 有效的同步目录 = 用户绑定过的目录 ?? **默认目录**。
///
/// ## 为什么两处读点必须共用本函数
///
/// 两个读点：[syncLocalRootProvider]（托盘/门控/自动同步）与
/// [loadSyncSettingsProvider]（设置页表单）。若只在一处加默认值，就会出现
/// 「托盘认为未配置（按钮置灰）但设置页显示了一个目录」——用户看得见却用不了。
/// 这与 AGENTS.md §6.17 的接线漂移同一取向：同一份判断不该抄两遍。
///
/// 返回值是 `(root, isDefault)` 二元组：[isDefault] 表示该目录是**推导出的
/// 默认值**而非用户绑定的（[syncLocalRootIsDefaultProvider] 同源消费它）。
///
/// ## 为什么默认目录要顺手建出来
///
/// - 「打开同步目录」托盘项会 `revealPath`——目录不存在时它返回 false，
///   表现成「点了没反应」（§6.41 的同一症状）；
/// - 同步引擎写文件时会自己建父目录，但用户点开资源管理器时不该看到「空目录
///   都不存在」的困惑。
///
/// 创建失败**不算错**：同步时会再试一次（`LocalFileSink` 也会建），这里只记
/// 一条 warn 留证据。
Future<(String?, bool)> effectiveSyncLocalRoot(
  DriftSyncStateStore store,
) async {
  final bound = await store.boundLocalRoot();
  if (bound != null && bound.trim().isNotEmpty) {
    return (bound, false);
  }

  final root = defaultSyncLocalRoot(
    environment: Platform.environment,
    isWindows: HostPlatform.current() == HostPlatform.windows,
    documentsExists: _documentsDirectoryExists(),
  );
  if (root == null) {
    // 连 home 都拿不到（极端沙箱）：保持「未配置」语义，设置页会提示选目录。
    SpbLog.warn('无法推导默认同步目录（无 HOME/USERPROFILE），请手动选择');
    return (null, true);
  }

  try {
    final dir = Directory(root);
    if (!dir.existsSync()) dir.createSync(recursive: true);
  } catch (e) {
    // 目录建不出来不代表目录本身不可用（例如只读挂载点、稍后由同步引擎
    // 以其它路径写入）；不让它阻断设置页与门控。
    SpbLog.warn('创建默认同步目录失败', {'root': root, 'error': '$e'});
  }
  SpbLog.info('使用默认同步目录', {'root': root});
  return (root, true);
}

/// `<home>/Documents` 是否存在（`defaultSyncLocalRoot` 的输入之一）。
///
/// 只看这一层，不拼接产品名：`Super PartyB` 子目录会在
/// [effectiveSyncLocalRoot] 里按需创建。
bool _documentsDirectoryExists() {
  final env = Platform.environment;
  final home =
      (HostPlatform.current() == HostPlatform.windows
              ? env['USERPROFILE']
              : env['HOME'])
          ?.trim();
  if (home == null || home.isEmpty) return false;
  try {
    return Directory('$home/Documents').existsSync();
  } catch (_) {
    // 权限异常等：当作不存在，回落到应用数据目录。
    return false;
  }
}

/// 目录选择器（平台能力）。
///
/// 包装成 `PickSettingsDirectory`（可选 title 参数）供设置页注入——页面不直接
/// 依赖 `spb_platform`。
final pickDirectoryProvider = Provider<PickSettingsDirectory>((ref) {
  final caps = ref.watch(desktopCapabilitiesProvider);
  return ({String? title}) => caps.pickDirectory(title: title ?? '选择交付物同步目录');
});

/// 偏好键：是否同步媒体。
///
/// ## 为什么没有对应的「过滤配置」provider
///
/// 本文件曾有一个「同步过滤配置」provider（读本键 + [maxFileSizePrefKey]
/// 拼成 `SyncFilterConfig`），但它**没有任何 watch 点**——只有
/// `saveSyncSettingsProvider` 里一句 `ref.invalidate`，而 invalidate 一个无人
/// 订阅的 provider 是空操作。真正同步走 [_runSync]，它直接读
/// `loadSyncSettingsProvider` 的 `settings.filter`。
///
/// 过滤配置的真源就是 **`SyncSettings.filter`**（经 `saveSyncSettingsProvider`
/// 落盘到下面这两个键）。
const String includeMediaPrefKey = 'sync.include_media';

/// 偏好键：单文件体积上限（字节）。
const String maxFileSizePrefKey = 'sync.max_file_size';

/// 偏好键：同步范围（JSON）。
///
/// ## 为什么范围要序列化成 JSON 存一个键
///
/// 范围是「是否全部 + 勾选哪些」的复合值，两者必须**一起**变（`allGroups`
/// 与 `groupIds` 分开存会出现「全部=true 且勾了三个」这种无法解释的组合）。
/// 存一个键天然保证原子性。
const String scopePrefKey = 'sync.scope';

/// 偏好键：拉取范围（天）。缺省 = 不限历史。
const String sinceDaysPrefKey = 'sync.since_days';

/// 偏好键：自动同步（JSON，见 [AutoSyncConfig.encode]）。
///
/// 与 [scopePrefKey] 同一理由存成单个 JSON 键：`onLaunch` 与
/// `intervalMinutes` 是一个意图的两个维度，分开存会留下「写了一半」的中间态。
const String autoSyncPrefKey = 'sync.auto';

/// 进入对话时的同步冷却闸（每 group 独立计时）。
///
/// 语义见 [GroupSyncThrottle]（`spb_domain`）。这里只负责持有实例。
///
/// **非** autoDispose：它记的是「刚才试过」，而用户会在多个对话之间来回切；
/// 每次切对话重建实例等于没有冷却。
final groupSyncThrottleProvider = Provider<GroupSyncThrottle>((ref) {
  return GroupSyncThrottle();
});

// ==================== 设置页 ====================

/// 读取完整的同步设置（表单的初值）。
///
/// ## 为什么目录来自状态库、其余来自偏好表
///
/// 目录必须与「清空同步状态」同事务，故存在 `sync_bindings` 表（见
/// [syncStateStoreProvider]）；其余字段无此约束，存偏好表更直白。
final loadSyncSettingsProvider = Provider<LoadSyncSettings>((ref) {
  return () async {
    final store = ref.read(syncStateStoreProvider);
    final prefs = ref.read(preferencesStoreProvider);
    final (root, _) = await effectiveSyncLocalRoot(store);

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

/// 保存同步设置（**整份提交**，一次性落盘）。
///
/// ## 顺序是有语义的：先写目录（含状态重置事务），再写其余偏好
///
/// 目录写入会清空同步状态，而偏好写入与它无关。若先写偏好再写目录，中途失败
/// 会留下「新偏好 + 旧目录」——那还算安全（目录没变，状态没清）。反过来
/// 「新目录 + 旧偏好」也不致命。真正致命的是**目录已改但状态没清**，而那由
/// `bindLocalRoot` 的事务保证，故只要走它就安全。
final saveSyncSettingsProvider = Provider<SaveSyncSettings>((ref) {
  return (SyncSettings settings) async {
    final store = ref.read(syncStateStoreProvider);
    final prefs = ref.read(preferencesStoreProvider);

    // 目录：绑定 + 必要时清空同步状态（同一事务）。
    await store.bindLocalRoot(settings.localRoot);

    await prefs.setString(scopePrefKey, settings.scope.encode());
    await prefs.setBool(
      includeMediaPrefKey,
      value: settings.filter.includeMedia,
    );
    await prefs.setInt(maxFileSizePrefKey, value: settings.filter.maxFileSize);

    final days = settings.sinceDays;
    if (days == null || days <= 0) {
      // 显式删除而不是写 "0"：读侧把「缺失」与「0」都当不限，但存 "0" 会让
      // 配置文件里出现一个需要解释的字段。
      await prefs.remove(sinceDaysPrefKey);
    } else {
      await prefs.setInt(sinceDaysPrefKey, value: days);
    }

    await prefs.setString(autoSyncPrefKey, settings.auto.encode());

    // 让同步相关 provider 重新读取（设置已变）。
    //
    // 只 invalidate 目录：过滤配置没有独立 provider，它的真源是
    // `SyncSettings.filter`（[loadSyncSettingsProvider] 每次现读），故无需
    // 在此额外通知。
    ref.invalidate(syncLocalRootProvider);
    // 与目录同源的「是否默认」标记：任何一次保存都会 bindLocalRoot（把
    // 当前路径显式落库），此后它就不再是「默认」——UI 标签必须跟着消失，
    // 否则用户保存过后仍看到「默认，可修改」。
    ref.invalidate(syncLocalRootIsDefaultProvider);

    // 换目录 = 每个 group 都该重新判定（新目录下什么都没有）。
    //
    // ## 为什么必须显式清，而不是等冷却期过去
    //
    // 冷却闸记的是「这个 group 刚才试过」。换了目录之后，用户打开对话时
    // 目录里**确实**没有那些文件——但闸还挡着，于是提示条不出现、用户以为
    // 「同步坏了」。这与 `bindLocalRoot` 里「换目录必须重置同步状态」是
    // 同一个道理：目录变了，所有「相对该目录」的判断都失效。
    ref.read(groupSyncThrottleProvider).reset();
  };
});

/// 读取可勾选的对话列表（同步范围用）。
///
/// 取一页（上限 200）而非全部分页：设置页是勾选界面，超出这个量级用户也
/// 不会手工勾选；而全量分页会让打开设置页变慢。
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
///
/// 用**当前**目录而非闭包捕获的目录：用户可能刚在设置页改了目录就点清理，
/// 捕获旧目录会去清理上一个目录（而 UI 显示的是新目录）。
final executePruneProvider = Provider<ExecutePrune>((ref) {
  return (PrunePlan plan) async {
    final root = await ref.read(syncLocalRootProvider.future);
    if (root == null || root.trim().isEmpty) {
      throw const PlatformError('请先选择同步目录');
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
