import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Riverpod 3 把 `Override` 移出了主 barrel（flutter_riverpod.dart），只从
// misc.dart 导出——而 override 清单需要它作返回类型。
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

import 'auth_loopback.dart';
import 'local_capability_runtime.dart';

/// 桌面能力 Provider。
///
/// 在 `main.dart` 的 `ProviderScope` 里被 override 为真实实现；
/// 默认值是空实现，使测试无需注入即可运行。
///
/// WHY 定义在独立文件：`main.dart` 会 import `app.dart`，
/// 而 `app.dart` 需要读本 Provider——放一起会形成 import 环。
final desktopCapabilitiesProvider = Provider<DesktopCapabilities>((ref) {
  return const NoopDesktopCapabilities();
});

final localCapabilityPromptBridgeProvider =
    Provider<LocalCapabilityPromptBridge>(
      (ref) => LocalCapabilityPromptBridge(),
    );

final localCapabilityRuntimeManagerProvider =
    Provider<LocalCapabilityRuntimeManager>((ref) {
      ProviderSubscription<ChatStreamController>? streamSubscription;
      String? streamUserId;
      ref.onDispose(() => streamSubscription?.close());
      final manager = LocalCapabilityRuntimeManager(
        api: LocalCapabilityApi(ref.watch(dioProvider)),
        identities: LocalCapabilityDeviceStore(),
        ledger: LocalCapabilityLedgerStore(ref.watch(appDatabaseProvider)),
        preferences: ref.watch(preferencesStoreProvider),
        bridge: ref.watch(localCapabilityPromptBridgeProvider),
        sse: ref.watch(sseClientProvider),
        setSseActive: (userId, active) async {
          if (!active) {
            if (streamUserId == userId) {
              streamSubscription?.close();
              streamSubscription = null;
              streamUserId = null;
            }
            return;
          }
          if (streamUserId != userId) {
            streamSubscription?.close();
            streamSubscription = ref.listen(
              chatStreamControllerProvider(userId),
              (_, _) {},
            );
            streamUserId = userId;
          }
          await ref
              .read(chatStreamControllerProvider(userId))
              .ensureConnected();
        },
        openUrl: const SystemUrlOpener().call,
      );
      ref.onDispose(() => unawaited(manager.dispose()));
      return manager;
    });

/// 桌面生成填入任务随登录身份重建，不能把旧账号的回复交给新账号的输入框。
final quickCaptureFillProvider = Provider<QuickCaptureFillController?>((ref) {
  final caps = ref.watch(desktopCapabilitiesProvider);
  final userId = ref.watch(currentUserIdProvider).value;
  if (caps is! ExternalTextInputHost || userId == null || userId.isEmpty) {
    return null;
  }
  final host = caps as ExternalTextInputHost;
  final stream = ref.watch(chatStreamControllerProvider(userId));
  final task = QuickCaptureReplyTask(
    api: ref.watch(chatApiProvider),
    userId: userId,
    frames: ref.watch(sseClientProvider).frames,
    ensureConnected: stream.ensureConnected,
  );
  final controller = QuickCaptureFillController(
    task: task,
    input: host.externalTextInput,
    target: () => host.quickCaptureTarget,
    hideOverlay: host.hideForTextInsertion,
    restoreOverlay: host.restoreAfterTextInsertionFailure,
  );
  ref.onDispose(controller.dispose);
  return controller;
});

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
/// `true` 时应用根节点把 `MediaQuery.disableAnimations` 强制置位
/// （见 `app.dart` 的 `MaterialApp.builder`），于是**会读这个开关的**动画
/// （spinner、流式光标、刻度条过渡…）全部停在稳态：WARP 软件光栅下每帧
/// 都要 CPU 填像素 + 跨设备回读，常驻动画就是「一直有帧要传」。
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

final noticeUnreadProvider = StreamProvider.autoDispose<int>((ref) async* {
  final center = ref.watch(noticeCenterProvider);
  if (center == null) {
    yield 0;
    return;
  }
  yield center.snapshot.unread;
  yield* center.changes.map((snapshot) => snapshot.unread);
});

/// 生产装配的 Provider override 清单——**唯一**来源。
///
/// `main.dart` 只负责把它挂到 `ProviderScope(overrides: ...)` 上，不再自己列条目。
///
/// ## 为什么抽成函数
///
/// 「override 漏挂」是**编译器不管、页面测试也测不到**的静默失效：provider 有
/// 一个合理的默认值（Noop），漏挂后功能整条不再执行、却零报错。通知 sink 就
/// 这么丢过一次（见 [notificationSinkProvider] 的文档）。抽成函数后，测试能
/// 拿到「生产实际会用的那套 override」并断言里面到底是什么实现。
///
/// ## 为什么 `capabilities` 是参数而不是在这里构造
///
/// 桌面能力依赖平台通道，必须在 `WidgetsFlutterBinding` 就绪之后异步初始化
/// （`bootstrapDesktop`），拿不到就不该被 provider 惰性构造。
List<Override> buildProductionOverrides({
  required DesktopCapabilities capabilities,
}) {
  return [
    desktopCapabilitiesProvider.overrideWithValue(capabilities),
    // 拖拽能力仅在桌面端真实可用：移动端保留 provider 的默认
    // `NoopDragDropCapability`，UI 只需判 supports。
    dragDropCapabilityProvider.overrideWithValue(
      const DesktopDragDropCapability(),
    ),
    // 本地通知（issue #21）。漏了这一行 = 通知功能整条静默失效。
    notificationSinkProvider.overrideWithValue(LocalNotificationSink()),
    pcmAudioSourceProvider.overrideWithValue(RecordPcmAudioSource.new),
    mediaPlaybackFactoryProvider.overrideWith((ref) {
      final coordinator = ref.watch(mediaPlaybackCoordinatorProvider);
      return () => MediaKitPlayback(coordinator);
    }),
    // 免手页会临时保持亮屏；漏挂这一行会静默变成「页面亮屏但不阻止系统熄屏」。
    screenAwakeProvider.overrideWithValue(const WakelockScreenAwake()),
    voiceRecorderProvider.overrideWith((ref) {
      final recorder = PlaybackAwareVoiceRecorder(
        WakeAwareVoiceRecorder(
          RecordVoiceRecorder(),
          () => ref.read(voiceActivationProvider),
        ),
        ref.watch(mediaPlaybackCoordinatorProvider),
      );
      ref.onDispose(() => unawaited(recorder.dispose()));
      return recorder;
    }),
  ];
}

// ==================== 传输层 ====================

/// 开发态手工指定的 `X-User-ID`。
///
/// ## 为什么默认是 null，且 release 下强制 null
///
/// 这个头**就是身份本身**：网关模式下由 api-gateway 在 OIDC 认证后注入并覆盖
/// 客户端传的值。若客户端自己设了它，等于**允许客户端自选身份**——任何拿到
/// 打包产物的人都能把 `X-User-ID` 改成别人的 id，从而读写他人的对话。
///
/// 故它只在本地开发（直连 Go API、绕过网关、`AUTH_MODE=header`）时有用：
///
/// ```bash
/// flutter run --dart-define=SPB_DEV_USER_ID=usr_xxx
/// ```
///
/// [SpbEnv.isRelease] 时**无条件忽略**该值（即便构建时传了 define），
/// 用「双保险」而非只靠「发布脚本记得别传」——后者是流程约定，会被遗忘。
final devUserHeaderOverrideProvider = Provider<String?>((ref) {
  if (SpbEnv.isRelease) return null;
  const v = String.fromEnvironment('SPB_DEV_USER_ID');
  return v.isEmpty ? null : v;
});

/// 会话凭证提供者（OIDC access token）。
///
/// ## 认证形态（实测依据：`docs/oidc-verification.md`）
///
/// 生产链路由 **api-gateway 托管 OIDC**：会话是网关下发的 HttpOnly Cookie，
/// 客户端不解析 JWT、不申请 API Key。本 Provider 提供的 Bearer token 用于
/// **直连 IdP 换到的 token**（以及本地开发）。两者不冲突：网关同时接受
/// `Authorization: Bearer` 与 Cookie。
///
/// 用回调而非直接返回字符串：[AuthInterceptor] 每次请求都会调用它，
/// 持有快照会用到陈旧 token。
final sessionTokenProvider = Provider<Future<String?> Function()>((ref) {
  final manager = ref.watch(sessionManagerProvider);
  return manager.currentAccessToken;
});

/// 凭证切换与通知 receipts 共用事务，旧账号的在途通知不能落到新会话。
/// Android 的后台 engine 会刷新凭证，必须绕过内存缓存；其他平台保留单实例缓存。
final tokenStoreProvider = Provider<TokenStore>((ref) {
  return CoordinatedTokenStore(
    tokens: SecureTokenStore(cacheEnabled: !supportsBackgroundNotifications),
    state: ref.watch(notificationStateStoreProvider),
    cancelNotification: ref.watch(notificationSinkProvider).cancel,
  );
});

/// OIDC 配置（编译期注入，见 `SpbEnv.oidcIssuer` 等）。
///
/// `clientSecret` 传 null：生产不在客户端内嵌密钥（IdP 的 token 端点要求
/// `client_secret_basic`/`post`，而客户端无法安全保存）——生产走网关托管流程。
final oidcConfigProvider = Provider<OidcConfig>((ref) {
  return OidcConfig.fromEnv();
});

/// OIDC 客户端（刷新凭证用）。
final oidcClientProvider = Provider<OidcClient>((ref) {
  return OidcClient(config: ref.watch(oidcConfigProvider));
});

/// 会话管理器：负责「拿到可用 token」与「过期前刷新（并发去重）」。
///
/// 刷新实现把 [OidcTokens] 适配成 [StoredTokens]。
final sessionManagerProvider = Provider<SessionManager>((ref) {
  final store = ref.watch(tokenStoreProvider);
  final oidc = ref.watch(oidcClientProvider);

  return SessionManager(
    store: store,
    refresher: (current) async {
      final refreshToken = current.refreshToken;
      if (refreshToken == null || refreshToken.isEmpty) return null;

      final tokens = await oidc.refresh(refreshToken: refreshToken);
      final expiresIn = tokens.expiresIn;
      return StoredTokens(
        // 必须用 `bearerToken`（有 id_token 时就是它），不能写
        // `tokens.accessToken`——那是 fosite 不透明串，网关验不了。
        // 刷新路径尤其容易漏：fosite 的 OpenIDConnectRefreshHandler 在 scope
        // 含 openid 时会**一并重发新的 id_token**，所以这里同样有值可用。
        accessToken: tokens.bearerToken,
        // 保留旧 refresh_token 由 SessionManager 负责（新响应常不下发）。
        refreshToken: tokens.refreshToken ?? refreshToken,
        expiresAt: expiresIn == null
            ? null
            : DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
        tokenType: tokens.tokenType,
        scope: tokens.scope,
      );
    },
  );
});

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

/// Chat API 客户端。
final chatApiProvider = Provider<ChatApi>((ref) {
  return ChatApi(ref.watch(dioProvider));
});

/// 语音转写 API 与普通业务请求共用登录态与 endpoint 健康检查。
final speechApiProvider = Provider<SpeechApi>((ref) {
  return SpeechApi(ref.watch(dioProvider));
});

/// 连续语音决策（Jev）客户端：与转写共用登录态 Dio 与 endpoint 健康检查，
/// 不另建连接池（否则换网/切账号时两条链路会各自漂移）。
final voiceDecisionApiProvider = Provider<VoiceDecisionApi>((ref) {
  return VoiceDecisionApi(ref.watch(dioProvider));
});

/// 草稿改写客户端：与决策/转写共用同一登录态 Dio。
final voiceDraftEditApiProvider = Provider<VoiceDraftEditApi>((ref) {
  return VoiceDraftEditApi(ref.watch(dioProvider));
});

/// 转写注入（可取消）：把平台的取消信号桥到真实 HTTP 取消令牌，并显式给出
/// 整次预算（[SpeechApi.transcriptionBudget]，是上限而非延迟承诺）。
///
/// 停止/切后台/设备抢占/离账号时控制器取消信号，请求随之中止；迟到的结果
/// 仍由控制器的 epoch 校验拦截。
VoiceTranscribeCancellable cancellableVoiceTranscribe(SpeechApi api) =>
    (recording, signal) async => (await api.transcribe(
      audio: recording.bytes,
      filename: recording.filename,
      contentType: recording.contentType,
      cancelToken: cancelTokenFor(signal),
      totalBudget: SpeechApi.transcriptionBudget,
    )).text;

/// 决策注入（可取消）：离页/停止连续听写/切账号时真正中止在途请求。
VoiceDecideCancellable cancellableVoiceDecide(VoiceDecisionApi api) =>
    (request, signal) => api.decide(
      request,
      cancelToken: cancelTokenFor(signal),
      totalBudget: request.resolveAction
          ? VoiceDecisionApi.actionBudget
          : VoiceDecisionApi.defaultBudget,
    );

/// 改写注入（可取消）：与决策同样的取消/预算语义。
VoiceDraftEditCancellable cancellableVoiceDraftEdit(VoiceDraftEditApi api) =>
    (request, signal) => api.edit(
      request,
      cancelToken: cancelTokenFor(signal),
      totalBudget: VoiceDraftEditApi.defaultBudget,
    );

/// 录音器只在 app 装配层创建；录音插件实例由 `spb_platform` 封装。
///
/// 默认不创建插件实例：Flutter widget test 没有原生录音 channel，惰性创建
/// 也会在页面装配阶段触发 `MissingPluginException`。生产由
/// [buildProductionOverrides] 注入真实录音器。
/// 测试默认不加载原生媒体库，生产注入真正的音视频播放器。
final mediaPlaybackFactoryProvider = Provider<MediaPlaybackFactory?>(
  (ref) => null,
);

/// 与语音控制器无关的真实前台状态，提交与播放资格共用。
final appForegroundProvider = Provider<AppForegroundState>((ref) {
  final state = AppForegroundState();
  ref.onDispose(state.dispose);
  return state;
});

/// 免手页活跃期间的屏幕常亮。
///
/// 默认 [NoopScreenAwake]：widget test 没有任何原生通道，真实实现会留下
/// `MissingPluginException`；生产由 [buildProductionOverrides] 注入
/// [WakelockScreenAwake]。默认空实现也保证测试不会真的尝试点亮屏幕。
final screenAwakeProvider = Provider<ScreenAwake>(
  (ref) => const NoopScreenAwake(),
);

/// 登录态变化释放旧播放租约，防止退出后继续出声或使用旧账号资源。
final mediaPlaybackCoordinatorProvider = Provider<MediaPlaybackCoordinator>((
  ref,
) {
  final auth = ref.watch(authStateProvider);
  if (auth.isAuthenticated) {
    ref.watch(currentUserIdProvider.select((user) => user.value));
  }
  VoiceActivationController? wake;
  final coordinator = MediaPlaybackCoordinator(
    suspendWake: () async {
      wake = ref.read(voiceActivationProvider);
      await wake?.pauseForManualRecording();
    },
    suspendWakeForPlayback: (handsFreeReply) async {
      wake = ref.read(voiceActivationProvider);
      await wake?.pauseForManualRecording(forHandsFreeReply: handsFreeReply);
    },
    resumeWake: () async {
      final paused = wake;
      wake = null;
      await paused?.resumeAfterManualRecording();
    },
  );
  ref.onDispose(() => unawaited(coordinator.close()));
  return coordinator;
});

final voiceRecorderProvider = Provider<VoiceRecorder?>((ref) => null);

/// 默认无设备，测试与未装配的宿主不会创建原生录音 channel。
final pcmAudioSourceProvider = Provider<PcmAudioSource Function()?>(
  (ref) => null,
);

/// 免手页的可消费唤醒接管请求，独立于一次性命令入口。
final handsFreeWakeIntentProvider = Provider<HandsFreeWakeIntent>((ref) {
  final intent = HandsFreeWakeIntent();
  ref.onDispose(intent.dispose);
  return intent;
});

