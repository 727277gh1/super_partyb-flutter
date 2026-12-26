import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import '../auth_deeplink.dart';
import '../qr_scanner.dart';
import '../wechat_open_sdk.dart';
import 'biometric_providers.dart';
import 'notification_providers.dart';
import 'session_providers.dart';
import 'session_state_providers.dart';
import 'storage_providers.dart';
import 'voice_intent_providers.dart';

// ==================== 认证 ====================

/// 发起登录的动作。
///
/// 打开系统浏览器走 IdP 授权码流程（自定义 scheme 回跳），实现见
/// `auth_deeplink.dart` 的 [mobileSignIn]。
///
/// ⚠️ **当前无法闭环**：IdP 未注册 `partyb://oidc/callback`
/// （授权端点直接 400），且该 client 非 public client（无 client_secret
/// 换不到 token）。两者都需在 IdP 侧新增一个移动端 public client，属跨仓库
/// 的生产配置变更。本实现已按目标形态写好，服务端就绪后即可工作；
/// 详见 `docs/mobile-oidc-deeplink.md`。
final signInActionProvider = Provider<Future<String?> Function()>((ref) {
  final config = ref.watch(oidcConfigProvider);
  final store = ref.watch(pendingAuthStoreProvider);
  return () => mobileSignIn(
    config: config,
    store: store,
    launch: (url) => launchUrl(url, mode: LaunchMode.externalApplication),
  );
});

/// 待验证登录请求（`state` + PKCE verifier）的存放处。
///
/// 用**加密持久化**实现：授权流程把用户带到外部浏览器，应用可能在此期间被
/// 系统回收（Android 低内存常见）。内存实现在重启后丢失 state/verifier，
/// 回调会因「没有进行中的登录」被拒——表现为「登录成功回到应用但什么也没
/// 发生」。见 `SecurePendingAuthStore` 与 `docs/mobile-oidc-deeplink.md` §3.1。
/// 测试可 override 为 [InMemoryPendingAuthStore]（不触平台通道）。
final pendingAuthStoreProvider = Provider<PendingAuthRequestStore>((ref) {
  return SecurePendingAuthStore();
});

/// OIDC 回调接收器（监听自定义 scheme 回跳并把 code 换成会话）。
///
/// 在 `main.dart` 启动时调 `start()`。它把收到的 code 交给
/// `OidcClient.exchangeCode` 换成 token、写入安全存储，然后把认证状态推进到
/// 已登录。
final authDeepLinkReceiverProvider = Provider<AuthDeepLinkReceiver>((ref) {
  final receiver = AuthDeepLinkReceiver(
    source: ref.watch(deepLinkSourceProvider),
    pendingState: ref.read(pendingAuthStoreProvider).consume,
    onCode: ref.watch(oidcCallbackHandlerProvider),
    onError: (message) {
      // 把失败原因显示在登录页（它 watch 的就是 authStateProvider）。
      ref.read(authStateProvider.notifier).markUnauthenticated(message);
    },
    // App 扫码登录深链 → 投递 scene，由根组件的监听器导航到确认页。
    onQrLoginScene: (scene) =>
        ref.read(qrLoginSceneProvider.notifier).set(scene),
    // 语音输入快捷方式（长按应用图标 / 未来的小组件）→ 由根组件开麦录指令。
    onVoiceCommand: () =>
        ref.read(voiceCommandRequestProvider.notifier).request(),
  );
  ref.onDispose(receiver.dispose);
  return receiver;
});

/// 把授权码换成会话的处理函数（**移动端登录的落盘点**）。
///
/// 返回失败原因（null 表示成功）。
typedef OidcCallbackHandler = Future<String?> Function(
  String code,
  PkcePair pkce,
);

