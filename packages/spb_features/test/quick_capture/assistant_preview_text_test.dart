import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/spb_features.dart';

/// 收起态预览是「3 行摘要」，不是 Markdown 渲染器：但它也不能把
/// `**季度复盘**`、`- 时间：15:00` 这些标记原文丢给用户看。
///
/// 判据（展开态解析、收起态露字面星号，同一句话两种样子是缺陷）：
/// 1. 强调 / 行内代码 / 删除线的成对符号去掉；
/// 2. 列表符、标题井号、引用符去掉，但**保留行结构**（3 行能看出三条）；
/// 3. 链接与图片留文字（`[季度复盘](https://…)` → `季度复盘`）；
/// 4. `snake_case` 这类下划线标识符**不能**被当成强调标记删掉；
/// 5. 空输入返回空串（不抛）。
void main() {
  test('去掉强调与行内代码标记', () {
    expect(assistantPreviewText('好的，已记入**季度复盘**。'), '好的，已记入季度复盘。');
    expect(assistantPreviewText('用 `SpbSpinner` 替换转圈'), '用 SpbSpinner 替换转圈');
    expect(assistantPreviewText('~~旧值~~ → __新值__'), '旧值 → 新值');
    expect(assistantPreviewText('斜体 *重点* 与 2*3=6'), '斜体 重点 与 2*3=6');
  });

  test('列表/标题/引用符去掉但保留行结构', () {
    expect(assistantPreviewText('- 时间：15:00\n- 地点：会议室'), '时间：15:00\n地点：会议室');
    expect(assistantPreviewText('# 标题\n> 引用\n1. 第一步'), '标题\n引用\n第一步');
    expect(assistantPreviewText('第一行\n\n\n第二行'), '第一行\n第二行');
  });

  test('链接与图片留文字', () {
    expect(
      assistantPreviewText('详见 [季度复盘](https://dever.atjog.com/x)'),
      '详见 季度复盘',
    );
    expect(assistantPreviewText('![截图](file:///tmp/a.png)'), '截图');
  });

  test('围栏代码块只去围栏，代码本体保留', () {
    expect(assistantPreviewText('```dart\nfinal a = 1;\n```'), 'final a = 1;');
  });

  test('下划线标识符不被当成强调标记', () {
    expect(
      assistantPreviewText('字段 api_key_ref 与 model_tier'),
      '字段 api_key_ref 与 model_tier',
    );
  });

  test('空输入不抛', () {
    expect(assistantPreviewText(''), '');
    expect(assistantPreviewText('   \n  '), '');
  });
}
