import 'dart:async';

import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'auth_interceptor.dart';

/// PartyB 语音转写 API。
class SpeechApi {
  SpeechApi(this._dio);

  final Dio _dio;

  /// 将完整音频文件上传到 Go API，由服务端调用 Workers AI 转写。
  ///
  /// [cancelToken] 用于用户取消（离开页面、切账号、开始下一句）。
  /// [totalBudget] 是整次请求的硬预算：到点会取消上传并把错误固定为
  /// `语音转写超过 N 毫秒预算`，不默默让 90/120 秒默认值拉长交互。两者都不传
  /// 时行为与旧调用完全一致。
  Future<SpeechTranscription> transcribe({
    required List<int> audio,
    required String filename,
    required String contentType,
    CancelToken? cancelToken,
    Duration? totalBudget,
  }) async {
    if (totalBudget != null && totalBudget <= Duration.zero) {
      throw ArgumentError.value(totalBudget, 'totalBudget', '必须为正');
    }
    CancelToken? owned;
    Timer? budgetTimer;
    String? budgetMessage;
    if (totalBudget != null) {
      owned = CancelToken();
      final budget = totalBudget;
      budgetMessage = '语音转写超过 ${budget.inMilliseconds} 毫秒预算';
      budgetTimer = Timer(budget, () {
        if (!owned!.isCancelled) owned.cancel(budgetMessage);
      });
      // 调用方取消时同样中止本次请求；两个 token 只要一个生效。
      final external = cancelToken;
      if (external != null) {
        unawaited(
          external.whenCancel.then((_) {
            if (!owned!.isCancelled) owned.cancel('调用方取消语音转写');
          }),
        );
      }
    }
    try {
      final response = await _dio.post<dynamic>(
        '/api/speech/transcriptions',
        data: FormData.fromMap({
          'audio': MultipartFile.fromBytes(
            audio,
            filename: filename,
            contentType: DioMediaType.parse(contentType),
          ),
        }),
        cancelToken: owned ?? cancelToken,
        options: Options(
          sendTimeout: totalBudget ?? const Duration(seconds: 90),
          receiveTimeout: totalBudget ?? const Duration(seconds: 120),
        ),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        throw HttpError(status, '语音转写请求失败', body: _bodyPreview(response.data));
      }
      return SpeechTranscription.fromJson(_asMap(response.data));
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel && budgetMessage != null) {
        throw NetworkError(budgetMessage, cause: error, retryable: false);
      }
      throw mapDioError(error);
    } finally {
      budgetTimer?.cancel();
    }
  }

  Map<String, dynamic> _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    throw ParseError('语音转写响应不是 JSON 对象', raw: value is String ? value : null);
  }

  String? _bodyPreview(Object? data) {
    if (data == null) return null;
    final body = data is String ? data : data.toString();
    return body.length > 500 ? '${body.substring(0, 500)}…' : body;
  }
}
