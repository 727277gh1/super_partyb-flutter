import 'dart:async';

import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

/// 用量从服务端基线累加。按轮裁剪的时间线缓冲区不能作为账单真源。
class GroupUsageTracker {
  GroupUsageTracker(this._fetch);

  final Future<GroupUsageSummary> Function(String) _fetch;
  final _changes = StreamController<GroupUsageSummary?>.broadcast();
  Stream<GroupUsageSummary?> get changes => _changes.stream;
  GroupUsageSummary? _summary;
  GroupUsageSummary? get snapshot => _summary;
  String? _groupId;
  int _generation = 0;

  void focus(String? groupId) {
    _generation++;
    _groupId = groupId;
    _publish(null);
    unawaited(refresh());
  }

  /// 首屏、主动刷新、重连共用对账逻辑。失败时保留本次聚焦以来的读数。
  Future<void> refresh() async {
    final groupId = _groupId;
    if (groupId == null || groupId.isEmpty || _changes.isClosed) return;
    final generation = _generation;
    try {
      final summary = await _fetch(groupId);
      // A → B → A 时，即使 groupId 相同，首次 A 的结果也已经过期。
      if (generation != _generation) return;
      _publish(summary);
    } catch (e) {
      SpbLog.debug('group 用量汇总拉取失败（静默降级为不显示）', {
        'group': groupId,
        'error': e.toString(),
      });
    }
  }

  /// 收到一条 `token_usage` 事件：把本轮账加到本地总量上。
  ///
  /// ## 基线未就绪时跳过（不是「先攒着」）
  ///
  /// 基线（[_summary]）为 null 有两种情形：刚切 group、基线请求在飞。
  /// 此时若先累加再叠加晚到的基线，会**双重计数**（基线快照通常已包含这条事件）。
  /// 故跳过——基线落地后自会包含它。代价是「基线快照早于事件」时会少算一轮，
  /// 下次拉取即纠正：偏好「少算」而非「多算」（与 webapp `if (!cur) return prev`
  /// 同一取舍）。
  void applyIncrement(ChatEvent event) {
    final current = _summary;
    if (current == null) {
      SpbLog.debug('token_usage 到达时用量基线未就绪，跳过本地增量', {
        'group': event.groupId,
        'turn': event.turnId,
      });
      return;
    }
    _publish(
      current.incrementedByEvent(
        event.payload ?? const <String, dynamic>{},
        // 时间在**事件行**上（payload 不带），与服务端 `MIN/MAX(created_at)` 同源。
        occurredAt: event.createdAt.toIso8601String(),
      ),
    );
  }

  void _publish(GroupUsageSummary? value) {
    if (_changes.isClosed) return;
    _summary = value;
    _changes.add(value);
  }

  Future<void> dispose() async {
    _generation++;
    await _changes.close();
  }
}
