import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

void main() {
  test('发送和确认必须匹配整句带声调的音节', () {
    for (final phrase in ['f ā s òng', 'q uè r èn', 'q üè r èn f ā s òng']) {
      expect(
        LocalVoiceCommandRecognizer.matchTokens(phrase.split(' ')),
        LocalVoiceCommand.send,
      );
    }
    for (final phrase in [
      'b ù f ā s òng',
      'f ā s òng m a',
      'q uè r èn sh í j iān',
      'f á s òng',
    ]) {
      expect(
        LocalVoiceCommandRecognizer.matchTokens(phrase.split(' ')),
        isNull,
      );
    }
  });

  // 播报/等待期的三条停止类口令（§11.30）：必须是整句，不能成为正文里的
  // 一个词，也不能与「跳过这句」互为前缀。
  test('跳过 / 停止 / 算了 只在整句时命中停止类口令', () {
    const cases = {
      't iao g uo': LocalVoiceCommand.skipPlayback,
      't iāo g uò': LocalVoiceCommand.skipPlayback,
      't ing zh i': LocalVoiceCommand.stopPlayback,
      's uan l e': LocalVoiceCommand.cancelWait,
      's uàn l e': LocalVoiceCommand.cancelWait,
      // 「算了吧」是更自然的说法，不收它用户会反复重试。
      's uan l e b a': LocalVoiceCommand.cancelWait,
      't iao g uo zh e j u': LocalVoiceCommand.skip,
    };
    for (final entry in cases.entries) {
      expect(
        LocalVoiceCommandRecognizer.matchTokens(entry.key.split(' ')),
        entry.value,
      );
    }
    // 正文里出现这些词不能当命令。
    for (final phrase in [
      'b ù y ao t iao g uo',
      't iao g uo zh e j u b u y ao',
      't ing zh i y i x ia',
      'w ǒ y ao s uan l e',
      'xi ān z ài b ù t ing',
    ]) {
      expect(
        LocalVoiceCommandRecognizer.matchTokens(phrase.split(' ')),
        isNull,
      );
    }
  });
}
