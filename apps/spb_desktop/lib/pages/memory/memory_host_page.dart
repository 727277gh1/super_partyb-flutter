import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 用户记忆页。
///
/// 与移动端逐字同构：页面只收回调，HTTP 与错误翻译在这里完成；
/// 来源对话标题按需预取（`/api/memories` 只给 `sourceGroupId`）。
class MemoryHostPage extends ConsumerStatefulWidget {
  const MemoryHostPage({super.key});

  @override
  ConsumerState<MemoryHostPage> createState() => _MemoriesPageState();
}

class _MemoriesPageState extends ConsumerState<MemoryHostPage> {
  /// groupId → title 缓存（有界，[GroupTitleCache]，docs/memory-audit.md G3）。
  final _titles = GroupTitleCache();

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(memoryApiProvider);
    return MemoryPage(
      loadMemories:
          (status, {int limit = kMemoryPageSize, int offset = 0}) async {
            final items = await api.listMemories(
              status: status,
              limit: limit,
              offset: offset,
            );
            await Future.wait(
              items.map((m) async {
                final gid = m.sourceGroupId;
                if (gid == null || gid.isEmpty || _titles.contains(gid)) return;
                try {
                  final g = await ref.read(chatApiProvider).getGroup(gid);
                  _titles.remember(gid, g.title);
                } on Object catch (e) {
                  SpbLog.debug('记忆来源对话标题预取失败', {
                    'group_id': gid,
                    'error': e.toString(),
                  });
                }
              }),
            );
            return items;
          },
      updateMemory: (id, {content, category, status}) => api.updateMemory(
        id,
        content: content,
        category: category,
        status: status,
      ),
      archiveMemory: api.archiveMemory,
      // 来源是普通对话：`go` 到那一轮，返回栈直接回列表（与习惯 `onOpenTurn` 同）。
      onOpenGroup: (gid) => context.go(SpbRoutes.chat(gid)),
      groupTitleOf: (gid) => _titles.titleOf(gid),
    );
  }
}
