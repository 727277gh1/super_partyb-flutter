import 'dart:async';

import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import 'twin_common.dart';
import 'twin_delegation_tab.dart';
import 'twin_profile_tab.dart';
import 'twin_watch_tab.dart';

/// 拉取孪生设置（`GET /me/twin/settings`）。
typedef TwinLoadSettings = Future<TwinSettings> Function();

/// 拨动探索开关（`PUT /me/twin/settings`），返回服务端回读值。
typedef TwinSetEnabled = Future<TwinSettings> Function(bool enabled);

/// 拉取用户偏好（`GET /me/preferences`）——推送开关在它上面。
typedef TwinLoadPreferences = Future<UserPreferences> Function();

/// 拨动推送开关（`PUT /me/preferences` 的 `twin_push_enabled`）。
typedef TwinSetPushEnabled = Future<UserPreferences> Function(bool enabled);

/// 拨动「匹配并推进我的普通群」开关
/// （`PUT /me/twin/group-matching/settings`），返回回读后的生效值。
typedef TwinSetMatchUserGroups = Future<TwinSettings> Function(bool enabled);

/// 拨动画像授权开关（`PUT /me/twin/profile/settings`），返回回读后的生效值。
typedef TwinSetProfileEnabled = Future<TwinSettings> Function(bool enabled);

/// 拉取探索收件箱（`GET /me/twin/explorations`）。
typedef TwinLoadExplorations = Future<TwinExplorationPage> Function();

/// 拉取单条探索详情（`GET /me/twin/explorations/:id`）。
typedef TwinLoadExploration = Future<TwinExploration> Function(String id);

/// 决策（`POST /me/twin/explorations/:id/decision`）。
typedef TwinDecide = Future<TwinDecisionResult> Function(
  String id, {
  required String decision,
  String targetGroupId,
});

/// 拉取画像项（`GET /me/twin/profile/items`）。
typedef TwinLoadProfileItems = Future<List<TwinProfileItem>> Function({
  String kind,
});

/// 拉取经历（`GET /me/twin/profile/episodes`）。
typedef TwinLoadEpisodes = Future<List<TwinEpisode>> Function();

/// 归档类操作（画像项 / 经历 / 关注）：`DELETE` 的幂等软删。
typedef TwinArchive = Future<void> Function(String id);

/// 拉取关注列表（`GET /me/twin/watch`）。
typedef TwinLoadWatches = Future<List<TwinWatch>> Function();

/// 新建关注（`POST /me/twin/explorations/:id/watch`）。
typedef TwinCreateWatch = Future<TwinWatch> Function(
  String explorationId, {
  required String targetGroupId,
  int? cadenceSeconds,
  DateTime? expiresAt,
});

/// 拉取委托整页（`GET /me/twin/delegations`）。
typedef TwinLoadDelegations = Future<TwinDelegationPage> Function();

/// 新建委托（`POST /me/twin/delegations`）。
typedef TwinCreateDelegation = Future<TwinDelegation> Function({
  required String domain,
  required String action,
  required String channel,
  required DateTime expiresAt,
  required String basisRef,
  Map<String, dynamic>? conditions,
  String scopeGroupId,
});

/// 撤销委托（`DELETE /me/twin/delegations/:id`）。
typedef TwinRevokeDelegation = Future<TwinDelegation> Function(String id);

/// 拉取审计（`GET /me/twin/audit`）。
typedef TwinLoadAudit = Future<List<TwinAuditEntry>> Function();

/// 拉取软偏好（`GET /me/autonomy/preferences`，只读）。
typedef TwinLoadAutonomyPreferences = Future<AutonomyPreferencePage> Function();

/// 拉取活跃会话（装配层映射自对话列表，页面不依赖 `ChatApi`）。
typedef TwinLoadGroups = Future<List<TwinGroupOption>> Function();

