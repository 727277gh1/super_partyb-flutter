import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_features/spb_features.dart';

import '../auth_loopback.dart';
import 'notification_providers.dart';
import 'session_providers.dart';
import 'session_state_providers.dart';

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
