import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderBox, ScrollDirection;

import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';

import 'perf_probe.dart';
import 'row_locate_registry.dart';
import 'timeline_extent_cache.dart';
import 'turn_list_sheet.dart';

/// 对话时间线视口：滚动、锚点、分页、轮次导航与展示行缓存。
class ConversationTimelineController {
  ConversationTimelineController({
    required VoidCallback onChangedCallback,
    required BuildContext Function() contextProvider,
    required Future<bool> Function()? Function() loadOlderProvider,
    required void Function(TurnAnchorOutcome)? Function()
    anchorResolvedProvider,
    required String? Function() anchorTurnIdProvider,
    required int Function() anchorBackfillPagesProvider,
    required void Function(String) showMessageCallback,
    List<ConversationItem> initialItems = const [],
  }) : _onChanged = onChangedCallback,
       _contextOf = contextProvider,
       _loadOlderOf = loadOlderProvider,
       _anchorResolvedOf = anchorResolvedProvider,
       _anchorTurnIdOf = anchorTurnIdProvider,
       _anchorBackfillPagesOf = anchorBackfillPagesProvider,
       _showMessage = showMessageCallback,
       _items = initialItems {
    _scrollController.addListener(_onScroll);
    _anchorBackfillBudget = anchorBackfillPagesProvider();
  }

  final VoidCallback _onChanged;
  final BuildContext Function() _contextOf;
  final Future<bool> Function()? Function() _loadOlderOf;
  final void Function(TurnAnchorOutcome)? Function() _anchorResolvedOf;
  final String? Function() _anchorTurnIdOf;
  final int Function() _anchorBackfillPagesOf;
  final void Function(String) _showMessage;

  bool _disposed = false;
  bool get _alive => !_disposed;

  final _scrollController = ScrollController();
  List<ConversationItem> _items;

  void _notify() {
    if (!_disposed) _onChanged();
  }

  void _update(VoidCallback fn) {
    fn();
    _notify();
  }

  void setSnapshotItems(List<ConversationItem> items) {
    _items = items;
  }

  void start() {
    _maybeResolveAnchor();
    _scheduleActiveProbe();
  }

  void resetForConversation() {
    _reachedOldest = false;
    _loadingOlder = false;
    _historyGeneration++;
    _timelineCenterId = null;
    _timelineOrigin = SpbSpacing.pagePadding.top;
    _anchoredTurnId = null;
    _anchorHandled = null;
    _anchorPending = null;
    _anchorNoticeFor = null;
    _anchorStickyNotice = false;
    _anchorBackfillBudget = _anchorBackfillPagesOf();
    _anchorBackfillUsed = false;
    _following = true;
    _unreadAnchorId = null;
    _unreadDividerId = null;
    _unreadIds.clear();
    _rowExtents.clear();
    _lastRowsItems = null;
  }

  void handleAnchorConfigChanged() {
    _anchorBackfillBudget = _anchorBackfillPagesOf();
    _anchorBackfillUsed = false;
    if (_anchorStickyNotice) {
      _update(() => _anchorStickyNotice = false);
    }
    _maybeResolveAnchor();
  }

  int centerIndex(List<TimelineDisplayRow> rows) {
    var centerIndex = _itemRowIndices[_timelineCenterId] ?? -1;
    if (centerIndex < 0) {
      centerIndex = 0;
      _timelineCenterId = locateIdsOf(rows.first).first;
      _timelineOrigin = SpbSpacing.pagePadding.top;
    }
    return centerIndex;
  }

  List<TimelineDisplayRow> displayRows() => _displayRows();
  List<TurnRailEntry> railEntries() => _railEntries();
  Map<Key, int> get rowIndices => _rowIndices;
  TimelineExtentCache get extents => _rowExtents;
  RowLocateRegistry get rowKeys => _rowKeys;
  GlobalKey get areaKey => _timelineAreaKey;
  Key get centerKey => _timelineCenterKey;
  ScrollController get scrollController => _scrollController;
  double anchorFraction(double maxHeight) =>
      (_timelineOrigin / maxHeight).clamp(0.0, 1.0);
  String? get centerItemId => _timelineCenterId;

  /// 中心行高度发生已知变化时补偿原点，避免其下方内容跳动。
  void shiftTimelineOrigin(double delta) {
    _timelineOrigin += delta;
  }

  Set<String> get keepAliveIds => _keepAliveIds;
  bool get reachedOldest => _reachedOldest;
  String? get anchoredTurnId => _anchoredTurnId;
  bool get anchorStickyNotice => _anchorStickyNotice;
  String? get activeTurnId => _activeTurnId;
  bool get following => _following;

  /// 用户上翻期间新到达的第一条消息 id（用于插入「以下为新消息」分界）。
  String? get unreadAnchorId => _unreadAnchorId;

  /// 最近一次上翻期间新消息分界 id；回到最新后仍保留，供回看定位。
  String? get unreadDividerId => _unreadDividerId;

  /// 用户上翻期间新到达的消息条数。
  int get unreadCount => _unreadIds.length;

  bool get hasUnread => _unreadAnchorId != null;

  void onUserScrollForward(double extentBefore) {
    _following = false;
    if (extentBefore <= _loadOlderThreshold) {
      unawaited(_maybeLoadOlder());
    }
  }

  void onScrollMetricsChanged() {
    if (_following) _scheduleFollowBottom();
  }

  void updateLayout((double, TextScaler, TextTheme, TextDirection) layout) {
    _rowExtents.updateLayout(layout);
  }

  Future<void> jumpToTurn(String turnId) => _jumpToTurn(turnId);
  Future<void> openTurnList() => _openTurnList();
  Future<void> scrollToItem(String itemId) => _scrollToItem(itemId);
  void backToLatest() => _backToLatest();

  void dispose() {
    _disposed = true;
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
  }

  /// 气泡常驻（keep-alive）的长度阈值：正文短于该值时**不**常驻。
  ///
  /// ## 为什么需要阈值
  ///
  /// Markdown 解析成本几乎全在「段数 × 每段长度」上。实测（本机 2026-10，
  /// debug）4 段 580 字符冷重建 68.0 ms，而一条 50 字符的短回复不到 1 ms
  /// ——不值得为它保留整棵子树的内存。
  ///
  /// 400 字符大致是「需要滚动才能看全」的分界，也是实测里冷重建开始明显
  /// （>10 ms）的量级。与 [_keepAliveWindow] 一起构成**有界**策略。
  static const int _keepAliveMinChars = 400;

  /// 常驻气泡的数量上限（从时间线尾部倒数的最近若干个）。
  ///
  /// ## 为什么必须有上限
  ///
  /// keep-alive 桶中的子项不参与每帧布局/绘制，但仍保留 Element、
  /// RenderObject 与解析缓存，不能让常驻内存随全部历史增长。
  ///
  /// ## 为什么取「最近的」而不是「最长的」
  ///
  /// 用户的实际动作是「往下读 → 往回翻一点」。刚看过的几条最可能马上再被
  /// 看到；而「最长的几条」可能早就滚到几千行以外，常驻它们只是白付布局
  /// 成本。
  static const int _keepAliveWindow = 12;

  /// 本次 build 该常驻的气泡 `item.id` 集合（见 [_computeKeepAliveIds]）。
  ///
  /// 存字段而不是作为 [_buildItem] 的参数：后者要改 [_buildItem] 的签名
  /// 并穿到 [_buildTimeline] 的 `itemBuilder`，而 `itemBuilder` 本来就能
  /// 读 State。
  Set<String> _keepAliveIds = const {};