/// 用户孪生（Twin）页。
///
/// ## 形态对齐 webapp（三张卡 → 四个标签页）
///
/// | webapp | 本页 |
/// |---|---|
/// | `TwinExplorationPanel` | 「探索」标签：开关卡 + 筛选 chip + 收件箱 + 详情决策 |
/// | `TwinPanel`（开关 / 推送 / 预算 / 软偏好 / watch / 画像） | 开关卡在「探索」顶部；画像与经历在「画像」标签；watch 在「关注」标签；软偏好只读在「探索」底部 |
/// | `TwinDelegationPanel` | 「委托」标签：披露说明 + 委托列表 + 新建 + 审计 |
///
/// ## 三条不可让步的约束
///
/// 1. **可用性只信服务端**：`available` / `send_enabled` / `twin_push_available`
///    由响应下发，页面据此置灰或只读，**不**隐藏整块（隐藏会让用户以为功能没了，
///    也会在旧服务端 + 新客户端混跑时假装保存成功）。
/// 2. **写失败保留原状态**：拨动开关失败回滚并显示错误；归档/撤销成功后重取列表，
///    不做本地假删。
/// 3. **无 SSE、不轮询**：进入页面拉一次 + 手动刷新（对应 webapp 的 refresh 按钮）。
///
/// 页面只收回调、不碰 HTTP（同 `MemoryPage` / `HabitsPage` 的取向）；错误翻译由
/// `twinErrorMessage` 统一做，装配层注入的闭包只管调用。
class TwinPage extends StatefulWidget {
  const TwinPage({
    super.key,
    required this.loadSettings,
    required this.loadPreferences,
    required this.loadExplorations,
    required this.loadGroups,
    this.setEnabled,
    this.setPushEnabled,
    this.setMatchUserGroups,
    this.setProfileEnabled,
    this.loadExploration,
    this.decide,
    this.loadProfileItems,
    this.archiveProfileItem,
    this.loadEpisodes,
    this.archiveEpisode,
    this.loadWatches,
    this.createWatch,
    this.archiveWatch,
    this.loadDelegations,
    this.createDelegation,
    this.revokeDelegation,
    this.loadAudit,
    this.loadAutonomyPreferences,
  });

  final TwinLoadSettings loadSettings;
  final TwinLoadPreferences loadPreferences;
  final TwinLoadExplorations loadExplorations;
  final TwinLoadGroups loadGroups;

  /// 以下任一为 null 时，对应写入口**不渲染**（而不是渲染一个点了报错的按钮）。
  final TwinSetEnabled? setEnabled;
  final TwinSetPushEnabled? setPushEnabled;
  final TwinSetMatchUserGroups? setMatchUserGroups;
  final TwinSetProfileEnabled? setProfileEnabled;
  final TwinLoadExploration? loadExploration;
  final TwinDecide? decide;
  final TwinLoadProfileItems? loadProfileItems;
  final TwinArchive? archiveProfileItem;
  final TwinLoadEpisodes? loadEpisodes;
  final TwinArchive? archiveEpisode;
  final TwinLoadWatches? loadWatches;
  final TwinCreateWatch? createWatch;
  final TwinArchive? archiveWatch;
  final TwinLoadDelegations? loadDelegations;
  final TwinCreateDelegation? createDelegation;
  final TwinRevokeDelegation? revokeDelegation;
  final TwinLoadAudit? loadAudit;
  final TwinLoadAutonomyPreferences? loadAutonomyPreferences;

  @override
  State<TwinPage> createState() => _TwinPageState();
}

