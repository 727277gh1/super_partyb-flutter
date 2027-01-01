import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

import 'auth_providers.dart';
import 'chat_providers.dart';
import 'identity_providers.dart';
import 'network_providers.dart';
import 'notification_providers.dart';
import 'session_providers.dart';
import 'session_state_providers.dart';

/// 两端只装配依赖，拉取、判重、已读与展示策略统一在 domain。
final noticeCenterProvider = Provider.autoDispose<NoticeCenter?>((ref) {
  final authenticated = ref.watch(authStateProvider).isAuthenticated;
  ref.watch(sessionRevisionProvider);
  final sink = ref.watch(notificationSinkProvider);
  if (!authenticated || sink is NoopNotificationSink) return null;
  final state = ref.watch(notificationStateStoreProvider);
  final tokens = ref.watch(tokenStoreProvider);
  final center = NoticeCenter(
    api: NoticesApi(ref.watch(dioProvider)),
    inbox: ConfirmationNotificationInbox(
      store: state,
      show: (notice) async {
        if (!ref.mounted || ref.read(windowFocusedProvider)) return false;
        if (sink is LocalNotificationSink) return sink.showChecked(notice);
        await sink.show(notice);
        return true;
      },
      cancel: sink.cancel,
      canNotify:
          sink is LocalNotificationSink && supportsBackgroundNotifications
          ? sink.hasPermission
          : sink.requestPermission,
    ),
    sessionVersion: () async =>
        await tokens.read() == null ? null : state.generation(),
    isFocused: () => ref.read(windowFocusedProvider),
  );
  ref.onDispose(center.dispose);
  ref.onCancel(center.stop);
  ref.onResume(center.start);
  center.start();

  // SSE → 通知加速器（§6.111）：轮次终态与确认卡变化到达时立刻拉一次表，
  // 周期兜底退化成 60 秒。
  //
  // ## 为什么在这里订阅而不是页面里
  //
  // 通知是**跨群**的：用户看着 A 群，B 群跑完也要立刻弹。页面级的订阅只看得见
  // 自己那个 group 的事件，且页面不在时就没有订阅——这正是原来只能靠 15 秒轮询
  // 的原因。
  //
  // ## 代价（写下来，别下次又当 bug 改回去）
  //
  // 它把 SSE 长连接从「打开对话/设置页时才有」变成「登录期间常驻」。换来的是
  // 通知延迟从 ≤15 秒降到几百毫秒。连接是 user 级的单条复用流（不是每页一条），
  // 空闲时只有心跳；若将来要按「前后台」掐连接，改这里的 gate 即可，不要删订阅。
  //
  // ## 只发信号，不带数据
  //
  // `poke()` 内部仍是 `GET /me/notices`——收敛去重与跨端已读都在服务端的表里
  // （见 `EventTypes.noticeAffecting` 的注释）。
  final userId = ref.watch(currentUserIdProvider).value ?? '';
  if (userId.isNotEmpty) {
    final stream = ref.watch(chatStreamControllerProvider(userId));
    // 不 await：provider body 必须同步返回。ensureConnected 幂等。
    unawaited(stream.ensureConnected());
    final sub = stream.noticeSignals.listen((_) => center.poke());
    ref.onDispose(() => unawaited(sub.cancel()));
  }

  return center;
});

/// 通知中心未读数（概览「更多 → 通知中心」的一行提示用）。
///
/// 与桌面端同名同形：托盘角标与概览提示读同一个值，避免两处各算一套。
final noticeUnreadProvider = StreamProvider.autoDispose<int>((ref) async* {
  final center = ref.watch(noticeCenterProvider);
  if (center == null) {
    yield 0;
    return;
  }
  yield center.snapshot.unread;
  yield* center.changes.map((snapshot) => snapshot.unread);
});

/// 启动、登录和回前台时协调；keep 策略不会因重复调用推迟既有周期。
final reconcileNotificationPollingProvider = Provider<Future<void> Function()>((
  ref,
) {
  return () async {
    final scheduler = ref.read(notificationPollingSchedulerProvider);
    if (!scheduler.supported) return;
    final tokens = await ref.read(tokenStoreProvider).read();
    final sink = ref.read(notificationSinkProvider);
    await scheduler.reconcile(
      enabled:
          tokens != null &&
          sink is LocalNotificationSink &&
          await sink.hasPermission(),
    );
  };
});
