import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_platform/spb_platform.dart';

import 'notification_providers.dart';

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
/// ⚠️ `redirectUri` **覆盖**为 [OidcCallbackUri.preferredRedirectUri]
/// （issuer 是 https 时用 claimed HTTPS `<issuer>/app/callback`，否则
/// `partyb://oidc/callback`），而不是 `SpbEnv.oidcRedirectUri`（默认是网关回调）。
/// 理由：网关把 `redirect_uri` 硬编码为自己的地址（实测见
/// `docs/oidc-verification.md` §1.2），用它的话回调永远落在网关、客户端拿不到
/// code。移动端要拿 code 必须声明自己的回调地址，而且该地址必须在 IdP 的
/// `oauth_clients.redirectUris` 里（两个环境的移动端 client 都已注册两种形态）。
///
/// 为什么优先 claimed HTTPS：自定义 scheme 没有归属校验，任何 App 都能抢回调；
/// 操作系统校验域名归属的那一种才能真正消除这条（详见
/// `OidcCallbackUri.preferredRedirectUri` 的说明）。
///
/// `clientSecret` 传 null：生产不在客户端内嵌密钥（移动端 client 是 public
/// client，走 PKCE 换 token，见 `docs/mobile-oidc-deeplink.md`）。
final oidcConfigProvider = Provider<OidcConfig>((ref) {
  return OidcConfig.fromEnv().copyWithRedirectUri(
    OidcCallbackUri.preferredRedirectUri(),
  );
});

/// OIDC 客户端（刷新凭证用）。
final oidcClientProvider = Provider<OidcClient>((ref) {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 15),
    ),
  );
  ref.onDispose(() => dio.close(force: true));
  return OidcClient(config: ref.watch(oidcConfigProvider), dio: dio);
});

/// 会话管理器：负责「拿到可用 token」与「过期前刷新（并发去重）」。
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
