/// 连续语音决策 HTTP 客户端（`POST /api/voice/decisions`）。
///
/// 契约真源：SPBF `docs/api-contract.md`（服务端实现在
/// `super_partyb/apps/go-api/internal/server/voice_decision.go`）。
///
/// 本文件只做「发请求 + 解析 + 固定错误映射」：
/// - 不决定是否发送、不改写草稿、不保存候选（那是 `spb_domain` 的职责）；
/// - 错误只映射到固定类别，**不**把响应体/上游 message 拼进异常文案；
/// - 响应关联字段（session/utterance/base_revision）必须与请求一致，否则按
///   `invalidOutput` 拒绝——迟到的决策不能作用到别的草稿版本。
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:spb_models/spb_models.dart';

/// 固定错误类别（服务端只暴露 `{"code": "..."}`）。
enum VoiceErrorCategory {
  invalidRequest,
  notAuthenticated,
  forbidden,
  tooLarge,
  rateLimited,
  busy,
  notConfigured,
  timeout,
  upstream,
  invalidOutput,
  canceled,
  unknown,
}

/// 决策失败。文案固定，绝不携带上游响应片段。
class VoiceApiException implements Exception {
  const VoiceApiException(this.category, {this.statusCode});

  final VoiceErrorCategory category;
  final int? statusCode;

  String get message => switch (category) {
    VoiceErrorCategory.invalidRequest => '语音请求不合法，请重试',
    VoiceErrorCategory.notAuthenticated => '登录已过期，请重新登录',
    VoiceErrorCategory.forbidden => '当前登录方式不支持语音决策',
    VoiceErrorCategory.tooLarge => '语音文本超过长度限制',
    VoiceErrorCategory.rateLimited => '语音请求过于频繁，请稍后重试',
    VoiceErrorCategory.busy => '上一句语音还在处理中，请稍候',
    VoiceErrorCategory.notConfigured => '语音理解服务未配置，请联系管理员',
    VoiceErrorCategory.timeout => '语音理解超时，请重试或手动输入',
    VoiceErrorCategory.upstream => '语音理解服务暂时不可用，请稍后重试',
    VoiceErrorCategory.invalidOutput => '语音理解结果异常，请重试',
    VoiceErrorCategory.canceled => '语音请求已取消',
    VoiceErrorCategory.unknown => '语音请求失败，请重试',
  };

  @override
  String toString() => 'VoiceApiException(${category.name}, $statusCode)';
}

/// 决策客户端。与普通业务请求共用登录态与 endpoint 健康检查（注入同一 Dio）。
class VoiceDecisionApi {
  VoiceDecisionApi(this._dio);

  final Dio _dio;

  /// 单次决策的总预算（含重试/退避）。契约初始值 5 秒。
  static const Duration defaultBudget = Duration(seconds: 5);

  /// 免手两阶段决策预算：Jev 5 秒 + LLM fallback 15 秒，另留 5 秒网络余量。
  /// 21 秒会与最坏路径的 ~20 秒贴边，服务端刚返回 200 就被客户端取消。
  static const Duration actionBudget = Duration(seconds: 25);

