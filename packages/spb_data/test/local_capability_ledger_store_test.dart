import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

LocalCapabilityCommand _command({
  String userId = 'u1',
  String deviceId = 'lcd_1',
  String callId = 'lcc_1',
  String url = 'https://example.com/',
}) => LocalCapabilityCommand(
  id: callId,
  capability: LocalCapability.systemOpenUrl,
  userId: userId,
  deviceId: deviceId,
  turnId: 't1',
  args: {'url': url},
  createdAt: DateTime.utc(2026, 12, 1),
  expiresAt: DateTime.utc(2026, 12, 1, 0, 5),
);

void main() {
  test('执行开始标记与结果跨数据库重开持久化，重启后不重复启动', () async {
    final directory = await Directory.systemTemp.createTemp('spb_local_call_');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/state.db');
    var db = AppDatabase(NativeDatabase(file));
    var ledger = LocalCapabilityLedgerStore(db);
    final command = _command();
    const leaseId = 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await ledger.recordClaim(
      command: command,
      leaseId: leaseId,
      leaseExpiresAt: DateTime.utc(2026, 12, 1, 0, 0, 45),
    );
    expect(await ledger.markAccepted('u1', 'lcd_1', 'lcc_1', leaseId), isTrue);
    expect(
      await ledger.markExecutionStarted('u1', 'lcd_1', 'lcc_1', leaseId),
      isTrue,
    );
    await db.close();

    db = AppDatabase(NativeDatabase(file));
    ledger = LocalCapabilityLedgerStore(db);
    addTearDown(db.close);
    final recovered = await ledger.get('u1', 'lcd_1', 'lcc_1');
    expect(recovered?.state, 'executing');
    expect(recovered?.command?.args, isEmpty);
    expect(recovered?.commandJson, isNot(contains('https://example.com/')));
    expect(recovered?.fingerprint, hasLength(64));
    expect(
      await ledger.markExecutionStarted('u1', 'lcd_1', 'lcc_1', leaseId),
      isFalse,
      reason: '进程重启后执行开始门闩仍阻止副作用重跑',
    );
    expect(
      (await ledger.unresolved('u1', 'lcd_1')).map((entry) => entry.callId),
      ['lcc_1'],
    );
  });

  test('payload 指纹冲突明确拒绝，unknown 持久保存且不被领取覆盖', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final ledger = LocalCapabilityLedgerStore(db);
    const lease = 'lcc_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    final first = _command();
    await ledger.recordClaim(
      command: first,
      leaseId: lease,
      leaseExpiresAt: DateTime.utc(2026, 12, 1, 0, 0, 45),
    );
    await expectLater(
      ledger.recordClaim(
        command: _command(url: 'https://different.example/'),
        leaseId: lease,
        leaseExpiresAt: DateTime.utc(2026, 12, 1, 0, 1),
      ),
      throwsA(isA<LocalCapabilityPayloadConflict>()),
    );
    await ledger.markAccepted('u1', 'lcd_1', 'lcc_1', lease);
    await ledger.markExecutionStarted('u1', 'lcd_1', 'lcc_1', lease);
    await ledger.settle(
      first,
      lease,
      const LocalCapabilityResult(
        commandId: 'lcc_1',
        status: LocalCapabilityStatus.unknown,
        detail: '结果未确认',
      ),
    );
    final row = await ledger.get('u1', 'lcd_1', 'lcc_1');
    expect(row?.state, 'unknown');
    expect(row?.resultStatus, 'unknown');
    expect((await ledger.unresolved('u1', 'lcd_1')).single.state, 'unknown');
  });

  test('失败回执持久待重传，服务端确认后从待恢复集合移除', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final ledger = LocalCapabilityLedgerStore(db);
    final command = _command();
    const lease = 'lcc_dddddddddddddddddddddddddddddddd';
    await ledger.recordClaim(
      command: command,
      leaseId: lease,
      leaseExpiresAt: DateTime.utc(2026, 12, 1, 0, 0, 45),
    );
    await ledger.markAccepted('u1', 'lcd_1', 'lcc_1', lease);
    await ledger.markExecutionStarted('u1', 'lcd_1', 'lcc_1', lease);
    await ledger.settle(
      command,
      lease,
      const LocalCapabilityResult(
        commandId: 'lcc_1',
        status: LocalCapabilityStatus.done,
        detail: '已发起打开链接请求',
      ),
    );
    expect(
      (await ledger.unresolved('u1', 'lcd_1')).single.receiptUploaded,
      isFalse,
    );
    await ledger.markReceiptUploaded('u1', 'lcd_1', 'lcc_1', lease);
    expect(await ledger.unresolved('u1', 'lcd_1'), isEmpty);
  });

  test('user_id 与 device_id 同时隔离，切账号读取不到另一账号账本', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final ledger = LocalCapabilityLedgerStore(db);
    const lease = 'lcc_cccccccccccccccccccccccccccccccc';
    final alice = _command(userId: 'alice', deviceId: 'shared-device');
    final bob = _command(userId: 'bob', deviceId: 'shared-device');
    await ledger.recordClaim(
      command: alice,
      leaseId: lease,
      leaseExpiresAt: DateTime.utc(2026, 12, 1, 0, 0, 45),
    );
    await ledger.recordClaim(
      command: bob,
      leaseId: lease,
      leaseExpiresAt: DateTime.utc(2026, 12, 1, 0, 0, 45),
    );
    await ledger.markAccepted('alice', 'shared-device', 'lcc_1', lease);
    await ledger.markExecutionStarted('alice', 'shared-device', 'lcc_1', lease);
    await ledger.settle(
      alice,
      lease,
      const LocalCapabilityResult(
        commandId: 'lcc_1',
        status: LocalCapabilityStatus.done,
        detail: 'done',
      ),
    );
    expect(
      (await ledger.get('alice', 'shared-device', 'lcc_1'))?.userId,
      'alice',
    );
    expect((await ledger.get('bob', 'shared-device', 'lcc_1'))?.userId, 'bob');
    expect(await ledger.get('alice', 'another-device', 'lcc_1'), isNull);
    final alicePending = await ledger.unresolved('alice', 'shared-device');
    final bobPending = await ledger.unresolved('bob', 'shared-device');
    expect(alicePending.map((entry) => entry.userId), ['alice']);
    expect(alicePending.single.state, 'done');
    expect(bobPending.map((entry) => entry.userId), ['bob']);
    expect(bobPending.single.state, 'claimed');
  });
}
