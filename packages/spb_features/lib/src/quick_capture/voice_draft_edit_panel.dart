import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

/// 改写结果展示；草稿、撤销和重试状态由宿主持有。
class VoiceDraftEditPanel extends StatelessWidget {
  const VoiceDraftEditPanel({
    super.key,
    required this.changes,
    required this.warnings,
    required this.onUndo,
    required this.onRetry,
    required this.retryEnabled,
    this.summarize = false,
  });

  final List<VoiceDraftChange> changes;
  final List<String> warnings;
  final VoidCallback onUndo;
  final VoidCallback? onRetry;
  final bool retryEnabled;
  final bool summarize;

  @override
  Widget build(BuildContext context) {
    if (changes.isEmpty && onRetry == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: SpbSpacing.xs),
      child: Column(
        key: const ValueKey('overlay-voice-edit-diff'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (changes.isNotEmpty)
            if (summarize && changes.length > 1)
              SpbExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('已改写 ${changes.length} 处'),
                children: [
                  for (final change in changes)
                    Text('${change.from} → ${change.to}'),
                ],
              )
            else
              Text(
                '改写差异：${changes.map((c) => '${c.from} → ${c.to}').join('；')}',
              ),
          if (warnings.isNotEmpty) Text('提示：${warnings.join('；')}'),
          Wrap(
            spacing: SpbSpacing.xs,
            children: [
              // 失败时草稿未变、没有 diff，但同样需要「撤销/放弃这次改写」
              // 的可见出口，否则门控文案要求撤销却没有按钮可按。
              if (changes.isNotEmpty || onRetry != null)
                TextButton(
                  key: const ValueKey('overlay-voice-edit-undo'),
                  onPressed: onUndo,
                  child: Text(changes.isNotEmpty ? '撤销改写' : '放弃改写'),
                ),
              if (onRetry != null)
                TextButton(
                  key: const ValueKey('overlay-voice-edit-retry'),
                  onPressed: retryEnabled ? onRetry : null,
                  child: const Text('重试改写'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
