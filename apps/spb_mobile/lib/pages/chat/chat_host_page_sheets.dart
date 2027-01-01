part of 'chat_host_page.dart';

// 本文件承载对话页的**底部弹层**：交付物、待办（跨轮次确认卡聚合）与工作区
// 待处理分区。它们都是「独立 route 里的内容」，靠 `_todosTick` 哨兵跟随页面
// 重建；宿主状态 `_ChatPageState` 以参数传入（同库私有成员可见）。

Future<void> _openDeliverables(_ChatPageState s) async {
  await showModalBottomSheet<void>(
    context: s.context,
    sheetAnimationStyle: spbSheetAnimationStyle(s.context),

    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.8,
        child: GroupDeliverablesPanel(
          // groupId 变化时面板自行清空本地路径并重拉（见其类文档）。
          groupId: s.widget.groupId,
          // 弹层自带拖拽条，面板标题会与它重复；只保留工具条（刷新 + 计数）。
          title: '',
          loadFiles: () => Future.microtask(
            () => s.ref.refresh(
              groupDeliverablesProvider(s.widget.groupId).future,
            ),
          ),
          onDownload: (file) => s.ref.read(downloadDeliverableProvider)(file),
          // 应用内预览（与时间线卡片同一套能力）：交付物弹层以前只能
          // 「下载 / 跳系统程序」，而移动端只有下载——看一眼产出得先落盘
          // 再去找。这里接上与时间线同一个预览页。
          onPreview: s._agentFilePreviewCallbacks(),
          // SSE 推送新文件时 bump（见 _onItemsChanged）。
          reloadToken: s._session.deliverablesReloadToken,
        ),
      ),
    ),
  );
}

/// 打开待办底部弹层（跨轮次聚合未解决确认卡）。
///
/// ## 它解决什么（与时间线内联卡的边界）
///
/// 确认卡在时间线里已有内联渲染（`ConfirmationCard`）。本弹层不是替代，
/// 而是**跨轮次的聚合视图**：时间线里确认卡夹在对话流中，用户在手机上
/// 向上滚几屏后就看不到「还有一张卡在等我」。弹层把所有未处理的卡按轮次
/// 集中呈现，最新轮次在最上。
///
/// ## 为什么用 `showModalBottomSheet` 而不是新路由
///
/// 与 [_openSettings] / [_openGoalTasks] 同一理由：新路由会得到另一个
/// `ChatHostPage` 实例（State 不共享），`s._resolvingConfirmations` 的 busy 态
/// 与时间线内联卡就不一致了。
Future<void> _openTodos(_ChatPageState s) async {
  final tick = ValueNotifier<int>(0);
  s._todosTick = tick;
  try {
    await showModalBottomSheet<void>(
      context: s.context,
      sheetAnimationStyle: spbSheetAnimationStyle(s.context),

      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      // 必须经哨兵重建：页面 `setState` 到不了这个独立 route（见 [_todosTick]）。
      builder: (sheetContext) => ValueListenableBuilder<int>(
        valueListenable: tick,
        builder: (context, _, child) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.8,
          child: GroupTodosPanel(
            // 按轮次聚合（纯函数在领域层，见 TurnGroup 类文档）。
            turns: groupItemsByTurn(s._session.items),
            onResolveConfirmation: s._resolveConfirmation,
            resolvingIds: s._resolvingConfirmations,
            // 切 group 时清空折叠状态（旧对话的展开位置对新对话无意义）。
            reloadKey: s.widget.groupId,
            // 弹层自带拖拽条，不再重复面板标题。
            showHeader: false,
            // 「工作区待处理」分区：数据来自页面 provider（弹层是独立 route，
            // 靠 `_todosTick` 哨兵跟随刷新，见 [_bumpOpenSheets]）。
            syncSection: _syncTodoSection(
              s,
              groupItemsByTurn(s._session.items),
            ),
          ),
        ),
      ),
    );
  } finally {
    // 关掉后摘掉哨兵：否则事件会持续 bump 一个无人监听的 notifier，
    // 而 dispose 之后的写入会抛。
    s._todosTick = null;
    tick.dispose();
  }
}

/// 「工作区待处理」分区（待办弹层顶部，与确认卡分区并列）。
///
/// 与桌面端同构（见 `ChatHostPage` 在桌面端的同名方法）：groupsync 未启用时
/// 返回 null（worker 没跑，用户无从处理）；**开启但没有挂起文件**同样返回 null
/// ——注入一个空区块会让 `GroupTodosPanel` 以为「这块有内容」，从而吞掉
/// 「没有待处理的确认」占位，弹层整块变空白（最常见状态）。
///
/// ## 为什么是 `ref.read` 而不是 `ref.watch`
///
/// 本方法在**弹层的** build 里被调用（弹层是独立 route），而 `ref` 属于
/// `_ChatPageState`。`watch` 会把依赖登记到页面 element 上：provider 变化时
/// 页面重建，弹层却不会跟着重建——看起来「订阅了」，实际拿到的仍是旧值。
/// 弹层的刷新由 `_todosTick` 哨兵负责（页面 `ref.listen` 观察同一个 provider
/// 后显式转一次，见 `build` 里的说明），故这里只需读当前值。
Widget? _syncTodoSection(_ChatPageState s, List<TurnGroup> turns) {
  final state =
      s.ref.read(groupSyncTodoProvider(s.widget.groupId)).value ??
      const SyncTodoFeedState(loading: true);
  if (!state.enabled) return null;
  if (state.items.isEmpty && state.error == null) return null;
  return WorkspaceSyncTodoSection(
    items: state.items,
    enabled: state.enabled,
    loading: state.loading,
    error: state.error,
    onRetry: () =>
        s.ref.read(groupSyncTodoFeedProvider(s.widget.groupId)).refresh(),
    // 复用调用方已算好的 turns（不重复分组）。
    turnLabels: {
      for (final t in turns)
        if (t.turnId.isNotEmpty && t.userInput.isNotEmpty)
          t.turnId: t.userInput,
    },
    resolve: (review, action) => s.ref
        .read(chatApiProvider)
        .resolveWorkspaceSyncReview(
          groupId: s.widget.groupId,
          reviewId: review.id,
          revision: review.revision,
          action: action,
        ),
  );
}
