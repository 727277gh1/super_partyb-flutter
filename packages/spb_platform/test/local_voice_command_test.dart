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
      // 「不播了」：回复期只撤本轮自动播报，不改保存的偏好。
      'b u b o l e': LocalVoiceCommand.replyMuteOnce,
      'b ù b ō l e': LocalVoiceCommand.replyMuteOnce,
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
      'b u b o l e b a',
      'zh è sh ì b u b o l e',
      'b u b o l e m a',
    ]) {
      expect(
        LocalVoiceCommandRecognizer.matchTokens(phrase.split(' ')),
        isNull,
      );
    }
  });

  // §11.47：进度、口令清单与交付形态三条新口令。音节全部来自 tokens.txt。
  test('做到哪了 / 我能做什么 / 文字模式 / 通话模式 只在整句时命中', () {
    const cases = {
      'z uò d ào n ǎ l e': LocalVoiceCommand.progress,
      'z uo d ao n a l e': LocalVoiceCommand.progress,
      'x ian z ai z uo d ao n a l e': LocalVoiceCommand.progress,
      'w o n eng z uo sh en m e': LocalVoiceCommand.help,
      'w ǒ n éng z uò sh én m e': LocalVoiceCommand.help,
      'n eng z uo sh en m e': LocalVoiceCommand.help,
      'w en z i m o sh i': LocalVoiceCommand.modeText,
      'h uan ch eng w en z i': LocalVoiceCommand.modeText,
      't ong h ua m o sh i': LocalVoiceCommand.modeVoice,
      'h uan ch eng t ong h ua': LocalVoiceCommand.modeVoice,
    };
    for (final entry in cases.entries) {
      expect(
        LocalVoiceCommandRecognizer.matchTokens(entry.key.split(' ')),
        entry.value,
        reason: entry.key,
      );
    }
    // 句子里的这些词不能当命令，也不能与既有口令互为前缀。
    for (final phrase in [
      'n i z uo d ao n a l e',
      'z uo d ao n a l e m a',
      'w o n eng z uo sh en m e n i k an',
      'w o x i h uan w en z i m o sh i',
      't ong h ua m o sh i h en h ao',
      't ong h ua',
      'w en z i',
      'z uo d ao',
    ]) {
      expect(
        LocalVoiceCommandRecognizer.matchTokens(phrase.split(' ')),
        isNull,
        reason: phrase,
      );
    }
  });
}
