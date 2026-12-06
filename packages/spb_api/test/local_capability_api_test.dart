import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

const _identity = LocalCapabilityDeviceIdentity(
  userId: 'u1',
  deviceId: 'lcd_0123456789abcdef0123456789abcdef',
  credential: 'spbd1_example-secret-not-for-logs',
);

Map<String, Object?> _call({
  String status = 'claimed',
  String? leaseId = 'lcc_0123456789abcdef0123456789abcdef',
  String? capability = 'system.open_url',
  Map<String, Object?>? args = const {'url': 'https://example.com/'},
  String deviceId = 'lcd_0123456789abcdef0123456789abcdef',
  Map<String, Object?>? result,
}) => {
  'id': 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  'device_id': deviceId,
  'group_id': 'g1',
  'turn_id': 't1',
  'capability': capability,
  if (args != null) 'args': args,
  'status': status,
  if (leaseId != null) 'lease_id': leaseId,
  'lease_expires_at': '2026-12-01T12:00:45Z',
  'expires_at': '2026-12-01T12:05:00Z',
  'claim_count': 1,
  'created_at': '2026-12-01T12:00:00Z',
  if (result != null) 'result': result,
};

class _TimeoutOnceAdapter implements HttpClientAdapter {
  int attempts = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    attempts++;
    if (attempts == 1) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.receiveTimeout,
      );
    }
    return ResponseBody.fromString(
      jsonEncode(_call(status: 'done')),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _HeaderObserver extends Interceptor {
  Map<String, dynamic>? headers;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    headers = Map<String, dynamic>.from(options.headers);
    handler.next(options);
  }
}

void main() {
  late Dio dio;
  late DioAdapter adapter;
  late LocalCapabilityApi api;
  late _HeaderObserver observer;

  setUp(() {
    observer = _HeaderObserver();
    final auth = AuthInterceptor(tokenProvider: () async => 'session-token');
    dio = createDio(
      baseUrl: 'https://api.test/pba',
      interceptors: [auth, observer],
    );
    adapter = DioAdapter(dio: dio);
    api = LocalCapabilityApi(dio, delay: (_) async {});
  });

  test('设备领取路由、snake_case DTO 与设备凭据隔离用户 session', () async {
    dio.options.headers.addAll({
      'Authorization': 'inherited-session-token',
      'Cookie': 'session-cookie',
      'X-User-ID': 'inherited-user',
      'X-API-Key': 'inherited-api-key',
    });
    adapter.onPost(
      '/api/local-capabilities/device/calls/claim',
      (server) => server.reply(200, {
        'calls': [_call()],
      }),
      data: {'limit': 3},
    );
    final calls = await api.claim(identity: _identity, limit: 3);
    expect(calls, hasLength(1));
    final call = calls.single;
    expect(call.id, 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
    expect(call.deviceId, _identity.deviceId);
    expect(call.turnId, 't1');
    expect(call.capabilityWire, 'system.open_url');
    expect(call.args?['url'], 'https://example.com/');
    expect(call.leaseId, 'lcc_0123456789abcdef0123456789abcdef');
    expect(
      observer.headers?['X-Local-Capability-Credential'],
      _identity.credential,
    );
    expect(observer.headers?.containsKey('Authorization'), isFalse);
    expect(observer.headers?.containsKey('Cookie'), isFalse);
    expect(observer.headers?.containsKey('X-User-ID'), isFalse);
    expect(observer.headers?.containsKey('X-API-Key'), isFalse);
  });

  test('设备确认与回执使用 snake_case body 并解析服务端状态', () async {
    adapter.onPost(
      '/api/local-capabilities/device/calls/lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/decision',
      (server) => server.reply(200, _call(status: 'confirmed')),
      data: {
        'lease_id': 'lcc_0123456789abcdef0123456789abcdef',
        'decision': 'accepted',
        'message': '',
      },
    );
    final decision = await api.decide(
      identity: _identity,
      callId: 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      leaseId: 'lcc_0123456789abcdef0123456789abcdef',
      decision: 'accepted',
    );
    expect(decision.state, LocalCapabilityCallState.confirmed);

    adapter.onPost(
      '/api/local-capabilities/device/calls/lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/receipt',
      (server) => server.reply(200, _call(status: 'done')),
      data: {
        'lease_id': 'lcc_0123456789abcdef0123456789abcdef',
        'status': 'done',
        'message': '已发起打开链接请求',
      },
    );
    final result = await api.receipt(
      identity: _identity,
      callId: 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      leaseId: 'lcc_0123456789abcdef0123456789abcdef',
      result: const LocalCapabilityResult(
        commandId: 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        status: LocalCapabilityStatus.done,
        detail: '已发起打开链接请求',
      ),
    );
    expect(result.state, LocalCapabilityCallState.done);
  });

  test('设备凭据撤销返回 401，不触发用户 session refresh/logout', () async {
    var refreshCalls = 0;
    var sessionExpiredCalls = 0;
    final auth = AuthInterceptor(
      tokenProvider: () async => 'session-token',
      onUnauthorized: () async {
        refreshCalls++;
        return false;
      },
      onSessionExpired: (_) => sessionExpiredCalls++,
    );
    final deviceDio = createDio(
      baseUrl: 'https://api.test/pba',
      interceptors: [auth],
    );
    final deviceAdapter = DioAdapter(dio: deviceDio);
    final deviceApi = LocalCapabilityApi(deviceDio);
    deviceAdapter.onPost(
      '/api/local-capabilities/device/calls/claim',
      (server) => server.reply(401, {'error': 'unauthorized'}),
      data: {'limit': 5},
    );
    await expectLater(
      deviceApi.claim(identity: _identity),
      throwsA(isA<AuthError>().having((e) => e.statusCode, 'status', 401)),
    );
    expect(refreshCalls, 0);
    expect(sessionExpiredCalls, 0);
  });

  test('回执网络超时后最多用原 lease 安全重试一次', () async {
    final retryDio = Dio(BaseOptions(baseUrl: 'https://api.test/pba'));
    final transport = _TimeoutOnceAdapter();
    retryDio.httpClientAdapter = transport;
    final retryApi = LocalCapabilityApi(retryDio, delay: (_) async {});
    final result = await retryApi.receipt(
      identity: _identity,
      callId: 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      leaseId: 'lcc_0123456789abcdef0123456789abcdef',
      result: const LocalCapabilityResult(
        commandId: 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        status: LocalCapabilityStatus.done,
        detail: 'ok',
      ),
    );
    expect(result.state, LocalCapabilityCallState.done);
    expect(transport.attempts, 2);
    retryDio.close(force: true);
  });

  test('领取响应归属不符失败关闭；等待和领取数量有界', () async {
    adapter.onPost(
      '/api/local-capabilities/device/calls/claim',
      (server) => server.reply(200, {
        'calls': [_call(deviceId: 'other-device')],
      }),
      data: {'limit': 5},
    );
    await expectLater(
      api.claim(identity: _identity),
      throwsA(isA<ParseError>()),
    );
    await expectLater(
      api.getCall(
        callId: 'lcc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        waitMs: 20001,
      ),
      throwsArgumentError,
    );
    await expectLater(
      api.claim(identity: _identity, limit: 11),
      throwsArgumentError,
    );
  });

  test('缺少凭据时不发送设备请求', () async {
    const invalid = LocalCapabilityDeviceIdentity(
      userId: 'u1',
      deviceId: 'lcd_1',
      credential: '',
    );
    await expectLater(api.claim(identity: invalid), throwsA(isA<AuthError>()));
  });

  tearDown(() => dio.close(force: true));
}
