import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';

import 'auth_interceptor.dart';

/// ChatApi 的端点共用同一个 Dio 实例与错误映射。
class ChatHttp {
  ChatHttp(this._dio);
  final Dio _dio;

  Future<List<int>> download(String path) async {
    try {
      final res = await _dio.get<List<int>>(
        path,
        // 必须显式指定 bytes：默认 ResponseType.json 会拿 markdown/html 去按
        // JSON 解析（二进制直接失败；文本被解析后再序列化会破坏内容）。
        options: Options(responseType: ResponseType.bytes),
      );
      final status = res.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        throw HttpError(status, 'HTTP $status', body: _bodyPreview(res.data));
      }
      return res.data ?? const <int>[];
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  Future<Map<String, dynamic>> upload(
    String endpoint, {
    required String filename,
    String? contentType,
    List<int>? bytes,
    String? path,
    String? relativePath,
  }) async {
    try {
      final mediaType = contentType == null
          ? null
          : DioMediaType.parse(contentType);
      final part = path != null
          ? await MultipartFile.fromFile(
              path,
              filename: filename,
              contentType: mediaType,
            )
          : MultipartFile.fromBytes(
              bytes!,
              filename: filename,
              contentType: mediaType,
            );
      final form = FormData.fromMap({
        'file': part,
        if (relativePath != null) 'relative_path': relativePath,
      });
      final res = await _dio.post<dynamic>(endpoint, data: form);
      return asMap(_unwrap(res));
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  // ==================== 内部 HTTP 辅助 ====================
  //
  // ## 为什么每个辅助都要显式判 4xx
  //
  // `createDio` 的 `validateStatus: (s) => s < 500` 意味着 **4xx 不会抛
  // `DioException`**（只有 5xx 才会走错误拦截器）。若在此处不判状态码，
  // `404 {"error":"..."}` 会被当成成功响应返回，调用方的 `fromJson` 再把
  // 错误体解析成一个**字段全空的对象**——不报错、不抛异常，UI 表现为
  // 「数据莫名是空的」。这与 `http_client.dart` 里「统一转成 SpbError，使调用方
  // 只需 catch 一种类型」的设计意图相违，故在此补齐 4xx 分支。

  /// 把非 2xx 响应转成 [HttpError]；2xx 返回响应体。
  Object? _unwrap(Response<dynamic> res) {
    final status = res.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw HttpError(status, 'HTTP $status', body: _bodyPreview(res.data));
    }
    return res.data;
  }

  /// 响应体预览（截断，避免把整页 HTML 塞进错误对象与日志）。
  static String? _bodyPreview(Object? data) {
    if (data == null) return null;
    final s = data is String ? data : data.toString();
    return s.length > 500 ? '${s.substring(0, 500)}…' : s;
  }

  Future<Object?> get(String path, {Map<String, dynamic>? query}) async {
    try {
      final res = await _dio.get<dynamic>(path, queryParameters: query);
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  Future<Object?> post(
    String path, {
    Map<String, dynamic>? body,
    Map<String, dynamic>? query,
  }) async {
    try {
      final res = await _dio.post<dynamic>(
        path,
        data: body,
        queryParameters: query,
      );
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  Future<Object?> patch(String path, {Map<String, dynamic>? body}) async {
    try {
      final res = await _dio.patch<dynamic>(path, data: body);
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  /// `PUT` 请求。
  ///
  /// ## 为什么必须有这个 helper
  ///
  /// 群级开关（goal-gate / follow-up-suggest / tts）在服务端注册的是 **PUT**
  /// 专用端点（`chat_ext.go:83-89`），不是 PATCH。缺了 `put` 就只能改用
  /// `PATCH /chat/groups/:id` 的 metadata 通道，而那是**整包替换**语义：只提交
  /// `{goal_gate}` 会连带清掉 `metadata.tts` 等其它子系统写入的键（webapp 历史
  /// bug）。PUT 端点服务端做 CAS 读-改-写，既保其它键，也不与并发写者互相覆盖。
  ///
  /// ## 为什么要走 [_unwrap]
  ///
  /// 同 [patch]：`validateStatus` 放行了 <500 的状态码，4xx 不会抛
  /// `DioException`。不补判会把 `400 goal_required` 当成成功。
  Future<Object?> put(String path, {Map<String, dynamic>? body}) async {
    try {
      final res = await _dio.put<dynamic>(path, data: body);
      return _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  Future<void> delete(String path) async {
    try {
      final res = await _dio.delete<dynamic>(path);
      // 返回值用不上，但状态码必须检查：4xx 不会抛 DioException（见上文说明），
      // 不检查会让「删除失败」静默成功。
      _unwrap(res);
    } on DioException catch (e) {
      throw _toSpbError(e);
    }
  }

  /// 把 dio 异常里的 [SpbError] 取出，保留原始错误类型。
  SpbError _toSpbError(DioException e) {
    final inner = e.error;
    if (inner is SpbError) return inner;
    return mapDioError(e);
  }

  /// 把响应体收窄成 JSON 对象；**不是对象就抛 [ParseError]**。
  ///
  /// ## 为什么不再返回 `const {}`
  ///
  /// 返回空 map 会让每个 `Xxx.fromJson(asMap(res))` 得到**字段全空的对象**：
  /// 界面上是「这个对话没有标题 / 没有消息」，不是「出错了」。契约漂移被静默
  /// 降级成一个合法的空模型，用户报障时无从复现，日志里也没有痕迹。
  ///
  /// 本仓库在同一条链路上已经选了「大声失败」（`_unwrap` 对非 2xx 抛
  /// [HttpError]、分页超限抛 [ParseError]），这里是唯一一处相反取向。
  ///
  /// 真实触发面：网关返回 200 + `text/html` 错误页、端点改成返回数组、
  /// 未来某端点改形状而客户端未同步（正是手写契约承认的长期风险）。
  ///
  /// 若某端点确实可能返回空体（204 / `null`），在**那个调用点**显式分支，
  /// 而不是让这个全局 helper 兜底——兜底会把「真没有」和「解析不了」混成一件事。
  static Map<String, dynamic> asMap(Object? v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    throw ParseError(
      '响应不是 JSON 对象（实际类型 ${v.runtimeType}），无法解析为模型',
      raw: v is String ? v : null,
    );
  }
}