  /// 算出「该常驻」的气泡 id 集合（有界：最多 [_keepAliveWindow] 个）。
  ///
  /// 判据只有两个：
  ///
  /// 1. 是 [AssistantMessageItem]（只有它含 Markdown 解析缓存）；
  /// 2. `text.length >= _keepAliveMinChars`（短的解析得快，不值得付常驻成本）。
  ///
  /// 从**尾部**倒扫：刚看过的几条最可能马上再被看到。凑满窗口即停。
  ///
  /// ## 为什么不看「是否在视口内」
  ///
  /// 在视口内的项本来就不会被 dispose（`cacheExtent` 内），不需要 keep-alive。
  /// 常驻的意义恰在于「滚出去之后不丢」——故这 12 个名额应当给**即将滚出去**
  /// 的那一段，而尾部倒扫恰好就是它。
  static Set<String> _computeKeepAliveIds(List<ConversationItem> items) {
    final ids = <String>{};
    for (var i = items.length - 1; i >= 0; i--) {
      if (ids.length >= _keepAliveWindow) break;
      final item = items[i];
      if (item is! AssistantMessageItem) continue;
      if (item.text.length < _keepAliveMinChars) continue;
      ids.add(item.id);
    }
    return ids;
  }

  /// 时间线上每个展示行的 `GlobalKey`，供搜索命中后滚动定位。
  ///
  /// 注册 + 回收的规则见 [RowLocateRegistry]（issue #39：此前只 `putIfAbsent`
  /// 从不回收，跨 group 切换持续累积）。
  ///
  /// ⚠️ 同一行内多个 `item.id`（批量卡）只是**别名**，不共享键实例——
  /// 共享会让「同一段文件被拆成多行」时多行撞同一个 `GlobalKey`，
  /// 后出现的行渲染为空白（见该类的类文档）。
  final _rowKeys = RowLocateRegistry();
  final _rowExtents = TimelineExtentCache();

  /// 是否已到最早一条历史（[ConversationPage.onLoadOlder] 返回过 false）。
  ///
  /// 一旦为 true 就不再触发，避免在顶部反复发空请求。
  bool _reachedOldest = false;

  /// 正在加载更早的历史（防止滚动过程中并发发多次请求）。
  bool _loadingOlder = false;

  // 异步分页属于发起时的对话，旧请求完成不能覆盖新对话的终止/并发状态。
  int _historyGeneration = 0;

  // 两个 Sliver 以首个展示行作为固定分界；旧历史向上生长，已有内容坐标不变。
  String? _timelineCenterId;
  double _timelineOrigin = SpbSpacing.pagePadding.top;
  static const _timelineCenterKey = ValueKey('timeline-center');

  /// 顶部触发阈值（像素）。
  ///
  /// 不用 0：快速滑动可能一瞬间就到顶部，留一点余量
  /// 可以提前取下一页，让「滑到顶」与「内容已就位」重合而不是先看到空白。
  static const double _loadOlderThreshold = 120;

  /// 「算作在底部」的阈值（像素）。
  ///
  /// 不用 0：列表内容高度与视口高度在滚动过程中有细微抖动（图片解码、
  /// 字体加载），严格等于 maxScrollExtent 会导致自动滚动时断时续。
  ///
  /// ⚠️ 这个容差**只适用于「位置漂移」**（内容增长 / 惰性估算修正），
  /// **不适用于用户主动上滚**——后者零容差，判据见 [_onScroll] 里的
  /// `userScrollDirection`。两者混用会让滚轮上翻被「吃掉」几格。
  static const double _autoScrollThreshold = 80;

  /// 是否跟随底部。
  ///
  /// ## 为什么用状态标志而不是每次重新测量位置
  ///
  /// 直觉做法是在新项到达时测「当前位置是否在底部」。但**流式回复会在几十毫秒内
  /// 连续到达多个事件**，而自动滚动是 150ms 动画——上一次动画还在路上时，
  /// 新内容已把 maxScrollExtent 撞大，此时测量必然得到「不在底部」，
  /// 于是自动跟随**永久停掉**（用户没做任何操作，消息却不再跟随）。
  ///
  /// 用标志位：只在**滚动事件**里更新它（用户上滑 → false，回到接近底部 → true）。
  /// 新增内容本身不触发滚动事件，故不会误判。
  bool _following = true;

  /// 用户上翻后到达的新消息（按 item id 去重，只统计对话消息）。
  String? _unreadAnchorId;
  String? _unreadDividerId;
  final Set<String> _unreadIds = <String>{};

  bool _isUnreadMessage(ConversationItem item) =>
      item is UserMessageItem ||
      item is AssistantMessageItem ||
      item is ErrorItem;

  bool _clearUnreadState() {
    if (_unreadAnchorId == null && _unreadIds.isEmpty) return false;
    _unreadAnchorId = null;
    _unreadIds.clear();
    return true;
  }

  /// 是否已排一次 post-frame 跟随（[_scheduleFollowBottom] 的去重标记）。
  ///
  /// 见 [_scheduleFollowBottom] 的文档：一帧内多次请求只需执行一次。
  bool _followScheduled = false;

  // 同一次自动滚动期间，像素通知和新 SSE 只合并目标，不重启动画。
  bool _autoScrolling = false;
  bool _jumpingToBottom = false;
  bool _locatingItem = false;

  // ---------- 深链锚点（`?turn=<turnId>`）----------

  /// 已定位到且仍在「锚点态」的轮次；null = 跟随最新。
  ///
  /// 锚点态意味着**用户被显式送到了历史里的某一轮**，期间任何「自动滚到底」
  /// 都必须让路（[_following] + [_scheduleFollowBottom] 那条通路正是它挡的）。
  /// 与 webapp 的 `anchoredTurnId` 同一语义；小程序侧对应 `userScrolledUp`。
  String? _anchoredTurnId;

  /// 已成功处理过的锚点值（命中或「即最后一轮」）。
  ///
  /// ## 为什么 missing **不**写入
  ///
  /// 用户向上翻页把目标轮载入后，应该**自动补跳**，而不是被首次判定永久钉死。
  /// 代价是每次 items 变化都重试一次定位——那只是几次数组扫描，且提示已按锚点值
  /// 去重（见 [_anchorNoticeFor]），不会刷屏。
  String? _anchorHandled;

  /// 正在尝试中的锚点值（防重入：定位要等帧，期间 items 可能再推一次）。
  String? _anchorPending;

  /// 已经给过「不在已加载范围」提示的锚点值（去重）。
  String? _anchorNoticeFor;

  /// 锚点解析失败后是否已把提示**升格为常驻入口**（issue #87 回归）。
  ///
  /// SnackBar 几秒就消失，而锚点值仍在 widget 上：不清掉它，后续每批 items
  /// 都会重试一次注定失败的定位，且用户被钉在底部（跟随在启动时被关了）。
  /// true 时浮动层渲染为提示卡（见 `ConversationBackToLatestButton.notice`），点它 =
  /// 放弃锚点。与 [_anchorNoticeFor] 同时清零（换锚点 / 清锚点 / 换对话）。
  bool _anchorStickyNotice = false;

  /// 锚点越界时还能向更早历史补几页（issue #108）。
  ///
  /// 锚点值 / 对话变化时重置为 [ConversationPage.anchorBackfillPages]；
  /// 每次补页消耗一页，用尽即给结论（不再继续拉历史）。
  int _anchorBackfillBudget = 0;

  /// 是否**真的**为当前锚点补过页（决定「找不到」的提示文案）。
  bool _anchorBackfillUsed = false;

  // ---------- 轮次导航刻度条（§6.94）----------

  /// 时间线区域（含刻度条那层 `Stack`）的定位键。
  ///
  /// 只用来回答「视口顶部在屏幕上的 y 是多少」：行位置由 [_rowKeys] 的
  /// `GlobalKey` 给出，而两者必须在**同一个坐标系**里比较，故这里取的是
  /// 「装着时间线的那个盒子」而不是 `CustomScrollView`（后者拿不到 `context`）。
  final _timelineAreaKey = GlobalKey();

