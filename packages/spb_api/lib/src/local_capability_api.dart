import 'dart:async';

import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart';

/// 可注入的设备调用协议，domain 通过此接口驱动领取、恢复、决策与回执。
abstract interface class LocalCapabilityDeviceProtocol {
  Future<List<LocalCapabilityDeviceCall>> claim({
    required LocalCapabilityDeviceIdentity identity,
    int limit = 5,
  });

  Future<LocalCapabilityDeviceCall> recover({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
  });

  Future<LocalCapabilityDeviceCall> decide({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required String decision,
    String message = '',
  });

  Future<LocalCapabilityDeviceCall> receipt({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required LocalCapabilityResult result,
  });
}

/// 设备登记与本地能力持久调用的 Go API 客户端。
///
/// 管理端点使用当前用户会话；设备端点只携带已安全保存的设备凭据，不让
/// `AuthInterceptor` 注入或刷新用户会话令牌。
class LocalCapabilityApi implements LocalCapabilityDeviceProtocol {
  LocalCapabilityApi(
    this._dio, {
    Dio? deviceDio,
    Future<void> Function(Duration duration)? delay,
  }) : _deviceDio = deviceDio ?? _dio,
       _delay = delay ?? Future<void>.delayed;

  final Dio _dio;
  final Dio _deviceDio;
  final Future<void> Function(Duration duration) _delay;

  static const String _deviceCredentialHeader = 'X-Local-Capability-Credential';
  static const String _skipSessionAuthKey = 'spb_skip_session_auth';
  static const String _devicesPath = '/me/local-capability/devices';
  static const String _deviceCallsPath = '/api/local-capabilities/device/calls';
  static const String _userCallsPath = '/open/local-capabilities/calls';

  /// 登录用户登记设备；幂等键必须由调用方生成并在网络重试时复用。
  Future<LocalCapabilityDeviceEnrollment> registerDevice({
    required String userId,
    required String name,
    required String platform,
    required String idempotencyKey,
  }) async {
    final data = await _request(
      _dio,
      () => _dio.post<dynamic>(
        _devicesPath,
        data: {'name': name, 'platform': platform},
        options: Options(headers: {'Idempotency-Key': idempotencyKey}),
      ),
    );
    return LocalCapabilityDeviceEnrollment.fromJson(
      _asMap(data),
      userId: userId,
    );
  }

