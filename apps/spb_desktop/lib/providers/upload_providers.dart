import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';
import 'chat_providers.dart';
import 'identity_providers.dart';
import 'storage_providers.dart';
import 'sync_settings_providers.dart';

// ==================== 交付物回传 ====================
//
// 自动同步永远是 UFS → 本地单向；回传是**显式**的本地 → agent 通道。
// 编排在 DeliverableUploadUseCase（domain），这里只接线：把 ChatApi/UfsApi
// 适配成四个窄接口（适配器在 domain 共用，见 deliverable_upload_adapters.dart）。
// 语义与设计决策见 docs/deliverable-upload-and-conflict.md。

/// 上传发送器（ufs-upload）。
final uploadSenderProvider = Provider<UploadSender>((ref) {
  return ChatApiUploadSender(ref.watch(chatApiProvider));
});

/// quick-capture 附件链发送器（413 兜底）。
final uploadQuickCaptureSenderProvider = Provider<QuickCaptureSender>((ref) {
  return ChatApiQuickCaptureSender(ref.watch(chatApiProvider));
});

/// 远端 workspace 清单 + 下载（etag 预检与冲突物化用）。
final uploadRemoteWorkspaceProvider = Provider<RemoteWorkspace>((ref) {
  return UfsRemoteWorkspace(ref.watch(ufsApiProvider));
});

/// 通知器工厂：把当前用户 id 绑进去（`/users/:uid/chat/messages` 要它）。
///
/// 用工厂而不是直接 Provider：userId 是**异步**解析的（`GET /api/auth/me`），
/// 而 Riverpod 的 Provider 构建是同步的。用工厂把「等 userId」留在动作里，
/// 失败时错误信息就是认证错误本身（可诊断），而不是一个「userId 为空」的
/// 二手错误（与 issue #2 同源的陷阱）。
final uploadNotifierFactoryProvider = Provider<UploadNotifier Function(String)>(
  (ref) {
    final api = ref.watch(chatApiProvider);
    return (String userId) => ChatApiUploadNotifier(api, userId);
  },
);

/// 本地文件读取器工厂（回传脏检测与上传都要读用户改过的文件）。
///
/// ## 为什么是工厂而不是直接给一个 `LocalFileSink`
///
/// 本地根可能变（用户重选目录）。若在这里捕获一次，回传会把改动传到
/// **上一个**目录（同 [runSyncActionProvider] 的说明）。工厂让调用方在
/// 读完最新设置后再构造，根总是新鲜的。
final uploadFileReaderFactoryProvider =
    Provider<LocalFileReader Function(String)>((ref) {
      return (String localRoot) => LocalFileSink(localRoot);
    });

/// 回传是否在途。
///
/// 与 [syncInFlightProvider] 分开：两者语义不同（上行 / 下行），合并会让
/// 「回传中」错误地显示成「同步中」（托盘提示读的是后者）。
final uploadInFlightProvider = NotifierProvider<UploadInFlightNotifier, bool>(
  UploadInFlightNotifier.new,
);

/// 回传在途状态（与 [SyncInFlightNotifier] 同构）。
class UploadInFlightNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) {
    if (state == value) return;
    state = value;
  }
}

/// 扫描本地改动（回传第一步：只读，不改任何东西）。
///
/// ## 为什么扫描没有在途状态
///
/// 纯本地只读（逐文件读字节 + 算 hash），无副作用、无网络。真正需要防重入的
/// 是**提交**（[uploadChangesActionProvider]）——它会覆盖远端。
final scanDirtyFilesActionProvider = Provider<ScanDirtyFilesAction>((ref) {
  return () async {
    // 每次都重新读设置：用户可能刚在设置页改了目录/范围/过滤。
    final settings = await ref.read(loadSyncSettingsProvider)();
    final root = settings.localRoot;
    if (root == null || root.trim().isEmpty) {
      throw const PlatformError('请先选择同步目录');
    }

    // 状态键与范围绑定：范围决定本地布局（workspace 有 `{gid}/` 前缀），
    // 传错会把单 group 的文件按 workspace 解析（见 uploadTargetFor）。
    final stateKey = syncStateKeyFor(settings.scope.toScope());
    final state = await ref.read(syncStateStoreProvider).load(stateKey);

    return scanLocalDirtyFiles(
      reader: ref.read(uploadFileReaderFactoryProvider)(root),
      state: state,
      filter: settings.filter,
      stateKey: stateKey,
    );
  };
});