  /// 视口顶部所在的那一轮（刻度条高亮用）。null = 还没结论（首帧未布局 / 空对话）。
  ///
  /// ## 为什么要单独一个状态，而不复用 [_anchoredTurnId]
  ///
  /// 锚点是「用户被显式送到某一轮」（只在深链 / 点击时存在），而高亮回答
  /// 「此刻屏幕上最上面那一轮是哪一轮」——用户自己滚动时后者一直在变、前者不变。
  /// 两者混用会让刻度条只在跳转过之后才亮，或者用户随手一滚就熄。
  String? _activeTurnId;

  /// 上次探测时的滚动位置（[_activeProbeDelta] 节流的基准）。
  double? _activeProbeAt;

  /// 探测「顶部是哪一轮」的像素阈值：滚动不足这么多就不重新扫。
  ///
  /// 扫描本身是 O(行数)，但只有**已构建**的行有 `RenderBox`（未构建的直接跳过），
  /// 故真实成本远小于行数；真正的理由是不想为每 1px 的滚动位移付一次扫描 +
  /// 一次 `localToGlobal`——流式输出期间滚动通知非常密。
  static const double _activeProbeDelta = 48;

  /// 刻度条条目缓存（与 [_railEntriesItems] 成对，`identical` 作判据）。
  ///
  /// 与 [_displayRows] 同取向：分组是 O(n) 全量扫描，`_items` 没变时不该重算
  /// （每次 build 都算一遍，流式期间等于每帧扫一次全表）。
  List<TurnRailEntry>? _railEntriesCache;
  List<ConversationItem>? _railEntriesItems;

  /// 已排过一次 post-frame 探测（去重）。
  bool _activeProbeScheduled = false;

  void onItemsChanged(List<ConversationItem> items) {
    _preserveRegroupedHistoryPosition(items);
    final previousIds = _items.isEmpty
        ? const <String>{}
        : <String>{for (final item in _items) item.id};
    _items = items;
    if (!_following && previousIds.isNotEmpty) {
      for (final item in items) {
        if (item.id.isEmpty || previousIds.contains(item.id)) continue;
        if (!_isUnreadMessage(item)) continue;
        if (_unreadIds.add(item.id)) {
          _unreadAnchorId ??= item.id;
          _unreadDividerId ??= item.id;
        }
      }
    }
    if (items.isEmpty) {
      _timelineCenterId = null;
      _timelineOrigin = SpbSpacing.pagePadding.top;
      _rowExtents.clear();
      _activeTurnId = null;
      _activeProbeAt = null;
    }
    _maybeResolveAnchor();
    _scheduleActiveProbe();
    if (_following) {
      _scheduleFollowBottom();
    }
  }

  // ---------- 深链锚点（`?turn=<turnId>`）----------

  /// 尝试把视口落到 [ConversationPage.anchorTurnId] 指定的那一轮。
  ///
  /// ## 调用点（三个，缺一不可）
  ///
  /// 1. [_onItems]：首屏回填 / 本地缓存 / 实时流三条路径都经过这里；
  /// 2. [initState]：页面挂载时控制器**已经有**快照（从列表页进来就是这种），
  ///    只看流会错过那一次；
  /// 3. [didUpdateWidget]：同一个 State 被复用（切 group / 换锚点）。
  ///
  /// ## 为什么先不判 missing
  ///
  /// `_items` 为空时「没加载」不是「不存在」。判了就是首帧必弹一次
  /// 「该轮不在已加载范围」，而它下一页就加载到了。
  ///
  /// ## 为什么 `_anchorPending` 要保留到定位**结束**
  ///
  /// 补页会让 items 连推几次（每次推都走这里）。若在排帧后就清除占位，
  /// 补页期间会并行起若干次定位，每次都可能再发一页请求并抢一次滚动位置。
  /// 占位保持到 [_resolveAnchor] 的 finally，一次只跑一个定位链。
  void _maybeResolveAnchor() {
    final target = normalizeTurnAnchor(_anchorTurnIdOf());
    if (target == null) {
      // 参数没了（回到列表 / 手动导航）：立即退出锚点态，恢复跟随新消息。
      // 不从 `_following` 反推——那是滚动行为的状态，而这里说的是「不再有锚点」。
      if (_anchoredTurnId != null || _anchorStickyNotice) {
        _update(() {
          _anchoredTurnId = null;
          _anchorStickyNotice = false;
        });
      }
      _anchorHandled = null;
      _anchorPending = null;
      _anchorNoticeFor = null;
      return;
    }
    if (_anchorHandled == target || _anchorPending == target) return;
    if (_items.isEmpty) return;

    _anchorPending = target;
    // 放到下一帧：既避开「在 effect 里同步 setState」，也让首屏「滚到底」先
    // 完成——否则两者逐帧抢滚动位置，谁最后写谁赢，结果取决于帧时序。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_alive || _anchorPending != target) return;
      // 期间锚点可能已换（用户又点了一条命中的搜索结果）。
      if (normalizeTurnAnchor(_anchorTurnIdOf()) != target) {
        _anchorPending = null;
        return;
      }
      unawaited(_resolveAnchor(target));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 定位到目标轮，并按结果决定是否进入锚点态。
  Future<void> _resolveAnchor(String target) async {
    try {
      var index = findTurnIndex(_items, target);
      var itemId = index < 0 ? null : turnAnchorItemId(_items, target);
      if (index < 0 || itemId == null) {
        // 目标轮不在已加载范围：先尝试**有界补页**（issue #108）。
        //
        // 补页请求发出后**不**在这里继续判定：本页的 `_items` 还没变（归约器
        // 在零延迟 Timer 里发新列表），拿旧列表判定等于「刚发出请求就宣布找不到」。
        // 新列表到达后 `_onItems` → [_maybeResolveAnchor] 会重跑一次定位，
        // 补页是否命中由那一次回答。
        if (await _backfillAnchorPage(target)) {
          _scheduleAnchorRetry(target);
          return;
        }
        _finishAnchorMissing(target);
        return;
      }

      if (isLatestTurn(_items, target)) {
        // 定位到最后一轮 ≡ 跟随最新：不进锚点态（不亮、不钉住滚动），
        // 否则用户「跳回最新」之后还得手动滚到底才能继续看新消息。与两端同取舍。
        _anchorHandled = target;
        if (_anchoredTurnId != null) _update(() => _anchoredTurnId = null);
        _resumeFollowing();
        _anchorResolvedOf()?.call(TurnAnchorOutcome.followingLatest);
        return;
      }

      // 先钉住「不跟随」，再落位：否则落位后的帧里一旦有新事件，
      // `_onItems` 的跟随逻辑会把视口从刚跳到的那一轮拽回底部。
      _following = false;
      _anchorHandled = target;
      _update(() => _anchoredTurnId = target);
      await _scrollToTurn(itemId);
      _anchorResolvedOf()?.call(TurnAnchorOutcome.jumped);
    } finally {
      // 占位贯穿整个定位（含补页），到这里才释放：见 [_maybeResolveAnchor]。
      if (_anchorPending == target) _anchorPending = null;
    }
  }

  /// 为 [target] 补一页更早的历史；返回 true = 已发出请求，应等新 items 再判。
  ///
  /// 返回 false 表示**这一轮没有下一次机会**，调用方应就地给结论
  /// （见 [_finishAnchorMissing]）：没有补页通道（未注入 [onLoadOlder] 或
  /// 预算为 0）、预算用尽、已到最早、用户接管了视口、或请求失败。
  ///
  /// ## 为什么把预算记在页面上而不是挂在请求上
  ///
  /// 补页是被 items 变化一串串重试驱动的（见 [_resolveAnchor]），申请与完成
  /// 不在同一个调用栈里；预算只能跟着「这个锚点值」活，换锚点 / 换对话才重置。
  ///
  /// ## 为什么用户一离开底部就放弃
  ///
  /// 补页会改变 `maxScrollExtent` 并把新行插到视口上方。用户若在这期间自己
  /// 滚了（[_following] 变 false），继续补页就是在**替他**改视口内容——正是
  /// 「我只想往上翻两屏，结果它一顿往下塞历史」那种体验。深链的价值是「点到
  /// 就到」，不是「强行把整段历史拉到你眼前」。
  Future<bool> _backfillAnchorPage(String target) async {
    final handler = _loadOlderOf();
    if (handler == null || _anchorBackfillBudget <= 0) return false;
    if (_reachedOldest || _loadingOlder) return false;
    if (!_following) return false;

    _anchorBackfillBudget--;
    _anchorBackfillUsed = true;
    _loadingOlder = true;
    final generation = _historyGeneration;
    try {
      final hasMore = await handler();
      if (!_alive || generation != _historyGeneration) return false;
      if (!hasMore) _update(() => _reachedOldest = true);
      return hasMore;
    } on SpbError catch (e) {
      // 失败不标记 `_reachedOldest`：下次滚到顶（或再点一次深链）可以重试。
      if (_alive && generation == _historyGeneration) {
        _showMessage('加载更早历史失败：${e.message}');
      }
      return false;
    } finally {
      if (generation == _historyGeneration) _loadingOlder = false;
    }
  }

  /// 补页请求落地后**再判一次**锚点。
  ///
  /// ## 为什么不能只靠 items 推送给的 [_maybeResolveAnchor]
  ///
  /// 新 items 可能恰好在 [_resolveAnchor] 占住 `_anchorPending` 的窗口里发布
  /// （归约器用零延迟 Timer 发布，与请求完成的先后取决于调度）。那一次通知会
  /// 被防重入挡掉；若之后再没有 items 变化（补页到底、或这页恰好没有任何
  /// 新事件），锚点就永远停在半路——没有异常、没有提示。
  void _scheduleAnchorRetry(String target) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_alive) return;
      if (_anchorPending == target) return; // 仍在处理，交给它收尾
      if (normalizeTurnAnchor(_anchorTurnIdOf()) != target) return;
      _maybeResolveAnchor();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 锚点确实无法命中时的收尾：SnackBar + 常驻提示卡 + 上报，**不移动视口**。
  ///
  /// 静默是这类功能最坏的失败：用户点了链接看到的是对话末尾，会以为「深链
  /// 坏了 / 我点错了」，而实际只是历史还没加载到（或那一轮已被删除）。
  ///
  /// ## 为什么 SnackBar 之外还要常驻提示卡（issue #87 回归）
  ///
  /// SnackBar 几秒就消失；而锚点值仍在 widget 上——不清掉它，后续每批 items
  /// 都会重试一次注定失败的定位，且用户被钉在底部（跟随在启动时被关掉）。
  /// [_anchorStickyNotice] 把浮动层换成常驻提示卡（带「返回最新」出口），
  /// 点它 = [_backToLatest]（该锚点记入 [_anchorHandled] 防拽回）。
  ///
  /// 提示按锚点值去重（[_anchorNoticeFor]），且只在**首次**判定失败时上报
  /// [TurnAnchorOutcome.missing]：后续 items 变化仍会重试（为了补跳），但那是
  /// 同一个事实，不是新的一次失败。
  void _finishAnchorMissing(String target) {
    if (_anchorNoticeFor != target) {
      _anchorNoticeFor = target;
      _showMessage(
        _anchorBackfillUsed
            ? '已向上加载更早的历史，仍未找到这一轮（可能已被删除）'
            : '该轮对话不在已加载的消息范围内（先向上滚动加载更早的历史再试）',
      );
      _anchorResolvedOf()?.call(TurnAnchorOutcome.missing);
    }
    // 常驻提示与 SnackBar 文案分开：前者必须短（一行浮层），后者可以解释原因。
    if (!_anchorStickyNotice) {
      _update(() => _anchorStickyNotice = true);
    }
  }

