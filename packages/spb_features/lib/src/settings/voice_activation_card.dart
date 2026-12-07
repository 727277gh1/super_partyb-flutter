import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
                Text(
                  controller.resumeOnForeground
                      ? '仅在应用前台监听。切到后台或锁屏会停止监听；回到前台会按下面的'
                            '偏好自动恢复，仍不会在后台录音。'
                      : '仅在应用前台监听。切到后台或锁屏会停止监听和未完成的录音、转写；'
                            '回到前台后需要重新开启。',
                  key: const ValueKey('voice-foreground-help'),
                ),
                const SizedBox(height: 8),
                // 两个快捷入口都落在主 Activity 的输入页上，不经过唤醒词；
                // 不写在这里的话用户只能靠“碰巧发现”长按图标。
                const Text(
                  '长按应用图标选「语音输入」，或把桌面小组件「语音输入」放到桌面，'
                  '可以跳过唤醒词直接录一条指令；两种入口同样要求应用在前台。',
                  key: ValueKey('voice-entry-help'),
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
              if (controller.foregroundOnly) ...[
                SwitchListTile(
                  key: const ValueKey('voice-resume-on-foreground'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('回到前台自动恢复监听'),
                  subtitle: const Text(
                    '默认关闭。开启后，从后台或锁屏回到应用时会自动重新开启麦克风，'
                    '不需要再手动点上面的开关；仍不会在后台录音。麦克风开启时系统'
                    '会显示提醒，不需要时可随时关掉此项。',
                  ),
                  // 模板不足或尚未加载时仍可改偏好：它只影响下次回前台的行为。
                  value: controller.resumeOnForeground,
                  onChanged: controller.loaded
                      ? controller.setResumeOnForeground
                      : null,
                ),
              ],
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
              const SizedBox(height: 8),
              _VoiceActivationDiagnosticsPanel(controller: controller),
            ],
          ),
        ),
      );
    },
  );
}

class _VoiceActivationDiagnosticsPanel extends StatefulWidget {
  const _VoiceActivationDiagnosticsPanel({required this.controller});
  final VoiceActivationController controller;

  @override
  State<_VoiceActivationDiagnosticsPanel> createState() =>
      _VoiceActivationDiagnosticsPanelState();
}

class _VoiceActivationDiagnosticsPanelState
    extends State<_VoiceActivationDiagnosticsPanel> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant _VoiceActivationDiagnosticsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.setDiagnosticsEnabled(false);
      widget.controller.setDiagnosticsEnabled(_expanded);
    }
  }

  @override
  void dispose() {
    widget.controller.setDiagnosticsEnabled(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    key: const ValueKey('voice-diagnostics'),
    tilePadding: EdgeInsets.zero,
    title: const Text('唤醒排查'),
    subtitle: const Text('仅显示本地状态和数值，不记录音频、模板特征或转写'),
    onExpansionChanged: (expanded) {
      _expanded = expanded;
      widget.controller.setDiagnosticsEnabled(expanded);
    },
    children: [
      ValueListenableBuilder<VoiceActivationDiagnostics>(
        valueListenable: widget.controller.diagnostics,
        builder: (context, diagnostic, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              diagnostic.report,
              key: const ValueKey('voice-diagnostic-report'),
            ),
            const SizedBox(height: 8),
            const Text(
              '距离越小越相似，不是识别概率。先确认有效帧持续增加，再看 RMS 是否超过能量门槛，'
              '最后看 DTW 距离是否低于阈值。全零帧也可能是真实静音，需结合系统麦克风开关检查。'
              '采集格式固定为 PCM16 / 16 kHz / 单声道。',
            ),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  key: const ValueKey('voice-copy-diagnostics'),
                  onPressed: () async {
                    final report = widget.controller
                        .diagnosticSnapshot()
                        .report;
                    try {
                      await Clipboard.setData(ClipboardData(text: report));
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(
                        context,
                      ).showSnackBar(const SnackBar(content: Text('已复制唤醒诊断')));
                    } catch (_) {
                      // 剪贴板不可用（无窗口/权限受限）时静默降级为手动选择：
                      // 这里没有可写的存储或日志读者，原文已在面板上可见。
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('复制失败，可长按选择诊断文字')),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('复制诊断'),
                ),
                TextButton(
                  key: const ValueKey('voice-reset-noise'),
                  onPressed:
                      diagnostic.phase == VoiceActivationPhase.listening.name
                      ? widget.controller.resetNoiseEstimate
                      : null,
                  child: const Text('重置噪声估计'),
                ),
              ],
            ),
          ],
        ),
      ),
    ],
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
    this.showIndicator = true,
  });
  final VoiceActivationController controller;
  final VoidCallback onOpen;
  final Widget child;

  /// 免手页已有状态与停止控件，避免浮条遮住页面的关闭入口。
  final bool showIndicator;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final visible =
          showIndicator &&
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
