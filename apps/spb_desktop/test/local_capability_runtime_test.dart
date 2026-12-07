import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_desktop/providers.dart' as app;
import 'package:spb_api/spb_api.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

import 'package:spb_desktop/local_capability_runtime.dart';

const _identity = LocalCapabilityDeviceIdentity(
  userId: 'test-user',
  deviceId: 'test-device',
  credential: 'spbd1_runtime-test',
);
const _grants = LocalCapabilityGrants({LocalCapability.systemOpenUrl});

class _Devices extends LocalCapabilityDeviceStore {
  final identities = <LocalCapabilityDeviceIdentity>[_identity];
  @override
  Future<List<LocalCapabilityDeviceIdentity>> listForUser(
    String userId,
  ) async => identities.where((identity) => identity.userId == userId).toList();
  @override
  Future<void> save(LocalCapabilityDeviceIdentity identity) async {}
  @override
  Future<void> clearForUser(String userId) async =>
      identities.removeWhere((identity) => identity.userId == userId);
}

class _Sse extends SseClient {
  _Sse() : super(dio: Dio(), baseUrl: 'https://fake.invalid');
  final events = StreamController<SseFrame>.broadcast();
  final connections = StreamController<SseState>.broadcast();
  @override
  Stream<SseFrame> get frames => events.stream;
  @override
  Stream<SseState> get states => connections.stream;
  final connectedPaths = <String>[];
  @override
  Future<void> connect({required String path, String? initialCursor}) async {
    connectedPaths.add(path);
  }

  void available() => events.add(
    SseFrame(
      event: EventTypes.localCapabilityAvailable,
      id: 'event1',
      data: jsonEncode({
        'eventId': 'event1',
        'eventType': EventTypes.localCapabilityAvailable,
        'userId': _identity.userId,
        'groupId': 'unfocused-group',
        'payload': {'callId': 'call1', 'deviceId': _identity.deviceId},
      }),
    ),
  );
  @override
  Future<void> dispose() async {
    await events.close();
    await connections.close();
    await super.dispose();
  }
}

class _Api extends LocalCapabilityApi {
  _Api() : super(Dio());
  int claims = 0;
  bool pending = false;
  LocalCapabilityCallState state = LocalCapabilityCallState.claimed;
  final received = Completer<void>();
  final createdAt = DateTime.now().toUtc();
  LocalCapabilityDeviceCall get call => LocalCapabilityDeviceCall(
    id: 'call1',
    deviceId: _identity.deviceId,
    turnId: 'turn1',
    groupId: 'group1',
    capabilityWire: LocalCapability.systemOpenUrl.wire,
    args: const {'url': 'https://example.com/'},
    state: state,
    leaseId: 'lease1',
    leaseExpiresAt: createdAt.add(const Duration(seconds: 45)),
    createdAt: createdAt,
    expiresAt: createdAt.add(const Duration(minutes: 5)),
  );
  @override
  Future<List<LocalCapabilityDeviceCall>> claim({
    required LocalCapabilityDeviceIdentity identity,
    int limit = 5,
    CancelToken? cancelToken,
  }) async {
    claims++;
    if (!pending) return [];
    pending = false;
    return [call];
  }

  @override
  Future<LocalCapabilityDeviceCall> recover({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    CancelToken? cancelToken,
  }) async => call;
  @override
  Future<LocalCapabilityDeviceCall> decide({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required String decision,
    String message = '',
    CancelToken? cancelToken,
  }) async {
    state = decision == 'accepted'
        ? LocalCapabilityCallState.confirmed
        : LocalCapabilityCallState.rejected;
    return call;
  }

