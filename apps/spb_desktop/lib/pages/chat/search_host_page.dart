import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 搜索页（接线到注入的搜索实现）。
///
/// 点击命中项跳转到该消息所属的对话——这是搜索的核心用途：找到「那句话」
/// 然后回到它的上下文里继续。
class SearchHostPage extends ConsumerWidget {
  const SearchHostPage({super.key, this.initialQuery = ''});

  final String initialQuery;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SearchPage(
      search: ref.watch(searchChatProvider),
      initialQuery: initialQuery,
      onOpenHit: (hit) => context.go(
        // 带上 turn 锚点：命中的就是**某一轮**，跳到会话内那一轮而不是只切会话。
        // 目标轮不在首屏已加载区间时，对话页会提示「不在已加载范围」
        // 而不是静默停在底部。
        SpbRoutes.chat(hit.groupId, turn: hit.turnId),
      ),
    );
  }
}
