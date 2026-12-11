import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

const _lease = 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

class _MemoryIdentityStore implements LocalCapabilityDeviceIdentityStore {
  final Map<String, LocalCapabilityDeviceIdentity> values = {};

  String _key(String userId, String deviceId) => '$userId/$deviceId';

  @override
  Future<void> save(LocalCapabilityDeviceIdentity identity) async {
    values[_key(identity.userId, identity.deviceId)] = identity;
  }

  @override
  Future<LocalCapabilityDeviceIdentity?> read(
    String userId,
    String deviceId,
  ) async => values[_key(userId, deviceId)];

  @override
  Future<List<LocalCapabilityDeviceIdentity>> listForUser(
    String userId,
  ) async => values.values.where((value) => value.userId == userId).toList();

  @override
  Future<void> clearForUser(String userId) async {
    values.removeWhere((_, value) => value.userId == userId);
  }
}

class _MemoryLedger implements LocalCapabilityExecutionLedger {
  final Map<String, LocalCapabilityLedgerEntry> values = {};

  String _key(String userId, String deviceId, String callId) =>
      '$userId/$deviceId/$callId';

  LocalCapabilityLedgerEntry _copy(
    LocalCapabilityLedgerEntry entry, {
    String? leaseId,
    String? state,
    String? resultStatus,
    String? resultDetail,
    bool? receiptUploaded,
  }) => LocalCapabilityLedgerEntry(
    userId: entry.userId,
    deviceId: entry.deviceId,
    callId: entry.callId,
    fingerprint: entry.fingerprint,
    commandJson: entry.commandJson,
    leaseId: leaseId ?? entry.leaseId,
    leaseExpiresAt: entry.leaseExpiresAt,
    state: state ?? entry.state,
    resultStatus: resultStatus ?? entry.resultStatus,
    resultDetail: resultDetail ?? entry.resultDetail,
    receiptUploaded: receiptUploaded ?? entry.receiptUploaded,
    updatedAt: DateTime.now().toUtc(),
  );

  @override
  Future<LocalCapabilityLedgerEntry> recordClaim({
    required LocalCapabilityCommand command,
    required String leaseId,
    required DateTime leaseExpiresAt,
  }) async {
    final key = _key(command.userId, command.deviceId!, command.id);
    final fingerprint = LocalCapabilityLedger.fingerprintOf(command);
    final existing = values[key];
    if (existing != null) {
      if (existing.fingerprint != fingerprint) {
        throw const LocalCapabilityPayloadConflict();
      }
      if (existing.state != 'claimed') return existing;
      final updated = _copy(existing, leaseId: leaseId, state: 'claimed');
      values[key] = updated;
      return updated;
    }
    final payload = command.toJson()..remove('args');
    final entry = LocalCapabilityLedgerEntry(
      userId: command.userId,
      deviceId: command.deviceId!,
      callId: command.id,
      fingerprint: fingerprint,
      commandJson: jsonEncode(payload),
      leaseId: leaseId,
      leaseExpiresAt: leaseExpiresAt,
      state: 'claimed',
      updatedAt: DateTime.now().toUtc(),
    );
    values[key] = entry;
    return entry;
  }

  @override
  Future<LocalCapabilityLedgerEntry?> get(
    String userId,
    String deviceId,
    String callId,
  ) async => values[_key(userId, deviceId, callId)];

  @override
  Future<List<LocalCapabilityLedgerEntry>> unresolved(
    String userId,
    String deviceId,
  ) async => values.values
      .where(
        (entry) =>
            entry.userId == userId &&
            entry.deviceId == deviceId &&
            (const {
                  'claimed',
                  'accepted',
                  'executing',
                  'unknown',
                }.contains(entry.state) ||
                (entry.resultStatus != null && !entry.receiptUploaded)),
      )
      .toList();

  @override
  Future<bool> markAccepted(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  ) async {
    final key = _key(userId, deviceId, callId);
    final entry = values[key];
    if (entry == null || entry.leaseId != leaseId) return false;
    if (entry.state == 'accepted' || entry.state == 'executing') return true;
    if (entry.state != 'claimed') return false;
    values[key] = _copy(entry, state: 'accepted');
    return true;
  }