  /// 把时间线落到指定 `item.id` 的那一行（锚点专用）。
  ///
  /// 与搜索用的 [_scrollToItem] 有两处刻意不同：
  ///
  /// 1. **贴顶（alignment: 0）**而不居中：用户是从这一轮**往下读**的，居中会把
  ///    更早的、他刚跳过的内容顶到上方，把目标轮挤到屏中；webapp 同样是
  ///    `align: "start"`。而搜索是「找到那一句」——周围上下文更有用，故那里用 0.5。
  /// 2. **未构建时换中心**（[_recenterOnOwner]）而不是弹「请向上滚动」：搜索是
  ///    用户主动找东西，让他自己滚是合理的；而深链的期望是「点到就到」，
  ///    说「请自己滚」等于把功能推回给用户。
  Future<void> _scrollToTurn(String itemId) async {
    final rows = _displayRows();
    final rowIndex = _itemRowIndices[itemId];
    if (rowIndex == null || rowIndex < 0 || rowIndex >= rows.length) return;

    final targetContext = _rowKeys[itemId]?.currentContext;
    if (targetContext != null) {
      _locatingItem = true;
      try {
        await Scrollable.ensureVisible(
          targetContext,
          alignment: 0,
          // 减少动效时瞬时到达（`ensureVisible` 接受零时长，无需分支）。
          duration: SpbMotion.duration(_contextOf()),
          curve: Curves.easeOut,
        );
      } finally {
        _locatingItem = false;
      }
      return;
    }
    await _recenterOnOwner(locateIdsOf(rows[rowIndex]).first);
  }

