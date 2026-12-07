import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';
import 'package:spb_ui/spb_ui.dart';

import '../auth/qr_scan.dart';
import '../sync/sync_run_section.dart';
import '../sync/workspace_sync_reviews_section.dart';
import 'notification_subscriptions_card.dart';
import 'downloaded_files_card.dart';
import 'local_capability_widgets.dart';
import 'notice_center_card.dart';
import 'support_cases_card.dart';
import 'user_preferences_card.dart';
import 'continuous_voice_settings_card.dart';
import 'voice_activation_card.dart';

/// 弹出目录选择器。返回 null = 用户取消。
typedef PickSettingsDirectory = Future<String?> Function();

/// 导出诊断报告（issue #40）。
///
/// ## 为什么返回三态枚举而不是 `bool`
///
/// 见 `spb_platform` 的 `DiagnosticsExportOutcome`：页面需要对「已导出」与
/// 「用户取消」给**不同**的反馈（后者不弹任何提示），而「失败」要弹错误。
/// 用 `bool` 会把取消当失败，用户点一下取消就看到「导出失败」。
typedef ExportDiagnostics = Future<DiagnosticsExportOutcome> Function();

/// 运行「通知自检」（issue #90）。为 null 时**不展示**该入口。
///
/// ## 为什么由装配层注入而不是页面自己拿 sink
///
/// 自检要发一条**真的**系统通知并等用户点击（最长 30 秒），这与「导出诊断
/// 报告」同一性质：它是平台能力的编排，判定留在装配层。测试注入一个立即返回
/// 的报告，页面只负责渲染结论——否则页面测试得等 30 秒或造一个假 sink。
typedef RunNotificationSelfTest = Future<NotificationSelfTestReport> Function();

/// 读取主题模式偏好。
typedef LoadThemeMode = Future<ThemeMode> Function();

/// 保存主题模式偏好。
///
/// ## 为什么这个不是「整份提交」的 draft 的一部分
///
/// 主题是**即时反馈**项：用户点了「深色」就该立刻变深色。若并进 draft，
/// 用户得再点一次「保存」才生效——而那时他已经在看着浅色界面确认「没生效」。
/// 故本项独立注入、选中即保存（与通知订阅额度同一取舍）。
typedef SaveThemeMode = Future<void> Function(ThemeMode mode);

/// 「生物识别解锁」的当前状态（纯数据，issue #94）。
///
/// ## 为什么把「开关」和「设备可用性」一起返回
///
/// 两者必须同时展示，否则会出现两种骗人的界面：
///
/// - 设备不支持却把开关显示成「已关闭」——用户点开、验证、发现永远失败；
/// - 设备可用但没读到时显示成「已开启」——用户以为手机在保护他，其实没有。
///
/// 故一次读到两者，由页面按可用性禁用开关并给出**具体**原因
/// （「去系统设置录入指纹」与「这台设备没有指纹硬件」是两件事）。
class BiometricLockStatus {
  const BiometricLockStatus({
    required this.enabled,
    required this.availability,
    this.gracePeriod = const Duration(seconds: 30),
  });

  /// 用户是否开启了本机门禁。
  final bool enabled;

  /// 设备可用性（`spb_platform` 的 `BiometricAvailability`）。
  final BiometricAvailability availability;

  /// 切后台多久后回来需要重新解锁（用于说明文字）。
  final Duration gracePeriod;

  /// 是否可以在本机完成验证。「有设备凭据但没录指纹」也算可以（会降级到密码）。
  bool get usable => availability == BiometricAvailability.available;

  /// 不可用时的原因（可用时为 null）。
  String? get unavailableReason => switch (availability) {
    BiometricAvailability.available => null,
    BiometricAvailability.noCredentials => '未录入指纹 / Face ID，也未设置设备密码',
    BiometricAvailability.noHardware => '此设备没有指纹 / Face ID 硬件',
    BiometricAvailability.unsupported => '此平台不支持本机验证',
  };
}

/// 读取「生物识别解锁」状态。
typedef LoadBiometricLock = Future<BiometricLockStatus> Function();

/// 保存「生物识别解锁」开关（选中即保存，与主题同理：需要即时反馈）。
typedef SaveBiometricLock = Future<void> Function(bool enabled);

/// 读取已保存的同步设置。
typedef LoadSyncSettings = Future<SyncSettings> Function();

/// 保存同步设置（**一次性提交全部字段**）。
///
/// ## 为什么是「整份提交」而不是「逐字段 setter」
///
/// 「换目录必须重置同步状态」要求目录写入与状态清空**在同一事务**里完成。
/// 若暴露成 `setLocalRoot` / `setScope` / `setIncludeMedia` 三个 setter，调用方
/// 就得自己保证「先改目录再清状态」，而漏掉一步就会出现「目录已改、状态没清」
/// → 「换目录后同步显示成功，但新目录是空的」。
///
/// 收成一个入口后，事务边界由实现方（app 装配层）决定，页面无从破坏它。
typedef SaveSyncSettings = Future<void> Function(SyncSettings settings);

/// 读取可勾选的对话列表（同步范围用）。
typedef LoadSyncGroups = Future<List<ChatGroup>> Function();

/// 扫描本地同步目录（清理与统计用）。
typedef ScanLocalGroups = Future<List<LocalGroupStats>> Function();

/// 执行清理计划。
typedef ExecutePrune = Future<PruneOutcome> Function(PrunePlan plan);

/// 「桌面集成」区块的展示信息（纯数据）。
///
/// ## 为什么是值对象而不是平台能力接口
///
/// 设置页只需要两件事：是否展示该区块、快捷键文案是什么。若为此注入整个
/// `DesktopIntegrationInfo`，页面就与平台能力包（窗口 / 托盘 / 快捷键插件）
/// 绑在一起——移动端为了这一个布尔也不得不构造一个空能力对象，而页面
/// 本身其实对「怎么拿到这些值」毫无兴趣。
///
/// 换成值对象后，**判定留在装配层**（那里才真的持有能力实现），页面只渲染。
class DesktopIntegrationInfo {
  const DesktopIntegrationInfo({required this.visible, this.hotkeyLabel = ''});

  /// 是否展示「桌面集成」区块（移动端为 false）。
  final bool visible;

  /// 悬浮输入窗快捷键的人类可读文案。
  ///
  /// 由装配层传入绑定的 `label`——**不在页面里硬编码** `Alt+Space`，
  /// 改绑定时只需改一处。
  final String hotkeyLabel;

  /// 不展示（移动端 / 无桌面能力）。
  static const hidden = DesktopIntegrationInfo(visible: false);
}

/// 「全部删除」在清理策略对话框里的哨兵值。
///
/// 用哨兵而非第二个布尔变量：三个选项因此共用同一个 `RadioGroup<int>`，
/// 选中状态只有一处真源，不会出现「天数与全部同时选中」的矛盾态。
const int _pruneAllSentinel = -1;

/// 设置页的标签。
///
/// ## 为什么是两个标签而不是「一页到底」
///
/// 交付物同步的配置链很长（目录 → 范围 → 过滤 → 自动同步 → 本地数据 →
/// 立刻跑一轮），与外观/账号这类「几乎只改一次」的项混在一页时，用户
/// 想「让它自动下载」要滚过十几个无关区块。两个标签把这件事拆干净：
/// **通用**（外观 / 通知 / 偏好 / 桌面集成 / 账号）与**交付物同步**（整条
/// 配置链 + 立即同步 + 回传）。
///
/// ## 为什么不再是两个页面
///
/// 曾经是设置页（配置）+ 独立的同步页（跑同步 + 看结果）。那个划分让
/// 「配置在哪」变成要记住的知识，反而使托盘里「同步设置…」与「设置…」
/// 两项都像入口、又都不完整。现在只有一处入口、两个标签，标签间可直跳
/// （`/settings?tab=sync`）。
enum SettingsTab {
  /// 通用设置。
  general,

  /// 交付物同步（配置 + 立即同步 + 回传）。
  sync,
}

