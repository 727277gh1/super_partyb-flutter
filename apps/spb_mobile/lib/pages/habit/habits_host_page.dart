import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 习惯管理页。
///
/// 与桌面端 `HabitsHostPage` 逐字同构（除导航：移动端 `context.go` 到对话是同级
/// 推进，返回键回习惯页；桌面端两栏布局下同一动作会替换右栏内容）。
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
      // 习惯执行产生的对话就是普通对话，直接跳过去（带 turn 锚点：用户点的
      // 是「那一次执行」，落到那一轮而非对话末尾）。
      onOpenTurn: (groupId, turnId) =>
          context.go(SpbRoutes.chat(groupId, turn: turnId)),
      // 编辑 + 按规则查记录：与桌面端逐字同构。
      onEdit: (h, patch) => api.patchHabit(
        h.id,
        topicKey: patch.topicKey,
        acceptanceLevel: patch.acceptanceLevel,
        triggerConfig: patch.triggerConfig,
        preferredAgentId: patch.preferredAgentId,
      ),
      loadHabitRuns: (patternId) => api.listHabitRuns(patternId),
      // 建议收件箱 + 洞察摘要：与桌面端逐字同构（同一套端点与同一页面）。
      loadSuggestions: (filter) => api.listSuggestions(filter: filter),
      resolveSuggestion: (s, action, {snooze}) => api
          .resolveSuggestion(
            s.id,
            action: action,
            snoozeUntil: snooze?.until(DateTime.now()),
          )
          .then((_) {}),
      unresolveSuggestion: api.unresolveSuggestion,
      loadInsights: (days) => api.habitInsights(days: days),
    );
  }
}