/// 每个登录账号一份模板；监听开关不持久化，登出立即释放音频并丢弃迟到的 ASR。
final voiceActivationProvider = Provider<VoiceActivationController?>((ref) {
  final sourceFactory = ref.watch(pcmAudioSourceProvider);
  if (sourceFactory == null ||
      !ref.watch(authStateProvider.select((auth) => auth.isAuthenticated))) {
    return null;
  }
  // 同账号的 loading/data 切换不能销毁正在监听的控制器。
  final userId = ref.watch(currentUserIdProvider.select((user) => user.value));
  if (userId == null || userId.isEmpty) return null;
  final preferences = ref.watch(preferencesStoreProvider);
  final api = ref.watch(speechApiProvider);
  final caps = ref.watch(desktopCapabilitiesProvider);
  final key = 'voice.wake_templates.v1.$userId';
  final muteKey = 'voice.mute_during_playback.v1.$userId';
  final fixedKey = 'voice.prefer_fixed_wake.v1.$userId';
  final controller = VoiceActivationController(
    source: sourceFactory(),
    speakerExtractor: LocalSpeakerExtractor.extract,
    openFixedWakeDetector: LocalWakeWordDetector.open,
    loadFixedWakePreference: () =>
        preferences.getBool(fixedKey, defaultValue: false),
    saveFixedWakePreference: (value) =>
        preferences.setBool(fixedKey, value: value),
    loadMuteDuringPlayback: () =>
        preferences.getBool(muteKey, defaultValue: false),
    saveMuteDuringPlayback: (value) =>
        preferences.setBool(muteKey, value: value),
    recognizeLocalCommand: LocalVoiceCommandRecognizer.recognize,
    loadTemplates: () => preferences.getString(key),
    saveTemplates: (value) => preferences.setString(key, value),
    transcribe: (recording) async => (await api.transcribe(
      audio: recording.bytes,
      filename: recording.filename,
      contentType: recording.contentType,
    )).text,
    // 生产装配优先走可取消注入：停止/切后台/设备抢占能立刻中止在途请求。
    transcribeCancellable: cancellableVoiceTranscribe(api),
    onWake: () => caps.showWindow(WindowRole.quickCapture),
  );
  ref.onDispose(controller.dispose);
  unawaited(controller.initialize());
  return controller;
});

/// 目标 / 任务 API 客户端（与 [chatApiProvider] 共用同一个 [dioProvider]）。
///
/// 单独一个 provider 而不是塞进 [chatApiProvider]：`GoalApi` 的 12 个端点
/// 属于「目标管理」这个可独立关闭的子系统（与 `HabitApi` 同一取舍）。
final goalApiProvider = Provider<GoalApi>((ref) {
  return GoalApi(ref.watch(dioProvider));
});

/// 轮次详情加载用例（issue #19）。
///
/// ## 为什么是「用例」provider 而不是在页面里直接拼两次请求
///
/// 上游 `GET /chat/turns/:id` 不返回 events（`super_partyb#56`），故要
/// `getTurn` + `groupTimeline` 过滤两趟——这个组合是**领域规则**（含分页停止
/// 条件与排序），不是渲染细节。放在 `spb_domain` 的 `LoadTurnDetailUseCase`
/// 里可脱离 Flutter 单测；两端只负责把它接到 provider 上。
///
/// ## 为什么不用 `Provider.family`
///
/// 它无参（groupId / turnId 由调用处传入），family 的键会无谓地把用例按
/// group 复制多份——而用例本身无可变状态（`ChatApi` 已由 [dioProvider] 共享）。
final loadTurnDetailProvider = Provider<LoadTurnDetailUseCase>((ref) {
  return LoadTurnDetailUseCase(ref.watch(chatApiProvider));
});

// ==================== 对话管理（改名 / 归档 / 删除）====================

/// 对话管理用例。
final groupManagementUseCaseProvider = Provider<GroupManagementUseCase>((ref) {
  return GroupManagementUseCase(ref.watch(chatApiProvider));
});

/// 群设置（目标 + 三个 CAS 开关）的写用例。
///
/// 每个写操作都是「调专用 PUT 端点 → 回读 group」两步，两个 app 共用本 provider
/// 保证语义一致（详见 `GroupSettingsUseCase` 类文档）。
final groupSettingsUseCaseProvider = Provider<GroupSettingsUseCase>((ref) {
  return GroupSettingsUseCase(ref.watch(chatApiProvider));
});

/// 自动续跑排程（auto-schedules）的读用例。
///
/// 两个 app 共用本 provider 保证语义一致：先取 `activeSession.agentId` 再列出，
/// 并**本地按 group 过滤**（服务端 handler 忽略 `:group_id`，只按 agent 查），
/// 停用后**回读列表**。详见 `AutoSchedulesUseCase` 类文档。
final autoSchedulesUseCaseProvider = Provider<AutoSchedulesUseCase>((ref) {
  return AutoSchedulesUseCase(ref.watch(chatApiProvider));
});

/// 对话管理动作的执行入口（供 `GroupListPage.onGroupAction` 注入）。
///
/// ## 为什么在这里把异常翻译成 [GroupActionRejected]
///
/// `SpbError.message` 是**给开发者看的**（`HttpError` 的消息就是 `"HTTP 403"`），
/// 直接显示给用户等于没说。翻译需要判断错误类型并给出可操作的提示——这属于
/// 「本端如何呈现」的决策，放在 app 装配层，而不是 domain（domain 只负责
/// 「哪个错误算业务拒绝」）。
///
/// 页面仍会接住漏网的 `SpbError`（如翻译函数自己出问题），故这是纵深防御而非
/// 唯一防线。
final groupActionProvider = Provider<GroupActionHandler>((ref) {
  final useCase = ref.watch(groupManagementUseCaseProvider);
  return (group, action) async {
    try {
      return await useCase.execute(group, action);
    } on SpbError catch (e) {
      SpbLog.warn('对话管理动作失败', {
        'groupId': group.id,
        'action': action.runtimeType.toString(),
        'error': e.toString(),
      });
      return GroupActionRejected(_describeGroupActionError(e));
    }
  };
});