  Future<List<LocalCapabilityDevice>> listDevices() async {
    final data = await _request(_dio, () => _dio.get<dynamic>(_devicesPath));
    final raw = _asMap(data)['devices'];
    if (raw is! List) throw const ParseError('设备列表响应格式无效');
    return <LocalCapabilityDevice>[
      for (final item in raw)
        if (item is Map)
          LocalCapabilityDevice.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  Future<void> revokeDevice(String deviceId) async {
    await _request(
      _dio,
      () => _dio.delete<dynamic>(
        '$_devicesPath/${Uri.encodeComponent(deviceId)}',
      ),
    );
  }

  /// 显式轮换后，调用方必须立即持久化新凭据；旧凭据会立刻失效。
  Future<LocalCapabilityDeviceEnrollment> rotateDeviceCredential({
    required String userId,
    required String deviceId,
  }) async {
    final data = await _request(
      _dio,
      () => _dio.post<dynamic>(
        '$_devicesPath/${Uri.encodeComponent(deviceId)}/credential',
      ),
    );
    final map = _asMap(data);
    return LocalCapabilityDeviceEnrollment.fromJson({
      'device': map['device'],
      'credential': map['credential'],
      'credential_issued': true,
    }, userId: userId);
  }

  /// 前台领取最多 10 条命令。领取不自动重试，避免丢失首次响应产生的 lease。
  @override
  Future<List<LocalCapabilityDeviceCall>> claim({
    required LocalCapabilityDeviceIdentity identity,
    int limit = 5,
    CancelToken? cancelToken,
  }) async {
    _requireIdentity(identity);
    if (limit < 1 || limit > 10) {
      throw ArgumentError.value(limit, 'limit', '必须在 1 到 10 之间');
    }
    final data = await _request(
      _deviceDio,
      () => _deviceDio.post<dynamic>(
        '$_deviceCallsPath/claim',
        data: {'limit': limit},
        cancelToken: cancelToken,
        options: _deviceOptions(identity),
      ),
    );
    final raw = _asMap(data)['calls'];
    if (raw is! List) throw const ParseError('设备领取响应格式无效');
    final calls = <LocalCapabilityDeviceCall>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final call = LocalCapabilityDeviceCall.fromJson(
        Map<String, dynamic>.from(item),
      );
      if (call.deviceId != identity.deviceId) {
        throw const ParseError('领取响应包含其它设备的调用');
      }
      calls.add(call);
    }
    return calls;
  }

  /// 恢复该设备自己的调用；只允许服务端返回与本机登记身份匹配的 DTO。
  @override
  Future<LocalCapabilityDeviceCall> recover({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    CancelToken? cancelToken,
  }) async {
    _requireIdentity(identity);
    final data = await _retrySafe(
      () => _deviceDio.get<dynamic>(
        '$_deviceCallsPath/${Uri.encodeComponent(callId)}',
        cancelToken: cancelToken,
        options: _deviceOptions(identity),
      ),
    );
    final call = LocalCapabilityDeviceCall.fromJson(_asMap(data));
    if (call.deviceId != identity.deviceId) {
      throw const ParseError('设备恢复响应归属不匹配');
    }
    return call;
  }

  @override
  Future<LocalCapabilityDeviceCall> decide({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required String decision,
    String message = '',
    CancelToken? cancelToken,
  }) async {
    _requireIdentity(identity);
    if (decision != 'accepted' && decision != 'rejected') {
      throw ArgumentError.value(decision, 'decision');
    }
    final data = await _retrySafe(
      () => _deviceDio.post<dynamic>(
        '$_deviceCallsPath/${Uri.encodeComponent(callId)}/decision',
        data: {'lease_id': leaseId, 'decision': decision, 'message': message},
        cancelToken: cancelToken,
        options: _deviceOptions(identity),
      ),
    );
    return _parseDeviceCall(data, identity);
  }

  /// 回执是同 lease 幂等操作，因此网络超时后最多安全重试一次。
  @override
  Future<LocalCapabilityDeviceCall> receipt({
    required LocalCapabilityDeviceIdentity identity,
    required String callId,
    required String leaseId,
    required LocalCapabilityResult result,
    CancelToken? cancelToken,
  }) async {
    _requireIdentity(identity);
    if (result.commandId != callId) {
      throw ArgumentError('回执调用 ID 与路径不一致');
    }
    final data = await _retrySafe(
      () => _deviceDio.post<dynamic>(
        '$_deviceCallsPath/${Uri.encodeComponent(callId)}/receipt',
        data: {
          'lease_id': leaseId,
          'status': result.status.wire,
          'message': result.detail,
        },
        cancelToken: cancelToken,
        options: _deviceOptions(identity),
      ),
    );
    return _parseDeviceCall(data, identity);
  }

  /// 查询技能调用原结果。此接口需要平台 API Key，不使用设备凭据。
  Future<LocalCapabilityDeviceCall> getCall({
    required String callId,
    int waitMs = 0,
    CancelToken? cancelToken,
  }) async {
    if (waitMs < 0 || waitMs > 20000) {
      throw ArgumentError.value(waitMs, 'waitMs', '必须在 0 到 20000 之间');
    }
    final data = await _retrySafe(
      () => _dio.get<dynamic>(
        '$_userCallsPath/${Uri.encodeComponent(callId)}',
        queryParameters: {'wait_ms': waitMs},
        cancelToken: cancelToken,
      ),
    );
    return LocalCapabilityDeviceCall.fromJson(_asMap(data));
  }

  Future<LocalCapabilityDeviceCall> cancelCall(String callId) async {
    final data = await _request(
      _dio,
      () => _dio.post<dynamic>(
        '$_userCallsPath/${Uri.encodeComponent(callId)}/cancel',
      ),
    );
    return LocalCapabilityDeviceCall.fromJson(_asMap(data));
  }

  Future<Object?> _retrySafe(Future<Response<dynamic>> Function() send) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return _unwrap(await send());
      } on DioException catch (error) {
        final mapped = _toSpbError(error);
        if (attempt != 0 || mapped is! NetworkError || !mapped.retryable) {
          throw mapped;
        }
        await _delay(const Duration(milliseconds: 200));
      }
    }
  }

  Future<Object?> _request(
    Dio dio,
    Future<Response<dynamic>> Function() send,
  ) async {
    try {
      return _unwrap(await send());
    } on DioException catch (error) {
      throw _toSpbError(error);
    }
  }

  Options _deviceOptions(LocalCapabilityDeviceIdentity identity) => Options(
    headers: {_deviceCredentialHeader: identity.credential},
    extra: const {_skipSessionAuthKey: true},
  );

  LocalCapabilityDeviceCall _parseDeviceCall(
    Object? data,
    LocalCapabilityDeviceIdentity identity,
  ) {
    final call = LocalCapabilityDeviceCall.fromJson(_asMap(data));
    if (call.deviceId != identity.deviceId) {
      throw const ParseError('设备调用响应归属不匹配');
    }
    return call;
  }

  void _requireIdentity(LocalCapabilityDeviceIdentity identity) {
    if (!identity.isValid) throw const AuthError('设备身份或凭据无效');
  }

  Object? _unwrap(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw HttpError(status, 'HTTP $status');
    }
    return response.data;
  }

  SpbError _toSpbError(DioException error) {
    final inner = error.error;
    if (inner is SpbError) return inner;
    return mapDioError(error);
  }

  static Map<String, dynamic> _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    throw const ParseError('设备 API 响应不是 JSON 对象');
  }
}
