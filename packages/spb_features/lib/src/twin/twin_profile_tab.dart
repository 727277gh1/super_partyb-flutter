import 'dart:async';

import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import 'twin_common.dart';
import 'twin_page.dart'
    show
        TwinArchive,
        TwinLoadEpisodes,
        TwinLoadProfileItems,
        TwinLoadSettings,
        TwinSetProfileEnabled;

/// 画像项 `kind` 筛选（`null` = 全部）。
const List<String> _kProfileKinds = [
  TwinProfileKind.style,
  TwinProfileKind.preference,
  TwinProfileKind.value,
  TwinProfileKind.trait,
];

/// 「画像」标签：画像项（按 kind 分组、可筛选、归档）+ 经历（归档）。
///
/// 归档是**软删**（服务端 `status='archived'`），归档后不再参与后续探索与兴趣
/// 重算；故成功后重取列表，不做本地假删（与 webapp 的 `mutate` 同取向）。
///
/// ## 展示口径（对齐 webapp + api-contract §5.2.4）
///
/// - 画像项显示 `confidence`（webapp 有 %）、`evidence_count` 与
///   `last_reinforced_at`；组内按最近印证倒序、其次可信度（[groupTwinProfileItems]）。
/// - 经历按 `occurred_at` 倒序（[sortTwinEpisodes]），按「情境 → 选择 / 理由 /
///   结果」读，`confidence` 与原话摘录都展示。
/// - `evidence_quote` 用引用块 + 折叠（超过两行可展开），不把原话和画像值混成
///   同一层级。
/// - **门控只信服务端**：`profile_available=false` 时给出说明并禁用归档；
///   `profile_available=true && profile_enabled=false` 时提示尚未开启画像授权。
///   设置拉取失败不阻断列表（按未知处理，不显示门控说明）。
/// - 刷新失败保留旧数据并在顶部提示（不再静默失败）。
class TwinProfileTab extends StatefulWidget {
  const TwinProfileTab({
    super.key,
    required this.reloadToken,
    this.loadSettings,
    this.setProfileEnabled,
    this.loadProfileItems,
    this.archiveProfileItem,
    this.loadEpisodes,
    this.archiveEpisode,
  });

  final int reloadToken;
  final TwinLoadSettings? loadSettings;
  final TwinSetProfileEnabled? setProfileEnabled;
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
  TwinSettings? _settings;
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

