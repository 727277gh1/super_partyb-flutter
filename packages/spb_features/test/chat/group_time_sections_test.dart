import 'package:flutter_test/flutter_test.dart';

import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

void main() {
  ChatGroup makeGroup(String id, DateTime updatedAt) => ChatGroup(
    id: id,
    userId: 'u1',
    title: id,
    status: 'active',
    createdAt: updatedAt,
    updatedAt: updatedAt,
  );

  group('groupTimeBucketFor', () {
    final now = DateTime(2026, 6, 15, 12);

    test('按本地日历日划分今天 / 昨天 / 上周 / 上月 / 很久以前', () {
      expect(
        groupTimeBucketFor(DateTime(2026, 6, 15), now: now),
        GroupTimeBucket.today,
      );
      expect(
        groupTimeBucketFor(DateTime(2026, 6, 16), now: now),
        GroupTimeBucket.today,
      );
      expect(
        groupTimeBucketFor(DateTime(2026, 6, 14, 23, 59), now: now),
        GroupTimeBucket.yesterday,
      );
      expect(
        groupTimeBucketFor(DateTime(2026, 6, 13), now: now),
        GroupTimeBucket.lastWeek,
      );
      expect(
        groupTimeBucketFor(DateTime(2026, 6, 8), now: now),
        GroupTimeBucket.lastWeek,
      );
      expect(
        groupTimeBucketFor(DateTime(2026, 6, 7), now: now),
        GroupTimeBucket.lastMonth,
      );
      expect(
        groupTimeBucketFor(DateTime(2026, 5, 16), now: now),
        GroupTimeBucket.lastMonth,
      );
      expect(
        groupTimeBucketFor(DateTime(2026, 5, 15), now: now),
        GroupTimeBucket.longAgo,
      );
    });

    test('UTC 时间先转本地再比较日期', () {
      final local = DateTime(2026, 6, 15, 1);
      expect(
        groupTimeBucketFor(local.toUtc(), now: now),
        GroupTimeBucket.today,
      );
    });
  });

  test('groupTimeSections 保持分组顺序与组内输入顺序，跳过空分组', () {
    final now = DateTime(2026, 6, 15, 12);
    final sections = groupTimeSections([
      makeGroup('old-1', DateTime(2026, 1, 1)),
      makeGroup('today-1', DateTime(2026, 6, 15, 8)),
      makeGroup('today-2', DateTime(2026, 6, 15, 9)),
      makeGroup('week-1', DateTime(2026, 6, 11)),
      makeGroup('old-2', DateTime(2026, 2, 1)),
    ], now: now);

    expect(sections.map((s) => s.bucket).toList(), [
      GroupTimeBucket.today,
      GroupTimeBucket.lastWeek,
      GroupTimeBucket.longAgo,
    ]);
    expect(sections[0].groups.map((g) => g.id), ['today-1', 'today-2']);
    expect(sections[2].groups.map((g) => g.id), ['old-1', 'old-2']);
  });
}
