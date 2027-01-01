/// 时间展示文案。
///
/// ## 为什么收口到这里
///
/// 收口前仓库里有 **5 份**同款实现：`group_list_tile` / `search_page` /
/// `memory_page` / `my_turns_page` / `twin_common`。它们的阈值与文案各有偏差
/// （`N分钟前` 有没有空格、7 天还是 30 天才落到日期、超过 30 天显示日期还是
/// 「N 个月前」），同一屏里两个页面的时间格式就可能不一致。
///
/// 放在 `spb_core` 而不是 `spb_ui`：这是纯 Dart 的字符串函数，不碰 Flutter，
/// 因此能在无引擎的单测里跑，也允许 `spb_domain` 将来直接用。
library;

/// 超过相对窗口后用什么兜底。
enum RelativeTimeFallback {
  /// 绝对日期（`2026-11-20`）。列表/时间线用这个：用户要的是「哪天」。
  date,

  /// 相对年龄（`3 个月前` / `1 年前`）。记忆这类长期条目用这个：用户要的是
  /// 「多久没强化了」，精确到日没有意义。
  age,
}

/// 相对时间文案：`刚刚` / `N 分钟前` / `N 小时前` / `N 天前`，更早按
/// [fallback] 兜底。
///
/// ## 为什么数字与单位之间有一个空格
///
/// 全仓数字文案都带空格（`1 条未读`、`3 天前同步`、`2 个文件`）。收口前
/// `my_turns_page` 是唯一不带空格的（`3分钟前`），统一到带空格。
///
/// ## 未来时间按日期显示
///
/// `diff` 为负（到期时间、下次检查这类未来时刻）时不能显示成 `-3 小时前`，
/// 一律落到日期。
///
/// [now] 只给测试注入用；生产调用不传，取 `DateTime.now()`。
String relativeTimeLabel(
  DateTime at, {
  DateTime? now,
  RelativeTimeFallback fallback = RelativeTimeFallback.date,
}) {
  final diff = (now ?? DateTime.now()).difference(at);
  if (diff.isNegative) return formatDateLabel(at);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  if (fallback == RelativeTimeFallback.date) return formatDateLabel(at);
  if (diff.inDays < 365) return '${diff.inDays ~/ 30} 个月前';
  return '${diff.inDays ~/ 365} 年前';
}

/// `yyyy-MM-dd`（本地时间，月/日补零）。
String formatDateLabel(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${at.year}-${two(at.month)}-${two(at.day)}';
}

/// `yyyy-MM-dd HH:mm`：到期 / 下次检查这类**未来**时刻要精确到分钟。
String formatDateTimeLabel(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${formatDateLabel(at)} ${two(at.hour)}:${two(at.minute)}';
}
