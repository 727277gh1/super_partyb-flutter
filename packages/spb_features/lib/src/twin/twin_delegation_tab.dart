import 'dart:async';

import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import 'twin_common.dart';
import 'twin_page.dart'
    show
        TwinCreateDelegation,
        TwinLoadAudit,
        TwinLoadDelegations,
        TwinLoadGroups,
        TwinRevokeDelegation;

/// 「委托」标签：披露说明 + 生效委托（可撤销）+ 新建表单 + 最近审计。
///
/// ## 默认拒绝
///
/// 服务端在未命中委托、已过期或被条件拦下时一律不发送；`send_enabled=false`
/// 时即使命中委托也只写草稿与审计。故两处门控都要显式展示：
/// `available`（部署是否开委托）与 `send_enabled`（是否允许真发）。
class TwinDelegationTab extends StatefulWidget {
  const TwinDelegationTab({
    super.key,
    required this.reloadToken,
    this.loadDelegations,
    this.createDelegation,
    this.revokeDelegation,
    this.loadAudit,
    this.loadGroups,
  });

  final int reloadToken;
  final TwinLoadDelegations? loadDelegations;
  final TwinCreateDelegation? createDelegation;
  final TwinRevokeDelegation? revokeDelegation;
  final TwinLoadAudit? loadAudit;
  final TwinLoadGroups? loadGroups;

  @override
  State<TwinDelegationTab> createState() => _TwinDelegationTabState();
}

class _TwinDelegationTabState extends State<TwinDelegationTab> {
  TwinDelegationPage? _page;
  List<TwinAuditEntry> _audit = const [];
  List<TwinGroupOption> _groups = const [];
  bool _loading = true;
  Object? _error;
  String? _busy;
  Hint? _hint;
  int _requestId = 0;

