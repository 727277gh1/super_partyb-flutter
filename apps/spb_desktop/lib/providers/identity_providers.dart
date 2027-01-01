import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';

import 'api_providers.dart';
import 'auth_providers.dart';
import 'session_state_providers.dart';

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
