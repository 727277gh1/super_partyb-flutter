import 'package:spb_models/spb_models.dart';

/// 对话列表按更新时间划分的时间分组。
///
/// 分组顺序即枚举声明顺序：列表按更新时间倒序展示，最近的分组在上。
enum GroupTimeBucket {
  today('今天'),
  yesterday('昨天'),
  lastWeek('上周'),
  lastMonth('上月'),
  longAgo('很久以前');

  const GroupTimeBucket(this.label);

  final String label;
}

/// 一个时间分组及其中的对话（保持输入顺序）。
class GroupTimeSection {
  const GroupTimeSection({required this.bucket, required this.groups});

  final GroupTimeBucket bucket;
  final List<ChatGroup> groups;
}

/// 判断某个更新时间落在哪个分组。
///
/// 按本地日历日差计算（不是固定 24 小时）：
/// - 同一天或未来时间 → 今天；
/// - 昨天；
/// - 2–7 天前 → 上周；
/// - 8–30 天前 → 上月；
/// - 超过 30 天 → 很久以前。
GroupTimeBucket groupTimeBucketFor(DateTime at, {DateTime? now}) {
  final localNow = (now ?? DateTime.now()).toLocal();
  final localAt = at.toLocal();
  final today = DateTime(localNow.year, localNow.month, localNow.day);
  final day = DateTime(localAt.year, localAt.month, localAt.day);
  final days = today.difference(day).inDays;
  if (days <= 0) return GroupTimeBucket.today;
  if (days == 1) return GroupTimeBucket.yesterday;
  if (days <= 7) return GroupTimeBucket.lastWeek;
  if (days <= 30) return GroupTimeBucket.lastMonth;
  return GroupTimeBucket.longAgo;
}

/// 把对话按时间分组；没有条目的分组不返回。
List<GroupTimeSection> groupTimeSections(
  List<ChatGroup> groups, {
  DateTime? now,
}) {
  final buckets = <GroupTimeBucket, List<ChatGroup>>{};
  for (final group in groups) {
    final bucket = groupTimeBucketFor(group.updatedAt, now: now);
    buckets.putIfAbsent(bucket, () => <ChatGroup>[]).add(group);
  }
  return [
    for (final bucket in GroupTimeBucket.values)
      if (buckets[bucket] case final list?)
        GroupTimeSection(bucket: bucket, groups: List.unmodifiable(list)),
  ];
}
