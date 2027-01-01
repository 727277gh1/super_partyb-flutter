import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_data/spb_data.dart';

import 'storage_providers.dart';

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

/// 缓存 userId 的偏好键（兼容既有离线数据）。
const String cachedUserIdPrefKey = SessionIdentityCache.preferenceKey;
