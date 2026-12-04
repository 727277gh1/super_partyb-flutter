import 'package:flutter/material.dart';
import 'package:spb_platform/spb_platform.dart';

/// 显式开启模板监听；模板只存在本机，待机音频不上传。
class VoiceActivationSettingsCard extends StatelessWidget {
  const VoiceActivationSettingsCard({super.key, required this.controller});
  final VoiceActivationController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final count = controller.templates.length;
      return Card(
        key: const ValueKey('voice-activation-settings'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '语音唤醒（实验功能）',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                '选一个 0.4～3 秒的短语，例如“你好乙方”，用同一麦克风录制至少 3 遍。'
                '每次点击录制后说一遍，然后停顿。模板仅保存在本机，可随时删除。',
              ),
              if (controller.foregroundOnly) ...[
                const SizedBox(height: 8),
                const Text(
                  '仅在应用前台监听。切到后台或锁屏会停止监听和未完成的录音、转写；'
                  '回到前台后需要重新开启。',
                  key: ValueKey('voice-foreground-help'),
                ),
              ],
              const SizedBox(height: 8),
              Text('已录制 $count / 5 个模板（至少需要 3 个）'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('voice-enroll'),
                    onPressed:
                        controller.loaded &&
                            controller.foreground &&
                            !controller.busy &&
                            controller.phase != VoiceActivationPhase.paused &&
                            count < 5
                        ? controller.enroll
                        : null,
                    icon: const Icon(Icons.mic_outlined),
                    label: const Text('录制一遍唤醒词'),
                  ),
                  TextButton(
                    key: const ValueKey('voice-clear-templates'),
                    onPressed:
                        controller.loaded && !controller.busy && count > 0
                        ? controller.clearTemplates
                        : null,
                    child: const Text('删除全部模板'),
                  ),
                ],
              ),
              SwitchListTile(
                key: const ValueKey('voice-enable'),
                contentPadding: EdgeInsets.zero,
                title: const Text('监听唤醒词'),
                subtitle: const Text(
                  '开启后持续使用麦克风；重启应用后默认关闭。待机音频不上传，'
                  '唤醒后的指令会上传到后端转写，文字回填草稿，由你确认发送。',
                ),
                value: controller.enabled,
                onChanged:
                    controller.loaded &&
                        controller.foreground &&
                        count >= 3 &&
                        (!controller.busy || controller.enabled)
                    ? controller.setEnabled
                    : null,
              ),
              Text('匹配灵敏度：${controller.threshold.toStringAsFixed(2)}'),
              Slider(
                key: const ValueKey('voice-sensitivity'),
                min: 0.02,
                max: 0.14,
                divisions: 12,
                label: controller.threshold.toStringAsFixed(2),
                value: controller.threshold,
                onChanged: controller.setThreshold,
              ),
              const Text(
                '向右更容易唤醒，也更容易误触发。换麦克风或环境后建议重新录制。'
                '这是录音模板匹配，不能用于身份认证。',
              ),
              const SizedBox(height: 8),
              VoiceActivationControls(controller: controller),
            ],
          ),
        ),
      );
    },
  );
}

class VoiceActivationControls extends StatelessWidget {
  const VoiceActivationControls({super.key, required this.controller});
  final VoiceActivationController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(controller.status, key: const ValueKey('voice-status')),
        if (controller.error != null &&
            controller.phase != VoiceActivationPhase.error)
          Text(controller.error!),
        Wrap(
          spacing: 8,
          children: [
            if (controller.phase == VoiceActivationPhase.recording)
              TextButton(
                onPressed: controller.finishRecording,
                child: const Text('结束并转写'),
              ),
            if (controller.canRetry)
              TextButton(
                onPressed: controller.retryTranscription,
                child: const Text('重试转写'),
              ),
            if (controller.phase == VoiceActivationPhase.recording ||
                controller.canRetry)
              TextButton(
                onPressed: controller.cancelRecording,
                child: const Text('取消本次录音'),
              ),
            if (controller.phase == VoiceActivationPhase.enrolling ||
                controller.phase == VoiceActivationPhase.starting ||
                controller.enabled)
              TextButton(
                key: const ValueKey('voice-stop'),
                onPressed: controller.stop,
                child: const Text('停止监听和录音'),
              ),
          ],
        ),
      ],
    ),
  );
}

/// 全局可见的麦克风状态与停止入口；隐藏到托盘后可重新显示窗口查看。
class VoiceActivationIndicator extends StatelessWidget {
  const VoiceActivationIndicator({
    super.key,
    required this.controller,
    required this.onOpen,
    required this.child,
  });
  final VoiceActivationController controller;
  final VoidCallback onOpen;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final visible =
          controller.phase != VoiceActivationPhase.off &&
          controller.phase != VoiceActivationPhase.paused;
      return Stack(
        children: [
          child,
          if (visible)
            Positioned(
              right: 12,
              top: MediaQuery.paddingOf(context).top + 8,
              child: Material(
                elevation: 4,
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(20),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton.icon(
                      onPressed: onOpen,
                      icon: const Icon(Icons.mic, size: 18),
                      label: Text(switch (controller.phase) {
                        VoiceActivationPhase.enrolling => '录制唤醒词中',
                        VoiceActivationPhase.recording => '正在录制指令',
                        VoiceActivationPhase.transcribing => '语音转写中',
                        VoiceActivationPhase.error => '语音唤醒异常',
                        _ => '语音唤醒',
                      }),
                    ),
                    IconButton(
                      onPressed: controller.stop,
                      // 全局指示条位于 MaterialApp.builder，祖先没有 Overlay。
                      icon: const Icon(
                        Icons.close,
                        size: 18,
                        semanticLabel: '停止监听和录音',
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}
