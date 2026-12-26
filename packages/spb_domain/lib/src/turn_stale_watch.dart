import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'event_reducer.dart';

/// 按 turn 追踪最后一次实时活动。超时只提示 UI，不写入时间线或改变终态。
class TurnStaleWatch {
  TurnStaleWatch({
    required ChatApi api,
    required ReductionResult Function() readReduction,
    Duration? timeoutOverride,
  }) : _api = api,
       _readReduction = readReduction,
       _override = timeoutOverride,
       _timeout = timeoutOverride;

  final ChatApi _api;
  final ReductionResult Function() _readReduction;
  final Duration? _override;
  final _staleTimers = <String, Timer>{};
  final _staleTurnIds = <String>{};
  final _changes = StreamController<Set<String>>.broadcast();
  int _generation = 0;
  Duration? _timeout;
  Future<void> _resolved = Future.value();

  Stream<Set<String>> get changes => _changes.stream;
  Set<String> get snapshot => Set.unmodifiable(_staleTurnIds);
  Duration? get timeout => _timeout;
  Future<void> get resolved => _resolved;

  /// 与超时阈值同一次请求下发。切组期间保留上次值，避免过期卡片暂时可点。
  Duration? attributionFeedbackTTL;

  void reset() {
    _generation++;
    _cancelTimers();
    if (_staleTurnIds.isNotEmpty) {
      _staleTurnIds.clear();
      _changes.add(snapshot);
    }
    // 首屏不等待 HTTP。阈值明确前不启动计时，避免提前判定。
    _timeout = _override;
    if (_override == null) _resolved = _resolve(_generation);
  }

  Future<void> _resolve(int generation) async {
    try {
      final runtime = await _api.turnRuntime();
      if (generation != _generation) return;
      _timeout = runtime.effectiveClientTurnTimeout;
      attributionFeedbackTTL = runtime.attributionFeedbackTTL;
    } catch (_) {
      if (generation != _generation) return;
      SpbLog.warn('turn 运行时参数拉取失败，使用兜底阈值');
      _timeout = TurnRuntime.fallback;
    }
    sync();
  }

  /// 仅接收通过 group 过滤的业务帧，包括不产生对话项的 turn_activity。
  /// 到帧时立即取消旧计时器，避免它在合并归约前触发。同批多帧只需重建一次。
  void noteActivity(String turnId) {
    if (turnId.isEmpty || _changes.isClosed) return;
    _staleTimers.remove(turnId)?.cancel();
    if (_staleTurnIds.remove(turnId)) _changes.add(snapshot);
  }

  /// 首屏只有落库帧，流式标记不足以覆盖仍在准备或执行的最后一轮。
  /// 启动计时与到期复核使用同一份判据。
  Set<String> _watchable() {
    final reduction = _readReduction();
    final ids = EventReducer.inFlightTurnIds(reduction.items);
    final last = EventReducer.lastRunningTurnId(
      reduction.items,
      terminalTurnIds: reduction.terminalTurnIds,
    );
    if (last.isNotEmpty) ids.add(last);
    return ids;
  }

  /// 合并归约后只补齐缺少的计时器。翻页、回显和其他轮次都不改变已有期限。
  void sync() {
    final timeout = _timeout;
    if (timeout == null || _changes.isClosed) return;
    final active = _watchable();
    for (final id in _staleTimers.keys.toList()) {
      if (!active.contains(id)) _staleTimers.remove(id)?.cancel();
    }
    final previous = _staleTurnIds.length;
    _staleTurnIds.retainAll(active);
    if (previous != _staleTurnIds.length) _changes.add(snapshot);
    for (final id in active) {
      if (_staleTurnIds.contains(id)) continue;
      _staleTimers[id] ??= Timer(timeout, () => _markTurnStale(id));
    }
  }

  void _markTurnStale(String id) {
    _staleTimers.remove(id);
    if (_changes.isClosed || !_watchable().contains(id)) return;
    if (_staleTurnIds.add(id)) _changes.add(snapshot);
  }

  void _cancelTimers() {
    for (final timer in _staleTimers.values) {
      timer.cancel();
    }
    _staleTimers.clear();
  }

  Future<void> dispose() {
    _generation++;
    _cancelTimers();
    return _changes.close();
  }
}
