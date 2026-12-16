import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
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
  /// groupId → title 缓存（`/api/habits/runs` 只给 id）。
  /// 有界（[GroupTitleCache]，docs/memory-audit.md G3）。
  final _titles = GroupTitleCache();

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(habitApiProvider);
    return HabitsPage(
      loadHabits: () => api.listHabits(),
      loadRuns: (filter) async {
        // 服务端 `GET /api/habits/runs?days=&trigger_reason=` 直接筛选，
        // 且响应带 `daily_budget`（今日已用/上限）。
        final result = await api.listAllRunsWithBudget(
          days: filter.days,
          triggerReason: filter.reason?.wire,
        );
        final runs = result.items;
        // 预取涉及的 group 标题（缺失则静默）。
        await Future.wait(
          runs.map((r) async {
            final gid = r.deliveryGroupId ?? r.originGroupId;
            if (gid.isEmpty || _titles.contains(gid)) return;
            try {
              final g = await ref.read(chatApiProvider).getGroup(gid);
              _titles.remember(gid, g.title);
            } on Object catch (e) {
              // 标题查不到不该让整个列表失败（展示「未知对话」）。
              SpbLog.debug('运行记录预取对话标题失败', {
                'group_id': gid,
                'error': e.toString(),
              });
            }
          }),
        );
        return result;
      },
      groupTitleOf: (gid) => _titles.titleOf(gid),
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
