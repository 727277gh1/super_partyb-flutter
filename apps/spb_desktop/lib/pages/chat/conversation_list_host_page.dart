import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

import '../../providers.dart';
import 'archive_actions.dart';
import '../../routing/route_paths.dart';

/// 首页：对话列表。
///
/// 管理动作（改名/归档/删除）交给 `groupActionProvider`：它把领域用例的异常
/// 翻译成用户能看懂的一句话（见 provider 说明）。页面自己只负责收集意图与
/// 把权威结果反映到列表上。
///
/// ## 新建对话为什么直接调 `api.createGroup` 而不另设 provider
///
/// `groupActionProvider` 之所以存在，是因为管理动作有**多种结果语义**
/// （应用成功 / 服务端业务拒绝），需要一个 `GroupActionResult` 来承载。新建只有
/// 一种结果：拿到 [ChatGroup] 或抛错。为它单建一个 provider 只会多一层
/// 间接调用，不会带来任何翻译能力（错误文案由页面统一展示 `e.message`）。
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
    // 卡片与顶部角标共享同一次待确认查询。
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
    // 本地交付物统计快照：未加载完/失败时给空 Map（文件条不显示，不阻断列表）。
    // 加载完成后 provider 发新值，本 widget 重建，文件条自然出现。
    // 用 `.value` 而非 `watch(future)`：本页不该因快照重算而整页重建（同
    // 本文件其它 `.value` 的取向）。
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
        onOpenConversationList: () => context.go(SpbRoutes.home),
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
        //
        groupUpdates: ref.watch(groupUpdatesProvider),
        onOpenGroup: (group) => context.go(SpbRoutes.chat(group.id)),
        onOpenGroupWithList: (group, loaded) => context.go(
          SpbRoutes.chat(group.id),
          extra: (groups: loaded, revision: ref.read(sessionRevisionProvider)),
        ),
        onGroupAction: ref.watch(groupActionProvider),
        // 结项快照的两个客户端能力：打开站点（浏览器）、保存下载字节。
        //
        // ## 为什么都在这里拼而不是页面里
        //
        // 页面（`spb_features`）不掌握「服务部署在哪」与「落盘到哪」——同
        // `AgentFilePreviewCallbacks` 的取向：IO 与 URL 拼装留装配层。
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
        // 工作台（小程序 BFF 投影层）。
        //
        // 桌面端与移动端接的是同一组端点（见 `providers.dart` 的说明），
        // 故这里与移动端接线同构。用 `push` 而非 `go`：工作台是从列表**深入**
        // 的一层，返回应回到对话列表并保留滚动位置。
        onOpenWorks: () => context.push(SpbRoutes.works),
        onOpenHabits: () => context.push(SpbRoutes.habits),
        // 记忆：与习惯并列，同用 `push`（从列表深入一层，返回保留滚动位置）。
        onOpenMemories: () => context.push(SpbRoutes.memories),
        // 用户孪生：与习惯/记忆同档（同为「对话的衍生视图」），用 `push`
        // 从列表深入一层，返回保留滚动位置。设置页仍保留兜底入口。
        onOpenTwin: () => context.push(SpbRoutes.twin),
        // 个人助手（§11.24）：独立整屏的对话页，进入后自动开麦。
        //
        // 曾经指向 `/overlay`（带附件的快速输入窗）：两个页面形态不同（悬浮窗
        // vs 整屏助手页），从列表进去还得再点一下「开始免手对话」才到得了助手。
        // 快速输入窗仍有入口（`Alt+Space` 与托盘「快速输入」）。
        onOpenAssistant: () => context.push(SpbRoutes.handsFree),
        // 全局设置页（两个标签：通用 = 外观 / 通知 / 个人偏好 / 桌面集成 /
        // 账号；交付物同步 = 目录 / 范围 / 过滤 / 自动同步 / 立即同步 / 回传）。
        //
        // ## 为什么必须在这里给入口
        //
        // 桌面端在托盘之外曾**没有**任何 UI 入口能到 `/settings`：托盘只有一项
        // 直达同步标签的「交付物同步…」，列表 AppBar 没有设置图标。结果是外观、
        // 个人偏好、本地清理等通用配置**在界面上不可达**。
        // `WindowRole.settings → /settings` 的映射虽然存在，但生产代码里没有
        // 任何地方调 `showWindow(WindowRole.settings)`（只有测试会）。
        //
        // 用 `go` 而非 `push`：`/settings` 是**同级**顶层页面（对话列表 ↔ 设置），
        // 不是从列表「深入」的一层（`onOpenWorks` / `onOpenHabits` 才是深入）。
        onOpenSettings: () {
          if (widget.showWorkOverview) {
            context.push(SpbRoutes.settings);
          } else {
            context.go(SpbRoutes.settings);
          }
        },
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
        // 对话列表缓存（issue #26 切片 A）：断网冷启动时回落展示已缓存的列表，
        // 而不是白屏。
        //
        // ## 为什么 userId 用 `cachedUserIdProvider`（本地优先）而不是
        // `currentUserIdProvider`
        //
        // 后者内部是 `chatApi.me()`——一次**网络请求**。断网时它必然失败，userId
        // 拿不到，缓存就无法定位自己的行 → 回落失效（而那正是本功能要覆盖的场景）。
        // `cachedUserIdProvider` 先读本地持久化副本，离线也能命中。
        //
        // 首次启动（本地无值）且断网时它返回 null，此时 `cache`/`userId` 不同时
        // 有效，页面静默不启用缓存——无行可查，也没有更优解。
        cache: ref.watch(groupCacheStoreProvider),
        userId: ref.watch(cachedUserIdProvider).value,
        // 不需要 userId：`POST /chat/groups` 的身份来自网关注入的 `X-User-ID`
        // （服务端 `chatHandlers.userID` 优先取该头），`ChatApi.createGroup` 的
        // 请求体里根本没有 user_id 字段。
        //
        // 导航不在这个闭包里做：页面创建成功后会调 `onOpenGroup`（上方已接
        // `context.go`）——「刚建的对话」与「点击某个对话」是同一个意图，
        // 共用一条导航路径，避免两处 `context.go` 指向同一目标。
        onCreateGroup: (title) => api.createGroup(title: title),
      ),
      ref.watch(sessionRevisionProvider),
    );
  }
}
