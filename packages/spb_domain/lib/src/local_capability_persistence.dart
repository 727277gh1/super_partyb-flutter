import 'dart:convert';

import 'package:spb_models/spb_models.dart';

/// 已持久化的调用账本记录。`executing` 表示动作启动标记已落盘，即使进程
/// 在动作期间崩溃，恢复也不得再次触发副作用。
class LocalCapabilityLedgerEntry {
  const LocalCapabilityLedgerEntry({
    required this.userId,
    required this.deviceId,
    required this.callId,
    required this.fingerprint,
    required this.commandJson,
    required this.leaseId,
    required this.leaseExpiresAt,
    required this.state,
    required this.updatedAt,
    this.resultStatus,
    this.resultDetail = '',
    this.receiptUploaded = false,
  });

  final String userId;
  final String deviceId;
  final String callId;
  final String fingerprint;
  final String commandJson;
  final String leaseId;
  final DateTime leaseExpiresAt;
  final String state;
  final String? resultStatus;
  final String resultDetail;
  final bool receiptUploaded;
  final DateTime updatedAt;

  LocalCapabilityResult? get result {
    final wire = resultStatus;
    if (wire == null) return null;
    for (final status in LocalCapabilityStatus.values) {
      if (status.wire == wire) {
        return LocalCapabilityResult(
          commandId: callId,
          status: status,
          detail: resultDetail,
        );
      }
    }
    return null;
  }

  LocalCapabilityCommand? get command {
    try {
      return LocalCapabilityCommand.tryParse(
        jsonDecode(commandJson),
        trustedUserId: userId,
      );
    } on Object {
      return null;
    }
  }
}

/// 持久执行账本接口；实现放在 spb_data，domain 不依赖存储插件。
abstract interface class LocalCapabilityExecutionLedger {
  Future<LocalCapabilityLedgerEntry> recordClaim({
    required LocalCapabilityCommand command,
    required String leaseId,
    required DateTime leaseExpiresAt,
  });

  Future<LocalCapabilityLedgerEntry?> get(
    String userId,
    String deviceId,
    String callId,
  );

  Future<List<LocalCapabilityLedgerEntry>> unresolved(
    String userId,
    String deviceId,
  );

  Future<bool> markAccepted(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  );

  /// 以数据库条件更新作 once-only gate；false 表示已执行/已结算/lease 已变。
  Future<bool> markExecutionStarted(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  );

  Future<void> settle(
    LocalCapabilityCommand command,
    String leaseId,
    LocalCapabilityResult result,
  );

  Future<void> markReceiptUploaded(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  );
}

/// 设备凭据安全存储接口。
abstract interface class LocalCapabilityDeviceIdentityStore {
  Future<void> save(LocalCapabilityDeviceIdentity identity);
  Future<LocalCapabilityDeviceIdentity?> read(String userId, String deviceId);
  Future<List<LocalCapabilityDeviceIdentity>> listForUser(String userId);
  Future<void> clearForUser(String userId);
}

/// 账号切换时撤销该账号的长期授权。实现由 data 层提供。
abstract interface class LocalCapabilityAuthorizationRevoker {
  Future<void> revokeAllForUser(String userId);
}