  final _domainController = TextEditingController();
  final _actionController = TextEditingController();
  final _channelController = TextEditingController();
  final _basisController = TextEditingController();
  final _conditionsController = TextEditingController();
  String _scopeGroupId = '';
  DateTime? _expiresAt;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant TwinDelegationTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _domainController.dispose();
    _actionController.dispose();
    _channelController.dispose();
    _basisController.dispose();
    _conditionsController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final loadDelegations = widget.loadDelegations;
    if (loadDelegations == null) {
      setState(() {
        _loading = false;
        _page = const TwinDelegationPage();
      });
      return;
    }
    final id = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 委托列表与两个旁注（审计、目标群下拉）互不依赖：并发发出。
      // 旁注拉不到保留旧值，不把委托页变成错误页。
      final loadAudit = widget.loadAudit;
      final loadGroups = widget.loadGroups;
      final results = await Future.wait<Object?>([
        loadDelegations(),
        if (loadAudit != null)
          loadAudit().then<Object?>((v) => v).catchError((_) => _audit)
        else
          Future<Object?>.value(_audit),
        if (loadGroups != null)
          loadGroups().then<Object?>((v) => v).catchError((_) => _groups)
        else
          Future<Object?>.value(_groups),
      ]);
      final page = results[0] as TwinDelegationPage;
      final audit = results[1] as List<TwinAuditEntry>;
      final groups = results[2] as List<TwinGroupOption>;
      if (!mounted || id != _requestId) return;
      setState(() {
        _page = page;
        _audit = audit;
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
      _expiresAt = DateTime(date.year, date.month, date.day, 23, 59, 59);
    });
  }

  Future<void> _create() async {
    final create = widget.createDelegation;
    if (create == null || _busy != null) return;
    final domain = _domainController.text;
    final action = _actionController.text;
    final channel = _channelController.text;
    final basis = _basisController.text;
    final conditionsText = _conditionsController.text;
    final validation = validateTwinDelegationForm(
      domain: domain,
      action: action,
      channel: channel,
      basisRef: basis,
      expiresAt: _expiresAt,
      conditionsJson: conditionsText,
    );
    if (validation != null) {
      setState(() => _hint = Hint(validation, HintKind.error));
      return;
    }
    final conditions = parseTwinDelegationConditions(conditionsText);
    setState(() {
      _busy = 'create';
      _hint = null;
    });
    try {
      await create(
        domain: normalizeTwinDelegationField(domain)!,
        action: normalizeTwinDelegationField(action)!,
        channel: normalizeTwinDelegationField(channel)!,
        expiresAt: _expiresAt!,
        basisRef: basis.trim(),
        conditions: conditions == null || conditions.isEmpty
            ? null
            : conditions,
        scopeGroupId: _scopeGroupId,
      );
      if (!mounted) return;
      setState(() {
        _hint = const Hint('已创建委托', HintKind.info);
        _domainController.clear();
        _actionController.clear();
        _channelController.clear();
        _basisController.clear();
        _conditionsController.clear();
        _scopeGroupId = '';
        _expiresAt = null;
      });
      await _load();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _hint = Hint(twinErrorText(e), HintKind.error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _revoke(TwinDelegation item) async {
    final revoke = widget.revokeDelegation;
    if (revoke == null || _busy != null) return;
    setState(() {
      _busy = item.id;
      _hint = null;
    });
    try {
      await revoke(item.id);
      if (!mounted) return;
      setState(() => _hint = const Hint('已撤销委托', HintKind.info));
      await _load();
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _hint = Hint(twinErrorText(e), HintKind.error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _page == null) {
      return const SpbSkeletonList();
    }
    final err = _error;
    if (err != null && _page == null) {
      return ErrorState(
        message: twinErrorText(err, fallback: '委托配置加载失败，请刷新重试'),
        onRetry: _load,
        retryKey: const ValueKey('twin-delegation-retry'),
      );
    }
    final page = _page ?? const TwinDelegationPage();
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final metaStyle = SpbType.listMeta(textTheme)
        ?.copyWith(color: scheme.onSurfaceVariant);

    return SpbRefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('twin-delegation-list'),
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
                key: const ValueKey('twin-delegation-hint'),
                hint: _hint!,
              ),
            ),
          if (!page.available)
            const TwinNotice(
              key: ValueKey('twin-delegation-unavailable'),
              text:
                  '本部署尚未启用对外委托（TWIN_DELEGATION_ENABLED）。'
                  '已有委托与审计会保留，开启后按原设置生效。',
            ),
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.sm),
            child: Text(
              page.sendEnabled
                  ? '当前模式：允许代发（通过出口校验的委托会实际发送，并附带上方的披露说明）。'
                  : '当前模式：仅记录草稿（即使命中委托也不会实际发送，只写入审计）。',
              style: metaStyle,
            ),
          ),
          if (page.disclosure != null && page.disclosure!.text.isNotEmpty) ...[
            const SizedBox(height: SpbSpacing.md),
            const SectionTitle('当前披露说明', highlight: true),
            const SizedBox(height: SpbSpacing.xs),
            Text(page.disclosure!.text, style: SpbType.body(textTheme)),
          ],
          const SizedBox(height: SpbSpacing.lg),
          const SectionTitle('生效中的委托', highlight: true),
          const SizedBox(height: SpbSpacing.sm),
          if (page.items.isEmpty)
            const TwinEmptyHint(text: '还没有生效中的委托。')
          else
            for (final d in page.items)
              Card(
                key: ValueKey('twin-delegation-${d.id}'),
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
                              '${d.domain} · ${d.action} · ${d.channel}',
                              style: SpbType.cardTitle(textTheme),
                            ),
                          ),
                          TwinStatusChip(
                            label: d.isActive ? '生效中' : '已撤销',
                            emphasized: d.isActive,
                          ),
                        ],
                      ),
                      TwinMetaRow(
                        label: '到期',
                        value: twinFormatDateTime(d.expiresAt),
                      ),
                      TwinMetaRow(label: '依据', value: d.basisRef),
                      if (d.conditions.isNotEmpty)
                        TwinMetaRow(
                          label: '条件',
                          value: d.conditions.entries
                              .map((e) => '${e.key}=${e.value}')
                              .join('，'),
                        ),
                      if (widget.revokeDelegation != null && d.isActive)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            key: ValueKey('twin-delegation-revoke-${d.id}'),
                            onPressed: _busy == null
                                ? () => unawaited(_revoke(d))
                                : null,
                            child: const Text('撤销'),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: SpbSpacing.lg),
          if (widget.createDelegation != null)
            _buildCreateForm(context, metaStyle, page),
          const SizedBox(height: SpbSpacing.lg),
          const SectionTitle('最近对外审计', highlight: true),
          const SizedBox(height: SpbSpacing.xs),
          Text(
            '每次出口校验的结果（允许 / 仅草稿 / 已发送 / 发送失败 / 已拒绝）都会记录在这里。',
            style: metaStyle,
          ),
          const SizedBox(height: SpbSpacing.sm),
          if (_audit.isEmpty)
            const TwinEmptyHint(text: '还没有审计记录。')
          else
            for (final a in _audit)
              Padding(
                key: ValueKey('twin-audit-${a.id}'),
                padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${twinAuditOutcomeLabel(a.outcome)} · '
                      '${a.domain}/${a.action} · ${a.channel}',
                      style: SpbType.body(textTheme),
                    ),
                    Text(
                      [
                        if (a.reason.isNotEmpty) a.reason,
                        twinFormatTime(a.createdAt),
                      ].join(' · '),
                      style: metaStyle,
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildCreateForm(
    BuildContext context,
    TextStyle? metaStyle,
    TwinDelegationPage page,
  ) {
    final enabled = page.available && _busy == null;
    return Column(
      key: const ValueKey('twin-delegation-form'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle('新建委托', highlight: true),
        const SizedBox(height: SpbSpacing.sm),
        TextField(
          key: const ValueKey('twin-delegation-domain'),
          controller: _domainController,
          enabled: enabled,
          decoration: const InputDecoration(labelText: '域（domain）'),
        ),
        const SizedBox(height: SpbSpacing.sm),
        TextField(
          key: const ValueKey('twin-delegation-action'),
          controller: _actionController,
          enabled: enabled,
          decoration: const InputDecoration(labelText: '动作（action）'),
        ),
        const SizedBox(height: SpbSpacing.sm),
        TextField(
          key: const ValueKey('twin-delegation-channel'),
          controller: _channelController,
          enabled: enabled,
          decoration: const InputDecoration(labelText: '渠道（channel）'),
        ),
        const SizedBox(height: SpbSpacing.sm),
        TwinGroupDropdown(
          fieldKey: const ValueKey('twin-delegation-scope'),
          groups: _groups,
          value: _scopeGroupId,
          label: '适用范围',
          emptyLabel: '全部会话（用户级）',
          onChanged: enabled
              ? (v) => setState(() => _scopeGroupId = v)
              : (_) {},
        ),
        const SizedBox(height: SpbSpacing.sm),
        TwinDateField(
          fieldKey: const ValueKey('twin-delegation-expiry'),
          label: '到期日期',
          value: _expiresAt,
          onPick: enabled ? () => unawaited(_pickExpiry()) : () {},
        ),
        const SizedBox(height: SpbSpacing.sm),
        TextField(
          key: const ValueKey('twin-delegation-basis'),
          controller: _basisController,
          enabled: enabled,
          decoration: const InputDecoration(
            labelText: '依据（basis_ref）',
            hintText: '用户明确表达的依据，例如 user:msg:123',
          ),
        ),
        const SizedBox(height: SpbSpacing.sm),
        TextField(
          key: const ValueKey('twin-delegation-conditions'),
          controller: _conditionsController,
          enabled: enabled,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: '附加条件（JSON 对象，可留空）',
            hintText: '{"topic":"weekly"}',
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: SpbSpacing.xs),
          child: Text(
            '域/动作/渠道只能是小写短标识，不接受通配（*、all、any、everything）；'
            '附加条件只允许标量或字符串数组。',
            style: metaStyle,
          ),
        ),
        const SizedBox(height: SpbSpacing.sm),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const ValueKey('twin-delegation-create'),
            onPressed: enabled ? () => unawaited(_create()) : null,
            child: const Text('创建委托'),
          ),
        ),
      ],
    );
  }
}
