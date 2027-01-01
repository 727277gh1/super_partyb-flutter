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
        TwinCreateWatch,
        TwinLoadExplorations,
        TwinLoadGroups,
        TwinLoadWatches;

/// 「关注」标签：watch 列表 + 新建表单。
///
/// 新建表单的三处校验都来自 `spb_domain`（与服务端同口径）：目标会话必选、
/// 间隔 60–86400 秒（服务端会**静默夹取**越界值）、到期时间必须在未来。
class TwinWatchTab extends StatefulWidget {
  const TwinWatchTab({
    super.key,
    required this.reloadToken,
    this.loadWatches,
    this.createWatch,
    this.archiveWatch,
    this.loadExplorations,
    this.loadGroups,
  });

  final int reloadToken;
  final TwinLoadWatches? loadWatches;
  final TwinCreateWatch? createWatch;
  final TwinArchive? archiveWatch;
  final TwinLoadExplorations? loadExplorations;
  final TwinLoadGroups? loadGroups;

  @override
  State<TwinWatchTab> createState() => _TwinWatchTabState();
}

class _TwinWatchTabState extends State<TwinWatchTab> {
  List<TwinWatch>? _watches;
  List<TwinExploration> _explorations = const [];
  List<TwinGroupOption> _groups = const [];
  bool _loading = true;
  Object? _error;
  String? _busy;
  Hint? _hint;
  int _requestId = 0;

  final _cadenceController = TextEditingController();
  String _explorationId = '';
  String _groupId = '';
  DateTime? _expiresAt;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant TwinWatchTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _cadenceController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loadWatches = widget.loadWatches;
    if (loadWatches == null) {
      setState(() {
        _loading = false;
        _watches = const [];
      });
      return;
    }
    final id = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // watch 列表与两个下拉选项互不依赖：并发发出（串行 = 3 个 RTT）。
      // 下拉数据拉不到不该把 watch 列表也变成错误页（退化成旧值/空）。
      final loadExplorations = widget.loadExplorations;
      final loadGroups = widget.loadGroups;
      final results = await Future.wait<Object?>([
        loadWatches(),
        if (loadExplorations != null)
          loadExplorations()
              .then<Object?>((v) => v.items)
              .catchError((_) => _explorations)
        else
          Future<Object?>.value(_explorations),
        if (loadGroups != null)
          loadGroups().then<Object?>((v) => v).catchError((_) => _groups)
        else
          Future<Object?>.value(_groups),
      ]);
      final watches = results[0] as List<TwinWatch>;
      final explorations = results[1] as List<TwinExploration>;
      final groups = results[2] as List<TwinGroupOption>;
      if (!mounted || id != _requestId) return;
      setState(() {
        _watches = watches;
        _explorations = explorations;
        _groups = groups;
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

  Future<void> _create() async {
    final create = widget.createWatch;
    if (create == null || _busy != null) return;
    final raw = _cadenceController.text.trim();
    int? cadence;
    if (raw.isNotEmpty) {
      cadence = int.tryParse(raw);
      if (cadence == null) {
        setState(() {
          _hint = const Hint('检查间隔需在 60 到 86400 秒之间', HintKind.error);
        });
        return;
      }
    }
    if (_explorationId.isEmpty) {
      setState(() => _hint = const Hint('请选择探索与会话', HintKind.error));
      return;
    }
    final validation = validateTwinWatchForm(
      targetGroupId: _groupId,
      cadenceSeconds: cadence,
      expiresAt: _expiresAt,
    );
    if (validation != null) {
      setState(() => _hint = Hint(validation, HintKind.error));
      return;
    }
    setState(() {
      _busy = 'create';
      _hint = null;
    });
    try {
      final watch = await create(
        _explorationId,
        targetGroupId: _groupId,
        cadenceSeconds: cadence,
        expiresAt: _expiresAt,
      );
      if (!mounted) return;
      setState(() {
        _hint = watch.existing
            ? const Hint('该话题已有活跃关注，已复用原有关注项', HintKind.info)
            : const Hint('已开始关注', HintKind.info);
        _explorationId = '';
        _groupId = '';
        _expiresAt = null;
        _cadenceController.clear();
      });
      await _load();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _hint = Hint(twinErrorText(e), HintKind.error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _archive(TwinWatch watch) async {
    final archive = widget.archiveWatch;
    if (archive == null || _busy != null) return;
    setState(() {
      _busy = watch.id;
      _hint = null;
    });
    try {
      await archive(watch.id);
      if (!mounted) return;
      setState(() => _hint = const Hint('已停止关注', HintKind.info));
      await _load();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _hint = Hint(twinErrorText(e), HintKind.error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _pickExpiry() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _expiresAt ?? now.add(const Duration(days: 30)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    setState(() {
      // 到期日取当天 23:59:59（与 webapp 的 `${date}T23:59:59Z` 同一取向：
      // 用户选「某天」意思是那天结束前有效）。
      _expiresAt = DateTime(date.year, date.month, date.day, 23, 59, 59);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _watches == null) {
      return const SpbSkeletonList();
    }
    final err = _error;
    if (err != null && _watches == null) {
      return ErrorState(
        message: twinErrorText(err, fallback: '关注列表加载失败，请刷新重试'),
        onRetry: _load,
        retryKey: const ValueKey('twin-watch-retry'),
      );
    }
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final metaStyle = SpbType.listMeta(textTheme)
        ?.copyWith(color: scheme.onSurfaceVariant);
    final watches = _watches ?? const <TwinWatch>[];

    return SpbRefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('twin-watch-list'),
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
                key: const ValueKey('twin-watch-hint'),
                hint: _hint!,
              ),
            ),
          Text(
            '按固定节奏检查目标会话，只在检测到新变化时触发一次关注更新。'
            '默认 30 天后自动停止，可随时手动停止。',
            style: metaStyle,
          ),
          const SizedBox(height: SpbSpacing.md),
          if (watches.isEmpty)
            const TwinEmptyHint(text: '还没有持续关注项。')
          else
            for (final w in watches)
              Card(
                key: ValueKey('twin-watch-${w.id}'),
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
                              w.topicKey.isEmpty ? '关注项' : w.topicKey,
                              style: SpbType.cardTitle(textTheme),
                            ),
                          ),
                          TwinStatusChip(
                            label: w.status == 'active' ? '关注中' : '已停止',
                            emphasized: w.status == 'active',
                          ),
                        ],
                      ),
                      if (w.cadenceSeconds != null)
                        TwinMetaRow(
                          label: '节奏',
                          value: formatTwinCadence(w.cadenceSeconds!),
                        ),
                      TwinMetaRow(
                        label: '下次检查',
                        value: twinFormatDateTime(w.nextFireAt),
                      ),
                      TwinMetaRow(
                        label: '到期',
                        value: twinFormatDateTime(w.expiresAt),
                      ),
                      if (widget.archiveWatch != null && w.status == 'active')
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            key: ValueKey('twin-watch-archive-${w.id}'),
                            onPressed: _busy == null
                                ? () => unawaited(_archive(w))
                                : null,
                            child: const Text('停止关注'),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: SpbSpacing.lg),
          if (widget.createWatch != null) _buildCreateForm(context, metaStyle),
        ],
      ),
    );
  }

