import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import '../../providers.dart';
import '../chat/agent_file_preview_actions.dart';
import '../../routing/route_paths.dart';

final _overviewWorkProvider = FutureProvider.autoDispose
    .family<ChatGroup, String>((ref, groupId) {
      ref.watch(sessionRevisionProvider);
      return ref.watch(chatApiProvider).getGroup(groupId);
    });

class WorkOverviewHostPage extends ConsumerWidget {
  const WorkOverviewHostPage({
    super.key,
    required this.groupId,
    required this.section,
    this.goalId,
    this.taskId,
  });

  final String groupId;
  final WorkDetailSection section;
  final String? goalId;
  final String? taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = _overviewWorkProvider(groupId);
    final pending = ref.watch(pendingConfirmationsProvider);
    final confirmations = pending.isLoading || pending.hasError
        ? null
        : PendingConfirmationSummary.fromItems(
            pending.requireValue.items,
            limit: ChatApi.kConfirmationsRequestLimit,
            serverTotal: pending.requireValue.total,
          );
    final localFiles = ref.watch(groupFileSummariesProvider).value?[groupId];
    return ref
        .watch(provider)
        .when(
          loading: () => Scaffold(
            appBar: AppBar(title: const Text('工作详情')),
            body: const Center(child: SpbSpinner(size: SpbSpacing.xxl)),
          ),
          error: (_, _) => Scaffold(
            appBar: AppBar(title: const Text('工作详情')),
            body: Center(
              child: TextButton(
                onPressed: () => ref.invalidate(provider),
                child: const Text('工作详情读取失败，重试'),
              ),
            ),
          ),
          data: (group) => WorkOverviewDetailPage(
            group: group,
            initialSection: section,
            goalId: goalId,
            taskId: taskId,
            confirmations: confirmations,
            confirmationsUnavailable: pending.hasError && !pending.isLoading,
            // 详情页与概览页写同一个「数据截至」：同一个聚合快照的时间锚点。
            generatedAt: ref.watch(meOverviewProvider).value?.generatedAt,
            localFiles: localFiles,
            onOpenConfirmations: () => context.push(
              Uri(
                path: SpbRoutes.confirmations,
                queryParameters: {'group': groupId},
              ).toString(),
            ),
            onOpenConversation: () => context.push(SpbRoutes.chat(groupId)),
            loadLatestTurn: () async {
              final turns = await ref
                  .read(chatApiProvider)
                  .listTurns(groupId, limit: 1);
              return turns.firstOrNull;
            },
            onOpenTurn: (turnId) =>
                context.push(SpbRoutes.chat(groupId, turn: turnId)),
            onReload: () => ref.refresh(provider.future).then<void>((_) {}),
            deliverablesBuilder: (context) => Consumer(
              builder: (context, ref, _) {
                final downloads = ref
                    .watch(downloadedFilePathsProvider(groupId))
                    .value;
                return GroupDeliverablesPanel(
                  groupId: groupId,
                  showLocalSource: true,
                  resolveLocalPath: (file) {
                    final local = downloads?[file.id];
                    return local != null &&
                            downloadedFileMatchesVersion(local.file, file)
                        ? local.path
                        : null;
                  },
                  title: '',
                  loadFiles: () => Future.microtask(
                    () =>
                        ref.refresh(groupDeliverablesProvider(groupId).future),
                  ),
                  onDownload: (file) =>
                      ref.read(downloadDeliverableProvider)(file),
                  onPreview: AgentFilePreviewActions(ref, groupId).callbacks(),
                );
              },
            ),
          ),
        );
  }
}
