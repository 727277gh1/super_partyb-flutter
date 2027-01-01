import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';
import '../auth/account_security_action.dart';
import '../../routing/route_paths.dart';

/// 设置页（接线到注入的设置读写与平台能力）。
///
/// 2026-11 起它不是底部标签，而是从列表 `push` 进来的整屏页（§6.115）。
///
/// ## 与桌面端的差异
///
/// 移动端注入 [NoopDesktopCapabilities]（`isSupported == false`），故设置页
/// **不展示**托盘/全局快捷键区块——展示一堆点了没反应的开关比不展示更糟。
///
/// 目录也不可选（应用沙箱由系统分配），但**仍展示**：用户需要知道文件落在
/// 哪里才能去文件管理器里找。
class SettingsHostPage extends ConsumerWidget {
  const SettingsHostPage({
    super.key,
    this.initialTab = SettingsTab.general,
    this.caseRef,
  });
  final String? caseRef;

  /// 首次展示哪个标签（来自路由 `?tab=`）。
  final SettingsTab initialTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsPage(
      initialTab: initialTab,
      loadSettings: ref.watch(loadSyncSettingsProvider),
      saveSettings: ref.watch(saveSyncSettingsProvider),
      loadGroups: ref.watch(loadSyncGroupsProvider),
      scanGroups: ref.watch(scanLocalGroupsProvider),
      executePrune: ref.watch(executePruneProvider),
      loadDownloadedFiles: ref.watch(loadDownloadedFilesProvider),
      deleteDownloadedFiles: ref.watch(deleteDownloadedFilesProvider),
      pickDirectory: ref.watch(pickDirectoryProvider),
      // 同步执行区块：移动端也有（手动同步可用，只是没有后台排程）。
      runSync: ref.watch(runSyncActionProvider),
      scanDirtyFiles: ref.watch(scanDirtyFilesActionProvider),
      uploadChanges: ref.watch(uploadChangesActionProvider),
      // 待确认同步项（与桌面端同源同构，见桌面对应注释）。
      loadSyncReviews: ref.watch(loadSyncReviewsActionProvider),
      resolveSyncReview: ref.watch(resolveSyncReviewActionProvider),
      // 待办失效通知（`todo.changed`）：区块收到即重拉，不必等 15 秒轮询。
      // 复用同一条 user 级 SSE（ensureConnected 幂等），不新建连接。
      todoChanges: ref.watch(todoChangesProvider),
      // 移动端没有托盘/全局快捷键（触屏），恒不展示「桌面集成」区块——
      // 直接传常量，无需为这一个布尔去读平台能力接口。
      desktopInfo: DesktopIntegrationInfo.hidden,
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
      loadNotifications: ref.watch(loadNotificationSubscriptionsProvider),
      saveNotifications: ref.watch(saveNotificationSubscriptionsProvider),
      // 外观：选中即保存（不走 draft，见 SaveThemeMode 的说明）。
      loadThemeMode: ref.watch(loadThemeModeProvider),
      saveThemeMode: ref.watch(saveThemeModeProvider),
      // 安全：本机门禁（issue #94）。移动端有指纹 / Face ID 的语义，
      // 桌面端不注入（传 null → 不展示该区块）。
      loadBiometricLock: ref.watch(loadBiometricLockStatusProvider),
      saveBiometricLock: ref.watch(saveBiometricLockEnabledProvider),
      // 个人偏好：昵称 / 头像 / 回复语言 / 默认 Agent。
      //
      // 昵称回落值取自 `/api/auth/me` 的 name（服务端已按
      // display_name → users.name → email 解析好），仅作输入框占位提示。
      // 用 `.value` 而非 `watch(future)`：本页不该因「我是谁」重新加载而重建
      // （会丢掉表单草稿）。
      loadPreferences: ref.watch(loadUserPreferencesProvider),
      savePreferences: ref.watch(saveUserPreferencesProvider),
      // 默认 Agent 下拉的候选项。
      //
      // 用 `.value ?? const []` 而非把 `AsyncValue` 喂进页面：本页是
      // ConsumerWidget，agent 列表晚到时只重建一次（下拉多出几项），
      // 而 `UserPreferencesSection` 的 State 一直存活，**用户已填的草稿不丢**。
      // 理由详见 `preferenceAgentOptionsProvider` 的文档。
      preferenceAgentOptions:
          ref.watch(preferenceAgentOptionsProvider).value ?? const [],
      preferenceFallbackDisplayName:
          ref.watch(currentUserProvider).value?.displayNameFallback ?? '',
      onOpenMyTurns: () => context.go(SpbRoutes.myTurns),
      onOpenTwin: () => context.go(SpbRoutes.twin),
      // 通知自检（issue #90）：与桌面端同名同构（provider 给 null 时不展示）。
      onRunNotificationSelfTest: ref.watch(notificationSelfTestProvider),
      supportApi: SupportApi(ref.watch(dioProvider)),
      supportCaseRef: caseRef,
      noticeCenter: ref.watch(noticeCenterProvider),
      onOpenNoticeCenter: () => context.push(SpbRoutes.notices),
      // 后台检查（仅 Android）：没有远程推送，这条链路是尽力而为的，
      // 设置页据此展示「上次成功」时刻（§6.110）。桌面端不注入 → 不展示。
      loadBackgroundCheck: ref.watch(backgroundCheckReportProvider),
      // 账号安全（Passkey / 双因素）：交给系统浏览器，理由见
      // `openAccountSecurityPage` 与 `SpbEnv.accountSecurityUrl` 的文档。
      onOpenAccountSecurity: openAccountSecurityPage,
      // 扫一扫登录**其他设备**（issue：已登录状态下的扫码入口）。
      //
      // 登录页那条只在未登录时出现，而「手机已登好、要把电脑也登进去」正好是
      // 已登录状态的需求——所以同一份相机能力在本页再开一个入口。确认页用
      // `push` 而非 `go`：它是从设置页插入的一次性动作，确认/拒绝后
      // `maybePop()` 应该回到设置页，而不是把设置页从栈里换掉。
      onScanQr: ref.read(qrScannerProvider).isSupported
          ? () => ref.read(qrScannerProvider).scan(context)
          : null,
      onQrScanned: (scene) => context.push(SpbRoutes.qrLoginFor(scene)),
      // 退出登录：清凭证 → 回登录页。
      //
      // 显式跳转是「双保险」：`signOut()` 置为未登录后，路由守卫本身就会重定向
      // 到登录页（实测：删掉 `context.go` 后测试依然全绿）。保留它是为了把
      // 「登出后去哪」写在调用点，而不必跳去守卫确认。`context.mounted` 让它在
      // 页面已移除时安静跳过。理由详见桌面端同名注释。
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
    );
  }
}
