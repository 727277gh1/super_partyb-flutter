import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  test('思考阶段把耗时提升为行内标签，详情不重复', () {
    final summary = deriveTurnStatus(
      isStreaming: true,
      phase: TurnStatusKind.thinking,
      activity: TurnActivitySnapshot(
        turnId: 't1',
        elapsedMs: 12000,
        at: DateTime.utc(2024),
        lastEventType: 'thought',
      ),
    )!;
    expect(summary.text, '思考中');
    expect(summary.elapsedLabel, '已运行 12 秒');
    expect(summary.detail, '最近：思考');
  });

  test('非思考阶段不额外拆出行内耗时', () {
    final summary = deriveTurnStatus(
      isStreaming: true,
      phase: TurnStatusKind.replying,
      activity: TurnActivitySnapshot(
        turnId: 't1',
        elapsedMs: 12000,
        at: DateTime.utc(2024),
        lastEventType: 'message',
      ),
    )!;
    expect(summary.elapsedLabel, isNull);
    expect(summary.detail, contains('已运行 12 秒'));
  });
}
