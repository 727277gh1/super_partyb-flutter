import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';
import 'auth_providers.dart';
import 'storage_providers.dart';
import 'sync_settings_providers.dart';

/// 所有下行同步共用一条队列：全量与不同 group 必须顺序读写共享状态。
/// 排队期间也保持 busy；上一轮失败不会阻断下一轮。
/// 任务开始执行时再读取设置，使用当前目录与范围。
final _syncTaskRunnerProvider =
    Provider<Future<SyncReport> Function(Future<SyncReport> Function())>((ref) {
      var tail = Future<void>.value();
      var pending = 0;
      return (task) async {
        final previous = tail;
        final done = Completer<void>();
        tail = done.future;
        pending++;
        ref.read(syncInFlightProvider.notifier).set(true);
        try {
          await previous;
          return await task();
        } finally {
          done.complete();
          pending--;
          if (ref.mounted) {
            ref.read(syncInFlightProvider.notifier).set(pending != 0);
          }
        }
      };
    });

/// 全量同步入口：托盘、设置页同步标签和定时器在途时复用同一轮结果，
/// 与定向同步通过共享队列串行执行。
final runSyncActionProvider = Provider<RunSyncAction>((ref) {
  // 单飞（single-flight）：同一时刻只允许一轮同步。
  //
  // ## 为什么必须有它（自动同步引入后）
  //
  // 现在有三个入口能触发同步：托盘「立即同步交付物」、设置页的「立即同步」、自动同步
  // 调度器。前两者靠用户手动，天然不会同时点；但自动 tick 与手动触发**可以
  // 重叠**——而 `DeliverableSyncUseCase` 会按 stateKey 读写同一份游标，
  // 两轮并发推进同一游标不安全（可能互相覆盖，导致已下载的文件被重复下载、
  // 或未下载的区间被跳过）。
  //
  // 语义选择「**复用同一个 Future**」而不是「直接跳过」：手动触发若被静默
  // 跳过，用户会看到按钮点了没反应、也没有任何进度；复用则让等待方拿到同一
  // 份结果，UI 的 busy 态自然一致。
  //
  // ## 为什么用闭包变量而不是一个 provider
  //
  // 它是「正在进行中的调用」这一**瞬态**，不需要被 watch，也不该在重建时
  // 丢失。放 provider 里反而要处理 dispose/重建的语义（重建会让在途状态
  // 凭空消失，于是单飞失效）。
  Future<SyncReport>? inFlight;

  return () {
    final existing = inFlight;
    if (existing != null) {
      SpbLog.debug('同步已在途，复用同一轮结果');
      return existing;
    }
    final future = () async {
      try {
        return await ref.read(_syncTaskRunnerProvider)(() => _runSync(ref));
      } finally {
        inFlight = null;
      }
    }();
    inFlight = future;
    return future;
  };
});

/// 同步是否在途。
///
/// 用 `NotifierProvider<bool>` 而非 `StateProvider`：后者在 Riverpod 3 已
/// 移入 `legacy.dart`（见 [authStateProvider] 的说明）。
final syncInFlightProvider = NotifierProvider<SyncInFlightNotifier, bool>(
  SyncInFlightNotifier.new,
);

/// 同步在途状态。
class SyncInFlightNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  /// 设置在途状态。
  ///
  /// 同值提前返回是**可读性冗余，不是独立防线**：Riverpod 的默认
  /// `updateShouldNotify` 就是 `previous != next`，对 `bool` 而言同值本来
  /// 就不通知订阅者（实测：连续三次 `set(false)` 零次通知）。保留它只是让
  /// 「同值不通知」这个意图在调用点可见，删掉也不会坏功能。
  void set(bool value) {
    if (state == value) return;
    state = value;
  }
}

