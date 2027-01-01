import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

/// 本地通知发送能力（issue #21）。
///
/// 默认 [NoopNotificationSink]；生产由 [buildProductionOverrides] 覆盖为
/// [LocalNotificationSink]（Android 走 `NotificationManager` + 运行时权限，
/// iOS 走 `UNUserNotificationCenter`）。见桌面端同名字段文档（两侧保持同构）——
/// 也包括「这个默认值曾经静默吃掉整个通知功能」那段。
final notificationSinkProvider = Provider<NotificationSink>((ref) {
  return const NoopNotificationSink();
});

/// 「通知自检」入口（issue #90）。null = 本端装配的不是真 sink → 不展示入口。
///
/// 与桌面端同名同构（判定用类型而不是开关，理由见那里）。移动端尤其需要它：
/// Android 13+ 的运行时权限、后台/被杀后点通知冷启动都只能在真机（或 CI
/// emulator）上验，而「弹得出、点得回」这一条至少能让用户自己先跑一遍。
final notificationSelfTestProvider =
    Provider<Future<NotificationSelfTestReport> Function()?>((ref) {
      final sink = ref.watch(notificationSinkProvider);
      return sink is LocalNotificationSink ? sink.selfTest : null;
    });

/// 主窗口/应用当前是否聚焦（可写）。
///
/// ## 为什么是 `NotifierProvider` 而不是 `StateProvider`
///
/// Riverpod 3 移除了顶层 `StateProvider` 构造函数（只剩 `NotifierProvider`）。
/// 本文件其余可写状态也都用 `NotifierProvider`（见 [authStateProvider]）。
class WindowFocusedNotifier extends Notifier<bool> {
  @override
  bool build() => true;

  /// 设置聚焦状态（平台事件推送）。
  ///
  /// 相同值时不触发重建（焦点事件可能密集）。
  void set(bool value) {
    if (state == value) return;
    state = value;
  }
}

/// 见 [WindowFocusedNotifier] 的文档。初始 true（保守：启动时不打扰）。
final windowFocusedProvider = NotifierProvider<WindowFocusedNotifier, bool>(
  WindowFocusedNotifier.new,
);

/// 旧确认卡判定器仅保留权限和点击接线，生产通知统一消费 NoticeCenter。
final confirmationNotifierProvider = Provider<ConfirmationNotifier>((ref) {
  return ConfirmationNotifier(
    sink: ref.watch(notificationSinkProvider),
    isWindowFocused: () => ref.read(windowFocusedProvider),
  );
});

final notificationStateStoreProvider = Provider<NotificationStateStore>((ref) {
  final store = NotificationStateStore.open(
    () async => File(
      p.join((await getApplicationSupportDirectory()).path, 'notifications.db'),
    ),
  );
  ref.onDispose(store.close);
  return store;
});

/// 后台检查读数（上次成功时刻 + 最近一次结局，设置页展示用）。
///
/// 返回 null = 该端根本没有后台排程（桌面端 / iOS），设置页据此不展示那一行。
final backgroundCheckReportProvider =
    Provider<Future<BackgroundCheckReport> Function()?>((ref) {
      if (!supportsBackgroundNotifications) return null;
      return ref.watch(notificationStateStoreProvider).backgroundCheckReport;
    });

final notificationPollingSchedulerProvider =
    Provider<NotificationPollingScheduler>(
      (ref) => const NoopNotificationPollingScheduler(),
    );