  /// 设置拉取失败不阻断列表：门控未知时不显示门控说明（不猜可用性）。
  Future<TwinSettings?> _loadSettingsSafe() async {
    final load = widget.loadSettings;
    if (load == null) return null;
    try {
      return await load();
    } on Object {
      return null;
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
      // 三份数据互不依赖：并发发出（串行 = 3 个 RTT 的首屏延迟）。
      // settings 是软依赖（拉不到保留旧值，不报错）。
      final results = await Future.wait<Object?>([
        if (loadItems != null)
          loadItems(kind: _kind ?? '').then<Object?>((v) => v)
        else
          Future<Object?>.value(const <TwinProfileItem>[]),
        if (loadEpisodes != null)
          loadEpisodes().then<Object?>((v) => v)
        else
          Future<Object?>.value(const <TwinEpisode>[]),
        _loadSettingsSafe().then<Object?>((v) => v),
      ]);
      final items = results[0] as List<TwinProfileItem>;
      final episodes = results[1] as List<TwinEpisode>;
      final settings = results[2] as TwinSettings?;
      if (!mounted || id != _requestId) return;
      setState(() {
        _items = items;
        _episodes = episodes;
        if (settings != null) _settings = settings;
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

  Future<void> _toggleProfileEnabled(bool next) async {
    final setter = widget.setProfileEnabled;
    if (setter == null || _busy != null) return;
    final current = _settings;
    if (current == null) return;
    setState(() {
      _busy = 'profile';
      _hint = null;
    });
    try {
      final updated = await setter(next);
      if (!mounted) return;
      setState(() => _settings = updated);
      SpbHaptics.selectionClick(context);
    } on Object catch (e) {
      if (!mounted) return;
      // 拨动失败保留原状态：不做乐观写。
      setState(() => _settings = current);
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

  bool get _canArchive => _settings?.profileAvailable != false;

  @override
  Widget build(BuildContext context) {
    if (_loading && _items == null && _episodes == null) {
      return const SpbSkeletonList();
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
    final episodes = sortTwinEpisodes(_episodes ?? const <TwinEpisode>[]);
    final groups = groupTwinProfileItems(items);
    final settings = _settings;

    return SpbRefreshIndicator(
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
          if (err != null)
            Padding(
              padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
              child: TwinNotice(
                key: const ValueKey('twin-profile-error'),
                text: twinErrorText(err, fallback: '刷新失败，已显示上次结果'),
                danger: true,
              ),
            ),
          if (settings != null && !settings.profileAvailable)
            const Padding(
              padding: EdgeInsets.only(bottom: SpbSpacing.sm),
              child: TwinNotice(
                key: ValueKey('twin-profile-unavailable'),
                text: '本部署未启用孪生画像（TWIN_MODE=unified）。已抽取的内容仍可查看与归档。',
              ),
            )
          else if (settings != null)
            Card(
              key: const ValueKey('twin-profile-settings-card'),
              margin: const EdgeInsets.only(bottom: SpbSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile.adaptive(
                    key: const ValueKey('twin-profile-enabled-switch'),
                    title: const Text('允许孪生画像抽取'),
                    subtitle: Text(settings.profileEnabled ? '已开启' : '未开启'),
                    value: settings.profileEnabled,
                    onChanged: widget.setProfileEnabled != null && _busy == null
                        ? _toggleProfileEnabled
                        : null,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      SpbSpacing.lg,
                      0,
                      SpbSpacing.lg,
                      SpbSpacing.sm,
                    ),
                    child: Text(
                      settings.profileEnabled
                          ? '孪生会从你的对话里抽取风格、偏好与经历，用于后续探索。'
                          : '尚未开启：开启后才会从对话里抽取新的画像与经历；已抽取的内容仍可查看与归档。',
                      style: metaStyle,
                    ),
                  ),
                ],
              ),
            ),
          Text(
            '孪生从你的对话里抽取的风格/偏好与过往选择。可以逐条归档（忘记）；'
            '归档后不再参与后续探索与兴趣重算。',
            style: metaStyle,
          ),
          const SizedBox(height: SpbSpacing.md),
          SectionTitle('画像项（${items.length}）', highlight: true),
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
            for (final group in groups) ...[
              Padding(
                padding: const EdgeInsets.only(
                  top: SpbSpacing.xs,
                  bottom: SpbSpacing.xs,
                ),
                child: Text(
                  '${group.label} · ${group.items.length}',
                  key: ValueKey('twin-profile-group-${group.kind}'),
                  style: metaStyle,
                ),
              ),
              for (final item in group.items)
                _ProfileItemCard(
                  item: item,
                  metaStyle: metaStyle,
                  busy: _busy != null,
                  canArchive: widget.archiveProfileItem != null && _canArchive,
                  onArchive: () =>
                      unawaited(_archive(item.id, widget.archiveProfileItem!)),
                ),
            ],
          const SizedBox(height: SpbSpacing.lg),
          SectionTitle('经历（${episodes.length}）', highlight: true),
          const SizedBox(height: SpbSpacing.sm),
          if (episodes.isEmpty)
            const TwinEmptyHint(text: '还没有抽取到经历。')
          else
            for (final ep in episodes)
              _EpisodeCard(
                episode: ep,
                metaStyle: metaStyle,
                busy: _busy != null,
                canArchive: widget.archiveEpisode != null && _canArchive,
                onArchive: () =>
                    unawaited(_archive(ep.id, widget.archiveEpisode!)),
              ),
        ],
      ),
    );
  }
}

/// 画像项卡片：`kind` 胶囊 + meta（可信度/印证次数/最近印证）+ 值 + 原话。
class _ProfileItemCard extends StatelessWidget {
  const _ProfileItemCard({
    required this.item,
    required this.metaStyle,
    required this.busy,
    required this.canArchive,
    required this.onArchive,
  });

  final TwinProfileItem item;
  final TextStyle? metaStyle;
  final bool busy;
  final bool canArchive;
  final VoidCallback onArchive;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final parts = <String>[
      if (item.confidence > 0) '可信度 ${twinConfidenceLabel(item.confidence)}',
      if (item.evidenceCount > 0) '${item.evidenceCount} 次印证',
      if (item.lastReinforcedAt != null)
        '最近印证 ${twinFormatTime(item.lastReinforcedAt)}'
      else if (item.createdAt != null)
        '创建于 ${twinFormatTime(item.createdAt)}',
    ];
    return Card(
      key: ValueKey('twin-profile-item-${item.id}'),
      margin: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.all(SpbSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                TwinStatusChip(label: twinProfileKindLabel(item.kind)),
                const SizedBox(width: SpbSpacing.sm),
                Expanded(
                  child: Text(
                    parts.join(' · '),
                    style: metaStyle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (canArchive)
                  TextButton(
                    key: ValueKey('twin-profile-archive-${item.id}'),
                    onPressed: busy ? null : onArchive,
                    child: const Text('归档'),
                  ),
              ],
            ),
            const SizedBox(height: SpbSpacing.xs),
            Text(item.value, style: SpbType.cardTitle(textTheme)),
            if (item.evidenceQuote.isNotEmpty) ...[
              const SizedBox(height: SpbSpacing.sm),
              _QuoteBlock(
                id: item.id,
                keyPrefix: 'twin-profile',
                text: item.evidenceQuote,
                metaStyle: metaStyle,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 经历卡片：情境 → 选择 / 理由 / 结果，底部时间与可信度。
class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    required this.episode,
    required this.metaStyle,
    required this.busy,
    required this.canArchive,
    required this.onArchive,
  });

  final TwinEpisode episode;
  final TextStyle? metaStyle;
  final bool busy;
  final bool canArchive;
  final VoidCallback onArchive;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final ep = episode;
    final metaParts = <String>[
      '发生 ${twinFormatTime(ep.occurredAt)}',
      if (ep.confidence > 0) '可信度 ${twinConfidenceLabel(ep.confidence)}',
    ];
    return Card(
      key: ValueKey('twin-episode-${ep.id}'),
      margin: const EdgeInsets.only(bottom: SpbSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.all(SpbSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    ep.situation.isEmpty ? '（无情境）' : ep.situation,
                    style: SpbType.cardTitle(textTheme),
                  ),
                ),
                if (canArchive)
                  TextButton(
                    key: ValueKey('twin-episode-archive-${ep.id}'),
                    onPressed: busy ? null : onArchive,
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
            const SizedBox(height: SpbSpacing.xs),
            Text(metaParts.join(' · '), style: metaStyle),
            if (ep.evidenceQuote.isNotEmpty) ...[
              const SizedBox(height: SpbSpacing.sm),
              _QuoteBlock(
                id: ep.id,
                keyPrefix: 'twin-episode',
                text: ep.evidenceQuote,
                metaStyle: metaStyle,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 原话引用块：左侧竖条 + 「原话」标签，超过两行可展开/收起。
class _QuoteBlock extends StatefulWidget {
  const _QuoteBlock({
    required this.id,
    required this.keyPrefix,
    required this.text,
    required this.metaStyle,
  });

  final String id;
  final String keyPrefix;
  final String text;
  final TextStyle? metaStyle;

  @override
  State<_QuoteBlock> createState() => _QuoteBlockState();
}

class _QuoteBlockState extends State<_QuoteBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final long = widget.text.length > 60;
    return Container(
      padding: const EdgeInsets.only(left: SpbSpacing.sm),
      decoration: BoxDecoration(
        border: Border(
          // 细线守卫豁免：2px 引用条是语义标记（「原话」），不是装饰描边。
          left: BorderSide(color: scheme.outlineVariant, width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('原话', style: widget.metaStyle),
          const SizedBox(height: SpbSpacing.xxs),
          Text(
            '“${widget.text}”',
            style: widget.metaStyle?.copyWith(fontStyle: FontStyle.italic),
            maxLines: _expanded ? null : 2,
            overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
          ),
          if (long)
            TextButton(
              key: ValueKey('${widget.keyPrefix}-quote-toggle-${widget.id}'),
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(_expanded ? '收起' : '展开'),
            ),
        ],
      ),
    );
  }
}