/// 自动同步调度器（应用级单例）。
///
/// ## 为什么在装配层持有，而不是放进 `SyncSettings` 的读写里
///
/// 「什么时候该同步」是**进程生命周期**的事：它跨越设置页的打开与关闭，也
/// 必须在用户从未打开过设置页时照常工作（配置从偏好读）。放 provider 里由
/// `ProviderScope` 持有，与 `outboxQueueProvider` 同一取向。
///
/// ## 三个触发源，一个调度器
///
/// 1. 启动（`app.dart` 预热，见 `_installAutoSync`）；
/// 2. 登录态变化（登出 → `pause`，登录 → 按配置重新武装）；
/// 3. 保存设置（新配置立即生效）。
///
/// 调度器自身按 `apply` 的配置相等做幂等，故三个源反复喂同一份配置是安全的。
///
/// ## 为什么 `onDispose` 必须 dispose
///
/// 一次性 `Timer` 持有回调闭包，而闭包又持有 `ref`。不取消的话，测试里
/// `ProviderContainer.dispose()` 之后计时器仍会在到期时执行——那是
/// 「测试之间互相污染」的经典来源。
final autoSyncSchedulerProvider = Provider<AutoSyncScheduler>((ref) {
  final scheduler = AutoSyncScheduler(
    run: () async {
      // 自动轮次**不得**把错误抛给调度器之外：调度器已记日志，但这里也
      // 需要把「没有目录 / 范围配置不通」这类**配置问题**降级成 debug——
      // 它们每 15 分钟就会复现一次，用 error 级会淹没真正的故障。
      try {
        await ref.read(runSyncActionProvider)();
      } on PlatformError catch (e) {
        SpbLog.debug('自动同步跳过：配置尚不完整', {'error': e.message});
      }
    },
  );
  ref.onDispose(scheduler.dispose);
  return scheduler;
});

/// 把当前设置同步到调度器（幂等）。
///
/// ## 为什么包成 `Provider<Future<void> Function()>` 而不是一个顶层函数
///
/// 调用方有**两种 `ref`**：`app.dart` 里是 `WidgetRef`（组件的 ref），
/// 设置页的保存闭包里也是 `WidgetRef`，而本文件里是 `Ref`。Riverpod 3 的
/// 这两个类型**不互相赋值**（`WidgetRef` 不是 `Ref` 的子类型）。收成一个
/// 无参闭包后，两边都只需 `ref.read(reconcileAutoSyncProvider)()`——不必为
/// 两种 ref 各写一份实现（两份必然漂移）。
///
/// ## 为什么读 `loadSyncSettingsProvider` 而不是 watch 某个 provider
///
/// 设置的真源是**偏好 + 目录绑定**（两张表），没有单一 provider 承载它。
/// 每次现读是既有取向（`_runSync` 也这么做），且这里的调用点都在「明确的
/// 事件之后」（启动、登录、保存），不是高频路径。
///
/// ## 认证未就绪时不武装
///
/// `AuthStatus.unknown` 期间（启动读凭证的那一瞬间）发起同步会拿不到
/// token，白跑一轮并留下一条 401 日志。故只在 `authenticated` 时武装；
/// 其余状态 `pause`。
final reconcileAutoSyncProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    final scheduler = ref.read(autoSyncSchedulerProvider);
    final auth = ref.read(authStateProvider);
    if (!auth.isAuthenticated) {
      scheduler.pause();
      return;
    }
    final settings = await ref.read(loadSyncSettingsProvider)();
    // 没目录就不排程：`_runSync` 会抛「请先选择同步目录」，每轮一次纯噪音。
    if (!settings.canSync) {
      scheduler.pause();
      return;
    }
    await scheduler.apply(settings.auto);
  };
});

/// 一次「进入对话时判定是否需要同步」的结果，供页面决定是否显示提示条。
///
/// [groupId] 同时作为身份：页面据此判断「这条结果说的是不是我当前这个对话」
/// ——异步判定返回时用户可能已经切走了。
class GroupSyncCheckResult {
  const GroupSyncCheckResult({
    required this.groupId,
    required this.need,
    this.pendingCount = 0,
  });

  final String groupId;
  final GroupSyncNeed need;

  /// 本 group 待下载或待删除的条目数，按同步计划统计。
  /// 已同步版本、用户过滤掉的文件和未曾下载的远端删除记录不计入。
  /// 达到 [GroupSyncCheckResult.countCap] 后停止扫描并显示上限提示。
  final int pendingCount;

  /// 待处理条目计数上限（不含目录、未变化版本和被过滤的文件）。
  ///
  /// 500 以上对用户已是「很多」，精确值没有意义，而拉更多页只为凑数字
  /// 不值得（首次同步可能 5666 条）。
  static const int countCap = 500;

  bool get isStale => need == GroupSyncNeed.stale;
}

/// 「进入对话时判定是否需要同步」的注入点签名。
///
/// 抽成 typedef 是为了让测试 harness 能替换它——真实实现要读设置 + 打 UFS
/// 列表端点，而绝大多数对话页用例关心的是别的东西。
typedef GroupSyncCheck = Future<GroupSyncCheckResult> Function(String groupId);

