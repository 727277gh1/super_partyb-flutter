import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';

/// 对话列表缓存（issue #26 切片 A）。
final groupCacheStoreProvider = Provider<GroupCacheStore>((ref) {
  return DriftGroupCacheStore(ref.watch(appDatabaseProvider));
});

/// 对话 timeline 只读缓存（issue #26 切片 B / issue #29）。
///
/// 与 [groupCacheStoreProvider] 同取向：同一个 [AppDatabase]，同一个 Provider
/// 形态，差异只在契约与表。**不随同步状态清空**（`DriftSyncStateStore.resetAll`
/// 只碰同步表，见 `docs/offline-cache-design.md` §6.3）。
final timelineCacheStoreProvider = Provider<TimelineCacheStore>((ref) {
  return DriftTimelineCacheStore(ref.watch(appDatabaseProvider));
});

/// 本地 agent 选择（`groupId → 该对话接下来由谁回答`，三态见 [AgentChoice]）。
///
/// ## 为什么是应用级 Provider 而不是页面 State
///
/// 语义是「**这个对话**接下来由谁回答」，生命周期与对话绑定：选完返回列表、
/// 再进来仍应是用户选的那个（含「自动路由」）。放页面 State 里则随页面销毁
/// 而丢 → 重进回落成服务端绑定值，界面显示某个具体 agent、发送走 `manual`，
/// 用户选的「自动」被静默改掉。webapp 的 `agentByGroup[groupId]` 同样是应用级
/// map（见 super_partyb `useChatStore`），此处与之对齐。
///
/// 不参与 `resetAll`：它不存凭证、不存与服务端冲突的事实，只是本端的 UI
/// 选择；换账号后 groupId 也不同（旧条目自然不会命中）。
final agentChoiceStoreProvider = Provider<AgentChoiceStore>((ref) {
  return AgentChoiceStore();
});

/// 离线写队列的持久化（issue #26 切片 C / issue #30）。
///
/// 与上面两个 store 的关键差异：**它不是可丢弃数据**。队列装的是用户敲进去、
/// 还没发出去的文本——`DriftOutboxStore` 的读写失败一律抛 `StorageError`
/// 而非静默降级（设计文档 §7bis.9）。故它不参与 `resetAll`（见
/// `DriftSyncStateStore`）：**退出登录不该删掉未发送的消息**。
final outboxStoreProvider = Provider<OutboxStore>((ref) {
  return DriftOutboxStore(ref.watch(appDatabaseProvider));
});

/// 本地同步数据库。
///
/// 用 `path_provider` 的应用支持目录（移动端唯一可写的持久位置）：
/// 同步状态必须**跨启动持久**，否则每次启动都退化成全量同步。
///
/// 路径是异步拿到的，故用 `openAppDatabaseLazy`（首次查询时才解析）。
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = openAppDatabaseLazy(() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'sync.db'));
  });
  ref.onDispose(db.close);
  return db;
});

/// 同步状态存储（具体类型，理由见桌面端同名 Provider）。
final syncStateStoreProvider = Provider<DriftSyncStateStore>((ref) {
  return DriftSyncStateStore(ref.watch(appDatabaseProvider));
});

/// 本地偏好存储。
final preferencesStoreProvider = Provider<PreferencesStore>((ref) {
  return PreferencesStore(ref.watch(appDatabaseProvider));
});