/// 把 [SpbError] 翻译成用户能看懂的一句话。
String _describeGroupActionError(SpbError error) {
  // 401 由 AuthInterceptor 归一化成 AuthError（见 spb_api）。
  if (error is AuthError && error.isUnauthorized) {
    return '登录已过期，请重新登录';
  }
  if (error is AuthError && error.isForbidden) {
    return '没有权限修改这个对话';
  }
  if (error is HttpError) {
    if (error.isForbidden) return '没有权限修改这个对话';
    if (error.isRateLimited) return '操作太频繁，请稍后再试';
    if (error.isServerError) return '服务端暂时不可用，请稍后重试';
    if (error.isConflict) return '该对话正在被修改，请刷新后重试';
  }
  if (error is NetworkError) return '网络连接失败，请检查网络后重试';
  if (error is ParseError) return '服务端返回了无法识别的数据';
  return error.message;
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

// ==================== 认证 ====================

/// 发起登录的动作（桌面端：RFC 8252 §7.3 loopback 授权码流程）。
///
/// ## 流程与返回值语义（与旧的「网关托管 + 粘贴导入」的区别）
///
/// `loopbackSignIn` 会**同步等到 token**：起本地监听 → 开系统浏览器 → 收回调
/// → 换 token。所以这里的动作不只是「发起」，还要把 token 落盘并把状态推进到
/// 已登录——这与移动端深链接收器的职责相同（见移动端 `onCode` 回调）。
///
/// 返回 null 表示登录完成；字符串是用户可见的失败原因。
/// 抽成 Provider 而非直接调用，使测试能注入假实现。
///
/// ## 为什么直连 IdP 而不是网关
///
/// 网关把 redirect_uri 硬编码为自己的回调，客户端拿不到 code（见
/// `auth_loopback.dart` 的说明）。要求 IdP 存在 public client
/// （`token_endpoint_auth_method=none` + `http://127.0.0.1/callback` 注册），
/// 见 `docs/rfc8252-loopback-signin.md`。未配置时登录页会显示导入会话入口，
/// 粘贴导入仍是可用的降级路径。
/// loopback 登录的实现（可注入，供测试替换真实的网络/浏览器流程）。
///
/// ## 为什么抽成 provider
///
/// `signInActionProvider` 里除了「跑流程」还有一步**落盘**（把 [OidcTokens]
/// 转成 [StoredTokens] 写入安全存储）。那一步正是「登录成功后立刻 401」的
/// 缺陷所在（曾写 `accessToken: tokens.accessToken`，而网关只验 RS256 JWT）。
/// 真实 `loopbackSignIn` 要开浏览器 + 监听本地端口，测试里不可能跑，于是
/// 那段代码只能靠 `StoredTokens.fromOidcTokens` 的单测间接覆盖——
/// **接线本身**没人钉住。注入后可以喂一份「真实形态」的 token 响应，
/// 断言落盘的是 `id_token`（见 `test/router_chat_test.dart`）。
typedef LoopbackSignIn = Future<LoopbackSignInResult> Function({
  required OidcConfig config,
});

final loopbackSignInProvider = Provider<LoopbackSignIn>((ref) {
  return ({required OidcConfig config}) => loopbackSignIn(config: config);
});

/// 待验证登录请求（`state` + PKCE verifier）的存放处。
///
/// 桌面端的 loopback 流程自己管 state（监听在本进程内），用不到它；但邮箱
/// magic link 的编排（`magicLinkSignIn`）与移动端共用同一份落盘语义，故这里
/// 仍提供一个安全存储实现。
final pendingAuthStoreProvider = Provider<PendingAuthRequestStore>((ref) {
  return SecurePendingAuthStore();
});

/// 把授权码换成会话的处理函数（邮箱 magic link 的落盘点）。
///
/// 与移动端 `oidcCallbackHandlerProvider` 同构、同语义：换 token → 写安全
/// 存储 → 推进认证状态。桌面端此前没有这个函数，因为 loopback 流程在
/// `signInActionProvider` 内部就把 token 换掉了；magic link 拿到的是**授权码**
/// 而非 token，需要一个独立的兑换点。
///
/// ⚠️ 落盘必须用 `StoredTokens.fromOidcTokens`（落 `id_token`），理由见
/// [signInActionProvider] 的说明。
final oidcCallbackHandlerProvider = Provider<OidcCallbackHandler>((ref) {
  return (code, pkce) async {
    try {
      final tokens = await ref
          .read(oidcClientProvider)
          .exchangeCode(code: code, pkce: pkce);
      await ref.read(sessionIdentityCacheProvider).clear();
      await ref
          .read(tokenStoreProvider)
          .write(StoredTokens.fromOidcTokens(tokens));
      ref.read(authStateProvider.notifier).signedIn();
      return null;
    } on SpbError catch (e) {
      return e.message;
    } catch (e) {
      return '登录失败：$e';
    }
  };
});

/// 把授权码换成会话的处理函数（签名与移动端一致）。
typedef OidcCallbackHandler = Future<String?> Function(
  String code,
  PkcePair pkce,
);

/// 邮箱 magic link 客户端。
final magicLinkClientProvider = Provider<MagicLinkClient>((ref) {
  final config = ref.watch(oidcConfigProvider);
  return MagicLinkClient(
    issuer: Uri.parse(config.issuer),
    clientId: config.clientId,
    redirectUri: config.redirectUri,
  );
});

/// 「用邮件登录」动作（发信 → 等确认 → 兑换授权码 → 落盘）。
///
/// 桌面端的 redirect_uri 是 loopback（`http://127.0.0.1/callback`），但本流程
/// **不会**真的打开那个端口：确认发生在浏览器里的 IdP 落地页，客户端只轮询
/// 结果，因此不需要监听。兑换时声明的 redirect_uri 必须与 client 注册值一致，
/// 否则 IdP 会以 `invalid_request` 拒绝。
final emailSignInActionProvider =
    Provider<Future<String?> Function(String email, void Function() onSent)>((
      ref,
    ) {
      return (email, onSent) => magicLinkSignIn(
        client: ref.read(magicLinkClientProvider),
        store: ref.read(pendingAuthStoreProvider),
        email: email,
        onCode: ref.read(oidcCallbackHandlerProvider),
        onSent: () async => onSent(),
      );
    });

/// 微信小程序登录客户端（桌面端只用它的短码通道）。
///
/// 端点由 issuer 推导（`{issuer}/api/v1/bindings/mini-program`），不硬编码域名。
/// `redirect_uri` 与 SSO/magic link 共用同一个配置值——兑换出的授权码绑定的
/// 就是它，不一致会被 fosite 以 `invalid_request` 拒绝。
final miniProgramLoginClientProvider = Provider<MiniProgramLoginClient>((ref) {
  final config = ref.watch(oidcConfigProvider);
  return MiniProgramLoginClient(
    issuer: Uri.parse(config.issuer),
    clientId: config.clientId,
    redirectUri: config.redirectUri,
  );
});

/// 「微信登录码」动作：桌面端只走短码（不传 launch / launchViaSdk）。
final wechatSignInActionProvider =
    Provider<
      Future<String?> Function([
        void Function(MiniProgramShortCode code)? onShortCode,
      ])
    >((ref) {
      return ([onShortCode]) => miniProgramSignIn(
        client: ref.read(miniProgramLoginClientProvider),
        store: ref.read(pendingAuthStoreProvider),
        // 桌面没有可唤起的微信：两个唤起参数都留空，编排层会直接发短码。
        onShortCode: onShortCode,
        onCode: ref.read(oidcCallbackHandlerProvider),
      );
    });

/// 「用登录码登录」动作：**手机小程序出码 → 本设备输码**（id-provider#21）。
///
/// 与 [wechatSignInActionProvider] 方向相反：那条是「本设备出码、小程序确认」，
/// 这条是「小程序出码、本设备兑换」。桌面端尤其重要——它不依赖 public client
/// 注册（loopback 走不通时）也不依赖邮件通道，是唯一纯客户端的无摩擦路径。
final handoffSignInActionProvider =
    Provider<Future<String?> Function(String code)>((ref) {
      return (code) => miniProgramHandoffSignIn(
        client: ref.read(miniProgramLoginClientProvider),
        store: ref.read(pendingAuthStoreProvider),
        code: code,
        onCode: ref.read(oidcCallbackHandlerProvider),
      );
    });

/// 反向登录码的**兑换前预览**：这个码属于哪个账号（不消费码）。
///
/// 兑换不可逆（码单次消费），而这条路径能被社工利用（码=凭据），所以登录页
/// 必须先拿到账号名弹「将登录为 …」。弹框本身由页面负责（需要 BuildContext），
/// 见 `LoginPage.onHandoffPreview`。
final handoffPreviewProvider =
    Provider<
      Future<({String? accountName, String? error})> Function(String code)
    >((ref) {
      final client = ref.read(miniProgramLoginClientProvider);
      return (code) async {
        try {
          final preview = await client.previewHandoffCode(code: code);
          // null = 服务端还没这个端点（旧 IdP）：返回「无预览」，让登录页跳过
          // 确认框继续兑换，而不是把用户挡在门外。
          if (preview == null) return (accountName: null, error: null);
          return (accountName: preview.accountName, error: null);
        } on AuthError catch (e) {
          return (accountName: null, error: e.message);
        } catch (e) {
          SpbLog.warn('反向登录码预览失败', {'error': e.toString()});
          return (accountName: null, error: '登录码预览失败，请重试');
        }
      };
    });

final signInActionProvider = Provider<Future<String?> Function()>((ref) {
  return () async {
    final result = await ref.read(loopbackSignInProvider)(
      config: ref.read(oidcConfigProvider),
    );
    final err = result.error;
    if (err != null) return err;

    // 落盘并推进状态（与移动端 onCode 相同的三步）。
    //
    // ⚠️ 用 `fromOidcTokens`，**不要**手写映射：这里曾写成
    // `accessToken: tokens.accessToken`，把 fosite 的不透明 `ory_at_…` 当
    // Bearer 发给网关，导致「登录刚成功就提示会话已失效」（网关只验 RS256
    // JWT，见 `OidcTokens.bearerToken` 的说明）。
    final tokens = result.tokens!;
    try {
      await ref.read(sessionIdentityCacheProvider).clear();
      await ref
          .read(tokenStoreProvider)
          .write(StoredTokens.fromOidcTokens(tokens));
    } on SpbError catch (e) {
      SpbLog.warn('loopback 登录后写入安全存储失败', {'error': e.toString()});
      return e.message;
    }
    ref.read(authStateProvider.notifier).signedIn();
    return null;
  };
});

/// 认证状态（登录页与路由守卫共享）。
///
/// ## 为什么是 `NotifierProvider` 而不是 `StateProvider`
///
/// Riverpod 3 已把 `StateProvider` 移入 `legacy.dart`（不鼓励新代码使用），
/// 且它无法表达「带方法的控制器」。用 `Notifier` 让状态变更集中在一个类里
/// （`restore` / `signIn` / `signedIn` / `signOut`），避免散落的
/// `ref.read(...notifier).state = ...`。
final authStateProvider = NotifierProvider<AuthStateNotifier, AuthState>(
  AuthStateNotifier.new,
);

/// 认证状态控制器。
///
/// ## 职责边界
///
/// - **负责**：把「有无可用凭证」翻译成 [AuthState]，并在启动时恢复；
/// - **不负责**：凭证的读写与刷新（那是 `SessionManager` / `TokenStore`），
///   也不负责打开浏览器（那是 [signInActionProvider]）。
class AuthStateNotifier extends Notifier<AuthState> {
  @override
  AuthState build() {
    // build 必须同步返回。启动恢复是异步的，故先给 unknown，
    // 由 [restore] 在首帧后推进——路由守卫在 unknown 时不重定向。
    unawaited(restore());
    return AuthState.unknown;
  }

  /// 从安全存储恢复登录态。
  ///
  /// 启动时调用一次。凭证已过期且无法刷新时（`currentAccessToken` 返回 null）
  /// 判定为未登录，并**清除**残留凭证，避免下次启动又白跑一次刷新。
  Future<void> restore() async {
    final manager = ref.read(sessionManagerProvider);
    try {
      final token = await manager.currentAccessToken();
      if (token == null) {
        // 有残留但不可用 → 清掉（可能是 refresh_token 已被 IdP 作废）。
        final leftover = await ref.read(tokenStoreProvider).read();
        if (leftover != null) await manager.logout();
        state = AuthState.unauthenticated;
        return;
      }
      signedIn();
    } on SpbError catch (e) {
      SpbLog.warn('恢复登录态失败', {'error': e.toString()});
      state = AuthState.failed(e.message);
    }
  }

  /// 发起登录（用户点「使用 SSO 登录」）。
  ///
  /// 返回失败原因（null 表示已成功发起）。**不在此处把状态改成已登录**：
  /// 授权在浏览器里完成，本进程此刻还不知道结果。真正的状态变更发生在
  /// 凭证落盘之后（由 [signedIn] 或下一次 [restore] 触发）。
  Future<String?> signIn() async {
    final signIn = ref.read(signInActionProvider);
    String? error;
    try {
      error = await signIn();
    } on SpbError catch (e) {
      error = e.message;
    } catch (e) {
      error = '无法发起登录：$e';
    }

    if (error != null) {
      state = AuthState.failed(error);
      return error;
    }
    // 已发起：清掉旧的错误提示。
    //
    // ## 为什么**不能**无条件写 `unknown`（曾因此「登录成功却停在登录页」）
    //
    // 桌面端 `signInAction` 是**同步等到 token** 的（loopback 流程）：它在内部
    // 落盘凭证并调 [signedIn]，返回时状态已是 `authenticated`。若无条件写
    // `unknown`，刚拿到的已登录会被盖掉，而守卫在 unknown 时**不重定向**
    // （那是启动期的正常态），于是用户永远停在 `/login`。
    //
    // 移动端的真实流程是「只发起 → 等深链回调」，返回时确实该是 unknown；
    // 但回调可能先于本方法返回（同轮完成），故判据不是「谁先谁后」，而是
    // 「**别把已登录改回未判定**」——`unknown` 的语义是「还不知道」，
    // 已经知道的事不该被它覆盖。
    if (!state.isAuthenticated) {
      state = const AuthState(status: AuthStatus.unknown, message: null);
    } else if (state.message != null) {
      state = state.copyWith(clearMessage: true);
    }
    return null;
  }

  /// 凭证已落盘（回调收到 token 后调用）。
  void signedIn() {
    ref.read(sessionIdentityCacheProvider).beginSession();
    // 新凭证可能对应另一账号，也可能恰好仍是 authenticated，不能只依赖状态变化。
    ref.read(sessionRevisionProvider.notifier).advance();
    state = AuthState.authenticated;
  }

  /// 粘贴导入已有会话（桌面端登录闭环的入口）。
  ///
  /// ## 为什么走「落盘 + restore()」而不是直接 `state = authenticated`
  ///
  /// 状态必须反映**存储里真的有一份可用凭证**，而不是「用户说他粘贴了」。
  /// `restore()` 会调 `SessionManager.currentAccessToken()`，它顺带处理了
  /// 「token 已过期但有 refresh_token」的情形（自动刷新）。
  ///
  /// 直接置位会造出一个**假状态**：界面显示已登录，但每个请求都 401，
  /// 用户完全看不出问题出在哪。复用 restore 还避免了新增状态机分支——
  /// 「凭证可用性」的判定只有一处。
  ///
  /// ## 为什么失败时返回字符串而不是抛异常
  ///
  /// 与 [signIn] 同语义：粘贴错内容是**预期内的用户操作**，不是程序错误。
  /// 返回值直接显示在登录页上。
  Future<String?> importSession(String raw) async {
    final tokens = parseSessionCredential(raw);
    if (tokens == null) {
      const msg = '认不出粘贴的内容，请确认包含 id_token 或 access_token';
      state = AuthState.failed(msg);
      return msg;
    }

    try {
      await ref.read(sessionIdentityCacheProvider).clear();
      await ref.read(tokenStoreProvider).write(tokens);
    } on SpbError catch (e) {
      // 安全存储写失败（如 Linux 上 keyring 不可用）：不能假装成功，
      // 否则状态会变成「已登录」而凭证其实没落盘。
      SpbLog.warn('导入会话时写入安全存储失败', {'error': e.toString()});
      state = AuthState.failed(e.message);
      return e.message;
    }

    await restore();
    // restore 已经把失败写进 state（如写入后仍取不到可用 token）。
    return state.isAuthenticated ? null : (state.message ?? '导入的会话不可用');
  }

  /// 登出：清凭证并切到未登录。
  Future<void> signOut() async {
    try {
      await ref.read(sessionIdentityCacheProvider).clear();
    } on SpbError catch (e) {
      // 内存归属已立即禁用；磁盘故障不能阻止清除登录凭证。
      SpbLog.warn('登出时清除缓存归属失败', {'error': e.toString()});
    }
    await ref.read(sessionManagerProvider).logout();
    // 确认卡判重与权限缓存属「本会话」状态：换用户后清掉（文档注释的
    // 「切用户 / 退出登录时调用」唯一允许时机）。这里 read 而非 watch：
    // 登出是一次性副作用，不需要让本 notifier 随认证状态重建。
    ref.read(confirmationNotifierProvider).reset();
    state = AuthState.unauthenticated;
  }

  /// 微信登录码登录（桌面端**只**走短码通道）。
  ///
  /// 桌面没有「唤起小程序」这回事，所以 `miniProgramSignIn` 会被要求在
  /// `launch`/`launchViaSdk` 都为 null 时直接发短码：用户拿手机打开小程序，
  /// 在「我的 → 输入登录码」里填入本窗口显示的 6 位码。
  ///
  /// 为什么桌面值得专门做一条：PC 上不装微信也能登录，手机不用在两块屏之间
  /// 来回切（扫码在这里反而别扭——手机要对着显示器）。
  Future<String?> wechatSignIn([
    void Function(MiniProgramShortCode code)? onShortCode,
  ]) async {
    final action = ref.read(wechatSignInActionProvider);
    String? error;
    try {
      error = await action(onShortCode);
    } on SpbError catch (e) {
      error = e.message;
    } catch (e) {
      error = '微信登录失败：$e';
    }
    if (error != null) {
      state = AuthState.failed(error);
      return error;
    }
    // 落盘点（oidcCallbackHandlerProvider）内部已调 signedIn()；这里只在
    // 「没被推进」时兜底，避免把已登录覆盖成 unknown。
    if (!state.isAuthenticated) state = AuthState.unauthenticated;
    return null;
  }

  /// 反向登录码登录（手机小程序出码 → 本设备输码）。
  ///
  /// 与 [wechatSignIn] 的差别不只是方向：这条路径**没有等待阶段**，提交即
  /// 出结果（成功直接进应用，失败给可操作文案）。
  Future<String?> handoffSignIn(String code) async {
    final action = ref.read(handoffSignInActionProvider);
    String? error;
    try {
      error = await action(code);
    } on SpbError catch (e) {
      error = e.message;
    } catch (e) {
      error = '登录码登录失败：$e';
    }
    if (error != null) {
      state = AuthState.failed(error);
      return error;
    }
    if (!state.isAuthenticated) state = AuthState.unauthenticated;
    return null;
  }

  /// 邮箱 magic link 登录（与移动端同构，编排在 `magicLinkSignIn`）。
  Future<String?> emailSignIn(String email, void Function() onSent) async {
    final action = ref.read(emailSignInActionProvider);
    String? error;
    try {
      error = await action(email, onSent);
    } on SpbError catch (e) {
      error = e.message;
    } catch (e) {
      error = '邮箱登录失败：$e';
    }
    if (error != null) {
      state = AuthState.failed(error);
      return error;
    }
    if (!state.isAuthenticated) state = AuthState.unauthenticated;
    return null;
  }

  /// 标记会话失效（如收到 [AuthError]）。**不清凭证**：
  /// 401 可能是网关侧临时问题，清掉会让用户丢失 refresh_token。
  void markUnauthenticated(String? message) {
    if (!state.isUnauthenticated) {
      unawaited(
        ref.read(sessionIdentityCacheProvider).clear().catchError((Object e) {
          SpbLog.warn('清除失效会话的缓存归属失败', {'error': e.toString()});
        }),
      );
    }
    state = message == null
        ? AuthState.unauthenticated
        : AuthState.failed(message);
  }
}

/// 认证动作集合（供 UI 调 signIn / signOut，不订阅状态）。
///
/// UI 应 `watch` [authStateProvider] 拿状态，`read` 本 Provider 拿动作——
/// 这样按钮不会因为状态变化而重建。
final authControllerProvider = Provider<AuthActions>((ref) {
  return AuthActions(
    signIn: () => ref.read(authStateProvider.notifier).signIn(),
    signOut: () => ref.read(authStateProvider.notifier).signOut(),
    importSession: (raw) =>
        ref.read(authStateProvider.notifier).importSession(raw),
    wechatSignIn: ([onShortCode]) =>
        ref.read(authStateProvider.notifier).wechatSignIn(onShortCode),
    emailSignIn: (email, onSent) =>
        ref.read(authStateProvider.notifier).emailSignIn(email, onSent),
    handoffSignIn: (code) =>
        ref.read(authStateProvider.notifier).handoffSignIn(code),
  );
});

/// 认证动作集合。
class AuthActions {
  const AuthActions({
    required this.signIn,
    required this.signOut,
    required this.importSession,
    required this.wechatSignIn,
    required this.emailSignIn,
    required this.handoffSignIn,
  });

  final Future<String?> Function() signIn;
  final Future<void> Function() signOut;

  /// 粘贴导入已有会话，见 [AuthStateNotifier.importSession]。
  final Future<String?> Function(String raw) importSession;

  /// 微信登录码登录（桌面展示 6 位码 → 手机小程序里输入），
  /// 见 [AuthStateNotifier.wechatSignIn]。
  final Future<String?> Function([
    void Function(MiniProgramShortCode code)? onShortCode,
  ])
  wechatSignIn;

  /// 邮箱 magic link 登录，见 [AuthStateNotifier.emailSignIn]。
  final Future<String?> Function(String email, void Function() onSent)
  emailSignIn;

  /// 反向登录码登录（手机小程序出码 → 本设备输码），
  /// 见 [AuthStateNotifier.handoffSignIn]。
  final Future<String?> Function(String code) handoffSignIn;
}

/// 把认证状态变化转成 `Listenable`，供 go_router 的 `refreshListenable` 使用。
///
/// ## 为什么需要它
///
/// go_router 只在**导航发生时**执行 `redirect`。启动时状态是
/// [AuthStatus.unknown]（守卫放行），凭证恢复完成变成
/// [AuthStatus.unauthenticated] 后**没有导航**，守卫不会重跑——用户会停在
/// 主界面上，直到他手动点某个链接。`refreshListenable` 就是让 go_router
/// 在状态变化时重新评估当前路由的钩子。
class AuthRefreshNotifier extends ChangeNotifier {
  AuthRefreshNotifier(Ref ref) {
    ref.listen(authStateProvider, (previous, next) {
      // 只在**状态**变化时通知：message 变化（如登录失败文案）不需要重跑守卫。
      if (previous?.status != next.status) notifyListeners();
    });
  }
}

/// [AuthRefreshNotifier] 的 Provider。
///
/// 非 autoDispose：router 在 app 生命周期内一直持有它。
final authRefreshListenableProvider = Provider<Listenable>((ref) {
  return AuthRefreshNotifier(ref);
});

// ==================== 用户身份 ====================

/// 会话代际独立于路由认证状态：同为 authenticated 的新凭证也必须重读身份。
class SessionRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void advance() => state++;
}

final sessionRevisionProvider = NotifierProvider<SessionRevisionNotifier, int>(
  SessionRevisionNotifier.new,
);

/// 持久化归属与会话切换的写入顺序由数据层统一维护（issue #103）。
final sessionIdentityCacheProvider = Provider<SessionIdentityCache>((ref) {
  return SessionIdentityCache(ref.watch(preferencesStoreProvider));
});

/// 当前登录用户（GET /api/auth/me），仅在同一会话内复用。
///
/// 只重建身份数据，不重建 Dio/SSE；新凭证和登出都会令旧 Future 失效。
final currentUserProvider = FutureProvider<CurrentUser>(
  (ref) async {
    ref.watch(sessionRevisionProvider);
    final unauthenticated = ref.watch(
      authStateProvider.select((state) => state.isUnauthenticated),
    );
    if (unauthenticated) throw const AuthError('尚未登录');
    final cache = ref.watch(sessionIdentityCacheProvider);
    final generation = cache.generation;
    final me = await ref.watch(chatApiProvider).me();
    if (ref.mounted) {
      try {
        await cache.save(me.id, generation: generation);
      } on Object catch (e) {
        // 缓存写失败不应把网络已确认的身份变成登录失败。
        SpbLog.warn('持久化用户身份失败', {'error': e.toString()});
      }
    }
    return me;
  },
  // 未登录是状态，不是网络故障；等认证状态变更后自动重算。
  retry: (count, error) =>
      error is AuthError ? null : ProviderContainer.defaultRetry(count, error),
);

/// 便捷读取 userId（依赖 [currentUserProvider]）。
final currentUserIdProvider = FutureProvider<String>(
  (ref) async {
    final me = await ref.watch(currentUserProvider.future);
    return me.id;
  },
  // 身份请求已在上游重试；派生值不能在登出后自行重试 AuthError。
  retry: (_, _) => null,
);