/// 设置页。
///
/// ## 页面职责边界
///
/// - **只负责**渲染与表单交互：目录、范围、过滤、清理、本地统计、跑一轮同步；
/// - **不负责**持久化、网络、磁盘——全部由注入的回调完成。
///
/// 这一分工与 [LoginPage] 一致：页面因此可以在无数据库、无网络、
/// 无平台插件的 widget test 里完整验证。
///
/// ## 「跑同步」为什么也在本页（而不是另开一页）
///
/// 同步的执行与它的配置是同一条因果链：目录/范围/过滤决定「拉什么」，
/// 按钮决定「什么时候拉」，自动同步决定「不用我点也拉」。把它们拆到两个
/// 页面后，用户看到「开了自动同步却没数据」时无法在同一屏里核对配置。
/// 故执行区块 [SyncRunSection] 与本页的配置项同屏（见 [SettingsTab.sync]）。
///
/// ## 表单语义：改动先留在内存，保存才落盘
///
/// 用户可能连着改好几项（换目录 + 关媒体 + 调上限），期望它们**一起生效**。
/// 若每项即时落盘，用户改到一半退出就会留下混合状态（新目录 + 旧范围），
/// 而其中「目录」这一项还牵扯到状态重置事务。故本页维护一份 draft
/// （[_draft]），只有点「保存」才调 [saveSettings]。
///
/// 「选目录」按钮同样只回填 draft——用户可能选错了想换一个，那时不该已经
/// 把旧目录的状态清掉。
///
/// ## 桌面能力项的显示条件
///
/// 托盘 / 全局快捷键是桌面专属。移动端传 [DesktopIntegrationInfo.hidden]
/// （`visible == false`），此时**不展示**这些项——展示一堆点了没反应的
/// 开关比不展示更糟。快捷键文案由装配层放进 [DesktopIntegrationInfo.hotkeyLabel]，
/// 页面不硬编码 `Alt+Space`（改绑定时只需改一处）。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.loadSettings,
    required this.saveSettings,
    required this.loadGroups,
    required this.scanGroups,
    required this.executePrune,
    required this.pickDirectory,
    this.loadDownloadedFiles,
    this.deleteDownloadedFiles,
    this.desktopInfo = DesktopIntegrationInfo.hidden,
    this.voiceActivation,
    this.voiceSendPreferences = const VoiceSendPreferences(),
    this.onVoiceSendModeChanged,
    this.onVoiceprintFilterChanged,
    this.onHandsFreeWakeChanged,
    this.onHandsFreeTtsChanged,
    this.runSync,
    this.scanDirtyFiles,
    this.uploadChanges,
    this.loadSyncReviews,
    this.resolveSyncReview,
    this.todoChanges,
    this.initialTab = SettingsTab.general,
    this.onSignOut,
    this.loadLocalCapabilityGrants,
    this.saveLocalCapabilityGrant,
    this.onOpenDirectory,
    this.onOpenMyTurns,
    this.loadLaunchAtStartup,
    this.setLaunchAtStartup,
    this.loadNotifications,
    this.saveNotifications,
    this.loadThemeMode,
    this.saveThemeMode,
    this.loadBiometricLock,
    this.saveBiometricLock,
    this.loadPreferences,
    this.savePreferences,
    this.preferenceAgentOptions = const [],
    this.preferenceFallbackDisplayName = '',
    this.onExportDiagnostics,
    this.onRunNotificationSelfTest,
    this.noticeCenter,
    this.supportApi,
    this.supportCaseRef,
    this.onOpenNotice,
    this.loadBackgroundCheck,
    this.onOpenAccountSecurity,
    this.onScanQr,
    this.onQrScanned,
    this.showAutoSync = false,
    this.localRootIsDefault = false,
    this.title = '设置',
  }) : assert(
         (loadDownloadedFiles == null) == (deleteDownloadedFiles == null),
         '下载副本清单与清理回调必须同时提供',
       );

  /// 本机语音唤醒；移动端由宿主限制在前台运行。
  final VoiceActivationController? voiceActivation;

  /// 按账号保存的连续语音发送偏好。
  final VoiceSendPreferences voiceSendPreferences;
  final ValueChanged<VoiceSendMode>? onVoiceSendModeChanged;
  final ValueChanged<bool>? onVoiceprintFilterChanged;
  final ValueChanged<bool>? onHandsFreeWakeChanged;

  /// 免手页发送后自动播报回复；与其它语音偏好成对出现才渲染卡片。
  final ValueChanged<bool>? onHandsFreeTtsChanged;

  final LoadSyncSettings loadSettings;
  final SaveSyncSettings saveSettings;
  final LoadSyncGroups loadGroups;
  final ScanLocalGroups scanGroups;
  final ExecutePrune executePrune;
  final PickSettingsDirectory pickDirectory;

  /// 加载当前账号的下载副本。与 [deleteDownloadedFiles] 成对注入。
  final LoadDownloadedFiles? loadDownloadedFiles;

  /// 删除当前账号选中的本地下载副本。不会触碰同步目录或远端文件。
  final DeleteDownloadedFiles? deleteDownloadedFiles;

  /// 在文件管理器中打开同步目录（桌面端）。null = 不展示入口（移动端无目录概念）。
  final Future<bool> Function(String path)? onOpenDirectory;

  /// 打开「我的最近轮次」。null = 不展示入口。
  ///
  /// ## 为什么放设置页而非对话列表 AppBar
  ///
  /// 对话列表 AppBar 已有 4 个图标（新建/待确认/搜索/工作台），再加会拥挤。
  /// 本项是低频的「回顾」动作，放设置页更合适。
  final VoidCallback? onOpenMyTurns;

  /// 在系统浏览器中打开 IdP 的「账号安全」页（Passkey / 双因素认证）。
  ///
  /// ## 为什么是「打开浏览器」而不是在 App 内做 passkey
  ///
  /// passkey 的注册必须在**凭据 RP = IdP 域名**的信任根下完成：浏览器路径下
  /// 这件事天然成立（origin 就是 `https://dever.atjog.com`），而 App 内直连
  /// 平台原生 API 还要求域名归属证明（Android `assetlinks.json` 的签名证书
  /// 指纹、iOS associated domains + Apple 团队 ID）+ 服务端接受
  /// `android:apk-key-hash:` 这类 opaque origin。那套前提的完成度见
  /// `docs/design-decisions/` 与 id-provider#12 的后续 issue；在此之前，
  /// 把用户交给浏览器是**唯一不会骗人**的入口。
  ///
  /// ## 为什么 URL 与跳转都不在本页
  ///
  /// 与 [onOpenMyTurns] 同一分工：页面只收集「用户想管理账号安全」这个意图。
  /// 桌面端走 `openInBrowser`（`spawnSystemOpen`），移动端走 `url_launcher`，
  /// 两端实现不同；URL 由 issuer 拼出，也属于装配层知识。
  ///
  /// 返回 false = 打开失败（页面会给出「请手动访问」提示）。
  /// 为 null 时不展示该入口（未配置 OIDC issuer 的构建）。
  final Future<bool> Function()? onOpenAccountSecurity;

  /// 打开相机扫登录码（扫的是**另一台设备**上的码）。
  ///
  /// 入口理由：本页是**已登录**用户能找到「用手机给其他设备授权登录」的地方。
  /// 登录页只在未登录时出现，而「手机已经登好、要把电脑也登进去」正是已登录
  /// 状态下的需求——入口放登录页会永远进不去（见 `docs/design-decisions/auth.md`
  /// §6.104）。
  ///
  /// 返回相机扫到的**原始文本**（null = 取消/相机不可用），解释成 scene 与
  /// 判定「是不是本应用的码」都由本页完成（[scanQrLoginCode]）；
  /// 为 null 时不展示入口（桌面端无相机）。
  final Future<String?> Function()? onScanQr;

  /// 扫到合法登录码后交回宿主（由装配层导航到确认页）。
  ///
  /// 与 [SettingsPage.onOpenMyTurns] 同一分工：页面不导航。
  final void Function(String scene)? onQrScanned;

  /// 桌面集成区块的展示信息（决定是否展示托盘/快捷键项）。
  ///
  /// 默认不展示：未显式注入时按移动端处理（与其余可选注入同一取向——
  /// 不展示比展示一个点了没反应的区块更安全）。
  final DesktopIntegrationInfo desktopInfo;

  /// 打开「交付物同步」标签。
  ///
  /// ## 为什么跑同步的区块直接住在标签里（而不是另开一页）
  ///
  /// 它与目录/范围/过滤/自动同步是同一条因果链——拆开后用户无法在同一屏
  /// 核对「为什么没自动下载」。历史与理由见 [SettingsTab] 与
  /// [SyncRunSection] 的文档。
  ///
  /// 为 null 时不展示该区块（本页此时只能配置）。
  final RunSyncAction? runSync;

  /// 扫描本地改动（回传入口第一步）。null = 不展示回传入口。
  ///
  /// 必须与 [uploadChanges] **成对**提供（与 [SyncRunSection] 的约定一致）。
  final ScanDirtyFilesAction? scanDirtyFiles;

  /// 回传选中的本地改动。null = 不展示回传入口。
  final UploadChangesAction? uploadChanges;

  /// 拉取 groupsync 待确认同步项（服务端挂起的文件集合）。null = 不展示该区块。
  ///
  /// 必须与 [resolveSyncReview] **成对**提供（与 [SyncRunSection] 同一约定）。
  final LoadSyncReviewsAction? loadSyncReviews;

  /// 处理一条待确认项。null = 不展示该区块。
  final ResolveSyncReviewAction? resolveSyncReview;

  /// 待办失效通知流（`todo.changed`）：让待确认项区块不必等 15 秒轮询。
  ///
  /// null = 只轮询（区块仍可用）。装配层未登录时给空流占位，登录后 provider
  /// 重建、页面换流（区块的 `didUpdateWidget` 会重订阅）。
  final Stream<TodoChange>? todoChanges;

  /// 首次展示哪个标签。
  ///
  /// 装配层按路由的 `?tab=` 传入：托盘「交付物同步…」直达同步标签。
  /// 页面只在 [initState] 用它（之后由用户点击决定），但 `didUpdateWidget`
  /// 也会跟随——从 `/settings` 再到 `/settings?tab=sync` 时路由复用同一个
  /// State，不跟随的话托盘点了没反应。
  final SettingsTab initialTab;

  /// 退出登录。
  ///
  /// ## 为什么必须带确认对话框
  ///
  /// 登出会清掉本地会话（`SessionManager.logout()` 删 token）。误触的代价不是
  /// 「再点一下回来」，而是**重走一遗 OIDC 登录**（开浏览器、过 SSO、等回跳），
  /// 而这个按钮又与一堆普通设置项同屏。故两段式确认。
  ///
  /// ## 为什么导航不在这里做
  ///
  /// 本页不持有路由（与 [onSignOut] 一致）。且登出后的去向属应用级决策：
  /// 路由守卫会在 `authState` 变为未登录时自动重定向，注入方也可以显式
  /// `go(login)`——两种做法都在页面之外。
  ///
  /// 为 null 时不展示（保持「无认证」的用法，与其余可选注入一致）。
  final Future<void> Function()? onSignOut;

  /// 本地能力逐项授权（仅在登录态宿主注入）。
  final LoadLocalCapabilityGrants? loadLocalCapabilityGrants;
  final SaveLocalCapabilityGrant? saveLocalCapabilityGrant;

  /// 读取「开机自启」当前状态。
  ///
  /// 为 null 时**不展示**该项（移动端注入 null）。不用
  /// [DesktopIntegrationInfo.visible] 判断：平台能力实现上的
  /// `isLaunchAtStartupEnabled` 在移动端恒返回 false，那会让开关看起来
  /// 「已关闭」而实际点不动——展示一个骗人的开关比不展示更糟。
  final Future<bool> Function()? loadLaunchAtStartup;

  /// 设置「开机自启」。
  ///
  /// ## 为什么返回值是 void 而不是 bool
  ///
  /// 平台可能拒绝写入自启项（Flatpak 沙箱、只读的 autostart 目录）。
  /// 能力实现内部已降级为「记日志 + 不抛」，故这里无法如实回报成功与否。
  /// 页面采取的做法是：调用后**重新读取**真实状态，让开关回到平台的事实值
  /// ——比显示一个乐观的勾选更诚实。
  final Future<void> Function(bool enabled)? setLaunchAtStartup;

  /// 通知订阅额度的读取入口。为 null 时**不展示**该区块。
  ///
  /// ## 为什么与其余设置项不同，不放进 draft
  ///
  /// 额度是服务端账本（`miniapp_subscriptions` 表），没有「草稿」语义——
  /// 详见 [NotificationSubscriptionsCard] 的类文档。
  final LoadNotificationSubscriptions? loadNotifications;

  /// 通知订阅额度的保存入口。与 [loadNotifications] 成对注入。
  final SaveNotificationSubscriptions? saveNotifications;

  /// 读取主题模式。为 null 时**不展示**「外观」区块。
  final LoadThemeMode? loadThemeMode;

  /// 保存主题模式。与 [loadThemeMode] 成对注入。
  final SaveThemeMode? saveThemeMode;

  /// 读取「生物识别解锁」状态（issue #94）。为 null 时**不展示**该区块。
  ///
  /// 桌面端注入 null：桌面没有「应用层门禁」的语义（系统锁屏 + 窗口在前台），
  /// 展示一个永远不会生效的开关会让人以为有保护。
  final LoadBiometricLock? loadBiometricLock;

  /// 保存「生物识别解锁」。与 [loadBiometricLock] 成对注入。
  final SaveBiometricLock? saveBiometricLock;

  /// 用户偏好的读取入口。为 null 时**不展示**该区块。
  ///
  /// ## 为什么自管状态而不进 draft
  ///
  /// 服务端对用户偏好是**部分更新**语义，而本页的 draft 是整份提交；
  /// 并在一起会强迫调用方在一份不含这些字段的对象里表示它们。
  /// 详见 [UserPreferencesCard] 的类文档。
  final LoadUserPreferences? loadPreferences;

  /// 用户偏好的保存入口。与 [loadPreferences] 成对注入。
  final SaveUserPreferences? savePreferences;

  /// 「默认 Agent」下拉的可选项（装配层从 agent 列表映射）。
  ///
  /// 为空时下拉只有「自动」一项——不是错误，只是本端还没接 agent 列表。
  final List<PreferenceAgentOption> preferenceAgentOptions;

  /// 昵称未设置时的回落值（`users.name` → `email`），仅作输入框占位提示。
  final String preferenceFallbackDisplayName;

  /// 导出诊断报告（issue #40）。为 null 时**不展示**该入口。
  ///
  /// ## 为什么用「未注入即隐藏」而不是「按平台判定」
  ///
  /// 与 [onOpenDirectory] / [loadLaunchAtStartup] 同一约定：判定留在装配层
  /// （那里才真的持有平台能力），页面只渲染。移动端注入
  /// `NoopDesktopCapabilities`（`saveDiagnostics` 恒返回
  /// `unsupported`），所以两端 router 都可以传同一个装配函数——真到运行时
  /// 发现不支持时，装配函数返回 `unsupported`，页面据此不弹成功提示。
  ///
  /// 见 [ExportDiagnostics] 的说明。
  final ExportDiagnostics? onExportDiagnostics;

  /// 运行「通知自检」（issue #90）。为 null 时**不展示**该入口。
  ///
  /// 装配层只在真的持有 `LocalNotificationSink` 时注入（测试 / 无通知平台
  /// 拿到 `NoopNotificationSink` → 传 null）。理由与 [onExportDiagnostics]
  /// 同一约定：判定留在装配层，页面只渲染。
  final RunNotificationSelfTest? onRunNotificationSelfTest;
  final NoticeCenter? noticeCenter;
  final SupportApi? supportApi;
  final String? supportCaseRef;
  final void Function(String route)? onOpenNotice;

  /// 读取「上一次后台检查成功」的时刻（null = 从未成功过）。
  ///
  /// 为 null 时**不展示**该行：只有真的装了后台排程的端才注入（当前仅
  /// Android，见 `supportsBackgroundNotifications`）。
  ///
  /// ## 为什么必须把这条读数暴露给用户
  ///
  /// 移动端没有远程推送，后台检查是「尽力而为」的（`WorkManager` 最小 15
  /// 分钟，Doze / 待机分桶 / 被划掉都会推迟或取消）。没有这个读数时，用户和
  /// 我们都只能猜「到底跑过没有」——而「没收到通知」的两种原因（没跑 / 跑了
  /// 但没卡）处置方式完全不同。只陈述事实，不承诺时效。
  ///
  /// 读数含**最近一次**的结局（不只是上次成功时刻）：「这一次为什么没弹」要看
  /// 它——在前台 / 没权限 / 在退避 三种处置完全不同，而它们都会让
  /// 「上次成功」停在一个旧时刻上。
  final Future<BackgroundCheckReport> Function()? loadBackgroundCheck;

  /// 是否展示「自动同步」区块（启动时 / 周期）。
  ///
  /// ## 为什么必须由装配层显式打开，而不是「有 draft 字段就渲染」
  ///
  /// 自动同步的值虽然存在 [SyncSettings.auto] 里（随表单整份提交），但**排程
  /// 器只在桌面端装配**：移动端没有常驻进程，后台定时器在 Android/iOS 上
  /// 不可靠（系统会冻结/杀掉），排一个不会响的计时器等于骗用户。
  ///
  /// 按「不展示点了没反应的开关」的既有取向（见本类文档的「桌面能力项的
  /// 显示条件」），移动端传 `false`，该区块整段不渲染——而不是渲染成禁用
  /// 或渲染后静默不生效。
  ///
  /// 默认 `false`：未显式注入时按「本端没有排程器」处理。
  final bool showAutoSync;

  /// 当前生效的同步目录是否为**默认值**（用户从未选过）。
  ///
  /// `true` 时目录卡片把路径标注为「默认，可修改」——否则用户分不清这个
  /// 路径是他自己配的、还是应用猜的（配置了默认目录后新出现的歧义）。
  ///
  /// 默认 `false`：移动端目录由系统分配、永远不是「用户选的」，也谈不上
  /// 「应用猜的」，保持原样最诚实（与 `showAutoSync` 同一取向：两端语义
  /// 不同就不硬凑同一个 UI）。
  final bool localRootIsDefault;

  final String title;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with SingleTickerProviderStateMixin {
  /// 当前标签（与 AppBar 里的 [TabBar] 同步）。
  ///
  /// 用 [TabController] 而不是自维护 index：交给它后，指示器动画与点击
  /// 选中都是现成的；[_onTabChanged] 只负责把 index 同步进 build。
  late final TabController _tabs = TabController(
    length: SettingsTab.values.length,
    initialIndex: widget.initialTab.index,
    vsync: this,
  );

  SettingsTab get _tab => SettingsTab.values[_tabs.index];

  bool get _onGeneral => _tab == SettingsTab.general;
  bool get _onSync => _tab == SettingsTab.sync;

  /// 表单草稿（编辑中，未落盘）。
  SyncSettings? _draft;

  /// 已落盘的设置（用于判断「有未保存改动」）。
  SyncSettings? _saved;

  /// 可勾选的对话（懒加载：只有展开「勾选若干」时才拉）。
  List<ChatGroup>? _groups;
  bool _loadingGroups = false;
  String? _groupsError;

  /// 本地统计。
  LocalSyncStats? _stats;
  bool _loadingStats = false;

  bool _loading = true;
  bool _saving = false;
  bool _pruning = false;

  /// 正在登出（防重复提交）。
  bool _signingOut = false;

  /// 开机自启的当前状态。null = 尚未读到（或未接入）。
  bool? _launchAtStartup;

  /// 当前主题模式。null = 尚未读到（或未接入）。
  ///
  /// ## 为什么单独存一份而不直接读 provider
  ///
  /// 本页不依赖 Riverpod（是纯 `StatefulWidget`，全靠注入），故主题值也走
  /// 注入：读回来的值放这里供 RadioGroup 渲染，切换时调注入的保存回调。
  /// 应用层（`MaterialApp.router` 的 `themeMode`）由 provider 驱动，
  /// 本页只是它的一个编辑入口。
  ThemeMode? _themeMode;

  /// 「生物识别解锁」状态（null = 还没读到 / 未注入）。
  ///
  /// 与 [_themeMode] 同一处理：读不到就禁用开关，不假装成「已关闭」。
  BiometricLockStatus? _biometricLock;

  /// 正在写开关（防止连点产生两个并发写入）。
  bool _togglingBiometric = false;

  /// 自启开关是否在途（防重复切换 + 禁用控件）。
  bool _togglingLaunch = false;

  /// 诊断报告导出是否在途（防重复点击 + 禁用入口）。
  ///
  /// 保存对话框是**模态**的，用户点了之后界面不会立即回来；不置 busy 会让
  /// 用户以为没反应而再点一下，弹出第二个对话框。
  bool _exportingDiagnostics = false;

  /// 通知自检是否在途（防重复点击 + 禁用入口）。
  ///
  /// 自检会**等用户点通知**（最长 30 秒），期间必须让用户看到「正在等点击」
  /// 而不是一个没反应的按钮。
  bool _runningNotificationSelfTest = false;

  /// 上一次自检的结论（null = 还没跑过）。
  ///
  /// 留在页面上而不是只弹一次 SnackBar：报障时用户要能把这句话**念给**
  /// 我们（或截图），而 SnackBar 几秒后就没了。
  NotificationSelfTestReport? _notificationSelfTestReport;

  /// 后台检查读数（上次成功时刻 + 最近一次结局）。null = 还没读到。
  BackgroundCheckReport? _backgroundCheck;

  /// 是否已经读过一次（区分「从未成功」与「还没读到」）。
  bool _loadedBackgroundCheck = false;

  /// 读取本身失败（区别于「读到了、就是从未成功」）。
  bool _lastBackgroundCheckReadFailed = false;

  /// 正在打开账号安全页（防连点开出多个标签页）。
  bool _openingAccountSecurity = false;

  /// 相机开着时置 true（防连点开出第二个相机页）。
  bool _scanQrBusy = false;

  String? _error;

  /// 「已保存」提示是否可见。
  bool _savedHint = false;
  bool _confirmingLeave = false;

  static const double _contentMaxWidth = 880;

  /// 单文件上限输入框（MB）。用 TextEditingController 才能保留用户输入的
  /// 中间态（如清空后重新输入），而受控于 draft 会把它立刻改写掉。
  final _maxSizeController = TextEditingController();

  bool get _dirty {
    final d = _draft;
    final s = _saved;
    if (d == null || s == null) return false;
    return d != s;
  }

  @override
  void initState() {
    super.initState();
    _tabs.addListener(_onTabChanged);
    _load();
  }

  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 路由从 `/settings` 到 `/settings?tab=sync`（反之亦然）时 go_router
    // 复用同一个 State（同一条路由、不同 query），必须主动跟随，否则托盘
    // 的「交付物同步…」对已打开的设置页没反应。
    if (widget.initialTab != oldWidget.initialTab) {
      _tabs.index = widget.initialTab.index;
      // 直接赋 index 不触发 listener，手动同步一次。
      _onTabChanged();
    }
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTabChanged);
    _tabs.dispose();
    _maxSizeController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final settings = await widget.loadSettings();
      if (!mounted) return;
      setState(() {
        _draft = settings;
        _saved = settings;
        _loading = false;
        _syncMaxSizeField(settings);
      });
      // 统计与对话列表是次要信息：不阻塞首屏（分别单独加载）。
      //
      // 显式 `unawaited`：这几条都是**有意**不等待的（等待会让首屏白等）。
      // 不写的话 `unawaited_futures` 会把它们与「忘了 await」混为一谈。
      unawaited(_loadStats());
      unawaited(_loadLaunchAtStartup());
      unawaited(_loadThemeMode());
      unawaited(_loadBiometricLock());
      if (widget.loadBackgroundCheck != null) {
        unawaited(_loadBackgroundCheck());
      }
      if (!settings.scope.allGroups) unawaited(_loadGroups());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取设置失败：$e';
      });
    }
  }

  /// 「生物识别解锁」的副标题。
  ///
  /// 三种情况必须给出**不同**的文案：可用（说明什么时候会要求验证）、
  /// 设备不可用（说明为什么，以及该去哪儿修）、还没读到（别假装已知）。
  String get _biometricLockSubtitle {
    final status = _biometricLock;
    if (status == null) return '读取中…';
    final reason = status.unavailableReason;
    if (reason != null) return '不可用：$reason';
    final grace = status.gracePeriod.inSeconds;
    return '开启后冷启动、或离开超过 $grace 秒再回来，需指纹 / Face ID 解锁'
        '（未录入时用设备密码）';
  }

  void _syncMaxSizeField(SyncSettings s) {
    final mb = s.filter.maxFileSize ~/ (1024 * 1024);
    _maxSizeController.text = '$mb';
  }

  /// 读取主题模式。
  ///
  /// 与首屏设置分开放：它要走数据库（`PreferencesStore`），不该拖慢首屏。
  /// 读不到时保持 null → 区块渲染成「禁用」，而不是假装「跟随系统」
  /// ——后者会让用户以为当前就是跟随系统，而实际只是没读到。
  Future<void> _loadThemeMode() async {
    final loader = widget.loadThemeMode;
    if (loader == null) return;
    try {
      final mode = await loader();
      if (!mounted) return;
      setState(() => _themeMode = mode);
    } catch (e) {
      SpbLog.warn('读取主题模式失败', {'error': e.toString()});
    }
  }

  /// 读取「生物识别解锁」状态（issue #94）。
  ///
  /// 与主题同理不阻塞首屏：它要走偏好库 + 平台能力探测（`local_auth` 可能
  /// 需要一次平台通道往返），不该拖慢设置页首帧。
  Future<void> _loadBiometricLock() async {
    final loader = widget.loadBiometricLock;
    if (loader == null) return;
    try {
      final status = await loader();
      if (!mounted) return;
      setState(() => _biometricLock = status);
    } catch (e) {
      // 读不到就保持 null（开关禁用）。刻意**不**回落成「已关闭」：
      // 那会让用户以为门禁确实关着，而事实是「不知道」。
      SpbLog.warn('读取生物识别解锁状态失败', {'error': e.toString()});
    }
  }

  /// 切换「生物识别解锁」：选中即保存（即时反馈项，与主题同一取舍）。
  Future<void> _toggleBiometricLock(bool enabled) async {
    final saver = widget.saveBiometricLock;
    final current = _biometricLock;
    if (saver == null || current == null || _togglingBiometric) return;
    // 乐观更新：开关必须立刻跟手，等落盘再变会让用户以为没点中。
    setState(() {
      _togglingBiometric = true;
      _biometricLock = BiometricLockStatus(
        enabled: enabled,
        availability: current.availability,
        gracePeriod: current.gracePeriod,
      );
    });
    try {
      await saver(enabled);
    } catch (e) {
      // 失败回滚：界面不能显示一个「看起来开着、实际没生效」的门禁。
      if (!mounted) return;
      setState(() => _biometricLock = current);
      SpbLog.warn('保存生物识别解锁设置失败', {'error': e.toString()});
    } finally {
      if (mounted) setState(() => _togglingBiometric = false);
    }
  }

  /// 切换主题模式：选中即保存（不走 draft，见 [SaveThemeMode] 的说明）。
  Future<void> _setThemeMode(ThemeMode mode) async {
    final saver = widget.saveThemeMode;
    if (saver == null || _themeMode == mode) return;
    final previous = _themeMode;
    // 乐观更新：主题是即时反馈项，等落盘再变会让用户觉得「点了没反应」。
    // 失败时回滚到 previous，避免界面显示的值与库里不一致。
    setState(() => _themeMode = mode);
    try {
      await saver(mode);
    } catch (e) {
      if (!mounted) return;
      setState(() => _themeMode = previous);
      SpbLog.warn('保存主题模式失败', {'error': e.toString()});
    }
  }

  /// 读取开机自启状态。
  ///
  /// 与首屏设置分开放：读它要走平台通道（可能因无 autostart 目录而慢或失败），
  /// 不该拖慢设置页的首次渲染。
  Future<void> _loadLaunchAtStartup() async {
    final loader = widget.loadLaunchAtStartup;
    if (loader == null) return;
    try {
      final enabled = await loader();
      if (!mounted) return;
      setState(() => _launchAtStartup = enabled);
    } catch (e) {
      // 读不到就不显示该项的确定值：保持 null（渲染为禁用 + 「读取中」），
      // 而不是假装「已关闭」——后者会让用户以为自启确实关着。
      SpbLog.warn('读取开机自启状态失败', {'error': e.toString()});
      if (!mounted) return;
      setState(() => _launchAtStartup = null);
    }
  }

  /// 切换开机自启。
  ///
  /// ## 为什么写完后要重新读一次
  ///
  /// 平台可能拒绝写入（Flatpak 沙箱、只读的 autostart 目录），而能力层的
  /// `setLaunchAtStartup` 内部降级为「记日志 + 不抛」，无法回报成功与否。
  /// 重读让开关回到**平台的事实值**：写失败时它会自己弹回去，用户立刻看到
  /// 「这个开关在这个环境下不生效」，而不是以为设置成功了。
  Future<void> _toggleLaunchAtStartup(bool enabled) async {
    final setter = widget.setLaunchAtStartup;
    if (setter == null || _togglingLaunch) return;

    setState(() => _togglingLaunch = true);
    try {
      await setter(enabled);
    } catch (e) {
      if (mounted) setState(() => _error = '设置开机自启失败：$e');
    }
    // 无论成功失败都重读：让 UI 反映平台事实，而不是我们的期望。
    await _loadLaunchAtStartup();
    if (!mounted) return;
    setState(() => _togglingLaunch = false);
  }

  /// 导出诊断报告（issue #40）。
  ///
  /// ## 三态反馈（不是「成功/失败」二元）
  ///
  /// - `saved`：弹「已导出」；
  /// - `cancelled`：**什么都不说**。用户自己点了取消，再弹一条提示是噪音；
  /// - `failed`：弹「导出失败」，让用户知道该重试或换目录；
  /// - `unsupported`：弹「本平台不支持」。
  ///
  /// ## 为什么不把「取消」也当成功
  ///
  /// 「已导出」是一条**事实断言**。用户取消后看到它，会以为文件已经写好了
  /// 而去磁盘里找——找不到才是真正的困惑。
  Future<void> _exportDiagnostics() async {
    final export = widget.onExportDiagnostics;
    if (export == null || _exportingDiagnostics) return;

    setState(() => _exportingDiagnostics = true);
    DiagnosticsExportOutcome outcome;
    try {
      outcome = await export();
    } on Object catch (e) {
      // 装配函数原则上不抛（能力层已静默降级），但日志/环境采集路径可能抛
      // （如平台常量读取失败）。页面在这里兜底，不让一个诊断功能把设置页
      // 搞崩。
      SpbLog.warn('导出诊断报告失败', {'error': '$e'});
      outcome = DiagnosticsExportOutcome.failed;
    }
    if (!mounted) return;
    setState(() => _exportingDiagnostics = false);

    final message = switch (outcome) {
      DiagnosticsExportOutcome.saved => '诊断报告已导出',
      DiagnosticsExportOutcome.cancelled => null,
      DiagnosticsExportOutcome.failed => '导出诊断报告失败，请重试',
      DiagnosticsExportOutcome.unsupported => '当前平台不支持导出诊断报告',
    };
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// 运行通知自检（issue #90）。
  ///
  /// ## 为什么结果留在页面上而不是只弹 SnackBar
  ///
  /// 自检的目的是**报障**：用户要把一句能念出来的结论（「通知已发出，但 30 秒
  /// 内没收到点击」）贴进 issue。SnackBar 几秒后就消失，而截图里只剩一个
  /// 没反应的按钮。故结论同时进页面（subtitle）与日志（诊断报告）。
  ///
  /// ## 为什么不自己判断平台
  ///
  /// 判定全在注入的函数里（真的 sink 才会被注入，见 [onRunNotificationSelfTest]）。
  /// 页面拿到报告就渲染，拿到 null 就不展示入口。
  Future<void> _runNotificationSelfTest() async {
    final run = widget.onRunNotificationSelfTest;
    if (run == null || _runningNotificationSelfTest) return;

    setState(() {
      _runningNotificationSelfTest = true;
      // 上一轮的结论先清掉：否则「等待点击」期间页面上还挂着上一次的
      // 「自检通过」，用户会以为这次也成功了。
      _notificationSelfTestReport = null;
    });

    NotificationSelfTestReport? report;
    try {
      report = await run();
    } on Object catch (e) {
      // 自检本身不应抛（sink 层已静默降级），但装配函数可能抛。
      SpbLog.warn('通知自检失败', {'error': '$e'});
    }
    if (!mounted) return;
    setState(() {
      _runningNotificationSelfTest = false;
      _notificationSelfTestReport = report;
    });

    final message = report?.verdict ?? '通知自检失败，请重试';
    // 通过 / 未通过用不同颜色：同一条绿色提示在「没收到点击」时是误导。
    final failed = report == null || !report.passed;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: failed
            ? Theme.of(context).colorScheme.errorContainer
            : null,
      ),
    );
  }

  /// 读后台检查读数（上次成功时刻 + 最近一次结局）。失败不报错，只当没读到。
  Future<void> _loadBackgroundCheck() async {
    final loader = widget.loadBackgroundCheck;
    if (loader == null) return;
    BackgroundCheckReport? report;
    var failed = false;
    try {
      report = await loader();
    } on Object catch (e) {
      failed = true;
      SpbLog.warn('读取后台通知检查读数失败', {'error': e.toString()});
    }
    if (!mounted) return;
    setState(() {
      _backgroundCheck = report;
      _lastBackgroundCheckReadFailed = failed;
      _loadedBackgroundCheck = true;
    });
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  /// 「后台检查」行的副标题：只陈述事实（周期 + 上次成功 + 最近一次结局）。
  ///
  /// 不写「保证送达」之类的承诺——`WorkManager` 在 Doze / 待机分桶 / 用户
  /// 划掉应用时会被推迟甚至取消，写死承诺只会在没收到时误导排查方向。
  ///
  /// ## 为什么要多给一段「最近一次」
  ///
  /// 只有「上次成功」时，「这次没收到」的三种成因（在前台 / 没权限 / 在退避）
  /// 全都表现为「时刻停在很早以前」，用户与我们都只能猜。最近一次结局把
  /// 处置方向直接分开：前两种要用户去系统设置，第三种等着就行。
  ///
  /// 最近一次是**成功**时不追加：那一轮已经由「上次成功：…」表达了，重复一遍
  /// 只会把同一件事说两次。
  String get _backgroundCheckSubtitle {
    const head = '每 15 分钟检查一次待确认事项';
    if (!_loadedBackgroundCheck) return '$head（读取中…）';
    if (_lastBackgroundCheckReadFailed) {
      // 「读不到」与「从未跑过」处置不同：前者可能是存储故障，后者是还没跑。
      return '$head（上次检查时间读取失败）';
    }
    final report = _backgroundCheck;
    final last = report?.last;
    final recent = last == null || last.outcome == BackgroundCheckOutcome.ok
        ? null
        : describeBackgroundCheckResult(last);
    final at = report?.lastSuccessAt;
    if (at == null) {
      return recent == null
          ? '$head；尚未成功执行过（需已登录并允许通知）'
          : '$head；尚未成功执行过，最近一次：$recent';
    }
    final local = at.toLocal();
    final now = DateTime.now();
    final sameDay =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    final stamp = sameDay
        ? '今天 ${_two(local.hour)}:${_two(local.minute)}'
        : '${_two(local.month)}-${_two(local.day)} '
              '${_two(local.hour)}:${_two(local.minute)}';
    final success = '$head；上次成功：$stamp（系统可能延迟或跳过）';
    return recent == null ? success : '$success；最近一次：$recent';
  }

  /// 打开 IdP 账号安全页（Passkey / 双因素）。
  ///
  /// 失败时**必须**给用户可见的提示：这里唯一的动作就是「跳出去」，静默失败
  /// 会让用户以为按钮坏了（浏览器没起来 / xdg-open 缺失都可能失败）。
  Future<void> _openAccountSecurity() async {
    final open = widget.onOpenAccountSecurity;
    if (open == null || _openingAccountSecurity) return;

    setState(() => _openingAccountSecurity = true);
    bool ok;
    try {
      ok = await open();
    } on Object catch (e) {
      // 装配层已把失败映射成 false；能抛到这里的只有实现缺陷（如 Uri 解析
      // 崩），页面兜底成「打开失败」，不让它冒泡成红屏。
      SpbLog.warn('打开账号安全页失败', {'error': '$e'});
      ok = false;
    }
    if (!mounted) return;
    setState(() => _openingAccountSecurity = false);

    if (!ok) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('无法打开浏览器，请在浏览器中手动访问账号安全页')));
    }
  }

  /// 扫一扫登录其他设备（相机）。
  ///
  /// 三种结果用 SnackBar 区分：取消**不弹**（取消不是错误）、相机起不来与
  /// 扫错码各给一句可操作的话（文案与登录页同源，见 [qrScanOutcomeMessage]）。
  Future<void> _scanQr() async {
    final nav = widget.onQrScanned;
    if (nav == null || _scanQrBusy) return;

    setState(() => _scanQrBusy = true);
    final outcome = await scanQrLoginCode(widget.onScanQr);
    if (!mounted) return;
    setState(() => _scanQrBusy = false);

    switch (outcome) {
      case QrScanCancelled():
        return;
      case QrScanCameraFailed() || QrScanForeignCode():
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(qrScanOutcomeMessage(outcome))));
      case QrScanScene(:final scene):
        nav(scene);
    }
  }

  Future<void> _loadGroups() async {
    if (_loadingGroups || _groups != null) return;
    setState(() {
      _loadingGroups = true;
      _groupsError = null;
    });
    try {
      final groups = await widget.loadGroups();
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _loadingGroups = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingGroups = false;
        _groupsError = '读取对话列表失败：$e';
      });
    }
  }

  Future<void> _loadStats() async {
    final root = _draft?.localRoot;
    if (root == null || root.trim().isEmpty) {
      setState(() => _stats = LocalSyncStats.empty);
      return;
    }
    setState(() => _loadingStats = true);
    try {
      final groups = await widget.scanGroups();
      if (!mounted) return;
      setState(() {
        _stats = groups.isEmpty
            ? LocalSyncStats.empty
            : LocalSyncStats(
                groupCount: groups.length,
                fileCount: groups.fold(0, (s, g) => s + g.fileCount),
                totalBytes: groups.fold(0, (s, g) => s + g.totalBytes),
              );
        _loadingStats = false;
      });
    } catch (e) {
      if (!mounted) return;
      SpbLog.warn('统计本地同步目录失败', {'error': e.toString()});
      setState(() {
        _stats = LocalSyncStats.empty;
        _loadingStats = false;
      });
    }
  }

  /// 选择目录：**只回填 draft**，不落盘、不动同步状态。
  Future<void> _pickDirectory() async {
    final draft = _draft;
    if (draft == null) return;

    String? picked;
    try {
      picked = await widget.pickDirectory();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '无法打开目录选择器：$e');
      return;
    }
    if (!mounted) return;
    // null = 用户取消：保持原目录不变（与同步执行区块的取消语义一致）。
    if (picked == null) return;

    setState(() {
      _draft = draft.copyWith(localRoot: picked);
      _savedHint = false;
      // 目录变了 → 旧统计描述的是旧目录，清掉等保存后重算。
      _stats = null;
    });
  }

  void _setScopeAll(bool all) {
    final draft = _draft;
    if (draft == null) return;
    setState(() {
      _draft = draft.copyWith(scope: draft.scope.copyWith(allGroups: all));
      _savedHint = false;
    });
    // 展开勾选列表时才拉对话（避免默认「全部」也白拉一页）。
    if (!all) _loadGroups();
  }

  void _toggleGroup(String groupId, bool selected) {
    final draft = _draft;
    if (draft == null) return;
    final ids = List<String>.of(draft.scope.groupIds);
    if (selected) {
      ids.add(groupId);
    } else {
      ids.remove(groupId);
    }
    setState(() {
      _draft = draft.copyWith(scope: draft.scope.copyWith(groupIds: ids));
      _savedHint = false;
    });
  }

  void _setIncludeMedia(bool value) {
    final draft = _draft;
    if (draft == null) return;
    setState(() {
      _draft = draft.copyWith(
        filter: draft.filter.copyWith(includeMedia: value),
      );
      _savedHint = false;
    });
  }

  void _setMaxSizeFromField(String raw) {
    final draft = _draft;
    if (draft == null) return;
    final mb = int.tryParse(raw.trim());
    // 空/非法输入：不改 draft（保存时会由 [_commitMaxSize] 用原值兜底），
    // 也不报错——用户还在输入中。
    if (mb == null || mb < 0) return;
    setState(() {
      _draft = draft.copyWith(
        filter: draft.filter.copyWith(maxFileSize: mb * 1024 * 1024),
      );
      _savedHint = false;
    });
  }

  void _setSinceDays(int? days) {
    final draft = _draft;
    if (draft == null) return;
    setState(() {
      _draft = draft.copyWith(sinceDays: days, clearSinceDays: days == null);
      _savedHint = false;
    });
  }

  void _setAutoGroupOpen(bool value) {
    final draft = _draft;
    if (draft == null) return;
    setState(() {
      _draft = draft.copyWith(auto: draft.auto.copyWith(onGroupOpen: value));
      _savedHint = false;
    });
  }

  void _setAutoOnLaunch(bool value) {
    final draft = _draft;
    if (draft == null) return;
    setState(() {
      _draft = draft.copyWith(auto: draft.auto.copyWith(onLaunch: value));
      _savedHint = false;
    });
  }

  void _setAutoInterval(int? minutes) {
    final draft = _draft;
    if (draft == null || minutes == null) return;
    setState(() {
      _draft = draft.copyWith(
        auto: draft.auto.copyWith(intervalMinutes: minutes),
      );
      _savedHint = false;
    });
  }

  Future<bool> _save() async {
    final draft = _draft;
    if (draft == null || _saving) return false;

    setState(() {
      _saving = true;
      _error = null;
      _savedHint = false;
    });

    try {
      await widget.saveSettings(draft);
      if (!mounted) return false;
      setState(() {
        _saving = false;
        _saved = draft;
        _savedHint = true;
      });
      // 保存后重算统计：目录可能变了（旧统计已失效）。
      unawaited(_loadStats());
      return !_dirty;
    } catch (e) {
      if (!mounted) return false;
      setState(() {
        _saving = false;
        _error = '保存失败：$e';
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('保存失败，修改已保留，请重试')));
      return false;
    }
  }

  Future<void> _confirmLeave(Object? result) async {
    if (_confirmingLeave || _saving || !_dirty) return;
    _confirmingLeave = true;
    try {
      final save = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: const Text('有未保存的修改'),
          content: const Text('保存后离开，或放弃这次同步设置的修改。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('继续编辑'),
            ),
            TextButton(
              key: const ValueKey('settings-discard-leave'),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('放弃修改'),
            ),
            FilledButton(
              key: const ValueKey('settings-save-leave'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('保存并离开'),
            ),
          ],
        ),
      );
      if (save == null || !mounted) return;
      if (save && !await _save()) return;
      if (!mounted) return;
      if (!save) {
        setState(() {
          _draft = _saved;
          _syncMaxSizeField(_saved!);
        });
      }
      // 等 PopScope 收到新的 canPop，避免再次拦截已经确认的返回操作。
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) {
        final handled = await Navigator.of(context).maybePop(result);
        // 分支根页先交给 Router；整个应用都没有上一页时才完成系统返回。
        if (!handled && mounted) {
          final router = Router.maybeOf(context);
          final routed = await router?.routerDelegate.popRoute() ?? false;
          if (!routed && mounted) await SystemNavigator.pop();
        }
      }
    } finally {
      _confirmingLeave = false;
    }
  }

  /// 清理本地目录：选策略 → 预览计划 → 确认 → 执行。
  Future<void> _prune() async {
    final draft = _draft;
    if (draft == null || _pruning) return;
    if (!draft.hasLocalRoot) {
      setState(() => _error = '请先选择同步目录');
      return;
    }

    final policy = await _askPrunePolicy();
    if (policy == null || !mounted) return; // 用户取消

    setState(() => _error = null);

    // ## 为什么「扫描 + 预览 + 确认」期间**不**显示进度
    //
    // 这段是同步的（扫描本地目录 + 纯函数算计划），耗时在毫秒级；而确认对话框
    // 会一直等着用户点，此时转圈既没有信息量，又会让界面看起来「还在忙」。
    // 进度只应该覆盖**真正在执行删除**的那一段。
    try {
      final groups = await widget.scanGroups();
      if (!mounted) return;

      // 计划是纯函数（domain），页面直接算——它只做「哪些有资格删」的规则，
      // 不碰磁盘。
      final plan = buildPrunePlan(groups: groups, policy: policy);
      if (!mounted) return;

      if (plan.isEmpty) {
        setState(() => _error = '没有符合条件的历史数据需要清理');
        return;
      }

      // 删除前必须确认，且文案含具体数量与体积。
      final confirmed = await _confirmPrune(plan);
      if (!mounted || confirmed != true) return;

      setState(() => _pruning = true);
      final outcome = await widget.executePrune(plan);
      if (!mounted) return;
      setState(() {
        _pruning = false;
        if (outcome.hasFailures) {
          final first = outcome.failed.entries.first;
          _error =
              '清理完成：删除 ${outcome.deleted} 个，'
              '${outcome.failed.length} 个失败（${first.key}：${first.value}）';
        } else {
          _savedHint = true;
        }
      });
      unawaited(_loadStats());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pruning = false;
        _error = '清理失败：$e';
      });
    }
  }

  /// 询问清理策略。
  ///
  /// ## 为什么用一个 [RadioGroup] 而不是三个 `groupValue`
  ///
  /// `RadioListTile.groupValue` / `onChanged` 在 Flutter 3.32 起已弃用，改由
  /// 祖先 [RadioGroup] 统一持有选中值与回调。用弃用 API 会留下 analyzer 噪音，
  /// 且未来版本会移除。
  ///
  /// 「全部删除」用哨兵值 [_pruneAllSentinel] 表达，这样三个选项共用一个
  /// `RadioGroup<int>`（而不是「天数」与「全部」两个不同类型的选择）。
  Future<PrunePolicy?> _askPrunePolicy() {
    var choice = 30;
    return showDialog<PrunePolicy>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('清理本地文件'),
          // 三个单选行 + 说明文字在窄屏上会顶到按钮；`scrollable` 只滚内容区。
          scrollable: true,
          content: RadioGroup<int>(
            groupValue: choice,
            onChanged: (v) => setDialogState(() => choice = v ?? 30),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const RadioListTile<int>(
                  key: ValueKey('settings-prune-7d'),
                  value: 7,
                  title: Text('删除超过 7 天未更新的对话目录'),
                ),
                const RadioListTile<int>(
                  key: ValueKey('settings-prune-30d'),
                  value: 30,
                  title: Text('删除超过 30 天未更新的对话目录'),
                ),
                const RadioListTile<int>(
                  key: ValueKey('settings-prune-all'),
                  value: _pruneAllSentinel,
                  title: Text('全部删除'),
                ),
                const SizedBox(height: SpbSpacing.sm),
                Text(
                  '只清理 group_id 形状的目录，你自己的文件不会被删除。'
                  '云端副本不受影响，清理后可用「立即同步」重新拉取。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('settings-prune-next'),
              onPressed: () => Navigator.of(context).pop(
                // days = 0 是**显式「全部可删」**语义（见 PruneOlderThanDays）。
                PruneOlderThanDays(
                  days: choice == _pruneAllSentinel ? 0 : choice,
                  nowUnix: nowUnix(),
                ),
              ),
              child: const Text('下一步'),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool?> _confirmPrune(PrunePlan plan) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('确认清理'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(plan.summarize()),
          const SizedBox(height: SpbSpacing.sm),
          Text(
            '此操作不可撤销（云端副本仍在）。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('settings-prune-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('删除'),
        ),
      ],
    ),
  );

  /// 退出登录（两段式：先确认，再调注入的回调）。
  ///
  /// ## `_signingOut` 这道护栏属于「防御性」，UI 结构已基本堵住
  ///
  /// 入口 ListTile 在 `_signingOut` 为 true 时 `onTap` 直接置 null，故正常路径
  /// 下走不到这里。它仍然保留，是因为 `setState` 到重建之间有一个窗口：
  /// 多点触控下第二次 tap 可能在重建前就完成命中测试。这个窗口无法用
  /// widget test 稳定复现（实测：去掉该判断后全部用例仍绿），故这里如实
  /// 说明它**没有测试覆盖**，而不是假装有。
  Future<void> _signOut() async {
    final handler = widget.onSignOut;
    if (handler == null || _signingOut) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('将清除本机保存的登录凭证，下次需要重新登录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('settings-sign-out-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    setState(() => _signingOut = true);
    try {
      await handler();
      // 成功后**不**复位 `_signingOut`：调用方会导航走本页（登出后回登录页），
      // 期间按钮不应再可点。若调用方选择留在本页（如未接路由的用法），
      // 那也说明它有自己的处理，不应该看到按钮又变回可点而重复登出。
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _signingOut = false;
        _error = '退出登录失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(_confirmLeave(result));
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          // 标签导航。用显式 controller 而不是 DefaultTabController：本页的
          // 内容不是 TabBarView（见 _buildBody 的说明），只需 TabController
          // 提供指示器与选中态。
          bottom: TabBar(
            key: const ValueKey('settings-tabs'),
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [
              Tab(key: ValueKey('settings-tab-general'), text: '通用'),
              Tab(key: ValueKey('settings-tab-sync'), text: '交付物同步'),
            ],
          ),
          actions: [
            if (_dirty)
              TextButton(
                key: const ValueKey('settings-save'),
                onPressed: _saving ? null : _save,
                child: Text(_saving ? '保存中…' : '保存'),
              ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
            child: _buildBody(),
          ),
        ),
        bottomNavigationBar: _dirty
            ? SafeArea(
                top: false,
                child: Padding(
                  padding: SpbSpacing.cardPadding,
                  child: Text(
                    _saving ? '正在保存修改…' : '同步设置有未保存的修改，请点右上角「保存」',
                    key: const ValueKey('settings-unsaved-notice'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              )
            : null,
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());

    final draft = _draft;
    if (draft == null) {
      return Center(
        child: Padding(
          padding: SpbSpacing.pagePadding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error ?? '读取设置失败'),
              const SizedBox(height: SpbSpacing.lg),
              FilledButton.tonal(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: SpbSpacing.pagePadding,
      children: [
        // ## 为什么是「一个 ListView + 两个 Offstage 区块」而不是 TabBarView
        //
        // 两个标签的内容在源码里仍按原来的顺序摆在本列表里（通用项在上半段
        // 与下半段各有一块，同步项在中间），只是各自被 Offstage 包住：
        //
        // 1. **状态必须跨标签保留**。`SyncRunSection` 里有刚扫出来的待回传
        //    清单与上一轮同步结果，`UserPreferencesCard` 里有用户填了一半的
        //    草稿。换标签就销毁重建（丢数据）比多留一棵子树贵得多。
        //    `Offstage` 只跳过绘制与命中测试，Element / State / 数据全留
        //    （与 §6.46 侧边栏同一手法）。
        // 2. **不会让 find 到隐藏内容**。`RenderOffstage` 会被测试框架识别，
        //    `find.*` 默认 `skipOffstage: true`，因此隐藏标签里的同名 key
        //    不会让 `findsOneWidget` 变 `findsNWidget`。
        // 3. **不重复画目录卡片**。目录只在本页画一处（曾经同步页也画一份，
        //    两边选目录的行为还不一致）。
        Offstage(
          offstage: !_onGeneral,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 外观：与其余设置项不同，**选中即保存**（不走 draft）。见
              // [SaveThemeMode] 的说明——主题需要即时反馈。
              if (widget.loadThemeMode != null &&
                  widget.saveThemeMode != null) ...[
                const SectionTitle('外观', highlight: true),
                Card(
                  key: const ValueKey('settings-appearance'),
                  margin: EdgeInsets.zero,
                  child: RadioGroup<ThemeMode>(
                    groupValue: _themeMode,
                    onChanged: (v) {
                      if (v != null) _setThemeMode(v);
                    },
                    child: Column(
                      children: [
                        for (final mode in SpbThemeMode.all)
                          RadioListTile<ThemeMode>(
                            key: ValueKey('settings-theme-${mode.name}'),
                            value: mode,
                            title: Text(SpbThemeMode.label(mode)),
                            // 未读到当前值时禁用：宁可让用户等一帧，也不显示一个
                            // 可能错的选中项。
                            enabled: _themeMode != null,
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: SpbSpacing.lg),
              ],
              // 安全：本机门禁（issue #94）。与外观同属「选中即保存」，
              // 因为开/关的效果要立刻能看到（下次冷启动弹不弹验证框）。
              if (widget.loadBiometricLock != null &&
                  widget.saveBiometricLock != null) ...[
                const SectionTitle('安全', highlight: true),
                Card(
                  key: const ValueKey('settings-security'),
                  margin: EdgeInsets.zero,
                  child: SwitchListTile(
                    key: const ValueKey('settings-biometric-lock'),
                    secondary: const Icon(Icons.fingerprint),
                    title: const Text('生物识别解锁'),
                    subtitle: Text(_biometricLockSubtitle),
                    // 读不到状态 / 设备不可用时禁用：一个点不动的开关，
                    // 比一个不显示的开关更容易让人以为「应用坏了」——
                    // 故同时用 subtitle 说明原因（见 _biometricLockSubtitle）。
                    value: _biometricLock?.enabled ?? false,
                    onChanged:
                        (_biometricLock == null ||
                            !_biometricLock!.usable ||
                            _togglingBiometric)
                        ? null
                        : _toggleBiometricLock,
                  ),
                ),
                const SizedBox(height: SpbSpacing.lg),
              ],
            ],
          ),
        ),

        // ---- 交付物同步标签 ----
        Offstage(
          offstage: !_onSync,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SectionTitle('同步目录', highlight: true),
              _DirectoryCard(
                localRoot: draft.localRoot,
                // 有未保存改动时不标「默认」：那行字描述的是**已保存**的
                // 事实，而用户刚选的新目录还未落盘（且一旦保存就不再是
                // 默认值），标签会在下一帧自相矛盾。
                isDefault: widget.localRootIsDefault && !_dirty,
                onPick: _pickDirectory,
                onOpenDirectory:
                    widget.onOpenDirectory == null ||
                        draft.localRoot == null ||
                        draft.localRoot!.isEmpty
                    ? null
                    : () async {
                        final ok = await widget.onOpenDirectory!(
                          draft.localRoot!,
                        );
                        if (!mounted) return;
                        if (!ok) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('无法打开目录，请检查路径是否存在')),
                          );
                        }
                      },
              ),
              const SizedBox(height: SpbSpacing.lg),

              // 常用操作靠近目录；仍只执行已保存设置，草稿不能越过禁用检查。
              if (widget.runSync != null) ...[
                SyncRunSection(
                  runSync: widget.runSync!,
                  localRoot: draft.localRoot,
                  hasUnsavedChanges: _dirty,
                  scanDirtyFiles: widget.scanDirtyFiles,
                  uploadChanges: widget.uploadChanges,
                  loadSyncReviews: widget.loadSyncReviews,
                  resolveSyncReview: widget.resolveSyncReview,
                  todoChanges: widget.todoChanges,
                ),
                const SizedBox(height: SpbSpacing.lg),
              ],
              _SyncChannelsCard(schedulesEnabled: widget.showAutoSync),
              const SizedBox(height: SpbSpacing.lg),

              const SectionTitle('同步范围', highlight: true),
              Card(
                margin: EdgeInsets.zero,
                child: Column(
                  children: [
                    SwitchListTile(
                      key: const ValueKey('settings-scope-all'),
                      value: draft.scope.allGroups,
                      onChanged: _setScopeAll,
                      title: const Text('全部对话'),
                      subtitle: const Text('同步该账号下所有对话的交付物'),
                    ),
                    if (!draft.scope.allGroups) _buildGroupPicker(draft),
                  ],
                ),
              ),
              const SizedBox(height: SpbSpacing.lg),

              const SectionTitle('过滤与范围', highlight: true),
              Card(
                margin: EdgeInsets.zero,
                child: Column(
                  children: [
                    SwitchListTile(
                      key: const ValueKey('settings-include-media'),
                      value: draft.filter.includeMedia,
                      onChanged: _setIncludeMedia,
                      title: const Text('同步图片与音视频'),
                      subtitle: const Text('默认关闭：生产环境中媒体占交付物体积的绝大多数'),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      title: const Text('单文件上限'),
                      subtitle: const Text('超过此大小的文件跳过；0 表示不限'),
                      trailing: SizedBox(
                        width: 96,
                        child: TextField(
                          key: const ValueKey('settings-max-file-size'),
                          controller: _maxSizeController,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          textAlign: TextAlign.end,
                          onChanged: _setMaxSizeFromField,
                          decoration: const InputDecoration(
                            suffixText: 'MB',
                            isDense: true,
                          ),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      title: const Text('拉取范围'),
                      subtitle: const Text('只同步最近变动过的交付物；「不限」会拉全部历史'),
                      trailing: DropdownButton<int?>(
                        key: const ValueKey('settings-since-days'),
                        value: draft.sinceDays,
                        onChanged: _setSinceDays,
                        items: const [
                          DropdownMenuItem(value: null, child: Text('不限')),
                          DropdownMenuItem(value: 7, child: Text('近 7 天')),
                          DropdownMenuItem(value: 30, child: Text('近 30 天')),
                          DropdownMenuItem(value: 90, child: Text('近 90 天')),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SpbSpacing.lg),

              // 自动同步：仅桌面端渲染（见 [SettingsPage.showAutoSync] 的说明）。
              if (widget.showAutoSync) ...[
                const SectionTitle('自动同步', highlight: true),
                Card(
                  margin: EdgeInsets.zero,
                  child: Column(
                    children: [
                      SwitchListTile(
                        key: const ValueKey('settings-auto-sync-on-group-open'),
                        value: draft.auto.onGroupOpen,
                        onChanged: _setAutoGroupOpen,
                        title: const Text('进入对话时按需同步'),
                        // 说清「按需」的含义：不是每次进都拉，而是先判定有没有新的。
                        subtitle: const Text('打开对话时先检查该对话有没有新交付物，有才拉取'),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        key: const ValueKey('settings-auto-sync-on-launch'),
                        value: draft.auto.onLaunch,
                        onChanged: _setAutoOnLaunch,
                        title: const Text('启动后自动同步一次'),
                        subtitle: const Text('打开应用并完成登录后拉取一轮'),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        title: const Text('周期同步'),
                        subtitle: const Text('应用运行期间每隔一段时间自动拉取一轮'),
                        trailing: DropdownButton<int>(
                          key: const ValueKey('settings-auto-sync-interval'),
                          value: draft.auto.intervalMinutes,
                          onChanged: _setAutoInterval,
                          items: const [
                            DropdownMenuItem(value: 0, child: Text('关闭')),
                            DropdownMenuItem(value: 15, child: Text('每 15 分钟')),
                            DropdownMenuItem(value: 30, child: Text('每 30 分钟')),
                            DropdownMenuItem(value: 60, child: Text('每小时')),
                            DropdownMenuItem(value: 180, child: Text('每 3 小时')),
                          ],
                        ),
                      ),
                      if (draft.auto.isEnabled) ...[
                        const Divider(height: 1),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.info_outline, size: 16),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  // 首次全量同步可能很大（生产实测 5666 条 / 4.7 GB）。
                                  // 不说清楚会让用户以为「开了自动同步却卡住」——
                                  // 那其实是正在下第一批。
                                  '自动同步只从云端拉取到本地（不会上传本地改动）。'
                                  '首次同步会拉取全部历史交付物，可能较慢且占用较多流量，'
                                  '可用上方「拉取范围」限制。',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: SpbSpacing.lg),
              ],

              const SectionTitle('本地数据', highlight: true),
              _StatsCard(
                stats: _stats,
                loading: _loadingStats,
                pruning: _pruning,
                canPrune: draft.hasLocalRoot,
                onPrune: _prune,
              ),

              if (widget.loadDownloadedFiles != null &&
                  widget.deleteDownloadedFiles != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                const SectionTitle('下载副本', highlight: true),
                DownloadedFilesCard(
                  loadFiles: widget.loadDownloadedFiles!,
                  deleteFiles: widget.deleteDownloadedFiles!,
                ),
              ],

              const SizedBox(height: SpbSpacing.lg),
            ],
          ),
        ),

        // ---- 通用标签（下半段）----
        Offstage(
          offstage: !_onGeneral,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 通知订阅：仅在两端都注入了读写入口时展示（成对判断，避免出现
              // 有读无写的半截区块）。
              if (widget.loadNotifications != null &&
                  widget.saveNotifications != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                NotificationSubscriptionsCard(
                  load: widget.loadNotifications!,
                  save: widget.saveNotifications!,
                ),
              ],

              // 个人偏好：同样成对判断（有读无写的半截区块会让用户以为改不了）。
              if (widget.loadPreferences != null &&
                  widget.savePreferences != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                UserPreferencesCard(
                  load: widget.loadPreferences!,
                  save: widget.savePreferences!,
                  agentOptions: widget.preferenceAgentOptions,
                  fallbackDisplayName: widget.preferenceFallbackDisplayName,
                ),
              ],

              if (widget.voiceActivation != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                const SectionTitle('语音输入', highlight: true),
                VoiceActivationSettingsCard(
                  controller: widget.voiceActivation!,
                ),
                if (widget.onVoiceSendModeChanged != null &&
                    widget.onVoiceprintFilterChanged != null &&
                    widget.onHandsFreeWakeChanged != null &&
                    widget.onHandsFreeTtsChanged != null) ...[
                  const SizedBox(height: SpbSpacing.md),
                  ContinuousVoiceSettingsCard(
                    preferences: widget.voiceSendPreferences,
                    onModeChanged: widget.onVoiceSendModeChanged!,
                    onVoiceprintFilterChanged:
                        widget.onVoiceprintFilterChanged!,
                    onHandsFreeWakeEnabledChanged:
                        widget.onHandsFreeWakeChanged!,
                    onHandsFreeTtsEnabledChanged: widget.onHandsFreeTtsChanged!,
                  ),
                ],
              ],

              // 桌面能力项：移动端（visible == false）整段不展示。
              if (widget.desktopInfo.visible) ...[
                const SizedBox(height: SpbSpacing.lg),
                const SectionTitle('桌面集成', highlight: true),
                Card(
                  key: const ValueKey('settings-capabilities'),
                  margin: EdgeInsets.zero,
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.keyboard_outlined),
                        title: const Text('悬浮输入窗快捷键'),
                        subtitle: Text(widget.desktopInfo.hotkeyLabel),
                      ),
                      const Divider(height: 1),
                      // 托盘**已接线**（`desktop_integration.dart` 的
                      // `_installTrayMenu` 推送菜单、注册显示/快速输入/退出回调），
                      // 但「托盘图标是否真的出现在用户的桌面环境里」取决于
                      // appindicator 支持——那只能真机验证。故文案区分这两件事：
                      // 说「已接入菜单与回调」，而不是含糊的「未完成」（后者是
                      // 事实错误，会让用户以为托盘根本没做）。
                      const ListTile(
                        leading: Icon(Icons.notifications_none_outlined),
                        title: Text('系统托盘'),
                        subtitle: Text('已接入菜单与回调（图标是否显示取决于桌面环境）'),
                        enabled: false,
                      ),
                      if (widget.loadLaunchAtStartup != null) ...[
                        const Divider(height: 1),
                        SwitchListTile(
                          key: const ValueKey('settings-launch-at-startup'),
                          // SwitchListTile 的左侧图标参数叫 secondary（不是 leading）。
                          secondary: const Icon(
                            Icons.power_settings_new_outlined,
                          ),
                          title: const Text('开机自启'),
                          subtitle: const Text('登录系统后自动在托盘启动'),
                          // 读不到状态（null）时禁用：宁可显示「未知」也不显示
                          // 一个可能是假的「已关闭」。
                          value: _launchAtStartup ?? false,
                          onChanged:
                              (_launchAtStartup == null || _togglingLaunch)
                              ? null
                              : _toggleLaunchAtStartup,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),

        // 错误与已保存提示不属于任何单个标签：它们描述的是「保存这页设置」
        // 这个动作的结果，而保存按钮在 AppBar 上、两个标签都可能触发。
        // 故放在所有 Offstage 外面，无论当前看哪个标签都看得见。
        if (_error != null) ...[
          const SizedBox(height: SpbSpacing.lg),
          _Banner(message: _error!, danger: true),
        ],
        if (_savedHint && !_dirty) ...[
          const SizedBox(height: SpbSpacing.lg),
          const _Banner(
            key: ValueKey('settings-saved'),
            message: '设置已保存',
            danger: false,
          ),
        ],

        // ---- 通用标签（账号区）----
        Offstage(
          offstage: !_onGeneral,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 账号区标题只出现一次：扫一扫（若可接）与退出登录同属「账号」，
              // 分开各写一个 SectionTitle 会让这一小节出现两个同名标题。
              if (widget.loadLocalCapabilityGrants != null &&
                  widget.saveLocalCapabilityGrant != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                LocalCapabilitySettingsCard(
                  load: widget.loadLocalCapabilityGrants!,
                  save: widget.saveLocalCapabilityGrant!,
                ),
              ],
              if (widget.onScanQr != null || widget.onSignOut != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                const SectionTitle('账号', highlight: true),
              ],
              // 扫一扫：给**另一台设备**授权登录（本页是已登录状态下的入口，
              // 登录页那条只在未登录时出现）。
              if (widget.onScanQr != null && widget.onQrScanned != null)
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    key: const ValueKey('settings-scan-qr-login'),
                    leading: const Icon(Icons.qr_code_scanner),
                    title: const Text('扫一扫登录其他设备'),
                    // 说清方向：**另一台**设备出码、本机扫。反过来的「本机出码」
                    // 是登录页与 IdP 网页登录页的事，这里不该误导用户。
                    subtitle: const Text('用相机扫电脑上登录页的二维码，确认后那台设备即登录'),
                    trailing: _scanQrBusy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.qr_code_scanner, size: 18),
                    enabled: !_scanQrBusy,
                    onTap: _scanQrBusy ? null : _scanQr,
                  ),
                ),
              // 危险操作区放最后：与上面的普通设置项拉开距离，避免误触。
              if (widget.onSignOut != null) ...[
                // 与上一条（若存在）拉开间距，不再重复节标题。
                SizedBox(
                  height: widget.onScanQr == null
                      ? SpbSpacing.lg
                      : SpbSpacing.md,
                ),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    key: const ValueKey('settings-sign-out'),
                    leading: Icon(
                      Icons.logout,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: const Text('退出登录'),
                    subtitle: const Text('清除本机登录凭证'),
                    enabled: !_signingOut,
                    onTap: _signingOut ? null : _signOut,
                  ),
                ),
              ],
              if (widget.onOpenAccountSecurity != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    key: const ValueKey('settings-account-security'),
                    leading: const Icon(Icons.security_outlined),
                    title: const Text('账号安全（Passkey）'),
                    // 说明「会跳出去」：用户点完看到浏览器弹出来才不会被吓到，
                    // 也知道回来的路（本站登录页仍在）。
                    subtitle: const Text('在浏览器中管理 Passkey 与双因素认证'),
                    trailing: _openingAccountSecurity
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.open_in_new, size: 18),
                    enabled: !_openingAccountSecurity,
                    onTap: _openingAccountSecurity
                        ? null
                        : _openAccountSecurity,
                  ),
                ),
              ],
              if (widget.onOpenMyTurns != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    key: const ValueKey('settings-my-turns-entry'),
                    leading: const Icon(Icons.history_outlined),
                    title: const Text('我的最近轮次'),
                    subtitle: const Text('跨对话回顾最近让 agent 做了什么'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: widget.onOpenMyTurns,
                  ),
                ),
              ],

              // 通知自检（issue #90）：发一条真的系统通知，验证「弹得出 + 点得回」。
              //
              // ## 为什么在设置页而不是「启动时自动跑」
              //
              // 自检要**等用户点通知**（最长 30 秒），启动时做会阻塞首屏；
              // 而且它是一条会真出现在系统通知中心的通知，不该在用户没要求时
              // 发出。报障时由用户主动点、把结论贴给我们，这是它的设计用途。
              if (widget.supportApi != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                SupportCasesCard(
                  api: widget.supportApi!,
                  initialCaseRef: widget.supportCaseRef,
                ),
              ],
              if (widget.noticeCenter != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                NoticeCenterCard(
                  key: ObjectKey(widget.noticeCenter),
                  center: widget.noticeCenter!,
                  onOpen: widget.onOpenNotice,
                ),
              ],
              if (widget.onRunNotificationSelfTest != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    key: const ValueKey('settings-notification-self-test'),
                    leading: const Icon(Icons.notifications_active_outlined),
                    title: const Text('通知自检'),
                    subtitle: Text(
                      _runningNotificationSelfTest
                          ? '已发出测试通知，等待你点击（最长 30 秒）…'
                          : _notificationSelfTestReport?.verdict ??
                                '发一条测试通知：验证它能否弹出、点击能否回到应用',
                    ),
                    trailing: _runningNotificationSelfTest
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.play_circle_outline),
                    enabled: !_runningNotificationSelfTest,
                    onTap: _runningNotificationSelfTest
                        ? null
                        : _runNotificationSelfTest,
                  ),
                ),
              ],

              // 后台检查（仅 Android 注入）：WorkManager 是尽力而为的，
              // 这行读数就是「到底跑过没有」的唯一证据。
              if (widget.loadBackgroundCheck != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    key: const ValueKey('settings-background-check'),
                    leading: const Icon(Icons.schedule_outlined),
                    title: const Text('后台检查'),
                    subtitle: Text(_backgroundCheckSubtitle),
                    isThreeLine: true,
                  ),
                ),
              ],

              // 诊断：报障时把环境信息 + 最近日志导成一个文本文件（issue #40）。
              //
              // ## 为什么放在最后一节而不是「桌面集成」区块里
              //
              // 那个区块只在桌面端展示（`desktopInfo.visible`），而诊断入口在两端
              // 都可接（移动端会得到 `unsupported`）。混进去会让移动端因为
              // 「visible == false」而整个区块不渲染，入口跟着消失——而它本不属于
              // 「桌面集成」的语义（与托盘/快捷键无关）。
              if (widget.onExportDiagnostics != null) ...[
                const SizedBox(height: SpbSpacing.lg),
                Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    key: const ValueKey('settings-export-diagnostics'),
                    leading: const Icon(Icons.bug_report_outlined),
                    title: const Text('导出诊断日志'),
                    subtitle: const Text('包含版本、平台与最近日志；已对疑似凭据掩码'),
                    // 在途时用转圈替掉右侧箭头：保存对话框是模态的，用户看不到
                    // 「已在处理」就会再点一下。
                    trailing: _exportingDiagnostics
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_alt_outlined),
                    enabled: !_exportingDiagnostics,
                    onTap: _exportingDiagnostics ? null : _exportDiagnostics,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: SpbSpacing.xl),
      ],
    );
  }

  Widget _buildGroupPicker(SyncSettings draft) {
    if (_loadingGroups) {
      return const Padding(
        padding: EdgeInsets.all(SpbSpacing.lg),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_groupsError != null) {
      return ListTile(
        title: Text(_groupsError!),
        trailing: TextButton(onPressed: _loadGroups, child: const Text('重试')),
      );
    }
    final groups = _groups ?? const <ChatGroup>[];
    if (groups.isEmpty) {
      return const ListTile(title: Text('没有可选的对话'));
    }

    return Column(
      children: [
        const Divider(height: 1),
        for (final g in groups)
          CheckboxListTile(
            key: ValueKey('settings-group-${g.id}'),
            value: draft.scope.groupIds.contains(g.id),
            onChanged: (v) => _toggleGroup(g.id, v ?? false),
            title: Text(g.title, overflow: TextOverflow.ellipsis),
            subtitle: g.isArchived ? const Text('已归档') : null,
            dense: true,
          ),
      ],
    );
  }
}

/// 分节标题。

/// 交付物同步的「通道地图」。
///
/// ## 为什么需要这张卡
///
/// 下行同步有四条入口（手动 / 启动后一次 / 周期 / 进对话按需），它们共用
/// 同一套目录与过滤配置，又各自有独立的开关。没有一张把它们说清的卡时，
/// 用户只能靠「试」来理解：开了「周期同步」却问「为什么我没点它也在下载」，
/// 或开了自动同步却发现什么都没发生（其实没选目录）。
///
/// ## 为什么把「不会上传」写在地图上
///
/// 四条下行通道**都是单向的**（云端 → 本地），而本地改动只能走「回传改动」
/// 那一条显式通道。这两个方向极易被读成同一件事（「同步」在用户心里通常是
/// 双向的），故单独占一行而不是只写在按钮下方的小字里。
///
/// [schedulesEnabled] 为 false（移动端）时，三条定时通道不列入——它们在
/// 本端根本不会执行（后台定时器会被系统冻结/杀掉，见 §6.42），把它们写
/// 成「可用」是在骗用户。
class _SyncChannelsCard extends StatelessWidget {
  const _SyncChannelsCard({required this.schedulesEnabled});

  /// 本端是否装配了自动同步排程器（仅桌面端）。
  final bool schedulesEnabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      key: const ValueKey('settings-sync-channels'),
      child: ExpansionTile(
        title: const Text('同步方式说明'),
        subtitle: Text(schedulesEnabled ? '支持手动和自动下载' : '本设备仅支持手动下载'),
        childrenPadding: SpbSpacing.cardPadding,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            schedulesEnabled
                ? '可立即同步，也可设置启动时、定时或进入对话时检查更新。所有下载共用本页的目录、范围与过滤设置。'
                : '点击「立即同步」下载交付物。移动端不在后台定时下载，请在需要时打开应用同步。',
            style: textTheme.bodyMedium,
          ),
          const SizedBox(height: SpbSpacing.sm),
          Text(
            '下载不会上传本地修改。需要交给 Agent 的改动，请先扫描并勾选文件，再选择「回传改动」。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 同步目录卡片。
class _DirectoryCard extends StatelessWidget {
  const _DirectoryCard({
    required this.localRoot,
    required this.onPick,
    this.isDefault = false,
    this.onOpenDirectory,
  });

  final String? localRoot;
  final VoidCallback onPick;

  /// 目录是否为应用给的**默认值**（而非用户选过的）。
  ///
  /// 为 `true` 时在路径下方加一行「默认，可修改」：没有它，用户无法区分
  /// 「这条路径是我配的」与「应用替我挑的」——而两者的心理预期不同
  /// （前者不该动，后者可以换）。
  final bool isDefault;

  /// 打开目录回调（null = 不展示「打开目录」按钮）。桌面端注入。
  final Future<void> Function()? onOpenDirectory;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final hasRoot = localRoot != null && localRoot!.trim().isNotEmpty;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: SpbSpacing.cardPadding,
        child: Row(
          children: [
            Icon(
              hasRoot ? Icons.folder_outlined : Icons.folder_off_outlined,
              color: hasRoot ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: SpbSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hasRoot ? localRoot! : '尚未选择（点右侧按钮选择）',
                    key: const ValueKey('settings-local-root'),
                    style: textTheme.bodyMedium?.copyWith(
                      color: hasRoot ? null : scheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 2,
                  ),
                  if (hasRoot && isDefault) ...[
                    const SizedBox(height: SpbSpacing.xxs),
                    Text(
                      '默认，可修改',
                      key: const ValueKey('settings-local-root-default'),
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: SpbSpacing.xxs),
                  Text(
                    // 「换目录会重置同步记录」必须写在用户能看到的地方：
                    // 否则他会以为同步出错了（明明同步过，怎么又要重下）。
                    // 「点保存才生效」同样必须写：本页现在直接带「立即同步」
                    // 按钮，不提醒的话用户会拿未保存的新目录去跑一轮。
                    '选择后需点右上角「保存」才生效；更换目录会重置同步记录'
                    '（已下载的文件不会自动迁移）',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: SpbSpacing.sm),
            TextButton(
              key: const ValueKey('settings-pick-directory'),
              onPressed: onPick,
              child: const Text('选择目录'),
            ),
            if (onOpenDirectory != null)
              TextButton.icon(
                key: const ValueKey('settings-open-directory'),
                onPressed: onOpenDirectory,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('打开目录'),
              ),
          ],
        ),
      ),
    );
  }
}

/// 本地统计 + 清理入口。
class _StatsCard extends StatelessWidget {
  const _StatsCard({
    required this.stats,
    required this.loading,
    required this.pruning,
    required this.canPrune,
    required this.onPrune,
  });

  final LocalSyncStats? stats;
  final bool loading;
  final bool pruning;
  final bool canPrune;
  final VoidCallback onPrune;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final s = stats;

    return Card(
      key: const ValueKey('settings-stats'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: SpbSpacing.cardPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: SpbSpacing.sm),
                child: LinearProgressIndicator(),
              )
            else if (s == null || s.isEmpty)
              Text('本地还没有同步过数据', style: textTheme.bodyMedium)
            else
              Wrap(
                spacing: SpbSpacing.lg,
                runSpacing: SpbSpacing.sm,
                children: [
                  Text('${s.groupCount} 个对话目录', style: textTheme.bodyMedium),
                  Text('${s.fileCount} 个文件', style: textTheme.bodyMedium),
                  Text(humanBytes(s.totalBytes), style: textTheme.bodyMedium),
                ],
              ),
            const SizedBox(height: SpbSpacing.md),
            OutlinedButton.icon(
              key: const ValueKey('settings-prune'),
              onPressed: (!canPrune || pruning) ? null : onPrune,
              icon: pruning
                  ? const SizedBox(
                      width: SpbSpacing.lg,
                      height: SpbSpacing.lg,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cleaning_services_outlined),
              label: Text(pruning ? '清理中…' : '清理本地文件'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 提示条（错误 / 成功）。
class _Banner extends StatelessWidget {
  const _Banner({super.key, required this.message, required this.danger});

  final String message;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: danger ? const ValueKey('settings-error') : null,
      padding: SpbSpacing.cardPadding,
      decoration: BoxDecoration(
        color: danger ? scheme.errorContainer : scheme.tertiaryContainer,
        borderRadius: SpbRadius.cardAll,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            danger ? Icons.error_outline : Icons.check_circle_outline,
            color: danger
                ? scheme.onErrorContainer
                : scheme.onTertiaryContainer,
          ),
          const SizedBox(width: SpbSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: danger
                    ? scheme.onErrorContainer
                    : scheme.onTertiaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
