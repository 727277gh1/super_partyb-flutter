import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 平台自适应控件守卫（源码扫描）。
///
/// ## 为什么用源码扫描而不是 widget 测试
///
/// 本仓的 `SwitchListTile.adaptive` 在 iOS/macOS 上是**自绘** Cupertino 外观
/// （`Switch` 内部按 `isCupertino` 分支画轨道与滑块），widget 树里找不到
/// `CupertinoSwitch`——widget 测试无法区分 `.adaptive` 与普通构造。而这两者
/// 的差别正是用户在 iPhone 上第一眼看到的（Material 开关 vs 系统开关）。
///
/// 故这里直接钉住源码：设置页里所有开关都必须走 `.adaptive`，新增一处裸
/// `SwitchListTile(` 就会红。
void main() {
  test('设置类开关一律走 SwitchListTile.adaptive（iOS/macOS 用系统外观）', () {
    final root = Directory('lib/src');
    final offenders = <String>[];
    for (final entity in root.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      // 只看裸构造：`SwitchListTile(` 不带 `.adaptive`。
      final pattern = RegExp(r'SwitchListTile\s*\(');
      for (final match in pattern.allMatches(source)) {
        final line = source.substring(0, match.start).split('\n').length;
        offenders.add('${entity.path}:$line');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '这些位置用了非自适应的 SwitchListTile：${offenders.join(', ')}',
    );
  });

  test('确认类弹窗走 showSpbConfirmDialog（Cupertino 弹层 + 系统按钮）', () {
    // 简单确认框（标题 + 一句说明 + 取消/确认）必须走共用入口；含输入控件
    // 的复杂对话框仍留在 Material 弹层（见 showSpbConfirmDialog 的文档）。
    const expected = <String, String>{
      'lib/src/chat/group_list_tile.dart': '删除对话',
      'lib/src/chat/message_composer.dart': '清空上下文，重新开始？',
      'lib/src/settings/settings_page.dart': '退出登录',
      'lib/src/habit/habits_page.dart': '归档这个习惯？',
    };
    for (final entry in expected.entries) {
      final source = File(entry.key).readAsStringSync();
      expect(
        source.contains('showSpbConfirmDialog'),
        isTrue,
        reason: '${entry.key} 的「${entry.value}」确认框要走 showSpbConfirmDialog',
      );
    }
  });
}
