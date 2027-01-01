import 'package:test/test.dart';
import 'package:spb_core/spb_core.dart';

/// 相对时间文案：收口前有 5 份各写各的实现，这里把阈值与文案钉死。
void main() {
  final now = DateTime(2026, 12, 29, 12);

  String at(
    Duration ago, {
    RelativeTimeFallback fallback = RelativeTimeFallback.date,
  }) => relativeTimeLabel(now.subtract(ago), now: now, fallback: fallback);

  group('relativeTimeLabel', () {
    test('一分钟内是「刚刚」', () {
      expect(at(Duration.zero), '刚刚');
      expect(at(const Duration(seconds: 59)), '刚刚');
    });

    test('分钟 / 小时 / 天，数字与单位之间带空格', () {
      expect(at(const Duration(minutes: 1)), '1 分钟前');
      expect(at(const Duration(minutes: 59)), '59 分钟前');
      expect(at(const Duration(hours: 1)), '1 小时前');
      expect(at(const Duration(hours: 23)), '23 小时前');
      expect(at(const Duration(days: 1)), '1 天前');
      expect(at(const Duration(days: 29)), '29 天前');
    });

    test('超过 30 天：默认落到绝对日期', () {
      expect(at(const Duration(days: 30)), '2026-11-29');
      expect(at(const Duration(days: 400)), '2025-11-24');
    });

    test('fallback=age：超过 30 天按月 / 年', () {
      expect(
        at(const Duration(days: 30), fallback: RelativeTimeFallback.age),
        '1 个月前',
      );
      expect(
        at(const Duration(days: 364), fallback: RelativeTimeFallback.age),
        '12 个月前',
      );
      expect(
        at(const Duration(days: 365), fallback: RelativeTimeFallback.age),
        '1 年前',
      );
      // 未超过 30 天时两种兜底完全一致（不能因兜底选择改变近端文案）。
      for (final ago in [
        Duration.zero,
        const Duration(minutes: 5),
        const Duration(hours: 5),
        const Duration(days: 5),
      ]) {
        expect(
          at(ago, fallback: RelativeTimeFallback.age),
          at(ago),
          reason: '$ago 下两种兜底应一致',
        );
      }
    });

    test('未来时间不显示成「-N 小时前」，按日期兜底', () {
      expect(
        relativeTimeLabel(now.add(const Duration(hours: 3)), now: now),
        '2026-12-29',
      );
    });

    test('不传 now 时用当前时间（至少不抛异常且落在合理分支）', () {
      expect(relativeTimeLabel(DateTime.now()), '刚刚');
      expect(
        relativeTimeLabel(DateTime.now().subtract(const Duration(minutes: 10))),
        '10 分钟前',
      );
    });
  });

  group('formatDateLabel / formatDateTimeLabel', () {
    test('月 / 日 / 时 / 分都补零', () {
      final t = DateTime(2026, 1, 5, 9, 7);
      expect(formatDateLabel(t), '2026-01-05');
      expect(formatDateTimeLabel(t), '2026-01-05 09:07');
    });

    test('不补零会破坏「到分钟」的对齐（13:5 而非 13:05）', () {
      expect(
        formatDateTimeLabel(DateTime(2026, 12, 29, 13, 5)),
        '2026-12-29 13:05',
      );
    });
  });
}
