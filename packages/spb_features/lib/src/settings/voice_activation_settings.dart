import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_ui/spb_ui.dart';

/// 显式开启本地唤醒监听；模板只存在本机，待机音频不上传。
class VoiceActivationSettings extends StatefulWidget {
  const VoiceActivationSettings({super.key, required this.controller});
  final VoiceActivationController controller;

  @override
  State<VoiceActivationSettings> createState() =>
      _VoiceActivationSettingsState();
}

class _VoiceActivationSettingsState extends State<VoiceActivationSettings> {
  bool _showEnrollment = false;
  VoiceActivationController get controller => widget.controller;

  @override
  void didUpdateWidget(covariant VoiceActivationSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      if (_showEnrollment && oldWidget.controller.speakerExtractor != null) {
        oldWidget.controller.cancelRegistration();
      }
      _showEnrollment = false;
    }
  }

  @override
  void dispose() {
    if (_showEnrollment && controller.speakerExtractor != null) {
      controller.cancelRegistration();
    }
    super.dispose();
  }

  Future<void> _clearTemplates({required bool recordAgain}) async {
    final activation = controller;
    final confirmed = await showSpbConfirmDialog(
      context,
      title: recordAgain ? '重新录制唤醒词？' : '删除唤醒词？',
      message: recordAgain && activation.speakerExtractor != null
          ? '重新录制 3 遍唤醒词和一句自然语句。完成前保留原档案。'
          : '这会停止监听并删除本机唤醒词和关联声纹。',
      confirmLabel: recordAgain ? '重新录制' : '删除',
      destructive: !recordAgain,
    );
    if (!confirmed || !mounted || controller != activation) return;
    if (recordAgain && activation.speakerExtractor != null) {
      await activation.stop();
      if (mounted && controller == activation) {
        setState(() => _showEnrollment = true);
      }
      return;
    }
    await activation.clearTemplates();
    if (!mounted || controller != activation) return;
    if (activation.templates.isEmpty) {
      setState(() => _showEnrollment = recordAgain);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final count = controller.templates.length;
      final unified = controller.speakerExtractor != null;
      return SpbCard.group(
        key: const ValueKey('voice-activation-settings'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '语音唤醒（实验功能）',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Text('打开免手页即可直接说话，无需唤醒词。只有想用声音打开输入入口时，才需要开启下面的监听。'),
              const Text(
                '移动端开麦时会优先选择已连接的有线、USB 或蓝牙耳机麦克风；没有耳机或系统不允许时回退内置麦克风，不保证一定使用耳机麦克风。Windows/Linux 由系统默认输入设备决定，请在系统声音设置里把耳机麦克风设为默认输入。更换耳机或麦克风后建议重新录制唤醒词/注册声纹并实测；插拔或切换设备后需重新开启监听，录音时当前输入设备断开可能导致采集暂停。',
                key: ValueKey('voice-microphone-route-help'),
              ),
              SwitchListTile.adaptive(
                key: const ValueKey('voice-enable'),
                contentPadding: EdgeInsets.zero,
                title: const Text('监听唤醒词'),
                subtitle: Text(
                  controller.usesFixedWake
                      ? '说「${FixedWakeDetector.phrase}」即可唤醒，可紧接着说正文。待机音频仅在本机处理。'
                      : count < 3
                      ? '启用唤醒监听前，需先录制唤醒词。'
                      : '开启后持续用麦克风匹配唤醒词。待机音频不上传；唤醒后的语音会上传转写。',
                ),
                value: controller.enabled,
                onChanged:
                    controller.loaded &&
                        controller.foreground &&
                        (!controller.busy || controller.enabled)
                    ? (enabled) {
                        if (enabled && !controller.canListenForWake) {
                          setState(() => _showEnrollment = true);
                          return;
                        }
                        if (_showEnrollment && unified) {
                          controller.cancelRegistration();
                        }
                        setState(() => _showEnrollment = false);
                        controller.setEnabled(enabled);
                      }
                    : null,
              ),
              if (controller.openFixedWakeDetector != null && count >= 3)
                SwitchListTile.adaptive(
                  title: const Text('使用固定唤醒词「${FixedWakeDetector.phrase}」'),
                  subtitle: const Text('关闭后使用自录唤醒词。停止监听后可切换。'),
                  value: controller.usesFixedWake,
                  onChanged:
                      controller.busy ||
                          controller.enabled ||
                          controller.continuousMode
                      ? null
                      : controller.setFixedWakePreference,
                ),
              if (controller.usesFixedWake && count < 3 && !_showEnrollment)
                TextButton(
                  onPressed:
                      controller.busy ||
                          controller.enabled ||
                          controller.continuousMode
                      ? null
                      : () => setState(() => _showEnrollment = true),
                  child: const Text('录制自定义唤醒词'),
                ),
              if (controller.saveMuteDuringPlayback != null)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('助手播报时关闭麦克风'),
                  subtitle: const Text('外放容易误触时可开启。播报期间请用按钮跳过或停止，播完按原状态恢复听写。'),
                  value: controller.muteDuringPlayback,
                  onChanged: controller.canChangePlaybackPreference
                      ? controller.setMuteDuringPlayback
                      : null,
                ),
              if (unified)
                SwitchListTile.adaptive(
                  title: const Text('优先听本人（实验功能）'),
                  subtitle: Text(
                    controller.enabled || controller.continuousMode
                        ? '请先停止监听，再更改说话人设置。'
                        : controller.hasSpeaker
                        ? '按本机声纹筛选连续听写和回复口令。短口令可能需要重说，不能用于身份认证。'
                        : '需要先在本机注册声纹。不保存原始录音。',
                  ),
                  value: controller.preferSpeaker,
                  onChanged:
                      controller.busy ||
                          controller.enabled ||
                          controller.continuousMode
                      ? null
                      : (v) {
                          if (!controller.hasSpeaker) {
                            setState(() => _showEnrollment = true);
                            return;
                          }
                          controller.setPreferSpeaker(v);
                        },
                ),
              if (controller.speakerReferenceWarning case final warning?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    warning,
                    key: const ValueKey('voice-speaker-reference-warning'),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: Theme.of(context).colorScheme.error),
                  ),
                ),
              if (_showEnrollment) ...[
                Text(
                  unified
                      ? '分四次录制：同一唤醒词三遍，再读一句不同的话。只在本机保存模板和声纹，完成后可开启“优先听本人”。'
                      : '选一句短语，例如“你好乙方”。每次点录制后说一遍，再停顿。录满 3 遍后即可开启监听；模板只保存在本机。',
                ),
                const SizedBox(height: 8),
                Text(
                  unified
                      ? '唤醒词：${controller.enrollmentStep} / 3；${controller.naturalSample
                            ? "请读：今天的天气很好，我准备出门散步。"
                            : controller.hasSpeaker
                            ? "已有可用声纹"
                            : "再采集一句自然语音"}'
                      : '已录制 $count / 5 个模板（至少需要 3 个）',
                ),
                OutlinedButton.icon(
                  key: const ValueKey('voice-enroll'),
                  onPressed:
                      controller.loaded &&
                          controller.foreground &&
                          !controller.busy &&
                          controller.phase != VoiceActivationPhase.paused &&
                          (unified || count < 5)
                      ? controller.enroll
                      : null,
                  icon: const Icon(Icons.keyboard_voice_outlined),
                  label: Text(
                    controller.naturalSample ? '录制自然语句并保存' : '录制一遍唤醒词',
                  ),
                ),
              ],
              if (_showEnrollment && unified)
                TextButton(
                  onPressed: controller.busy
                      ? null
                      : () {
                          controller.cancelRegistration();
                          setState(() => _showEnrollment = false);
                        },
                  child: const Text('结束注册'),
                ),
              if (count > 0)
                Wrap(
                  spacing: 8,
                  children: [
                    if (!_showEnrollment)
                      TextButton(
                        onPressed: controller.loaded && !controller.busy
                            ? () => _clearTemplates(recordAgain: true)
                            : null,
                        child: const Text('重新录制'),
                      ),
                    TextButton(
                      key: const ValueKey('voice-clear-templates'),
                      onPressed: controller.loaded && !controller.busy
                          ? () => _clearTemplates(recordAgain: false)
                          : null,
                      child: const Text('删除唤醒词'),
                    ),
                  ],
                ),
              if (controller.foregroundOnly) ...[
                const Text(
                  '仅在应用前台监听，后台和锁屏时不会录音。',
                  key: ValueKey('voice-foreground-help'),
                ),
                SwitchListTile.adaptive(
                  key: const ValueKey('voice-resume-on-foreground'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('回到前台后恢复监听'),
                  subtitle: const Text('默认关闭；开启后回到应用会重新打开麦克风。'),
                  value: controller.resumeOnForeground,
                  onChanged: controller.loaded
                      ? controller.setResumeOnForeground
                      : null,
                ),
                const Text(
                  '也可长按应用图标或使用桌面小组件的「语音输入」，无需唤醒词即可录一条指令。',
                  key: ValueKey('voice-entry-help'),
                ),
              ] else
                const Text('重启应用后需重新开启监听。'),
              if (controller.phase != VoiceActivationPhase.off ||
                  controller.error != null)
                VoiceActivationControls(controller: controller),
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
  Widget build(BuildContext context) => SpbExpansionTile(
    key: const ValueKey('voice-diagnostics'),
    tilePadding: EdgeInsets.zero,
    title: const Text('唤醒没反应？'),
    subtitle: const Text('调整灵敏度，或查看本机诊断'),
    onExpansionChanged: (expanded) {
      _expanded = expanded;
      widget.controller.setDiagnosticsEnabled(expanded);
    },
    children: [
      if (!widget.controller.usesFixedWake) ...[
        Text(
          '匹配灵敏度：${widget.controller.threshold.toStringAsFixed(2)}',
          // 拖动滑块时小数位持续变。
          style: SpbType.numeric(
            Theme.of(context).textTheme,
            base: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        Slider(
          key: const ValueKey('voice-sensitivity'),
          min: 0.02,
          max: 0.40,
          divisions: 38,
          label: widget.controller.threshold.toStringAsFixed(2),
          value: widget.controller.threshold,
          onChanged: widget.controller.setThreshold,
        ),
        const Text('向右更容易唤醒，也更容易误触发。换麦克风或环境后可重新录制。'),
      ],
      const SizedBox(height: 8),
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
            if (widget.controller.usesFixedWake)
              const Text('固定唤醒词在本机流式检测。可查看有效帧、唤醒次数和最近事件。')
            else
              const Text(
                '距离越小越相似，不是识别概率。先确认有效帧持续增加，再看说话时 RMS 是否高于能量门槛，'
                '最后看 DTW 距离是否低于阈值。停嘴后判定会回到「待机中，等待唤醒词」，不是故障。'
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
                      icon: const Icon(
                        Icons.keyboard_voice_outlined,
                        size: SpbIconSize.compact,
                      ),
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
                      // 全局指示条位于 MaterialApp.builder，祖先没有 Overlay，
                      // 用 `tooltip` 会在悬停时找不到 Overlay；故名字只写在
                      // `Icon.semanticLabel` 上（读屏有、鼠标无提示）。
                      icon: const Icon(
                        Icons.close,
                        size: SpbIconSize.compact,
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
