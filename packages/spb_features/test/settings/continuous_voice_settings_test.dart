import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

void main() {
  testWidgets('模式选择保存偏好但不等于发送授权', (tester) async {
    VoiceSendMode? mode;
    bool? handsFreeWake;
    bool? handsFreeTts;
    bool? handsFreeStatusTts;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ContinuousVoiceSettingsCard(
              preferences: const VoiceSendPreferences(),
              onModeChanged: (value) => mode = value,
              onHandsFreeWakeEnabledChanged: (value) => handsFreeWake = value,
              onHandsFreeTtsEnabledChanged: (value) => handsFreeTts = value,
              onHandsFreeStatusTtsEnabledChanged: (value) =>
                  handsFreeStatusTts = value,
              desktop: true,
            ),
          ),
        ),
      ),
    );

    expect(find.text('手动发送（默认）'), findsOneWidget);
    expect(find.text('两种方式都可以听写。'), findsOneWidget);
    expect(find.textContaining('Alt + Space'), findsOneWidget);
    expect(find.textContaining('自然语言'), findsNothing);
    expect(find.text('声纹过滤'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('voice-send-mode-strict')));
    expect(mode, VoiceSendMode.strictConfirmation);
    await tester.tap(find.byKey(const ValueKey('hands-free-wake')));
    expect(handsFreeWake, isTrue);
    expect(find.byKey(const ValueKey('hands-free-tts')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('hands-free-tts')));
    await tester.tap(find.byKey(const ValueKey('hands-free-tts')));
    expect(handsFreeTts, isTrue);
    final statusSwitch = find.byKey(const ValueKey('hands-free-status-tts'));
    await tester.ensureVisible(statusSwitch);
    expect(
      tester.widget<SwitchListTile>(statusSwitch).value,
      isFalse,
      reason: '状态提示语音默认关闭',
    );
    await tester.tap(statusSwitch);
    expect(handsFreeStatusTts, isTrue);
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

  test('存量仅统计和曾启用声纹过滤的严格模式按手动处理', () {
    VoiceSendPreferences prefs(
      VoiceSendMode legacy, {
      bool filter = false,
      String? explicitMode,
    }) => VoiceSendPreferences.fromStored(
      mode: legacy.name,
      voiceprintFilterEnabled: filter,
      explicitMode: explicitMode,
      handsFreeWakeEnabled: true,
      handsFreeTtsEnabled: true,
    );

    expect(prefs(VoiceSendMode.naturalLanguageShadow).mode, VoiceSendMode.off);
    final blocked = prefs(VoiceSendMode.strictConfirmation, filter: true);
    expect(blocked.mode, VoiceSendMode.off);
    expect(blocked.toSettings().enabled, isFalse);
    expect(blocked.handsFreeWakeEnabled, isTrue);
    expect(blocked.handsFreeTtsEnabled, isTrue);
    expect(
      prefs(VoiceSendMode.strictConfirmation).toSettings().enabled,
      isTrue,
    );
    expect(
      prefs(
        VoiceSendMode.strictConfirmation,
        explicitMode: 'off',
      ).toSettings().enabled,
      isFalse,
    );
    expect(
      prefs(
        VoiceSendMode.strictConfirmation,
        filter: true,
        explicitMode: VoiceSendMode.strictConfirmation.name,
      ).toSettings().enabled,
      isTrue,
    );
    expect(
      voiceSendModeChoicePreferenceKey('user-a'),
      isNot(voiceSendModeChoicePreferenceKey('user-b')),
    );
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
    expect(
      voiceHandsFreeStatusTtsPreferenceKey('user-a'),
      isNot(voiceHandsFreeStatusTtsPreferenceKey('user-b')),
    );
    expect(
      const VoiceSendPreferences().handsFreeStatusTtsEnabled,
      isFalse,
      reason: '系统提示语音默认关闭：默认不得自己出声',
    );
  });
}
