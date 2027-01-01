import 'dart:async';
import 'dart:collection';

import 'package:flutter/widgets.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

typedef GroupListSources = ({
  ChatApi api,
  int pageSize,
  GroupCacheStore? cache,
  String? userId,
  bool isActive,
  bool showWorkOverview,
  Stream<GroupUpdate>? groupUpdates,
  Stream<GoalUpdate>? overviewGoalUpdates,
  ChatStreamController? turnController,
  VoidCallback? onRefreshConfirmations,

  /// 概览聚合（`/me/overview`）的计数已经变了：轮次进入终态、目标快照更新。
  ///
  /// 这些变化不在 `onRefreshConfirmations` 里（那个只管确认卡），而 hero 的
  /// 「N 件事需要你处理」与「近 7 天完成」正是它们算出来的——不通知就会一直
  /// 停在旧数字，直到用户下拉。
  VoidCallback? onOverviewStale,
  bool trackTurns,
});

/// 一份列表同时驱动工作概览和对话列表。请求、订阅、去重与离线缓存共用生命周期。
class GroupListController extends ChangeNotifier {
  GroupListController(this._sources);
  GroupListSources _sources;
  bool _disposed = false;
  late final List<ChatGroup> groups = UnmodifiableListView(_groups);
  bool get loading => _loading;
  bool get hasMore => _hasMore;
  bool get fromCache => _fromCache;
  SpbError? get error => _error;
  DateTime? get cacheFetchedAt => _cacheFetchedAt;
  Map<String, GroupTurnSummary> get turns => _turns;

  final _groups = <ChatGroup>[];

  /// 已见过的 id，用于 offset 分页去重（见类文档）。
  final _seenIds = <String>{};

  /// 每个 group 的在途 created 查询令牌。
  ///
  /// `created` 事件先查权威行，查询期间可能收到 `deleted` 或新的 `created`。
  /// 删除时撤销令牌，防止迟到响应把已经删除的条目重新插回列表。
  final _createdRequests = <String, Object>{};

  /// 刷新/分页请求代际；刷新后旧分页响应只能被丢弃。
  int _loadGeneration = 0;

  bool _loading = false;
  bool _hasMore = true;
  SpbError? _error;

  /// 当前展示的内容来自**缓存**（而非网络）。
  ///
  /// ## 为什么需要它（而不是用 `_error != null` 判断）
  ///
  /// 回落成功时**不能**设 [_error]：那会让列表页渲染整页错误、盖掉刚拿到
  /// 的缓存内容。故「离线」与「出错」是两个独立状态，本字段只表示前者。
  bool _fromCache = false;

  /// 缓存写入时刻（陈旧提示用）。仅当 [_fromCache] 为 true 时有意义。
  DateTime? _cacheFetchedAt;

  StreamSubscription<GroupUpdate>? _groupUpdatesSub;
  StreamSubscription<GoalUpdate>? _goalUpdatesSub;
  StreamSubscription<ChatEvent>? _turnEventsSub;
  StreamSubscription<SseState>? _turnConnectionSub;
  final _turnIndex = GroupTurnIndex();
  Map<String, GroupTurnSummary> _turns = const {};
  Future<void>? _turnRequest;
  bool _needsTurnReconcile = false;
  final _unresolvedTurnEvents = <(String, String)>{};
  Timer? _turnReconcileTimer;

  void start() {
    _subscribeGroupUpdates();
    _goalUpdatesSub = _sources.overviewGoalUpdates?.listen(
      _onOverviewGoalUpdate,
    );
    _subscribeTurnUpdates();
    if (_sources.isActive) {
      unawaited(loadMore());
      unawaited(_loadTurnSummaries());
    }
  }

