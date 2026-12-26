import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import '../biometric_gate.dart';
import 'storage_providers.dart';

/// 生物识别门禁（issue #94）。
///
/// 默认 [UnsupportedBiometricGate]（「永不通过」），生产由
/// [buildProductionOverrides] 覆盖为 [LocalAuthBiometricGate]。
///
/// ## 为什么默认是「不支持」而不是「假装通过」
///
/// 测试与「误装配」两种情况都会落到默认值。若默认实现直接放行，桌面端或某个
/// 忘了覆盖的测试就会静默跳过门禁——门禁类功能最危险的失败方向就是「看起来
/// 有，实际没有」。默认返回 unavailable 会让它退化成「走完整登录」，那是安全
/// 的一侧。
final biometricGateProvider = Provider<BiometricGate>((ref) {
  return const UnsupportedBiometricGate();
});

/// 门禁策略（宽限期 30 秒 / 允许降级到设备密码）。
final biometricLockPolicyProvider = Provider<BiometricLockPolicy>((ref) {
  return const BiometricLockPolicy();
});

/// 「生物识别解锁」开关（偏好库里的一个布尔，默认关）。
///
/// ## 为什么内部吞掉读库异常
///
/// 读偏好要走 drift（`path_provider` 拿目录 → 开库）。这一步在**测试**里必然
/// 抛 `MissingPluginException`，在真机上也可能因沙盒/权限失败。让它冒出去会
/// 变成「启动时一个未处理的 Provider 异常」，而正确的降级是明确的：
/// **读不到偏好就当没开**（不锁用户，门禁退化到「完整登录」那一侧）。
final biometricLockEnabledProvider = FutureProvider<bool>((ref) async {
  try {
    final prefs = ref.watch(preferencesStoreProvider);
    return await prefs.getBool(
      BiometricLockPolicy.preferenceKey,
      defaultValue: BiometricLockPolicy.enabledByDefault,
    );
  } catch (e) {
    SpbLog.warn('读取生物识别解锁偏好失败，按默认值处理', {'error': e.toString()});
    return BiometricLockPolicy.enabledByDefault;
  }
});

/// 设置页的「生物识别解锁」状态（开关 + 设备可用性）。
final loadBiometricLockStatusProvider =
    Provider<Future<BiometricLockStatus> Function()>((ref) {
      return () async {
        final enabled = await ref.read(biometricLockEnabledProvider.future);
        final availability = await ref
            .read(biometricGateProvider)
            .availability();
        return BiometricLockStatus(
          enabled: enabled,
          availability: availability,
          gracePeriod: ref.read(biometricLockPolicyProvider).gracePeriod,
        );
      };
    });
