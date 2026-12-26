import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'timeline_cache.dart';
import 'timeline_diagnostics.dart';
import 'timeline_diagnostics_tracker.dart';

/// 首屏、缓存回落、向前翻页和重连补页共用同一个聚焦代次与历史边界。
/// 实时帧仍由聊天流写入同一缓冲，每次异步返回后按当前内容合并。
class TimelineHistory {
  TimelineHistory({
    required ChatApi api,
    required this.userId,
    required TimelineCacheStore? cache,
    required List<ChatEvent> buffer,
    required TimelineDiagnosticsTracker diagnostics,
    required this.maxBufferEvents,
    required this.replayGapProbeDelay,
    required this.onChanged,
    required this.onError,
  }) : _api = api,
       _timelineCache = cache,
       _buffer = buffer,
       _diagnostics = diagnostics;

  final ChatApi _api;
  final String userId;
  final TimelineCacheStore? _timelineCache;
  final List<ChatEvent> _buffer;
  final TimelineDiagnosticsTracker _diagnostics;
  final int maxBufferEvents;
  final Duration replayGapProbeDelay;
  final void Function() onChanged;
  final void Function(SpbError) onError;

  String? _groupId;
  bool _disposed = false;
  int _backfillToken = 0;
  int? _loadingOlderToken;
  Timer? _gapProbeTimer;
  int _gapProbeAttempts = 0;
  int _gapProbeGeneration = 0;

  // 翻页取曾加载的最小正 globalSeq。若跟着裁剪抬高，会反复拉取刚裁掉的页。
  int? _oldestLoadedGlobalSeq;
  int? _maxBufferedGlobalSeq;
  int? get oldest => _oldestLoadedGlobalSeq;
  int? get newest => _maxBufferedGlobalSeq;
  bool _fromCache = false;
  final _fromCacheController = StreamController<bool>.broadcast();
  bool get fromCache => _fromCache;
  Stream<bool> get cacheChanges => _fromCacheController.stream;

  /// 全局模式只重置状态，无需等待历史就可以订阅 SSE。
  Future<void>? focus(String? groupId) {
    _groupId = groupId;
    _backfillToken++;
    _gapProbeTimer?.cancel();
    _gapProbeTimer = null;
    _gapProbeAttempts = 0;
    _oldestLoadedGlobalSeq = null;
    _maxBufferedGlobalSeq = null;
    _setFromCache(false);
    return groupId == null ? null : _backfill(groupId);
  }

  Future<void> dispose() {
    _disposed = true;
    _gapProbeTimer?.cancel();
    return _fromCacheController.close();
  }

  static int _bySeq(ChatEvent a, ChatEvent b) =>
      (a.globalSeq ?? 0).compareTo(b.globalSeq ?? 0);

  List<ChatEvent> _unseen(Iterable<ChatEvent> events) {
    final known = _buffer.map((event) => event.eventId).toSet();
    // 缺失 ID 的事件不能据此判为同一条。只按非空持久 ID 去重。
    return events
        .where((event) => event.eventId.isEmpty || known.add(event.eventId))
        .toList();
  }

  void noteEvent(ChatEvent event) {
    final seq = event.globalSeq;
    if (seq != null && seq > (_maxBufferedGlobalSeq ?? 0)) {
      _maxBufferedGlobalSeq = seq;
    }
  }

  void _applyPage(List<ChatEvent> events) {
    for (final event in events) {
      noteEvent(event);
    }
    // 先使归约失效并裁剪，再读取诊断快照，避免读到前一页的正文。
    onChanged();
  }

