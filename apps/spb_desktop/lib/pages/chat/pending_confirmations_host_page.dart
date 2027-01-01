import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 跨 group 待确认收件箱（桌面端，语义同移动端 `PendingConfirmationsHostPage`）。
///
/// 所属对话标题由服务端内联（`GET /chat/confirmations` 的 `group_title`）。
/// **不要**在这里逐条 `getGroup` 预取：那会把列表渲染挂在 N 个请求上。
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
        final items = (await pending).items;
        // 深链定位到具体确认卡 / 对话时本地过滤（不额外发请求）。
        return items
            .where(
              (item) =>
                  (widget.confirmationId == null ||
                      item.id == widget.confirmationId) &&
                  (widget.groupId == null || item.groupId == widget.groupId),
            )
            .toList();
      },
      // 待确认事项属于**某一轮**：带锚点进去才能直接看到它上下文。
      onOpenGroup: (groupId, turnId) =>
          context.push(SpbRoutes.chat(groupId, turn: turnId)),
      onResolve: (c, action) async {
        await api.resolveConfirmation(c.groupId, c.id, action: action);
        if (mounted) ref.invalidate(pendingConfirmationsProvider);
        ref.invalidate(meOverviewProvider);
      },
    );
  }
}