/// userId 的本地持久化副本，供同一会话离线启动时定位缓存。
///
/// 订阅共享的身份请求，但不等待网络：请求在途或离线时先读本地，联网确认后
/// 切到最新身份。新凭证落盘前先清归属，防止另一账号离线时读到旧数据（#103）。
/// 缓存行仍按服务端 userId 隔离，同一用户重新登录可继续使用原有缓存。
final cachedUserIdProvider = FutureProvider<String?>((ref) async {
  if (ref.watch(authStateProvider.select((state) => state.isUnauthenticated))) {
    return null;
  }
  final cache = ref.watch(sessionIdentityCacheProvider);
  final current = ref.watch(currentUserProvider);
  // 刷新中的 AsyncValue 会保留旧 data，不能把它当作新会话已经确认的身份。
  if (!current.isLoading && !current.hasError && current.hasValue) {
    return current.requireValue.id;
  }
  try {
    return await cache.read();
  } on Object catch (e) {
    SpbLog.debug('取不到用户缓存归属，本次不启用离线缓存', {'error': e.toString()});
    return null;
  }
});

/// 缓存 userId 的偏好键（兼容既有离线数据）。
const String cachedUserIdPrefKey = SessionIdentityCache.preferenceKey;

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

/// 离线写队列（issue #30）。
///
/// ## ⚠️ 不能是 autoDispose
///
/// 队列持有重试计时器，而 `chatStreamControllerProvider` 是
/// `autoDispose.family`（离开对话页即释放）。若队列随页面一起释放，用户
/// 「断网发一条 → 退出对话 → 网络恢复」后消息永远不会被重试。
///
/// ## 加载时机
///
/// 首次读取时 `load` 一次（从库里恢复上次会话未发完的条目）。若用户切换账号，
/// [OutboxQueue.userId] 与当前 userId 不一致，会重新 load 并丢弃旧队列的内存
/// 视图（存储层按 userId 过滤，互不干扰）。
final outboxQueueProvider = Provider<OutboxQueue>((ref) {
  final queue = OutboxQueue(
    store: ref.watch(outboxStoreProvider),
    // 投递实现：`request_id` = `entry.id`，故重试天然幂等（服务端按
    // `(user_id, request_id)` 去重，见 `chat/enqueue.go`）。
    //
    // ⚠️ 这里**不能**复用 `chatStreamControllerProvider` 的 `send`——那条路径
    // 会在失败时再次入队，形成环。队列只调 `ChatApi`，不做任何排队决策。
    send: (entry) => ref
        .read(chatApiProvider)
        .sendMessage(
          entry.userId,
          input: entry.input,
          groupId: entry.groupId,
          agentId: entry.agentId,
          routingMode: entry.routingMode,
          requestId: entry.id,
        ),
  );
  ref.onDispose(queue.dispose);
  // 启动时恢复上次未发完的条目。
  //
  // ## 为什么必须 `.future` 而不是 `.valueOrNull`
  //
  // `currentUserIdProvider` 是 `FutureProvider`，首次读取**必然 pending**
  // （没有 `valueOrNull` 那种「同步就能拿到」的情况）——用它会在冷启动时
  // 永远拿不到 id，队列永不恢复。故这里 await 真实 id。
  //
  // `ref.listen(..., fireImmediately: true)` 覆盖「进程启动时已登录」与
  // 「运行中登录/切换账号」两种情况：后者若换了 id，队列会重新 load（存储层
  // 按 userId 过滤，旧账号的条目留在库里不丢）。
  ref.listen(currentUserIdProvider.future, (_, next) {
    unawaited(
      next
          .then((id) async {
            if (id.isEmpty || queue.userId == id) return;
            await queue.load(id);
          })
          .catchError((Object _) {
            // 用户尚未登录（读 id 失败）：没什么可加载的，等下次登录再试。
          }),
    );
  }, fireImmediately: true);
  return queue;
});

/// 搜索消息内容（供 [SearchPage] 注入）。
///
/// ## 为什么在这里解析 userId
///
/// `ChatApi.search` 需要 userId，而页面不该知道「我是谁」是怎么来的（见
/// `SearchChat` 的说明）。在这里 `await currentUserIdProvider.future` 拿到
/// 真实 id 再发请求——**不做空串兜底**：`/users//chat/search` 会得到一个
/// 语义不明的 404，而报错信息完全指不出原因是「userId 没解析出来」
/// （与 issue #2 同源的陷阱）。
final searchChatProvider = Provider<SearchChat>((ref) {
  return (String query, {int? limit}) async {
    final userId = await ref.read(currentUserIdProvider.future);
    return ref.read(chatApiProvider).search(userId, query: query, limit: limit);
  };
});

/// 「立即发送」：把服务端缓冲区里 pending 的消息立即合并提交。
///
/// 返回 [FlushResult]：服务端在「有多条 pending 且未指定冲突策略」时返回
/// **HTTP 200** 加 `confirmation_required`（**什么都没提交**），必须让调用方
/// 拿到这个状态才能继续走「选策略 → 重试」。
///
/// ## 为什么不再把「待确认」抛成错误
///
/// 原实现 `throw ValidationError`，而注入点签名是 `Future<void>`——**用户永远
/// 走不到提交成功那条路**（功能性死锁）：服务端说「请选策略」，客户端把这句话
/// 当失败上报，没有任何入口能选策略，于是每次点「立即发送」都失败。
///
/// 现在策略选择由 `MessageComposer` / `PendingMessagesBar` 的
/// `runFlushFlow` 完成（弹窗选项按服务端返回的 `options` 动态渲染）。
///
/// 唯一的例外：`!committed` 且 `!needsConfirmation`（既无 turn_id 也无待确认）
/// 确实是异常响应，仍抛 [ValidationError]——否则调用方会以为提交成功了。
/// ## 为什么是 `family`（而不是在闭包里收 groupId）
///
/// `FlushPending` 是无参的（页面不知道 groupId，与 `onSend` 同一约定），
/// 故 groupId 在**装配层**（router）通过 family 参数绑定。
final flushMessagesProvider = Provider.family<FlushPending, String>((
  ref,
  groupId,
) {
  return () async {
    final userId = await ref.read(currentUserIdProvider.future);
    final result = await ref
        .read(chatApiProvider)
        .flushMessages(userId, groupId: groupId);
    if (!result.needsConfirmation && !result.committed) {
      throw const ValidationError('没有可立即发送的待处理消息');
    }
    return result;
  };
});

/// 按指定冲突策略提交（`flushMessagesDetailed` 的装配）。
///
/// `message_ids` 透传服务端在待确认响应里回的那批 id（`result.message_ids`
/// 未被 [FlushResult] 建模，但重试时可不带——服务端会重新枚举当前 pending，
/// 而这段时间内待处理集合并未变化）。
final flushWithStrategyProvider = Provider.family<FlushWithStrategy, String>((
  ref,
  groupId,
) {
  return (String strategy) async {
    final userId = await ref.read(currentUserIdProvider.future);
    return ref
        .read(chatApiProvider)
        .flushMessagesDetailed(
          userId,
          groupId: groupId,
          conflictStrategy: strategy,
        );
  };
});

// ==================== 跨 group 待确认收件箱 ====================
//
// `GET /chat/confirmations` 身份来自网关注入的 `X-User-ID`（不需客户端传
// userId）。用 FutureProvider 缓存首拉结果，并提供一个刷新入口。

/// 列表可见期间复用快照；离开后释放，下次进入重新拉取。
final pendingConfirmationsProvider =
    FutureProvider.autoDispose<List<ChatConfirmation>>((ref) async {
      ref.watch(sessionRevisionProvider);
      if (ref.watch(
        authStateProvider.select((state) => state.isUnauthenticated),
      )) {
        return const [];
      }
      return ref
          .watch(chatApiProvider)
          .listConfirmationsTyped(
            status: 'pending',
            limit: ChatApi.kConfirmationsRequestLimit,
          );
    });

// ==================== 对话流 ====================

/// 对话流控制器（按 userId 参数化）。
///
/// ## 为什么是 `family` 而不是内部取 userId（issue #2）
///
/// 原先在 provider 内部读 `currentUserIdProvider` 的 `.value` 并以空串兜底——
/// `currentUserIdProvider`
/// `.value` 为 null，于是空串兜底生效，构造出 `userId == ''` 的控制器，
/// SSE 连到 `/users//chat/stream`。
///
/// 用 `family` 把 userId 变成**必填的 String 参数**后，「userId 未就绪」在类型上
/// 无法表达——调用方必须先 `await` 到真实 id 才能拿到 provider（见 router.dart）。
///
/// ## 为什么必须 autoDispose + onDispose
///
/// 它持有一条**长连接 SSE**。若用常驻 Provider，用户离开对话页后连接仍开着：
/// 桌面端表现为后台持续收事件（无谓唤醒），移动端表现为持续耗电与流量。
/// 故页面退出即释放。
///
/// `onDispose` 里必须调 `dispose()`：它负责取消帧订阅并关闭三个
/// StreamController。漏掉会留下悬挂订阅（Riverpod 只会丢弃 Provider 实例，
/// 不会替你清理它内部持有的资源）。
///
/// ⚠️ 不传 `ref.watch(sseClientProvider)` 的 `autoDispose` 参数：SSE 客户端是
/// **跨对话共享**的单例，切 group 不重连，见 [sseClientProvider]。
final chatStreamControllerProvider = Provider.autoDispose
    .family<ChatStreamController, String>((ref, userId) {
      final controller = ChatStreamController(
        sse: ref.watch(sseClientProvider),
        api: ref.watch(chatApiProvider),
        userId: userId,
        timelineCache: ref.watch(timelineCacheStoreProvider),
        outbox: ref.watch(outboxQueueProvider),
      );
      ref.onDispose(controller.dispose);
      return controller;
    });

/// group 变更通知流（对话列表实时增量更新的数据源）。
///
/// ## 为什么需要它（而不是让页面自己订阅 controller）
///
/// 对话列表页当前**没有任何 SSE 连接**：连接是由对话页调
/// `ChatStreamController.start()` 建立的。只给页面加一个 `listen` 会「看起来
/// 做完了，但事件永远不来」——列表页必须自己确保连接在。
///
/// ## 为什么不直接复用对话页的聚焦模式
///
/// 列表页挂载时对话页往往并不存在（用户在首页）。本 provider 用
/// [ChatStreamController.ensureConnected]：已有连接（对话页建的聚焦模式）就
/// 不动它，否则以**全局模式**建连。全局模式不回填任何 group 的时间线，故不会
/// 白拉一页历史。
///
/// ## autoDispose
///
/// 与 [chatStreamControllerProvider] 同取向：它间接持有长连接，页面退出即释放。
/// （移动端尤其重要：常驻连接会持续耗电与流量。）
///
/// ## userId 未就绪时返回空流
///
/// 空流不是错误状态，而是一个**占位**：`ref.watch(currentUserIdProvider)` 在
/// `/api/auth/me` 返回后会重建本 provider，那时才返回真正的流。故不需要在这里
/// 写重试逻辑（也**不得**用空串兜底去建连——那会连到
/// `/users//chat/stream`，即 issue #2 那个静默故障）。
/// 返回 [ChatStreamController.groupUpdates]（逐条通知，**不是** AsyncValue）。
///
/// ## 为什么不是 StreamProvider
///
/// 两个原因：
///
/// 1. `StreamProvider` 的 `AsyncValue` 只保留**最后一条**事件，而
///    [GroupUpdate] 是逐条通知——created 后 deleted 与反过来结果不同，
///    只留最后一条会丢事件。（其 `.stream` 逐条转发访问器在 riverpod 3.x
///    已废弃移除。）
/// 2. 页面注入点的类型就是 `Stream<GroupUpdate>?`（便于单测直接塞一条假流），
///    这里返回裸流可以原样传递，不必再拆一层 AsyncValue。
///
/// ## 订阅时机是安全的（不会丢事件）
///
/// `ensureConnected()` 是异步的（要发 HTTP），而本 provider 与页面的
/// `listen` 注册发生在**同一帧内**、中间没有 await 点。故事件到达时
/// 订阅一定已经在了——broadcast 流「无监听者即丢弃」的特性不会咬到这里。
///
/// 若 userId 尚未就绪则返回空流：`/api/auth/me` 返回后 `ref.watch` 会让本
/// provider 与页面一起重建，那时才接上真正的流（页面的 `didUpdateWidget`
/// 会重订阅）。
final groupUpdatesProvider = Provider.autoDispose<Stream<GroupUpdate>>((ref) {
  final userId = ref.watch(currentUserIdProvider).value;
  if (userId == null || userId.isEmpty) {
    return const Stream<GroupUpdate>.empty();
  }

  final controller = ref.watch(chatStreamControllerProvider(userId));
  // 不 await：provider body 必须同步返回。ensureConnected 幂等——已有连接
  // （对话页建的聚焦模式）时是空操作，故不会抢走对话页的聚焦目标。
  unawaited(controller.ensureConnected());
  return controller.groupUpdates;
});

/// 待办失效通知流（`todo.changed`）：设置页「待确认同步项」区块据此即时重拉。
///
/// ## 为什么必须 `ensureConnected()`
///
/// 设置页**从不建连**（SSE 连接由对话页 `start()` 或列表页
/// [groupUpdatesProvider] 建立）。只加一个 `listen` 会「看起来接完了，但事件
/// 永远不来」——与 [groupUpdatesProvider] 同一个坑，故走同一套写法：
/// `ensureConnected()` 幂等（已有聚焦模式的连接就复用），否则以全局模式建连
/// （不回填任何 group 的时间线）。
///
/// ## userId 未就绪时返回空流
///
/// 空流是占位而不是错误：`/api/auth/me` 返回后 `ref.watch` 会让本 provider 与
/// 页面一起重建，那时才接上真流（区块的 `didUpdateWidget` 会重订阅）。
/// **不得**用空串兜底建连（会连到 `/users//chat/stream`，见 issue #2）。
///
/// ## 为什么是裸流而不是 StreamProvider
///
/// 与 [groupUpdatesProvider] 同因：它是**逐条通知**（一次扫描可能连发 N 条
/// `op=created`，只留最后一条会丢合并窗口的意义），而 `StreamProvider` 的
/// `AsyncValue` 只保留最后一条。页面注入点也就是 `Stream<TodoChange>?`。
///
/// ## autoDispose
///
/// 与 [chatStreamControllerProvider] 同取向：它间接持有长连接，设置页退出即释放
/// （移动端尤其重要：常驻连接会持续耗电与流量）。
final todoChangesProvider = Provider.autoDispose<Stream<TodoChange>>((ref) {
  final userId = ref.watch(currentUserIdProvider).value;
  if (userId == null || userId.isEmpty) {
    return const Stream<TodoChange>.empty();
  }

  final controller = ref.watch(chatStreamControllerProvider(userId));
  // 不 await：provider body 必须同步返回。ensureConnected 幂等。
  unawaited(controller.ensureConnected());
  return controller.todoChanges;
});

/// 无归属入口用例（**带附件**，走 mq-server 通用入站渠道）。
///
/// 与 [quickCaptureEnqueueUseCaseProvider] 的差别：本用例支持附件（上传 → 投递两步），
/// 但投递是异步的，拿不到 groupId。见 `QuickCaptureEnqueueUseCase` 的文档。
/// 按账号保存的语音发送偏好；默认关闭，回前台/启动不会自动升级为授权。
final voiceSendPreferencesProvider =
    AsyncNotifierProvider<VoiceSendPreferencesNotifier, VoiceSendPreferences>(
      VoiceSendPreferencesNotifier.new,
      // 偏好只随当前账号变化；登出产生的 AuthError 不应触发自动重试。
      retry: (_, _) => null,
    );

