import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';

/// 我的最近轮次。
//
// 身份来自网关注入的 `X-User-ID`（`/me/turns` 路径里没有 user_id）。
class RecentTurnsHostPage extends ConsumerWidget {
  const RecentTurnsHostPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(chatApiProvider);
    return MyTurnsPage(
      // 透传页面上的筛选条件（days/source/status/groupId → 服务端 query）。
      fetch: ({days, status, source, groupId}) => api.listMyTurns(
        days: days,
        status: status,
        source: source,
        groupId: groupId,
      ),
      // 关键词搜索（issue #18）。与 fetch 分开注入：两个端点的参数集不相交，
      // 合并会让「搜索时也把筛选条件发下去」变成容易顺手写出的 bug，而服务端
      // 会静默忽略它们。
      search: (query) => api.searchMyTurns(query: query),
      // 点击一行 → 弹轮次详情（issue #19）。
      //
      // 不再只是 `context.go(chat(groupId))`：那样只能跳到对话列表，
      // 用户看不到「这一轮到底发生了什么」。turnId 现在会传进来，
      // 故可以直接拉详情。
      onOpenTurn: (groupId, turnId) =>
          _showTurnDetail(context, ref, groupId, turnId),
    );
  }

  /// 弹「轮次详情」对话框。
  ///
  /// ## 为什么用对话框（桌面端）而不是底部弹层
  ///
  /// 与 AGENTS.md §6.10 的两端载体约定一致：桌面端有宽屏空间，对话框能一次
  /// 展示更多事件；移动端走底部弹层（见 `spb_mobile` 的同名方法）。
  Future<void> _showTurnDetail(
    BuildContext context,
    WidgetRef ref,
    String groupId,
    String turnId,
  ) async {
    final loader = ref.read(loadTurnDetailProvider);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('turn-detail-dialog'),
        contentPadding: EdgeInsets.zero,
        // 固定尺寸：详情是长列表，随内容撑开会让对话框抖到超出屏幕。
        content: SizedBox(
          width: 560,
          height: MediaQuery.sizeOf(dialogContext).height * 0.75,
          child: TurnDetailSheet(
            groupId: groupId,
            turnId: turnId,
            load: loader.call,
            // 不注入文件回调：下载 / 打开 / 预览的实现是 `_ChatPageState` 的
            // 私有方法（`_ensureAgentFileLocal` 等），从本页取不到；把它们
            // 提成 provider 属独立重构，不在本 issue 范围。未注入时
            // `AgentFileCard` 只渲染文件信息、不渲染菜单项（其既有约定）。
          ),
        ),
      ),
    );
  }
}
