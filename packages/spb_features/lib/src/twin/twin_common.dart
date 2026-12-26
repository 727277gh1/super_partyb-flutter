import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

/// 目标会话下拉项（装配层从对话列表映射，页面不依赖 `ChatApi`）。
class TwinGroupOption {
  const TwinGroupOption({required this.id, required this.title});

  final String id;
  final String title;

  String get label => title.isEmpty ? id : title;
}

/// 把异常翻成一句用户可读的话。
///
/// 文案优先取服务端 `error`（见 `twinErrorMessage`）——孪生端点的 503
/// 「孪生探索未启用」/「孪生委托未启用」是用户唯一能看懂的病因。
String twinErrorText(Object error, {String fallback = '操作失败，请重试'}) =>
    twinErrorMessage(error, fallback: fallback);

/// 时间显示：近 24h 用相对时间，更早显示日期；null 显示 `—`。
String twinFormatTime(DateTime? t) {
  if (t == null) return '—';
  final diff = DateTime.now().difference(t);
  if (diff.isNegative) {
    // 未来时间（到期时间、下次检查）按日期显示，别显示成「-3 小时前」。
    return _date(t);
  }
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  return _date(t);
}

String _date(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)}';
}

/// 到期/下次检查这类**未来**时间：统一显示到分钟。
String twinFormatDateTime(DateTime? t) {
  if (t == null) return '—';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)}';
}

/// 状态胶囊（列表里的状态词）。
class TwinStatusChip extends StatelessWidget {
  const TwinStatusChip({
    super.key,
    required this.label,
    this.emphasized = false,
  });

  final String label;

  /// true 时用主色（「草稿完成」「关注中」这类需要被看见的状态）。
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final fg = emphasized ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    final bg = emphasized
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SpbSpacing.sm,
        vertical: SpbSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(SpbRadius.pill),
      ),
      child: Text(label, style: SpbType.badge(textTheme)?.copyWith(color: fg)),
    );
  }
}

/// 页面级提示条（可用性说明 / 操作失败）。
///
/// 与 `ErrorBanner` 的分工：这里只需要「一句说明 + 可选图标」，不展示诊断串。
class TwinNotice extends StatelessWidget {
  const TwinNotice({
    super.key,
    required this.text,
    this.icon = Icons.info_outline,
    this.danger = false,
  });

  final String text;
  final IconData icon;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = danger ? scheme.onErrorContainer : scheme.onSurfaceVariant;
    final bg = danger ? scheme.errorContainer : scheme.surfaceContainerHighest;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(SpbSpacing.md),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(SpbRadius.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: SpbSpacing.lg, color: fg),
          const SizedBox(width: SpbSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: SpbType.listMeta(Theme.of(context).textTheme)
                  ?.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// 探索/委托条目里的一行元信息（标签 + 值）。
class TwinMetaRow extends StatelessWidget {
  const TwinMetaRow({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final style = SpbType.listMeta(Theme.of(context).textTheme)
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(top: SpbSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 72, child: Text(label, style: style)),
          Expanded(child: Text(value, style: style)),
        ],
      ),
    );
  }
}

/// 空列表占位（嵌在列表里，不占满整页）。
class TwinEmptyHint extends StatelessWidget {
  const TwinEmptyHint({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.xl),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: SpbType.listMeta(Theme.of(context).textTheme)
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// 委托/关注表单里的日期选择按钮。
class TwinDateField extends StatelessWidget {
  const TwinDateField({
    super.key,
    required this.label,
    required this.value,
    required this.onPick,
    this.fieldKey,
  });

  final String label;
  final DateTime? value;
  final VoidCallback onPick;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    final text = value == null ? '未选择' : twinFormatDateTime(value);
    return Row(
      children: [
        Expanded(
          child: Text(
            '$label：$text',
            style: SpbType.body(Theme.of(context).textTheme),
          ),
        ),
        TextButton(
          key: fieldKey,
          onPressed: onPick,
          child: Text(value == null ? '选择' : '修改'),
        ),
      ],
    );
  }
}

/// 选择探索条目（关注表单用）。
class TwinExplorationDropdown extends StatelessWidget {
  const TwinExplorationDropdown({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
    this.fieldKey,
  });

  final List<TwinExploration> items;
  final String value;
  final ValueChanged<String> onChanged;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<String>(
      key: fieldKey,
      initialValue: items.any((e) => e.id == value) ? value : '',
      isExpanded: true,
      decoration: const InputDecoration(labelText: '关注哪条探索'),
      items: [
        const DropdownMenuItem(value: '', child: Text('请选择')),
        for (final e in items)
          DropdownMenuItem(
            value: e.id,
            child: Text(
              e.question.isEmpty ? e.topicKey : e.question,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (v) => onChanged(v ?? ''),
    );
  }
}

/// 选择目标会话（关注/委托/交接用）。
class TwinGroupDropdown extends StatelessWidget {
  const TwinGroupDropdown({
    super.key,
    required this.groups,
    required this.value,
    required this.onChanged,
    this.label = '在哪个会话里关注',
    this.allowEmpty = false,
    this.emptyLabel = '不指定',
    this.fieldKey,
  });

  final List<TwinGroupOption> groups;
  final String value;
  final ValueChanged<String> onChanged;
  final String label;
  final bool allowEmpty;
  final String emptyLabel;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<String>(
      key: fieldKey,
      initialValue: groups.any((g) => g.id == value) ? value : '',
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        DropdownMenuItem(value: '', child: Text(emptyLabel)),
        for (final g in groups)
          DropdownMenuItem(
            value: g.id,
            child: Text(g.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (v) => onChanged(v ?? ''),
    );
  }
}
