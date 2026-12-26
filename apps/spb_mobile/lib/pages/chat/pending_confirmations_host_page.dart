import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 跨 group 待确认收件箱（移动端，语义同桌面端 `PendingConfirmationsHostPage`）。
class PendingConfirmationsHostPage extends ConsumerStatefulWidget {
  const PendingConfirmationsHostPage({
    super.key,
    this.confirmationId,
    this.groupId,
  });

  final String? confirmationId;
  final String? groupId;

  @override
  ConsumerState<PendingConfirmationsHostPage> createState() =>
      _PendingConfirmationsPageState();
}

class _PendingConfirmationsPageState
    extends ConsumerState<PendingConfirmationsHostPage> {
  /// groupId → title 缓存（有界，[GroupTitleCache]，docs/memory-audit.md G3）。
  /// 与桌面端同构：预取只查缺的，淘汰只导致下次重新拉取。
  final _titles = GroupTitleCache();
  bool _initialFetch = true;

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(chatApiProvider);
    ref.listen(pendingConfirmationsProvider, (_, _) {});
    return PendingConfirmationsPage(
      initialConfirmationId: widget.confirmationId,
      groupId: widget.groupId,
      queryLimit: ChatApi.kConfirmationsRequestLimit,
      fetch: () async {
        final pending = _initialFetch
            ? ref.read(pendingConfirmationsProvider.future)
            : ref.refresh(pendingConfirmationsProvider.future);
        _initialFetch = false;
        final items = await pending;
        final ids = items
            .where(
              (item) =>
                  (widget.confirmationId == null ||
                      item.id == widget.confirmationId) &&
                  (widget.groupId == null || item.groupId == widget.groupId),
            )
            .map((item) => item.groupId)
            .toSet();
        await Future.wait(
          ids.where((id) => id.isNotEmpty && !_titles.contains(id)).map((
            id,
          ) async {
            try {
              final group = await api.getGroup(id);
              _titles.remember(id, group.title);
            } on SpbError catch (error) {
              SpbLog.debug('待确认卡片预取对话标题失败', {
                'group_id': id,
                'error': error.toString(),
              });
            }
          }),
        );
        return items;
      },
      groupTitleOf: (gid) => _titles.titleOf(gid),
      // 待确认事项属于**某一轮**：带锚点进去才能直接看到它上下文。
      onOpenGroup: (groupId, turnId) =>
          context.push(SpbRoutes.chat(groupId, turn: turnId)),
      onResolve: (c, action) async {
        await api.resolveConfirmation(c.groupId, c.id, action: action);
        if (mounted) ref.invalidate(pendingConfirmationsProvider);
      },
    );
  }
}