/// 页面消费的同步视图：偏好未加载时按「关闭」处理。
final voiceSendSettingsProvider = Provider<VoiceSendSettings>((ref) {
  final prefs = ref.watch(voiceSendPreferencesProvider).asData?.value;
  return (prefs ?? const VoiceSendPreferences()).toSettings();
});

class VoiceSendPreferencesNotifier extends AsyncNotifier<VoiceSendPreferences> {
  @override
  Future<VoiceSendPreferences> build() async {
    final userId = await ref.watch(currentUserIdProvider.future);
    if (userId.isEmpty) return const VoiceSendPreferences();
    final store = ref.read(preferencesStoreProvider);
    return VoiceSendPreferences.fromStored(
      explicitMode: await store.getString(
        voiceSendModeChoicePreferenceKey(userId),
      ),
      mode: await store.getString(voiceSendModePreferenceKey(userId)),
      voiceprintFilterEnabled: await store.getBool(
        voiceSendVoiceprintPreferenceKey(userId),
        defaultValue: false,
      ),
      handsFreeWakeEnabled: await store.getBool(
        voiceHandsFreeWakePreferenceKey(userId),
        defaultValue: false,
      ),
      handsFreeTtsEnabled: await store.getBool(
        voiceHandsFreeTtsPreferenceKey(userId),
        defaultValue: false,
      ),
    );
  }

  Future<void> setMode(VoiceSendMode mode) async {
    final userId = await ref.read(currentUserIdProvider.future);
    if (userId.isEmpty || !ref.mounted) return;
    await future;
    if (!ref.mounted ||
        ref.read(currentUserIdProvider).asData?.value != userId) {
      return;
    }
    final current = state.asData?.value;
    if (current == null || state.isLoading) return;
    final selected = mode == VoiceSendMode.strictConfirmation
        ? mode
        : VoiceSendMode.off;
    state = AsyncData(current.copyWith(mode: selected));
    await ref
        .read(preferencesStoreProvider)
        .setString(voiceSendModeChoicePreferenceKey(userId), selected.name);
  }

  Future<void> setHandsFreeWakeEnabled(bool enabled) async {
    final current = state.value ?? const VoiceSendPreferences();
    state = AsyncData(current.copyWith(handsFreeWakeEnabled: enabled));
    await _persist(userIdKey: voiceHandsFreeWakePreferenceKey, value: enabled);
  }

  Future<void> setHandsFreeTtsEnabled(bool enabled) async {
    final current = state.value ?? const VoiceSendPreferences();
    state = AsyncData(current.copyWith(handsFreeTtsEnabled: enabled));
    await _persist(userIdKey: voiceHandsFreeTtsPreferenceKey, value: enabled);
  }

  Future<void> _persist({
    required String Function(String userId) userIdKey,
    required Object value,
  }) async {
    final userId = await ref.read(currentUserIdProvider.future);
    if (userId.isEmpty) return;
    final store = ref.read(preferencesStoreProvider);
    if (value is bool) {
      await store.setBool(userIdKey(userId), value: value);
    } else {
      await store.setString(userIdKey(userId), '$value');
    }
  }
}

/// 投递事务表：跨页面重建保留固定请求键与受理状态（应用生命周期内）。
final submissionAttemptStoreProvider = Provider<SubmissionAttemptStore>(
  (ref) => SubmissionAttemptStore(),
);

final quickCaptureEnqueueUseCaseProvider = Provider<QuickCaptureEnqueueUseCase>(
  (ref) {
    return QuickCaptureEnqueueUseCase(ref.watch(chatApiProvider));
  },
);

/// 文件拖入能力（桌面端为真实实现，移动端注入空实现）。
///
/// 由 `main.dart` 的 bootstrap 覆盖：这里给默认值让测试与「忘记覆盖」的
/// 场景退化为「不支持拖拽」而不是崩溃。
final dragDropCapabilityProvider = Provider<DragDropCapability>((ref) {
  return const NoopDragDropCapability();
});

// ==================== 习惯（habit）====================
//
// 端点真源见 `spb_api` 的 [HabitApi] 类文档。
//
// 两个 app 都需要这组 provider（桌面端与移动端都支持习惯），但**各自复制**
// 而非共享：`apps/*` 之间不互相依赖（只依赖 `packages/*`），且两端的错误翻译
// 文案（snackbar）本来就不同。

/// 习惯 API 客户端（与 [chatApiProvider] 共用同一个 [dioProvider]）。
final habitApiProvider = Provider<HabitApi>((ref) {
  return HabitApi(ref.watch(dioProvider));
});

/// 规则列表首拉（供 [HabitsPage.loadHabits] 注入）。
///
/// 用 FutureProvider 缓存首拉，刷新走 `ref.invalidate`。
final habitsProvider = FutureProvider<List<UserHabit>>((ref) async {
  return ref.watch(habitApiProvider).listHabits();
});

/// 执行历史首拉（跨规则，含无 pattern 的候选建议记录）。
final habitRunsProvider = FutureProvider<List<HabitRun>>((ref) async {
  return ref.watch(habitApiProvider).listAllRuns();
});

// ==================== 记忆（memory）====================
//
// 与另一端逐字同构（同一组端点，见 `spb_api` 的 [MemoryApi]）。
// 两端各自持有 provider 而不共享：`apps/*` 之间不互相依赖（只依赖 `packages/*`）。

/// 用户记忆 API 客户端（与 [chatApiProvider] 共用同一个 [dioProvider]）。
final memoryApiProvider = Provider<MemoryApi>((ref) {
  return MemoryApi(ref.watch(dioProvider));
});

// ==================== 交付物同步 ====================

/// UFS API 客户端（独立 baseUrl，与 PartyB API 不同服务）。
final ufsApiProvider = Provider<UfsApi>((ref) {
  return UfsApi(ref.watch(ufsDioProvider));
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

/// 所有下行同步共用一条队列：全量与不同 group 必须顺序读写共享状态。
/// 排队期间也保持 busy；上一轮失败不会阻断下一轮。
/// 任务开始执行时再读取设置，使用当前目录与范围。
final _syncTaskRunnerProvider =
    Provider<Future<SyncReport> Function(Future<SyncReport> Function())>((ref) {
      var tail = Future<void>.value();
      var pending = 0;
      return (task) async {
        final previous = tail;
        final done = Completer<void>();
        tail = done.future;
        pending++;
        ref.read(syncInFlightProvider.notifier).set(true);
        try {
          await previous;
          return await task();
        } finally {
          done.complete();
          pending--;
          if (ref.mounted) {
            ref.read(syncInFlightProvider.notifier).set(pending != 0);
          }
        }
      };
    });

/// 全量同步入口：托盘、设置页同步标签和定时器在途时复用同一轮结果，
/// 与定向同步通过共享队列串行执行。
final runSyncActionProvider = Provider<RunSyncAction>((ref) {
  // 单飞（single-flight）：同一时刻只允许一轮同步。
  //
  // ## 为什么必须有它（自动同步引入后）
  //
  // 现在有三个入口能触发同步：托盘「立即同步交付物」、设置页的「立即同步」、自动同步
  // 调度器。前两者靠用户手动，天然不会同时点；但自动 tick 与手动触发**可以
  // 重叠**——而 `DeliverableSyncUseCase` 会按 stateKey 读写同一份游标，
  // 两轮并发推进同一游标不安全（可能互相覆盖，导致已下载的文件被重复下载、
  // 或未下载的区间被跳过）。
  //
  // 语义选择「**复用同一个 Future**」而不是「直接跳过」：手动触发若被静默
  // 跳过，用户会看到按钮点了没反应、也没有任何进度；复用则让等待方拿到同一
  // 份结果，UI 的 busy 态自然一致。
  //
  // ## 为什么用闭包变量而不是一个 provider
  //
  // 它是「正在进行中的调用」这一**瞬态**，不需要被 watch，也不该在重建时
  // 丢失。放 provider 里反而要处理 dispose/重建的语义（重建会让在途状态
  // 凭空消失，于是单飞失效）。
  Future<SyncReport>? inFlight;

  return () {
    final existing = inFlight;
    if (existing != null) {
      SpbLog.debug('同步已在途，复用同一轮结果');
      return existing;
    }
    final future = () async {
      try {
        return await ref.read(_syncTaskRunnerProvider)(() => _runSync(ref));
      } finally {
        inFlight = null;
      }
    }();
    inFlight = future;
    return future;
  };
});

/// 同步是否在途。
///
/// 用 `NotifierProvider<bool>` 而非 `StateProvider`：后者在 Riverpod 3 已
/// 移入 `legacy.dart`（见 [authStateProvider] 的说明）。
final syncInFlightProvider = NotifierProvider<SyncInFlightNotifier, bool>(
  SyncInFlightNotifier.new,
);

/// 同步在途状态。
class SyncInFlightNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  /// 设置在途状态。
  ///
  /// 同值提前返回是**可读性冗余，不是独立防线**：Riverpod 的默认
  /// `updateShouldNotify` 就是 `previous != next`，对 `bool` 而言同值本来
  /// 就不通知订阅者（实测：连续三次 `set(false)` 零次通知）。保留它只是让
  /// 「同值不通知」这个意图在调用点可见，删掉也不会坏功能。
  void set(bool value) {
    if (state == value) return;
    state = value;
  }
}

/// 自动同步调度器（应用级单例）。
///
/// ## 为什么在装配层持有，而不是放进 `SyncSettings` 的读写里
///
/// 「什么时候该同步」是**进程生命周期**的事：它跨越设置页的打开与关闭，也
/// 必须在用户从未打开过设置页时照常工作（配置从偏好读）。放 provider 里由
/// `ProviderScope` 持有，与 `outboxQueueProvider` 同一取向。
///
/// ## 三个触发源，一个调度器
///
/// 1. 启动（`app.dart` 预热，见 `_installAutoSync`）；
/// 2. 登录态变化（登出 → `pause`，登录 → 按配置重新武装）；
/// 3. 保存设置（新配置立即生效）。
///
/// 调度器自身按 `apply` 的配置相等做幂等，故三个源反复喂同一份配置是安全的。
///
/// ## 为什么 `onDispose` 必须 dispose
///
/// 一次性 `Timer` 持有回调闭包，而闭包又持有 `ref`。不取消的话，测试里
/// `ProviderContainer.dispose()` 之后计时器仍会在到期时执行——那是
/// 「测试之间互相污染」的经典来源。
final autoSyncSchedulerProvider = Provider<AutoSyncScheduler>((ref) {
  final scheduler = AutoSyncScheduler(
    run: () async {
      // 自动轮次**不得**把错误抛给调度器之外：调度器已记日志，但这里也
      // 需要把「没有目录 / 范围配置不通」这类**配置问题**降级成 debug——
      // 它们每 15 分钟就会复现一次，用 error 级会淹没真正的故障。
      try {
        await ref.read(runSyncActionProvider)();
      } on PlatformError catch (e) {
        SpbLog.debug('自动同步跳过：配置尚不完整', {'error': e.message});
      }
    },
  );
  ref.onDispose(scheduler.dispose);
  return scheduler;
});

/// 把当前设置同步到调度器（幂等）。
///
/// ## 为什么包成 `Provider<Future<void> Function()>` 而不是一个顶层函数
///
/// 调用方有**两种 `ref`**：`app.dart` 里是 `WidgetRef`（组件的 ref），
/// 设置页的保存闭包里也是 `WidgetRef`，而本文件里是 `Ref`。Riverpod 3 的
/// 这两个类型**不互相赋值**（`WidgetRef` 不是 `Ref` 的子类型）。收成一个
/// 无参闭包后，两边都只需 `ref.read(reconcileAutoSyncProvider)()`——不必为
/// 两种 ref 各写一份实现（两份必然漂移）。
///
/// ## 为什么读 `loadSyncSettingsProvider` 而不是 watch 某个 provider
///
/// 设置的真源是**偏好 + 目录绑定**（两张表），没有单一 provider 承载它。
/// 每次现读是既有取向（`_runSync` 也这么做），且这里的调用点都在「明确的
/// 事件之后」（启动、登录、保存），不是高频路径。
///
/// ## 认证未就绪时不武装
///
/// `AuthStatus.unknown` 期间（启动读凭证的那一瞬间）发起同步会拿不到
/// token，白跑一轮并留下一条 401 日志。故只在 `authenticated` 时武装；
/// 其余状态 `pause`。
final reconcileAutoSyncProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    final scheduler = ref.read(autoSyncSchedulerProvider);
    final auth = ref.read(authStateProvider);
    if (!auth.isAuthenticated) {
      scheduler.pause();
      return;
    }
    final settings = await ref.read(loadSyncSettingsProvider)();
    // 没目录就不排程：`_runSync` 会抛「请先选择同步目录」，每轮一次纯噪音。
    if (!settings.canSync) {
      scheduler.pause();
      return;
    }
    await scheduler.apply(settings.auto);
  };
});

/// 进入对话时的同步冷却闸（每 group 独立计时）。
///
/// 语义见 [GroupSyncThrottle]（`spb_domain`）。这里只负责持有实例。
///
/// **非** autoDispose：它记的是「刚才试过」，而用户会在多个对话之间来回切；
/// 每次切对话重建实例等于没有冷却。
final groupSyncThrottleProvider = Provider<GroupSyncThrottle>((ref) {
  return GroupSyncThrottle();
});

/// 一次「进入对话时判定是否需要同步」的结果，供页面决定是否显示提示条。
///
/// [groupId] 同时作为身份：页面据此判断「这条结果说的是不是我当前这个对话」
/// ——异步判定返回时用户可能已经切走了。
class GroupSyncCheckResult {
  const GroupSyncCheckResult({
    required this.groupId,
    required this.need,
    this.pendingCount = 0,
  });

  final String groupId;
  final GroupSyncNeed need;

  /// 本 group 待下载或待删除的条目数，按同步计划统计。
  /// 已同步版本、用户过滤掉的文件和未曾下载的远端删除记录不计入。
  /// 达到 [GroupSyncCheckResult.countCap] 后停止扫描并显示上限提示。
  final int pendingCount;

  /// 待处理条目计数上限（不含目录、未变化版本和被过滤的文件）。
  ///
  /// 500 以上对用户已是「很多」，精确值没有意义，而拉更多页只为凑数字
  /// 不值得（首次同步可能 5666 条）。
  static const int countCap = 500;

  bool get isStale => need == GroupSyncNeed.stale;
}

/// 「进入对话时判定是否需要同步」的注入点签名。
///
/// 抽成 typedef 是为了让测试 harness 能替换它——真实实现要读设置 + 打 UFS
/// 列表端点，而绝大多数对话页用例关心的是别的东西。
typedef GroupSyncCheck = Future<GroupSyncCheckResult> Function(String groupId);

