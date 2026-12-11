import 'dart:async';
import 'dart:convert';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'local_capability_executor.dart';
import 'local_capability_ledger.dart';
import 'local_capability_persistence.dart';

/// 当前前台会话的设备调用协调器。
///
/// 先持久化领取与执行开始标记，再向 handler 交付或触发动作；进程在动作中断电
/// 后只上报 `unknown`，不会因重启、重投或 500 条内存账本淘汰而再次执行。
class LocalCapabilityCoordinator {
  LocalCapabilityCoordinator({
    required LocalCapabilityDeviceProtocol api,
    required LocalCapabilityDeviceIdentityStore identities,
    required LocalCapabilityExecutionLedger ledger,
    required LocalCapabilityExecutor executor,
    required LocalCapabilityAuthorizationRevoker authorizationRevoker,
    required Future<void> Function(LocalCapabilityDeviceCall call)
    onCommandAvailable,
    SseClient? sse,
    Duration pollInterval = const Duration(seconds: 30),
  }) : _api = api,
       _identities = identities,
       _ledger = ledger,
       _executor = executor,
       _authorizationRevoker = authorizationRevoker,
       _onCommandAvailable = onCommandAvailable,
       _sse = sse,
       _pollInterval = pollInterval {
    if (pollInterval <= Duration.zero) {
      throw ArgumentError.value(pollInterval, 'pollInterval');
    }
  }

  final LocalCapabilityDeviceProtocol _api;
  final LocalCapabilityDeviceIdentityStore _identities;
  final LocalCapabilityExecutionLedger _ledger;
  final LocalCapabilityExecutor _executor;
  final LocalCapabilityAuthorizationRevoker _authorizationRevoker;
  final Future<void> Function(LocalCapabilityDeviceCall call)?
  _onCommandAvailable;
  final Duration _pollInterval;
  final SseClient? _sse;
  StreamSubscription<SseFrame>? _frameSubscription;
  StreamSubscription<SseState>? _stateSubscription;
  Future<void> _promptQueue = Future<void>.value();
  final Set<String> _pendingPrompts = {};
  final Set<String> _executingCalls = {};
  bool _active = false;
  bool _pollAgain = false;

  LocalCapabilityDeviceIdentity? _identity;
  Timer? _timer;
  int _generation = 0;
  int _startSerial = 0;
  bool _polling = false;
  bool _disposed = false;

  LocalCapabilityDeviceIdentity? get identity => _identity;
  bool get isPolling => _timer != null || _polling;
  int get sessionGeneration => _generation;
  bool get isActive => _active && !_disposed;

  /// 仅在应用前台调用；身份切换会先停旧请求并撤销旧账号的设备凭据与授权。
  Future<void> start(LocalCapabilityDeviceIdentity identity) async {
    if (_disposed) throw StateError('本地能力协调器已关闭');
    if (!identity.isValid) throw const AuthError('设备身份或凭据无效');
    final request = ++_startSerial;
    final previous = _identity;
    await _stop(
      revokePrevious:
          previous != null &&
          (previous.userId != identity.userId ||
              previous.deviceId != identity.deviceId),
      invalidateStarts: false,
    );
    if (_disposed || request != _startSerial) return;
    final generation = ++_generation;
    _identity = identity;
    _active = true;
    _frameSubscription = _sse?.frames.listen(
      _onFrame,
      onError: (Object error) {
        SpbLog.info('本地能力 SSE 暂时断开，等待重连或恢复检查', {
          'error_type': error.runtimeType.toString(),
        });
      },
    );
    _stateSubscription = _sse?.states.listen((state) {
      if (state == SseState.connected && isActive) unawaited(pollOnce());
    });
    await _identities.save(identity);
    if (!_isCurrent(identity, generation)) return;
    await pollOnce();
    if (!_isCurrent(identity, generation)) return;
    _schedule(generation);
  }

  /// 应用回到前台时恢复安全存储中的身份与服务端状态。
  Future<bool> resume(String userId, String deviceId) async {
    if (_disposed) return false;
    final identity = await _identities.read(userId, deviceId);
    if (identity == null || !identity.isValid) return false;
    await start(identity);
    return _identity?.userId == userId && _identity?.deviceId == deviceId;
  }

  /// 前后台切换可暂停轮询但保留身份、授权与账本；不在后台承诺唤醒。
  Future<void> pause() async {
    _active = false;
    _startSerial++;
    _generation++;
    _timer?.cancel();
    _timer = null;
    _polling = false;
    _pollAgain = false;
    await _cancelSseSubscriptions();
  }

