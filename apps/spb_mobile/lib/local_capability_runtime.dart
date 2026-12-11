import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

/// 根导航器提供的 UI 回调；缺少确认界面时不会接受调用。
class LocalCapabilityPromptBridge {
  Future<bool?> Function(LocalCapabilityDeviceCall call)? present;
  void Function()? openSettings;
  void Function(String query)? openSearch;
}

class LocalCapabilityRuntimeManager {
  LocalCapabilityRuntimeManager({
    required this._api,
    required this._identities,
    required this._ledger,
    required this._preferences,
    required this._bridge,
    required this._openUrl,
    this._sse,
    this._setSseActive,
  });

  final LocalCapabilityApi _api;
  final LocalCapabilityDeviceStore _identities;
  final LocalCapabilityLedgerStore _ledger;
  final PreferencesStore _preferences;
  final LocalCapabilityPromptBridge _bridge;
  final LocalUrlOpener _openUrl;
  final SseClient? _sse;
  final Future<void> Function(String userId, bool active)? _setSseActive;
  final Map<String, _LocalCapabilityRuntime> _runtimes = {};
  final Map<String, Future<void>> _operations = {};
  bool _foreground = true;
  bool _disposed = false;

  Future<void> reconcile(String userId, LocalCapabilityGrants grants) =>
      _serialize(userId, () => _reconcile(userId, grants));

  Future<void> _reconcile(String userId, LocalCapabilityGrants grants) async {
    if (_disposed || userId.trim().isEmpty) return;
    final existing = _runtimes[userId];
    if (existing != null) {
      existing.executor.updatePolicy(LocalCapabilityPolicy(grants: grants));
      existing.grants = grants;
      if (grants.capabilities.isEmpty || !_foreground) {
        await existing.coordinator.pause();
        await _setSseActive?.call(userId, false);
      } else if (!existing.coordinator.isActive) {
        await _startRuntime(existing);
      } else {
        await existing.coordinator.pollOnce();
      }
      return;
    }
    if (grants.capabilities.isEmpty) return;

    var identities = await _identities.listForUser(userId);
    LocalCapabilityDeviceIdentity? identity = identities.isEmpty
        ? null
        : identities.first;
    if (identity == null || !identity.isValid) {
      final key = List<int>.generate(
        32,
        (_) => Random.secure().nextInt(256),
      ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
      final enrollment = await _api.registerDevice(
        userId: userId,
        name: 'PartyB ${Platform.operatingSystem}',
        platform: Platform.operatingSystem,
        idempotencyKey: key,
      );
      identity = enrollment.identity;
      if (identity == null) {
        throw const FormatException('设备注册未返回可用凭据');
      }
      await _identities.save(identity);
      identities = [identity];
    }
    if (_disposed) return;

    final executor = LocalCapabilityExecutor(
      policy: LocalCapabilityPolicy(grants: grants),
      openUrl: _openUrl,
      openSettings: () async {
        final open = _bridge.openSettings;
        if (open == null) throw StateError('设置页 handler 未装配');
        open();
      },
      openSearch: (query) async {
        final open = _bridge.openSearch;
        if (open == null) throw StateError('搜索页 handler 未装配');
        open(query);
      },
      currentUserId: userId,
      currentDeviceId: identity.deviceId,
    );
    late final LocalCapabilityCoordinator coordinator;
    coordinator = LocalCapabilityCoordinator(
      api: _api,
      sse: _sse,
      identities: _identities,
      ledger: _ledger,
      executor: executor,
      authorizationRevoker: LocalCapabilityGrantsStore.forUser(
        _preferences,
        userId,
      ),
      onCommandAvailable: (call) async {
        final present = _bridge.present;
        if (present == null) return;
        final generation = coordinator.sessionGeneration;
        final decision = await present(call);
        if (!_foreground ||
            !coordinator.isActive ||
            generation != coordinator.sessionGeneration) {
          return;
        }
        if (decision == true) {
          await coordinator.accept(call.id);
        } else if (decision == false &&
            DateTime.now().toUtc().isBefore(call.expiresAt.toUtc())) {
          await coordinator.reject(call.id);
        }
      },
    );
    final runtime = _LocalCapabilityRuntime(
      identity: identity,
      executor: executor,
      coordinator: coordinator,
      grants: grants,
    );
    _runtimes[userId] = runtime;
    if (_foreground) {
      await _startRuntime(runtime);
    } else {
      await coordinator.pause();
    }
  }

  Future<void> revoke(String userId) =>
      _serialize(userId, () => _revoke(userId));

  Future<void> _revoke(String userId) async {
    final runtime = _runtimes.remove(userId);
    await _setSseActive?.call(userId, false);
    if (runtime != null) {
      await runtime.coordinator.stopAndRevoke();
      await runtime.coordinator.dispose();
    } else {
      await _identities.clearForUser(userId);
      await LocalCapabilityGrantsStore.forUser(
        _preferences,
        userId,
      ).revokeAllForUser(userId);
    }
  }

  Future<void> _startRuntime(_LocalCapabilityRuntime runtime) async {
    await runtime.coordinator.start(runtime.identity);
    if (_foreground && runtime.coordinator.isActive) {
      try {
        await _setSseActive?.call(runtime.identity.userId, true);
      } on Object catch (error) {
        SpbLog.warn('本地能力 SSE 暂不可用，保留恢复检查', {
          'error_type': error.runtimeType.toString(),
        });
      }
    }
  }

  Future<void> setForeground(bool foreground) async {
    _foreground = foreground;
    for (final runtime in _runtimes.values.toList(growable: false)) {
      if (!foreground) {
        await runtime.coordinator.pause();
        await _setSseActive?.call(runtime.identity.userId, false);
      } else if (runtime.grants.capabilities.isNotEmpty &&
          !runtime.coordinator.isActive) {
        await _startRuntime(runtime);
      }
    }
  }

  Future<void> _serialize(String userId, Future<void> Function() action) async {
    final previous = _operations[userId] ?? Future<void>.value();
    final operation = previous.catchError((Object _) {}).then((_) => action());
    _operations[userId] = operation;
    try {
      await operation;
    } finally {
      if (identical(_operations[userId], operation)) {
        unawaited(_operations.remove(userId));
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await Future.wait(
      _operations.values.map(
        (operation) => operation.catchError((Object _) {}),
      ),
    );
    _disposed = true;
    final runtimes = _runtimes.values.toList(growable: false);
    _runtimes.clear();
    await Future.wait(
      runtimes.map((runtime) async {
        await runtime.coordinator.dispose();
        await _setSseActive?.call(runtime.identity.userId, false);
      }),
    );
  }
}

class _LocalCapabilityRuntime {
  _LocalCapabilityRuntime({
    required this.identity,
    required this.executor,
    required this.coordinator,
    required this.grants,
  });
  final LocalCapabilityDeviceIdentity identity;
  final LocalCapabilityExecutor executor;
  final LocalCapabilityCoordinator coordinator;
  LocalCapabilityGrants grants;
}