  Future<void> _backfill(String groupId) async {
    final token = _backfillToken;
    final List<ChatEvent> events;
    try {
      final page = await _api.groupTimeline(groupId, limit: 200);
      if (_disposed || token != _backfillToken) return;
      events = page.items.toList()..sort(_bySeq);
    } catch (e) {
      if (_disposed || token != _backfillToken) return;
      SpbLog.warn('对话历史回填失败，仅依赖实时流', {'error': e.toString()});
      if (e is SpbError) onError(e);
      await _fallbackToCache(groupId, token);
      return;
    }
    // 首屏期间到达的 SSE 已推进游标，必须保留。历史边界以 HTTP 页为准。
    _buffer.insertAll(0, _unseen(events));
    _buffer.sort(_bySeq);
    _oldestLoadedGlobalSeq = _minGlobalSeqOf(events);
    _applyPage(events);
    SpbLog.info('对话历史回填完成', {'groupId': groupId, 'count': events.length});
    TimelineProbe.record(_diagnostics.snapshot());
    unawaited(_saveTimelineCache(groupId, events));
    _setFromCache(false);
  }

  Future<void> _fallbackToCache(String groupId, int token) async {
    final cache = _timelineCache;
    if (cache == null || _buffer.isNotEmpty) return;
    final cached = await cache.load(
      groupId,
      userId: userId,
      limit: maxBufferEvents,
    );
    // 本地读取期间同样可能切组或收到 SSE，不能混入旧快照。
    if (_disposed ||
        token != _backfillToken ||
        _buffer.isNotEmpty ||
        cached.isEmpty) {
      return;
    }
    _buffer.addAll(cached);
    _buffer.sort(_bySeq);
    _oldestLoadedGlobalSeq = _minGlobalSeqOf(cached);
    _applyPage(cached);
    _setFromCache(true);
    SpbLog.info('对话历史回填失败，已用本地缓存渲染', {
      'groupId': groupId,
      'count': cached.length,
    });
  }

  void _setFromCache(bool value) {
    if (_fromCache == value) return;
    _fromCache = value;
    if (!_fromCacheController.isClosed) _fromCacheController.add(value);
  }

  /// 把落库事件写进缓存（旁路，失败静默）。
  Future<void> _saveTimelineCache(
    String groupId,
    List<ChatEvent> events,
  ) async {
    final cache = _timelineCache;
    if (cache == null || events.isEmpty) return;
    // 过滤由实现层做（`isCacheableEvent`），这里不重复。
    await cache.save(groupId, events, userId: userId);
  }

  /// 相同代次只允许一次翻页。并发调用返回 true，避免页面误判已到最早。
  Future<bool> loadOlder({int limit = 50}) async {
    final groupId = _groupId;
    if (groupId == null || _disposed) return false;
    if (_loadingOlderToken == _backfillToken) return true;

    final cursor = _oldestLoadedGlobalSeq;
    if (cursor == null) return false;

    final token = _backfillToken;
    _loadingOlderToken = token;
    try {
      final page = await _api.groupTimeline(
        groupId,
        limit: limit,
        beforeGlobalSeq: cursor.toString(),
      );
      // 与回填使用同一代际，即使切走又切回同 group，旧页也不能混进新快照。
      if (_disposed || token != _backfillToken) return false;
      // 重连补拉可能已推进边界，或因窗口超限重置边界。旧页不能插入
      // 新区间，也不能用空页或全重复页判定已经到顶。
      if (cursor != _oldestLoadedGlobalSeq) return true;
      final fresh = _unseen(page.items)..sort(_bySeq);
      if (fresh.isEmpty) return false;
      _buffer.insertAll(0, fresh);
      _extendBoundary(_minGlobalSeqOf(fresh));
      _applyPage(fresh);
      SpbLog.info('加载更早历史完成', {
        'groupId': groupId,
        'cursor': cursor,
        'count': fresh.length,
      });
      unawaited(_saveTimelineCache(groupId, fresh));
      _setFromCache(false);
      return page.items.length >= limit;
    } catch (e) {
      if (_disposed || token != _backfillToken) return false;
      if (cursor != _oldestLoadedGlobalSeq) return true;
      SpbLog.warn('加载更早历史失败', {'error': e.toString()});
      if (e is SpbError) onError(e);
      return false;
    } finally {
      if (_loadingOlderToken == token) _loadingOlderToken = null;
    }
  }