  /// 发起一次决策。
  ///
  /// [cancelToken] 用于用户取消（离页、切账号、开始下一句）；[totalBudget]
  /// 到点会取消请求并映射为 [VoiceErrorCategory.timeout]，不让默认超时把
  /// 交互拖长。
  Future<VoiceDecisionResponse> decide(
    VoiceDecisionRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = defaultBudget,
  }) async {
    if (totalBudget <= Duration.zero) {
      throw ArgumentError.value(totalBudget, 'totalBudget', '必须为正');
    }
    final owned = CancelToken();
    var budgetHit = false;
    final timer = Timer(totalBudget, () {
      budgetHit = true;
      owned.cancel('语音决策超过 ${totalBudget.inMilliseconds} 毫秒预算');
    });
    final external = cancelToken;
    if (external != null) {
      unawaited(
        external.whenCancel.then((_) {
          if (!owned.isCancelled) owned.cancel('调用方取消语音决策');
        }),
      );
    }

    try {
      final response = await _dio.post<dynamic>(
        '/api/voice/decisions',
        data: request.toJson(),
        cancelToken: owned,
        options: Options(sendTimeout: totalBudget, receiveTimeout: totalBudget),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        throw _errorFromStatus(status, response.data);
      }
      return _parseDecision(response.data, request);
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw VoiceApiException(
          budgetHit ? VoiceErrorCategory.timeout : VoiceErrorCategory.canceled,
        );
      }
      final status = error.response?.statusCode;
      if (status != null) {
        throw _errorFromStatus(status, error.response?.data);
      }
      throw const VoiceApiException(VoiceErrorCategory.upstream);
    } on VoiceApiException {
      rethrow;
    } on Object {
      // 未分类异常不能落成 unknown 让页面只显示「语音理解失败」。
      throw const VoiceApiException(VoiceErrorCategory.upstream);
    } finally {
      timer.cancel();
    }
  }

  VoiceDecisionResponse _parseDecision(
    Object? data,
    VoiceDecisionRequest request,
  ) {
    if (data is! Map<String, dynamic>) {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
    try {
      final response = VoiceDecisionResponse.fromJson(data);
      // 迟到/串线的决策不能作用到别的会话或草稿版本。
      if (response.sessionId != request.sessionId ||
          response.utteranceId != request.utteranceId ||
          response.baseRevision != request.baseRevision) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      if (response.action == VoiceDecisionAction.uiAction) {
        final payload = response.uiAction;
        final ui = request.ui;
        if (!request.resolveAction || payload == null || ui == null) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
        if (!ui.actions.contains(payload.action)) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
        final targetId = payload.targetId;
        if (targetId != null) {
          final type = payload.targetType;
          final entities = type == null ? null : ui.entities[type];
          if (entities == null || !entities.any((e) => e.id == targetId)) {
            throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
          }
        }
      }
      if (response.uiClarification != null) {
        final payload = response.uiClarification!;
        final ui = request.ui;
        if (!request.resolveAction || ui == null) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
        if (!ui.actions.contains(payload.action)) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
        final entities = ui.entities[payload.targetType] ?? const [];
        final enabled = {
          for (final entity in entities)
            if (entity.enabled) entity.id,
        };
        if (payload.candidateIds.any((id) => !enabled.contains(id))) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
      }
      if (response.action == VoiceDecisionAction.question) {
        if (!request.resolveAction ||
            !request.allowQuestion ||
            response.question == null) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
      } else if (response.question != null) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      final judgment = response.uiJudgment;
      if (judgment != null && judgment.matched) {
        final ui = request.ui;
        if (ui == null ||
            judgment.action == null ||
            !ui.actions.contains(judgment.action)) {
          throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
        }
      }
      return response;
    } on VoiceApiException {
      rethrow;
    } on FormatException {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    } on Object {
      // 结构解析里的未预期异常同样是输出不合契约，不能落成 unknown。
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
  }

  /// 先按状态码归类，再读固定 `code`（只认闭集，其余归 unknown）。
  VoiceApiException _errorFromStatus(int status, Object? data) =>
      voiceErrorFromStatus(status, data);
}

/// 状态码 → 固定类别（决策与改写共用）。
VoiceApiException voiceErrorFromStatus(int status, Object? data) {
  final code = voiceCodeOf(data);
  switch (status) {
    case 400:
      return const VoiceApiException(VoiceErrorCategory.invalidRequest);
    case 401:
      return const VoiceApiException(VoiceErrorCategory.notAuthenticated);
    case 403:
      return const VoiceApiException(VoiceErrorCategory.forbidden);
    case 408:
    case 499:
      return const VoiceApiException(VoiceErrorCategory.canceled);
    case 413:
      return const VoiceApiException(VoiceErrorCategory.tooLarge);
    case 429:
      return VoiceApiException(
        code == 'busy'
            ? VoiceErrorCategory.busy
            : VoiceErrorCategory.rateLimited,
        statusCode: status,
      );
    case 503:
      return const VoiceApiException(VoiceErrorCategory.notConfigured);
    case 504:
      return const VoiceApiException(VoiceErrorCategory.timeout);
    case 502:
      return VoiceApiException(
        code == 'invalid_output'
            ? VoiceErrorCategory.invalidOutput
            : VoiceErrorCategory.upstream,
        statusCode: status,
      );
    case >= 500:
      return VoiceApiException(VoiceErrorCategory.upstream, statusCode: status);
    default:
      return VoiceApiException(VoiceErrorCategory.unknown, statusCode: status);
  }
}

String? voiceCodeOf(Object? data) {
  if (data is Map) {
    final code = data['code'];
    if (code is String) return code;
    // 通用限流形状是 {"error": "rate_limited", ...}（见 server/ratelimit.go）。
    final error = data['error'];
    if (error is String) return error;
  } else if (data is String && data.isNotEmpty) {
    try {
      final decoded = jsonDecode(data);
      if (decoded is Map) {
        final code = decoded['code'] ?? decoded['error'];
        if (code is String) return code;
      }
    } on FormatException {
      return null;
    }
  }
  return null;
}

/// 草稿改写客户端（`POST /api/voice/draft-edits`）。
///
/// 与决策客户端共用固定错误映射与取消/预算语义；差别只在路径与 DTO。
/// 响应必须回传同一 `session/utterance/base_revision`：草稿改过（base 变了）
/// 的结果不能落到新版本上，按 `invalidOutput` 拒绝。
class VoiceDraftEditApi {
  VoiceDraftEditApi(this._dio);

  final Dio _dio;

  /// 单次改写的总预算。契约上限 15 秒。
  static const Duration defaultBudget = Duration(seconds: 15);

  Future<VoiceDraftEditResponse> edit(
    VoiceDraftEditRequest request, {
    CancelToken? cancelToken,
    Duration totalBudget = defaultBudget,
  }) async {
    if (totalBudget <= Duration.zero) {
      throw ArgumentError.value(totalBudget, 'totalBudget', '必须为正');
    }
    final owned = CancelToken();
    var budgetHit = false;
    final timer = Timer(totalBudget, () {
      budgetHit = true;
      owned.cancel('语音改写超过 ${totalBudget.inMilliseconds} 毫秒预算');
    });
    final external = cancelToken;
    if (external != null) {
      unawaited(
        external.whenCancel.then((_) {
          if (!owned.isCancelled) owned.cancel('调用方取消语音改写');
        }),
      );
    }

    try {
      final response = await _dio.post<dynamic>(
        '/api/voice/draft-edits',
        data: request.toJson(),
        cancelToken: owned,
        options: Options(sendTimeout: totalBudget, receiveTimeout: totalBudget),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        throw voiceErrorFromStatus(status, response.data);
      }
      return _parseEdit(response.data, request);
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw VoiceApiException(
          budgetHit ? VoiceErrorCategory.timeout : VoiceErrorCategory.canceled,
        );
      }
      final status = error.response?.statusCode;
      if (status != null) {
        throw voiceErrorFromStatus(status, error.response?.data);
      }
      throw const VoiceApiException(VoiceErrorCategory.upstream);
    } on VoiceApiException {
      rethrow;
    } on Object {
      throw const VoiceApiException(VoiceErrorCategory.upstream);
    } finally {
      timer.cancel();
    }
  }

  VoiceDraftEditResponse _parseEdit(
    Object? data,
    VoiceDraftEditRequest request,
  ) {
    if (data is! Map<String, dynamic>) {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
    try {
      final response = VoiceDraftEditResponse.fromJson(data);
      if (response.sessionId != request.sessionId ||
          response.utteranceId != request.utteranceId ||
          response.baseRevision != request.baseRevision) {
        throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
      }
      return response;
    } on VoiceApiException {
      rethrow;
    } on FormatException {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    } on Object {
      throw const VoiceApiException(VoiceErrorCategory.invalidOutput);
    }
  }
}
