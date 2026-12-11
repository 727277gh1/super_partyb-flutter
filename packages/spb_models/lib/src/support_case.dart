/// 用户问题 / 支持工单 DTO（PartyB `/me/support/cases`）。
///
/// 字段沿用 Go API 的 snake_case REST 契约；未知状态保留原值，由展示层选择
/// 通用文案，避免服务端新增状态导致旧客户端解析失败。
class SupportCase {
  const SupportCase({
    required this.caseRef,
    required this.subject,
    required this.description,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.incidentStatus,
    this.assistant,
  });

  final String caseRef;
  final String subject;
  final String description;
  final String status;
  final String? incidentStatus;
  final SupportCaseAssistant? assistant;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory SupportCase.fromJson(Map<String, dynamic> json) => SupportCase(
    caseRef: _string(json['case_ref']),
    subject: _string(json['subject']),
    description: _string(json['description']),
    status: _string(json['status']),
    incidentStatus: _optionalString(json['incident_status']),
    assistant: json['assistant'] is Map
        ? SupportCaseAssistant.fromJson(
            Map<String, dynamic>.from(json['assistant'] as Map),
          )
        : null,
    createdAt: _date(json['created_at']),
    updatedAt: _date(json['updated_at']),
  );

  static String _string(Object? value) => value is String ? value : '';

  static String? _optionalString(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static DateTime _date(Object? value) {
    if (value is String) {
      return DateTime.tryParse(value)?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0);
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }
}

/// 用户可见的答复摘要；内部审计与应用身份不属于此契约。
class SupportCaseAssistant {
  const SupportCaseAssistant({
    required this.state,
    this.answerRevision = '',
    this.answer = '',
    this.autoCloseAt,
    this.closedAt,
    this.closedReason,
  });
  final String state;
  final String answerRevision;
  final String answer;
  final DateTime? autoCloseAt;
  final DateTime? closedAt;
  final String? closedReason;
  factory SupportCaseAssistant.fromJson(Map<String, dynamic> json) =>
      SupportCaseAssistant(
        state: SupportCase._string(json['state']),
        answerRevision: SupportCase._string(json['answer_revision']),
        answer: SupportCase._string(json['answer']),
        autoCloseAt: DateTime.tryParse(
          SupportCase._string(json['auto_close_at']),
        )?.toLocal(),
        closedAt: DateTime.tryParse(SupportCase._string(json['closed_at']))
            ?.toLocal(),
        closedReason: SupportCase._optionalString(json['closed_reason']),
      );
}

class SupportCaseMessage {
  const SupportCaseMessage({
    required this.id,
    required this.kind,
    required this.authorType,
    required this.body,
    required this.createdAt,
  });
  final int id;
  final String kind;
  final String authorType;
  final String body;
  final DateTime createdAt;
  factory SupportCaseMessage.fromJson(Map<String, dynamic> json) =>
      SupportCaseMessage(
        id: (json['id'] as num?)?.toInt() ?? 0,
        kind: SupportCase._string(json['kind']),
        authorType: SupportCase._string(json['author_type']),
        body: SupportCase._string(json['body']),
        createdAt: SupportCase._date(json['created_at']),
      );
}

class SupportCaseMessages {
  const SupportCaseMessages({
    required this.messages,
    required this.nextAfterId,
  });
  final List<SupportCaseMessage> messages;

  /// 为 0 表示本页已到末尾；继续读取时使用服务端游标，不能按条数推算 ID。
  final int nextAfterId;
  factory SupportCaseMessages.fromJson(Map<String, dynamic> json) =>
      SupportCaseMessages(
        messages: [
          if (json['messages'] is List)
            for (final item in json['messages'] as List)
              if (item is Map)
                SupportCaseMessage.fromJson(Map<String, dynamic>.from(item)),
        ],
        nextAfterId: (json['next_after_id'] as num?)?.toInt() ?? 0,
      );
}

class SupportCaseMessageResult {
  const SupportCaseMessageResult({
    required this.caseRef,
    required this.status,
    required this.messageId,
    required this.duplicate,
  });
  final String caseRef;
  final String status;
  final int messageId;
  final bool duplicate;
  factory SupportCaseMessageResult.fromJson(Map<String, dynamic> json) =>
      SupportCaseMessageResult(
        caseRef: SupportCase._string(json['case_ref']),
        status: SupportCase._string(json['status']),
        messageId: (json['message_id'] as num?)?.toInt() ?? 0,
        duplicate: json['duplicate'] == true,
      );
}

class SupportCaseResolution {
  const SupportCaseResolution({
    required this.caseRef,
    required this.status,
    this.assistant,
  });
  final String caseRef;
  final String status;
  final SupportCaseAssistant? assistant;
  factory SupportCaseResolution.fromJson(Map<String, dynamic> json) =>
      SupportCaseResolution(
        caseRef: SupportCase._string(json['case_ref']),
        status: SupportCase._string(json['status']),
        assistant: json['assistant'] is Map
            ? SupportCaseAssistant.fromJson(
                Map<String, dynamic>.from(json['assistant'] as Map),
              )
            : null,
      );
}
