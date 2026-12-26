import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_ui/spb_ui.dart';

typedef ContinuousVoiceSettingsCard = ContinuousVoiceSettings;

/// 连续听写的发送、入口和播报偏好。
class ContinuousVoiceSettings extends StatelessWidget {
  const ContinuousVoiceSettings({
    super.key,
    required this.preferences,
    required this.onModeChanged,
    required this.onHandsFreeWakeEnabledChanged,
    required this.onHandsFreeTtsEnabledChanged,
    required this.onHandsFreeStatusTtsEnabledChanged,
    this.desktop = false,
  });

  final VoiceSendPreferences preferences;
  final ValueChanged<VoiceSendMode> onModeChanged;
  final ValueChanged<bool> onHandsFreeWakeEnabledChanged;
  final ValueChanged<bool> onHandsFreeTtsEnabledChanged;
  final ValueChanged<bool> onHandsFreeStatusTtsEnabledChanged;
  final bool desktop;

  @override
  Widget build(BuildContext context) => SpbCard.group(
    key: const ValueKey('settings-continuous-voice'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Heading(title: '发送方式', description: '两种方式都可以听写。'),
        RadioGroup<VoiceSendMode>(
          groupValue:
              preferences.mode == VoiceSendMode.strictConfirmation &&
                  !preferences.voiceprintFilterEnabled
              ? VoiceSendMode.strictConfirmation
              : VoiceSendMode.off,
          onChanged: (mode) {
            if (mode != null) onModeChanged(mode);
          },
          child: const Column(
            children: [
              RadioListTile<VoiceSendMode>(
                key: ValueKey('voice-send-mode-off'),
                value: VoiceSendMode.off,
                title: Text('手动发送（默认）'),
                subtitle: Text('说完后，点发送按钮。'),
              ),
              RadioListTile<VoiceSendMode>(
                key: ValueKey('voice-send-mode-strict'),
                value: VoiceSendMode.strictConfirmation,
                title: Text('说“发送”确认'),
                subtitle: Text('免手对话中单独说“发送”或“确认”，即可发送当前草稿。'),
              ),
            ],
          ),
        ),
        const Divider(),
        _Heading(
          title: '唤醒后打开',
          description: desktop ? '也适用于 Alt + Space 和托盘的「快速输入」。' : null,
        ),
        RadioGroup<bool>(
          groupValue: preferences.handsFreeWakeEnabled,
          onChanged: (enabled) {
            if (enabled != null) onHandsFreeWakeEnabledChanged(enabled);
          },
          child: const Column(
            children: [
              RadioListTile<bool>(
                key: ValueKey('hands-free-wake-off'),
                value: false,
                title: Text('普通快速输入（默认）'),
              ),
              RadioListTile<bool>(
                key: ValueKey('hands-free-wake'),
                value: true,
                title: Text('免手对话'),
                subtitle: Text('大字显示状态和草稿，进入后自动开麦。'),
              ),
            ],
          ),
        ),
        SwitchListTile(
          key: const ValueKey('hands-free-tts'),
          value: preferences.handsFreeTtsEnabled,
          onChanged: onHandsFreeTtsEnabledChanged,
          title: const Text('免手对话中自动朗读回复'),
          subtitle: const Text('开启后，发送时会为目标群开启语音回复，并自动朗读。'),
        ),
        SwitchListTile(
          key: const ValueKey('hands-free-status-tts'),
          value: preferences.handsFreeStatusTtsEnabled,
          onChanged: onHandsFreeStatusTtsEnabledChanged,
          title: const Text('用系统语音播报状态提示'),
          subtitle: const Text('播报发送、回复到达、暂停、漏收和输入异常等固定提示，不朗读草稿或回复正文。'),
        ),
        const SizedBox(height: SpbSpacing.sm),
      ],
    ),
  );
}

class _Heading extends StatelessWidget {
  const _Heading({required this.title, this.description});

  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      SpbSpacing.md,
      SpbSpacing.sm,
      SpbSpacing.md,
      0,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        if (description case final text?)
          Text(text, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );
}