  @override
  Future<bool> markExecutionStarted(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  ) async {
    final key = _key(userId, deviceId, callId);
    final entry = values[key];
    if (entry == null ||
        entry.leaseId != leaseId ||
        entry.state != 'accepted') {
      return false;
    }
    values[key] = _copy(entry, state: 'executing');
    return true;
  }

  @override
  Future<void> settle(
    LocalCapabilityCommand command,
    String leaseId,
    LocalCapabilityResult result,
  ) async {
    final key = _key(command.userId, command.deviceId!, command.id);
    final entry = values[key];
    if (entry == null || entry.leaseId != leaseId) {
      throw const LocalCapabilityPayloadConflict();
    }
    values[key] = _copy(
      entry,
      state: result.status == LocalCapabilityStatus.unknown
          ? 'unknown'
          : result.status.wire,
      resultStatus: result.status.wire,
      resultDetail: result.detail,
      receiptUploaded: false,
    );
  }

  @override
  Future<void> markReceiptUploaded(
    String userId,
    String deviceId,
    String callId,
    String leaseId,
  ) async {
    final key = _key(userId, deviceId, callId);
    final entry = values[key];
    if (entry == null ||
        entry.leaseId != leaseId ||
        entry.resultStatus == null) {
      throw const LocalCapabilityPayloadConflict();
    }
    values[key] = _copy(entry, receiptUploaded: true);
  }
}

class _MemoryProtocol implements LocalCapabilityDeviceProtocol {
  _MemoryProtocol(this.call);

  LocalCapabilityDeviceCall call;
  final List<LocalCapabilityDeviceCall> claimed = [];
  bool failNextReceipt = false;
  bool unauthorizedOnClaim = false;
  int receiptCount = 0;
  int claimRequests = 0;
  Future<void> Function()? beforeClaim;

  LocalCapabilityDeviceCall _withState(
    LocalCapabilityCallState state, {
    LocalCapabilityResult? result,
  }) => LocalCapabilityDeviceCall(
    id: call.id,
    deviceId: call.deviceId,
    groupId: call.groupId,
    turnId: call.turnId,
    capabilityWire: call.capabilityWire,
    args: call.args,
    state: state,
    decision: call.decision,
    leaseId: call.leaseId,
    leaseExpiresAt: call.leaseExpiresAt,
    expiresAt: call.expiresAt,
    claimCount: call.claimCount,
    createdAt: call.createdAt,
    result: result ?? call.result,
  );

  @override
  Future<List<LocalCapabilityDeviceCall>> claim({
    required LocalCapabilityDeviceIdentity identity,
    int limit = 5,
  }) async {
    claimRequests++;
    await beforeClaim?.call();
    if (unauthorizedOnClaim) throw const AuthError('设备凭据已撤销', statusCode: 401);
    final calls = List<LocalCapabilityDeviceCall>.of(claimed);
    claimed.clear();
    return calls;
  }

  @override
  Future<LocalCapabilityDeviceCall> recover({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
  }) async => call;

  @override
  Future<LocalCapabilityDeviceCall> decide({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required String decision,
    String message = '',
  }) async {
    call = _withState(
      decision == 'accepted'
          ? LocalCapabilityCallState.confirmed
          : LocalCapabilityCallState.rejected,
      result: decision == 'rejected'
          ? LocalCapabilityResult(
              commandId: callId,
              status: LocalCapabilityStatus.rejected,
              detail: message,
            )
          : null,
    );
    return call;
  }

  @override
  Future<LocalCapabilityDeviceCall> receipt({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required LocalCapabilityResult result,
  }) async {
    receiptCount++;
    if (failNextReceipt) {
      failNextReceipt = false;
      throw const NetworkError('连接中断');
    }
    call = _withState(
      result.status == LocalCapabilityStatus.unknown
          ? LocalCapabilityCallState.unknown
          : result.status == LocalCapabilityStatus.failed
          ? LocalCapabilityCallState.failed
          : LocalCapabilityCallState.done,
      result: result,
    );
    return call;
  }
}

class _MemoryRevoker implements LocalCapabilityAuthorizationRevoker {
  final List<String> revokedUsers = [];