/// 进入对话时检查本 group 的同步计划（只检查，不下载）。
///
/// 分页读取该 group 在用户 sinceDays 范围内的清单，按路径和 etag 与
/// workspace 状态比对。最大成功更新时间不能代表完整进度，故不用水位
/// 裁剪；扫描不依赖服务端排序。与定向下载共用 buildSyncPlan 的过滤和
/// 删除判据，避免提示「有未同步文件」但实际同步没有任何动作。
final checkGroupSyncNeedProvider =
    Provider<Future<GroupSyncCheckResult> Function(String)>((ref) {
      return (String groupId) async {
        final settings = await ref.read(loadSyncSettingsProvider)();
        if (!settings.canSync) {
          return GroupSyncCheckResult(
            groupId: groupId,
            need: GroupSyncNeed.unknown,
          );
        }

        // 勾选模式下的**范围外** group：不探测、不提示。
        //
        // ## 为什么这是正确性而不只是优化
        //
        // 「立即同步」跑的是 [SyncSingleGroupScope]，它只按 `filter` 过滤，
        // **不看** `scope`（那个 scope 在 `_runSyncSingleGroup` 里被有意
        // 绕过）。故用户勾了 3 个对话、又点开第 4 个时，若不禁这一层，
        // 提示条会邀请他下载一个他明确排除在外的对话——而他会以为那是
        // 「当前对话的产出」。
        //
        // 不提示也不丢功能：那是用户自己设的范围，手动全范围同步同样不会
        // 包含它。
        final scope = settings.scope;
        if (scope.isSelectedGroups && !scope.groupIds.contains(groupId)) {
          return GroupSyncCheckResult(
            groupId: groupId,
            need: GroupSyncNeed.unknown,
          );
        }

        if (scope.isSingleGroup) {
          SpbLog.warn('同步范围为单 group 模式，按需同步探测不可用，跳过', {'group': groupId});
          return GroupSyncCheckResult(
            groupId: groupId,
            need: GroupSyncNeed.unknown,
          );
        }
        // 单 group 模式（`SyncScopeConfig.isSingleGroup` → 运行时
        // [SyncGroupScope]）与本探测的语义**不兼容**，必须短路（issue #66）：
        //
        // 探测固定按 [SyncSingleGroupScope] 统计（状态键 `workspaceStateKey`、
        // 布局 `{root}/{gid}/…`），而单 group 模式用 [SyncGroupScope]
        // （状态键 = `groupId` 独立、布局剥掉 `{gid}/`）。若放行：
        //  1. 探测读不到该 group 的记录 → 恒判 stale，提示条常驻；
        //  2. 「立即同步」把文件写到剥掉 `{gid}/` 的布局，与常规同步的
        //     `{root}/{gid}/…` 并存成两份副本，回传目标也在两套布局间反复。
        // 该模式目前没有生产入口（设置页表单不产出它），但这正是危险所在：
        // 交叉发生时**没有任何测试会红**。这里显式短路并留 warn，保证
        // 「两套语义不交叉」是代码强制的，而不是文档约定。

        // 与定向同步一致，只应用用户的时间范围。最大成功文件时间无法
        // 证明更旧文件已同步，不能作为列表下限。
        const stateKey = workspaceStateKey;
        final state = await ref.read(syncStateStoreProvider).load(stateKey);
        final lower = effectiveCursor(
          saved: null,
          sinceDays: settings.sinceDays,
          nowUnix: nowUnix(),
        );

        final ufs = ref.read(ufsApiProvider);
        final scopeForGroup = SyncSingleGroupScope(groupId);
        var count = 0;
        const pageSize = 100;
        for (var pageNo = 1; pageNo <= 200; pageNo++) {
          final page = await ufs.listFiles(
            pathPrefix: '$workspaceGroupsPrefix$groupId',
            updatedSince: lower,
            includeDeleted: true,
            page: pageNo,
            pageSize: pageSize,
          );
          // 复用下载侧计划判据：同秒 etag 变化、旧失败项、删除、媒体和
          // 体积过滤都与实际同步一致。目录/机器产物占满一页也继续翻页。
          final plan = buildSyncPlan(
            remote: page.items,
            state: state,
            scope: scopeForGroup,
            filter: settings.filter,
          );
          count += plan.actions.length;
          if (count >= GroupSyncCheckResult.countCap) {
            return GroupSyncCheckResult(
              groupId: groupId,
              need: GroupSyncNeed.stale,
              pendingCount: GroupSyncCheckResult.countCap,
            );
          }
          if (!page.hasMore(page: pageNo, pageSize: pageSize)) {
            return GroupSyncCheckResult(
              groupId: groupId,
              need: count > 0 ? GroupSyncNeed.stale : GroupSyncNeed.upToDate,
              pendingCount: count,
            );
          }
          if (page.items.isEmpty) {
            throw const ParseError('交付物探测返回空页，但仍声明有后续数据');
          }
        }
        throw const ParseError('交付物探测分页超过 200 页，已中止');
      };
    });

/// 一轮同步的实际执行（不含在途状态管理）。
Future<SyncReport> _runSync(Ref ref) async {
  // 每次都重新读设置：用户可能刚在设置页改了目录/范围/过滤就点同步。
  // 捕获构造时的旧值会让同步按旧配置跑，而 UI 显示的是新配置。
  final settings = await ref.read(loadSyncSettingsProvider)();

  final root = settings.localRoot;
  if (root == null || root.trim().isEmpty) {
    throw const PlatformError('请先选择同步目录');
  }

  // 范围由用户配置决定（全部 / 勾选若干 / 单 group）。
  //
  // 单 group 模式没有 groupId（设置页不产出该配置），toScope 会抛可操作的
  // 错误——**不退化成「全部」**，否则用户明明关掉了「全部」却会多下整个
  // workspace（生产实测 5666 条 / 4.7 GB）。
  final scope = settings.scope.toScope();

  final ufs = ref.read(ufsApiProvider);
  final useCase = DeliverableSyncUseCase(
    ufs: ufs,
    stateStore: ref.read(syncStateStoreProvider),
    sink: LocalFileSink(root),
    downloader: UfsFileDownloader(ufs),
  );

  return useCase.run(
    scope: scope,
    filter: settings.filter,
    sinceDays: settings.sinceDays,
  );
}

/// 定向同步**一个 group**（进入对话时的「立即同步」走这里）。
///
/// ## 与 [_runSync] 的区别（两处，缺一不可）
///
/// | | [_runSync]（全范围） | 本方法 |
/// |---|---|---|
/// | 列举前缀 | 用户配置范围的全前缀 | 仅 `{gid}` 子树 |
/// | 游标 | 推进 | **不推进**（[SyncSingleGroupScope.advancesCursor]）|
///
/// ## 为什么不能直接复用用户配置的 scope
///
/// 用户可能配的是「勾选若干」或「全部」。拿那个 scope 跑就是全范围同步
/// （首次 4.7 GB），而用户只是点开了一个对话。
///
/// ## 为什么目录/过滤仍跟着用户配置
///
/// 同步到**哪里**、**哪些文件不要**（媒体/体积/`reports/tts`）是用户设定
/// 的策略，与本轮只看一个 group 无关。混用两套过滤规则会让本地目录里
/// 出现「手动同步时不会有的文件」。
Future<SyncReport> _runSyncSingleGroup(Ref ref, String groupId) async {
  final settings = await ref.read(loadSyncSettingsProvider)();

  final root = settings.localRoot;
  if (root == null || root.trim().isEmpty) {
    throw const PlatformError('请先选择同步目录');
  }

  final ufs = ref.read(ufsApiProvider);
  final useCase = DeliverableSyncUseCase(
    ufs: ufs,
    stateStore: ref.read(syncStateStoreProvider),
    sink: LocalFileSink(root),
    downloader: UfsFileDownloader(ufs),
  );

  return useCase.run(
    scope: SyncSingleGroupScope(groupId),
    filter: settings.filter,
    sinceDays: settings.sinceDays,
  );
}

/// 「立即同步本对话的交付物」（进入对话提示条上的按钮）。
///
/// 返回注入点形态（收 groupId），便于测试替掉整个动作而不碰 UFS。
typedef GroupSyncRun = Future<SyncReport> Function(String groupId);

final runGroupSyncActionProvider = Provider<GroupSyncRun>((ref) {
  final inFlight = <String, Future<SyncReport>>{};
  return (String groupId) {
    return inFlight.putIfAbsent(groupId, () async {
      try {
        return await ref.read(_syncTaskRunnerProvider)(
          () => _runSyncSingleGroup(ref, groupId),
        );
      } finally {
        // Future 由调用方等待；这里只移除已结束任务的索引。
        unawaited(inFlight.remove(groupId));
      }
    });
  };
});

// ==================== 交付物回传 ====================
//
// 自动同步永远是 UFS → 本地单向；回传是**显式**的本地 → agent 通道。
// 编排在 DeliverableUploadUseCase（domain），这里只接线：把 ChatApi/UfsApi
// 适配成四个窄接口（适配器在 domain 共用，见 deliverable_upload_adapters.dart）。
// 语义与设计决策见 docs/deliverable-upload-and-conflict.md。

/// 上传发送器（ufs-upload）。
final uploadSenderProvider = Provider<UploadSender>((ref) {
  return ChatApiUploadSender(ref.watch(chatApiProvider));
});

/// quick-capture 附件链发送器（413 兜底）。
final uploadQuickCaptureSenderProvider = Provider<QuickCaptureSender>((ref) {
  return ChatApiQuickCaptureSender(ref.watch(chatApiProvider));
});

/// 远端 workspace 清单 + 下载（etag 预检与冲突物化用）。
final uploadRemoteWorkspaceProvider = Provider<RemoteWorkspace>((ref) {
  return UfsRemoteWorkspace(ref.watch(ufsApiProvider));
});

/// 通知器工厂：把当前用户 id 绑进去（`/users/:uid/chat/messages` 要它）。
///
/// 用工厂而不是直接 Provider：userId 是**异步**解析的（`GET /api/auth/me`），
/// 而 Riverpod 的 Provider 构建是同步的。用工厂把「等 userId」留在动作里，
/// 失败时错误信息就是认证错误本身（可诊断），而不是一个「userId 为空」的
/// 二手错误（与 issue #2 同源的陷阱）。
final uploadNotifierFactoryProvider = Provider<UploadNotifier Function(String)>(
  (ref) {
    final api = ref.watch(chatApiProvider);
    return (String userId) => ChatApiUploadNotifier(api, userId);
  },
);

/// 本地文件读取器工厂（回传脏检测与上传都要读用户改过的文件）。
///
/// ## 为什么是工厂而不是直接给一个 `LocalFileSink`
///
/// 本地根可能变（用户重选目录）。若在这里捕获一次，回传会把改动传到
/// **上一个**目录（同 [runSyncActionProvider] 的说明）。工厂让调用方在
/// 读完最新设置后再构造，根总是新鲜的。
final uploadFileReaderFactoryProvider =
    Provider<LocalFileReader Function(String)>((ref) {
      return (String localRoot) => LocalFileSink(localRoot);
    });

/// 回传是否在途。
///
/// 与 [syncInFlightProvider] 分开：两者语义不同（上行 / 下行），合并会让
/// 「回传中」错误地显示成「同步中」（托盘提示读的是后者）。
final uploadInFlightProvider = NotifierProvider<UploadInFlightNotifier, bool>(
  UploadInFlightNotifier.new,
);

/// 回传在途状态（与 [SyncInFlightNotifier] 同构）。
class UploadInFlightNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) {
    if (state == value) return;
    state = value;
  }
}

/// 扫描本地改动（回传第一步：只读，不改任何东西）。
///
/// ## 为什么扫描没有在途状态
///
/// 纯本地只读（逐文件读字节 + 算 hash），无副作用、无网络。真正需要防重入的
/// 是**提交**（[uploadChangesActionProvider]）——它会覆盖远端。
final scanDirtyFilesActionProvider = Provider<ScanDirtyFilesAction>((ref) {
  return () async {
    // 每次都重新读设置：用户可能刚在设置页改了目录/范围/过滤。
    final settings = await ref.read(loadSyncSettingsProvider)();
    final root = settings.localRoot;
    if (root == null || root.trim().isEmpty) {
      throw const PlatformError('请先选择同步目录');
    }

    // 状态键与范围绑定：范围决定本地布局（workspace 有 `{gid}/` 前缀），
    // 传错会把单 group 的文件按 workspace 解析（见 uploadTargetFor）。
    final stateKey = syncStateKeyFor(settings.scope.toScope());
    final state = await ref.read(syncStateStoreProvider).load(stateKey);

    return scanLocalDirtyFiles(
      reader: ref.read(uploadFileReaderFactoryProvider)(root),
      state: state,
      filter: settings.filter,
      stateKey: stateKey,
    );
  };
});

/// 回传**选中的**本地改动（第二步：覆盖远端 + 通知 agent）。
///
/// `finally` 复位在途状态：异常路径也复位（同 [runSyncActionProvider]），
/// 否则一次失败会让按钮永久停在「回传中…」。
final uploadChangesActionProvider = Provider<UploadChangesAction>((ref) {
  return (Set<String> only) async {
    ref.read(uploadInFlightProvider.notifier).set(true);
    try {
      final settings = await ref.read(loadSyncSettingsProvider)();
      final root = settings.localRoot;
      if (root == null || root.trim().isEmpty) {
        throw const PlatformError('请先选择同步目录');
      }

      // 通知消息要 userId；解析失败（未登录/网络）就直接失败，不做空串兜底。
      final userId = await ref.read(currentUserIdProvider.future);

      final useCase = DeliverableUploadUseCase(
        reader: ref.read(uploadFileReaderFactoryProvider)(root),
        stateStore: ref.read(syncStateStoreProvider),
        remote: ref.read(uploadRemoteWorkspaceProvider),
        uploader: ref.read(uploadSenderProvider),
        quickCapture: ref.read(uploadQuickCaptureSenderProvider),
        notifier: ref.read(uploadNotifierFactoryProvider)(userId),
        userId: userId,
      );

      return await useCase.run(
        scope: settings.scope.toScope(),
        filter: settings.filter,
        only: only,
      );
    } finally {
      ref.read(uploadInFlightProvider.notifier).set(false);
    }
  };
});

// ==================== 待确认同步项（groupsync 挂起队列）====================
//
// 服务端只有**按 group** 的 `GET /chat/groups/:gid/workspace-sync/reviews`，
// 没有跨 group 聚合端点（对照 `/chat/confirmations` 那个扁平列表）。故这里按
// 【同步范围】拼出 group 清单，交给 domain 的 `collectWorkspaceSyncReviews`
// 并发查询；设置页的区块定时轮询 + `todo.changed`（`todoChangesProvider`）
// 即时重拉。

/// 拉取待确认同步项（跨 group 聚合）。
///
/// ## 为什么每次都重读设置
///
/// 范围（全部 / 勾选若干）可能刚被改过。捕获旧值会去查用户已经不关心的
/// 对话（与 [scanDirtyFilesActionProvider] 同一理由）。
///
/// ## 为什么还要额外查一次 group 列表
///
/// 两个用途：范围是「全部」时它就是查询清单；范围是「勾选若干」时它是**标题**
/// 来源（reviews 响应里没有 group 标题，也不含 `group_id`）。勾选但不在列表里的
/// group（已被删 / 超出分页）用空标题——UI 退化成只显示路径，而不是编造标题。
///
/// ⚠️ 已知边界：`listGroups` 一次最多取 200 个对话，故「全部对话」范围下
/// 第 201 个及以后的对话的待确认项查不到。同步本身没有这个上限（它按 UFS
/// 前缀枚举），所以这是本功能的覆盖缺口而不是同步缺口——真要补须先有跨 group
/// 的 reviews 端点，或先分页取全量清单（服务端暂无该端点）。
final loadSyncReviewsActionProvider = Provider<LoadSyncReviewsAction>((ref) {
  return () async {
    final settings = await ref.read(loadSyncSettingsProvider)();
    final api = ref.read(chatApiProvider);
    final scope = settings.scope;

    final all = await api.listGroups(limit: 200);
    final titles = {for (final g in all) g.id: g.title};

    final groups = scope.allGroups
        ? [
            for (final g in all)
              WorkspaceSyncReviewGroup(id: g.id, title: g.title),
          ]
        : [
            for (final id in scope.groupIds)
              WorkspaceSyncReviewGroup(id: id, title: titles[id] ?? ''),
          ];

    return collectWorkspaceSyncReviews(
      groups: groups,
      fetch: api.listWorkspaceSyncReviews,
    );
  };
});

/// 处理一条待确认项（同步 / 忽略）。
final resolveSyncReviewActionProvider = Provider<ResolveSyncReviewAction>((
  ref,
) {
  final api = ref.watch(chatApiProvider);
  return (WorkspaceSyncReviewEntry entry, WorkspaceSyncReviewAction action) =>
      api.resolveWorkspaceSyncReview(
        groupId: entry.groupId,
        reviewId: entry.review.id,
        revision: entry.review.revision,
        action: action,
      );
});

