import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';

/// 用户孪生（Twin）页宿主。
///
/// 与桌面端逐字同构：页面只收回调，HTTP 与错误翻译在这里完成。
///
/// ## 为什么在这里做「装配」而不是在页面里直接拿 `TwinApi`
///
/// `spb_features` 只依赖 `spb_domain` / `spb_api` / `spb_models`，不依赖
/// Riverpod 容器（与 `MemoryHostPage` / `HabitsHostPage` 同一分工）：页面因此
/// 能在无容器、无网络的 widget test 里逐态断言。
///
/// ## 推送开关走 `ChatApi`
///
/// `twin_push_enabled` 在 `/me/preferences` 而不在 `/me/twin/*`（契约见
/// api-contract §5.2.4），故 `setPushEnabled` 转发给 `ChatApi.updatePreferences`
/// 并只提交这一个键（`ChatApi` 只拼非 null 的字段）。
class TwinHostPage extends ConsumerStatefulWidget {
  const TwinHostPage({super.key});

  @override
  ConsumerState<TwinHostPage> createState() => _TwinHostPageState();
}

class _TwinHostPageState extends ConsumerState<TwinHostPage> {
  @override
  Widget build(BuildContext context) {
    final api = ref.watch(twinApiProvider);
    final chatApi = ref.watch(chatApiProvider);
    return TwinPage(
      loadSettings: api.getSettings,
      loadPreferences: chatApi.getPreferences,
      setEnabled: api.setEnabled,
      setPushEnabled: (enabled) =>
          chatApi.updatePreferences(twinPushEnabled: enabled),
      setMatchUserGroups: api.setMatchUserGroupsEnabled,
      setProfileEnabled: api.setProfileEnabled,
      loadExplorations: () => api.listExplorations(),
      loadExploration: api.getExploration,
      decide: (id, {required String decision, String targetGroupId = ''}) =>
          api.decideExploration(
            id,
            decision: decision,
            targetGroupId: targetGroupId,
          ),
      loadProfileItems: ({String kind = ''}) =>
          api.listProfileItems(kind: kind),
      archiveProfileItem: api.archiveProfileItem,
      loadEpisodes: () => api.listEpisodes(),
      archiveEpisode: api.archiveEpisode,
      loadWatches: api.listWatches,
      createWatch:
          (
            explorationId, {
            required String targetGroupId,
            int? cadenceSeconds,
            DateTime? expiresAt,
          }) => api.createWatch(
            explorationId,
            targetGroupId: targetGroupId,
            cadenceSeconds: cadenceSeconds,
            expiresAt: expiresAt,
          ),
      archiveWatch: api.archiveWatch,
      loadDelegations: () => api.listDelegations(),
      createDelegation:
          ({
            required String domain,
            required String action,
            required String channel,
            required DateTime expiresAt,
            required String basisRef,
            Map<String, dynamic>? conditions,
            String scopeGroupId = '',
          }) => api.createDelegation(
            domain: domain,
            action: action,
            channel: channel,
            expiresAt: expiresAt,
            basisRef: basisRef,
            conditions: conditions,
            scopeGroupId: scopeGroupId,
          ),
      revokeDelegation: api.revokeDelegation,
      loadAudit: () => api.listAudit(),
      loadAutonomyPreferences: () => api.listAutonomyPreferences(),
      // 目标会话下拉取活跃对话。只取一页（上限 100）：下拉是「交接给哪个群」
      // 的便利项，不是群管理界面；群太多时用户仍可在对话列表里操作。
      loadGroups: () async {
        final groups = await chatApi.listGroups(limit: 100);
        // 目标群（关注 / 交接 / 委托作用域）排除孪生自建的探索群：
        // 探索群只在会话列表展示，与 webapp 的 GroupScopePicker 同口径。
        return [
          for (final g in twinTargetGroups(groups))
            TwinGroupOption(id: g.id, title: g.title),
        ];
      },
    );
  }
}
