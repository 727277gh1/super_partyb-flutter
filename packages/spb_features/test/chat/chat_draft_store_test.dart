import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  test('按对话保存、清空与去重通知', () {
    final store = ChatDraftStore();
    var notifications = 0;
    store.addListener(() => notifications++);

    expect(store.textOf('g1'), isNull);
    store.setText('g1', '第一句');
    expect(store.textOf('g1'), '第一句');
    expect(notifications, 1);

    // 相同内容不重复通知。
    store.setText('g1', '第一句');
    expect(notifications, 1);

    store.setText('g2', '另一个对话');
    expect(store.textOf('g2'), '另一个对话');
    expect(store.textOf('g1'), '第一句');
    expect(notifications, 2);

    // 空白等价于清除。
    store.setText('g1', '   ');
    expect(store.textOf('g1'), isNull);
    expect(notifications, 3);

    store.setText('g2', '');
    expect(store.textOf('g2'), isNull);
    expect(notifications, 4);
    store.setText('g2', '');
    expect(notifications, 4);
  });
}
