import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import 'archive_actions.dart';
import '../../routing/route_paths.dart';

/// 首页：对话列表。
///
/// 管理动作（改名/归档/删除）交给 `groupActionProvider`（异常 → 用户可读提示
/// 的翻译在那里）。长按条目打开菜单。
///
/// 新建对话直接调 `api.createGroup`：它只有「拿到 ChatGroup 或抛错」一种结果，
/// 没有 `groupActionProvider` 那种多结果语义需要归一化。导航复用 `onOpenGroup`
/// （见桌面端同一处的说明）。
class ConversationListHostPage extends ConsumerWidget {
  const ConversationListHostPage({
    super.key,
    required this.isActive,
    required this.showWorkOverview,
  });

  final bool isActive;
  final bool showWorkOverview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(chatApiProvider);
    final pending = isActive ? ref.watch(pendingConfirmationsProvider) : null;
    // 刷新/切换账号时 AsyncValue 可能保留旧数据，此处只接受本次成功结果。
    final pendingSummary =
        pending == null || pending.isLoading || pending.hasError
        ? null
        : PendingConfirmationSummary.fromItems(
            pending.requireValue,
            limit: ChatApi.kConfirmationsRequestLimit,
          );
    // 本地交付物统计快照（与桌面端同构）：未加载完/失败时给 null（文件条
    // 不显示，不阻断列表）。加载完成后 provider 发新值，本 widget 重建。
    final fileSummaries = ref.watch(groupFileSummariesProvider).value;
    // agent_id → 名称（服务端 group 列表不带 agent_name，见 `agentNamesProvider`）。
    // 未加载完/失败时给 null：页面回退显示 id，列表不因这条展示细节而阻断。
    final agentNames = ref.watch(agentNamesProvider).value;
    final userId = ref.watch(currentUserIdProvider).value;
    final controller = userId == null || userId.isEmpty
        ? null
        : ref.watch(chatStreamControllerProvider(userId));
    return KeyedSubtree.wrap(
      GroupListPage(
        api: api,
        isActive: isActive,
        showWorkOverview: showWorkOverview,
        overviewGoalUpdates: showWorkOverview ? controller?.goalUpdates : null,
        turnController: controller,
        onOpenTurn: (groupId, turnId) =>
            context.push(SpbRoutes.chat(groupId, turn: turnId)),
        onOpenWorkOverview: () => context.go(SpbRoutes.workOverview),
        onOpenConversationList: () => context.go(SpbRoutes.conversations),
        onOpenWorkDetail: (group, section, {task}) =>
            context.push(SpbRoutes.overviewWork(group.id, section, task: task)),
        onOpenOverviewConfirmations: (confirmation) => context.push(
          confirmation == null
              ? SpbRoutes.confirmations
              : Uri(
                  path: SpbRoutes.confirmations,
                  queryParameters: {'id': confirmation.id},
                ).toString(),
        ),
        // group 变更实时增量更新（新建/删除/归档/改名）。
        //
        // 列表页自己无法收到事件：它不持有 SSE 连接（连接由对话页 `start()`
        // 建立）。本 provider 用 `ensureConnected` 确保连接在，再转发变更流
        // ——详见 provider 文档。
        groupUpdates: ref.watch(groupUpdatesProvider),
        onOpenGroup: (group) => context.go(SpbRoutes.chat(group.id)),
        onGroupAction: ref.watch(groupActionProvider),
        // 结项快照的两个客户端能力（与桌面端同构，实现差异在下面的方法里）。
        onOpenSnapshotSite: openSnapshotSite,
        onSaveSnapshot: saveSnapshotFile,
        groupFileSummary: fileSummaries == null
            ? null
            : (groupId) => fileSummaries[groupId],
        agentNameOf: agentNames == null ? null : (id) => agentNames[id],
        onSearch: () {
          if (showWorkOverview) {
            context.push(SpbRoutes.search);
          } else {
            context.go(SpbRoutes.search);
          }
        },
        onOpenConfirmations: () => context.go(SpbRoutes.confirmations),
        pendingConfirmationCount: pendingSummary?.total ?? 0,
        pendingConfirmations: pendingSummary,
        pendingConfirmationsUnavailable:
            pending != null && pending.hasError && !pending.isLoading,
        onRefreshConfirmations: () =>
            ref.invalidate(pendingConfirmationsProvider),
        // 工作台（小程序 BFF）只有移动端接——它是为小程序/移动端做的投影层。
        onOpenWorks: () => context.push(SpbRoutes.works),
        // 习惯：两端都接（端点与页面都是共享的，见 `spb_features` 的 `HabitsPage`）。
        onOpenHabits: () => context.push(SpbRoutes.habits),
        // 记忆：与习惯并列（同属「对话的衍生视图」），两端都接。
        onOpenMemories: () => context.push(SpbRoutes.memories),
        // 全局设置：两端都接。
        //
        // 窄屏进 `≡` 菜单（`menu-group-list-settings`）、宽屏常驻图标
        // （`group-list-settings`）——由 `GroupListPage` 按宽度分档。用 `push`
        // 而不是 `go`：设置是整屏页，返回要回到列表原样（滚动位置不丢）。
        onOpenSettings: () => context.push(SpbRoutes.settings),
        // 对话列表缓存（issue #26 切片 A）。与桌面端同构，理由见桌面端 router 注释：
        // userId 必须走本地优先的 `cachedUserIdProvider`，否则断网时拿不到 userId、
        // 回落失效（而断网正是本功能要覆盖的场景）。
        cache: ref.watch(groupCacheStoreProvider),
        userId: ref.watch(cachedUserIdProvider).value,
        // 无归属入口（§6.7）：个人助手页（§11.24），独立整屏、进入后自动开麦。
        //
        // ## 为什么移动端需要它
        //
        // 此前 `/overlay` 与 `/quick-capture` 两条路由都注册了、页面与测试也在，
        // 但**没有任何导航调用点**——用户碰不到（桌面端靠 Alt+Space 与托盘，
        // 移动端没有快捷键也没有托盘）。移动端只能从列表页进入。
        //
        // 后来 `/quick-capture` 那条被彻底删除（无导航点且功能是它的子集），
        // 本入口就是**唯一**导航入口。
        //
        // 曾经指向 `/overlay`（带附件的快速输入窗）：本入口的语义是「跟助手
        // 对话」，而助手页自己就是整屏页，多绕一层悬浮窗只会让人以为没有这个
        // 页面。快速输入窗仍有入口（系统分享 / 快捷磁贴）。
        //
        // 用 `push` 而非 `go`：整屏临时页，`go` 会把它替进列表所在的分支栈，
        // 返回时列表的滚动位置会丢。
        onOpenAssistant: () => context.push(SpbRoutes.handsFree),
        // 不需要 userId：身份来自网关注入的 `X-User-ID`，请求体里没有 user_id。
        onCreateGroup: (title) => api.createGroup(title: title),
        // 新建入口用 FAB（＋）：桌面端靠 AppBar 图标，移动端靠拇指可达的 FAB。
        // 显式声明而不是让页面读平台（`flutter test` 的 defaultTargetPlatform
        // 恒为 android，桌面用例会跑错分支，见 `GroupListPage.createInFab` 文档）。
        createInFab: true,
      ),
      ref.watch(sessionRevisionProvider),
    );
  }
}