  @override
  Future<void> revokeAllForUser(String userId) async {
    revokedUsers.add(userId);
  }
}

const _identity = LocalCapabilityDeviceIdentity(
  userId: 'alice',
  deviceId: 'lcd_0123456789abcdef0123456789abcdef',
  credential: 'spbd1_test-credential',
);

LocalCapabilityDeviceCall _claimedCall(DateTime now) =>
    LocalCapabilityDeviceCall(
      id: 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      deviceId: _identity.deviceId,
      groupId: 'g1',
      turnId: 't1',
      capabilityWire: 'system.open_url',
      args: const {'url': 'https://example.com/'},
      state: LocalCapabilityCallState.claimed,
      leaseId: _lease,
      leaseExpiresAt: now.add(const Duration(seconds: 45)),
      expiresAt: now.add(const Duration(minutes: 4)),
      claimCount: 1,
      createdAt: now,
    );

LocalCapabilityCoordinator _coordinator({
  required _MemoryProtocol protocol,
  required _MemoryIdentityStore identities,
  required _MemoryLedger ledger,
  required _MemoryRevoker revoker,
  required LocalCapabilityExecutor executor,
  SseClient? sse,
  Future<void> Function(LocalCapabilityDeviceCall)? onCommandAvailable,
  Duration pollInterval = const Duration(hours: 1),
}) => LocalCapabilityCoordinator(
  api: protocol,
  identities: identities,
  ledger: ledger,
  executor: executor,
  authorizationRevoker: revoker,
  pollInterval: pollInterval,
  onCommandAvailable: onCommandAvailable ?? (_) async {},
  sse: sse,
);

class _FakeSse extends SseClient {
  _FakeSse() : super(dio: Dio(), baseUrl: 'https://fake.invalid');
  final events = StreamController<SseFrame>.broadcast();
  final connections = StreamController<SseState>.broadcast();
  @override
  Stream<SseFrame> get frames => events.stream;
  @override
  Stream<SseState> get states => connections.stream;
  @override
  Future<void> dispose() async {
    await events.close();
    await connections.close();
    await super.dispose();
  }
}

SseFrame _available({String? userId, String? deviceId, String? callId}) =>
    SseFrame(
      event: EventTypes.localCapabilityAvailable,
      id: 'availability-event',
      data: jsonEncode({
        'eventId': 'availability-event',
        'eventType': EventTypes.localCapabilityAvailable,
        'userId': userId ?? _identity.userId,
        'groupId': 'another-group',
        'turnId': 't1',
        'payload': {
          'deviceId': deviceId ?? _identity.deviceId,
          'callId': callId ?? 'call1',
        },
      }),
    );