  Widget _buildCreateForm(BuildContext context, TextStyle? metaStyle) {
    return Column(
      key: const ValueKey('twin-watch-form'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle('新建持续关注', highlight: true),
        const SizedBox(height: SpbSpacing.sm),
        TwinExplorationDropdown(
          fieldKey: const ValueKey('twin-watch-exploration'),
          items: _explorations,
          value: _explorationId,
          onChanged: (v) => setState(() => _explorationId = v),
        ),
        const SizedBox(height: SpbSpacing.sm),
        TwinGroupDropdown(
          fieldKey: const ValueKey('twin-watch-group'),
          groups: _groups,
          value: _groupId,
          onChanged: (v) => setState(() => _groupId = v),
        ),
        const SizedBox(height: SpbSpacing.sm),
        TextField(
          key: const ValueKey('twin-watch-cadence'),
          controller: _cadenceController,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: '检查间隔（秒，60–86400，留空默认 3600）',
          ),
        ),
        const SizedBox(height: SpbSpacing.sm),
        TwinDateField(
          fieldKey: const ValueKey('twin-watch-expiry'),
          label: '到期时间（留空默认 30 天）',
          value: _expiresAt,
          onPick: () => unawaited(_pickExpiry()),
        ),
        Padding(
          padding: const EdgeInsets.only(top: SpbSpacing.xs),
          child: Text('服务端会把间隔夹到 60–86400 秒；到期时间必须在未来。', style: metaStyle),
        ),
        const SizedBox(height: SpbSpacing.sm),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const ValueKey('twin-watch-create'),
            onPressed: _busy == null ? () => unawaited(_create()) : null,
            child: const Text('开始关注'),
          ),
        ),
      ],
    );
  }
}
