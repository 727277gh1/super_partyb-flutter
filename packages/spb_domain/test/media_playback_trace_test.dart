import 'package:spb_domain/spb_domain.dart';
import 'package:test/test.dart';

/// 探针只允许出现计数、布尔与固定短名：报告会被贴进公开 issue。
void main() {
  setUp(MediaPlaybackTrace.reset);
  tearDown(MediaPlaybackTrace.reset);

  test('未播放过时没有内容，报告整节省略', () {
    expect(MediaPlaybackTrace.latest, isNull);
    expect(MediaPlaybackTrace.reportLines(), isEmpty);
  });

  test('按时间顺序保留跃迁，最新在最后', () {
    MediaPlaybackTrace.record(
      stage: '初始化',
      queue: 3,
      appended: 1,
      index: 0,
      playlist: true,
      at: DateTime(2026, 12, 13, 21, 3, 44, 7),
    );
    MediaPlaybackTrace.record(
      stage: '追加',
      queue: 3,
      appended: 2,
      index: 0,
      playlist: true,
      at: DateTime(2026, 12, 13, 21, 3, 45, 120),
    );

    expect(MediaPlaybackTrace.reportLines(), [
      '21:03:44.007 初始化 queue=3 appended=1 index=0 playlist=true',
      '21:03:45.120 追加 queue=3 appended=2 index=0 playlist=true',
    ]);
    expect(MediaPlaybackTrace.latest, contains('追加'));
  });

  test('结尾可以带固定短名 outcome，不接收原生错误正文', () {
    MediaPlaybackTrace.record(
      stage: '播完',
      queue: 3,
      appended: 1,
      index: 0,
      playlist: true,
      outcome: 'failed',
      at: DateTime(2026, 12, 13, 21, 4),
    );
    final line = MediaPlaybackTrace.latest!;
    expect(line, endsWith('outcome=failed'));
    expect(line, isNot(contains('Exception')));
  });

  test('环形缓冲只留最近 capacity 条', () {
    for (var i = 0; i < MediaPlaybackTrace.capacity + 5; i++) {
      MediaPlaybackTrace.record(
        stage: '追加',
        queue: 20,
        appended: i,
        index: 0,
        playlist: true,
        at: DateTime(2026, 12, 13, 21, 0, i),
      );
    }
    final lines = MediaPlaybackTrace.reportLines();
    expect(lines, hasLength(MediaPlaybackTrace.capacity));
    expect(lines.last, contains('appended=16'));
    expect(lines.first, contains('appended=5'));
  });
}
