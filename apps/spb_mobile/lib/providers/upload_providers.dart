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
// 与桌面端同名同构（装配逻辑见桌面端 providers.dart 的说明）：把 ChatApi/UfsApi
// 适配成回传用例的四个窄接口（适配器在 domain 共用）。差异只在目录来源——
// 移动端是固定的沙箱路径，没有「用户重选目录」的问题。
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

/// 通知器工厂（把当前用户 id 绑进去，见桌面端同名 Provider 的说明）。
final uploadNotifierFactoryProvider = Provider<UploadNotifier Function(String)>(
  (ref) {
    final api = ref.watch(chatApiProvider);
    return (String userId) => ChatApiUploadNotifier(api, userId);
  },
);

/// 本地文件读取器工厂（与桌面端同名；移动端目录恒定，但保留工厂形态
/// 让两端动作 provider 逐字一致，差异只留在目录来源）。
final uploadFileReaderFactoryProvider =
    Provider<LocalFileReader Function(String)>((ref) {
      return (String localRoot) => LocalFileSink(localRoot);
    });

/// 回传是否在途（与桌面端同名同构；移动端无托盘，但保留状态供 UI 禁用按钮）。
final uploadInFlightProvider = NotifierProvider<UploadInFlightNotifier, bool>(
  UploadInFlightNotifier.new,
);

/// 回传在途状态（与桌面端同名同构）。
class UploadInFlightNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) {
    if (state == value) return;
    state = value;
  }
}

/// 扫描本地改动（回传第一步）。
final scanDirtyFilesActionProvider = Provider<ScanDirtyFilesAction>((ref) {
  return () async {
    final settings = await ref.read(loadSyncSettingsProvider)();
    final root = settings.localRoot;
    if (root == null || root.trim().isEmpty) {
      throw const PlatformError('未找到可用的同步目录');
    }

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

/// 回传**选中的**本地改动（第二步）。
///
/// `finally` 复位在途状态（异常路径也复位，同桌面端）。
final uploadChangesActionProvider = Provider<UploadChangesAction>((ref) {
  return (Set<String> only) async {
    ref.read(uploadInFlightProvider.notifier).set(true);
    try {
      final settings = await ref.read(loadSyncSettingsProvider)();
      final root = settings.localRoot;
      if (root == null || root.trim().isEmpty) {
        throw const PlatformError('未找到可用的同步目录');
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
// 与桌面端同名同构（服务端只有按 group 的端点，即时刷新靠 todo.changed；
// 见桌面端 `loadSyncReviewsActionProvider` 的说明）。

/// 拉取待确认同步项（跨 group 聚合）。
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
