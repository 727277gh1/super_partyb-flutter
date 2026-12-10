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
}
