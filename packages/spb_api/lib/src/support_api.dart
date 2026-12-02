import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart';

/// 用户级支持工单 API（`/me/support/cases`）。
///
/// 归属由 Go API 从已认证身份确定；客户端不得传 user id 或 ops 凭据。
/// service-ops 是工单真源；补充和重开须复用同一 requestId 重试。
class SupportApi {
  SupportApi(this._dio);

  final Dio _dio;

  /// `GET /me/support/cases` → `{items: [...]}`。
  Future<List<SupportCase>> list() async {
    final response = await _get('/me/support/cases');
    final items = _asMap(response)['items'];
    if (items is! List) return const [];
    return [
      for (final item in items)
        if (item is Map) SupportCase.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  /// `POST /me/support/cases` → HTTP 202 + 工单对象。
  Future<SupportCase> submit({
    required String subject,
    required String description,
  }) async {
    final response = await _post(
      '/me/support/cases',
      body: {'subject': subject, 'description': description},
    );
    return SupportCase.fromJson(_asMap(response));
  }

  Future<SupportCase> get(String caseRef) async => SupportCase.fromJson(
    _asMap(await _get('/me/support/cases/${Uri.encodeComponent(caseRef)}')),
  );

  Future<SupportCaseMessages> messages(
    String caseRef, {
    int afterId = 0,
  }) async {
    if (afterId < 0) throw ArgumentError.value(afterId, 'afterId');
    return SupportCaseMessages.fromJson(
      _asMap(
        await _get(
          '/me/support/cases/${Uri.encodeComponent(caseRef)}/messages?after_id=$afterId',
        ),
      ),
    );
  }

  Future<SupportCaseMessageResult> writeMessage(
    String caseRef, {
    required String requestId,
    required String body,
    bool reopen = false,
  }) async => SupportCaseMessageResult.fromJson(
    _asMap(
      await _post(
        '/me/support/cases/${Uri.encodeComponent(caseRef)}/${reopen ? 'reopen' : 'messages'}',
        body: {'request_id': requestId, 'body': body},
      ),
    ),
  );

  Future<SupportCaseResolution> resolve(
    String caseRef, {
    required bool resolved,
  }) async => SupportCaseResolution.fromJson(
    _asMap(
      await _post(
        '/me/support/cases/${Uri.encodeComponent(caseRef)}/resolution',
        body: {'verdict': resolved ? 'resolved' : 'not_resolved'},
      ),
    ),
  );

  Future<Object?> _get(String path) async {
    try {
      return _unwrap(await _dio.get<dynamic>(path));
    } on DioException catch (error) {
      throw _toSpbError(error);
    }
  }

  Future<Object?> _post(
    String path, {
    required Map<String, Object?> body,
  }) async {
    try {
      return _unwrap(await _dio.post<dynamic>(path, data: body));
    } on DioException catch (error) {
      throw _toSpbError(error);
    }
  }

  Object? _unwrap(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw HttpError(
        status,
        'HTTP $status',
        body: _bodyPreview(response.data),
      );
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
    return const {};
  }

  static String? _bodyPreview(Object? data) {
    if (data == null) return null;
    final value = data is String ? data : data.toString();
    return value.length > 500 ? '${value.substring(0, 500)}…' : value;
  }
}
