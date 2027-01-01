import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import '../../providers.dart';
import '../../auth_browser.dart';
import '../../routing/route_paths.dart';

/// 设置页（接线到注入的设置读写与平台能力）。
///
/// ## 页面不依赖数据库 / 网络 / 平台插件
///
/// 全部通过 Provider 注入：读取/保存设置、目录选择、对话列表、本地扫描与
/// 清理。故本页在 widget test 里可以完整验证，真实实现只在生产装配里出现。
///
/// ## 为什么用 `ConsumerWidget` 就够了
///
/// 异步加载由 `SettingsPage` 自己管（它的 `initState` 里拉一次设置，加载完
/// 重建自己）。外层只做一次同步的 Provider 读取，因此不需要在这里持有状态
/// ——若在这里 `watch` 一个 FutureProvider 再重建，反而会在每次设置变化时
/// 丢掉页面内部的表单草稿。
class SettingsHostPage extends ConsumerWidget {
  const SettingsHostPage({
    super.key,
    this.initialTab = SettingsTab.general,
    this.caseRef,
  });
  final String? caseRef;

  /// 首次展示哪个标签（来自路由 `?tab=`，见 [_settingsTabFromQuery]）。
  final SettingsTab initialTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsPage(
      initialTab: initialTab,
      loadSettings: ref.watch(loadSyncSettingsProvider),
      saveSettings: (settings) async {
        await ref.read(saveSyncSettingsProvider)(settings);
        // 新配置立即生效（不必等下次启动）。
        //
        // 失败在 `reconcileAutoSync` 内部降级（读不到偏好就 pause），
        // 故这里不额外 try：保存本身已成功，排程失败不该让用户看到
        // 「保存失败」——那会让他以为设置没落盘。
        await ref.read(reconcileAutoSyncProvider)();
      },
      loadGroups: ref.watch(loadSyncGroupsProvider),
      scanGroups: ref.watch(scanLocalGroupsProvider),
      executePrune: ref.watch(executePruneProvider),
      loadDownloadedFiles: ref.watch(loadDownloadedFilesProvider),
      deleteDownloadedFiles: ref.watch(deleteDownloadedFilesProvider),
      // 走 provider 而非就地拿 caps：测试只需 override 这一个注入点就能模拟
      // 「用户选了某个目录」（真实实现里 `file_selector` 需要 GUI，本机与 CI
      // 都没有）。与移动端同名同构。
      pickDirectory: ref.watch(pickDirectoryProvider),
      voiceActivation: ref.watch(voiceActivationProvider),
      voiceSendPreferences:
          ref.watch(voiceSendPreferencesProvider).value ??
          const VoiceSendPreferences(),
      onVoiceSendModeChanged: (mode) =>
          ref.read(voiceSendPreferencesProvider.notifier).setMode(mode),
      onHandsFreeWakeChanged: (enabled) => ref
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeWakeEnabled(enabled),
      onHandsFreeTtsChanged: (enabled) => ref
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeTtsEnabled(enabled),
      onHandsFreeStatusTtsChanged: (enabled) => ref
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeStatusTtsEnabled(enabled),
      desktopInfo: DesktopIntegrationInfo(
        visible: ref.watch(desktopCapabilitiesProvider).isSupported,
        hotkeyLabel: HotkeyBinding.quickCapture.label,
      ),
      onOpenDirectory: (path) =>
          ref.read(desktopCapabilitiesProvider).revealPath(path),
      // 外观：选中即保存（不走 draft，见 SaveThemeMode 的说明）。
      loadThemeMode: ref.watch(loadThemeModeProvider),
      saveThemeMode: ref.watch(saveThemeModeProvider),
      // 个人偏好：昵称 / 头像 / 回复语言 / 默认 Agent。
      //
      // 昵称回落值取自 `/api/auth/me` 的 name（服务端已按
      // display_name → users.name → email 解析好），仅作输入框占位提示。
      // 用 `.value` 而非 `watch(future)`：本页是 ConsumerWidget，不该因
      // 「我是谁」重新加载而重建（会丢掉表单草稿）。
      loadPreferences: ref.watch(loadUserPreferencesProvider),
      savePreferences: ref.watch(saveUserPreferencesProvider),
      // 默认 Agent 下拉的候选项。
      //
      // 用 `.value ?? const []` 而非把 `AsyncValue` 喂进页面：本页是
      // ConsumerWidget，agent 列表晚到时只重建一次（下拉多出几项），
      // 而 `UserPreferencesSection` 的 State 一直存活，**用户已填的草稿不丢**。
      // 若在 loading 期间换成转圈占位，State 会被销毁重建，草稿全丢——
      // 与设置页「改动不即时落盘」的约定冲突。理由详见
      // `preferenceAgentOptionsProvider` 的文档。
      preferenceAgentOptions:
          ref.watch(preferenceAgentOptionsProvider).value ?? const [],
      preferenceFallbackDisplayName:
          ref.watch(currentUserProvider).value?.displayNameFallback ?? '',
      onOpenMyTurns: () => context.go(SpbRoutes.myTurns),
      onOpenTwin: () => context.go(SpbRoutes.twin),
      // 账号安全（Passkey / 双因素）：交给系统浏览器，理由见
      // `openAccountSecurityPage` 与 `SpbEnv.accountSecurityUrl` 的文档。
      // 与 OIDC 登录共用 `openInBrowser`（三平台分派在 `spawnSystemOpen`），
      // 不为此再引 `url_launcher`。
      onOpenAccountSecurity: openAccountSecurityPage,
      // 诊断报告导出（issue #40）。
      //
      // ## 为什么不经过 provider
      //
      // 与 `pickDirectoryProvider` 不同，本入口不需要被测试 override——
      // 装配函数 `exportDiagnosticsReport` 已经是一行纯函数，而它的依赖
      // （能力实现）正是 `desktopCapabilitiesProvider`，测试直接 override
      // 那个即可，更接近真实接线。
      //
      // ## 移动端有意不接
      //
      // `file_selector` 的 `getSaveLocation` 在 Android/iOS 上**未实现**
      // （基类抛 `UnimplementedError`），接上只会得到「导出失败」。与
      // AGENTS.md §6.10「移动端不接 `onOpen`/`onReveal`」同一取舍：
      // 未注入 → 不展示入口（而非展示一个点了必失败的按钮）。
      onExportDiagnostics: () =>
          exportDiagnosticsReport(ref.read(desktopCapabilitiesProvider)),
      // 通知自检（issue #90）：只有装配的是真 `LocalNotificationSink` 时才有
      // 入口（否则 provider 给 null → 不展示）。移动端同名同构。
      onRunNotificationSelfTest: ref.watch(notificationSelfTestProvider),
      supportApi: SupportApi(ref.watch(dioProvider)),
      supportCaseRef: caseRef,
      noticeCenter: ref.watch(noticeCenterProvider),
      onOpenNoticeCenter: () => context.push(SpbRoutes.notices),
      // 自动同步：**仅桌面端**渲染（移动端没有可靠的后台排程，见
      // `SettingsPage.showAutoSync` 的说明）。
      showAutoSync: true,
      // 目录卡片的「默认，可修改」标签。同源的两个 provider 一起 watch：
      // 任一变化（保存后 invalidate）都会重建本页，页面草稿语义由它自己
      // 保护（`_draft`/`_saved` 比对），重建不丢用户输入。移动端不接：
      // 那里的目录由系统分配，永远不是「默认值」也不是「用户选的」。
      localRootIsDefault:
          ref.watch(syncLocalRootIsDefaultProvider).value ?? false,
      // 同步执行区块直接住在「交付物同步」标签里（与配置同屏，见
      // SettingsTab 文档）。装配层拿到的目录/范围也是**已保存**的那份
      // （runSyncActionProvider 自行从配置读），页面层用 hasUnsavedChanges
      // 拦住「改了没保存就同步」。
      runSync: ref.watch(runSyncActionProvider),
      scanDirtyFiles: ref.watch(scanDirtyFilesActionProvider),
      uploadChanges: ref.watch(uploadChangesActionProvider),
      // 待确认同步项：服务端 groupsync 把超限文件挂起后，这里是唯一的解释与
      // 处理入口（区块自己轮询 15 秒，另由下面的 todo.changed 即时失效）。
      loadSyncReviews: ref.watch(loadSyncReviewsActionProvider),
      resolveSyncReview: ref.watch(resolveSyncReviewActionProvider),
      // 待办失效通知（`todo.changed`）：区块收到即重拉，不必等 15 秒轮询。
      // 复用同一条 user 级 SSE（ensureConnected 幂等），不新建连接。
      todoChanges: ref.watch(todoChangesProvider),
      // 退出登录：清凭证 → 回登录页。
      //
      // ## 显式 `go(login)` 是「双保险」，路由守卫已能兜住
      //
      // `signOut()` 把 `authState` 置为 `unauthenticated` 后，路由的
      // `refreshListenable` 会重跑守卫并把当前页重定向到登录页。实测：
      // **删掉这一行，测试依然全绿**（守卫确实会重定向）。
      //
      // 仍然保留它，是为了把「登出后去哪」这个意图写在调用点，而不是依赖
      // 守卫的实现细节（它按什么判定、在哪些页面生效）。代价是一行代码，
      // 收益是读代码时不必跳去守卫才能确认去向。`context.mounted` 检查让它在
      // 页面已被移除时安静跳过，此时守卫接手。
      //
      // 用 `context.mounted` 而非 `State.mounted`：这里是 `ConsumerWidget`
      // 的 `build` 闭包，捕获的是 `BuildContext` 而非 State。
      loadLocalCapabilityGrants: () async {
        final userId = await ref.read(currentUserIdProvider.future);
        return (await LocalCapabilityGrantsStore.forUser(
          ref.read(preferencesStoreProvider),
          userId,
        ).read()).capabilities;
      },
      saveLocalCapabilityGrant: (capability, enabled) async {
        final userId = await ref.read(currentUserIdProvider.future);
        final grants = await LocalCapabilityGrantsStore.forUser(
          ref.read(preferencesStoreProvider),
          userId,
        ).setEnabled(capability, enabled: enabled);
        await ref
            .read(localCapabilityRuntimeManagerProvider)
            .reconcile(userId, grants);
        return grants.capabilities;
      },
      onSignOut: () async {
        final userId = ref.read(currentUserIdProvider).value;
        // 撤销本机能力可能需要停协程/清设备归属，不能阻塞凭证清除：
        // 登出必须立即生效，失败只记录，不影响用户回登录页。
        if (userId != null) {
          unawaited(
            ref
                .read(localCapabilityRuntimeManagerProvider)
                .revoke(userId)
                .catchError((Object e) {
                  SpbLog.warn('登出时撤销本机能力失败', {'error': e.toString()});
                }),
          );
        }
        await ref.read(authControllerProvider).signOut();
        if (context.mounted) context.go(SpbRoutes.login);
      },
      // 开机自启：桌面专属。移动端不传（注入 null → 不渲染该项）。
      loadLaunchAtStartup: () =>
          ref.read(desktopCapabilitiesProvider).isLaunchAtStartupEnabled(),
      setLaunchAtStartup: (enabled) =>
          ref.read(desktopCapabilitiesProvider).setLaunchAtStartup(enabled),
    );
  }
}