/// 进入对话时检查本 group 的同步计划（只检查，不下载）。
///
/// 分页读取该 group 在用户 sinceDays 范围内的清单，按路径和 etag 与
/// workspace 状态比对。最大成功更新时间不能代表完整进度，故不用水位
/// 裁剪；扫描不依赖服务端排序。与定向下载共用 buildSyncPlan 的过滤和
/// 删除判据，避免提示「有未同步文件」但实际同步没有任何动作。
final checkGroupSyncNeedProvider =
    Provider<Future<GroupSyncCheckResult> Function(String)>((ref) {
      return (String groupId) async {
        final settings = await ref.read(loadSyncSettingsProvider)();
        if (!settings.canSync) {
          return GroupSyncCheckResult(
            groupId: groupId,
            need: GroupSyncNeed.unknown,
          );
        }

        // 勾选模式下的**范围外** group：不探测、不提示。
        //
        // ## 为什么这是正确性而不只是优化
        //
        // 「立即同步」跑的是 [SyncSingleGroupScope]，它只按 `filter` 过滤，
        // **不看** `scope`（那个 scope 在 `_runSyncSingleGroup` 里被有意
        // 绕过）。故用户勾了 3 个对话、又点开第 4 个时，若不禁这一层，
        // 提示条会邀请他下载一个他明确排除在外的对话——而他会以为那是
        // 「当前对话的产出」。
        //
        // 不提示也不丢功能：那是用户自己设的范围，手动全范围同步同样不会
        // 包含它。
        final scope = settings.scope;
        if (scope.isSelectedGroups && !scope.groupIds.contains(groupId)) {
          return GroupSyncCheckResult(
            groupId: groupId,
            need: GroupSyncNeed.unknown,
          );
        }

        if (scope.isSingleGroup) {
          SpbLog.warn('同步范围为单 group 模式，按需同步探测不可用，跳过', {'group': groupId});
          return GroupSyncCheckResult(
            groupId: groupId,
            need: GroupSyncNeed.unknown,
          );
        }
        // 单 group 模式（`SyncScopeConfig.isSingleGroup` → 运行时
        // [SyncGroupScope]）与本探测的语义**不兼容**，必须短路（issue #66）：
        //
        // 探测固定按 [SyncSingleGroupScope] 统计（状态键 `workspaceStateKey`、
        // 布局 `{root}/{gid}/…`），而单 group 模式用 [SyncGroupScope]
        // （状态键 = `groupId` 独立、布局剥掉 `{gid}/`）。若放行：
        //  1. 探测读不到该 group 的记录 → 恒判 stale，提示条常驻；
        //  2. 「立即同步」把文件写到剥掉 `{gid}/` 的布局，与常规同步的
        //     `{root}/{gid}/…` 并存成两份副本，回传目标也在两套布局间反复。
        // 该模式目前没有生产入口（设置页表单不产出它），但这正是危险所在：
        // 交叉发生时**没有任何测试会红**。这里显式短路并留 warn，保证
        // 「两套语义不交叉」是代码强制的，而不是文档约定。

        // 与定向同步一致，只应用用户的时间范围。最大成功文件时间无法
        // 证明更旧文件已同步，不能作为列表下限。
        const stateKey = workspaceStateKey;
        final state = await ref.read(syncStateStoreProvider).load(stateKey);
        final lower = effectiveCursor(
          saved: null,
          sinceDays: settings.sinceDays,
          nowUnix: nowUnix(),
        );

        final ufs = ref.read(ufsApiProvider);
        final scopeForGroup = SyncSingleGroupScope(groupId);
        var count = 0;
        const pageSize = 100;
        for (var pageNo = 1; pageNo <= 200; pageNo++) {
          final page = await ufs.listFiles(
            pathPrefix: '$workspaceGroupsPrefix$groupId',
            updatedSince: lower,
            includeDeleted: true,
            page: pageNo,
            pageSize: pageSize,
          );
          // 复用下载侧计划判据：同秒 etag 变化、旧失败项、删除、媒体和
          // 体积过滤都与实际同步一致。目录/机器产物占满一页也继续翻页。
          final plan = buildSyncPlan(
            remote: page.items,
            state: state,
            scope: scopeForGroup,
            filter: settings.filter,
          );
          count += plan.actions.length;
          if (count >= GroupSyncCheckResult.countCap) {
            return GroupSyncCheckResult(
              groupId: groupId,
              need: GroupSyncNeed.stale,
              pendingCount: GroupSyncCheckResult.countCap,
            );
          }
          if (!page.hasMore(page: pageNo, pageSize: pageSize)) {
            return GroupSyncCheckResult(
              groupId: groupId,
              need: count > 0 ? GroupSyncNeed.stale : GroupSyncNeed.upToDate,
              pendingCount: count,
            );
          }
          if (page.items.isEmpty) {
            throw const ParseError('交付物探测返回空页，但仍声明有后续数据');
          }
        }
        throw const ParseError('交付物探测分页超过 200 页，已中止');
      };
    });

