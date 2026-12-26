import 'package:spb_core/spb_core.dart';

import 'conversation_item.dart';
import 'timeline_diagnostics.dart';

/// 只读游标与计数。正文归约另行延迟读取，以免每次裁剪都扫描时间线。
typedef TimelineMetrics = ({
  String? groupId,
  int bufferedEvents,
  int? oldestLoadedGlobalSeq,
  int? newestBufferedGlobalSeq,
  bool fromCache,
  bool sseCursorPresent,
});

class TimelineDiagnosticsTracker {
  TimelineDiagnosticsTracker({
    required this.maxBufferEvents,
    required this.metrics,
    required this.readItems,
  });
  final int maxBufferEvents;
  final TimelineMetrics Function() metrics;
  final List<ConversationItem> Function() readItems;

  /// 裁剪统计（诊断用，见 [snapshot]）。
  int _trimCount = 0;
  int _lastTrimDropped = 0;
  int _lastTrimKept = 0;
  bool _lastTrimPerTurn = false;

  /// 上一次把裁剪写进日志的时刻（节流用，见 [recordTrim]）。
  DateTime? _lastTrimLogAt;

  /// 本 group 的裁剪是否已做过一次**完整**快照（见 [recordTrim]）。
  bool _trimEpisodeStarted = false;

  /// 裁剪日志的最小间隔。
  ///
  /// 缓冲满了之后**每来一条新事件都会裁一次**，逐次 info 会在一秒内刷满 500 条
  /// 的诊断环形缓冲（AGENTS.md §6.20），把真正的异常扫掉——与 §6.48 单轮降级
  /// 路径只 warn 一次是同一教训。计数器不受节流影响，报告里永远是准的。
  static const Duration _trimLogInterval = Duration(seconds: 30);

  /// 本次聚焦期间「回放被截断 → 整段回填」的次数。
  int _replayGapRepairs = 0;

  /// 最近一次整段替换丢掉了多少条「已加载但不在这一页」的更早历史。
  ///
  /// 语义与用途见 [TimelineDiagnostics.lastReplaceDropped]：它是「中途丢了一大块
  /// 内容、滚动才回来」那条通道的唯一数字证据。
  int _lastReplaceDropped = 0;

  /// 最近一次整段替换前后的翻页下界（`current.oldestLoadedGlobalSeq`）。
  int? _lastReplaceOldestBefore;
  int? _lastReplaceOldestAfter;

  void reset() {
    _trimCount = 0;
    _lastTrimDropped = 0;
    _lastTrimKept = 0;
    _lastTrimPerTurn = false;
    _lastTrimLogAt = null;
    _trimEpisodeStarted = false;
    _replayGapRepairs = 0;
    _lastReplaceDropped = 0;
    _lastReplaceOldestBefore = null;
    _lastReplaceOldestAfter = null;
  }

  void recordGapRepair() => _replayGapRepairs++;

  void recordReplacement({
    required int replaceDropped,
    required int? replaceOldestBefore,
    required int beforeLen,
    required int pageEvents,
  }) {
    final current = metrics();
    _lastReplaceDropped = replaceDropped;
    _lastReplaceOldestBefore = replaceOldestBefore;
    _lastReplaceOldestAfter = current.oldestLoadedGlobalSeq;
    final fields = {
      'groupId': current.groupId,
      'before_events': beforeLen,
      'after_events': current.bufferedEvents,
      'page_events': pageEvents,
      'dropped_loaded_events': replaceDropped,
      'oldest_before': replaceOldestBefore,
      'oldest_after': current.oldestLoadedGlobalSeq,
      'replay_gap_repairs': _replayGapRepairs,
    };
    if (replaceDropped > 0) {
      SpbLog.warn('回放缺口修复整段替换：丢弃了已加载的更早历史（需重新翻页才取回）', fields);
    } else {
      SpbLog.info('回放缺口修复整段替换', fields);
    }
  }

  /// 记一次裁剪：先更新**不受节流影响**的计数器，再按需写日志与诊断快照。
  ///
  /// ## 为什么日志要节流、计数器不能
  ///
  /// 缓冲满了之后**每来一条新事件就裁一次**（新事件 → 超限 → 丢一条）。逐次
  /// info 会在一秒内刷满 500 条的诊断环形缓冲，把真正的异常扫掉——与
  /// `_singleTurnTrimWarned` 是同一教训。而报障时要回答的「到底裁过没有、
  /// 裁掉多少」必须**永远准**，故计数器不节流，只节流写日志。
  ///
  /// 裁剪日志从 debug 升 **info**：debug 在发布构建被过滤，等于没写
  /// （AGENTS.md §6.57 的同一纠正）。
  void recordTrim(int dropped, {required bool perTurn}) {
    final current = metrics();
    _trimCount++;
    _lastTrimDropped = dropped;
    _lastTrimKept = current.bufferedEvents;
    _lastTrimPerTurn = perTurn;

    // ① 计数与区间是 O(1) 的，**每次都**补到已有快照上：报障要回答的
    // 「到底裁过没有、裁了多少」不能靠采样。
    _patchProbeTrimStats(current);

    // ② 完整快照（正文字符数与逐轮明细）要一次归约，故只在本 group 的
    // **首次**裁剪与每 [_trimLogInterval] 采一次。
    final now = DateTime.now();
    final firstOfEpisode = !_trimEpisodeStarted;
    final last = _lastTrimLogAt;
    if (!firstOfEpisode &&
        last != null &&
        now.difference(last) < _trimLogInterval) {
      return;
    }
    _trimEpisodeStarted = true;
    _lastTrimLogAt = now;
    SpbLog.info('事件缓冲区超出上限，已丢弃最旧事件', {
      'dropped': dropped,
      'kept': current.bufferedEvents,
      'limit': maxBufferEvents,
      'per_turn': perTurn,
      'trim_count': _trimCount,
    });
    // 裁剪是「内容从客户端消失」最直接的可疑原因，故顺手落一份诊断快照：
    // 报告里能看到裁剪**之后**还剩多少正文。
    TimelineProbe.record(snapshot());
  }

