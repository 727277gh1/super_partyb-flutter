import 'package:flutter_test/flutter_test.dart';

import 'package:spb_features/spb_features.dart';

/// 语音命令匹配是**纯函数**（无 Flutter、无路由、无副作用），故用普通
/// `test` 而不是 `testWidgets`：这组用例要穷举的是「哪个词算命令」，
/// 拉起整棵 widget 树只会让失败原因变模糊。
void main() {
  group('归一化', () {
    test('去句末标点与空白', () {
      expect(normalizeVoiceText('打开设置。'), '打开设置');
      expect(normalizeVoiceText('  打开 设置  '), '打开设置');
      expect(normalizeVoiceText('打开设置？'), '打开设置');
    });

    test('剥离开头客套语（可多次）', () {
      expect(normalizeVoiceText('请打开设置'), '打开设置');
      expect(normalizeVoiceText('请帮我返回'), '返回');
      expect(normalizeVoiceText('麻烦重录一下'), '重录一下');
    });

    test('客套语单独成句时保留（不能归一成空串）', () {
      // 只有「请」这一句不是命令，若被剥成空串，会与「空文本」混淆。
      expect(normalizeVoiceText('请'), '请');
    });
  });

  group('纯语气词过滤', () {
    test('整句只有语气词/标点时丢弃', () {
      for (final text in ['嗯', '嗯。', ' 呃 ', '啊啊', '嗯嗯！', '……', '']) {
        expect(isVoiceFillerOnly(text), isTrue, reason: '「$text」应视为噪声');
      }
    });

    test('含实词或命令的句子不丢弃', () {
      for (final text in ['嗯，三点开会', '三点开会', '然后', '那个报告', '嗯嗯好的']) {
        expect(isVoiceFillerOnly(text), isFalse, reason: '「$text」不是纯语气词');
      }
    });
  });

  group('精确匹配', () {
    test('规范说法与别名都命中同一条命令', () {
      expect(matchVoiceCommand('打开设置').command, VoiceCommand.openSettings);
      expect(matchVoiceCommand('打开设置页').command, VoiceCommand.openSettings);
      expect(matchVoiceCommand('去设置').command, VoiceCommand.openSettings);
      expect(matchVoiceCommand('返回').command, VoiceCommand.goBack);
      expect(matchVoiceCommand('重录').command, VoiceCommand.rerecord);
      expect(matchVoiceCommand('取消').command, VoiceCommand.cancel);
    });

    test('带标点与客套语的整句同样命中', () {
      expect(matchVoiceCommand('请帮我打开设置！').command, VoiceCommand.openSettings);
    });

    test('普通听写内容不命中（宁可不说，不能误执行）', () {
      for (final text in [
        '打开设置并把标题改成周报',
        '设置是什么意思',
        '返回上一页看看那个报告',
        '今天天气不错',
        '',
        '。',
      ]) {
        expect(
          matchVoiceCommand(text).command,
          isNull,
          reason: '「$text」不应被当成命令',
        );
      }
    });

    test('超长文本提前放弃（不必逐别名比对）', () {
      // 这是一整段话，绝不可能是一条命令；长度上限只是提前退出的优化，
      // 断言的是**结论**，不是性能。
      final long = '打开设置' * 10;
      expect(matchVoiceCommand(long).matched, isFalse);
    });
  });

  group('歧义与闭集', () {
    test('别名集合互不相交：每条别名只属于一个命令', () {
      // 这是**结构约束**而不是行为断言：将来给某个命令加别名时若撞了另一条
      // 命令的别名，唯一命中就变成歧义，表现为「本来能用的命令突然失效」。
      final owners = <String, VoiceCommand>{};
      for (final entry in voiceCommandAliases.entries) {
        for (final alias in entry.value) {
          expect(
            owners.putIfAbsent(alias, () => entry.key),
            entry.key,
            reason: '别名「$alias」同时属于 ${owners[alias]} 与 ${entry.key}',
          );
          // 别名必须自身已是规范化形态，否则匹配永远不命中。
          expect(
            normalizeVoiceText(alias),
            alias,
            reason: '别名「$alias」不是规范化后的写法',
          );
        }
      }
    });

    test('闭集里没有发送 / 删除 / 登出这类不可逆动作', () {
      // 首阶段刻意不开放：这些要么不可逆，要么必须先确定操作对象，
      // 而语音识别在此之上又加了一层不确定性。
      final aliases = voiceCommandAliases.values.expand((v) => v).toSet();
      for (final risky in ['发送', '删除', '清空', '登出', '退出登录', '删除草稿']) {
        expect(aliases.contains(risky), isFalse, reason: '不应开放「$risky」');
      }
    });
  });

  group('重输控制短语（跳过这句）', () {
    test('整句规范说法与别名命中跳过', () {
      for (final text in ['跳过这句', '跳过这句。', '跳过这段', '这句跳过', '跳过吧', '请跳过这句']) {
        expect(
          matchVoiceReentryControl(text),
          isTrue,
          reason: '「$text」应识别为跳过当前问题',
        );
      }
    });

    test('疑问不算下令', () {
      for (final text in ['跳过这句吗？', '跳过这句吗', '跳过？', '能不能跳过这句？']) {
        expect(
          matchVoiceReentryControl(text),
          isFalse,
          reason: '「$text」是在提问，不能直接跳过',
        );
      }
    });

    test('否定不误执行', () {
      for (final text in ['不要跳过这句', '别跳过', '不跳过这句', '没说要跳过这句']) {
        expect(
          matchVoiceReentryControl(text),
          isFalse,
          reason: '「$text」是否定，不是跳过',
        );
      }
    });

    test('引用与复合句都不算控制', () {
      for (final text in [
        '“跳过这句”',
        '"跳过这句"',
        '「跳过这句」',
        '跳过这句然后打开设置',
        '他说跳过这句',
        '跳过刚才那个会议',
      ]) {
        expect(
          matchVoiceReentryControl(text),
          isFalse,
          reason: '「$text」不应触发跳过',
        );
      }
    });

    test('别名是规范化整句，且与命令闭集不相交', () {
      final commandAliases = voiceCommandAliases.values
          .expand((v) => v)
          .toSet();
      for (final alias in voiceReentryControlAliases.values.expand((v) => v)) {
        expect(normalizeVoiceText(alias), alias, reason: '别名「$alias」未规范化');
        expect(
          commandAliases.contains(alias),
          isFalse,
          reason: '「$alias」不应同时属于命令模式闭集',
        );
      }
    });
  });
}
