import 'package:spb_core/spb_core.dart';

/// 对话时间线里的日期分隔文案：今天 / 昨天 / `yyyy-MM-dd`。
///
/// 与列表页的时间分组同一套本地日历日口径，但详情页只保留「日」这一层。
String conversationDateLabel(DateTime at, {DateTime? now}) {
  final local = at.toLocal();
  final localNow = (now ?? DateTime.now()).toLocal();
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(localNow.year, localNow.month, localNow.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  return formatDateLabel(local);
}

/// 两个时刻是否落在同一个本地日历日。
bool isSameLocalDay(DateTime a, DateTime b) {
  final la = a.toLocal();
  final lb = b.toLocal();
  return la.year == lb.year && la.month == lb.month && la.day == lb.day;
}