class _TwinPageState extends State<TwinPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 4, vsync: this);

  /// 每次手动刷新自增：各标签页在 `didUpdateWidget` 里看到它变化就重取。
  ///
  /// 用「令牌」而不是让父级持有四份状态：各标签的加载/错误状态彼此独立，上提
  /// 到父级只会变成四组字段加一堆 setState。
  int _reloadToken = 0;

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _refresh() => setState(() => _reloadToken++);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('用户孪生'),
        actions: [
          IconButton(
            key: const ValueKey('twin-refresh'),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: _refresh,
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          // 四个页签的语义图标：纯文字页签在四个并列入口上很难一眼
          // 分辨（「画像」/「关注」/「委托」都是两字抽象词）。图标只做辨识，
          // 不承担颜色语义（颜色仍留给状态，见 T11）。尺寸走 `SpbIconSize`、
          // 间距走 `SpbSpacing`，小屏/四页签宽度下用 `iconMargin` 收紧行距。
          tabs: const [
            Tab(
              key: ValueKey('twin-tab-explorations'),
              icon: Icon(
                Icons.auto_awesome_outlined,
                size: SpbIconSize.compact,
              ),
              text: '探索',
              iconMargin: EdgeInsets.only(bottom: SpbSpacing.xxs),
            ),
            Tab(
              key: ValueKey('twin-tab-profile'),
              icon: Icon(Icons.person_outline, size: SpbIconSize.compact),
              text: '画像',
              iconMargin: EdgeInsets.only(bottom: SpbSpacing.xxs),
            ),
            Tab(
              key: ValueKey('twin-tab-watch'),
              icon: Icon(Icons.visibility_outlined, size: SpbIconSize.compact),
              text: '关注',
              iconMargin: EdgeInsets.only(bottom: SpbSpacing.xxs),
            ),
            Tab(
              key: ValueKey('twin-tab-delegation'),
              icon: Icon(Icons.handshake_outlined, size: SpbIconSize.compact),
              text: '委托',
              iconMargin: EdgeInsets.only(bottom: SpbSpacing.xxs),
            ),
          ],
        ),
      ),
      body: SpbContentFrame(
        child: TabBarView(
          controller: _tabs,
          children: [
            _TwinExplorationTab(
              reloadToken: _reloadToken,
              loadSettings: widget.loadSettings,
              loadPreferences: widget.loadPreferences,
              setEnabled: widget.setEnabled,
              setPushEnabled: widget.setPushEnabled,
              setMatchUserGroups: widget.setMatchUserGroups,
              loadExplorations: widget.loadExplorations,
              loadExploration: widget.loadExploration,
              decide: widget.decide,
              loadGroups: widget.loadGroups,
              loadAutonomyPreferences: widget.loadAutonomyPreferences,
            ),
            TwinProfileTab(
              reloadToken: _reloadToken,
              loadSettings: widget.loadSettings,
              setProfileEnabled: widget.setProfileEnabled,
              loadProfileItems: widget.loadProfileItems,
              archiveProfileItem: widget.archiveProfileItem,
              loadEpisodes: widget.loadEpisodes,
              archiveEpisode: widget.archiveEpisode,
            ),
            TwinWatchTab(
              reloadToken: _reloadToken,
              loadWatches: widget.loadWatches,
              createWatch: widget.createWatch,
              archiveWatch: widget.archiveWatch,
              loadExplorations: widget.loadExplorations,
              loadGroups: widget.loadGroups,
            ),
            TwinDelegationTab(
              reloadToken: _reloadToken,
              loadDelegations: widget.loadDelegations,
              createDelegation: widget.createDelegation,
              revokeDelegation: widget.revokeDelegation,
              loadAudit: widget.loadAudit,
              loadGroups: widget.loadGroups,
            ),
          ],
        ),
      ),
    );
  }
}

// ==================== 探索标签（开关卡 + 收件箱）====================

class _TwinExplorationTab extends StatefulWidget {
  const _TwinExplorationTab({
    required this.reloadToken,
    required this.loadSettings,
    required this.loadPreferences,
    required this.loadExplorations,
    required this.loadGroups,
    this.setEnabled,
    this.setPushEnabled,
    this.setMatchUserGroups,
    this.loadExploration,
    this.decide,
    this.loadAutonomyPreferences,
  });

  final int reloadToken;
  final TwinLoadSettings loadSettings;
  final TwinLoadPreferences loadPreferences;
  final TwinLoadExplorations loadExplorations;
  final TwinLoadGroups loadGroups;
  final TwinSetEnabled? setEnabled;
  final TwinSetPushEnabled? setPushEnabled;
  final TwinSetMatchUserGroups? setMatchUserGroups;
  final TwinLoadExploration? loadExploration;
  final TwinDecide? decide;
  final TwinLoadAutonomyPreferences? loadAutonomyPreferences;

  @override
  State<_TwinExplorationTab> createState() => _TwinExplorationTabState();
}

