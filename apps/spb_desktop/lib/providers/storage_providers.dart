import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_core/spb_core.dart';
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

/// 离线写队列的持久化（issue #26 切片 C / issue #30）。
///
/// 与上面两个 store 的关键差异：**它不是可丢弃数据**。队列装的是用户敲进去、
/// 还没发出去的文本——`DriftOutboxStore` 的读写失败一律抛 `StorageError`
/// 而非静默降级（设计文档 §7bis.9）。故它不参与 `resetAll`（见
/// `DriftSyncStateStore`）：**退出登录不该删掉未发送的消息**。
final outboxStoreProvider = Provider<OutboxStore>((ref) {
  return DriftOutboxStore(ref.watch(appDatabaseProvider));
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

/// 本地同步数据库（同步状态 + 偏好 + 目录绑定）。
///
/// ## 为什么用 `LazyDatabase` 而不是直接 `NativeDatabase`
///
/// 开库是 IO（建目录 + 打开文件）。用 `LazyDatabase` 把这一步推迟到**首次
/// 真正查询**时，构造 Provider 不会阻塞 UI 线程；同时 `NativeDatabase` 默认
/// 在**后台 isolate** 里执行查询，避免同步大批量写入卡住界面。
///
/// 非 autoDispose：drift 持有文件句柄，随页面重建会反复开库。
/// `ref.onDispose` 保证应用退出时关闭（否则测试里会留下未关闭的库）。
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  // 懒开 + 后台 isolate 执行查询：见 spb_data 的 openAppDatabaseAt 说明。
  final db = openAppDatabaseAt(_dbFile());
  ref.onDispose(db.close);
  return db;
});

/// 数据库文件位置。
///
/// 用应用数据目录：同步状态必须**跨启动持久**，放在临时目录里会让每次启动
/// 都退化成全量同步。
///
/// 这里手写路径而不用 `path_provider`：后者需要平台通道，在 `flutter test`
/// 里会抛 `MissingPluginException`——而 provider 一旦在测试里被读到就会炸。
/// 解析逻辑在 `spb_core` 的 `defaultAppDataDir`（纯函数，可无头单测）：
/// Windows 用 `%APPDATA%`，Linux 用 `XDG_DATA_HOME`/`$HOME`，与
/// `FileLogSink` 的日志目录**同一根**。
///
/// ⚠️ 曾经只认 Linux 变量：Windows 上两者都拿不到，`sync.db` 落到临时
/// 目录且同步状态每次启动清零——日志里只有一句误导性的
/// 「未找到 XDG_DATA_HOME 与 HOME」。
File _dbFile() {
  final base = defaultAppDataDir();
  if (base == null) {
    // 极端环境（无 HOME/APPDATA）：退回临时目录。同步状态会不跨启动，但功能可用。
    SpbLog.warn('未能解析应用数据目录，同步状态将不持久');
    return File('${Directory.systemTemp.path}/super_partyb-sync.db');
  }
  final dir = Directory(base);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return File('${dir.path}/sync.db');
}

/// 同步状态存储（具体类型 [DriftSyncStateStore]）。
///
/// ## 为什么暴露具体类型而不是 [SyncStateStore] 接口
///
/// 「换目录必须重置同步状态」需要 `bindLocalRoot`——它把「写入目录绑定」与
/// 「清空状态」放在**同一事务**里，这是 [SyncStateStore] 接口没表达的能力
/// （接口只有 `resetAll`，单独调它会留下「目录已改但状态清空失败」的窗口）。
/// 让本 Provider 返回具体实现，使装配层能用到这个事务化方法，而不必为了
/// 一个方法去改 domain 的契约。
final syncStateStoreProvider = Provider<DriftSyncStateStore>((ref) {
  return DriftSyncStateStore(ref.watch(appDatabaseProvider));
});

/// 本地偏好存储。
final preferencesStoreProvider = Provider<PreferencesStore>((ref) {
  return PreferencesStore(ref.watch(appDatabaseProvider));
});
