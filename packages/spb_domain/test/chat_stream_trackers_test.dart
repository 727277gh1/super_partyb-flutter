import 'dart:async';

import 'package:spb_domain/src/group_usage_tracker.dart';
import 'package:spb_domain/src/timeline_diagnostics.dart';
import 'package:spb_domain/src/timeline_diagnostics_tracker.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

void main() {
  test('A → B → A 后前两次聚焦的响应不能覆盖最新用量', () async {
    final requests = <Completer<GroupUsageSummary>>[];
    final tracker = GroupUsageTracker((_) {
      final pending = Completer<GroupUsageSummary>();
      requests.add(pending);
      return pending.future;
    });
    addTearDown(tracker.dispose);
    tracker
      ..focus('a')
      ..focus('b')
      ..focus('a');
    const latest = GroupUsageSummary(totals: GroupUsageTotals(calls: 5));
    requests.last.complete(latest);
    await Future<void>.delayed(Duration.zero);
    for (final pending in requests.take(2)) {
      pending.complete(const GroupUsageSummary(totals: GroupUsageTotals.empty));
    }
    await Future<void>.delayed(Duration.zero);
    expect(tracker.snapshot, same(latest));
  });

  test('切组清除上一组的整段替换记录，裁剪只在采样时读取正文', () {
    addTearDown(TimelineProbe.reset);
    var reads = 0;
    final tracker = TimelineDiagnosticsTracker(
      maxBufferEvents: 2000,
      metrics: () => (
        groupId: 'a',
        bufferedEvents: 12,
        oldestLoadedGlobalSeq: 20,
        newestBufferedGlobalSeq: 31,
        fromCache: false,
        sseCursorPresent: true,
      ),
      readItems: () {
        reads++;
        return const [];
      },
    );
    tracker.recordReplacement(
      replaceDropped: 5,
      replaceOldestBefore: 15,
      beforeLen: 17,
      pageEvents: 12,
    );
    tracker.recordTrim(5, perTurn: true);
    tracker.recordTrim(2, perTurn: true);
    expect(reads, 1);
    expect(tracker.snapshot().lastReplaceDropped, 5);
    tracker.reset();
    final snapshot = tracker.snapshot();
    expect(snapshot.lastReplaceDropped, 0);
    expect(snapshot.lastReplaceOldestBefore, isNull);
    expect(snapshot.lastReplaceOldestAfter, isNull);
    expect(snapshot.trimCount, 0);
  });
}