/// 回传**选中的**本地改动（第二步：覆盖远端 + 通知 agent）。
///
/// `finally` 复位在途状态：异常路径也复位（同 [runSyncActionProvider]），
/// 否则一次失败会让按钮永久停在「回传中…」。
final uploadChangesActionProvider = Provider<UploadChangesAction>((ref) {
  return (Set<String> only) async {
    ref.read(uploadInFlightProvider.notifier).set(true);
    try {
      final settings = await ref.read(loadSyncSettingsProvider)();
      final root = settings.localRoot;
      if (root == null || root.trim().isEmpty) {
        throw const PlatformError('请先选择同步目录');
      }

      // 通知消息要 userId；解析失败（未登录/网络）就直接失败，不做空串兜底。
      final userId = await ref.read(currentUserIdProvider.future);

      final useCase = DeliverableUploadUseCase(
        reader: ref.read(uploadFileReaderFactoryProvider)(root),
        stateStore: ref.read(syncStateStoreProvider),
        remote: ref.read(uploadRemoteWorkspaceProvider),
        uploader: ref.read(uploadSenderProvider),
        quickCapture: ref.read(uploadQuickCaptureSenderProvider),
        notifier: ref.read(uploadNotifierFactoryProvider)(userId),
        userId: userId,
      );

      return await useCase.run(
        scope: settings.scope.toScope(),
        filter: settings.filter,
        only: only,
      );
    } finally {
      ref.read(uploadInFlightProvider.notifier).set(false);
    }
  };
});

// ==================== 待确认同步项（groupsync 挂起队列）====================
//
// 服务端只有**按 group** 的 `GET /chat/groups/:gid/workspace-sync/reviews`，
// 没有跨 group 聚合端点（对照 `/chat/confirmations` 那个扁平列表）。故这里按
// 【同步范围】拼出 group 清单，交给 domain 的 `collectWorkspaceSyncReviews`
// 并发查询；设置页的区块定时轮询 + `todo.changed`（`todoChangesProvider`）
// 即时重拉。

/// 拉取待确认同步项（跨 group 聚合）。
///
/// ## 为什么每次都重读设置
///
/// 范围（全部 / 勾选若干）可能刚被改过。捕获旧值会去查用户已经不关心的
/// 对话（与 [scanDirtyFilesActionProvider] 同一理由）。
///
/// ## 为什么还要额外查一次 group 列表
///
/// 两个用途：范围是「全部」时它就是查询清单；范围是「勾选若干」时它是**标题**
/// 来源（reviews 响应里没有 group 标题，也不含 `group_id`）。勾选但不在列表里的
/// group（已被删 / 超出分页）用空标题——UI 退化成只显示路径，而不是编造标题。
///
/// ⚠️ 已知边界：`listGroups` 一次最多取 200 个对话，故「全部对话」范围下
/// 第 201 个及以后的对话的待确认项查不到。同步本身没有这个上限（它按 UFS
/// 前缀枚举），所以这是本功能的覆盖缺口而不是同步缺口——真要补须先有跨 group
/// 的 reviews 端点，或先分页取全量清单（服务端暂无该端点）。
final loadSyncReviewsActionProvider = Provider<LoadSyncReviewsAction>((ref) {
  return ({bool Function()? isCancelled}) async {
    if (isCancelled?.call() ?? false) {
      return const WorkspaceSyncReviewsSnapshot();
    }
    final settings = await ref.read(loadSyncSettingsProvider)();
    final api = ref.read(chatApiProvider);
    final scope = settings.scope;

    final all = await api.listGroups(limit: 200);
    if (isCancelled?.call() ?? false) {
      return const WorkspaceSyncReviewsSnapshot();
    }
    final titles = {for (final g in all) g.id: g.title};

    final groups = scope.allGroups
        ? [
            for (final g in all)
              WorkspaceSyncReviewGroup(id: g.id, title: g.title),
          ]
        : [
            for (final id in scope.groupIds)
              WorkspaceSyncReviewGroup(id: id, title: titles[id] ?? ''),
          ];

    // 逐 group 按网关稳态配额节流（见 workspaceSyncReviewsFetchInterval）：
    // 不再一次性并发打完，也不占满 burst，避免同 IP 的语音/聊天请求被 429。
    return collectWorkspaceSyncReviews(
      groups: groups,
      fetch: api.listWorkspaceSyncReviews,
      concurrency: 1,
      minFetchInterval: workspaceSyncReviewsFetchInterval,
      isCancelled: isCancelled,
    );
  };
});

