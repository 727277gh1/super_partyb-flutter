import 'package:spb_models/spb_models.dart';

/// 一次跨对话查询的待确认索引，不把查询窗口误当作全量计数。
class PendingConfirmationSummary {
  PendingConfirmationSummary.fromItems(
    List<ChatConfirmation> items, {
    required int limit,
    int? serverTotal,
    DateTime? now,
  }) : isTruncated = serverTotal != null
           ? serverTotal > items.length
           : items.length >= limit,
       serverTotal = serverTotal {
    final at = now ?? DateTime.now();
    final seen = <String>{};
    final valid = <ChatConfirmation>[];
    final counts = <String, int>{};
    for (final item in items) {
      if (!item.isPending ||
          item.id.isEmpty ||
          item.groupId.isEmpty ||
          item.kind == 'attribution_feedback' ||
          (item.expiresAt != null && !item.expiresAt!.isAfter(at)) ||
          !seen.add(item.id)) {
        continue;
      }
      valid.add(item);
      counts.update(item.groupId, (n) => n + 1, ifAbsent: () => 1);
    }
    this.items = List.unmodifiable(valid);
    byGroup = Map.unmodifiable(counts);
    total = counts.values.fold(0, (sum, n) => sum + n);
  }

  /// 本次查询窗口是否被截断（还有没返回的条目）。
  ///
  /// 服务端给了 `total` 就用它判定（`total > items.length`）；没有 `total`
  /// （旧服务端）只能退回「满页 = 可能还有更多」。
  final bool isTruncated;

  /// 服务端权威总数（`GET /chat/confirmations` 的 `total`）；旧服务端为 null。
  final int? serverTotal;

  late final List<ChatConfirmation> items;
  late final Map<String, int> byGroup;

  /// **窗口内**有效条目数（[items] 的长度口径）。
  late final int total;

  /// 展示用计数：有权威总数就用它，否则退回窗口内条数。
  int get displayCount => serverTotal ?? total;

  /// 展示时需要「至少」前缀吗。
  ///
  /// 只有靠「满页」推断、没有权威总数时才需要；`serverTotal` 在手时数字是确定的。
  bool get isApproximate => serverTotal == null && isTruncated;
}

/// 列表已有目标快照的派生数据，不逐对话补查详情。
class GroupGoalSummary {
  GroupGoalSummary(GoalSnapshot snapshot) {
    progress = snapshot.progress;
    final currentId = snapshot.goal?.currentTaskId;
    var taskLabel = currentId;
    GoalTask? issueTask;
    var errors = 0;
    var blocked = 0;
    for (final task in snapshot.tasks) {
      // current_task_id 引用业务 taskId，不能与数据库行 id 比较。
      if (task.taskId == currentId && task.title.trim().isNotEmpty) {
        taskLabel = task.title.trim();
      }
      if (task.hasError) {
        errors++;
        issueTask ??= task;
      }
      if (task.isBlocked) blocked++;
    }
    for (final task in snapshot.tasks) {
      if (task.isBlocked) issueTask ??= task;
    }
    // progress 是服务端统计；任务明细缺失时仍能展示已知异常数量。
    errorCount = progress?.errorStopped ?? errors;
    blockedCount = progress?.blocked ?? blocked;
    currentTaskLabel = taskLabel;
    problemTask = issueTask;
  }

  late final GoalProgress? progress;
  late final String? currentTaskLabel;
  late final GoalTask? problemTask;
  late final int errorCount;
  late final int blockedCount;
  bool get needsAttention => errorCount > 0 || blockedCount > 0;
}