  /// 登出、session 失效或用户主动撤销时清掉安全凭据并关闭本地授权。
  Future<void> stopAndRevoke() => _stop(revokePrevious: true);

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _stop(revokePrevious: false);
  }

  Future<void> pollOnce() async {
    final identity = _identity;
    if (identity == null || !isActive) return;
    if (_polling) {
      // 事件可能在领取响应到达前出现：合并成一次后续检查，不丢唤起信号。
      _pollAgain = true;
      return;
    }
    _polling = true;
    final generation = _generation;
    try {
      do {
        _pollAgain = false;
        await recoverPending();
        if (!_isCurrent(identity, generation)) return;
        final calls = await _api.claim(identity: identity);
        if (!_isCurrent(identity, generation)) return;
        for (final call in calls) {
          if (!_isCurrent(identity, generation)) return;
          await _acceptClaim(identity, call, generation);
        }
      } while (_pollAgain && _isCurrent(identity, generation));
    } on AuthError catch (error) {
      if (error.isUnauthorized || error.isForbidden) {
        await _invalidateSession(identity, generation);
      }
    } on HttpError catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        await _invalidateSession(identity, generation);
      } else {
        SpbLog.warn('领取本地能力调用失败', {'status': error.statusCode});
      }
    } on NetworkError catch (error) {
      if (error.retryable) SpbLog.info('本地能力服务暂不可达，稍后重试');
    } on Object catch (error) {
      SpbLog.warn('领取本地能力调用失败', {'error_type': error.runtimeType.toString()});
    } finally {
      if (_generation == generation) _polling = false;
    }
  }

  /// 用户逐次确认后调用；持久化 accepted 与执行开始边界后才触发 handler。
  Future<LocalCapabilityResult?> accept(String callId) async {
    final identity = _identity;
    if (identity == null) return null;
    final generation = _generation;
    final entry = await _ledger.get(identity.userId, identity.deviceId, callId);
    if (!_isCurrent(identity, generation) ||
        entry == null ||
        entry.state != 'claimed') {
      return null;
    }
    final leaseId = entry.leaseId;
    if (leaseId.isEmpty) return null;
    try {
      final pending = await _api.recover(identity: identity, callId: callId);
      if (!_isCurrent(identity, generation) ||
          pending.state != LocalCapabilityCallState.claimed ||
          pending.leaseId != leaseId ||
          pending.leaseExpiresAt == null ||
          !DateTime.now().toUtc().isBefore(pending.leaseExpiresAt!.toUtc())) {
        return null;
      }
      final command = pending.toCommand(trustedUserId: identity.userId);
      if (command == null ||
          LocalCapabilityLedger.fingerprintOf(command) != entry.fingerprint) {
        SpbLog.warn('确认调用 payload 与本机账本不匹配，拒绝执行');
        return null;
      }
      final serverCall = await _api.decide(
        identity: identity,
        callId: callId,
        leaseId: leaseId,
        decision: 'accepted',
      );
      if (!_isCurrent(identity, generation) ||
          serverCall.state != LocalCapabilityCallState.confirmed) {
        return null;
      }
      await _ledger.markAccepted(
        identity.userId,
        identity.deviceId,
        callId,
        leaseId,
      );
      if (!_isCurrent(identity, generation)) return null;
      return await _executeAccepted(identity, command, leaseId, generation);
    } on AuthError catch (error) {
      if (error.isUnauthorized || error.isForbidden) {
        await _invalidateSession(identity, generation);
      }
      rethrow;
    } on HttpError catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        await _invalidateSession(identity, generation);
      }
      rethrow;
    }
  }

  Future<void> reject(String callId, {String message = '用户拒绝执行'}) async {
    final identity = _identity;
    if (identity == null) return;
    final generation = _generation;
    final entry = await _ledger.get(identity.userId, identity.deviceId, callId);
    if (!_isCurrent(identity, generation) ||
        entry == null ||
        entry.state != 'claimed') {
      return;
    }
    final command = entry.command;
    if (command == null) return;
    try {
      final call = await _api.decide(
        identity: identity,
        callId: callId,
        leaseId: entry.leaseId,
        decision: 'rejected',
        message: message,
      );
      if (!_isCurrent(identity, generation)) return;
      final result =
          call.result ??
          LocalCapabilityResult(
            commandId: callId,
            status: LocalCapabilityStatus.rejected,
            detail: message,
          );
      await _ledger.settle(command, entry.leaseId, result);
      if (_isCurrent(identity, generation)) {
        await _ledger.markReceiptUploaded(
          identity.userId,
          identity.deviceId,
          callId,
          entry.leaseId,
        );
      }
    } on AuthError catch (error) {
      if (error.isUnauthorized || error.isForbidden) {
        await _invalidateSession(identity, generation);
      }
      rethrow;
    } on HttpError catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        await _invalidateSession(identity, generation);
      }
      rethrow;
    }
  }

  /// 网络恢复或 UI 重新进入前台时可主动执行；服务端持久状态为恢复真源。
  Future<void> recoverPending() async {
    final identity = _identity;
    if (identity == null || _disposed) return;
    final generation = _generation;
    final entries = await _ledger.unresolved(
      identity.userId,
      identity.deviceId,
    );
    for (final entry in entries) {
      if (!_isCurrent(identity, generation)) return;
      // 本进程仍在等待确认或执行，不能被并行的 SSE 检查误判为崩溃恢复。
      if (_pendingPrompts.contains(entry.callId) ||
          _executingCalls.contains(entry.callId)) {
        continue;
      }
      try {
        final call = await _api.recover(
          identity: identity,
          callId: entry.callId,
        );
        if (!_isCurrent(identity, generation)) return;
        await _reconcile(identity, entry, call, generation);
      } on AuthError catch (error) {
        if (error.isUnauthorized || error.isForbidden) {
          await _invalidateSession(identity, generation);
          return;
        }
      } on HttpError catch (error) {
        if (error.statusCode == 401 || error.statusCode == 403) {
          await _invalidateSession(identity, generation);
          return;
        }
        if (error.statusCode == 404) continue;
        SpbLog.warn('恢复本地能力调用失败', {'status': error.statusCode});
      } on NetworkError catch (error) {
        if (error.retryable) return;
      } on Object catch (error) {
        SpbLog.warn('恢复本地能力调用失败', {'error_type': error.runtimeType.toString()});
      }
    }
  }

  Future<void> _acceptClaim(
    LocalCapabilityDeviceIdentity identity,
    LocalCapabilityDeviceCall call,
    int generation,
  ) async {
    if (!_isCurrent(identity, generation)) return;
    final leaseId = call.leaseId;
    final leaseExpiry = call.leaseExpiresAt;
    if (leaseId == null || leaseExpiry == null) return;
    final command = call.toCommand(trustedUserId: identity.userId);
    if (command == null) {
      await _api.decide(
        identity: identity,
        callId: call.id,
        leaseId: leaseId,
        decision: 'rejected',
        message: '命令格式无效，已拒绝执行',
      );
      return;
    }
    try {
      final entry = await _ledger.recordClaim(
        command: command,
        leaseId: leaseId,
        leaseExpiresAt: leaseExpiry,
      );
      if (_isCurrent(identity, generation) && entry.state == 'claimed') {
        _notifyCommand(identity, call, generation);
      }
    } on LocalCapabilityPayloadConflict {
      if (!_isCurrent(identity, generation)) return;
      await _api.decide(
        identity: identity,
        callId: call.id,
        leaseId: leaseId,
        decision: 'rejected',
        message: '调用 ID 对应的内容发生变化，已拒绝执行',
      );
    }
  }

  Future<void> _reconcile(
    LocalCapabilityDeviceIdentity identity,
    LocalCapabilityLedgerEntry entry,
    LocalCapabilityDeviceCall call,
    int generation,
  ) async {
    if (!_isCurrent(identity, generation)) return;
    final state = entry.state;
    final terminal =
        call.state == LocalCapabilityCallState.done ||
        call.state == LocalCapabilityCallState.failed ||
        call.state == LocalCapabilityCallState.rejected ||
        call.state == LocalCapabilityCallState.expired ||
        call.state == LocalCapabilityCallState.canceled;
    if (terminal) {
      final command = entry.command;
      if (command == null) return;
      await _ledger.settle(
        command,
        entry.leaseId,
        call.result ?? _resultForState(call),
      );
      if (!_isCurrent(identity, generation)) return;
      await _ledger.markReceiptUploaded(
        identity.userId,
        identity.deviceId,
        call.id,
        entry.leaseId,
      );
      return;
    }

    final persistedResult = entry.result;
    if (persistedResult != null &&
        !entry.receiptUploaded &&
        (call.state == LocalCapabilityCallState.confirmed ||
            call.state == LocalCapabilityCallState.unknown)) {
      await _sendReceipt(
        identity,
        call.id,
        entry.leaseId,
        persistedResult,
        generation,
      );
      return;
    }
    if (call.state == LocalCapabilityCallState.unknown) {
      final command = entry.command;
      if (command == null) return;
      if (persistedResult != null) return;
      await _ledger.settle(
        command,
        entry.leaseId,
        call.result ??
            LocalCapabilityResult(
              commandId: call.id,
              status: LocalCapabilityStatus.unknown,
              detail: '设备执行结果未确认',
            ),
      );
      if (_isCurrent(identity, generation)) {
        await _ledger.markReceiptUploaded(
          identity.userId,
          identity.deviceId,
          call.id,
          entry.leaseId,
        );
      }
      return;
    }
    if (state == 'executing') {
      final command = entry.command;
      if (command == null) return;
      final unknown = LocalCapabilityResult(
        commandId: call.id,
        status: LocalCapabilityStatus.unknown,
        detail: '应用重启前执行中断，结果未确认',
      );
      await _ledger.settle(command, entry.leaseId, unknown);
      if (_isCurrent(identity, generation)) {
        await _sendReceipt(
          identity,
          call.id,
          entry.leaseId,
          unknown,
          generation,
        );
      }
      return;
    }

    final remoteCommand = call.toCommand(trustedUserId: identity.userId);
    if (remoteCommand == null ||
        LocalCapabilityLedger.fingerprintOf(remoteCommand) !=
            entry.fingerprint) {
      SpbLog.warn('恢复调用 payload 与本机账本不匹配，拒绝执行');
      return;
    }
    if (call.state == LocalCapabilityCallState.confirmed &&
        (state == 'claimed' || state == 'accepted')) {
      final leaseId = call.leaseId;
      final leaseExpiry = call.leaseExpiresAt;
      if (leaseId == null ||
          leaseId != entry.leaseId ||
          leaseExpiry == null ||
          !DateTime.now().toUtc().isBefore(leaseExpiry.toUtc())) {
        return;
      }
      await _ledger.markAccepted(
        identity.userId,
        identity.deviceId,
        call.id,
        leaseId,
      );
      if (!_isCurrent(identity, generation)) return;
      await _executeAccepted(identity, remoteCommand, leaseId, generation);
      return;
    }
    if (call.state == LocalCapabilityCallState.claimed && state == 'claimed') {
      final leaseId = call.leaseId;
      final leaseExpiry = call.leaseExpiresAt;
      if (leaseId == null || leaseExpiry == null) return;
      final updated = await _ledger.recordClaim(
        command: remoteCommand,
        leaseId: leaseId,
        leaseExpiresAt: leaseExpiry,
      );
      if (_isCurrent(identity, generation) && updated.state == 'claimed') {
        _notifyCommand(identity, call, generation);
      }
    }
  }

  Future<LocalCapabilityResult?> _executeAccepted(
    LocalCapabilityDeviceIdentity identity,
    LocalCapabilityCommand command,
    String leaseId,
    int generation,
  ) async {
    if (!_isCurrent(identity, generation)) return null;
    final started = await _ledger.markExecutionStarted(
      identity.userId,
      identity.deviceId,
      command.id,
      leaseId,
    );
    if (!started || !_isCurrent(identity, generation)) return null;
    _executingCalls.add(command.id);
    try {
      final result = await _executor.execute(command);
      await _ledger.settle(command, leaseId, result);
      if (_isCurrent(identity, generation)) {
        await _sendReceipt(identity, command.id, leaseId, result, generation);
      }
      return result;
    } finally {
      _executingCalls.remove(command.id);
    }
  }

  Future<bool> _sendReceipt(
    LocalCapabilityDeviceIdentity identity,
    String callId,
    String leaseId,
    LocalCapabilityResult result,
    int generation,
  ) async {
    if (!_isCurrent(identity, generation)) return false;
    try {
      await _api.receipt(
        identity: identity,
        callId: callId,
        leaseId: leaseId,
        result: result,
      );
      if (!_isCurrent(identity, generation)) return false;
      await _ledger.markReceiptUploaded(
        identity.userId,
        identity.deviceId,
        callId,
        leaseId,
      );
      return true;
    } on AuthError catch (error) {
      if (error.isUnauthorized || error.isForbidden) {
        await _invalidateSession(identity, generation);
      }
      return false;
    } on HttpError catch (error) {
      if (error.statusCode == 401 || error.statusCode == 403) {
        await _invalidateSession(identity, generation);
        return false;
      }
      SpbLog.warn('设备执行回执暂未上传', {'status': error.statusCode});
      return false;
    } on NetworkError catch (error) {
      if (error.retryable) SpbLog.info('设备执行回执将在恢复连接后重试');
      return false;
    } on Object catch (error) {
      SpbLog.warn('设备执行回执暂未上传', {'error_type': error.runtimeType.toString()});
      return false;
    }
  }

  LocalCapabilityResult _resultForState(LocalCapabilityDeviceCall call) {
    final status = switch (call.state) {
      LocalCapabilityCallState.done => LocalCapabilityStatus.done,
      LocalCapabilityCallState.failed => LocalCapabilityStatus.failed,
      LocalCapabilityCallState.rejected ||
      LocalCapabilityCallState.canceled => LocalCapabilityStatus.rejected,
      LocalCapabilityCallState.expired => LocalCapabilityStatus.expired,
      _ => LocalCapabilityStatus.unknown,
    };
    return LocalCapabilityResult(
      commandId: call.id,
      status: status,
      detail: call.result?.detail ?? '',
    );
  }

  Future<void> _invalidateSession(
    LocalCapabilityDeviceIdentity identity,
    int generation,
  ) async {
    if (!_isCurrent(identity, generation)) return;
    await stopAndRevoke();
  }

  Future<void> _stop({
    required bool revokePrevious,
    bool invalidateStarts = true,
  }) async {
    if (invalidateStarts) _startSerial++;
    final previous = _identity;
    _active = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    _identity = null;
    _polling = false;
    _pollAgain = false;
    await _cancelSseSubscriptions();
    if (!revokePrevious || previous == null) return;
    await _identities.clearForUser(previous.userId);
    await _authorizationRevoker.revokeAllForUser(previous.userId);
  }

  bool _isCurrent(LocalCapabilityDeviceIdentity identity, int generation) =>
      isActive &&
      generation == _generation &&
      _identity?.userId == identity.userId &&
      _identity?.deviceId == identity.deviceId;

  void _onFrame(SseFrame frame) {
    final identity = _identity;
    if (!isActive ||
        identity == null ||
        frame.event != EventTypes.localCapabilityAvailable) {
      return;
    }
    try {
      final json = jsonDecode(frame.data);
      if (json is! Map<String, dynamic>) return;
      final event = ChatEvent.fromJson(json);
      final payload = event.payload;
      if (event.eventType != EventTypes.localCapabilityAvailable ||
          event.userId != identity.userId ||
          payload == null ||
          payload['deviceId'] != identity.deviceId ||
          payload['callId'] is! String ||
          (payload['callId'] as String).trim().isEmpty) {
        return;
      }
      // 只把事件当作唤起信号；不信任事件参数，不绕过设备 claim/lease/确认。
      unawaited(pollOnce());
    } on Object {
      SpbLog.warn('本地能力 SSE 通知格式无效');
    }
  }

  void _notifyCommand(
    LocalCapabilityDeviceIdentity identity,
    LocalCapabilityDeviceCall call,
    int generation,
  ) {
    if (!_pendingPrompts.add(call.id)) return;
    // 等待用户不占用领取/恢复和 runtime 管理操作；多个调用仍逐一展示。
    _promptQueue = _promptQueue
        .then((_) async {
          if (_isCurrent(identity, generation)) {
            await _onCommandAvailable?.call(call);
          }
        })
        .catchError((Object error) {
          SpbLog.warn('本地能力确认处理失败', {
            'error_type': error.runtimeType.toString(),
          });
        })
        .whenComplete(() {
          _pendingPrompts.remove(call.id);
          if (isActive && generation != _generation) unawaited(pollOnce());
        });
  }

  Future<void> _cancelSseSubscriptions() async {
    final frames = _frameSubscription;
    final states = _stateSubscription;
    _frameSubscription = null;
    _stateSubscription = null;
    await frames?.cancel();
    await states?.cancel();
  }

  void _schedule(int generation) {
    _timer?.cancel();
    _timer = Timer(_pollInterval, () async {
      _timer = null;
      if (_disposed || generation != _generation || _identity == null) return;
      await pollOnce();
      if (!_disposed && generation == _generation && _identity != null) {
        _schedule(generation);
      }
    });
  }
}

/// 同一服务端 call ID 不允许绑定到不同的命令 payload。
final class LocalCapabilityPayloadConflict implements Exception {
  const LocalCapabilityPayloadConflict();
}
