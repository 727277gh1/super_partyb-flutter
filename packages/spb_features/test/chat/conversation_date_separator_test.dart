import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  test('对话日期分隔按本地日历日给出今天/昨天/绝对日期', () {
    final now = DateTime(2026, 12, 30, 12);
    expect(conversationDateLabel(DateTime(2026, 12, 30, 8), now: now), '今天');
    expect(
      conversationDateLabel(DateTime(2026, 12, 29, 23, 59), now: now),
      '昨天',
    );
    expect(
      conversationDateLabel(DateTime(2026, 12, 28, 1), now: now),
      '2026-12-28',
    );
  });

  test('同一本地日历日判断忽略时刻', () {
    expect(
      isSameLocalDay(DateTime(2026, 12, 30, 0, 1), DateTime(2026, 12, 30, 23)),
      isTrue,
    );
    expect(
      isSameLocalDay(DateTime(2026, 12, 30, 23), DateTime(2026, 12, 31, 0)),
      isFalse,
    );
  });
}
