import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

import 'database.dart';

/// 跨进程重启的本地能力执行账本；所有查询都要求 user_id + device_id。
class LocalCapabilityLedgerStore implements LocalCapabilityExecutionLedger {
  LocalCapabilityLedgerStore(this._db);

  final AppDatabase _db;

  @override
  Future<LocalCapabilityLedgerEntry> recordClaim({
    required LocalCapabilityCommand command,
    required String leaseId,
    required DateTime leaseExpiresAt,
  }) async {
    final userId = command.userId;
    final deviceId = command.deviceId;
    if (userId.isEmpty || deviceId == null || deviceId.isEmpty) {
      throw const ValidationError('调用缺少用户或设备归属');
    }
    final fingerprint = LocalCapabilityLedger.fingerprintOf(command);
    final payload = command.toJson()..remove('args');
    final commandJson = jsonEncode(payload);
    try {
      return await _db.transaction(() async {
        final query = _db.select(_db.localCapabilityLedgerRows)
          ..where(
            (row) =>
                row.userId.equals(userId) &
                row.deviceId.equals(deviceId) &
                row.callId.equals(command.id),
          );
        final rows = await query.get();
        if (rows.isNotEmpty) {
          final row = rows.single;
          if (row.fingerprint != fingerprint) {
            throw const LocalCapabilityPayloadConflict();
          }
          if (row.state != 'claimed') return _toEntry(row);
          await (_db.update(_db.localCapabilityLedgerRows)..where(
                (table) =>
                    table.userId.equals(userId) &
                    table.deviceId.equals(deviceId) &
                    table.callId.equals(command.id) &
                    table.state.equals('claimed'),
              ))
              .write(
                LocalCapabilityLedgerRowsCompanion(
                  leaseId: Value(leaseId),
                  leaseExpiresAt: Value(
                    leaseExpiresAt.toUtc().millisecondsSinceEpoch,
                  ),
                  updatedAt: Value(
                    DateTime.now().toUtc().millisecondsSinceEpoch,
                  ),
                ),
              );
          return _toEntry(
            row.copyWith(
              leaseId: leaseId,
              leaseExpiresAt: leaseExpiresAt.toUtc().millisecondsSinceEpoch,
              updatedAt: DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
          );
        }
        final now = DateTime.now().toUtc();
        await _db
            .into(_db.localCapabilityLedgerRows)
            .insert(
              LocalCapabilityLedgerRowsCompanion.insert(
                userId: userId,
                deviceId: deviceId,
                callId: command.id,
                fingerprint: fingerprint,
                commandJson: commandJson,
                leaseId: leaseId,
                state: 'claimed',
                leaseExpiresAt: leaseExpiresAt.toUtc().millisecondsSinceEpoch,
                updatedAt: now.millisecondsSinceEpoch,
              ),
            );
        return LocalCapabilityLedgerEntry(
          userId: userId,
          deviceId: deviceId,
          callId: command.id,
          fingerprint: fingerprint,
          commandJson: commandJson,
          leaseId: leaseId,
          leaseExpiresAt: leaseExpiresAt.toUtc(),
          state: 'claimed',
          updatedAt: now,
        );
      });
    } on LocalCapabilityPayloadConflict {
      rethrow;
    } on Object catch (error) {
      throw StorageError('持久化设备调用领取失败', cause: error);
    }
  }

  @override
  Future<LocalCapabilityLedgerEntry?> get(
    String userId,
    String deviceId,
    String callId,
  ) async {
    try {
      final rows =
          await (_db.select(_db.localCapabilityLedgerRows)..where(
                (row) =>
                    row.userId.equals(userId) &
                    row.deviceId.equals(deviceId) &
                    row.callId.equals(callId),
              ))
              .get();
      return rows.isEmpty ? null : _toEntry(rows.single);
    } on Object catch (error) {
      throw StorageError('读取设备调用账本失败', cause: error);
    }
  }

  @override
  Future<List<LocalCapabilityLedgerEntry>> unresolved(
    String userId,
    String deviceId,
  ) async {
    try {
      final rows =
          await (_db.select(_db.localCapabilityLedgerRows)
                ..where(
                  (row) =>
                      row.userId.equals(userId) &
                      row.deviceId.equals(deviceId) &
                      (row.state.isIn(const [
                            'claimed',
                            'accepted',
                            'executing',
                            'unknown',
                          ]) |
                          (row.resultStatus.isNotNull() &
                              row.receiptUploaded.equals(false))),
                )
                ..orderBy([(row) => OrderingTerm.asc(row.updatedAt)]))
              .get();
      return List<LocalCapabilityLedgerEntry>.unmodifiable(rows.map(_toEntry));
    } on Object catch (error) {
      throw StorageError('恢复设备调用账本失败', cause: error);
    }
  }

  @override
  Future<bool> markAccepted(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  ) async {
    try {
      final changed =
          await (_db.update(_db.localCapabilityLedgerRows)..where(
                (row) =>
                    row.userId.equals(userId) &
                    row.deviceId.equals(deviceId) &
                    row.callId.equals(callId) &
                    row.leaseId.equals(leaseId) &
                    row.state.equals('claimed'),
              ))
              .write(
                LocalCapabilityLedgerRowsCompanion(
                  state: const Value('accepted'),
                  updatedAt: Value(
                    DateTime.now().toUtc().millisecondsSinceEpoch,
                  ),
                ),
              );
      if (changed > 0) return true;
      final entry = await get(userId, deviceId, callId);
      return entry != null &&
          entry.leaseId == leaseId &&
          (entry.state == 'accepted' || entry.state == 'executing');
    } on Object catch (error) {
      throw StorageError('保存设备确认状态失败', cause: error);
    }
  }

  @override
  Future<bool> markExecutionStarted(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  ) async {
    try {
      final changed =
          await (_db.update(_db.localCapabilityLedgerRows)..where(
                (row) =>
                    row.userId.equals(userId) &
                    row.deviceId.equals(deviceId) &
                    row.callId.equals(callId) &
                    row.leaseId.equals(leaseId) &
                    row.state.equals('accepted'),
              ))
              .write(
                LocalCapabilityLedgerRowsCompanion(
                  state: const Value('executing'),
                  updatedAt: Value(
                    DateTime.now().toUtc().millisecondsSinceEpoch,
                  ),
                ),
              );
      return changed > 0;
    } on Object catch (error) {
      throw StorageError('保存设备执行边界失败', cause: error);
    }
  }

  @override
  Future<void> settle(
    LocalCapabilityCommand command,
    String leaseId,
    LocalCapabilityResult result,
  ) async {
    final deviceId = command.deviceId;
    if (deviceId == null || result.commandId != command.id) {
      throw const ValidationError('设备调用回执归属无效');
    }
    final state = result.status == LocalCapabilityStatus.unknown
        ? 'unknown'
        : result.status.wire;
    try {
      final changed =
          await (_db.update(_db.localCapabilityLedgerRows)..where(
                (row) =>
                    row.userId.equals(command.userId) &
                    row.deviceId.equals(deviceId) &
                    row.callId.equals(command.id) &
                    row.leaseId.equals(leaseId) &
                    (row.resultStatus.isNull() |
                        row.resultStatus.equals('unknown') |
                        row.resultStatus.equals(result.status.wire)),
              ))
              .write(
                LocalCapabilityLedgerRowsCompanion(
                  state: Value(state),
                  resultStatus: Value(result.status.wire),
                  resultDetail: Value(result.detail),
                  receiptUploaded: const Value(false),
                  updatedAt: Value(
                    DateTime.now().toUtc().millisecondsSinceEpoch,
                  ),
                ),
              );
      if (changed == 0) throw const LocalCapabilityPayloadConflict();
    } on LocalCapabilityPayloadConflict {
      rethrow;
    } on Object catch (error) {
      throw StorageError('保存设备执行结果失败', cause: error);
    }
  }

  @override
  Future<void> markReceiptUploaded(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  ) async {
    try {
      final changed =
          await (_db.update(_db.localCapabilityLedgerRows)..where(
                (row) =>
                    row.userId.equals(userId) &
                    row.deviceId.equals(deviceId) &
                    row.callId.equals(callId) &
                    row.leaseId.equals(leaseId) &
                    row.resultStatus.isNotNull(),
              ))
              .write(
                LocalCapabilityLedgerRowsCompanion(
                  receiptUploaded: const Value(true),
                  updatedAt: Value(
                    DateTime.now().toUtc().millisecondsSinceEpoch,
                  ),
                ),
              );
      if (changed == 0) throw const LocalCapabilityPayloadConflict();
    } on LocalCapabilityPayloadConflict {
      rethrow;
    } on Object catch (error) {
      throw StorageError('保存回执确认状态失败', cause: error);
    }
  }

  LocalCapabilityLedgerEntry _toEntry(LocalCapabilityLedgerRow row) =>
      LocalCapabilityLedgerEntry(
        userId: row.userId,
        deviceId: row.deviceId,
        callId: row.callId,
        fingerprint: row.fingerprint,
        commandJson: row.commandJson,
        leaseId: row.leaseId,
        leaseExpiresAt: DateTime.fromMillisecondsSinceEpoch(
          row.leaseExpiresAt,
          isUtc: true,
        ),
        state: row.state,
        resultStatus: row.resultStatus,
        resultDetail: row.resultDetail,
        receiptUploaded: row.receiptUploaded,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          row.updatedAt,
          isUtc: true,
        ),
      );
}