  void updateSources(GroupListSources next) {
    final previous = _sources;
    _sources = next;
    final resumeOverview =
        _sources.showWorkOverview &&
        _groups.isNotEmpty &&
        !_fromCache &&
        _error == null;
    if (!previous.isActive && _sources.isActive && !resumeOverview) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed || !_sources.isActive) return;
        // 宿主重新监听待确认 provider 时已经启动查询，避免再失效一次。
        unawaited(refresh(refreshConfirmations: false));
      });
    }
    if (!previous.isActive &&
        _sources.isActive &&
        resumeOverview &&
        _needsTurnReconcile) {
      unawaited(_loadTurnSummaries());
    }
    if (previous.groupUpdates != _sources.groupUpdates) {
      unawaited(_groupUpdatesSub?.cancel());
      _groupUpdatesSub = null;
      _subscribeGroupUpdates();
    }
    if (previous.overviewGoalUpdates != _sources.overviewGoalUpdates) {
      unawaited(_goalUpdatesSub?.cancel());
      _goalUpdatesSub = _sources.overviewGoalUpdates?.listen(
        _onOverviewGoalUpdate,
      );
    }
    if (previous.turnController != _sources.turnController) {
      unawaited(_turnEventsSub?.cancel());
      unawaited(_turnConnectionSub?.cancel());
      _subscribeTurnUpdates();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _groupUpdatesSub?.cancel();
    _goalUpdatesSub?.cancel();
    _turnEventsSub?.cancel();
    _turnConnectionSub?.cancel();
    _turnReconcileTimer?.cancel();
    super.dispose();
  }

  void _subscribeTurnUpdates() {
    final controller = _sources.turnController;
    if (controller == null) return;
    var wasConnected = controller.currentState == SseState.connected;
    _turnEventsSub = controller.groupTurnEvents.listen(_onTurnEvent);
    _turnConnectionSub = controller.connectionState.listen((state) {
      if (_disposed) return;
      if (state == SseState.connected) {
        if (_needsTurnReconcile && _sources.isActive) {
          unawaited(_loadTurnSummaries());
        }
        wasConnected = true;
      } else if (wasConnected) {
        _needsTurnReconcile = true;
        _turnIndex.markUnverified();
        _publishTurns();
        wasConnected = false;
      }
    });
  }

  void _publishTurns() {
    _turns = _turnIndex.summaries;
    notifyListeners();
  }

  void _onTurnEvent(ChatEvent event) {
    if (_disposed || event.groupId.isEmpty || event.turnId.isEmpty) return;
    final before = _turnIndex.summaries[event.groupId];
    final applied = _turnIndex.applyEvent(event);
    if (applied) _publishTurns();
    // 一个轮次刚进入终态（或一个在途轮次结束）：概览的计数与「近 7 天完成」
    // 都变了，通知宿主失效聚合快照。
    if (applied && _sources.onOverviewStale != null) {
      final after = _turnIndex.summaries[event.groupId];
      final finishedNewTurn =
          after?.latestFinished != null &&
          after?.latestFinished?.id != before?.latestFinished?.id;
      final activeEnded =
          before?.activeStatus != null && after?.activeStatus == null;
      if (finishedNewTurn || activeEnded) _sources.onOverviewStale?.call();
    }
    final key = (event.groupId, event.turnId);
    if ((event.eventType == EventTypes.done ||
            event.eventType == EventTypes.error) &&
        !applied) {
      final status = GroupTurnStatus.parse(
        event.payload?[event.eventType == EventTypes.done
            ? 'status'
            : 'turn_status'],
      );
      if (status?.isTerminal == true) return;
      _unresolvedTurnEvents.add(key);
      _turnReconcileTimer ??= Timer(const Duration(seconds: 1), () {
        _turnReconcileTimer = null;
        if (_unresolvedTurnEvents.isEmpty) return;
        _unresolvedTurnEvents.clear();
        _needsTurnReconcile = true;
        if (_sources.isActive) unawaited(_loadTurnSummaries());
      });
    } else if (applied) {
      _unresolvedTurnEvents.remove(key);
    }
  }

  Future<void> _loadTurnSummaries() async {
    if (!_sources.trackTurns) return;
    final current = _turnRequest;
    if (current != null) {
      await current;
      if (!_disposed && _needsTurnReconcile) await _loadTurnSummaries();
      return;
    }
    _needsTurnReconcile = false;
    final request = _fetchTurnSummaries();
    _turnRequest = request;
    try {
      await request;
    } finally {
      _turnRequest = null;
    }
  }

  Future<void> _fetchTurnSummaries() async {
    final since = _turnIndex.revision;
    try {
      final items = await _sources.api.listMyTurns(limit: 200, days: 30);
      if (_disposed || _needsTurnReconcile) return;
      _turnIndex.applySnapshot(items, since: since);
    } on SpbError catch (error) {
      if (_disposed) return;
      SpbLog.debug('读取列表轮次摘要失败', {'error': error.toString()});
      _turnIndex.markUnverified();
    }
    _publishTurns();
  }

  void _onOverviewGoalUpdate(GoalUpdate update) {
    final snapshot = update.snapshot;
    if (_disposed || snapshot == null) return;
    // 任务异常数变了 → 概览的「失败与阻塞」与 attention 也跟着变。窗口外的
    // 工作同样影响服务端计数，故在查窗口前先通知。
    _sources.onOverviewStale?.call();
    final index = _groups.indexWhere((group) => group.id == update.groupId);
    if (index < 0) return;
    _groups[index] = _groups[index].withCurrentGoal(snapshot);
    notifyListeners();
    unawaited(_saveCache());
  }

  void _subscribeGroupUpdates() {
    final stream = _sources.groupUpdates;
    if (stream == null) return;
    _groupUpdatesSub = stream.listen(_onGroupUpdate);
  }

  /// 按 op 把一条变更反映到本地列表。
  ///
  /// ## 为什么是增量而不是「收到就整体重拉」
  ///
  /// group 变更频率极低，两种做法代价都可忽略；但增量不会打断用户的滚动位置
  /// 与已加载的多页数据（重拉只会回到第一页）。
  ///
  /// ## 与 webapp 的差异（有意）
  ///
  /// webapp 维护「活跃 / 已归档」两个分区，故 `archived` 是「转移分区」。
  /// 本页是**单一列表 + 已归档角标**，故 `archived`/`active`
  /// 只改状态标记，条目留在原位。
  void _onGroupUpdate(GroupUpdate update) {
    if (_disposed) return;
    switch (update.op) {
      case GroupUpdateOp.created:
        // created 的快照刻意最小化（只有 id/title/status，没有时间戳与
        // active_session），插进列表会缺字段，故读回权威行。
        unawaited(_insertCreated(update));
      case GroupUpdateOp.deleted:
        applyChange(update.groupId, null);
      case GroupUpdateOp.archived:
        _patchLoaded(update, status: 'archived');
      case GroupUpdateOp.active:
        _patchLoaded(update, status: 'active');
      case GroupUpdateOp.title:
        _patchLoaded(update, title: update.title);
      case GroupUpdateOp.metadata:
        // 本页只渲染标题与状态（metadata 的开关在设置页/对话页编辑）。
        // 刻意不处理：重拉一次只为更新看不见的字段是白费一次往返。
        //
        // ⚠️ 这里的忽略**不影响**对话页的开关刷新：
        // `group_metadata_updated`（Goal Gate 自动停用）也归一为
        // [GroupUpdateOp.metadata]，但对话页自己订阅了 `controller.groupUpdates`
        // 并单独处理该分支（见 `_onGroupMetadataChanged`）。两个订阅者各取所需，
        // 互不依赖——本页看不到 metadata 是**设计如此**，不是缺口。
        break;
      case GroupUpdateOp.unknown:
        // 服务端新增了本客户端不认识的 op，无从增量应用。
        // 整体重拉是唯一安全兜底（见 [GroupUpdateOp.needsRefetch]）。
        unawaited(refresh());
    }
  }

  /// 就地把已加载条目的字段改掉；条目不在当前已加载页里则忽略。
  ///
  /// 忽略是安全的：下次 [loadMore] / 下拉刷新拉到的本就是最新行。
  /// 刻意**不**为「不在列表里」的 group 插一条——改名/归档不是「新出现」
  /// 的语义，凭空插入会让用户看到一个从未加载过的条目。
  void _patchLoaded(GroupUpdate update, {String? title, String? status}) {
    final index = _groups.indexWhere((g) => g.id == update.groupId);
    if (index < 0) return;
    _groups[index] = _copyGroup(
      _groups[index],
      title: title,
      status: status,
      // 服务端在 PATCH/归档时也会推新 updated_at，用事件时间做近似
      // （快照里的 updated_at 没有进 GroupUpdate——见该类文档）。
      updatedAt: update.at,
    );
    notifyListeners();
    // 把变更镜像进缓存（issue #28）：否则「改名后断网重启」会看到旧标题。
    unawaited(_saveCache());
  }

  /// 处理 `op=created`：读回权威行后插到列表最前。
  ///
  /// 读回失败（网络抖动）时退化为用快照里的 title/status 造一条占位项——
  /// 「新建了但列表里没有」比「标题暂时不全」更糟。
  Future<void> _insertCreated(GroupUpdate update) async {
    if (_seenIds.contains(update.groupId) ||
        _createdRequests.containsKey(update.groupId)) {
      return;
    }
    final request = Object();
    _createdRequests[update.groupId] = request;

    ChatGroup? group;
    try {
      group = await _sources.api.getGroup(update.groupId);
    } on SpbError catch (e) {
      SpbLog.warn('拉取新建的 group 失败，改用事件快照占位', {
        'groupId': update.groupId,
        'error': e.toString(),
      });
    }
    if (_disposed || !identical(_createdRequests[update.groupId], request)) {
      return;
    }
    _createdRequests.remove(update.groupId);

    final resolved = group ?? _placeholderFrom(update);
    if (resolved == null) return;
    insertCreated(resolved);
  }

  void insertCreated(ChatGroup group) {
    if (!_seenIds.add(group.id)) return;
    _groups.insert(0, group);
    notifyListeners();
    unawaited(_saveCache());
  }

  /// SSE 与本地操作都通过这里撤销在途创建请求，删除最后一项也要写回空缓存。
  void applyChange(String groupId, ChatGroup? updated) {
    if (updated == null) _createdRequests.remove(groupId);
    final index = _groups.indexWhere((g) => g.id == groupId);
    if (index < 0) return;
    if (updated == null) {
      _groups.removeAt(index);
      _seenIds.remove(groupId);
    } else {
      _groups[index] = updated;
    }
    notifyListeners();
    unawaited(_saveCache());
  }

  /// 用事件快照造一条占位 [ChatGroup]；连标题都没有时返回 null。
  ///
  /// 无标题的条目在列表里就是一个空白行，用户无法辨认——不如不插。
  static ChatGroup? _placeholderFrom(GroupUpdate update) {
    final title = update.title;
    if (title == null) return null;
    final at = update.at ?? DateTime.now();
    return ChatGroup(
      id: update.groupId,
      userId: '',
      title: title,
      status: update.status ?? 'active',
      createdAt: at,
      updatedAt: at,
    );
  }

  /// 复制一个 [ChatGroup] 并覆盖若干字段。
  ///
  /// [ChatGroup] 没有 `copyWith`，而它字段不多——在此就地展开比给模型层加一个
  /// 只有本页用的 API 更收敛（加在模型层会诱导其他页面各自拼装字段）。
  static ChatGroup _copyGroup(
    ChatGroup g, {
    String? title,
    String? status,
    DateTime? updatedAt,
  }) => ChatGroup(
    id: g.id,
    userId: g.userId,
    title: title ?? g.title,
    status: status ?? g.status,
    createdAt: g.createdAt,
    updatedAt: updatedAt ?? g.updatedAt,
    goal: g.goal,
    metadata: g.metadata,
    activeSession: g.activeSession,
    currentGoal: g.currentGoal,
    archiveSnapshot: g.archiveSnapshot,
  );

  Future<void> loadMore() async {
    if (_loading || !_hasMore) return;
    final generation = _loadGeneration;
    _loading = true;
    _error = null;
    notifyListeners();

    try {
      final page = await _sources.api.listGroups(
        limit: _sources.pageSize,
        offset: _groups.length,
      );
      if (_disposed || generation != _loadGeneration) return;
      // 去重后追加：offset 分页在列表变动时会重复返回同一项。
      for (final g in page) {
        if (_seenIds.add(g.id)) _groups.add(g);
      }
      // 返回数量不足一页即认为到底。
      //
      // 不用「返回空列表」判断：服务端可能因去重后恰好全被过滤而返回空，
      // 但后面还有数据——用「原始返回条数 < pageSize」更准确。
      _hasMore = page.length >= _sources.pageSize;
      _loading = false;
      // 网络成功了，之前的「离线数据」提示必须消失（否则提示条永久残留）。
      _fromCache = false;
      _cacheFetchedAt = null;
      notifyListeners();
      unawaited(_saveCache());
    } on SpbError catch (e) {
      if (_disposed || generation != _loadGeneration) return;

      // ── 首次加载失败时回落缓存（issue #26 切片 A）──────────────
      //
      // ## 为什么只在 `_groups.isEmpty` 时回落
      //
      // 已有数据时回落会**覆盖用户刚看到的内容**：典型场景是「加载更多」失败，
      // 回落会把整页缓存塞进来、丢掉当前滚动位置与已加载的后续页。
      //
      // ## 为什么回落成功时不设 _error
      //
      // 设了会让 _buildBody 渲染整页错误页，盖掉刚拿到的缓存内容——等于白回落。
      // 改为置 _fromCache，由 UI 渲染「离线数据」提示条（见 _CacheNotice）。
      if (_groups.isEmpty) {
        final cached = await _loadCache(generation);
        if (_disposed || generation != _loadGeneration) return;
        if (cached.isNotEmpty) {
          _groups
            ..clear()
            ..addAll(cached);
          _seenIds
            ..clear()
            ..addAll(cached.map((g) => g.id));
          // 缓存里只有已拉过的部分，不能再自动加载更多（无游标可用，
          // 而且网络本来就是失败的）。
          _hasMore = false;
          _fromCache = true;
          _loading = false;
          notifyListeners();
          return;
        }
      }

      _error = e;
      _loading = false;
      notifyListeners();
    }
  }

  /// 读缓存；未启用或为空时返回空列表（失败静默，见 `GroupCacheStore`）。
  Future<List<ChatGroup>> _loadCache(int generation) async {
    final cache = _sources.cache;
    final userId = _sources.userId;
    if (cache == null || userId == null || userId.isEmpty) return const [];
    final groups = await cache.load(userId);
    final at = await cache.lastFetchedAt(userId);
    if (!_disposed && generation == _loadGeneration) _cacheFetchedAt = at;
    return groups;
  }

  /// 把当前列表写入缓存（**整表替换**语义，见 `GroupCacheStore.save`）。
  ///
  /// ## 为什么传整个 `_groups` 而不是刚拉到的那一页
  ///
  /// `save` 是整表替换（先删后插）。只传新页会把前面几页删掉——用户下次
  /// 断网就只能看到最后一页。故必须传累积后的完整列表。
  ///
  /// 缓存写失败不影响主流程（实现层已静默，见 `DriftGroupCacheStore.save`）。
  ///
  /// ## 为什么**不**跳过空列表（issue #28）
  ///
  /// 曾经这里有一道 `if (_groups.isEmpty) return;`，它是错的：
  ///
  /// 1. **删掉最后一个对话后缓存不更新**——用户下次断网重启，那个已删除的
  ///    对话仍在列表里（点进去 404）；
  /// 2. 与契约矛盾——`GroupCacheStore.save` 明确写「[groups] 为空时等价于清空
  ///    该用户缓存（合法：服务端确实一个对话都没有）」。
  ///
  /// 空列表是**合法状态**，不是「还没加载完」。真正的「还没加载完」由调用点
  /// 控制：本方法只在**网络成功**或**本地列表已变更**之后被调用，不会在加载
  /// 途中被调用（见 [loadMore] / [refresh]）。
  Future<void> _saveCache() async {
    final cache = _sources.cache;
    final userId = _sources.userId;
    if (cache == null || userId == null || userId.isEmpty) return;
    await cache.save(userId, List.of(_groups));
  }

  Future<void> refresh({bool refreshConfirmations = true}) async {
    if (refreshConfirmations) _sources.onRefreshConfirmations?.call();
    _loadGeneration++;
    _groups.clear();
    _seenIds.clear();
    _hasMore = true;
    _error = null;
    _fromCache = false;
    _cacheFetchedAt = null;
    // 允许刷新请求立即启动；旧请求的响应由 _loadGeneration 丢弃。
    _loading = false;
    notifyListeners();
    await Future.wait([loadMore(), _loadTurnSummaries()]);
  }
}