  /// 把「计数与区间」补到已有快照上（**不重算归约**）。
  ///
  /// ## 为什么要判断 group
  ///
  /// 跨 group 的补丁会把上一个对话的裁剪史算到当前对话头上（`switchGroup`
  /// 会清计数，但快照是进程级的）。不同 group 就什么都不做——本 group 的
  /// 首次完整快照（和 `done`）会带上正确的累计值。
  void _patchProbeTrimStats(TimelineMetrics current) {
    final cur = TimelineProbe.latest;
    if (cur == null || cur.groupId != current.groupId) return;
    TimelineProbe.record(
      cur.withTrimStats(
        bufferedEvents: current.bufferedEvents,
        trimCount: _trimCount,
        lastTrimDropped: _lastTrimDropped,
        lastTrimKept: _lastTrimKept,
        lastTrimPerTurn: _lastTrimPerTurn,
        oldestLoadedGlobalSeq: current.oldestLoadedGlobalSeq,
        newestBufferedGlobalSeq: current.newestBufferedGlobalSeq,
        replayGapRepairs: _replayGapRepairs,
        sseCursorPresent: current.sseCursorPresent,
        fromCache: current.fromCache,
      ),
    );
  }

  /// 当前时间线的「数据面」快照（见 [TimelineDiagnostics]）。
  ///
  /// ## 成本与调用点（重要）
  ///
  /// 它需要**一次归约**（若缓存已失效）+ 一遍 O(items) 统计。故只在低频节点
  /// 调用：一轮结束、裁剪、回填、回放修复。**不要**放进每帧/每条事件的路径。
  ///
  /// ## 它解决的判据
  ///
  /// 用户报「回复大块内容消失」时，先看这里的 `assistant_chars` 与 `trim_count`：
  ///
  /// | 快照 | 结论 |
  /// |---|---|
  /// | 字符数正常、搜索也能命中 | **渲染层**（§6.51 那一类），数据没丢 |
  /// | 字符数本身就少 / `assistant_chars` 比记忆中少 | **数据层**：裁剪或回放截断 |
  /// | `trim_count > 0` 且丢的轮次对得上 | 就是 2000 上限裁的（§6.48），不是新缺陷 |
  TimelineDiagnostics snapshot() {
    final current = metrics();
    final items = readItems();
    var assistantChars = 0;
    final byTurn = <String, List<int>>{};
    final streaming = <String>{};
    for (final item in items) {
      if (item is! AssistantMessageItem) continue;
      final len = item.text.length;
      assistantChars += len;
      if (item.isStreaming) streaming.add(item.turnId);
      // [字符数, 段数]
      final acc = byTurn.putIfAbsent(item.turnId, () => <int>[0, 0]);
      acc[0] += len;
      acc[1] += 1;
    }
    final turns =
        byTurn.entries
            .map(
              (e) => TurnTextStat(
                turnId: e.key,
                chars: e.value[0],
                items: e.value[1],
                isStreaming: streaming.contains(e.key),
              ),
            )
            .toList()
          ..sort((a, b) => b.chars.compareTo(a.chars));

    return TimelineDiagnostics(
      groupId: current.groupId,
      bufferedEvents: current.bufferedEvents,
      maxBufferEvents: maxBufferEvents,
      itemCount: items.length,
      assistantChars: assistantChars,
      turns: turns,
      oldestLoadedGlobalSeq: current.oldestLoadedGlobalSeq,
      newestBufferedGlobalSeq: current.newestBufferedGlobalSeq,
      trimCount: _trimCount,
      lastTrimDropped: _lastTrimDropped,
      lastTrimKept: _lastTrimKept,
      lastTrimPerTurn: _lastTrimPerTurn,
      fromCache: current.fromCache,
      replayGapRepairs: _replayGapRepairs,
      sseCursorPresent: current.sseCursorPresent,
      lastReplaceDropped: _lastReplaceDropped,
      lastReplaceOldestBefore: _lastReplaceOldestBefore,
      lastReplaceOldestAfter: _lastReplaceOldestAfter,
    );
  }

  /// 把快照写进日志环形缓冲与 [TimelineProbe]（导出诊断报告读的就是它）。
  void logDigest(String reason) {
    final d = snapshot();
    TimelineProbe.record(d);
    SpbLog.info('时间线数据面快照', {'reason': reason, ...d.toLogFields()});
  }
}