  /// 把时间线的**固定分界行**搬到 [ownerId]，然后落到那里。
  ///
  /// ## 为什么这是本端唯一不靠估算的落位原语
  ///
  /// 时间线是两向 `CustomScrollView`（`center: _timelineCenterKey`）：分界之前的
  /// 行在 `reverse: true` 的 Sliver 里向上生长，分界之后的行向下生长。于是：
  ///
  /// - 任意一行一旦成为分界行，它就变成「较新」那一段的 **index 0**；
  /// - 它的目标偏移能用 `getOffsetToReveal` 从**真实几何**算出来，不估算任何
  ///   未构建行高（本文件明确不猜：见 `_buildTimeline` 上方「既不猜测未构建行高」）。
  ///
  /// ## 为什么搬完分界行还要先 `jumpTo(minScrollExtent)` 再精调
  ///
  /// 「分界行一定会被构建」这个直觉是**错的**，踩过：
  ///
  /// 搬分界行只改了两条 Sliver 的**内容**，没改滚动偏移。若此时视口停在旧
  /// 位置（比如旧 maxScrollExtent = 4197），新布局会把 pixels 夹到**新的**
  /// maxScrollExtent（≈3600）——视口仍在内容深处，而刚成为 index 0 的目标行
  /// 在**分界处**、离视口很远，于是它根本没被 `SliverList` 构建，
  /// `_rowKeys[ownerId]!.currentContext` 是 null，`getOffsetToReveal` 无从下手
  /// （表现为「点了深链没反应」，而且没有任何异常）。
  ///
  /// 故这里是两步：先把分界处移到视口（`minScrollExtent`），让目标行**落地成
  /// 真实几何**，再等一帧、按住真实几何精调。分两步不会闪：第一次跳过去
  /// 的位置就已是「分界贴顶」，与终态相差仅一个 `origin` 偏移。
  ///
  /// 代价：这是一次**跳变**（不播动画）。可接受——用户点了一个「跳到某一轮」
  /// 的入口，期望的是立刻到那里，而长距离滚动动画反而会让他等着。
  Future<void> _recenterOnOwner(String ownerId) async {
    if (!_alive || !_scrollController.hasClients) return;
    _locatingItem = true;
    try {
      _update(() {
        _timelineCenterId = ownerId;
        _timelineOrigin = SpbSpacing.pagePadding.top;
      });
      await WidgetsBinding.instance.endOfFrame;
      if (!_alive || !_scrollController.hasClients) return;

      // 第一步：分界处进视口（否则目标行不会被构建，见上）。
      final position = _scrollController.position;
      _scrollController.jumpTo(position.minScrollExtent);
      await WidgetsBinding.instance.endOfFrame;
      if (!_alive || !_scrollController.hasClients) return;

      // 第二步：按**真实几何**贴顶（不猜行高）。
      final box = _rowKeys[ownerId]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final offset = viewport.getOffsetToReveal(box, 0).offset;
      _scrollController.jumpTo(
        offset.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    } finally {
      _locatingItem = false;
    }
  }

  /// 记录「是否跟随最新」，并在**回到跟随**时退出锚点态。
  ///
  /// ## 为什么用户自己滚回底部也要清锚点
  ///
  /// 锚点态的含义是「你被送到了历史里的某一轮」。用户手动滚到底（或滚到该轮
  /// 之后的所有内容都已看完）后，他就**不再**在那一轮了：高亮与「回到最新」
  /// 入口继续留着只是噪音，而且下一次新事件到达时，`_following` 早已是 true，
  /// 却仍会因为 `_anchoredTurnId` 不空而高亮一段用户已经离开的内容。
  ///
  /// 清它时顺手把该锚点值记进 `_anchorHandled`：URL 里的 `?turn=` 仍在（深链
  /// 应可重现），不记就会在下一批 items 到达时**又**把他拽回那一轮。
  void _setFollowing(bool value) {
    final was = _following;
    _following = value;
    final clearUnread =
        value && (_unreadAnchorId != null || _unreadIds.isNotEmpty);
    final clearAnchor = value && !was && _anchoredTurnId != null;
    if (!clearUnread && !clearAnchor) return;
    final anchor = clearAnchor ? normalizeTurnAnchor(_anchorTurnIdOf()) : null;
    _update(() {
      if (clearAnchor) {
        if (anchor != null) _anchorHandled = anchor;
        _anchoredTurnId = null;
      }
      if (clearUnread) _clearUnreadState();
    });
  }

  /// 恢复「跟随最新」并滚到底（`已就位` 类结果与手动「回到最新」共用）。
  void _resumeFollowing() {
    _following = true;
    if (_unreadAnchorId != null || _unreadIds.isNotEmpty) {
      _update(_clearUnreadState);
    }
    _scheduleFollowBottom();
  }

  /// 「回到最新」：清锚点态、恢复跟随。
  ///
  /// ## 为什么要把 `_anchorHandled` 记成当前锚点值（而不是清成 null）
  ///
  /// 地址栏里仍带着 `?turn=` 是**有意的**（深链应当刷新可重现，与 webapp 同取舍）。
  /// 若把它清成 null，下一批 items 到达时会重建锚点判定 → 直接把用户从底部
  /// 再拽回那一轮，表现为「点了回到最新又跳回去了」。只有换到**别的值**才重新定位。
  void _backToLatest() {
    final anchor = normalizeTurnAnchor(_anchorTurnIdOf());
    if (anchor != null) _anchorHandled = anchor;
    final hadState = _anchoredTurnId != null || _anchorStickyNotice;
    if (hadState) {
      _update(() {
        _anchoredTurnId = null;
        _anchorStickyNotice = false;
      });
    }
    _resumeFollowing();
  }

  /// 页边界的工具/文件行可能合并成批量卡，固定分界行本身也会因此变高或变矮。
  /// 此时以仍然可见且没有被合并的行重新定原点，偏移取旧布局的实际几何值。
  /// 校正在下一次布局之前完成，不启动滚动动画，也不取消正在进行的拖动。
  void _preserveRegroupedHistoryPosition(List<ConversationItem> items) {
    final centerId = _timelineCenterId;
    final previousRows = _lastRows;
    if (_following ||
        centerId == null ||
        previousRows == null ||
        _items.isEmpty ||
        items.isEmpty ||
        _items.first.id == items.first.id ||
        !items.any((item) => item.id == _items.first.id) ||
        !_scrollController.hasClients) {
      return;
    }
    final nextIds = [
      for (final row in groupTimelineForDisplay(items)) locateIdsOf(row),
    ];
    final previousCenter = previousRows
        .map(locateIdsOf)
        .where((ids) => ids.contains(centerId))
        .firstOrNull;
    final nextCenter = nextIds
        .where((ids) => ids.contains(centerId))
        .firstOrNull;
    if (listEquals(previousCenter, nextCenter)) return;
    final nextByOwner = {for (final ids in nextIds) ids.first: ids};
    for (final row in previousRows) {
      final ids = locateIdsOf(row);
      if (!listEquals(ids, nextByOwner[ids.first])) continue;
      final box = _rowKeys[ids.first]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport is! RenderBox) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      final position = _scrollController.position;
      if (top >= position.viewportDimension || top + box.size.height <= 0) {
        continue;
      }
      _timelineCenterId = ids.first;
      // 折叠可能使锚点前的内容短于原来的屏幕空间。把原点放在可见行顶部，
      // 避免负 pixels 被 ScrollPhysics 夹到新 minScrollExtent 后再次跳动。
      _timelineOrigin = top.clamp(0.0, position.viewportDimension);
      position.correctBy(_timelineOrigin - top - position.pixels);
      return;
    }
  }

