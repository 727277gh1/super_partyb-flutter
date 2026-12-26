import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';

import 'auth_providers.dart';
import 'session_providers.dart';

/// 每次请求都把基地址重写成「当前生效的端点」（issue #50 运行中降级/升级）。
///
/// ## 为什么不 `ref.watch` 端点状态
///
/// `SpbEndpoints.current` 是 `spb_core` 的静态字段（纯 Dart 包，无 Riverpod）。
/// 让 `dioProvider` 去 watch 它意味着「端点变化 → 重建 Dio」——而 Dio 与
/// SseClient 的身份被 `ChatStreamController` 与页面的 `??=` 订阅持有，重建会
/// 让旧订阅挂在已 dispose 的实例上（时间线静默冻结）。
///
/// 拦截器把「读哪个 host」推迟到**每次请求**，Dio 实例因此可以长命。
/// 详见 `EndpointRewriteInterceptor` 的文档。
///
/// [ufs] 为真时读 `ufsBaseUrl`（文件服务的基地址与前缀都和 API 不同）。
EndpointRewriteInterceptor _endpointRewrite({bool ufs = false}) {
  return EndpointRewriteInterceptor(
    resolveBaseUrl: () =>
        ufs ? SpbEndpoints.current.ufsBaseUrl : SpbEndpoints.current.apiBaseUrl,
  );
}

/// 全局 Dio 实例（单例）。
///
/// 用 `Provider`（非 autoDispose）：Dio 持有连接池，随页面销毁重建会丢掉
/// keep-alive 连接，得不偿失。
final dioProvider = Provider<Dio>((ref) {
  final tokenProvider = ref.watch(sessionTokenProvider);
  final override = ref.watch(devUserHeaderOverrideProvider);
  final manager = ref.watch(sessionManagerProvider);

  final auth = AuthInterceptor(
    tokenProvider: tokenProvider,
    // 生产为 null（见 devUserHeaderOverrideProvider 的说明）。
    userHeaderOverride: override,
    // 401 时刷新凭证并重放原请求。用 `refreshWithOutcome` 而非 `refresh`：
    //
    // 刷新失败有**两种含义相反**的情形（见 `TokenRefreshStatus`）：
    // - 服务端明确拒绝（`invalid_grant`）→ 确实该回登录页；
    // - 网络层失败（休眠唤醒 / 切网）→ **保留登录态**，下次请求再试。
    //
    // 用旧的布尔回调会把后者也当成「无法刷新」，于是「放置一段时间就被登出、
    // 关闭重开又正常」（2026-10 用户报障）。
    onUnauthorizedOutcome: manager.refreshWithOutcome,
    onSessionExpired: _sessionExpiredHandler(ref),
  );

  // 基地址读 `SpbEndpoints.current` 而非编译期常量：启动探测可能已把 host
  // 升级到 IPv6 源站域名（见 `packages/spb_core/lib/src/endpoints.dart`）。
  // 未调用 resolve 时两者完全相等，行为零变化。
  final dio = createDio(
    baseUrl: SpbEndpoints.current.apiBaseUrl,
    interceptors: [auth, _endpointRewrite()],
  );
  // 回填重放用的 Dio：必须是同一个实例（否则丢掉连接池与其余拦截器），
  // 而它又是本拦截器的构造参数之一，只能构造后回填。
  auth.replayDio = dio;
  return dio;
});

/// 把「会话确定失效」接到认证状态（两端 `dioProvider` / `ufsDioProvider` 共用）。
///
/// ## 为什么必须有这一行（否则「跳登录页」永远不会发生）
///
/// `AuthInterceptor` 只把 401 归一化成 `AuthError` 抛给调用方，而各页面拿到它
/// 只翻成一句 SnackBar 文案（如「登录已过期，请重新登录」），**没有任何一处**
/// 把认证状态推进到未登录。于是会话真的过期后用户卡在当前页面，只能手动进
/// 设置页点「退出登录」。
///
/// 接上之后链路是：401 → `onSessionExpired` → [markUnauthenticated] →
/// [AuthRefreshNotifier] 通知 → 路由守卫重定向到 `/login?from=<当前页>`。
///
/// ## 用 `read` 而非 `watch`
///
/// `dioProvider` 若 watch 认证状态，**每次登录/登出都会重建 Dio**——而 Dio 与
/// SseClient 的身份被 `ChatStreamController` 与页面的 `??=` 订阅持有，重建会让
/// 旧订阅挂在已 dispose 的实例上（时间线静默冻结，见 [sseClientProvider] 的
/// 同一条说明）。回调只在**触发时**读 notifier，不建立依赖。
void Function(String message) _sessionExpiredHandler(Ref ref) {
  return (message) {
    SpbLog.warn('会话失效，回到登录页', {'reason': message});
    ref.read(authStateProvider.notifier).markUnauthenticated(message);
  };
}