/// 本对话的「待确认同步项」（待办面板的「工作区待处理」分区 + 待办徽标共用）。
///
/// ## 为什么由 provider 取数而不是面板自己拉
///
/// 两个消费者要**同一份**数据：面板只在被切到的 tab 里才构建
/// （`ChatSidebar` 惰性加载），而徽标在用户还没打开面板时就必须是对的。
/// 故取数放在这里，页面 watch 一次，两者读同一个状态。
///
/// ## 三条失效来源（都由 [SyncTodoFeed] 负责）
///
/// 首拉、15 秒轮询、`todo.changed`（群级通知，只认本 group）。轮询**不删**：
/// 事件是 Transient，断线/切后台会丢（服务端注释原话：丢失只是晚一轮）。
///
/// ## 与设置页那个区块的关系
///
/// 设置页的 `WorkspaceSyncReviewsSection` 查的是**同步范围**（跨 group 聚合），
/// 这里查的是**当前对话**。真源是同一个端点，只是范围不同；两处都保留轮询，
/// 因为各自的入口可能在不同页面打开。
///
/// ## 为什么拆成两个 provider
///
/// 数据流（[groupSyncTodoProvider]）给页面渲染；feed 实例本身给「重试」用
/// ——重拉改成 `invalidate` provider 会让徽标与面板短暂退回「加载中」，
/// 直接 `feed.refresh()` 不会。
final groupSyncTodoFeedProvider = Provider.autoDispose
    .family<SyncTodoFeed, String>((ref, groupId) {
      final api = ref.watch(chatApiProvider);
      final changes = ref.watch(todoChangesProvider);
      final feed = SyncTodoFeed(
        groupId: groupId,
        fetch: () => api.listWorkspaceSyncReviews(groupId),
        todoChanges: changes,
      );
      ref.onDispose(() => unawaited(feed.dispose()));
      // 页面卸载（最后一个监听者消失）→ 立刻停表并退订事件，不等 autoDispose
      // 的惰性回收：widget 测试在树销毁后立即检查未取消的 Timer，晚一步就红；
      // 生产上则避免「页面已经不在却还在每 15 秒打一次 HTTP」。
      ref.onCancel(feed.stop);
      ref.onResume(() => unawaited(feed.start()));
      unawaited(feed.start());
      return feed;
    });

/// 「工作区待处理」的状态流（被 [groupSyncTodoProvider] 转发给页面）。
final groupSyncTodoProvider = StreamProvider.autoDispose
    .family<SyncTodoFeedState, String>((ref, groupId) {
      return ref.watch(groupSyncTodoFeedProvider(groupId)).changes;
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

// ==================== 主题模式 ====================

/// 主题模式控制器。
///
/// ## 为什么 `build()` 里同步返回 system 再异步纠正
///
/// `Notifier.build()` 必须**同步**返回一个值，而偏好读的是数据库（异步）。
/// 故先返回 `ThemeMode.system`（与「从未设置过」的默认行为一致），随后
/// `unawaited(restore())` 把真实值补上。这与 [AuthStateNotifier] 用
/// `AuthState.unknown` 占位是同一手法。
///
/// 代价是启动瞬间可能用 system 渲染一帧再切到用户设的模式（如果用户设的是
/// 深色而系统是浅色，会闪一下）。可接受：读取是本机数据库的一次查询，
/// 通常在同一帧内完成；若要彻底消除，得把偏好读取提到 `runApp` 之前
/// ——那会让启动多一次 await，代价更大。
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    unawaited(restore());
    return ThemeMode.system;
  }

  /// 从偏好存储恢复。
  Future<void> restore() async {
    try {
      final prefs = ref.read(preferencesStoreProvider);
      final raw = await prefs.getString(SpbThemeMode.prefKey);
      state = SpbThemeMode.decode(raw);
    } catch (e) {
      // 读不到就保持 system：偏好是配置，不该让应用起不来。
      SpbLog.warn('恢复主题模式失败', {'error': e.toString()});
    }
  }

  /// 设置并持久化。
  ///
  /// 先改 `state` 再落盘：主题要即时生效，落盘失败也不该让界面停在上一个
  /// 模式（下次启动会回到旧值，用户能看出「没存住」并重试）。
  Future<void> setMode(ThemeMode mode) async {
    if (state == mode) return;
    state = mode;
    try {
      final prefs = ref.read(preferencesStoreProvider);
      await prefs.setString(SpbThemeMode.prefKey, SpbThemeMode.encode(mode));
    } catch (e) {
      SpbLog.warn('保存主题模式失败', {'error': e.toString()});
    }
  }
}

/// 当前主题模式。
final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// 读取主题模式（供设置页注入）。
final loadThemeModeProvider = Provider<LoadThemeMode>((ref) {
  return () async {
    final prefs = ref.read(preferencesStoreProvider);
    return SpbThemeMode.decode(await prefs.getString(SpbThemeMode.prefKey));
  };
});

/// 保存主题模式（供设置页注入）。
///
/// 走 `themeModeProvider` 而不是直接写库：这样设置页的改动会立刻反映到
/// `MaterialApp.router` 的 `themeMode` 上（两者读的是同一个 provider）。
final saveThemeModeProvider = Provider<SaveThemeMode>((ref) {
  return (mode) => ref.read(themeModeProvider.notifier).setMode(mode);
});

// ==================== 用户偏好 ====================

/// 读取用户偏好（供设置页注入）。
///
/// 失败**不吞**：设置页需要区分「读到空偏好」与「读不到」——后者应显示重试
/// 入口，而不是渲染一个看起来像「你的偏好是空的」的空表单（用户可能就此
/// 覆盖掉真实值）。
final loadUserPreferencesProvider = Provider<LoadUserPreferences>((ref) {
  final api = ref.watch(chatApiProvider);
  return api.getPreferences;
});

/// 保存用户偏好（供设置页注入）。
///
/// ## 空值参数是「不改」而非「清空」
///
/// 直接转发给 `ChatApi.updatePreferences`：它只把**非 null** 的键拼进 body
/// （服务端是部分更新语义）。清空某项要显式传空串。
///
/// ## 不做本地缓存
///
/// 返回的是服务端**回读的生效值**，页面直接用它替换本地状态。在本层再存一份
/// 只会制造第二个真源（另一台设备改了之后本层不知道）。
final saveUserPreferencesProvider = Provider<SaveUserPreferences>((ref) {
  final api = ref.watch(chatApiProvider);
  return api.updatePreferences;
});

// ==================== Agent 目录与会话切换 ====================

/// Agent API 客户端。
///
/// 单独一个 provider（而非复用 `chatApiProvider`）：`/api/agents` 与
/// `/chat/*` 是两套命名空间，分开便于将来按需替换/禁用。
final agentsApiProvider = Provider<AgentsApi>((ref) {
  return AgentsApi(ref.watch(dioProvider));
});

/// 读取可选 agent 列表（供对话页的切换入口注入）。
///
/// ## 失败不吞成空列表
///
/// 空列表会让入口**隐藏**——与「真的没有 agent」表现相同。而入口自身已把
/// 「加载失败」处理为「隐藏 + 记日志」（见 `AgentSwitcher` 的类文档），故这里
/// 直接抛出即可，不必转成空列表（转了就丢失了「失败」这一信息）。
final loadAgentsProvider = Provider<LoadAgents>((ref) {
  final api = ref.watch(agentsApiProvider);
  return api.listAgents;
});

/// `agent_id` → 展示名（`GET /api/agents` 的 `name`）。
///
/// ## 为什么需要它
///
/// `GET /chat/groups` 的 `active_session` **只有** `agent_id`（Go `groupToDict`
/// 明确不写 `agent_name`），而对话列表卡片要显示用户认得的名字而不是内部
/// 标识。注册表在装配层（`AgentsApi`），故按既有约定
/// （`groupFileSummary` 同款）在这里算成同步查表函数注入页面。
///
/// 与 webapp `ChatMessageList` 的 `agentNames`（id → name）同做法。
///
/// ## 未加载完/失败时给空 Map
///
/// 与 `groupFileSummariesProvider` 同取向：一个展示细节不该阻断对话列表。
/// 空 Map 时页面回退显示 `agent_id`；加载完成后 provider 发新值、路由重建，
/// 名称自然替换掉 id。`GET /api/agents` 只返回 active agent（服务端
/// `ListAgents` 已过滤），故已归档 agent 永远查不到——页面的 id 兜底正是
/// 为这种情况准备的。
final agentNamesProvider = FutureProvider<Map<String, String>>((ref) async {
  final agents = await ref.watch(loadAgentsProvider)();
  return {for (final a in agents) a.id: a.name};
});

