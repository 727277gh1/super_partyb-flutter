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
/// 默认是 [NoopNotificationSink]：`flutter test` 里没有平台通道，
/// 真实实现会在 `initialize()` 时抛 `MissingPluginException`（已捕获并降级，
/// 但默认 Noop 更明确）。生产由 [buildProductionOverrides] 覆盖为
/// [LocalNotificationSink]——**不要**在 `main.dart` 里另写一份 override 清单。
///
/// ## 这个默认值曾经静默吃掉了整个通知功能
///
/// 注释原先写着「生产在 `main.dart` 覆盖」，而 `main.dart` 从来没有覆盖过：
/// 生产一直用 Noop → `requestPermission()` 恒 false → `handleItems` 恒返回空，
/// 一条通知都发不出去，且**没有任何报错**（Noop 是合法实现，`if (sink is
/// LocalNotificationSink)` 的分支只是不执行）。单测全绿，因为 harness 自己注入
/// `RecordingNotificationSink`。故 override 清单收敛成一个**可测的函数**
/// （[buildProductionOverrides]），由 `production_overrides_test.dart` 钉住。
///
/// ## 为什么非 autoDispose
///
/// 它持有平台插件的实例与「权限是否已请求」的缓存——随页面重建会重复请求权限。
final notificationSinkProvider = Provider<NotificationSink>((ref) {
  return const NoopNotificationSink();
});

/// 「通知自检」入口（issue #90）。null = 本端装配的不是真 sink → 不展示入口。
///
/// ## 为什么用类型判定而不是再开一个开关
///
/// 自检必须打到**真的**插件上（`initialize` → 权限 → `show` → 等点击），
/// 而 `NotificationSink` 是契约：测试/不支持通知的平台拿到的是
/// `NoopNotificationSink`（它连插件都不碰）。再开一个「支持自检」的布尔就会
/// 与真实能力脱钩（装配改了、布尔忘了改 → 用户点一个永远失败的自检）。
/// 类型判定直接问「你到底是不是那个真实现」。
///
/// 自检的完整编排在 `LocalNotificationSink.selfTest`（含 30 秒点击等待），
/// 本 provider 只负责「有就接、没有就藏」。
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

/// 本次运行是否为远端桌面（RDP）会话（issue #110）。
///
/// ## 它决定什么
///
/// `true` 时应用根节点把子树包进 `SpbMotionTierScope(tier: reduced)`
/// （见 `app.dart` 的 `MaterialApp.builder`），于是**常驻循环动画**
/// （spinner、shimmer、流式光标…）停在稳态：常驻动画就是「一直有帧要传」。
/// 短促的有限过渡（页面淡入、hover 底色）**不受影响**——它们帧数少、
/// 一次就结束；把它们一起禁掉是旧口径（把系统无障碍偏好当成本开关），
/// 已改。
///
/// ## 为什么取 `?? false` 而不是三态
///
/// 探测值本身是三态的（`SpbDisplayEnv.remoteSession`，null = 未探测 /
/// 本平台没实现），诊断报告必须保留 null 与 false 的区别；但**行为**上
/// 「不知道」只能保守地理为「不乱关用户的动画」。两者口径不同是有意的：
/// 报告回答「当时是什么」，这里回答「要不要降级」。
///
/// 默认值在生产由 `main()` 的启动探测写入（`SpbDisplayEnv.detectRemoteSession`）；
/// 测试不必走平台通道，override 本 provider 即可。
final remoteSessionProvider = Provider<bool>((ref) {
  return SpbDisplayEnv.remoteSession ?? false;
});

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