/// SSE 客户端（单例）。
///
/// ## 不 autoDispose：切 group 只换聚焦目标、**不重连**
///
/// SSE 是 user 级订阅，若随页面销毁重建，每次进对话都要重新建连 + 回放，
/// 白白多一次往返。
///
/// ## 所有权约定（重要）：本 provider 拥有 [SseClient] 的 dispose
///
/// `ChatStreamController` 是 `autoDispose`（页面退出即释放），但**它不得关闭
/// 这里创建的 SseClient**——那会让「离开一次对话页」变成「永久失去实时流」
/// （关闭后所有帧被静默丢弃）。故：
///
/// - 控制器只在 `dispose()` 里取消自己的订阅（见 `ChatStreamController.dispose`）；
/// - SseClient 的释放**只由本 provider** 在自身销毁时负责（`ref.onDispose`）。
///
/// 新增任何持有长连接的 provider 时照此约定：**谁创建，谁 dispose**。
final sseClientProvider = Provider<SseClient>((ref) {
  final client = SseClient(
    dio: ref.watch(dioProvider),
    baseUrl: SpbEndpoints.current.apiBaseUrl,
  );
  // 端点降级/升级时换 host 重连（issue #50）。
  //
  // ## 为什么是「换 host」而不是「重建 SseClient」
  //
  // SseClient 的身份被 `ChatStreamController` 持有，而页面里的帧订阅是
  // `_itemsSub ??=` 形式（只绑一次）。重建实例会让旧订阅挂在已 dispose 的
  // 控制器上——表现为**时间线静默冻结**（比不降级更难排查）。
  // `switchBaseUrl` 保持实例身份，只换连接。
  //
  // ## 为什么 switchBaseUrl 会清游标
  //
  // 源站与 CDN 可能是不同后端实例，旧 host 的 eventId 不能用于新 host 回放
  // （见 `SseClient.switchBaseUrl` 的说明）。清游标后服务端会当作全新订阅，
  // 由控制器按需整段回填。
  final sub = SpbEndpoints.changes.listen((next) {
    unawaited(client.switchBaseUrl(next.apiBaseUrl));
  });
  ref.onDispose(() {
    unawaited(sub.cancel());
    client.dispose();
  });
  return client;
});

/// UFS 专用 Dio。
///
/// ## 为什么不能复用 [dioProvider]
///
/// 两者的 `baseUrl` 不同（`/pba` vs `/ufs`），而 Dio 的 baseUrl 是构造期固定的。
/// 复用同一个实例会让 UFS 请求打到 `/pba/api/files`——404，且错误信息完全
/// 指不到根因。用独立实例更直白（代价是两条连接池，可接受）。
///
/// 认证拦截器**共享同一个** [SessionManager]：token 是同一份，刷新去重也必须
/// 是同一处（否则两个 Dio 会并发刷新，IdP 侧可能作废先到的那个 refresh_token）。
final ufsDioProvider = Provider<Dio>((ref) {
  final tokenProvider = ref.watch(sessionTokenProvider);
  final override = ref.watch(devUserHeaderOverrideProvider);
  final manager = ref.watch(sessionManagerProvider);

  final auth = AuthInterceptor(
    tokenProvider: tokenProvider,
    userHeaderOverride: override,
    // 与 [dioProvider] 同一取向：三态结论，暂时性失败不登出。
    onUnauthorizedOutcome: manager.refreshWithOutcome,
    // UFS 请求也会 401（同一个网关会话）。必须与 [dioProvider] 接到**同一个**
    // 状态推进点，否则「文件预览失败」不会把人带回登录页。
    onSessionExpired: _sessionExpiredHandler(ref),
  );

  final dio = createDio(
    baseUrl: SpbEndpoints.current.ufsBaseUrl,
    interceptors: [auth, _endpointRewrite(ufs: true)],
  );
  auth.replayDio = dio;
  return dio;
});
