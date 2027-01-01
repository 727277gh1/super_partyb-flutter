/// `GET /me/overview` 的响应（工作概览首页的权威聚合）。
///
/// 真源：`super_partyb/apps/go-api/internal/server/me_overview.go`。
///
/// ## 为什么需要它
///
/// 概览页的计数此前由客户端在已加载窗口内合成（`/chat/groups` 一页 30 个 group、
/// `/me/turns` 最近 30 天最多 200 条、待确认一页 50 条）。窗口一满就只能写
/// 「至少 N」，也没有参照系。本模型承载服务端同刻的权威计数与
/// `generated_at`（「数据截至」）。
///
/// 字段名沿用服务端 snake_case，映射只在这里做。
library;

/// attention 里的一条指针（「是哪一件、点哪里」）。
///
/// 列表行的富信息（goal 进度、确认正文等）仍来自 `/chat/groups` 与
/// `/chat/confirmations`——本端点不复制那两份 DTO。
class MeOverviewAttentionItem {
  const MeOverviewAttentionItem({
    required this.kind,
    required this.groupId,
    this.createdAt,
    this.groupTitle,
    this.turnId,
    this.confirmationId,
    this.goalId,
    this.title,
    this.errorCount = 0,
    this.blockedCount = 0,
  });

  /// `failed_turn` / `confirmation` / `task_issue`（按紧急度排序）。
  final String kind;
  final String groupId;
  final String? groupTitle;

  /// 条目自身的时间（确认卡签发时间 / 失败轮次创建时间 / 任务更新时间）。
  /// 服务端已排好序，客户端只用于展示；缺失时为 null（不编造时间）。
  final DateTime? createdAt;
  final String? turnId;
  final String? confirmationId;
  final String? goalId;

  /// 确认卡的问题正文（服务端从 `decision.reason` 取，缺失回退「需要确认」）。
  final String? title;
  final int errorCount;
  final int blockedCount;

  static MeOverviewAttentionItem fromJson(Map<String, dynamic> json) =>
      MeOverviewAttentionItem(
        kind: (json['kind'] ?? '').toString(),
        groupId: (json['group_id'] ?? '').toString(),
        groupTitle: json['group_title']?.toString(),
        createdAt: _parseTime(json['created_at']),
        turnId: json['turn_id']?.toString(),
        confirmationId: json['confirmation_id']?.toString(),
        goalId: json['goal_id']?.toString(),
        title: json['title']?.toString(),
        errorCount: _parseCount(json['error_count']),
        blockedCount: _parseCount(json['blocked_count']),
      );
}

/// 工作概览的权威计数与参照系。
class MeOverview {
  const MeOverview({
    required this.generatedAt,
    required this.attentionTotal,
    required this.confirmationCount,
    required this.failedTurnCount,
    required this.taskIssueCount,
    required this.attentionItems,
    required this.attentionTruncated,
    required this.worksTotal,
    required this.worksActive,
    required this.worksWithIssues,
    required this.completedDays,
    required this.completedCount,
    required this.completedPrevious,
    required this.completedDelta,
  });

  /// 服务端生成这份快照的时刻（客户端据此写「数据截至 / 更新于」）。
  final DateTime generatedAt;

  /// 需要你处理的事：待确认 + 最近一轮失败的工作 + 任务异常的工作（同一工作只占一行）。
  final int attentionTotal;
  final int confirmationCount;
  final int failedTurnCount;
  final int taskIssueCount;

  /// 指针条目（按紧急度：失败轮次 > 待确认 > 任务异常，最多 20 条）。
  final List<MeOverviewAttentionItem> attentionItems;

  /// [attentionItems] 是否被截断；[attentionTotal] 始终是真实总数。
  final bool attentionTruncated;

  /// active 工作总数（不受 `/chat/groups` 分页限制）。
  final int worksTotal;

  /// 其中有在跑轮次（pending/queued/running）的工作数。
  final int worksActive;

  /// 失败轮次 ∪ 任务异常的工作数（去重）。
  final int worksWithIssues;

  /// 完成轮次对比窗口（天，服务端当前为 7）。
  final int completedDays;
  final int completedCount;
  final int completedPrevious;

  /// `completedCount - completedPrevious`（可负）。
  final int completedDelta;

  /// 解析响应。**必需段缺失时抛 [FormatException]**，由 API 层转成可重试错误：
  /// 把缺字段当成 0 会把「没核实」显示成「没有待办」。
  static MeOverview fromJson(Map<String, dynamic> json) {
    final attention = json['attention'];
    final works = json['works'];
    final completed = json['completed_turns'];
    if (attention is! Map || works is! Map || completed is! Map) {
      throw const FormatException(
        '/me/overview 缺少 attention/works/completed_turns',
      );
    }
    final rawItems = attention['items'];
    final items = <MeOverviewAttentionItem>[
      if (rawItems is List)
        for (final raw in rawItems)
          if (raw is Map)
            MeOverviewAttentionItem.fromJson(Map<String, dynamic>.from(raw)),
    ];
    return MeOverview(
      generatedAt: _requireTime(json['generated_at']),
      attentionTotal: _parseCount(attention['total']),
      confirmationCount: _parseCount(_counts(attention)['confirmation']),
      failedTurnCount: _parseCount(_counts(attention)['failed_turn']),
      taskIssueCount: _parseCount(_counts(attention)['task_issue']),
      attentionItems: List.unmodifiable(items),
      attentionTruncated: attention['truncated'] == true,
      worksTotal: _parseCount(works['total']),
      worksActive: _parseCount(works['active']),
      worksWithIssues: _parseCount(works['with_issues']),
      completedDays: _parseCount(completed['days']),
      completedCount: _parseCount(completed['count']),
      completedPrevious: _parseCount(completed['previous']),
      completedDelta: _parseCount(completed['delta']),
    );
  }

  static Map<dynamic, dynamic> _counts(Map<dynamic, dynamic> attention) {
    final counts = attention['counts'];
    return counts is Map ? counts : const {};
  }
}

int _parseCount(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw) ?? 0;
  return 0;
}

DateTime? _parseTime(Object? raw) {
  if (raw is String && raw.isNotEmpty) {
    return DateTime.tryParse(raw)?.toLocal();
  }
  return null;
}

/// `generated_at` 是这份快照的口径锚点：缺失或不可解析就整份拒绝，
/// 而不是给一个假时间（客户端会把它显示成「数据截至 …」）。
DateTime _requireTime(Object? raw) {
  final at = _parseTime(raw);
  if (at == null) {
    throw const FormatException('/me/overview 缺少可解析的 generated_at');
  }
  return at;
}
