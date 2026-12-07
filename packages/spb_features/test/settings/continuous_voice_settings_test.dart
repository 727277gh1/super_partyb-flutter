import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  testWidgets('模式选择保存偏好但不等于发送授权', (tester) async {
    VoiceSendMode? mode;
    bool? voiceprint;
    bool? handsFreeWake;
    bool? handsFreeTts;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ContinuousVoiceSettingsCard(
            preferences: const VoiceSendPreferences(),
            onModeChanged: (value) => mode = value,
            onVoiceprintFilterChanged: (value) => voiceprint = value,
            onHandsFreeWakeEnabledChanged: (value) => handsFreeWake = value,
            onHandsFreeTtsEnabledChanged: (value) => handsFreeTts = value,
          ),
        ),
      ),
    );

    expect(find.textContaining('无归属投递'), findsOneWidget);
    expect(find.textContaining('处理期间不收音'), findsOneWidget);
    expect(find.textContaining('不代表已授权发送'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('voice-send-mode-strict')));
    expect(mode, VoiceSendMode.strictConfirmation);
    await tester.tap(find.byKey(const ValueKey('voice-send-mode-shadow')));
    expect(mode, VoiceSendMode.naturalLanguageShadow);
    await tester.tap(find.byKey(const ValueKey('voiceprint-filter')));
    expect(voiceprint, isTrue);
    await tester.tap(find.byKey(const ValueKey('hands-free-wake')));
    expect(handsFreeWake, isTrue);
    expect(find.byKey(const ValueKey('hands-free-tts')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hands-free-tts')));
    expect(handsFreeTts, isTrue);
  });

  test('默认关闭；shadow 模式不产生自动发送资格', () {
    const defaults = VoiceSendPreferences();
    expect(defaults.mode, VoiceSendMode.off);
    expect(defaults.toSettings().enabled, isFalse, reason: '默认不得自动发送');

    final shadow = defaults
        .copyWith(mode: VoiceSendMode.naturalLanguageShadow)
        .toSettings();
    expect(shadow.enabled, isFalse, reason: '自然语言只 shadow，不执行');

    final strict = defaults
        .copyWith(mode: VoiceSendMode.strictConfirmation)
        .toSettings();
    expect(strict.enabled, isTrue);
  });

  test('偏好键按账号隔离，未知值回退关闭', () {
    expect(
      voiceSendModePreferenceKey('user-a'),
      isNot(voiceSendModePreferenceKey('user-b')),
    );
    expect(parseVoiceSendMode(null), VoiceSendMode.off);
    expect(parseVoiceSendMode('garbage'), VoiceSendMode.off);
    expect(
      parseVoiceSendMode(VoiceSendMode.strictConfirmation.name),
      VoiceSendMode.strictConfirmation,
    );
    expect(
      VoiceSendPreferences.fromStored(mode: 'garbage').mode,
      VoiceSendMode.off,
    );
    expect(
      voiceHandsFreeWakePreferenceKey('user-a'),
      isNot(voiceHandsFreeWakePreferenceKey('user-b')),
    );
    expect(const VoiceSendPreferences().handsFreeWakeEnabled, isFalse);
    expect(
      voiceHandsFreeTtsPreferenceKey('user-a'),
      isNot(voiceHandsFreeTtsPreferenceKey('user-b')),
    );
    expect(const VoiceSendPreferences().handsFreeTtsEnabled, isFalse);
  });
}
