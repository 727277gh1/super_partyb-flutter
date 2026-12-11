import 'package:flutter_test/flutter_test.dart';
import 'package:spb_features/src/quick_capture/voice_command.dart';

void main() {
  test('免手整句重播别名及声明式句末标点', () {
    for (final text in [
      '重新播放刚刚的回复',
      '重新播放刚才的回复',
      '重新播放刚才的回答',
      '重播刚刚的回复',
      '重播刚才的回答',
      '再读一遍刚才的回答',
      '再读一遍刚刚的回复',
      '把刚才的回答再读一遍',
      '把刚刚的回复再播放一遍',
      '重播最近回复',
      '  再读一遍刚才的回答。 ',
      '重新播放刚刚的回复！',
    ]) {
      expect(matchHandsFreePlaybackCommand(text), isTrue, reason: text);
      expect(matchVoiceCommand(text).matched, isFalse, reason: '普通命令不增加重播');
    }
  });

  test('否定、引用、疑问、条件、复合句和普通正文不触发', () {
    for (final text in [
      '',
      '播放',
      '再来一遍',
      '不要重新播放刚刚的回复',
      '别再读一遍刚才的回答',
      '没让你重播最近回复',
      '重播最近回复？',
      '重播最近回复?',
      '重播最近回复吗',
      '重播最近回复呢',
      '能不能重播最近回复',
      '“重播最近回复”',
      '「重播最近回复」',
      '重播“最近回复”',
      '重播最近回复？。',
      '重播最近回复\n然后发送',
      '重播最近回复，然后打开设置',
      '先重播最近回复再发送',
      '如果可以重播最近回复',
      '帮我记录：重新播放刚刚的回复',
      '解释一下再读一遍刚才的回答是什么意思',
      '把重播最近回复写到草稿',
      '重新播放刚刚的回复并把三点改成四点',
      '重新播放，刚刚的回复',
    ]) {
      expect(matchHandsFreePlaybackCommand(text), isFalse, reason: text);
    }
  });
}