  void _extendBoundary(int? oldest) {
    final previous = _oldestLoadedGlobalSeq;
    if (oldest != null && (previous == null || oldest < previous)) {
      _oldestLoadedGlobalSeq = oldest;
    }
  }

  /// 一组事件中最小的**落库** globalSeq；无有效值返回 null。
  ///
  /// 跳过 `null` 与 `<= 0`：前者是本地乐观回显，后者是 transient 事件
  /// （不落库，服务端从不给它分配 global_seq）。
  static int? _minGlobalSeqOf(Iterable<ChatEvent> events) {
    int? min;
    for (final e in events) {
      final g = e.globalSeq;
      if (g == null || g <= 0) continue;
      if (min == null || g < min) min = g;
    }
    return min;
  }

  /// 带游标重连后给回放留出时间。新一轮排期立即撤销旧探测的重试资格。
  void scheduleReplayGapProbe(String? cursor) {
    if (_disposed || _groupId == null || cursor == null || cursor.isEmpty) {
      return;
    }
    _gapProbeGeneration++;
    _gapProbeAttempts = 0;
    _gapProbeTimer?.cancel();
    _gapProbeTimer = Timer(
      replayGapProbeDelay,
      () => unawaited(_probeReplayGap()),
    );
  }

  /// 最大 globalSeq 只能证明最新帧到达，不能证明中间没有缺页。
  /// 从最新页回溯到本次请求前的历史边界，再按 ID 合并，保留实时增量。
  Future<void> _probeReplayGap() async {
    final groupId = _groupId;
    if (_disposed || groupId == null) return;
    final token = _backfillToken;
    final generation = _gapProbeGeneration;
    bool stale() =>
        _disposed ||
        token != _backfillToken ||
        generation != _gapProbeGeneration;
    final boundary = _minGlobalSeqOf(_buffer);
    final events = <ChatEvent>[];
    int? cursor;
    try {
      while (true) {
        final page = await _api.groupTimeline(
          groupId,
          limit: 200,
          beforeGlobalSeq: cursor?.toString(),
        );
        if (stale()) {
          return;
        }
        final oldest = _minGlobalSeqOf(page.items);
        if (page.items.isEmpty) break;
        if (oldest == null || (cursor != null && oldest >= cursor)) {
          throw StateError('历史分页游标未前进');
        }
        events.addAll(page.items);
        cursor = oldest;
        if (boundary == null ||
            oldest <= boundary ||
            events.length >= maxBufferEvents) {
          break;
        }
      }
      if (stale()) {
        return;
      }
      final fresh = _unseen(events);
      // 超出内存窗口时只保留连续的最新区间，翻页入口从此区间继续向前。
      if (boundary != null && cursor != null && cursor > boundary) {
        _buffer.removeWhere(
          (e) => (e.globalSeq ?? 0) > 0 && e.globalSeq! < cursor!,
        );
        _oldestLoadedGlobalSeq = cursor;
      }
      // HTTP 回填后到达的 SSE 重放也可能已重复落入 buffer，一并按持久 ID 收敛。
      final seen = <String>{};
      _buffer.removeWhere(
        (e) => !e.transient && e.eventId.isNotEmpty && !seen.add(e.eventId),
      );
      _buffer.addAll(fresh);
      _buffer.sort(_bySeq);
      _extendBoundary(cursor);
      _applyPage(events);
      if (fresh.isNotEmpty) _diagnostics.recordGapRepair();
      _gapProbeAttempts = 0;
      unawaited(_saveTimelineCache(groupId, events));
      _setFromCache(false);
    } on Object catch (e) {
      if (stale()) {
        return;
      }
      SpbLog.debug('重连历史补拉失败，稍后重试', {'error': e.toString()});
      // 补拉失败不能依赖下一次重连，否则中间缺页会永久留在当前会话。
      _gapProbeAttempts++;
      _gapProbeTimer?.cancel();
      _gapProbeTimer = Timer(
        Duration(seconds: _gapProbeAttempts.clamp(1, 6) * 5),
        () => unawaited(_probeReplayGap()),
      );
    }
  }
}
