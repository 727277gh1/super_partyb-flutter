import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

void main() {
  final at = DateTime.utc(2026, 11, 27);
  ChatTurnSummary row(String turnId, String status, {int minute = 0}) =>
      ChatTurnSummary.fromJson({
        'turn_id': turnId,
        'group_id': 'g1',
        'status': status,
        'created_at': at.add(Duration(minutes: minute)).toIso8601String(),
      });

  ChatEvent event(
    String turnId,
    String type,
    int sequence, {
    Map<String, dynamic>? payload,
    int minute = 0,
  }) => ChatEvent(
    eventId: 'evt_$sequence',
    userId: 'u1',
    groupId: 'g1',
    turnId: turnId,
    eventType: type,
    seq: sequence,
    source: 'system',
    createdAt: at.add(Duration(minutes: sequence + minute)),
    payload: payload,
  );

  test('旧轮次终态和新轮次执行可同时展示，滞后快照不会覆盖 done', () {
    final index = GroupTurnIndex()
      ..applySnapshot([row('turn_1', 'running')], since: 0);
    index.applyEvent(event('turn_2', EventTypes.start, 2));
    index.applyEvent(
      event('turn_1', EventTypes.done, 3, payload: {'status': 'failed'}),
    );
    final since = index.revision;
    expect(index.summaries['g1']?.activeStatus, GroupTurnStatus.running);
    expect(index.summaries['g1']?.latestFinished, (
      id: 'turn_1',
      status: GroupTurnStatus.failed,
    ));
    index.applySnapshot([
      row('turn_1', 'running'),
      row('turn_2', 'running', minute: 2),
    ], since: since);
    expect(
      index.summaries['g1']?.latestFinished?.status,
      GroupTurnStatus.failed,
    );
    expect(index.applyEvent(event('turn_1', EventTypes.start, 1)), isFalse);
  });

  test('latestFinishedAt 是终态轮次自己的时间，不是最后一次变更的时间', () {
    final index = GroupTurnIndex();
    expect(index.summaries['g1']?.latestFinishedAt, isNull);
    index.applySnapshot([
      row('turn_1', 'failed', minute: 5),
      row('turn_2', 'running', minute: 9),
    ], since: 0);
    final summary = index.summaries['g1']!;
    expect(summary.latestFinished?.id, 'turn_1');
    expect(
      summary.latestFinishedAt,
      at.add(const Duration(minutes: 5)).toLocal(),
      reason: '失败行的时间要用失败那一刻，不是 group.updatedAt',
    );
    // 在途轮次起跑不改变「最近终态」及其时间。
    index.applyEvent(event('turn_3', EventTypes.start, 4, minute: 12));
    expect(index.summaries['g1']?.latestFinishedAt, summary.latestFinishedAt);
  });

  test('快照终态优先于在途旧起跑事件，普通 error 不等于失败', () {
    final index = GroupTurnIndex();
    index.applyEvent(event('turn_1', EventTypes.start, 1));
    expect(index.applyEvent(event('turn_1', EventTypes.error, 2)), isFalse);
    index.applySnapshot([row('turn_1', 'cancelled')], since: 0);
    expect(
      index.summaries['g1']?.latestFinished?.status,
      GroupTurnStatus.cancelled,
    );
    expect(index.summaries['g1']?.activeStatus, isNull);
    index.markUnverified();
    expect(index.summaries['g1']?.isVerified, isFalse);
    index.applySnapshot([], since: index.revision);
    expect(index.summaries, isEmpty);
  });
}