/// 设置页「默认 Agent」下拉的候选项。
///
/// ## 为什么要单独包一层 FutureProvider
///
/// [loadAgentsProvider] 是同步 `Provider<LoadAgents>`（返回 `Future`），而
/// `SettingsPage` 是 StatefulWidget、收的是**已解析**的
/// `List<PreferenceAgentOption>`——不能直接喂 `AsyncValue`。这里做两件事：
/// 把 Future 解析掉，并把 `Agent` 映射成卡片要求的最小类型
/// （`PreferenceAgentOption(id, name)`，理由见 `user_preferences_card.dart`
/// 的类文档：卡片不需要 provider / skills / status 这些字段）。
///
/// ## 调用点用 `.value ?? const []`，不因列表晚到而重建表单
///
/// 若改成把 `AsyncValue` 整体喂给页面（loading 时换成一个转圈占位），
/// `UserPreferencesCard` 的 `State` 会被销毁重建，**用户已填的草稿全部丢失**
/// ——这与设置页已确立的「草稿 vs 权威值」约定（改动不即时落盘、只有点保存
/// 才提交）直接冲突。
///
/// 用 `.value ?? const []` 则**整棵树形状不变**：agent 列表晚到时只是下拉的
/// `items` 多出几项，`State` 一直存活，草稿不受影响。代价是列表未就绪/加载
/// 失败时下拉只有「自动」一项（与「本端确实没接」表现相同）——不谎报失败，
/// 也不因一个可选下拉而阻塞整个表单。
///
/// ## 服务端只返回 active
///
/// `AgentsApi.listAgents` 走 `GET /api/agents`，服务端 `ListAgents` 已按
/// `filterActive` 过滤。已归档/已删除的 agent 不在列表里，故若用户曾把它设为
/// 默认值，卡片会用「（已失效）」那一项兜住（见 `_buildDefaultAgent`）。
final preferenceAgentOptionsProvider =
    FutureProvider<List<PreferenceAgentOption>>((ref) async {
      final agents = await ref.watch(loadAgentsProvider)();
      return [
        for (final a in agents) PreferenceAgentOption(id: a.id, name: a.name),
      ];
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

// ==================== 交付物侧边栏 ====================

/// 两个下载入口共用磁盘文件与下载记录，按账号隔离新下载。
final downloadedFileStoreProvider = Provider<DownloadedFileStore>((ref) {
  final userId = ref.watch(cachedUserIdProvider).value;
  return DownloadedFileStore(() async {
    if (userId == null || userId.isEmpty) throw StateError('尚未确认下载归属');
    final dir = await getApplicationSupportDirectory();
    return Directory(
      p.join(dir.path, 'downloads', base64Url.encode(utf8.encode(userId))),
    );
  });
});

/// 当前账号下载副本清单（包含索引外的落盘文件，供设置页核对占用）。
final loadDownloadedFilesProvider = Provider<LoadDownloadedFiles>((ref) {
  final store = ref.watch(downloadedFileStoreProvider);
  return store.inventory;
});

/// 清理当前账号选中的本机副本，并刷新对话面板的本地路径快照。
final deleteDownloadedFilesProvider = Provider<DeleteDownloadedFiles>((ref) {
  final store = ref.watch(downloadedFileStoreProvider);
  return (files) async {
    final selected = files.toSet();
    final result = await store.removeFiles(selected);
    for (final groupId in selected.map((file) => file.groupId).toSet()) {
      ref.invalidate(groupDeliverablesProvider(groupId));
      ref.invalidate(downloadedFilePathsProvider(groupId));
    }
    return result;
  };
});

/// 预加载本地路径，列表构建期间只查内存。
final downloadedFilePathsProvider = FutureProvider.autoDispose
    .family<Map<String, ({UfsFileEntry file, String path})>, String>((
      ref,
      groupId,
    ) async {
      final store = ref.watch(downloadedFileStoreProvider);
      final files = await store.merge(groupId, const []);
      final paths = <String, ({UfsFileEntry file, String path})>{};
      for (final file in files) {
        final path = await store.localPath(groupId, file);
        if (path != null) paths[file.id] = (file: file, path: path);
      }
      return paths;
    });

/// 拉取当前 group 的 workspace 交付物清单（UFS `/api/files` 分页汇总）。
///
/// ## 为什么分页拉全量而不是只拉一页
///
/// 侧边栏要展示完整的目录树与准确的计数。只拉第一页会让「reports 目录 12 个
/// 文件」变成「只看到 20 条里的那部分」，且目录聚合数会偏小——一个**看起来
/// 正常但错误**的结果。
///
/// ## 为什么按 `path_prefix` 而不是按 group 过滤
///
/// UFS 的 `path_prefix` 让服务端只返回该子树下的条目（对齐 webapp
/// `listGroupWorkspaceFiles`）。客户端过滤需要先拉全量（生产 workspace 实测
/// 5666 条），流量与延迟都不可接受。
///
/// ## 为什么是 autoDispose
///
/// 侧边栏只在一个对话页可见。`autoDispose` 让离开该 group 后释放缓存，
/// 避免长时间挂着每个打开过的 group 的清单。
final groupDeliverablesProvider = FutureProvider.autoDispose
    .family<List<UfsFileEntry>, String>((ref, groupId) async {
      if (groupId.isEmpty) return const [];
      final ufs = ref.watch(ufsApiProvider);
      final downloads = ref.watch(downloadedFileStoreProvider);

      try {
        const pageSize = 100;
        final all = <UfsFileEntry>[];
        var page = 1;
        // 上限防御：即使服务端 total 异常（例如恒大于已拉数），也不会无限循环。
        // 单 group 的交付物远超 100 页（1 万条）在现实中不存在，触顶即停并记日志。
        const maxPages = 100;
        while (page <= maxPages) {
          final res = await ufs.listFiles(
            pathPrefix: '$workspaceGroupsPrefix$groupId',
            includeDeleted: true,
            page: page,
            pageSize: pageSize,
          );
          all.addAll(res.items);
          if (!res.hasMore(page: page, pageSize: pageSize)) break;
          page++;
        }
        if (page > maxPages) {
          SpbLog.warn('交付物分页达到上限，可能未拉全', {
            'group': groupId,
            'pages': maxPages,
            'count': all.length,
          });
        }
        return await downloads.merge(groupId, all);
      } on Object catch (e) {
        final local = await downloads.merge(groupId, const []);
        if (local.isEmpty) rethrow;
        SpbLog.warn('交付物清单暂不可用，显示本地下载', {'error': '$e'});
        return local;
      }
    });

/// 下载交付物并持久化记录；显式下载仍可取得远端最新内容。
/// 时间线与面板统一写入账号下载目录，保留 `{groupId}/<相对路径>`。
final downloadDeliverableProvider = Provider<DownloadDeliverable>((ref) {
  return (UfsFileEntry file) async {
    final rel = workspaceRelativePath(file.path);
    if (rel == null || file.id.isEmpty || file.isDirectory || file.isDeleted) {
      throw ArgumentError('无效的交付物下载路径');
    }
    final groupId = rel.split('/').first;
    final store = ref.read(downloadedFileStoreProvider);
    final res = await ref.read(ufsApiProvider).downloadStream(file.id);
    if (res.notModified) return '';
    final path = await store.saveStream(
      groupId,
      file,
      res.bytes,
      etag: res.etag,
    );
    ref.invalidate(groupDeliverablesProvider(groupId));
    ref.invalidate(downloadedFilePathsProvider(groupId));
    return path;
  };
});

/// 用系统默认程序打开已下载的交付物。
///
/// 入参是**绝对路径**（由 [resolveLocalDeliverableProvider] 或面板的下载记录
/// 产出），本 Provider 只负责把它交给平台层。
final openDeliverableProvider = Provider<OpenLocalDeliverable>((ref) {
  return (String path) => ref.read(desktopCapabilitiesProvider).openFile(path);
});

/// 在系统文件管理器中定位已下载的交付物。
final revealDeliverableProvider = Provider<RevealLocalDeliverable>((ref) {
  return (String path) =>
      ref.read(desktopCapabilitiesProvider).revealPath(path);
});

/// 交付物同步的本地索引快照（打开 / 定位用）。
///
/// ## 为什么同时装 workspace 与单 group 两种状态
///
/// 用户选过的同步范围决定了本地落盘布局（见 `DeliverableSyncLayout`）：
///
/// | 范围 | 状态键 | 相对路径 |
/// |---|---|---|
/// | 全部 / 选中若干 | `__workspace__` | `{gid}/reports/a.md` |
/// | 单个 group | `groupId` | `reports/a.md` |
///
/// 两种都是合法配置（后者只能程序化产出，见 `SyncScopeConfig.toScope`），
/// 而**查询时无法从库里反推**用户当时用的是哪种。故两种都查：命中哪个用哪个。
/// 两者都查不到 → 该文件确实没同步过。
///
/// ## 为什么把 root 与状态装在一起
///
/// 它们是同一个问题的两半（「文件在哪」+「本地有哪些文件」）。分开两个
/// provider 会让调用方必须同时等两者就绪，且容易出现「用新状态配旧目录」的
/// 错配（那会指向一个不存在的位置）。
class DeliverableLocalIndex {
  const DeliverableLocalIndex({
    required this.localRoot,
    required this.workspace,
    required this.singleGroup,
  });

  /// 用户选的同步目录；null/空 = 尚未选过，此时不可能有已同步文件。
  final String? localRoot;

  /// `__workspace__` 状态键下的状态。
  final SyncState workspace;

  /// `groupId` 状态键下的状态（单 group 范围）。
  final SyncState singleGroup;

  bool get hasRoot => localRoot != null && localRoot!.trim().isNotEmpty;

  /// 「尚未配置同步目录」的空索引。
  static const none = DeliverableLocalIndex(
    localRoot: null,
    workspace: SyncState.empty,
    singleGroup: SyncState.empty,
  );

  /// 该 UFS 路径在同步目录内的**相对**路径；未同步返回 null。
  ///
  /// 先试 workspace 布局再试单 group 布局（见类文档）。两种布局的相对路径
  /// 形态不同（一个带 `{gid}/`、一个不带），不会互相误命中。
  String? relativePathOf(String groupId, String ufsPath) =>
      resolveLocalDeliverablePath(workspace, groupId, ufsPath) ??
      resolveLocalDeliverablePath(
        singleGroup,
        groupId,
        ufsPath,
        layout: DeliverableSyncLayout.singleGroup,
      );
}

/// 读取交付物同步索引（供 [resolveLocalDeliverableProvider] 与页面 watch）。
///
/// `autoDispose.family(groupId)`：只有打开侧边栏的对话页会读它，且只需当前
/// group 的状态。离开该 group 后释放，不把每个访问过的 group 的状态挂在内存。
final deliverableLocalIndexProvider = FutureProvider.autoDispose
    .family<DeliverableLocalIndex, String>((ref, groupId) async {
      final store = ref.watch(syncStateStoreProvider);
      final root = await store.boundLocalRoot();
      if (root == null || root.trim().isEmpty) {
        return DeliverableLocalIndex.none;
      }
      // 两个键各查一次。不合并成一次全表扫描：DriftSyncStateStore 的公开
      // 接口只有按 key 读，且这里最多两次查询（状态表按 state_key 有索引）。
      final workspace = await store.load(workspaceStateKey);
      final single = await store.load(groupId);
      return DeliverableLocalIndex(
        localRoot: root,
        workspace: workspace,
        singleGroup: single,
      );
    });

// ==================== 对话列表卡片的本地交付物统计 ====================
//
// `GroupListPage.groupFileSummary` 的数据源：把同步状态库的记录按 group
// 聚合成「N 个文件 · 体积 · 同步时间」。纯逻辑在 domain（`groupFileSummaryOf`），
// 这里只做「读库 + 缓存快照」。

/// 全部 group 的本地交付物统计快照（groupId → 统计）。
///
/// ## 为什么是**一次性快照**而不是 family(groupId)
///
/// 列表页一次渲染几十个 group。若每行一个 `family(groupId)` 查询，就会变成
/// 「每行两次 SELECT」× 几十行——而两个状态键的读取本来就是整键加载
/// （`load(stateKey)` 返回全部记录），一次读完再在内存里按 group 分组，
/// 成本从 O(2N) 次查询降到 O(2) 次。
///
/// ## 为什么返回空 Map 而不是让页面判 null
///
/// 页面逐行查 Map：查不到 = 不显示文件条。空 Map 与「未加载完」在页面上
/// 都是「不显示」，无需区分——加载完成后页面重建，文件条自然出现。
final groupFileSummariesProvider =
    FutureProvider<Map<String, GroupFileSummary>>((ref) async {
      final store = ref.watch(syncStateStoreProvider);
      // 两个键各读一次（同 `deliverableLocalIndexProvider` 的策略）：
      // workspace 布局记录带 `{gid}/` 前缀，单 group 布局的记录键就是 groupId
      // 本身。目录未绑定时状态表必然为空（绑定与状态清空在同一事务里，
      // 见 `DriftSyncStateStore.bindLocalRoot`），读出来就是空状态，无需特判。
      final workspace = await store.load(workspaceStateKey);
      // 单 group 布局的状态键 = groupId 本身，无法枚举（没有「列出全部键」的
      // 接口）。但定向同步与全量同步写的是**同一个** workspace 键（见
      // `SyncSingleGroupScope` 共用 [workspaceStateKey] 的设计），单 group 键
      // 只能由程序化配置产出（`SyncScopeConfig.toScope` 的注释），列表场景
      // 暂不覆盖它——文件条在那种配置下不显示，属可接受降级。
      return groupFileSummariesFromStates(workspaceState: workspace);
    }, name: 'groupFileSummaries');

/// 把 workspace 键的记录聚合成逐 group 统计（供上方 provider；独立函数便于单测）。
Map<String, GroupFileSummary> groupFileSummariesFromStates({
  required SyncState workspaceState,
}) {
  // 按 groupId 归并：workspace 布局的记录带 `{gid}/` 前缀，首段即 groupId。
  // 首段不是合法 groupId 形状的行（防御）也交给聚合函数——它会按空/非法
  // group id 的路径返回 null，自然丢弃。
  final byGroup = <String, List<MapEntry<String, SyncedFile>>>{};
  workspaceState.files.forEach((relPath, file) {
    final slash = relPath.indexOf('/');
    if (slash <= 0) return;
    byGroup
        .putIfAbsent(relPath.substring(0, slash), () => [])
        .add(MapEntry(relPath.substring(slash + 1), file));
  });

  final out = <String, GroupFileSummary>{};
  byGroup.forEach((groupId, entries) {
    final s = groupFileSummaryOf(
      groupId: groupId,
      workspaceState: SyncState(
        files: {for (final e in entries) e.key: e.value},
      ),
    );
    if (s != null) out[groupId] = s;
  });
  return out;
}

/// 查询某个交付物在**同步目录**里的本地绝对路径（未同步返回 null）。
///
/// 装配给 `GroupDeliverablesPanel.resolveLocalPath`。
///
/// ## 为什么是同步回调（不返回 Future）
///
/// 面板在 `build` 期间对每个可见文件调用它，以决定「打开 / 定位」是否可用。
/// 若它返回 Future，面板就得为每一行维护一个「正在查询」的中间态（或先全部
/// 渲染成不可用再逐行点亮），徒增复杂度与闪烁。故这里用 `ref.watch` 读**已
/// 加载好**的快照：状态变化时页面自然重建（见 [_ChatPage] 对 index 的 watch）。
///
/// ## 为什么要校验文件真的在磁盘上
///
/// 索引记录的是「**曾经**同步过」。用户可能手动删掉了同步目录里的文件（或
/// 换了目录后状态未清）。若不做校验，面板会把「打开」置为可用，点下去却报
/// 「无法打开文件」——比一开始就禁用更让人困惑。
///
/// `existsSync` 只对可见行执行（几十个），代价可忽略；换来的是「能点就一定能
/// 打开」这条确定性。
///
/// 索引**未加载完**（`value` 为 null）时一律返回 null（视为未同步）：宁可先
/// 显示为不可用，也不要短暂指向一个可能不存在的路径。加载完成后页面重建，
/// 可用状态自然出现。
final resolveLocalDeliverableProvider = Provider.autoDispose
    .family<ResolveLocalDeliverable, String>((ref, groupId) {
      final index = ref.watch(deliverableLocalIndexProvider(groupId)).value;
      final downloads = ref.watch(downloadedFilePathsProvider(groupId)).value;
      return (UfsFileEntry file) {
        if (index != null && index.hasRoot) {
          final rel = index.relativePathOf(groupId, file.path);
          if (rel != null) {
            final path = p.join(index.localRoot!, rel);
            if (File(path).existsSync()) return path;
          }
        }
        final downloaded = downloads?[file.id];
        if (downloaded == null ||
            !downloadedFileMatchesVersion(downloaded.file, file)) {
          return null;
        }
        return downloaded.path;
      };
    });

// ==================== 小程序工作台（miniapp BFF）====================
//
// 两端共用同一组端点（`/chat/miniapp/*` 是 PartyB API 的投影层，见
// `internal/server/miniapp.go`），故装配与移动端同构——实现细节与理由见
// 移动端 `providers.dart` 的同名 provider。
//
// 页面全部依赖注入（见 `miniapp.dart` 的说明），故这里只做「把 MiniappApi
// 的方法绑成页面要的回调」，不含业务规则。

/// 小程序 BFF 客户端。
///
/// 与 [chatApiProvider] 共用同一个 [dioProvider]（同一 baseUrl + 同一认证
/// 拦截器），只是端点前缀不同（`/chat/miniapp/*` 也在 PartyB API 下）。
final miniappApiProvider = Provider<MiniappApi>((ref) {
  return MiniappApi(ref.watch(dioProvider));
});

/// 工作列表（供 [WorksPage] 注入）。
final loadMiniappWorksProvider = Provider<LoadMiniappWorks>((ref) {
  final api = ref.watch(miniappApiProvider);
  return ({String status = 'active', int? cursor}) =>
      api.listWorks(status: status, cursor: cursor);
});

/// 新建工作（供 [WorksPage] 注入）。
///
/// ## 为什么不传 templateId / goal
///
/// 服务端两者都是可选的（`internal/server/miniapp.go` 的 `createWork`：`goal`
/// 留空写 NULL，`template_id` 直接进 metadata，均无 `binding:"required"`）。
/// Taro 参考实现也是 `client.createWork({})`。传空参即建一个空工作，标题由
/// 服务端置占位符「新会话」，首轮后 Title Gate 生成语义标题。
///
/// 返回值是 `workId`（= group id），供调用方导航到详情。
final createMiniappWorkProvider = Provider<CreateMiniappWork>((ref) {
  final api = ref.watch(miniappApiProvider);
  return () async {
    final result = await api.createWork();
    return result.workId;
  };
});

/// 上传附件到指定工作（供 [WorkDetailPage] 注入）。
///
/// 用 `family` 把 workId 变成必填参数：与其余 miniapp 注入点同一约定，避免
/// 出现 `/works//files` 这种语义不明的 404。
///
/// ## 为什么丢弃返回的 artifact
///
/// 页面在上传后统一 `_reload()`（见 `UploadWorkFile` 的说明）：服务端重新
/// 投影的产物列表才是权威口径，本地拼一个可能与事件投影的 id 口径不一致。
final uploadMiniappFileProvider = Provider.family<UploadWorkFile, String>((
  ref,
  workId,
) {
  final api = ref.watch(miniappApiProvider);
  return ({required String filename, required List<int> bytes}) async {
    await api.uploadFile(workId, bytes: bytes, filename: filename);
  };
});

/// 工作详情（供 [WorkDetailPage] 注入）。
///
/// 用 `family` 把 workId 变成必填参数——workId 未就绪在类型上无法表达，
/// 避免出现 `/works//` 这种语义不明的 404（与 issue #2 同源的陷阱）。
final loadMiniappWorkDetailProvider = Provider.family<LoadWorkDetail, String>((
  ref,
  workId,
) {
  final api = ref.watch(miniappApiProvider);
  return () => api.getWork(workId);
});

/// 工作事件。
///
/// ⚠️ 返回的是 `MiniappWorkEvent`（数据库原始行），**不是** `ChatEvent`——
/// 用 `ChatEvent.fromJson` 解析会抛 `FormatException`（键名是 `id` 不是
/// `eventId`）。详见该类文档。
final loadMiniappWorkEventsProvider = Provider.family<LoadWorkEvents, String>((
  ref,
  workId,
) {
  final api = ref.watch(miniappApiProvider);
  return () => api.workEvents(workId);
});

/// 产物列表。
final loadMiniappArtifactsProvider = Provider.family<LoadWorkArtifacts, String>(
  (ref, workId) {
    final api = ref.watch(miniappApiProvider);
    return () => api.listArtifacts(workId);
  },
);

/// 下载产物字节。
final downloadMiniappArtifactProvider =
    Provider.family<DownloadArtifact, String>((ref, workId) {
      final api = ref.watch(miniappApiProvider);
      return (artifactId) => api.downloadArtifact(workId, artifactId);
    });

/// 保存下载到的字节到应用沙箱，返回落地路径。
///
/// ## 为什么写入 `deliverables/miniapp/`
///
/// 与交付物同步的目录（`syncLocalRootProvider` 的 `deliverables/`）分开：
/// 同步目录的内容由同步游标管理（会被清理计划删除），而这里是用户**主动**
/// 下载的产物——混在一起会让清理把用户手动下载的文件也删掉。
final saveMiniappArtifactProvider = Provider<SaveArtifactBytes>((ref) {
  return (String filename, List<int> bytes) async {
    final dir = await getApplicationSupportDirectory();
    final target = Directory(p.join(dir.path, 'deliverables', 'miniapp'));
    if (!await target.exists()) {
      await target.create(recursive: true);
    }
    // 只取 basename：服务端的 name 可能是路径（事件投影取的是 basename，
    // 但上传来源的 entry.Name 不保证），拼进来会造成路径穿越。
    final safeName = p.basename(filename.isEmpty ? 'artifact' : filename);
    final file = File(p.join(target.path, safeName));
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  };
});

/// 发送工作消息。
final sendMiniappMessageProvider = Provider.family<SendWorkMessage, String>((
  ref,
  workId,
) {
  final api = ref.watch(miniappApiProvider);
  return (input) => api.sendMessage(workId, input: input);
});

/// 完成工作。
final completeMiniappWorkProvider = Provider.family<CompleteWork, String>((
  ref,
  workId,
) {
  final api = ref.watch(miniappApiProvider);
  return () => api.completeWork(workId);
});

/// 停止工作。
final stopMiniappWorkProvider = Provider.family<StopWork, String>((
  ref,
  workId,
) {
  final api = ref.watch(miniappApiProvider);
  return () => api.stopWork(workId);
});

/// 解决确认卡（**不带** group_id 的路径，与 webapp 那套不同）。
final resolveMiniappConfirmationProvider = Provider<ResolveMiniappConfirmation>(
  (ref) {
    final api = ref.watch(miniappApiProvider);
    return (confirmationId, action) =>
        api.resolveConfirmation(confirmationId, action: action);
  },
);