class _TwinExplorationTabState extends State<_TwinExplorationTab> {
  TwinSettings? _settings;
  UserPreferences? _prefs;
  AutonomyPreferencePage? _autonomy;
  TwinExplorationPage? _page;

  bool _loading = true;
  Object? _error;
  String? _busy;
  Hint? _hint;
  TwinExplorationFilter _filter = TwinExplorationFilter.all;

  /// 请求代际：刷新期间旧响应必须丢弃。
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant _TwinExplorationTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final id = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 四个请求互不依赖：并发发出（串行会把首屏拖成 4 个 RTT）。
      // 软偏好（autonomy）失败降级为 null，不污染整页错误态。
      final loadAutonomy = widget.loadAutonomyPreferences;
      final results = await Future.wait<Object?>([
        widget.loadSettings(),
        widget.loadPreferences(),
        widget.loadExplorations(),
        if (loadAutonomy != null)
          loadAutonomy().then<Object?>((v) => v).catchError((_) => null)
        else
          Future<Object?>.value(null),
      ]);
      final settings = results[0] as TwinSettings;
      final prefs = results[1] as UserPreferences;
      final page = results[2] as TwinExplorationPage;
      final autonomy = results[3] as AutonomyPreferencePage?;
      if (!mounted || id != _requestId) return;
      setState(() {
        _settings = settings;
        _prefs = prefs;
        _page = page;
        _autonomy = autonomy;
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

  Future<void> _toggleEnabled(bool next) async {
    final setEnabled = widget.setEnabled;
    if (setEnabled == null || _busy != null) return;
    final current = _settings;
    if (current == null) return;
    setState(() {
      _busy = 'enabled';
      _hint = null;
    });
    try {
      final updated = await setEnabled(next);
      if (!mounted) return;
      setState(() => _settings = updated);
      // 开关拨动成功才给段感触（失败不给，免得把失败也“确认”了）。
      SpbHaptics.selectionClick(context);
    } on Object catch (e) {
      if (!mounted) return;
      // 拨动失败保留原状态：不做乐观写，也不把开关留在用户以为成功的位置。
      setState(() => _settings = current);
      setState(() => _hint = Hint(twinErrorText(e), HintKind.error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _togglePush(bool next) async {
    final setPush = widget.setPushEnabled;
    if (setPush == null || _busy != null) return;
    final current = _prefs;
    if (current == null) return;
    setState(() {
      _busy = 'push';
      _hint = null;
    });
    try {
      final updated = await setPush(next);
      if (!mounted) return;
      setState(() => _prefs = updated);
      SpbHaptics.selectionClick(context);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _prefs = current);
      setState(() => _hint = Hint(twinErrorText(e), HintKind.error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _toggleMatchUserGroups(bool next) async {
    final setMatch = widget.setMatchUserGroups;
    if (setMatch == null || _busy != null) return;
    final current = _settings;
    if (current == null) return;
    setState(() {
      _busy = 'match';
      _hint = null;
    });
    try {
      final updated = await setMatch(next);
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

  Future<void> _openDetail(TwinExploration item) async {
    final loadDetail = widget.loadExploration;
    if (loadDetail == null) return;
    final decided = await showDialog<bool>(
      context: context,
      builder: (context) => _TwinExplorationDialog(
        explorationId: item.id,
        loadDetail: loadDetail,
        loadGroups: widget.loadGroups,
        decide: widget.decide,
      ),
    );
    if (!mounted) return;
    if (decided == true) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _settings == null) {
      return const SpbSkeletonList();
    }
    final err = _error;
    if (err != null && _settings == null) {
      return ErrorState(
        message: twinErrorText(err, fallback: '孪生配置加载失败，请刷新重试'),
        onRetry: _load,
        retryKey: const ValueKey('twin-retry'),
      );
    }

    final settings = _settings;
    final available = settings?.available ?? false;
    final page = _page;
    final all = page?.items ?? const <TwinExploration>[];
    final counts = twinExplorationCounts(all);
    final visible = filterTwinExplorations(all, _filter);

    return SpbRefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('twin-exploration-list'),
        padding: const EdgeInsets.fromLTRB(
          SpbSpacing.lg,
          SpbSpacing.md,
          SpbSpacing.lg,
          SpbSpacing.xxl,
        ),
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (!available)
            const TwinNotice(
              key: ValueKey('twin-unavailable'),
              text:
                  '本部署尚未启用用户孪生（TWIN_EXPLORATION_ENABLED）。'
                  '你的设置会保留，等服务端开启后按原设置生效。',
            ),
          if (_hint != null)
            Padding(
              padding: const EdgeInsets.only(top: SpbSpacing.sm),
              child: HintLine(key: const ValueKey('twin-hint'), hint: _hint!),
            ),
          const SizedBox(height: SpbSpacing.md),
          _buildSettingsCard(context, settings, available),
          const SizedBox(height: SpbSpacing.lg),
          const SectionTitle('探索收件箱', highlight: true),
          Padding(
            padding: const EdgeInsets.only(top: SpbSpacing.xs),
            child: Text(
              '孪生在隔离空间里做出的草稿与候选。先看它为什么想做、依据了什么，'
              '再决定继续跟进或不感兴趣。',
              style: SpbType.listMeta(Theme.of(context).textTheme)?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: SpbSpacing.sm),
          _buildFilterBar(context, counts),
          const SizedBox(height: SpbSpacing.sm),
          if (all.isEmpty)
            TwinEmptyHint(
              text: '还没有探索记录。开启孪生探索并积累一些对话后，发现候选会出现在这里。',
              // 空态主操作：空列表时仍能手动重拉（不用先整个页面刷新）。
              action: FilledButton.tonal(
                key: const ValueKey('twin-explorations-empty-refresh'),
                onPressed: _loading ? null : _load,
                child: const Text('刷新'),
              ),
            )
          else if (visible.isEmpty)
            const TwinEmptyHint(text: '当前筛选下没有探索。')
          else
            for (final item in visible) _buildExplorationCard(context, item),
          if (_autonomy != null) ...[
            const SizedBox(height: SpbSpacing.lg),
            _buildAutonomySection(context, _autonomy!),
          ],
        ],
      ),
    );
  }

  Widget _buildSettingsCard(
    BuildContext context,
    TwinSettings? settings,
    bool available,
  ) {
    final prefs = _prefs;
    final textTheme = Theme.of(context).textTheme;
    final metaStyle = SpbType.listMeta(textTheme)
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final enabled = settings?.enabled ?? false;
    final pushEnabled = prefs?.twinPushEnabled ?? false;
    final pushAvailable = prefs?.twinPushAvailable ?? true;
    final canToggleEnabled =
        available && widget.setEnabled != null && _busy == null;
    final canTogglePush =
        pushAvailable && widget.setPushEnabled != null && _busy == null;
    return Card(
      key: const ValueKey('twin-settings-card'),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.sm,
          vertical: SpbSpacing.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile.adaptive(
              key: const ValueKey('twin-enabled-switch'),
              title: const Text('允许孪生探索'),
              subtitle: Text(enabled ? '已开启' : '未开启'),
              value: enabled,
              onChanged: canToggleEnabled ? _toggleEnabled : null,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.lg),
              child: Text(
                '当前预算：每日最多 ${settings?.dailyLimit ?? 0} 次探索，'
                '同时最多 ${settings?.activeLimit ?? 0} 个进行中（受你的频率偏好自动调整）。',
                style: metaStyle,
              ),
            ),
            const Divider(),
            SwitchListTile.adaptive(
              key: const ValueKey('twin-match-user-groups-switch'),
              title: const Text('允许在普通群中推进探索'),
              subtitle: Text(
                (settings?.matchUserGroupsEnabled ?? false) ? '已开启' : '未开启',
              ),
              value: settings?.matchUserGroupsEnabled ?? false,
              onChanged:
                  available &&
                      widget.setMatchUserGroups != null &&
                      _busy == null
                  ? _toggleMatchUserGroups
                  : null,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.lg),
              child: Text(
                '关闭时只在孪生自建的探索群里探索；开启后允许匹配并推进你符合条件的普通群。',
                style: metaStyle,
              ),
            ),
            const Divider(),
            SwitchListTile.adaptive(
              key: const ValueKey('twin-push-switch'),
              title: const Text('推送孪生结果'),
              subtitle: Text(pushEnabled ? '已开启' : '未开启'),
              value: pushEnabled,
              onChanged: canTogglePush ? _togglePush : null,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.lg),
              child: Text(
                pushAvailable
                    ? '默认只进收件箱：开启后，探索完成且确有结果时才会发站内通知与推送；'
                          '失败或空结果不打扰。'
                    : '本部署未启用孪生探索，推送开关暂不可用。',
                style: metaStyle,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar(
    BuildContext context,
    Map<TwinExplorationFilter, int> counts,
  ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final filter in TwinExplorationFilter.values) ...[
            ChoiceChip(
              key: ValueKey('twin-filter-${filter.name}'),
              label: Text('${filter.label} ${counts[filter] ?? 0}'),
              selected: _filter == filter,
              onSelected: (_) => setState(() => _filter = filter),
            ),
            const SizedBox(width: SpbSpacing.sm),
          ],
        ],
      ),
    );
  }

  Widget _buildExplorationCard(BuildContext context, TwinExploration item) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final canOpen = widget.loadExploration != null;
    return SpbCard(
      key: ValueKey('twin-exploration-${item.id}'),
      margin: const EdgeInsets.only(bottom: SpbSpacing.sm),
      onTap: canOpen ? () => unawaited(_openDetail(item)) : null,
      child: Padding(
        padding: const EdgeInsets.all(SpbSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.question.isEmpty ? item.topicKey : item.question,
                    style: SpbType.cardTitle(textTheme),
                  ),
                ),
                const SizedBox(width: SpbSpacing.sm),
                TwinStatusChip(
                  label: twinStatusLabel(item.status),
                  emphasized: item.isTrialReady,
                ),
              ],
            ),
            if (item.reason.isNotEmpty) ...[
              const SizedBox(height: SpbSpacing.xs),
              Text(
                item.reason,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: SpbType.body(textTheme),
              ),
            ],
            const SizedBox(height: SpbSpacing.xs),
            Text(
              [
                if (item.sourceKind.isNotEmpty)
                  twinSourceLabel(item.sourceKind),
                if (item.agentName.isNotEmpty) item.agentName,
                twinFormatTime(item.createdAt),
              ].join(' · '),
              style: SpbType.listMeta(textTheme)
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAutonomySection(
    BuildContext context,
    AutonomyPreferencePage autonomy,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final metaStyle = SpbType.listMeta(textTheme)
        ?.copyWith(color: scheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle('软偏好', highlight: true),
        Padding(
          padding: const EdgeInsets.only(top: SpbSpacing.xs),
          child: Text(
            '根据你的对话反馈与打开/继续使用信号自动重算，用于调整探索频率与后续排序。'
            '这里只读展示。',
            style: metaStyle,
          ),
        ),
        const SizedBox(height: SpbSpacing.sm),
        if (!autonomy.available)
          const TwinEmptyHint(text: '本部署尚未启用软偏好。')
        else if (autonomy.items.isEmpty)
          const TwinEmptyHint(text: '还没有形成可展示的偏好：多给几次明确反馈后会逐渐出现。')
        else
          for (final p in autonomy.items)
            Padding(
              key: ValueKey('twin-pref-${p.id}'),
              padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${twinDimensionLabel(p.dimension)} · '
                    '${twinDirectionLabel(p.direction)} '
                    '${(p.strength * 100).round()}%',
                    style: SpbType.body(textTheme),
                  ),
                  Text(
                    '${p.scopeType == 'group' ? p.scopeGroupId : '全部会话'} · '
                    '${p.evidenceCount} 条依据 · ${p.workKind}',
                    style: metaStyle,
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

// ==================== 探索详情 + 决策 ====================

class _TwinExplorationDialog extends StatefulWidget {
  const _TwinExplorationDialog({
    required this.explorationId,
    required this.loadDetail,
    required this.loadGroups,
    this.decide,
  });

  final String explorationId;
  final TwinLoadExploration loadDetail;
  final TwinLoadGroups loadGroups;
  final TwinDecide? decide;

  @override
  State<_TwinExplorationDialog> createState() => _TwinExplorationDialogState();
}

class _TwinExplorationDialogState extends State<_TwinExplorationDialog> {
  TwinExploration? _detail;
  List<TwinGroupOption> _groups = const [];
  bool _loading = true;
  Object? _error;
  String? _busy;
  String _targetGroupId = '';
  Hint? _hint;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 详情与可选目标群互不依赖：并发发出。目标会话只是「交接给哪个群」
      // 的可选项，拉不到就退化成不交接，不该把详情本身变成错误页。
      final results = await Future.wait<Object?>([
        widget.loadDetail(widget.explorationId),
        widget
            .loadGroups()
            .then<List<TwinGroupOption>>((v) => v)
            .catchError((_) => const <TwinGroupOption>[]),
      ]);
      final detail = results[0] as TwinExploration;
      final groups = results[1] as List<TwinGroupOption>;
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _groups = groups;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _decide(String decision) async {
    final decide = widget.decide;
    final detail = _detail;
    if (decide == null || detail == null || _busy != null) return;
    setState(() {
      _busy = decision;
      _hint = null;
    });
    try {
      await decide(
        detail.id,
        decision: decision,
        targetGroupId: twinDecisionTargetGroupId(
          exploration: detail,
          decision: decision,
          targetGroupId: _targetGroupId,
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = null;
        _hint = Hint(twinErrorText(e), HintKind.error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return AlertDialog(
      key: const ValueKey('twin-detail-dialog'),
      title: Text(
        detail == null || detail.question.isEmpty ? '探索详情' : detail.question,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(width: 480, child: _buildContent(context, detail)),
      actions: _buildActions(context, detail),
    );
  }

  Widget _buildContent(BuildContext context, TwinExploration? detail) {
    if (_loading && detail == null) {
      return const SpbSkeletonList(padding: EdgeInsets.all(SpbSpacing.xl));
    }
    final err = _error;
    if (err != null && detail == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TwinNotice(
            key: const ValueKey('twin-detail-error'),
            text: twinErrorText(err, fallback: '探索详情加载失败，请重试'),
            danger: true,
          ),
          TextButton(
            key: const ValueKey('twin-detail-retry'),
            onPressed: _load,
            child: const Text('重试'),
          ),
        ],
      );
    }
    if (detail == null) return const SizedBox.shrink();

    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final metaStyle = SpbType.listMeta(textTheme)
        ?.copyWith(color: scheme.onSurfaceVariant);
    final needsTarget = twinContinueNeedsTarget(detail);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              TwinStatusChip(
                label: twinStatusLabel(detail.status),
                emphasized: detail.isTrialReady,
              ),
              const SizedBox(width: SpbSpacing.sm),
              Expanded(
                child: Text(
                  detail.topicKey,
                  style: metaStyle,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (_hint != null)
            Padding(
              padding: const EdgeInsets.only(top: SpbSpacing.sm),
              child: HintLine(
                key: const ValueKey('twin-detail-hint'),
                hint: _hint!,
              ),
            ),
          const SizedBox(height: SpbSpacing.md),
          Text('为什么做这个探索', style: SpbType.badge(textTheme)),
          const SizedBox(height: SpbSpacing.xxs),
          Text(
            detail.reason.isEmpty ? '没有记录动机说明。' : detail.reason,
            style: SpbType.body(textTheme),
          ),
          if (detail.deliverable.isNotEmpty) ...[
            const SizedBox(height: SpbSpacing.sm),
            Text('期望交付物', style: SpbType.badge(textTheme)),
            const SizedBox(height: SpbSpacing.xxs),
            Text(detail.deliverable, style: SpbType.body(textTheme)),
          ],
          const SizedBox(height: SpbSpacing.md),
          Text('相关依据', style: SpbType.badge(textTheme)),
          const SizedBox(height: SpbSpacing.xxs),
          if (detail.evidence.isEmpty)
            Text('没有记录具体证据引用。', style: metaStyle)
          else
            for (final ev in detail.evidence)
              Padding(
                key: ValueKey('twin-evidence-${ev.id}'),
                padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${twinEvidenceKindLabel(ev.kind)}'
                      '${ev.title.isEmpty ? '' : ' · ${ev.title}'}',
                      style: SpbType.listMeta(textTheme)
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    Text(
                      ev.unavailable
                          ? '该引用已归档、删除或不可用。'
                          : (ev.text.isEmpty ? '（无摘录）' : ev.text),
                      style: SpbType.body(textTheme),
                    ),
                  ],
                ),
              ),
          const SizedBox(height: SpbSpacing.sm),
          Text('探索结果', style: SpbType.badge(textTheme)),
          const SizedBox(height: SpbSpacing.xxs),
          Text(
            detail.resultSummary.isNotEmpty
                ? detail.resultSummary
                : (detail.lastError.isNotEmpty
                      ? '探索未产出可用结果：${detail.lastError}'
                      : '还没有可展示的结果摘要。'),
            style: SpbType.body(textTheme),
          ),
          if (detail.variants.isNotEmpty) ...[
            const SizedBox(height: SpbSpacing.md),
            Text('多 Agent 对比', style: SpbType.badge(textTheme)),
            const SizedBox(height: SpbSpacing.xxs),
            for (final v in detail.variants)
              Padding(
                key: ValueKey('twin-variant-${v.id}'),
                padding: const EdgeInsets.only(bottom: SpbSpacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${v.agentName.isEmpty ? 'Agent' : 'Agent：${v.agentName}'} · '
                      '${twinVariantStatusLabel(v.status)} · ${v.tokenUsed} tokens',
                      style: metaStyle,
                    ),
                    Text(
                      v.resultSummary.isEmpty ? '暂无结果摘要' : v.resultSummary,
                      style: SpbType.body(textTheme),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: SpbSpacing.md),
          Text(
            '用量：${detail.tokenUsed} / ${detail.budgetLimit} tokens · '
            '${detail.stepCount} 步 · 创建 ${twinFormatTime(detail.createdAt)}',
            style: metaStyle,
          ),
          if (needsTarget && widget.decide != null) ...[
            const SizedBox(height: SpbSpacing.md),
            TwinGroupDropdown(
              fieldKey: const ValueKey('twin-target-group'),
              groups: _groups,
              value: _targetGroupId,
              label: '交接目标会话（可选）',
              emptyLabel: '不交接，仅标记已接受',
              onChanged: (v) => setState(() => _targetGroupId = v),
            ),
            const SizedBox(height: SpbSpacing.xxs),
            Text('留空则继续保留在探索空间；选择真实会话后会生成一条系统交接消息。', style: metaStyle),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildActions(BuildContext context, TwinExploration? detail) {
    final ready = widget.decide != null && detail != null && _busy == null;
    // 与 webapp 同一判定：能继续的只有 proposed / trial_ready，能忽略的还有
    // admitted / failed（它们已经不会再产出结果，但用户仍需要把条目关掉）。
    final canContinue =
        ready && (detail.status == TwinStatus.proposed || detail.isTrialReady);
    final canDismiss =
        ready &&
        const {
          TwinStatus.proposed,
          TwinStatus.admitted,
          TwinStatus.trialReady,
          TwinStatus.failed,
        }.contains(detail.status);
    return [
      TextButton(
        key: const ValueKey('twin-detail-close'),
        onPressed: _busy == null
            ? () => Navigator.of(context).pop(false)
            : null,
        child: const Text('关闭'),
      ),
      if (canDismiss)
        OutlinedButton(
          key: const ValueKey('twin-dismiss'),
          onPressed: () => unawaited(_decide(TwinDecision.dismiss)),
          child: const Text('不感兴趣'),
        ),
      if (canContinue)
        FilledButton(
          key: const ValueKey('twin-continue'),
          onPressed: () => unawaited(_decide(TwinDecision.continueTrial)),
          child: Text(detail.isTrialReady ? '继续跟进' : '开始探索'),
        ),
    ];
  }
}
