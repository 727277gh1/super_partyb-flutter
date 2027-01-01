import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 习惯管理页。
///
/// ## 为什么列表/历史用 provider 而写操作用 `ref.read`
///
/// 两个 `FutureProvider`（[habitsProvider] / [habitRunsProvider]）只作**首拉**
/// 缓存，页面的 `loadHabits` / `loadRuns` 回调在刷新时重新调 API——若直接返回
/// provider 的缓存值，用户点「刷新」看不到新数据（服务端刚被另一端改过）。
///
/// 写操作后不 invalidate provider：页面自己会重新拉（`_load`），invalidate 会
/// 额外触发一次无谓重建。
class HabitsHostPage extends ConsumerStatefulWidget {
  const HabitsHostPage({super.key});

  @override
  ConsumerState<HabitsHostPage> createState() => _HabitsPageState();
}

class _HabitsPageState extends ConsumerState<HabitsHostPage> {
  @override
  Widget build(BuildContext context) {
    final api = ref.watch(habitApiProvider);
    return HabitsPage(
      loadHabits: () => api.listHabits(),
      loadRuns: (filter) => api.listAllRunsWithBudget(
        days: filter.days,
        triggerReason: filter.reason?.wire,
      ),
      onTrigger: (h) => api.triggerHabit(h.id),
      onPause: (h) => api.pauseHabit(h.id),
      onResume: (h) async => api.resumeHabit(h.id),
      onArchive: (h) => api.archiveHabit(h.id),
      onCreate: (draft) async {
        final r = await api.createHabit(
          topicKey: draft.topicKey,
          acceptanceLevel: draft.acceptanceLevel,
          triggerConfig: draft.triggerConfig,
        );
        return r.patternId;
      },
      // 习惯执行产生的对话就是普通对话，直接跳过去（同 `RecentTurnsHostPage`）。
      // 带 turn 锚点：用户点的是「那一次执行」，落到那一轮而非对话末尾。
      onOpenTurn: (groupId, turnId) =>
          context.go(SpbRoutes.chat(groupId, turn: turnId)),
      // ---------- 编辑 + 按规则查记录 ----------
      //
      // 两者都只发改动字段 / 只查单条规则，见 `HabitPatch` 与 `HabitRunsPage`
      // 的类文档。
      onEdit: (h, patch) => api.patchHabit(
        h.id,
        topicKey: patch.topicKey,
        acceptanceLevel: patch.acceptanceLevel,
        triggerConfig: patch.triggerConfig,
        preferredAgentId: patch.preferredAgentId,
      ),
      loadHabitRuns: (patternId) => api.listHabitRuns(patternId),
      // ---------- 建议收件箱 ----------
      //
      // 与卡片上的接受/忽略/稍后同一套端点（`/api/chat/habit-suggestions`）。
      // 页面不持有 `HabitApi`（分层约定），故这里把三个方法传进去。
      loadSuggestions: (filter) => api.listSuggestions(filter: filter),
      resolveSuggestion: (s, action, {snooze}) => api
          .resolveSuggestion(
            s.id,
            action: action,
            // 时刻由 `HabitSnoozeOption.until` 算（UTC RFC3339）——服务端解析
            // 失败会**静默**回退冷却时长，格式错了用户只能发现「时间不对」。
            snoozeUntil: snooze?.until(DateTime.now()),
          )
          .then((_) {}),
      unresolveSuggestion: api.unresolveSuggestion,
      loadInsights: (days) => api.habitInsights(days: days),
    );
  }
}