  @override
  Future<LocalCapabilityDeviceCall> receipt({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required LocalCapabilityResult result,
    CancelToken? cancelToken,
  }) async {
    state = LocalCapabilityCallState.done;
    if (!received.isCompleted) received.complete();
    return call;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Api api;
  late _Sse sse;
  late _Devices devices;
  late LocalCapabilityPromptBridge bridge;
  late LocalCapabilityRuntimeManager manager;
  late List<bool> streamActive;
  var opened = 0;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    api = _Api();
    sse = _Sse();
    devices = _Devices();
    bridge = LocalCapabilityPromptBridge();
    streamActive = [];
    opened = 0;
    manager = LocalCapabilityRuntimeManager(
      api: api,
      identities: devices,
      ledger: LocalCapabilityLedgerStore(db),
      preferences: PreferencesStore(db),
      bridge: bridge,
      sse: sse,
      setSseActive: (userId, active) async => streamActive.add(active),
      openUrl: (_) async {
        opened++;
        return true;
      },
    );
  });
  tearDown(() async {
    await manager.dispose();
    await sse.dispose();
    await db.close();
  });

  test('SSE 到达立即领取并确认执行，复用用户连接且重放不重复执行', () async {
    final shown = Completer<void>();
    final decision = Completer<bool?>();
    bridge.present = (_) {
      shown.complete();
      return decision.future;
    };
    await manager.reconcile(_identity.userId, _grants);
    expect(streamActive, [true]);
    api.pending = true;
    sse.available();
    await shown.future.timeout(const Duration(seconds: 1));
    expect(opened, 0);
    decision.complete(true);
    await api.received.future.timeout(const Duration(seconds: 1));
    expect(opened, 1);
    sse.available();
    await Future<void>.delayed(Duration.zero);
    expect(opened, 1);
  });

  test('确认弹窗不阻塞撤销，撤销后的迟到确认不会执行', () async {
    final shown = Completer<void>();
    final decision = Completer<bool?>();
    bridge.present = (_) {
      shown.complete();
      return decision.future;
    };
    api.pending = true;
    await manager
        .reconcile(_identity.userId, _grants)
        .timeout(const Duration(seconds: 1));
    await shown.future;
    await manager.revoke(_identity.userId).timeout(const Duration(seconds: 1));
    expect(streamActive, [true, false]);
    expect(devices.identities, isEmpty);
    decision.complete(true);
    await Future<void>.delayed(Duration.zero);
    expect(opened, 0);
    expect(api.state, LocalCapabilityCallState.claimed);
  });

  test('后台 reconcile 不重启领取或 SSE，前台恢复立即检查', () async {
    await manager.reconcile(_identity.userId, _grants);
    await manager.setForeground(false);
    final claims = api.claims;
    await manager.reconcile(_identity.userId, _grants);
    sse.available();
    await Future<void>.delayed(Duration.zero);
    expect(api.claims, claims);
    expect(streamActive.last, isFalse);
    await manager.setForeground(true);
    expect(api.claims, claims + 1);
    expect(streamActive.last, isTrue);
  });

  test('生产 provider 在无对话页时持有并建立共享 SSE，暂停后释放', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await LocalCapabilityDeviceStore().save(_identity);
    final dio = Dio();
    final adapter = DioAdapter(dio: dio);
    adapter.onPost(
      '/api/local-capabilities/device/calls/claim',
      (server) => server.reply(200, {'calls': <Object?>[]}),
    );
    final container = ProviderContainer(
      overrides: [
        app.dioProvider.overrideWithValue(dio),
        app.appDatabaseProvider.overrideWithValue(db),
        app.sseClientProvider.overrideWithValue(sse),
        app.chatStreamControllerProvider.overrideWith((ref, userId) {
          final controller = ChatStreamController(
            sse: sse,
            api: ChatApi(dio),
            userId: userId,
          );
          ref.onDispose(controller.dispose);
          return controller;
        }),
      ],
    );
    final production = container.read(
      app.localCapabilityRuntimeManagerProvider,
    );
    try {
      await production.reconcile(_identity.userId, _grants);
      await container.pump();
      expect(sse.connectedPaths, ['/users/${_identity.userId}/chat/stream']);
      expect(
        container.exists(app.chatStreamControllerProvider(_identity.userId)),
        isTrue,
      );
      await production.setForeground(false);
      await container.pump();
      expect(
        container.exists(app.chatStreamControllerProvider(_identity.userId)),
        isFalse,
      );
    } finally {
      await production.dispose();
      container.dispose();
      FlutterSecureStorage.setMockInitialValues({});
    }
  });

  test('关闭全部授权停止 SSE 与领取', () async {
    await manager.reconcile(_identity.userId, _grants);
    await manager.reconcile(
      _identity.userId,
      const LocalCapabilityGrants.none(),
    );
    final claims = api.claims;
    sse.available();
    sse.connections.add(SseState.connected);
    await Future<void>.delayed(Duration.zero);
    expect(api.claims, claims);
    expect(streamActive.last, isFalse);
  });
}