/// 登录落盘的处理函数。
///
/// ## 为什么抽成一个 provider
///
/// 它原先内联在 `authDeepLinkReceiverProvider` 的 `onCode` 闭包里，于是
/// 这段代码**只能**从 `main.dart`（调 `receiver.start()`）或 widget 树走
/// 全链路才能触达——而 `main.dart` 不在测试树中，它实际是零覆盖的。
/// 「落盘的 Bearer 取错了字段」这个缺陷就活在那个空档里。
///
/// 抽成 provider 后可以 `container.read(oidcCallbackHandlerProvider)` 直接调，
/// 回归防线见 `test/router_chat_test.dart`。
final oidcCallbackHandlerProvider = Provider<OidcCallbackHandler>((ref) {
  return (code, pkce) async {
    try {
      final tokens = await ref
          .read(oidcClientProvider)
          .exchangeCode(code: code, pkce: pkce);
      // ⚠️ 用 `fromOidcTokens` 而非手写映射：落盘的必须是 **id_token**
      // （网关只验 RS256 JWT，不认 `ory_at_…` 不透明串），见
      // `OidcTokens.bearerToken`。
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

/// 深链来源（生产为 `app_links` 插件；测试可覆盖）。
final deepLinkSourceProvider = Provider<DeepLinkSource>((ref) {
  return AppLinksDeepLinkSource();
});

/// 认证状态（登录页与路由守卫共享）。
final authStateProvider = NotifierProvider<AuthStateNotifier, AuthState>(
  AuthStateNotifier.new,
);

/// 扫码登录 API 客户端（直连 IdP，不走网关）。
///
/// 端点由 issuer 推导（`{issuer}/api/v1/qr-login/sessions`），不硬编码域名。
/// tokenProvider 复用会话管理器：确认动作需要 IdP access token 作为 Bearer。
final qrLoginClientProvider = Provider<QrLoginClient>((ref) {
  final config = ref.watch(oidcConfigProvider);
  final manager = ref.watch(sessionManagerProvider);
  return QrLoginClient(
    issuer: Uri.parse(config.issuer),
    tokenProvider: manager.currentAccessToken,
  );
});

/// 等待处理的扫码登录 scene（由深链接收器写入）。
///
/// ## 为什么经一个 provider 中转，而不是直接导航
///
/// 深链接收器在 `main.dart` 里、`GoRouter` 还没建——它拿不到 router。
/// 把它写成「接收器只投递事实、根 build 负责导航」后：
/// - 导航只在一个地方发生（`app.dart`），不会两处抢路由；
/// - 冷启动与运行中两条路径走同一段代码（区别只在谁先触发 rebuild）。
final qrLoginSceneProvider = NotifierProvider<QrLoginSceneNotifier, String?>(
  QrLoginSceneNotifier.new,
);

class QrLoginSceneNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// 投递一个待处理的 scene。
  ///
  /// **不做同值去重**：消费方（`app.dart`）导航后立刻 `consume()`，所以同一
  /// 条深链被点第二次时状态确实发生了变化，必须能再次触发导航。去重会让
  /// 「用户先关掉确认页、再点一次链接」毫无反应。
  void set(String scene) => state = scene;

  /// 取走并清空（导航完成后调用，避免返回时又被弹回确认页）。
  void consume() => state = null;
}

/// 保存「生物识别解锁」开关。
///
/// 写完 `invalidate` 偏好 provider：`AuthStateNotifier` 在
/// `ref.listen(biometricLockEnabledProvider)` 里缓存这份值，用来判断「回到
/// 前台要不要重新上锁」。不 invalidate 的话，用户刚在设置页关掉开关，切一次
/// 后台回来仍会被要求解锁——那会让人以为设置没生效。
final saveBiometricLockEnabledProvider = Provider<Future<void> Function(bool)>((
  ref,
) {
  return (enabled) async {
    await ref
        .read(preferencesStoreProvider)
        .setBool(BiometricLockPolicy.preferenceKey, value: enabled);
    // 同步更新缓存：`_onFocusChanged` 必须**同步**判断要不要上锁（异步读库
    // 会晚一帧，内容先闪一下再被挡住），故这里直接把值推进 notifier。
    ref.read(authStateProvider.notifier).setLockEnabled(enabled);
    // 让设置页下次读到新值（它会 `read(...future)`，不 invalidate 会拿到旧值）。
    ref.invalidate(biometricLockEnabledProvider);
  };
});

/// 认证状态控制器（与桌面端同构，见桌面 `providers.dart` 的详细说明）。
class AuthStateNotifier extends Notifier<AuthState> {
  /// 「生物识别解锁」偏好（缓存一份，供前台回切时同步判断）。
  ///
  /// 刻意不在回切时 `await` 读库：那时判断必须**同步**得出结果（晚一帧再上锁
  /// 会让内容闪一下），而读偏好是异步的。故监听偏好 provider，把最新值缓存在
  /// 这里，`_onFocusChanged` 只用缓存。
  bool _lockEnabled = BiometricLockPolicy.enabledByDefault;

  /// 上次进入后台的时刻（null = 当前在前台）。
  DateTime? _backgroundedAt;

  @override
  AuthState build() {
    // 回前台重新上锁（issue #94）。挂在 `windowFocusedProvider` 而非直接
    // `WidgetsBindingObserver`：本 Provider 不该关心平台生命周期细节，而
    // 「是否在前台」已经被通知模块归一过一次（见 `_LifecycleFocusObserver`）。
    ref.listen(
      windowFocusedProvider,
      (previous, next) => _onFocusChanged(next),
    );
    unawaited(_bootstrap());
    return AuthState.unknown;
  }

  /// 启动判定：先看要不要上锁，再决定是否恢复会话。
  ///
  /// ## 为什么不能直接 `restore()`
  ///
  /// `restore()` 会拿 `currentAccessToken()`——它在 token 过期时会**触发网络
  /// 刷新**。门禁要挡的正是「拿到手机的人」，若先换了新 token 再挡，凭证已经
  /// 在刷新链路里用掉了。故先用 `TokenStore.read()` 只读本地判断「有没有凭证」
  /// （不发请求），有才上锁。
  Future<void> _bootstrap() async {
    StoredTokens? stored;
    try {
      stored = await ref.read(tokenStoreProvider).read();
    } on SpbError catch (e) {
      // 安全存储读不出来：按未登录处理，并让用户看到原因（而不是白屏）。
      SpbLog.warn('读取本地凭证失败', {'error': e.toString()});
      if (ref.mounted) state = AuthState.failed(e.message);
      return;
    }
    // 启动判定是**异步**的，期间容器可能已被释放（widget 测试里很常见：
    // 断言完就 dispose）。此后再 `ref.read` / 写 `state` 会抛
    // 「Cannot use the Ref ... after it has been disposed」，而这条异常没有任何
    // 调用方能接到（它挂在 `unawaited` 的 future 上）。
    if (!ref.mounted) return;
    if (stored == null) {
      // 只在「还没判定」时写入：启动判定与深链回调 / 登录动作是并发的，
      // 回调可能已经先把状态推进到已登录（那条路径上 token 是刚落盘的，
      // 本方法读到的是「落盘之前」的快照）。无条件覆盖会把刚登录的用户
      // 踢回登录页——与 `signIn()` 里「别把已登录改回未判定」同一条防线。
      if (state.status == AuthStatus.unknown) {
        state = AuthState.unauthenticated;
      }
      return;
    }
    final needGate = await _gateRequired();
    if (!ref.mounted) return;
    if (needGate) {
      if (state.status == AuthStatus.unknown) state = AuthState.locked;
      return;
    }
    await restore();
  }

  /// 现在是否需要先过本机门禁。
  ///
  /// 三个条件：用户开着开关、设备能验证、当前确实有已登录用户。第三点在
  /// 调用方判过（有凭证），此处只判前两条。
  Future<bool> _gateRequired() async {
    bool enabled;
    try {
      enabled = await ref.read(biometricLockEnabledProvider.future);
    } catch (e) {
      // 偏好读不出来 → 不上锁。门禁读不到就锁死会把用户永久挡在门外，
      // 而「漏锁一次」的代价远小于「用不了应用」。
      SpbLog.warn('读取生物识别解锁偏好失败', {'error': e.toString()});
      return false;
    }
    if (!ref.mounted) return false;
    _lockEnabled = enabled;
    if (!enabled) return false;
    final availability = await ref.read(biometricGateProvider).availability();
    if (!ref.mounted) return false;
    if (availability != BiometricAvailability.available) {
      // 开关开着但设备现在不可用（删了指纹、换了设备、插件缺失）：
      // 放行到登录态并记日志。不能把人锁在外面，也不能假装验证过。
      SpbLog.warn('已开启生物识别解锁，但本机验证不可用', {'availability': availability.name});
      return false;
    }
    return true;
  }

  /// 前台/后台切换。
  void _onFocusChanged(bool focused) {
    if (!focused) {
      _backgroundedAt ??= DateTime.now();
      return;
    }
    final since = _backgroundedAt;
    _backgroundedAt = null;
    if (since == null) return;
    final policy = ref.read(biometricLockPolicyProvider);
    if (!shouldLockOnResume(
      enabled: _lockEnabled,
      // 只锁「已登录」：未判定 / 未登录时本来就看不到内容；正在走 OIDC 回调
      // （`unknown`）时也不该被一道验证框打断。
      authenticated: state.isAuthenticated,
      backgrounded: DateTime.now().difference(since),
      gracePeriod: policy.gracePeriod,
    )) {
      return;
    }
    lock();
  }

  /// 更新「生物识别解锁」缓存（设置页保存后由
  /// [saveBiometricLockEnabledProvider] 推进来）。
  ///
  /// ## 为什么不用 `ref.listen(biometricLockEnabledProvider)`
  ///
  /// `ref.listen` 会**立刻挂载**偏好 provider（Riverpod 3 的行为），于是每次
  /// 构造认证状态都要开一次 drift 库——测试里必抛、真机上是白付一次 I/O。
  /// 改由写入方显式推送：只有一个写入点，不需要订阅。
  void setLockEnabled(bool enabled) => _lockEnabled = enabled;

  /// 立刻上锁（冷启动门禁与回前台门禁共用）。
  void lock() {
    if (!state.isAuthenticated) return;
    state = AuthState.locked;
  }

  /// 过本机门禁（锁屏页调用）。
  ///
  /// ## 只在成功时恢复会话
  ///
  /// 失败返回原因，**不**在这里清凭证：清凭证应当由用户在锁屏页明确选择
  /// 「改用登录」（`signOut()`）。自动清掉会在「指纹传感器临时不可用」这类
  /// 场景下把用户刚登录的会话销毁——代价远大于多显示一次锁屏页。
  ///
  /// `lockedOut` / `unavailable` 交给页面处理：锁屏页据此隐藏「解锁」按钮、
  /// 只留「重新登录」，这就是 issue #94 说的「失败次数上限后强制走完整登录」，
  /// 但把最终决定权留给用户。
  Future<BiometricAuthOutcome> unlock() async {
    if (!state.isLocked) return BiometricAuthOutcome.success;
    final policy = ref.read(biometricLockPolicyProvider);
    final outcome = await ref
        .read(biometricGateProvider)
        .authenticate(
          reason: '解锁 Super PartyB',
          allowDeviceCredential: policy.allowDeviceCredential,
        );
    if (outcome == BiometricAuthOutcome.success) {
      // 复用 restore：它会真实读回 token（顺带处理过期刷新），避免造出
      // 「界面已登录、请求全 401」的假状态。
      await restore();
      // restore 失败（凭证其实已失效）时它会置为未登录 / 失败态，
      // 路由守卫会把人送到登录页——这里不再覆盖它。
    }
    return outcome;
  }

  /// 从安全存储恢复登录态。
  Future<void> restore() async {
    final manager = ref.read(sessionManagerProvider);
    try {
      final token = await manager.currentAccessToken();
      if (!ref.mounted) return;
      if (token == null) {
        final leftover = await ref.read(tokenStoreProvider).read();
        if (!ref.mounted) return;
        if (leftover != null) await manager.logout();
        state = AuthState.unauthenticated;
        return;
      }
      signedIn();
    } on SpbError catch (e) {
      SpbLog.warn('恢复登录态失败', {'error': e.toString()});
      if (!ref.mounted) return;
      state = AuthState.failed(e.message);
    }
  }

  /// 发起登录。返回失败原因（null 表示已成功发起）。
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
    // ## 为什么**不能**无条件写 `unknown`（与桌面端同一条回归防线）
    //
    // 移动端的真实流程是「只发起 → 等深链回调」，返回时确实该是 unknown；
    // 但回调接收器（`authDeepLinkReceiverProvider` 的 `onCode`）可能在
    // 本方法返回**之前**就已完成并调了 [signedIn]。若无条件写 `unknown`，
    // 刚拿到的已登录会被盖掉，而守卫在 unknown 时**不重定向**（那是启动期的
    // 正常态），于是用户永远停在 `/login`。
    //
    // 判据不是「谁先谁后」，而是「**别把已登录改回未判定**」——`unknown`
    // 的语义是「还不知道」，已经知道的事不该被它覆盖。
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

  /// 粘贴导入已有会话（IdP 未注册 public client 时的降级路径）。
  ///
  /// 与桌面端 `AuthStateNotifier.importSession` 同构：解析 → 落盘 →
  /// 复用 [restore] 验证。为什么必须复用 restore：直接置位会造出「界面已登录、
  /// 请求全 401」的假状态；restore 会真实读回 token（顺带处理过期刷新），
  /// 复用还避免新增状态机分支。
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
      // 安全存储写失败：不能假装成功，否则状态会变成「已登录」而凭证其实没落盘。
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

  /// 微信一键登录（App 内唤起小程序）。
  ///
  /// 与 [signIn] 的区别：这条路**当场**就能完成（拿到授权码 → 换 token），
  /// 不依赖深链回跳，所以成功时直接把状态推进到已登录；失败则把原因写进
  /// state（登录页展示）。
  /// [onShortCode] 由登录页提供：唤起通道运行期不可用时，编排层改发 6 位码，
  /// 通过它交给页面展示（见 `miniprogram_signin.dart` 的「第三条通道」）。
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

  /// 邮箱 magic link 登录。
  ///
  /// 与 [signIn] 的区别：整条流程（发信 → 等确认 → 兑换）都在本方法内完成，
  /// 不依赖深链回跳；成功时落盘点已调 [signedIn]。
  ///
  /// [onSent] 在**邮件受理成功**后触发，供登录页切换「已发送，请查收」文案。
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
    // 落盘点（oidcCallbackHandlerProvider）内部已调 signedIn()；这里只在
    // 「没被推进」时兜底，避免把已登录覆盖成未知态。
    if (!state.isAuthenticated) state = AuthState.unauthenticated;
    return null;
  }

  /// 标记会话失效（如收到 [AuthError]）。**不清凭证**。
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

/// 小程序扫码登录客户端（App 内「微信一键」）。
///
/// 端点由 issuer 推导（`{issuer}/api/v1/bindings/mini-program`），不硬编码域名。
final miniProgramLoginClientProvider = Provider<MiniProgramLoginClient>((ref) {
  final config = ref.watch(oidcConfigProvider);
  return MiniProgramLoginClient(
    issuer: Uri.parse(config.issuer),
    clientId: config.clientId,
    redirectUri: config.redirectUri,
  );
});

/// 微信小程序唤起器（OpenSDK）。
///
/// 未注入 dart-define（`SPB_WECHAT_OPEN_APP_ID` /
/// `SPB_WECHAT_MINIPROGRAM_USERNAME`）时返回空实现——登录页据此判断这条通道
/// 是否可用，而不是让用户点了才发现没配。
final wechatMiniProgramLauncherProvider = Provider<WeChatMiniProgramLauncher>(
  (ref) => createWeChatMiniProgramLauncher(),
);

/// 相机扫码能力（登录页的「扫一扫」）。
///
/// 移动端拿到 `mobile_scanner` 的实现，桌面端是空实现（登录页据此不渲染
/// 入口，见 `QrScanner.isSupported`）。测试里可覆盖成假实现，登录页的
/// `onScanQr` 因此不必真的去碰相机。
final qrScannerProvider = Provider<QrScanner>((ref) => createQrScanner());

/// 「微信一键登录」动作。
///
/// 编排在 `miniprogram_signin.dart`：唤起小程序 → 轮询 → 兑换授权码 →
/// 交给与深链回调同一个落盘点（`oidcCallbackHandlerProvider`）。
final wechatSignInActionProvider =
    Provider<
      Future<String?> Function([
        void Function(MiniProgramShortCode code)? onShortCode,
      ])
    >((ref) {
      final launcher = ref.read(wechatMiniProgramLauncherProvider);
      return ([onShortCode]) => miniProgramSignIn(
        client: ref.read(miniProgramLoginClientProvider),
        store: ref.read(pendingAuthStoreProvider),
        launch: (url) => launchUrl(url, mode: LaunchMode.externalApplication),
        // 优先 OpenSDK：个人主体小程序的 scheme 通道不可用（85407），
        // OpenSDK 是客户端调用、不受该限制。不可用时自动退回 URL Scheme。
        launchViaSdk: launcher.isConfigured ? launcher.launchLogin : null,
        // 两条唤起通道都不可用时改发 6 位码（个人主体小程序的现实路径）。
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

/// 反向登录码的**兑换前预览**：这个码属于哪个账号（」不消费码）。
///
/// 兑换不可逆（码单次消费），而这条路径能被社工利用（码=凭据），所以登录页
/// 必须先拿到账号名弹「将登录为 …」。不在这里直接弹框：弹框需要 BuildContext，
/// 由页面负责（见 `LoginPage.onHandoffPreview`）。
///
/// 返回 `error` 非空表示预览本身失败（码不存在/过期/限流）——此时不该继续兑换。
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

/// 邮箱 magic link 客户端。
///
/// 端点由 issuer 推导（`{issuer}/api/v1/auth/magic-link`），不硬编码域名。
final magicLinkClientProvider = Provider<MagicLinkClient>((ref) {
  final config = ref.watch(oidcConfigProvider);
  return MagicLinkClient(
    issuer: Uri.parse(config.issuer),
    clientId: config.clientId,
    redirectUri: config.redirectUri,
  );
});

/// 「用邮件登录」动作。
///
/// 编排在 `spb_features` 的 [magicLinkSignIn]：发信 → 轮询确认 → 兑换授权码 →
/// 交给与深链回调同一个落盘点（`oidcCallbackHandlerProvider`）。
///
/// [isActive] 传 `null`：调用方（登录页）在等待期间保持页面存活，取消由
/// 页面销毁后的 `mounted` 判断兜住——这里拿不到页面的生命周期。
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

/// 认证动作集合。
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
    unlock: () => ref.read(authStateProvider.notifier).unlock(),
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
    required this.unlock,
  });

  final Future<String?> Function() signIn;
  final Future<void> Function() signOut;

  /// 粘贴导入已有会话，见 [AuthStateNotifier.importSession]。
  final Future<String?> Function(String raw) importSession;

  /// 微信一键登录（唤起小程序 → 确认 → 兑换授权码 → 落盘）。
  ///
  /// 可选参数是短码回退的展示回调：唤起不可用时编排层发 6 位码，页面据此显示。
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

  /// 过本机门禁（issue #94），见 [AuthStateNotifier.unlock]。
  final Future<BiometricAuthOutcome> Function() unlock;
}

/// 把认证状态变化转成 `Listenable`，供 go_router 的 `refreshListenable` 使用。
///
/// 见桌面 `providers.dart` 的详细说明（为什么必须有它）。
class AuthRefreshNotifier extends ChangeNotifier {
  AuthRefreshNotifier(Ref ref) {
    ref.listen(authStateProvider, (previous, next) {
      if (previous?.status != next.status) notifyListeners();
    });
  }
}

/// [AuthRefreshNotifier] 的 Provider。
final authRefreshListenableProvider = Provider<Listenable>((ref) {
  return AuthRefreshNotifier(ref);
});
