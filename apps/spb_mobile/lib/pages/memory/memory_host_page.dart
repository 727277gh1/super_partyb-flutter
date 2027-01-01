import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 用户记忆页。
///
/// 与 [HabitsPage] 同一装配取向：页面只收回调，HTTP 与错误翻译在这里完成。
///
/// ## 来源对话标题由服务端内联
///
/// `GET /api/memories` 批量补 `sourceGroupTitle`（服务端
/// `queries.BatchChatGroupTitles`），页面直接用 [UserMemory.sourceGroupTitle]。
/// **不要**在这里逐条 `getGroup` 补标题：那会把列表渲染挂在 N 个请求上
/// （16 个来源群实测阻塞首屏 4–11s），而且判重在 await 之前会重复请求同一个群。
class MemoryHostPage extends ConsumerStatefulWidget {
  const MemoryHostPage({super.key});

  @override
  ConsumerState<MemoryHostPage> createState() => _MemoriesPageState();
}

class _MemoriesPageState extends ConsumerState<MemoryHostPage> {
  @override
  Widget build(BuildContext context) {
    final api = ref.watch(memoryApiProvider);
    return MemoryPage(
      loadMemories: (status, {int limit = kMemoryPageSize, int offset = 0}) =>
          api.listMemories(status: status, limit: limit, offset: offset),
      updateMemory: (id, {content, category, status}) => api.updateMemory(
        id,
        content: content,
        category: category,
        status: status,
      ),
      archiveMemory: api.archiveMemory,
      // 记忆的来源就是普通对话：`go` 到那一轮会让返回栈直接回到列表
      // （与习惯执行记录的 `onOpenTurn` 同一取向）。
      onOpenGroup: (gid) => context.go(SpbRoutes.chat(gid)),
    );
  }
}