/// 处理一条待确认项（同步 / 忽略）。
final resolveSyncReviewActionProvider = Provider<ResolveSyncReviewAction>((
  ref,
) {
  final api = ref.watch(chatApiProvider);
  return (WorkspaceSyncReviewEntry entry, WorkspaceSyncReviewAction action) =>
      api.resolveWorkspaceSyncReview(
        groupId: entry.groupId,
        reviewId: entry.review.id,
        revision: entry.review.revision,
        action: action,
      );
});

/// 本对话的「待确认同步项」（待办面板的「工作区待处理」分区 + 待办徽标共用）。
///
/// ## 为什么由 provider 取数而不是面板自己拉
///
/// 两个消费者要**同一份**数据：面板只在被切到的 tab 里才构建
/// （`ChatSidebar` 惰性加载），而徽标在用户还没打开面板时就必须是对的。
/// 故取数放在这里，页面 watch 一次，两者读同一个状态。
///
/// ## 三条失效来源（都由 [SyncTodoFeed] 负责）
///
/// 首拉、15 秒轮询、`todo.changed`（群级通知，只认本 group）。轮询**不删**：
/// 事件是 Transient，断线/切后台会丢（服务端注释原话：丢失只是晚一轮）。
///
/// ## 与设置页那个区块的关系
///
/// 设置页的 `WorkspaceSyncReviewsSection` 查的是**同步范围**（跨 group 聚合），
/// 这里查的是**当前对话**。真源是同一个端点，只是范围不同；两处都保留轮询，
/// 因为各自的入口可能在不同页面打开。
///
/// ## 为什么拆成两个 provider
///
/// 数据流（[groupSyncTodoProvider]）给页面渲染；feed 实例本身给「重试」用
/// ——重拉改成 `invalidate` provider 会让徽标与面板短暂退回「加载中」，
/// 直接 `feed.refresh()` 不会。
final groupSyncTodoFeedProvider = Provider.autoDispose
    .family<SyncTodoFeed, String>((ref, groupId) {
      final api = ref.watch(chatApiProvider);
      final changes = ref.watch(todoChangesProvider);
      final feed = SyncTodoFeed(
        groupId: groupId,
        fetch: () => api.listWorkspaceSyncReviews(groupId),
        todoChanges: changes,
      );
      ref.onDispose(() => unawaited(feed.dispose()));
      // 页面卸载（最后一个监听者消失）→ 立刻停表并退订事件，不等 autoDispose
      // 的惰性回收：widget 测试在树销毁后立即检查未取消的 Timer，晚一步就红；
      // 生产上则避免「页面已经不在却还在每 15 秒打一次 HTTP」。
      ref.onCancel(feed.stop);
      ref.onResume(() => unawaited(feed.start()));
      unawaited(feed.start());
      return feed;
    });

/// 「工作区待处理」的状态流（被 [groupSyncTodoProvider] 转发给页面）。
final groupSyncTodoProvider = StreamProvider.autoDispose
    .family<SyncTodoFeedState, String>((ref, groupId) {
      return ref.watch(groupSyncTodoFeedProvider(groupId)).changes;
    });
