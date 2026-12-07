import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';

/// 连续语音发送模式设置。
///
/// 保存模式只表示「下次用户说确认时采用哪种门控」，**不等于**授权本次发送；
/// 每次发送仍需当前版本回显并通过严格资格检查。
class ContinuousVoiceSettingsCard extends StatelessWidget {
  const ContinuousVoiceSettingsCard({
    super.key,
    required this.preferences,
    required this.onModeChanged,
    required this.onVoiceprintFilterChanged,
    required this.onHandsFreeWakeEnabledChanged,
    required this.onHandsFreeTtsEnabledChanged,
  });

  final VoiceSendPreferences preferences;
  final ValueChanged<VoiceSendMode> onModeChanged;
  final ValueChanged<bool> onVoiceprintFilterChanged;
  final ValueChanged<bool> onHandsFreeWakeEnabledChanged;
  final ValueChanged<bool> onHandsFreeTtsEnabledChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const ValueKey('settings-continuous-voice'),
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              SpbSpacing.md,
              SpbSpacing.md,
              SpbSpacing.md,
              0,
            ),
            child: Text(
              '连续语音与发送确认',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.md),
            child: Text(
              '消息通过无归属投递进入队列，由服务端决定归属；'
              '转写、决策或发送处理期间不收音。'
              '保存模式不代表已授权发送：每次都要当前账号、会话、'
              '草稿与附件版本一致，并由新的语音确认触发。',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          _VoiceModeTile(
            key: const ValueKey('voice-send-mode-off'),
            mode: VoiceSendMode.off,
            selected: preferences.mode,
            title: '关闭（推荐）',
            subtitle: '语音只追加正文，不自动发送',
            onChanged: onModeChanged,
          ),
          _VoiceModeTile(
            key: const ValueKey('voice-send-mode-strict'),
            mode: VoiceSendMode.strictConfirmation,
            selected: preferences.mode,
            title: '严格确认（试用）',
            subtitle: '只有整句「发送」等闭集确认才复用提交事务',
            onChanged: onModeChanged,
          ),
          _VoiceModeTile(
            key: const ValueKey('voice-send-mode-shadow'),
            mode: VoiceSendMode.naturalLanguageShadow,
            selected: preferences.mode,
            title: '自然语言（仅统计）',
            subtitle: '只记录若开启会发送的 shadow，不执行发送',
            onChanged: onModeChanged,
          ),
          SwitchListTile(
            key: const ValueKey('voiceprint-filter'),
            value: preferences.voiceprintFilterEnabled,
            onChanged: onVoiceprintFilterChanged,
            title: const Text('声纹过滤'),
            subtitle: const Text('证据未知或不匹配时拒绝自动发送，绝不伪造本人匹配'),
          ),
          SwitchListTile(
            key: const ValueKey('hands-free-wake'),
            value: preferences.handsFreeWakeEnabled,
            onChanged: onHandsFreeWakeEnabledChanged,
            title: const Text('唤醒后进入免手页'),
            subtitle: const Text('大字显示状态与草稿，进入后自动开麦；关闭时仍用悬浮快速输入窗'),
          ),
          SwitchListTile(
            key: const ValueKey('hands-free-tts'),
            value: preferences.handsFreeTtsEnabled,
            onChanged: onHandsFreeTtsEnabledChanged,
            title: const Text('免手页发送后自动播报回复'),
            subtitle: const Text('复用该群已开启的语音回复；群未开启时只显示文字，不另行合成'),
          ),
          const SizedBox(height: SpbSpacing.sm),
        ],
      ),
    );
  }
}

class _VoiceModeTile extends StatelessWidget {
  const _VoiceModeTile({
    super.key,
    required this.mode,
    required this.selected,
    required this.title,
    required this.subtitle,
    required this.onChanged,
  });

  final VoiceSendMode mode;
  final VoiceSendMode selected;
  final String title;
  final String subtitle;
  final ValueChanged<VoiceSendMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(
        selected == mode
            ? Icons.radio_button_checked
            : Icons.radio_button_unchecked,
      ),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: () => onChanged(mode),
    );
  }
}