LocalCapabilityExecutor _executor({Future<bool> Function(Uri)? openUrl}) =>
    LocalCapabilityExecutor(
      policy: const LocalCapabilityPolicy(
        grants: LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
      openUrl: openUrl ?? (_) async => true,
      openSettings: () async {},
      openSearch: (_) async {},
      currentUserId: _identity.userId,
      currentDeviceId: _identity.deviceId,
    );

void main() {
  test('SSE 立即领取目标设备调用，跨 group 唤起但不自动执行', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()));
    final sse = _FakeSse();
    final shown = Completer<void>();
    var opened = 0;
    final coordinator = _coordinator(
      protocol: protocol,
      identities: _MemoryIdentityStore(),
      ledger: _MemoryLedger(),
      revoker: _MemoryRevoker(),
      sse: sse,
      executor: _executor(
        openUrl: (_) async {
          opened++;
          return true;
        },
      ),
      onCommandAvailable: (_) async {
        shown.complete();
      },
    );
    addTearDown(() async {
      await coordinator.dispose();
      await sse.dispose();
    });
    await coordinator.start(_identity);
    final initial = protocol.claimRequests;
    sse.events.add(_available(userId: 'other-user'));
    sse.events.add(_available(deviceId: 'other-device'));
    sse.events.add(
      const SseFrame(
        event: EventTypes.localCapabilityAvailable,
        id: null,
        data: '{}',
      ),
    );
    sse.events.add(
      const SseFrame(event: EventTypes.message, id: null, data: '{}'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(protocol.claimRequests, initial);
    protocol.claimed.add(protocol.call);
    sse.events.add(_available());
    await shown.future.timeout(const Duration(seconds: 1));
    expect(protocol.claimRequests, greaterThan(initial));
    expect(opened, 0);
    await coordinator.accept(protocol.call.id);
    expect(opened, 1);
    sse.events.add(_available());
    await Future<void>.delayed(Duration.zero);
    expect(opened, 1, reason: '事件重放只唤起查询，不能重放副作用');
  });

  test('SSE 暂停后不领取，恢复和重连均立即补查', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()));
    final sse = _FakeSse();
    final coordinator = _coordinator(
      protocol: protocol,
      identities: _MemoryIdentityStore(),
      ledger: _MemoryLedger(),
      revoker: _MemoryRevoker(),
      executor: _executor(),
      sse: sse,
    );
    addTearDown(() async {
      await coordinator.dispose();
      await sse.dispose();
    });
    await coordinator.start(_identity);
    await coordinator.pause();
    final paused = protocol.claimRequests;
    sse.events.add(_available());
    sse.connections.add(SseState.connected);
    await Future<void>.delayed(Duration.zero);
    expect(protocol.claimRequests, paused);
    await coordinator.start(_identity);
    expect(protocol.claimRequests, paused + 1);
    final reconnected = Completer<void>();
    protocol.beforeClaim = () async {
      reconnected.complete();
    };
    sse.connections.add(SseState.connected);
    await reconnected.future.timeout(const Duration(seconds: 1));
    expect(protocol.claimRequests, paused + 2);
  });

  test('领取中的 SSE 突发通知合并为后续一次检查，不丢唤起', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()));
    final sse = _FakeSse();
    final blocked = Completer<void>();
    final entered = Completer<void>();
    protocol.beforeClaim = () async {
      if (!entered.isCompleted) {
        entered.complete();
        await blocked.future;
      }
    };
    final coordinator = _coordinator(
      protocol: protocol,
      identities: _MemoryIdentityStore(),
      ledger: _MemoryLedger(),
      revoker: _MemoryRevoker(),
      executor: _executor(),
      sse: sse,
    );
    addTearDown(() async {
      await coordinator.dispose();
      await sse.dispose();
    });
    final starting = coordinator.start(_identity);
    await entered.future;
    for (var i = 0; i < 10; i++) {
      sse.events.add(_available());
    }
    await Future<void>.delayed(Duration.zero);
    expect(protocol.claimRequests, 1);
    blocked.complete();
    await starting;
    expect(protocol.claimRequests, 2);
  });

  test('等待确认不阻塞 SSE，重连和恢复不会叠加同一调用弹窗', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()));
    protocol.claimed.add(protocol.call);
    final sse = _FakeSse();
    final shown = Completer<void>();
    final dismiss = Completer<void>();
    var prompts = 0;
    final coordinator = _coordinator(
      protocol: protocol,
      identities: _MemoryIdentityStore(),
      ledger: _MemoryLedger(),
      revoker: _MemoryRevoker(),
      executor: _executor(),
      sse: sse,
      onCommandAvailable: (_) async {
        prompts++;
        shown.complete();
        await dismiss.future;
      },
    );
    addTearDown(() async {
      if (!dismiss.isCompleted) dismiss.complete();
      await coordinator.dispose();
      await sse.dispose();
    });
    await coordinator.start(_identity).timeout(const Duration(seconds: 1));
    await shown.future;
    await coordinator.pause();
    await coordinator.start(_identity).timeout(const Duration(seconds: 1));
    sse.events.add(_available());
    await Future<void>.delayed(Duration.zero);
    expect(prompts, 1);
    // 撤销不再等待 dialog；迟到的确认由 runtime generation 校验拒绝。
    await coordinator.stopAndRevoke().timeout(const Duration(seconds: 1));
    expect(coordinator.isActive, isFalse);
    dismiss.complete();
  });

  test('SSE 重连补传失败回执，不重新执行 handler', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()));
    protocol.claimed.add(protocol.call);
    protocol.failNextReceipt = true;
    final sse = _FakeSse();
    var opened = 0;
    final ledger = _MemoryLedger();
    final coordinator = _coordinator(
      protocol: protocol,
      identities: _MemoryIdentityStore(),
      ledger: ledger,
      revoker: _MemoryRevoker(),
      executor: _executor(
        openUrl: (_) async {
          opened++;
          return true;
        },
      ),
      sse: sse,
    );
    addTearDown(() async {
      await coordinator.dispose();
      await sse.dispose();
    });
    await coordinator.start(_identity);
    await Future<void>.delayed(Duration.zero);
    await coordinator.accept(protocol.call.id);
    expect(protocol.receiptCount, 1);
    sse.connections.add(SseState.connected);
    await Future<void>.delayed(Duration.zero);
    expect(protocol.receiptCount, 2);
    expect(opened, 1);
    expect(
      (await ledger.get(
        _identity.userId,
        _identity.deviceId,
        protocol.call.id,
      ))!.receiptUploaded,
      isTrue,
    );
  });
  test('SSE 错误不会成为未处理异常，漏通知时定时检查仍能领取', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()));
    final sse = _FakeSse();
    final shown = Completer<void>();
    final coordinator = _coordinator(
      protocol: protocol,
      identities: _MemoryIdentityStore(),
      ledger: _MemoryLedger(),
      revoker: _MemoryRevoker(),
      executor: _executor(),
      sse: sse,
      pollInterval: const Duration(milliseconds: 20),
      onCommandAvailable: (_) async {
        if (!shown.isCompleted) shown.complete();
      },
    );
    addTearDown(() async {
      await coordinator.dispose();
      await sse.dispose();
    });
    await coordinator.start(_identity);
    sse.events.addError(const NetworkError('test disconnected'));
    protocol.claimed.add(protocol.call);
    await shown.future.timeout(const Duration(seconds: 1));
    expect(protocol.claimRequests, greaterThanOrEqualTo(2));
  });

  test('handler 在途时收到 SSE 不会被误判成崩溃 unknown', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()));
    protocol.claimed.add(protocol.call);
    final sse = _FakeSse();
    final entered = Completer<void>();
    final completed = Completer<bool>();
    final ledger = _MemoryLedger();
    final coordinator = _coordinator(
      protocol: protocol,
      identities: _MemoryIdentityStore(),
      ledger: ledger,
      revoker: _MemoryRevoker(),
      sse: sse,
      executor: _executor(
        openUrl: (_) {
          entered.complete();
          return completed.future;
        },
      ),
    );
    addTearDown(() async {
      if (!completed.isCompleted) completed.complete(true);
      await coordinator.dispose();
      await sse.dispose();
    });
    await coordinator.start(_identity);
    await Future<void>.delayed(Duration.zero);
    final accepting = coordinator.accept(protocol.call.id);
    await entered.future;
    sse.events.add(_available());
    await Future<void>.delayed(Duration.zero);
    expect(
      (await ledger.get(
        _identity.userId,
        _identity.deviceId,
        protocol.call.id,
      ))!.state,
      'executing',
    );
    expect(protocol.receiptCount, 0);
    completed.complete(true);
    expect((await accepting)!.status, LocalCapabilityStatus.done);
    expect(protocol.receiptCount, 1);
  });

  test('迟到回执重连后补传，已执行的动作不再次运行', () async {
    final now = DateTime.now().toUtc();
    final call = _claimedCall(now);
    final protocol = _MemoryProtocol(call)..claimed.add(call);
    protocol.failNextReceipt = true;
    final identities = _MemoryIdentityStore();
    final ledger = _MemoryLedger();
    final revoker = _MemoryRevoker();
    var opened = 0;
    final executor = LocalCapabilityExecutor(
      policy: const LocalCapabilityPolicy(
        grants: LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
      openUrl: (_) async {
        opened++;
        return true;
      },
      openSettings: () async {},
      openSearch: (_) async {},
      currentUserId: _identity.userId,
      currentDeviceId: _identity.deviceId,
    );

    final first = _coordinator(
      protocol: protocol,
      identities: identities,
      ledger: ledger,
      revoker: revoker,
      executor: executor,
    );
    await first.start(_identity);
    final result = await first.accept(call.id);
    expect(result?.status, LocalCapabilityStatus.done);
    expect(opened, 1);
    expect(
      (await ledger.get('alice', _identity.deviceId, call.id))?.receiptUploaded,
      false,
    );
    await first.dispose();

    final second = _coordinator(
      protocol: protocol,
      identities: identities,
      ledger: ledger,
      revoker: revoker,
      executor: executor,
    );
    await second.start(_identity);
    expect(opened, 1, reason: '恢复只补传持久结果，不重复触发本机副作用');
    expect(protocol.receiptCount, 2);
    expect(
      (await ledger.get('alice', _identity.deviceId, call.id))?.receiptUploaded,
      true,
    );
    await second.dispose();
    expect(revoker.revokedUsers, isEmpty);
  });

  test('设备凭据失效时停止轮询、清除账号凭据并撤销本地授权', () async {
    final protocol = _MemoryProtocol(_claimedCall(DateTime.now().toUtc()))
      ..unauthorizedOnClaim = true;
    final identities = _MemoryIdentityStore();
    final ledger = _MemoryLedger();
    final revoker = _MemoryRevoker();
    final executor = LocalCapabilityExecutor(
      policy: const LocalCapabilityPolicy(),
      openUrl: (_) async => true,
      openSettings: () async {},
      openSearch: (_) async {},
      currentUserId: _identity.userId,
      currentDeviceId: _identity.deviceId,
    );
    final coordinator = _coordinator(
      protocol: protocol,
      identities: identities,
      ledger: ledger,
      revoker: revoker,
      executor: executor,
    );

    await coordinator.start(_identity);

    expect(coordinator.identity, isNull);
    expect(coordinator.isPolling, isFalse);
    expect(await identities.read('alice', _identity.deviceId), isNull);
    expect(revoker.revokedUsers, ['alice']);
    await coordinator.dispose();
  });

  test('领取后先等待用户确认，接受后才执行 handler 并回传 done', () async {
    final now = DateTime.now().toUtc();
    final call = _claimedCall(now);
    final protocol = _MemoryProtocol(call)..claimed.add(call);
    final identities = _MemoryIdentityStore();
    final ledger = _MemoryLedger();
    final revoker = _MemoryRevoker();
    var opened = 0;
    var shownCallId = '';
    final executor = LocalCapabilityExecutor(
      policy: const LocalCapabilityPolicy(
        grants: LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
      openUrl: (_) async {
        opened++;
        return true;
      },
      openSettings: () async {},
      openSearch: (_) async {},
      currentUserId: _identity.userId,
      currentDeviceId: _identity.deviceId,
    );
    final coordinator = LocalCapabilityCoordinator(
      api: protocol,
      identities: identities,
      ledger: ledger,
      executor: executor,
      authorizationRevoker: revoker,
      onCommandAvailable: (available) async => shownCallId = available.id,
      pollInterval: const Duration(hours: 1),
    );

    await coordinator.start(_identity);
    await Future<void>.delayed(Duration.zero);
    expect(shownCallId, call.id);
    expect(opened, 0, reason: '领取本身不能绕过逐次用户确认');
    final result = await coordinator.accept(call.id);
    expect(result?.status, LocalCapabilityStatus.done);
    expect(protocol.call.state, LocalCapabilityCallState.done);
    expect(protocol.receiptCount, 1);
    expect(opened, 1);
    await coordinator.dispose();
  });

  test('用户拒绝会持久为 rejected，不触发 handler 或成功回执', () async {
    final call = _claimedCall(DateTime.now().toUtc());
    final protocol = _MemoryProtocol(call)..claimed.add(call);
    final identities = _MemoryIdentityStore();
    final ledger = _MemoryLedger();
    var opened = 0;
    final executor = LocalCapabilityExecutor(
      policy: const LocalCapabilityPolicy(
        grants: LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
      openUrl: (_) async {
        opened++;
        return true;
      },
      openSettings: () async {},
      openSearch: (_) async {},
      currentUserId: _identity.userId,
      currentDeviceId: _identity.deviceId,
    );
    final coordinator = LocalCapabilityCoordinator(
      api: protocol,
      identities: identities,
      ledger: ledger,
      executor: executor,
      authorizationRevoker: _MemoryRevoker(),
      onCommandAvailable: (_) async {},
      pollInterval: const Duration(hours: 1),
    );

    await coordinator.start(_identity);
    await coordinator.reject(call.id, message: '用户本次拒绝');

    final entry = await ledger.get(
      _identity.userId,
      _identity.deviceId,
      call.id,
    );
    expect(protocol.call.state, LocalCapabilityCallState.rejected);
    expect(entry?.resultStatus, LocalCapabilityStatus.rejected.wire);
    expect(entry?.receiptUploaded, isTrue);
    expect(protocol.receiptCount, 0, reason: '拒绝已由 decision 响应持久确认');
    expect(opened, 0);
    await coordinator.dispose();
  });

  test('执行门闩后的崩溃恢复为 unknown，不会再次执行 handler', () async {
    final call = _claimedCall(DateTime.now().toUtc());
    final protocol = _MemoryProtocol(call);
    final identities = _MemoryIdentityStore();
    final ledger = _MemoryLedger();
    final command = call.toCommand(trustedUserId: _identity.userId)!;
    await ledger.recordClaim(
      command: command,
      leaseId: _lease,
      leaseExpiresAt: call.leaseExpiresAt!,
    );
    await ledger.markAccepted(
      _identity.userId,
      _identity.deviceId,
      call.id,
      _lease,
    );
    await ledger.markExecutionStarted(
      _identity.userId,
      _identity.deviceId,
      call.id,
      _lease,
    );
    protocol.call = protocol._withState(LocalCapabilityCallState.confirmed);
    var opened = 0;
    final executor = LocalCapabilityExecutor(
      policy: const LocalCapabilityPolicy(
        grants: LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
      openUrl: (_) async {
        opened++;
        return true;
      },
      openSettings: () async {},
      openSearch: (_) async {},
      currentUserId: _identity.userId,
      currentDeviceId: _identity.deviceId,
    );
    final coordinator = LocalCapabilityCoordinator(
      api: protocol,
      identities: identities,
      ledger: ledger,
      executor: executor,
      authorizationRevoker: _MemoryRevoker(),
      onCommandAvailable: (_) async {},
      pollInterval: const Duration(hours: 1),
    );

    await coordinator.start(_identity);

    final recovered = await ledger.get(
      _identity.userId,
      _identity.deviceId,
      call.id,
    );
    expect(recovered?.resultStatus, LocalCapabilityStatus.unknown.wire);
    expect(recovered?.receiptUploaded, isTrue);
    expect(protocol.call.state, LocalCapabilityCallState.unknown);
    expect(opened, 0);
    expect(protocol.receiptCount, 1);
    await coordinator.dispose();
  });

  test('切换账号先停止并撤销旧账号本地授权', () async {
    final now = DateTime.now().toUtc();
    final oldCall = _claimedCall(now);
    final protocol = _MemoryProtocol(oldCall);
    final identities = _MemoryIdentityStore();
    final ledger = _MemoryLedger();
    final revoker = _MemoryRevoker();
    final executor = LocalCapabilityExecutor(
      policy: const LocalCapabilityPolicy(),
      openUrl: (_) async => true,
      openSettings: () async {},
      openSearch: (_) async {},
      currentUserId: _identity.userId,
      currentDeviceId: _identity.deviceId,
    );
    final coordinator = _coordinator(
      protocol: protocol,
      identities: identities,
      ledger: ledger,
      revoker: revoker,
      executor: executor,
    );
    await coordinator.start(_identity);
    const nextIdentity = LocalCapabilityDeviceIdentity(
      userId: 'bob',
      deviceId: 'lcd_abcdef0123456789abcdef0123456789',
      credential: 'spbd1_other-credential',
    );

    await coordinator.start(nextIdentity);

    expect(coordinator.identity, nextIdentity);
    expect(await identities.read('alice', _identity.deviceId), isNull);
    expect(await identities.read('bob', nextIdentity.deviceId), nextIdentity);
    expect(revoker.revokedUsers, ['alice']);
    await coordinator.dispose();
  });
}