/// 一轮同步的实际执行（不含在途状态管理）。
Future<SyncReport> _runSync(Ref ref) async {
  // 每次都重新读设置：用户可能刚在设置页改了目录/范围/过滤就点同步。
  // 捕获构造时的旧值会让同步按旧配置跑，而 UI 显示的是新配置。
  final settings = await ref.read(loadSyncSettingsProvider)();

  final root = settings.localRoot;
  if (root == null || root.trim().isEmpty) {
    throw const PlatformError('请先选择同步目录');
  }

  // 范围由用户配置决定（全部 / 勾选若干 / 单 group）。
  //
  // 单 group 模式没有 groupId（设置页不产出该配置），toScope 会抛可操作的
  // 错误——**不退化成「全部」**，否则用户明明关掉了「全部」却会多下整个
  // workspace（生产实测 5666 条 / 4.7 GB）。
  final scope = settings.scope.toScope();

  final ufs = ref.read(ufsApiProvider);
  final useCase = DeliverableSyncUseCase(
    ufs: ufs,
    stateStore: ref.read(syncStateStoreProvider),
    sink: LocalFileSink(root),
    downloader: UfsFileDownloader(ufs),
  );

  return useCase.run(
    scope: scope,
    filter: settings.filter,
    sinceDays: settings.sinceDays,
  );
}

/// 定向同步**一个 group**（进入对话时的「立即同步」走这里）。
///
/// ## 与 [_runSync] 的区别（两处，缺一不可）
///
/// | | [_runSync]（全范围） | 本方法 |
/// |---|---|---|
/// | 列举前缀 | 用户配置范围的全前缀 | 仅 `{gid}` 子树 |
/// | 游标 | 推进 | **不推进**（[SyncSingleGroupScope.advancesCursor]）|
///
/// ## 为什么不能直接复用用户配置的 scope
///
/// 用户可能配的是「勾选若干」或「全部」。拿那个 scope 跑就是全范围同步
/// （首次 4.7 GB），而用户只是点开了一个对话。
///
/// ## 为什么目录/过滤仍跟着用户配置
///
/// 同步到**哪里**、**哪些文件不要**（媒体/体积/`reports/tts`）是用户设定
/// 的策略，与本轮只看一个 group 无关。混用两套过滤规则会让本地目录里
/// 出现「手动同步时不会有的文件」。
Future<SyncReport> _runSyncSingleGroup(Ref ref, String groupId) async {
  final settings = await ref.read(loadSyncSettingsProvider)();

  final root = settings.localRoot;
  if (root == null || root.trim().isEmpty) {
    throw const PlatformError('请先选择同步目录');
  }

  final ufs = ref.read(ufsApiProvider);
  final useCase = DeliverableSyncUseCase(
    ufs: ufs,
    stateStore: ref.read(syncStateStoreProvider),
    sink: LocalFileSink(root),
    downloader: UfsFileDownloader(ufs),
  );

  return useCase.run(
    scope: SyncSingleGroupScope(groupId),
    filter: settings.filter,
    sinceDays: settings.sinceDays,
  );
}

/// 「立即同步本对话的交付物」（进入对话提示条上的按钮）。
///
/// 返回注入点形态（收 groupId），便于测试替掉整个动作而不碰 UFS。
typedef GroupSyncRun = Future<SyncReport> Function(String groupId);

final runGroupSyncActionProvider = Provider<GroupSyncRun>((ref) {
  final inFlight = <String, Future<SyncReport>>{};
  return (String groupId) {
    return inFlight.putIfAbsent(groupId, () async {
      try {
        return await ref.read(_syncTaskRunnerProvider)(
          () => _runSyncSingleGroup(ref, groupId),
        );
      } finally {
        // Future 由调用方等待；这里只移除已结束任务的索引。
        unawaited(inFlight.remove(groupId));
      }
    });
  };
});
