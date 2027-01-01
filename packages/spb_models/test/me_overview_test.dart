import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

void main() {
  Map<String, dynamic> payload() => {
    'generated_at': '2026-12-30T10:00:00Z',
    'attention': {
      'total': 3,
      'counts': {'confirmation': '2', 'failed_turn': 1, 'task_issue': 0},
      'items': [
        {
          'kind': 'confirmation',
          'group_id': 'g1',
          'confirmation_id': 'c1',
          'title': '要确认',
          'created_at': '2026-12-30T09:00:00Z',
        },
        // 条目缺字段不应炸掉整份：指针可缺，展示端回退即可。
        {'kind': 'task_issue', 'group_id': 'g2'},
      ],
      'truncated': true,
    },
    'works': {'total': 12, 'active': 3, 'with_issues': 2},
    'completed_turns': {'days': 7, 'count': 14, 'previous': 12, 'delta': -2},
  };

  test('解析计数、指针条目与负 delta', () {
    final o = MeOverview.fromJson(payload());
    expect(o.attentionTotal, 3);
    expect(o.confirmationCount, 2, reason: '数字字符串也接受');
    expect(o.failedTurnCount, 1);
    expect(o.taskIssueCount, 0);
    expect(o.attentionTruncated, isTrue);
    expect(o.worksTotal, 12);
    expect(o.completedDelta, -2);
    expect(o.attentionItems, hasLength(2));
    expect(o.attentionItems[0].confirmationId, 'c1');
    expect(o.attentionItems[0].createdAt, isNotNull);
    expect(o.attentionItems[1].createdAt, isNull, reason: '缺失不编造时间');
    expect(o.attentionItems[1].groupTitle, isNull);
  });

  test(
    '缺 attention/works/completed_turns 或 generated_at 时抛 FormatException',
    () {
      expect(
        () => MeOverview.fromJson({...payload()}..remove('attention')),
        throwsFormatException,
      );
      expect(
        () => MeOverview.fromJson({...payload()}..remove('works')),
        throwsFormatException,
      );
      expect(
        () => MeOverview.fromJson({...payload()}..remove('completed_turns')),
        throwsFormatException,
      );
      expect(
        () => MeOverview.fromJson({...payload()}..remove('generated_at')),
        throwsFormatException,
        reason: '没有 generated_at 就没有「数据截至」的口径',
      );
      expect(
        () => MeOverview.fromJson({...payload(), 'generated_at': 'not-a-date'}),
        throwsFormatException,
      );
    },
  );
}
