import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 搜索页（接线到注入的搜索实现）。
///
/// 点击命中项 `push` 而不是 `go`：搜索页要留在栈里，从对话返回时能回到
/// 搜索结果继续看下一条。用 `go` 会替换整个栈，返回直接跳回对话列表，
/// 用户得重新搜一次。
class SearchHostPage extends ConsumerWidget {
  const SearchHostPage({super.key, this.initialQuery = ''});

  final String initialQuery;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SearchPage(
      search: ref.watch(searchChatProvider),
      initialQuery: initialQuery,
      onOpenHit: (hit) => context.push(
        // 带上 turn 锚点：命中的就是**某一轮**，跳到会话内那一轮而不是只切会话。
        SpbRoutes.chat(hit.groupId, turn: hit.turnId),
      ),
    );
  }
}
