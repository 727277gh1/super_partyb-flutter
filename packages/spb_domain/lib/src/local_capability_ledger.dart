/// 指令去重与**结果未知不重跑**的本机账本。
///
/// 重投时同时比较指令标识和完整 payload 指纹：相同内容重放原结论，不同内容
/// 使用同一 ID 则明确拒绝。此类用于执行器的进程内去重；生产 coordinator 还会
/// 使用 `spb_data` SQLite 持久账本，跨重启语义见 coordinator 与 Go API 契约。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:spb_models/spb_models.dart';

/// 领取一条指令时账本给出的结论。
enum LocalCapabilityClaim {
  /// 可以执行（已登记为在途）。
  claimed,

  /// 该指令此前已有结论，返回原结果，不重跑副作用。
  settled,

  /// 同一条指令正在执行中（相同 payload 的并发重投）。
  inFlight,

  /// 同一 ID 对应不同 payload。
  payloadConflict,

  /// 已过期，不执行。
  expired,
}

class LocalCapabilityClaimResult {
  const LocalCapabilityClaimResult(this.claim, [this.previous]);

  final LocalCapabilityClaim claim;

  /// [LocalCapabilityClaim.settled] 时的原结论。
  final LocalCapabilityResult? previous;
}

class _SettledEntry {
  const _SettledEntry(this.fingerprint, this.result);

  final String fingerprint;
  final LocalCapabilityResult result;
}

/// 有界的指令账本（按插入序淘汰最旧记录）。
class LocalCapabilityLedger {
  LocalCapabilityLedger({this.capacity = 500})
    : assert(capacity > 0, '账本容量必须为正数');

  /// 保留多少条已结论记录。超出的按插入序淘汰。
  final int capacity;

  final Map<String, _SettledEntry> _settled = <String, _SettledEntry>{};
  final Map<String, String> _inFlight = <String, String>{};

  static String fingerprintOf(LocalCapabilityCommand command) =>
      sha256.convert(utf8.encode(_fingerprint(command))).toString();

  /// 领取 [command]：检查 ID/payload 一致性、过期边界并登记在途。
  LocalCapabilityClaimResult claim(
    LocalCapabilityCommand command, {
    required DateTime now,
  }) {
    final fingerprint = _fingerprint(command);
    final previous = _settled[command.id];
    if (previous != null) {
      return LocalCapabilityClaimResult(
        previous.fingerprint == fingerprint
            ? LocalCapabilityClaim.settled
            : LocalCapabilityClaim.payloadConflict,
        previous.result,
      );
    }
    final runningFingerprint = _inFlight[command.id];
    if (runningFingerprint != null) {
      return LocalCapabilityClaimResult(
        runningFingerprint == fingerprint
            ? LocalCapabilityClaim.inFlight
            : LocalCapabilityClaim.payloadConflict,
      );
    }
    final expiresAt = command.expiresAt;
    if (expiresAt != null && !now.isBefore(expiresAt)) {
      return const LocalCapabilityClaimResult(LocalCapabilityClaim.expired);
    }
    _inFlight[command.id] = fingerprint;
    return const LocalCapabilityClaimResult(LocalCapabilityClaim.claimed);
  }

  /// 记录结论并释放「在途」标记。
  void settle(LocalCapabilityCommand command, LocalCapabilityResult result) {
    _inFlight.remove(command.id);
    _settled[command.id] = _SettledEntry(_fingerprint(command), result);
    while (_settled.length > capacity) {
      _settled.remove(_settled.keys.first);
    }
  }

  /// 该指令已记录的结论（没有则 null）。
  LocalCapabilityResult? resultFor(String commandId) =>
      _settled[commandId]?.result;

  /// 当前在途条数（诊断用；正常执行完应回到 0）。
  int get inFlightCount => _inFlight.length;
}

String _fingerprint(LocalCapabilityCommand command) => jsonEncode(<Object?>[
  command.capability.wire,
  command.userId,
  command.deviceId,
  command.turnId,
  _canonicalize(command.args),
  command.createdAt?.toUtc().toIso8601String(),
  command.expiresAt?.toUtc().toIso8601String(),
]);

Object? _canonicalize(Object? value) {
  if (value == null || value is bool || value is String) return value;
  if (value is num) {
    return value is double && !value.isFinite
        ? <String, Object?>{'non_finite_number': value.toString()}
        : value;
  }
  if (value is DateTime) {
    return <String, Object?>{'date': value.toUtc().toIso8601String()};
  }
  if (value is Map) {
    final entries =
        value.entries
            .map(
              (entry) => MapEntry<String, Object?>(
                '${entry.key}',
                _canonicalize(entry.value),
              ),
            )
            .toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    return <String, Object?>{
      'map': <Object?>[
        for (final entry in entries) <Object?>[entry.key, entry.value],
      ],
    };
  }
  if (value is Iterable) {
    return <String, Object?>{
      'list': <Object?>[for (final item in value) _canonicalize(item)],
    };
  }
  // 非 JSON 对象不会由协议解析器产生；按类型隔离，不能因为其 toString() 含敏感
  // 内容而把原值放进日志或错误信息。
  return <String, Object?>{'unsupported_type': value.runtimeType.toString()};
}
