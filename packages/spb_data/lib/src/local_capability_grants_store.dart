/// 本地能力的**授权持久化**：用户逐项开启的授权必须活过重启。
///
/// 授权按用户 ID 命名空间隔离、默认全关；生产执行去重另由
/// `LocalCapabilityLedgerStore` 提供 SQLite 持久账本。此 store 用现有偏好表存放
/// 不含凭据的 grants，并由 app 在登出、切账号或撤销时清除对应账号授权。
///
/// ## 为什么用 `PreferencesStore` 而不是新表
///
/// 授权是一个键值配置，不参与事务；已有 `preferences` 表，无需新增 schema
/// 与迁移。加密也不需要：授权**不含**凭据，泄漏的最坏结果是「别人知道这台
/// 设备允许打开网页」。
library;

import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

import 'preferences_store.dart';

/// 授权集合的读写。
class LocalCapabilityGrantsStore
    implements LocalCapabilityAuthorizationRevoker {
  LocalCapabilityGrantsStore(this._prefs, {this.userId});

  /// Legacy unbound preference key. Account-aware callers should use [forUser].
  static const String key = 'local_capability_grants';

  static LocalCapabilityGrantsStore forUser(
    PreferencesStore prefs,
    String userId,
  ) => LocalCapabilityGrantsStore(prefs, userId: userId);

  final PreferencesStore _prefs;
  final String? userId;

  String get _storageKey =>
      userId == null ? key : '$key.user.${Uri.encodeComponent(userId!)}';

  /// 读当前授权；从未设置过时是**空授权**（默认全关）。
  Future<LocalCapabilityGrants> read() async {
    final raw = await _prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) {
      return const LocalCapabilityGrants.none();
    }
    final granted = <LocalCapability>{};
    for (final entry in raw.split(',')) {
      final wire = entry.trim();
      if (wire.isEmpty) continue;
      final capability = LocalCapability.fromWire(wire);
      if (capability == null) {
        // 旧版本写过、这一版已经移除的能力：**收缩**授权而不是猜一个相近的。
        // 失败方向必须是「更严」，所以这里只丢不改。
        SpbLog.warn('忽略无法识别的本地能力授权项', {'wire': wire});
        continue;
      }
      granted.add(capability);
    }
    return LocalCapabilityGrants(granted);
  }

  /// 开启或关闭单项能力，返回写入后的完整集合。
  ///
  /// 读写不是原子的：本类只服务于设置页的逐项开关，并发点两个开关的最坏
  /// 结果是其中一项没保存上——用户看到开关回弹，再点一次即可。用事务把
  /// 它做得很正确不值得（需要新表）。
  Future<LocalCapabilityGrants> setEnabled(
    LocalCapability capability, {
    required bool enabled,
  }) async {
    final current = await read();
    final next = <LocalCapability>{...current.capabilities};
    if (enabled) {
      next.add(capability);
    } else {
      next.remove(capability);
    }
    return _write(next);
  }

  /// 全部关闭（登出、切账号、撤销设备时调用）。
  Future<LocalCapabilityGrants> revokeAll() =>
      _write(const <LocalCapability>{});

  @override
  Future<void> revokeAllForUser(String userId) async {
    await _prefs.setString('$key.user.${Uri.encodeComponent(userId)}', '');
  }

  Future<LocalCapabilityGrants> _write(
    Set<LocalCapability> capabilities,
  ) async {
    // 按标识排序：同一集合永远得到同一字符串，便于对拍与排查。
    final wires = capabilities.map((c) => c.wire).toList()..sort();
    await _prefs.setString(_storageKey, wires.join(','));
    return LocalCapabilityGrants(capabilities);
  }
}
