import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';

/// 每个聊天宿主独立持有一份，订阅用户级 controller，但不拥有它的 SSE 连接。
/// ConversationPage 仍按自己需要的频道独立订阅。
class ChatHostSession {
  ChatHostSession({
    required this.onChanged,
    required this.onConfirmationsChanged,
    required this.onGoalUpdate,
    required this.onGroupUpdate,
    this.onActivityChanged,
    this.includeGateDecisions = false,
  });

  final VoidCallback onChanged;
  final VoidCallback onConfirmationsChanged;
  final ValueChanged<GoalUpdate> onGoalUpdate;
  final ValueChanged<GroupUpdate> onGroupUpdate;
  final VoidCallback? onActivityChanged;
  final bool includeGateDecisions;

  final _subscriptions = <StreamSubscription<Object?>>[];
  ChatStreamController? _controller;
  (String, String)? _focused;
  bool _started = false;
  bool _disposed = false;

  List<ConversationItem> _items = const [];
  List<ConversationItem> get items => _items;
  List<GateDecision> _gateDecisions = const [];
  List<GateDecision> get gateDecisions => _gateDecisions;
  Map<String, TurnActivitySnapshot> _activities = const {};
  Map<String, TurnActivitySnapshot> get activities => _activities;
  ContextUsage? _contextUsage;
  ContextUsage? get contextUsage => _contextUsage;
  GroupUsageSummary? _usageSummary;
  GroupUsageSummary? get usageSummary => _usageSummary;
  ExecutionStatus? _executionStatus;
  ExecutionStatus? get executionStatus => _executionStatus;
  DispatchStageProgress? _dispatchProgress;
  DispatchStageProgress? get dispatchProgress => _dispatchProgress;
  TtsStatus? _ttsStatus;
  TtsStatus? get ttsStatus => _ttsStatus;
  Set<String> _staleTurnIds = const {};
  Set<String> get staleTurnIds => _staleTurnIds;

  Set<String> _seenFileItemIds = {};
  Set<String>? _seenConfirmationIds;
  int _deliverablesReloadToken = 0;
  int get deliverablesReloadToken => _deliverablesReloadToken;

  void refreshDeliverables() {
    if (_disposed) return;
    _deliverablesReloadToken++;
    onChanged();
  }

  /// 同一个用户切换 group 时复用订阅和连接，避免重复 start 清空游标。
  Future<void> focus(
    ChatStreamController controller, {
    required String userId,
    required String groupId,
  }) async {
    if (_disposed) return;
    final key = (userId, groupId);
    final changed =
        !identical(_controller, controller) || _focused?.$1 != userId;
    if (!changed && _focused == key) return;
    _focused = key;
    _seenFileItemIds = {};
    _seenConfirmationIds = null;
    if (changed) {
      _unsubscribe();
      _controller = controller;
      _started = false;
      _subscribe(controller);
    }
    if (_started || controller.isConnected) {
      await controller.switchGroup(groupId);
    } else {
      await controller.start(groupId: groupId);
    }
    if (identical(_controller, controller)) _started = true;
  }

  void _subscribe(ChatStreamController source) {
    // 先订阅再读取快照，覆盖挂载前已到达的事件。移动弹层只跟随活动相关的频道。
    void watch<T>(
      Stream<T> stream,
      T Function() snapshot,
      ValueChanged<T> store, {
      bool activity = false,
    }) {
      void update(T value) {
        if (_disposed || !identical(source, _controller)) return;
        store(value);
        onChanged();
        if (activity) onActivityChanged?.call();
      }

      _subscriptions.add(stream.listen(update));
      update(snapshot());
    }

    watch(source.items, () => source.snapshot, _acceptItems, activity: true);
    if (includeGateDecisions) {
      watch(
        source.gateDecisions,
        () => source.gateDecisionsSnapshot,
        (v) => _gateDecisions = v,
      );
    }
    watch(
      source.activities,
      () => source.activitiesSnapshot,
      (v) => _activities = v,
      activity: true,
    );
    watch(
      source.contextUsage,
      () => source.contextUsageSnapshot,
      (v) => _contextUsage = v,
    );
    watch(
      source.usageSummary,
      () => source.usageSummarySnapshot,
      (v) => _usageSummary = v,
    );
    watch(
      source.executionStatus,
      () => source.executionStatusSnapshot,
      (v) => _executionStatus = v,
      activity: true,
    );
    watch(
      source.dispatchProgress,
      () => source.dispatchProgressSnapshot,
      (v) => _dispatchProgress = v,
    );
    watch(
      source.ttsStatus,
      () => source.ttsStatusSnapshot,
      (v) => _ttsStatus = v,
    );
    watch(
      source.staleTurnIds,
      () => source.staleTurnIdsSnapshot,
      (v) => _staleTurnIds = v,
      activity: true,
    );
    _subscriptions.add(source.goalUpdates.listen(onGoalUpdate));
    _subscriptions.add(source.groupUpdates.listen(onGroupUpdate));
  }

  void _acceptItems(List<ConversationItem> items) {
    _items = items;
    final files = <String>{};
    final confirmations = <String>{};
    for (final item in items) {
      if (item is AgentFileItem && !item.isDeleted) {
        final id = item.ufsFileId;
        if (id != null && id.isNotEmpty) files.add(id);
      }
      if (item is ConfirmationItem) {
        confirmations.add('${item.confirmationId}:${item.resolved}');
      }
    }
    // 首次建基线不重复拉取。只有出现此前没见过的文件才刷新交付物。
    if (_seenFileItemIds.isNotEmpty && !_seenFileItemIds.containsAll(files)) {
      _deliverablesReloadToken++;
    }
    _seenFileItemIds = files;
    final previous = _seenConfirmationIds;
    _seenConfirmationIds = confirmations;
    if (previous != null && !setEquals(previous, confirmations)) {
      onConfirmationsChanged();
    }
  }

  void _unsubscribe() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    _controller = null;
  }

  void dispose() {
    _disposed = true;
    _unsubscribe();
  }
}
