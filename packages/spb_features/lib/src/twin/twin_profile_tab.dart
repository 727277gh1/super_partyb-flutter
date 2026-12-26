import 'dart:async';

import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import 'twin_common.dart';
import 'twin_page.dart'
    show TwinArchive, TwinLoadEpisodes, TwinLoadProfileItems;

/// 画像项 `kind` 筛选（`null` = 全部）。
const List<String> _kProfileKinds = [
  TwinProfileKind.style,
  TwinProfileKind.preference,
  TwinProfileKind.value,
  TwinProfileKind.trait,
];

/// 「画像」标签：画像项（可按 kind 筛选、归档）+ 经历（归档）。
///
/// 归档是**软删**（服务端 `status='archived'`），归档后不再参与后续探索与兴趣
/// 重算；故成功后重取列表，不做本地假删（与 webapp 的 `mutate` 同取向）。
class TwinProfileTab extends StatefulWidget {
  const TwinProfileTab({
    super.key,
    required this.reloadToken,
    this.loadProfileItems,
    this.archiveProfileItem,
    this.loadEpisodes,
    this.archiveEpisode,
  });

  final int reloadToken;
  final TwinLoadProfileItems? loadProfileItems;
  final TwinArchive? archiveProfileItem;
  final TwinLoadEpisodes? loadEpisodes;
  final TwinArchive? archiveEpisode;

  @override
  State<TwinProfileTab> createState() => _TwinProfileTabState();
}

class _TwinProfileTabState extends State<TwinProfileTab> {
  List<TwinProfileItem>? _items;
  List<TwinEpisode>? _episodes;
  String? _kind;
  bool _loading = true;
  Object? _error;
  String? _busy;
  Hint? _hint;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant TwinProfileTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final loadItems = widget.loadProfileItems;
    final loadEpisodes = widget.loadEpisodes;
    if (loadItems == null && loadEpisodes == null) {
      setState(() {
        _loading = false;
        _items = const [];
        _episodes = const [];
      });
      return;
    }
    final id = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = loadItems == null
          ? const <TwinProfileItem>[]
          : await loadItems(kind: _kind ?? '');
      final episodes = loadEpisodes == null
          ? const <TwinEpisode>[]
          : await loadEpisodes();
      if (!mounted || id != _requestId) return;
      setState(() {
        _items = items;
        _episodes = episodes;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted || id != _requestId) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _archive(
    String key,
    Future<void> Function(String) action,
  ) async {
    if (_busy != null) return;
    setState(() {
      _busy = key;
      _hint = null;
    });
    try {
      await action(key);
      if (!mounted) return;
      setState(() => _hint = const Hint('已归档', HintKind.info));
      await _load();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _hint = Hint(twinErrorText(e), HintKind.error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _setKind(String? kind) {
    if (_kind == kind) return;
    setState(() => _kind = kind);
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _items == null && _episodes == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final err = _error;
    if (err != null && _items == null && _episodes == null) {
      return ErrorState(
        message: twinErrorText(err, fallback: '画像与经历加载失败，请刷新重试'),
        onRetry: _load,
        retryKey: const ValueKey('twin-profile-retry'),
      );
    }
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final metaStyle = SpbType.listMeta(textTheme)
        ?.copyWith(color: scheme.onSurfaceVariant);
    final items = _items ?? const <TwinProfileItem>[];
    final episodes = _episodes ?? const <TwinEpisode>[];

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('twin-profile-list'),
        padding: const EdgeInsets.fromLTRB(
          SpbSpacing.lg,
          SpbSpacing.md,
          SpbSpacing.lg,
          SpbSpacing.xxl,
        ),
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (_hint != null)
            Padding(
              padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
              child: HintLine(
                key: const ValueKey('twin-profile-hint'),
                hint: _hint!,
              ),
            ),
          Text(
            '孪生从你的对话里抽取的风格/偏好与过往选择。可以逐条归档（忘记）；'
            '归档后不再参与后续探索与兴趣重算。',
            style: metaStyle,
          ),
          const SizedBox(height: SpbSpacing.md),
          const SectionTitle('画像项', highlight: true),
          const SizedBox(height: SpbSpacing.sm),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                ChoiceChip(
                  key: const ValueKey('twin-profile-kind-all'),
                  label: const Text('全部'),
                  selected: _kind == null,
                  onSelected: (_) => _setKind(null),
                ),
                for (final kind in _kProfileKinds) ...[
                  const SizedBox(width: SpbSpacing.sm),
                  ChoiceChip(
                    key: ValueKey('twin-profile-kind-$kind'),
                    label: Text(twinProfileKindLabel(kind)),
                    selected: _kind == kind,
                    onSelected: (_) => _setKind(kind),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: SpbSpacing.sm),
          if (items.isEmpty)
            const TwinEmptyHint(text: '还没有抽取到画像项。')
          else
            for (final item in items)
              Card(
                key: ValueKey('twin-profile-item-${item.id}'),
                margin: const EdgeInsets.only(bottom: SpbSpacing.sm),
                child: Padding(
                  padding: const EdgeInsets.all(SpbSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          TwinStatusChip(
                            label: twinProfileKindLabel(item.kind),
                          ),
                          const SizedBox(width: SpbSpacing.sm),
                          Expanded(
                            child: Text(
                              '${item.evidenceCount} 次印证',
                              style: metaStyle,
                            ),
                          ),
                          if (widget.archiveProfileItem != null)
                            TextButton(
                              key: ValueKey('twin-profile-archive-${item.id}'),
                              onPressed: _busy == null
                                  ? () => unawaited(
                                      _archive(
                                        item.id,
                                        widget.archiveProfileItem!,
                                      ),
                                    )
                                  : null,
                              child: const Text('归档'),
                            ),
                        ],
                      ),
                      Text(item.value, style: SpbType.body(textTheme)),
                      if (item.evidenceQuote.isNotEmpty) ...[
                        const SizedBox(height: SpbSpacing.xs),
                        Text('“${item.evidenceQuote}”', style: metaStyle),
                      ],
                    ],
                  ),
                ),
              ),
          const SizedBox(height: SpbSpacing.lg),
          const SectionTitle('经历', highlight: true),
          const SizedBox(height: SpbSpacing.sm),
          if (episodes.isEmpty)
            const TwinEmptyHint(text: '还没有抽取到经历。')
          else
            for (final ep in episodes)
              Card(
                key: ValueKey('twin-episode-${ep.id}'),
                margin: const EdgeInsets.only(bottom: SpbSpacing.sm),
                child: Padding(
                  padding: const EdgeInsets.all(SpbSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              ep.situation.isEmpty ? '（无情境）' : ep.situation,
                              style: SpbType.cardTitle(textTheme),
                            ),
                          ),
                          if (widget.archiveEpisode != null)
                            TextButton(
                              key: ValueKey('twin-episode-archive-${ep.id}'),
                              onPressed: _busy == null
                                  ? () => unawaited(
                                      _archive(ep.id, widget.archiveEpisode!),
                                    )
                                  : null,
                              child: const Text('归档'),
                            ),
                        ],
                      ),
                      if (ep.choice.isNotEmpty)
                        TwinMetaRow(label: '选择', value: ep.choice),
                      if (ep.reason.isNotEmpty)
                        TwinMetaRow(label: '理由', value: ep.reason),
                      if (ep.outcome.isNotEmpty)
                        TwinMetaRow(label: '结果', value: ep.outcome),
                      TwinMetaRow(
                        label: '发生',
                        value: twinFormatTime(ep.occurredAt),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
