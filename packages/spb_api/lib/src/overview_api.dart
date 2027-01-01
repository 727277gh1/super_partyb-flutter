import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart';
import 'chat_http.dart';

/// 工作概览 API（`/me/overview`）。
///
/// 真源：`super_partyb/apps/go-api/internal/server/me_overview.go`；契约见
/// `docs/api-contract.md` §5.7.2。用户级端点，与 `ChatApi` 的对话语义无关，
/// 故单独一个类（同 `NoticesApi` 的取舍）。
class OverviewApi {
  OverviewApi(this._dio);

  final Dio _dio;

  /// `GET /me/overview` —— 概览首页的权威计数与 `generated_at`。
  ///
  /// **404 归一成 null**：旧服务端没有这个端点。客户端必须能退回「窗口内
  /// 合成」的旧路径（满页时只能写「至少 N」），所以这里把 404 当「不支持」
  /// 而不是错误——与 `NoticesApi.markRead` 的 404 处理同一取向。
  ///
  /// 其它非 2xx 抛 [HttpError]；响应缺 `attention`/`works`/`completed_turns`
  /// 或缺可解析的 `generated_at` 时抛 [ParseError]（`MeOverview.fromJson` 的
  /// [FormatException] 转成它，调用方按「计数不可用」处理，不编造 0）。
  Future<MeOverview?> meOverview() async {
    final Response<dynamic> res;
    try {
      res = await _dio.get<dynamic>('/me/overview');
    } on DioException catch (e) {
      final inner = e.error;
      if (inner is SpbError) throw inner;
      throw mapDioError(e);
    }
    final status = res.statusCode ?? 0;
    if (status == 404) return null;
    if (status < 200 || status >= 300) {
      throw HttpError(status, 'HTTP $status');
    }
    try {
      return MeOverview.fromJson(ChatHttp.asMap(res.data));
    } on FormatException catch (e) {
      // FormatException.message 是 dynamic（历史签名），显式收窄成字符串。
      final String msg = e.message.toString();
      final data = res.data;
      throw ParseError(
        msg.isEmpty ? '/me/overview 响应格式不符合契约' : msg,
        raw: data is String ? data : null,
      );
    }
  }
}