  /// 排一次「下一帧滚到底」（同一帧内重复请求只执行一次）。
  ///
  /// ## 为什么需要去重
  ///
  /// 一次推送会同时触发两条调度：
  ///
  /// 1. [_onItems] 直接排一个（新内容到达）；
  /// 2. 新内容使 `maxScrollExtent` 变大 → 布局完成时派发滚动通知 →
  ///    [_onScroll] 发现「跟随中但未到底」→ 再排一个。
  ///
  /// 两个回调都在同一帧的 post-frame 阶段执行，于是同一个目标被滚两次。
  /// 更糟的是：第一次用 `animateTo`（150ms）后，第二次看到「距底已很小」
  /// 而再起一个动画——新动画会**取消**上一个并从当前位置重来，视觉上反而
  /// 抖一下。
  ///
  /// 用一个标记把「本帧已排」吞掉：两者语义相同（都是「滚到当前底部」），
  /// 且回调里读的是**执行时**的 `maxScrollExtent`，故合并不会漏掉新高度。
  void _scheduleFollowBottom() {
    if (_followScheduled) return;
    _followScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      unawaited(_followBottom());
    });
    // 动画结束或 metrics 通知可能发生在帧后；只注册回调不会主动请求下一帧。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 根据滚动位置更新 [_following]。
  ///
  /// 程序触发的滚动也会走到这里，但它向底部移动，结果是 `_following`
  /// 保持 true——正是期望的。
  ///
  /// ## 用户主动上滚必须**零容差**脱离跟随（否则滚轮前翻被「吃掉」）
  ///
  /// 曾只用距离判定（`pixels >= max - 80`）。但 Linux 桌面引擎一个滚轮 notch
  /// 只有 **53 逻辑像素**（`fl_scrolling_manager.cc` 的 `kScrollOffsetMultiplier
  /// = 53`，取自 Chromium），于是：
  ///
  /// ```
  /// 在底部 pixels=2465 → 上滚 1 格 2412（距底 53 < 80）→ 仍判「在底部」
  ///   → 立刻 _followBottom() 动画拉回 2465（150ms，肉眼可见）
  /// 上滚 2 格 2359（距底 106 > 80）→ 才真正脱离
  /// ```
  ///
  /// 即「滚轮往上滚两下等于没滚」。触摸拖拽一次几百像素，故只有滚轮明显。
  ///
  /// 判据改成看**滚动方向**：`ScrollDirection.forward` 就是「向内容开头方向
  /// 移动」（`pointerScroll` 在 `delta < 0` 时设置、`applyUserOffset` 在拖拽时
  /// 设置），滚轮与拖拽都覆盖。用户一旦朝上滚，意图就是「我要看更早的」，
  /// 与「内容增长把位置顶偏了」是两件事，不该共享容差。
  ///
  /// ⚠️ 方向为 `idle` 时（没有用户输入）仍走距离判定——那是内容增长 / 惰性
  /// 估算修正的路径，容差正是为它存在的。
  void _onScroll() {
    if (!_scrollController.hasClients) return;
    try {
      _onScrollBody();
    } finally {
      // 刻度条高亮**只关心「滚动位置变了」**，与下面的跟随 / 翻页 / 定位分支无关，
      // 故放在 `finally` 里：本方法有几条 early return，而它们恰好覆盖了最该让
      // 刻度条动的两种情形——
      //   1. 用户朝上滚（`forward`）→ 那条路径为了「零容差脱离跟随」直接 return；
      //   2. 自动滚动（跟随动画 / 跳转 / 搜索定位）→ `isAutomatic` 直接 return。
      // 曾经把 `_updateActiveTurn()` 写在方法末尾，于是这两种情况下刻度条永远
      // 停在首帧算出来的那一轮（实测：10 轮对话里稳定停在第一轮）。
      _updateActiveTurn();
    }
  }

  /// [_onScroll] 的实体（真正处理跟随 / 翻页 / 定位的部分）。
  ///
  /// 单独拆出来只为一件事：让 `_onScroll` 能用 `try/finally` 保证刻度条刷新，
  /// 而不必在每条 `return` 前各补一行（漏一条就是本文档描述的那个缺陷）。
  void _onScrollBody() {
    final position = _scrollController.position;
    // 外部 jumpTo/搜索会先取消滚动 activity，但动画 Future 下一微任务
    // 才结束；不能把这段时间内的用户定位误认成自动滚动。
    final isAutomatic =
        _jumpingToBottom ||
        (_autoScrolling &&
            position.userScrollDirection == ScrollDirection.idle &&
            position.isScrollingNotifier.value);

    // 顶部触发加载更早历史。
    //
    // WHY 挂在滚动监听而不是另起 Timer / ScrollNotification：本页已有唯一的滚动
    // 监听（[_onScroll]），翻页与自动跟随共享同一个「位置已变」信号，不需要第二
    // 套时序。
    //
    // ⚠️ 必须放在下面「内容不足一屏」的 early return **之前**：那种情况下
    // `extentBefore == 0` 也正是「在顶部」，若在 early return 之后判断就会被跳过。
    // （实践中影响极小：首屏 `_backfill` 一次拉 200 条，短到填不满屏幕的对话
    // 基本意味着已全部加载。但把判断放在正确的位置不需要额外代价。）
    if ((!isAutomatic ||
            position.userScrollDirection == ScrollDirection.forward) &&
        position.extentBefore <= _loadOlderThreshold) {
      unawaited(_maybeLoadOlder());
    }

    if (_locatingItem) return;

    // 双向 Sliver 的最小偏移可为负，不能只看 maxScrollExtent。
    if (position.maxScrollExtent <= position.minScrollExtent) {
      _setFollowing(true);
      return;
    }

    // 用户主动朝上滚（看更早内容）→ 立即脱离跟随，**不适用**容差。
    // 理由与实测数据见本方法的文档。
    if (position.userScrollDirection == ScrollDirection.forward) {
      _following = false;
      return;
    }

    if (isAutomatic) return;

    _setFollowing(
      position.pixels >= position.maxScrollExtent - _autoScrollThreshold,
    );

    // 跟随中仍未到底 → 继续追。
    //
    // ⚠️ 这一步不可省：`ListView.builder` 的 `maxScrollExtent` 是**惰性估算**的
    // ——它只根据已构建的可见项推算。新增内容后，估算值会在后续若干帧里逐步
    // 修正（实测：同一次推送后先报 321，几帧后才是真实的 1041）。
    // 若只在新增项时滚一次，滚动会停在中间（实测停 321/1041，约 1/3 处）。
    // 这里借「滚动会触发通知」这一点自我修正，直到真正到底。
    if (_following) {
      _scheduleFollowBottom();
    }
  }

  // ---------- 轮次导航刻度条（§6.94）----------

  /// 刻度条要投影的轮次列表（**旧 → 新**，口径见 [buildTurnRailEntries]）。
  List<TurnRailEntry> _railEntries() {
    final cached = _railEntriesCache;
    if (cached != null && identical(_items, _railEntriesItems)) return cached;
    final entries = buildTurnRailEntries(_items);
    _railEntriesCache = entries;
    _railEntriesItems = _items;
    return entries;
  }

  /// 排一次 post-frame 探测。
  ///
  /// 行位置只能在**布局之后**读（`RenderBox` 尺寸/坐标是布局产物）；items 刚推
  /// 进来的那一帧还拿不到新行的几何。
  void _scheduleActiveProbe() {
    if (_activeProbeScheduled) return;
    _activeProbeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _activeProbeScheduled = false;
      if (!_alive) return;
      _updateActiveTurn(force: true);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 刷新「视口顶部在哪一轮」并写入 [_activeTurnId]（必要时 `setState`）。
  ///
  /// 两条取值优先级：
  ///
  /// 1. 贴底（`_following` 且已到底）→ 最后一轮。「我在最新」比「顶部恰好是上一轮
  ///    的最后几行」更符合直觉，也与 webapp 把「跟随中」映射到最新轮一致；
  /// 2. 其余 → 视口顶部所在的那一行所属的轮次（[_topVisibleTurnId]）。
  ///
  /// ## 为什么**不**让锚点态（[_anchoredTurnId]）参与
  ///
  /// 曾经的第一优先级是「锚点态 → 就是那一轮」，理由是「用户是被显式送到那里
  /// 的」。实测那是错的，而且错得很显眼：点一下刻度跳到第 3 轮之后，用户再自己
  /// 滚到别处，高亮仍然钉在第 3 轮上——**刻度条从此不再响应滚动**，也就失去了
  /// 「我在哪」这个唯一用途。用户能看见自己滚到了哪里，需要刻度条回答的是
  /// 「这是第几轮」，而不是「你刚被送到第几轮」。
  ///
  /// 锚点该管的事（挡住「自动滚到底」、给出「回到最新」出口）与高亮无关：
  /// 跳转时 [_scrollToTurn] 把目标轮**贴顶落位**，落位后「视口顶部那一轮」就是
  /// 目标轮，高亮自然对得上；而对不上的那些帧恰好是用户正在滚动、本来就该跟着
  /// 变的帧。要在落位动画开始前就给出即时反馈，[_jumpToTurn] 会先把
  /// [_activeTurnId] 设成目标值。
  ///
  /// 只在结论**变化**时 `setState`：滚动通知每秒几十次，每次都重建整页会拖慢
  /// 流式输出（也就是 §6.74 那类「滚动时卡」的成因）。
  void _updateActiveTurn({bool force = false}) {
    if (!_alive) return;
    final entries = _railEntries();
    if (entries.isEmpty) {
      if (_activeTurnId != null) _update(() => _activeTurnId = null);
      return;
    }
    final position = _scrollController.hasClients
        ? _scrollController.position
        : null;
    final atBottom =
        _following &&
        position != null &&
        position.maxScrollExtent > position.minScrollExtent &&
        position.pixels >= position.maxScrollExtent - 1;
    String? target;
    if (atBottom) {
      target = entries.last.turnId;
    } else {
      if (!force &&
          position != null &&
          _activeProbeAt != null &&
          (position.pixels - _activeProbeAt!).abs() < _activeProbeDelta) {
        return;
      }
      _activeProbeAt = position?.pixels;
      target = _topVisibleTurnId();
      // 几何暂时读不到（刚改布局 / 行还没构建）时保持上一个结论，别把高亮闪没。
      if (target == null) return;
    }
    if (target == _activeTurnId) return;
    _update(() => _activeTurnId = target);
  }

  /// 视口顶部的那一轮（扫已构建的行）。
  ///
  /// ## 为什么用 `GlobalKey` 的 `RenderBox` 而不是「按行高累加」
  ///
  /// 时间线是**变高**列表（消息长度、文件卡、批量卡各不相同），且未构建行的高度
  /// 只能估（`TimelineExtentCache` 对未测量的行按 120 兜底）——累加出来的位置在
  /// 长对话里会偏出好几屏。`GlobalKey` 拿到的是**真实几何**，只有已构建的行才有，
  /// 这正是我们要的范围。
  ///
  /// ## 为什么从旧往新扫
  ///
  /// 行按时间正序排列，第一个「底边越过视口顶」的行就是顶部那一行。未构建的行
  /// `currentContext` 为 null，会被直接跳过（成本只是一次 map 查找）。
  String? _topVisibleTurnId() {
    final rows = _lastRows;
    final area = _timelineAreaKey.currentContext?.findRenderObject();
    if (rows == null || rows.isEmpty || area is! RenderBox || !area.hasSize) {
      return null;
    }
    final viewportTop = area.localToGlobal(Offset.zero).dy;
    for (final row in rows) {
      final owner = locateIdsOf(row).first;
      final box = _rowKeys[owner]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final rowTop = box.localToGlobal(Offset.zero).dy;
      if (rowTop + box.size.height <= viewportTop + 1) continue;
      return turnIdOfRow(row);
    }
    return null;
  }

  /// 打开轮次列表弹层（触屏 / 窄屏的刻度条等价物，§6.94）。
  ///
  /// ## 为什么弹层只「返回选中值」而不自己跳
  ///
  /// 跳转要接的是页面这套状态机（[_anchoredTurnId] + [_following] +
  /// [_scrollToTurn]），弹层在 `showModalBottomSheet` 的另一个 context 里，拿不
  /// 到它。让弹层只回传 `turnId`，页面在这里 await 后调 [_jumpToTurn]，刻度条、
  /// hover 面板、列表三处就共用同一条落位路径（不可能出现「列表跳的与刻度条跳的
  /// 不一样」）。
  Future<void> _openTurnList() async {
    final entries = _railEntries();
    if (entries.isEmpty) return;
    final turnId = await showTurnListSheet(
      _contextOf(),
      entries: entries,
      // 没结论时退回锚点：两者语义都是「我现在在哪一轮」。
      activeTurnId: _activeTurnId ?? normalizeTurnAnchor(_anchoredTurnId),
    );
    // 弹层是异步等待：期间用户可能已离开本页（切换对话 / 退回列表）。
    if (!_alive || turnId == null) return;
    await _jumpToTurn(turnId);
  }

  /// 跳到某一轮（刻度条 / 面板 / 列表点击）。
  ///
  /// ## 与深链锚点的关系
  ///
  /// 复用同一套状态（[_anchoredTurnId] + [_following] + [_scrollToTurn]），
  /// 于是跳转后同样会出现「回到最新」出口、同样钉住视口不被流式新增拽走。
  /// 差别只有两点：
  ///
  /// 1. **目标一定在已加载范围内**（刻度条就是它的投影），故不需要补页；
  /// 2. 顺手把 [_anchorHandled] 记成它，避免地址栏里还挂着旧 `?turn=` 时，
  ///    下一批 items 到达又把用户拽回深链那一轮。
  Future<void> _jumpToTurn(String turnId) async {
    final target = normalizeTurnAnchor(turnId);
    if (target == null) return;
    final itemId = turnAnchorItemId(_items, target);
    if (itemId == null) {
      _showMessage('该轮已不在已加载的消息范围内');
      return;
    }
    _anchorHandled = target;

    if (isLatestTurn(_items, target)) {
      // 跳到最后一轮 ≡ 跟随最新：与深链同取舍（见 [isLatestTurn] 的说明）。
      if (_anchoredTurnId != null) {
        _update(() {
          _anchoredTurnId = null;
          _activeTurnId = target;
        });
      } else {
        _update(() => _activeTurnId = target);
      }
      _resumeFollowing();
      return;
    }

    // 先关跟随再落位：否则落位后的那一帧里新事件会把视口拽回底部。
    _following = false;
    _update(() {
      _anchoredTurnId = target;
      _activeTurnId = target;
    });
    await _scrollToTurn(itemId);
  }

  /// 到达顶部附近时加载更早的一页（带并发与终止保护）。
  ///
  /// 只在 [_onScroll] 里调用，而那里已确认 `_scrollController.hasClients`；
  /// 空列表时渲染的是 [EmptyState] 而非时间线，控制器没有 client，
  /// 滚动通知根本不会产生。故这里不需要再判 `_items.isEmpty`。
  ///
  /// 位置保持由 [_buildTimeline] 的固定分界完成，与请求完成及 items 发布的
  /// 先后顺序无关；等待期间用户继续滚动也不会被拉回发起请求时的位置。
  Future<void> _maybeLoadOlder() async {
    final handler = _loadOlderOf();
    // 两重护栏：未注入 / 已到最早 / 正在加载。
    if (handler == null || _reachedOldest || _loadingOlder) return;

    _loadingOlder = true;
    final generation = _historyGeneration;
    try {
      final hasMore = await handler();
      if (!_alive || generation != _historyGeneration) return;
      // 返回 false = 已到最早，从此不再触发。
      if (!hasMore) _update(() => _reachedOldest = true);
    } on SpbError catch (e) {
      // 失败不标记 `_reachedOldest`：下次滚到顶可以重试。
      if (_alive && generation == _historyGeneration) {
        _showMessage('加载更早历史失败：${e.message}');
      }
    } finally {
      if (generation == _historyGeneration) _loadingOlder = false;
    }
  }

  /// 滚到底（仅在 [_following] 时由调用方触发）。
  Future<void> _followBottom() async {
    PerfProbe.followBottomCalls++;
    if (!_alive ||
        !_following ||
        _autoScrolling ||
        !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    final target = position.maxScrollExtent;
    // 已在底部就不动（避免无谓的滚动通知与重绘）。
    if ((position.pixels - target).abs() < 1) return;

    _autoScrolling = true;
    try {
      // 大跨度直接定位；小跨度完成当前动画后再追最新高度，避免每帧从头缓动。
      if (target - position.pixels > position.viewportDimension) {
        _jumpingToBottom = true;
        try {
          _scrollController.jumpTo(target);
        } finally {
          _jumpingToBottom = false;
        }
      } else {
        // ⚠️ 减少动效时走 `jumpTo`：`animateTo` **不接受** `Duration.zero`
        // （传零时长会断言失败），所以「把时长归零」在这里不是可选方案。
        await SpbMotion.scrollTo(_contextOf(), _scrollController, target);
      }
    } finally {
      _autoScrolling = false;
    }
    // 惰性行高和流式内容可能已改变目标。用户上滚或搜索定位后不再接着追。
    if (_alive && _following) _scheduleFollowBottom();
  }

  /// 把时间线滚到指定 `item.id` 的那一行。
  Future<void> _scrollToItem(String itemId) async {
    final targetContext = _rowKeys[itemId]?.currentContext;
    if (targetContext == null) {
      // 目标行未被构建（在视口外且 `ListView.builder` 尚未创建它）。
      //
      // 不静默失败：用户点了命中项却什么都没发生，会以为搜索坏了。给出
      // 可执行的下一步（继续往上翻）比沉默好。
      if (!_alive) return;
      ScaffoldMessenger.of(_contextOf())
          .showSnackBar(const SnackBar(content: Text('该条在更早的位置，请向上滚动后重试')));
      return;
    }

    _following = false;
    _locatingItem = true;
    try {
      await Scrollable.ensureVisible(
        targetContext,
        // 用 `center` 而不是 `alignment: 0`：命中项周围的内容（同一轮的
        // 上下文）比「目标贴顶」更有用，且贴顶时若上方有未加载历史会立即触发
        // 翻页，把用户从目标处推走。
        alignment: 0.5,
        // 滚动位移对前庭敏感的用户不友好：减少动效时瞬时到达（#132）。
        duration: SpbMotion.duration(_contextOf()),
        curve: Curves.easeOut,
      );
    } finally {
      _locatingItem = false;
    }
  }

  /// 时间线展示行（聚合后的结果）。
  ///
  /// ## 为什么在渲染前算一次，而不是在 `itemBuilder` 里
  ///
  /// 聚合是**全量**的（分组需要看到整段才能判断「连续同秒」），且 `ListView`
  /// 会多次调用 `itemBuilder`（滚动/重建）。在 builder 里算会把 O(n) 的分组
  /// 变成 O(n·可见项) 次重复计算，且每次得到新对象会让 `ValueKey` 失效。
  ///
  /// 放在 `_buildTimeline` 里（而不是 `itemBuilder` 里）：每次 build 至多算
  /// 一次，且 `itemBuilder` 拿到的是**同一批对象**，`ValueKey` 不会失效。
  ///
  /// ## 按 `identical` 缓存（为什么需要）
  ///
  /// 「一次推送只 build 一次」这个前提并不成立：
  ///
  /// - `setState` 之后紧跟的布局修正、滚动通知触发的重建、父层传入新参数
  ///   ……都会再 build 一次，而 `_items` 没变；
  /// - 流式期间状态条（activity / executionStatus / ttsStatus）每几秒更新
  ///   一次，每次都是一次完整 build。
  ///
  /// 每次重算全量分组是纯浪费（实测 2000 项约 0.26 ms/次，本机 2026-10）。
  ///
  /// 用 `identical(_items, _lastRowsItems)` 作判据而不是在 `_onItems` 里置脏：
  ///
  /// - [ConversationItem] **没有** `==`（也不该有：它的字段含文本与工具输出，
  ///   逐字段比较比分组本身还贵），故不能用「内容相等」判。
  /// - `_items` 只在三处被赋值，全部是**控制器新建的 List**（`snapshot` 或
  ///   推送的列表），故 identity 变化即代表内容可能变——**不会**出现「同一个
  ///   List 被就地修改」的情况。
  /// - 置脏标记需要每个改 `_items` 的地方都记得置；identity 判据不需要任何
  ///   配合，少一处可忘的地方。
  List<TimelineDisplayRow> _displayRows() {
    final cached = _lastRows;
    if (cached != null && identical(_items, _lastRowsItems)) return cached;

    PerfProbe.displayRowsComputations++;
    // 两趟展示层聚合：同 turn 同秒的文件→批量卡，连续同 turn 的工具调用→折叠卡。
    // 入口在 `spb_domain`（`groupTimelineForDisplay`），口径不放在这里：它不是
    // 渲染细节（阈值与分组规则三端应一致，且需能在无头环境逐条断言）。
    final rows = groupTimelineForDisplay(_items);
    _lastRows = rows;
    _lastRowsItems = _items;
    _rowKeys.recycle(locateIdsOfAll(rows));
    _rowIndices = <Key, int>{};
    _itemRowIndices = <String, int>{};
    for (var i = 0; i < rows.length; i++) {
      PerfProbe.timelineIndexVisits++;
      final ids = locateIdsOf(rows[i]);
      _rowIndices[_rowKeys.keyFor(ids)] = i;
      for (final id in ids) {
        _itemRowIndices[id] = i;
      }
    }
    _rowExtents.updateRows(_rowIndices.keys.toList());
    // 与 rows 同步重算（它同样只取决于 `_items`）。放在这里而不是每次 build
    // 都扫一遍：重建时 `_items` 没变，结果必然相同。
    _keepAliveIds = _computeKeepAliveIds(_items);
    _checkRowKeyOwners(rows);
    return rows;
  }

  /// 跨行主键去重的临时集合（避免每次重算展示行都新分配一个 `Set`）。
  ///
  /// 只在 [_displayRows] 里用，且用 `clear()` 而不是重建——2000 行的插入
  /// 实测远低于分组本身（0.26 ms/次），但也不该每帧付一次分配代价。
  final Set<String> _ownerScratch = <String>{};

  /// 已经报过一次主键撞车（同一页面实例内只报一次，避免刷满 500 条环形缓冲）。
  bool _rowOwnerCollisionLogged = false;

  /// release 侧的 `GlobalKey` 撞车自检（§6.18 那类缺陷的可观测化）。
  ///
  /// ## 为什么必须自己检
  ///
  /// `Multiple widgets used the same GlobalKey` 是 `BuildOwner` 在 **debug**
  /// 下用 `assert` 校验的；release 构建里那条校验根本不跑，用户看到的只有
  /// 「整行空白，滚回来又出来」——正是 `docs/design-decisions/chat.md` §6.18
  /// 里用户报障的原话。而在报障现场拿到 release 包+日志时，若没有这条自检，
  /// 就只能靠「猜」区分「键撞车」与「绘制层没画」。
  ///
  /// 判据极简：行主键（`locateIdsOf(row).first`）在本次行集合里唯一。不唯一时
  /// [RowLocateRegistry.keyFor] **必然**把同一个 `GlobalKey` 实例发给两行。
  ///
  /// ## 为什么放在 `_displayRows()` 而不是 `itemBuilder`
  ///
  /// 行集合只在这里变化（`identical(_items, _lastRowsItems)` 命中缓存时直接
  /// 返回），故检查是「每次重算一次」而不是每帧一次；且行集合正是撞车的
  /// 事实来源，检查时机与它同频。
  void _checkRowKeyOwners(List<TimelineDisplayRow> rows) {
    _ownerScratch.clear();
    List<String>? dups;
    for (final row in rows) {
      final owner = locateIdsOf(row).first;
      if (!_ownerScratch.add(owner)) {
        (dups ??= <String>[]).add(owner);
        if (dups.length >= 3) break;
      }
    }
    if (dups == null) return;

    PerfProbe.rowKeyOwnerCollisions++;
    if (_rowOwnerCollisionLogged) return;
    _rowOwnerCollisionLogged = true;
    SpbLog.warn('时间线行主键重复：同帧两行会拿到同一个 GlobalKey（后出现的那行将渲染为空白）', {
      'duplicate_owners': dups
          .map((id) => id.isEmpty ? '<empty>' : id)
          .join(','),
      'rows': rows.length,
      'note': 'release 里 Flutter 的 GlobalKey 唯一性校验不运行——本日志即那条缺失的报错',
    });
  }

  /// [_displayRows] 的缓存（与 [_lastRowsItems] 成对，`identical` 作判据）。
  List<TimelineDisplayRow>? _lastRows;
  List<ConversationItem>? _lastRowsItems;

  // 与展示行一起缓存：状态条重建不应重新遍历历史、登记全部 Key。
  Map<Key, int> _rowIndices = const {};
  Map<String, int> _itemRowIndices = const {};
}
