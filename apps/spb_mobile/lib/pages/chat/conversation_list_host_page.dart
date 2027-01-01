import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_ui/spb_ui.dart';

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
class ConversationListHostPage extends ConsumerStatefulWidget {
  const ConversationListHostPage({
    super.key,
    required this.isActive,
    required this.showWorkOverview,
  });

  final bool isActive;
  final bool showWorkOverview;

  @override
  ConsumerState<ConversationListHostPage> createState() =>
      _ConversationListHostPageState();
}

class _ConversationListHostPageState
    extends ConsumerState<ConversationListHostPage> {
  @override
  void initState() {
    super.initState();
    _refreshPendingOnActivate();
  }

  @override
  void didUpdateWidget(covariant ConversationListHostPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) _refreshPendingOnActivate();
  }

  /// 回到列表页时刷新待确认计数。
  ///
  /// 壳（桌面侧栏 / 移动抽屉）也读待确认计数，`pendingConfirmationsProvider`
  /// 不再随列表卸载而 autoDispose 释放；故显式失效一次，保住「无确认事件也要
  /// 在返回列表时重新读取」的新鲜度（此前由 autoDispose 重建顺带完成）。
  /// 只在已有缓存值（非首帧 loading）时失效：应用启动首帧由 provider 自己拉取，
  /// 这里再失效会白发两次请求。
  void _refreshPendingOnActivate() {
    if (!widget.isActive) return;
    if (ref.read(pendingConfirmationsProvider).hasValue) {
      // 在 build 阶段直接 invalidate 不会触发重算（Riverpod 3 的调度），
      // 排到帧后执行。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.invalidate(pendingConfirmationsProvider);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(chatApiProvider);
    final pending = widget.isActive
        ? ref.watch(pendingConfirmationsProvider)
        : null;
    // 概览页的权威计数：只在概览模式且页面可见时订阅（离开即释放）。
    // 留整个 AsyncValue：`.value` 拿不到「请求失败」与「旧服务端 404」的区别
    // （两者都是 null），口径行要分开写（「计数未核实」/ 退回窗口口径）。
    final meOverviewState = widget.isActive && widget.showWorkOverview
        ? ref.watch(meOverviewProvider)
        : null;
    final meOverview = meOverviewState?.value;
    // 刷新/切换账号时 AsyncValue 可能保留旧数据，此处只接受本次成功结果。
    final pendingSummary =
        pending == null || pending.isLoading || pending.hasError
        ? null
        : PendingConfirmationSummary.fromItems(
            pending.requireValue.items,
            limit: ChatApi.kConfirmationsRequestLimit,
            serverTotal: pending.requireValue.total,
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
    // 概览「更多」的一行提示：只用**单次请求**能给的事实（通知未读）。
    // 同步待确认与自动任务要逐工作请求（N+1），故不在这里拼（见 §6.120）。
    final noticeUnread = meOverviewState == null
        ? 0
        : (ref.watch(noticeUnreadProvider).value ?? 0);
    return KeyedSubtree.wrap(
      GroupListPage(
        api: api,
        isActive: widget.isActive,
        showWorkOverview: widget.showWorkOverview,
        overviewGoalUpdates: widget.showWorkOverview
            ? controller?.goalUpdates
            : null,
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
        draftTextOf: ChatDraftStore.instance.textOf,
        onSearch: () {
          if (widget.showWorkOverview) {
            context.push(SpbRoutes.search);
          } else {
            context.go(SpbRoutes.search);
          }
        },
        onOpenConfirmations: () => context.go(SpbRoutes.confirmations),
        meOverview: meOverview,
        meOverviewUnavailable:
            meOverviewState != null &&
            meOverviewState.hasError &&
            !meOverviewState.isLoading,
        moreHints: {if (noticeUnread > 0) '通知中心': '$noticeUnread 条未读'},
        // 轮次终态 / 目标快照更新时服务端计数已变：失效聚合快照（不这样做，
        // hero 的数字会一直停在打开页面那一刻，直到用户手动下拉）。
        onOverviewStale: () => ref.invalidate(meOverviewProvider),
        onOpenGroupId: (groupId) => context.go(SpbRoutes.chat(groupId)),
        onOpenNotices: () => context.push(SpbRoutes.notices),
        pendingConfirmationCount: pendingSummary?.total ?? 0,
        pendingConfirmations: pendingSummary,
        pendingConfirmationsUnavailable:
            pending != null && pending.hasError && !pending.isLoading,
        onRefreshConfirmations: () {
          ref.invalidate(pendingConfirmationsProvider);
          ref.invalidate(meOverviewProvider);
        },
        // 低频入口（工作台 / 习惯 / 记忆 / 用户孪生 / 个人助手 / 设置）
        // **不再**传给列表页：它们已收进左缘抽屉（`SpbMobileShell`）。两处
        // 都给会让同一入口在抽屉与 `≡` 菜单里各出现一次，而移动端的 `≡`
        // 菜单本来就是为了「放不下的一堆入口」而存在的临时办法。
        // 列表页的 AppBar 因此只剩「待确认 / 搜索」两个与当前列表直接相关
        // 的动作 + FAB 新建，leading 让给抽屉的汉堡按钮。
        leading: const SpbDrawerButton(),
        // 对话列表缓存（issue #26 切片 A）。与桌面端同构，理由见桌面端 router 注释：
        // userId 必须走本地优先的 `cachedUserIdProvider`，否则断网时拿不到 userId、
        // 回落失效（而断网正是本功能要覆盖的场景）。
        cache: ref.watch(groupCacheStoreProvider),
        userId: ref.watch(cachedUserIdProvider).value,
        // 个人助手（`/hands-free`）的入口在抽屉里（`mobile_nav` 的
        // `mobileNavAssistant`）：此前它挂在列表的 `≡` 菜单上，抽屉替换菜单后
        // 由抽屉接管，故这里不再传 `onOpenAssistant`。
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
