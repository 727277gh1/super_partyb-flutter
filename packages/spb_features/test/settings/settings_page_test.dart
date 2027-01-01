import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart';

/// 设置页测试。
///
/// ## 这个测试防的是什么
///
/// 设置页的失败模式大多**静默**，而且代价高：
/// - **改动即时落盘** → 用户改到一半退出，留下混合配置（新目录 + 旧范围）；
/// - **选目录就落盘** → 用户想换个目录，旧目录的同步状态已被清掉（不可逆）；
/// - **「全部」与「勾选若干」同时生效** → 用户以为只同步 2 个对话，实际全同步；
/// - **移动端展示托盘/快捷键开关** → 点了没反应，用户以为功能坏了；
/// - **清理不确认就删** → 不可逆的数据损失。
///
/// 故这里逐条断言：表单草稿语义、保存整份提交、范围互斥、能力项按平台显隐、
/// 清理的「预览 → 确认」两段式。
/// 两个符合 `isGroupId` 形状（32 位小写十六进制）的目录名。
///
/// 写成字面量而非 `'a' * 32`：后者不是编译期常量，不能用在 `const` 构造里。
const _gidA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _gidB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void main() {
  _themeModeTests();
  _userPreferencesTests();
  _biometricLockTests();
  _accountSecurityTests();
  _scanQrLoginTests();
  _notificationSelfTestTests();
  _backgroundCheckTests();

  /// 把设置页放进最小可用的 MaterialApp。
  Future<void> pumpSettings(
    WidgetTester tester, {
    SyncSettings initial = const SyncSettings(),
    List<ChatGroup> groups = const [],
    List<LocalGroupStats> localGroups = const [],
    DesktopIntegrationInfo? desktopInfo,
    Future<void> Function(SyncSettings)? onSave,
    Future<PruneOutcome> Function(PrunePlan)? onPrune,
    Future<String?> Function()? pickDirectory,
    Future<SyncSettings> Function()? loadSettings,
    Future<void> Function()? onSignOut,
    Future<bool> Function()? loadLaunchAtStartup,
    Future<void> Function(bool)? setLaunchAtStartup,
    Future<ThemeMode> Function()? loadThemeMode,
    Future<void> Function(ThemeMode)? saveThemeMode,
    Future<DiagnosticsExportOutcome> Function()? onExportDiagnostics,
    Future<bool> Function()? onOpenAccountSecurity,
    bool showAutoSync = false,
    bool localRootIsDefault = false,
    SettingsTab tab = SettingsTab.general,
    RunSyncAction? runSync,
    ScanDirtyFilesAction? scanDirtyFiles,
    UploadChangesAction? uploadChanges,
  }) async {
    // ## 为什么要把测试窗口调高
    //
    // 设置页是一个 ListView，而 ListView **惰性构建**：屏幕外的条目在 widget
    // 树里根本不存在，`find.byKey` 自然找不到，`tap()` 也会因为坐标在窗口外
    // 而报 "would not hit test"。
    //
    // 默认测试窗口是 800×600，而设置页有 5 个分节（目录/范围/过滤/本地数据/
    // 桌面集成），必然超出一屏。用足够高的窗口让全部条目一次性构建，
    // 测试才是在验证页面逻辑而不是在验证滚动。
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: loadSettings ?? () async => initial,
          saveSettings: onSave ?? (_) async {},
          loadGroups: () async => groups,
          scanGroups: () async => localGroups,
          executePrune:
              onPrune ??
              (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: pickDirectory ?? () async => null,
          desktopInfo: desktopInfo ?? DesktopIntegrationInfo.hidden,
          onSignOut: onSignOut,
          loadLaunchAtStartup: loadLaunchAtStartup,
          setLaunchAtStartup: setLaunchAtStartup,
          loadThemeMode: loadThemeMode,
          saveThemeMode: saveThemeMode,
          onExportDiagnostics: onExportDiagnostics,
          onOpenAccountSecurity: onOpenAccountSecurity,
          showAutoSync: showAutoSync,
          localRootIsDefault: localRootIsDefault,
          initialTab: tab,
          runSync: runSync,
          scanDirtyFiles: scanDirtyFiles,
          uploadChanges: uploadChanges,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 构造一个对话。**不要**命名为 `group`——那会遮蔽 test 框架的 `group()`。
  ChatGroup chatGroup(String id, String title, {bool archived = false}) =>
      ChatGroup(
        id: id,
        userId: 'u1',
        title: title,
        status: archived ? 'archived' : 'active',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 2),
      );

  group('设置页：两个标签（通用 / 交付物同步）', () {
    testWidgets('两个标签都在，默认落在首个', (tester) async {
      // 账号区（退出登录）作为「通用标签的内容」锚点：它只在注入
      // onSignOut 时渲染，故这里显式注入。
      await pumpSettings(tester, onSignOut: () async {});

      expect(find.byKey(const ValueKey('settings-tabs')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-tab-general')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-tab-sync')), findsOneWidget);
      // 默认标签的内容（外观需要注入 load/saveThemeMode 才渲染，这里用
      // 账号区：它在通用标签末段）。
      expect(find.byKey(const ValueKey('settings-sign-out')), findsOneWidget);
    });

    testWidgets('两个标签的内容不重叠（offstage 不可见）', (tester) async {
      await pumpSettings(
        tester,
        initial: const SyncSettings(localRoot: '/r'),
        onSignOut: () async {},
        // 「立即同步」只在注入了 runSync 时渲染（同步执行区块），这里给它
        // 一个桩以便断言它的显隐。
        runSync: () async => SyncReport(),
      );

      // 通用标签：同步配置不可见。
      expect(
        find.byKey(const ValueKey('settings-pick-directory')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('sync-start-button')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('settings-tab-sync')));
      await tester.pumpAndSettle();

      // 同步标签：目录 / 范围 / 立即同步都在。
      expect(
        find.byKey(const ValueKey('settings-pick-directory')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('sync-start-button')), findsOneWidget);
      // 而账号区（通用标签）不可见。
      expect(find.byKey(const ValueKey('settings-sign-out')), findsNothing);
    });

    testWidgets('initialTab=sync 时首屏就是同步内容', (tester) async {
      await pumpSettings(tester, tab: SettingsTab.sync, onSignOut: () async {});

      expect(
        find.byKey(const ValueKey('settings-sync-channels')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('settings-sign-out')), findsNothing);
    });

    testWidgets('切标签不销毁草稿（改动仍在，保存按钮仍在）', (tester) async {
      // 这是选「Offstage 而不是 TabBarView」的全部理由：两个标签各自都有
      // 不可丢的 State（同步标签的草稿与扫描结果，通用标签的表单草稿）。
      await pumpSettings(tester, tab: SettingsTab.sync);

      await tester.tap(find.byKey(const ValueKey('settings-include-media')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-save')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-tab-general')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-tab-sync')));
      await tester.pumpAndSettle();

      final media = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-include-media')),
      );
      expect(media.value, isTrue, reason: '切标签不得重建 State——否则草稿会被静默抹掉');
      expect(find.byKey(const ValueKey('settings-save')), findsOneWidget);
    });

    testWidgets('错误与「已保存」提示不属于任何标签', (tester) async {
      // 保存按钮在 AppBar 上，两个标签都可能触发；提示若只活在某个标签里，
      // 用户切一下标签就看不到「失败了」。
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        onSave: (_) async => throw const StorageError('磁盘已满'),
      );

      await tester.tap(find.byKey(const ValueKey('settings-include-media')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(find.textContaining('磁盘已满'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-tab-general')));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('磁盘已满'),
        findsOneWidget,
        reason: '错误提示必须在另一个标签也看得见',
      );
    });
  });

  group('设置页：表单草稿语义（改动不即时落盘）', () {
    testWidgets('未改动时隐藏「保存」按钮', (tester) async {
      await pumpSettings(tester, tab: SettingsTab.sync);
      expect(
        find.byKey(const ValueKey('settings-save')),
        findsNothing,
        reason: '无改动时不该出现保存按钮（避免用户以为必须点一下）',
      );
    });

    testWidgets('切换媒体开关后出现保存按钮，但未保存前不落盘', (tester) async {
      var saves = 0;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        onSave: (_) async => saves++,
      );

      await tester.tap(find.byKey(const ValueKey('settings-include-media')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('settings-save')),
        findsOneWidget,
        reason: '有未保存改动时应出现保存入口',
      );
      expect(saves, 0, reason: '未点保存不得落盘');
    });

    testWidgets('点保存把整份设置一次性提交', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        onSave: (s) async => saved = s,
      );

      await tester.tap(find.byKey(const ValueKey('settings-include-media')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved, isNotNull);
      expect(saved!.filter.includeMedia, isTrue, reason: '保存的应是用户刚改的值');
      expect(
        find.byKey(const ValueKey('settings-saved')),
        findsOneWidget,
        reason: '保存成功应有明确反馈',
      );
    });

    testWidgets('选目录只回填草稿：不落盘、不改已保存状态', (tester) async {
      // 回归防线：若选目录就落盘，用户「想换一个目录」时旧目录的同步状态
      // 已被清掉——那是不可逆的（增量游标已丢，下次要全量重拉）。
      var saves = 0;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        pickDirectory: () async => '/home/u/new-root',
        onSave: (_) async => saves++,
      );

      await tester.tap(find.byKey(const ValueKey('settings-pick-directory')));
      await tester.pumpAndSettle();

      expect(find.text('/home/u/new-root'), findsOneWidget);
      expect(saves, 0, reason: '选目录不得落盘，保存才落盘');
    });

    testWidgets('取消选目录不改变现有目录', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/u/keep-me'),
        pickDirectory: () async => null, // 用户取消
      );

      await tester.tap(find.byKey(const ValueKey('settings-pick-directory')));
      await tester.pumpAndSettle();

      expect(find.text('/home/u/keep-me'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-save')),
        findsNothing,
        reason: '取消不构成改动',
      );
    });
  });

  group('设置页：默认目录标记（localRootIsDefault）', () {
    testWidgets('默认目录显示「默认，可修改」，用户选过的只显示路径', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/me/Super PartyB'),
        localRootIsDefault: true,
      );
      expect(
        find.byKey(const ValueKey('settings-local-root-default')),
        findsOneWidget,
        reason: '默认值目录必须标注出来，否则用户分不清「配的」与「应用猜的」',
      );

      // 用户绑定过目录（isDefault=false）时不显示标签。
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/me/own-root'),
      );
      expect(
        find.byKey(const ValueKey('settings-local-root-default')),
        findsNothing,
      );
    });

    testWidgets('未配置目录时不显示「默认」标签（无路径可标）', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        localRootIsDefault: true,
      );
      // 此时卡片走「尚未选择」分支，标签只随路径出现。
      expect(
        find.byKey(const ValueKey('settings-local-root-default')),
        findsNothing,
      );
    });

    testWidgets('用户改了草稿后「默认」标签消失（未保存前不双标）', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/me/Super PartyB'),
        pickDirectory: () async => '/home/me/own-root',
        localRootIsDefault: true,
      );

      expect(
        find.byKey(const ValueKey('settings-local-root-default')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('settings-pick-directory')));
      await tester.pumpAndSettle();

      expect(find.text('/home/me/own-root'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-local-root-default')),
        findsNothing,
        reason:
            '草稿已换目录，标签（描述已落盘事实）必须先消失，'
            '否则同一张卡片同时说「默认」和显示别的路径',
      );
    });
  });

  group('设置页：同步范围', () {
    testWidgets('默认「全部对话」开启，不展示勾选列表', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        groups: [chatGroup('g1', '对话一')],
      );

      final sw = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-scope-all')),
      );
      expect(sw.value, isTrue, reason: '默认全部：设置页没有 group 上下文');
      expect(
        find.byKey(const ValueKey('settings-group-g1')),
        findsNothing,
        reason: '「全部」模式下勾选列表无意义，不该展示',
      );
    });

    testWidgets('关掉「全部」后展示可勾选的对话并保存选中项', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        groups: [chatGroup('g1', '对话一'), chatGroup('g2', '对话二')],
        onSave: (s) async => saved = s,
      );

      await tester.tap(find.byKey(const ValueKey('settings-scope-all')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-group-g1')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-group-g2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.scope.allGroups, isFalse);
      expect(saved!.scope.groupIds, ['g2']);
    });

    testWidgets('重新打开「全部」时保留已勾选项（用户可来回切换）', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        groups: [chatGroup('g1', '对话一')],
        onSave: (s) async => saved = s,
      );

      await tester.tap(find.byKey(const ValueKey('settings-scope-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-group-g1')));
      await tester.pumpAndSettle();
      // 再打开「全部」：勾选项应保留（否则用户来回切一次就丢了勾选）。
      await tester.tap(find.byKey(const ValueKey('settings-scope-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.scope.allGroups, isTrue);
      expect(saved!.scope.groupIds, ['g1']);
    });

    testWidgets('已归档对话也可勾选并标注状态', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(
          scope: SyncScopeConfig(allGroups: false, groupIds: ['g1']),
        ),
        groups: [chatGroup('g1', '旧对话', archived: true)],
      );

      expect(find.text('已归档'), findsOneWidget);
    });
  });

  group('设置页：过滤与拉取范围', () {
    testWidgets('媒体开关默认关闭（生产媒体占体积绝大多数）', (tester) async {
      await pumpSettings(tester, tab: SettingsTab.sync);

      final sw = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-include-media')),
      );
      expect(sw.value, isFalse);
    });

    testWidgets('单文件上限以 MB 展示，保存时换算成字节', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(
          filter: SyncFilterConfig(maxFileSize: 5 * 1024 * 1024),
        ),
        onSave: (s) async => saved = s,
      );

      expect(find.widgetWithText(TextField, '5'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('settings-max-file-size')),
        '20',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(
        saved!.filter.maxFileSize,
        20 * 1024 * 1024,
        reason: 'UI 输入是 MB，落盘必须是字节',
      );
    });

    testWidgets('单文件上限为 0 表示不限（不换算成 0 字节的限制）', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(
          filter: SyncFilterConfig(maxFileSize: 10 * 1024 * 1024),
        ),
        onSave: (s) async => saved = s,
      );

      await tester.enterText(
        find.byKey(const ValueKey('settings-max-file-size')),
        '0',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.filter.maxFileSize, 0);
    });

    testWidgets('清空上限输入框不会把上限改成 0（保留最后一次有效输入）', (tester) async {
      // 用户在输入过程中会先清空再打新数字。若「空」被当成 0，会静默把
      // 上限变成「不限」，一次误触就能拉下几百 MB 的媒体。
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(
          filter: SyncFilterConfig(maxFileSize: 10 * 1024 * 1024),
        ),
        onSave: (s) async => saved = s,
      );

      await tester.enterText(
        find.byKey(const ValueKey('settings-max-file-size')),
        '20',
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('settings-max-file-size')),
        '',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(
        saved!.filter.maxFileSize,
        20 * 1024 * 1024,
        reason: '清空是输入中间态，不该被当成「不限（0）」',
      );
    });

    testWidgets('拉取范围默认「不限」，可切到近 7 天并保存', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        onSave: (s) async => saved = s,
      );

      expect(find.text('不限'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-since-days')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('近 7 天').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.sinceDays, 7);
    });

    testWidgets('拉取范围选回「不限」时清空 sinceDays（而非保留旧值）', (tester) async {
      // copyWith 的经典陷阱：传 null 会被「?? 保留旧值」吃掉，导致用户选
      // 「不限」后实际仍是近 7 天。
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(sinceDays: 7),
        onSave: (s) async => saved = s,
      );

      await tester.tap(find.byKey(const ValueKey('settings-since-days')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('不限').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.sinceDays, isNull);
    });
  });

  group('设置页：自动同步（showAutoSync）', () {
    testWidgets('showAutoSync=false（移动端）整段不渲染', (tester) async {
      await pumpSettings(tester, tab: SettingsTab.sync);

      expect(
        find.byKey(const ValueKey('settings-auto-sync-on-group-open')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings-auto-sync-on-launch')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings-auto-sync-interval')),
        findsNothing,
      );
    });

    testWidgets('showAutoSync=true（桌面端）渲染三个入口', (tester) async {
      await pumpSettings(tester, tab: SettingsTab.sync, showAutoSync: true);

      expect(
        find.byKey(const ValueKey('settings-auto-sync-on-group-open')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-auto-sync-on-launch')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings-auto-sync-interval')),
        findsOneWidget,
      );
      // 默认全关：下拉显示「关闭」。
      expect(find.text('关闭'), findsOneWidget);
    });

    testWidgets('初值来自注入的设置', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        showAutoSync: true,
        initial: const SyncSettings(
          auto: AutoSyncConfig(onLaunch: true, intervalMinutes: 60),
        ),
      );

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-auto-sync-on-launch')),
      );
      expect(tile.value, isTrue);
      expect(find.text('每小时'), findsOneWidget);
    });

    testWidgets('改动启动同步后出现保存按钮，保存时整份提交', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        showAutoSync: true,
        onSave: (s) async => saved = s,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-auto-sync-on-launch')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.auto.onLaunch, isTrue);
      expect(saved!.auto.intervalMinutes, 0);
    });

    testWidgets('选择周期档位后保存', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        showAutoSync: true,
        onSave: (s) async => saved = s,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-auto-sync-interval')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('每 3 小时').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.auto.intervalMinutes, 180);
    });

    testWidgets('改回「关闭」会真的清掉周期（copyWith 不能吃掉 0）', (tester) async {
      // `copyWith(intervalMinutes: 0)` 若写成 `?? 保留旧值`，0 是非 null
      // 所以没问题；但若有人改成「0 视为未传」的写法，用户就再也关不掉。
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        showAutoSync: true,
        initial: const SyncSettings(
          auto: AutoSyncConfig(onLaunch: true, intervalMinutes: 60),
        ),
        onSave: (s) async => saved = s,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-auto-sync-interval')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.auto.intervalMinutes, 0);
      expect(saved!.auto.onLaunch, isTrue, reason: '只改周期，启动同步保持不变');
    });

    testWidgets('启用后展示「只拉取不上传 / 首次可能很大」的提示', (tester) async {
      // 不说清楚会让用户以为「开了自动同步却卡住」——那其实是正在下第一批
      // （生产实测首次全量 5666 条 / 4.7 GB）。
      await pumpSettings(tester, tab: SettingsTab.sync, showAutoSync: true);
      expect(
        find.textContaining('首次同步会拉取全部历史交付物'),
        findsNothing,
        reason: '全关时不展示提示（避免无谓的视觉噪音）',
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-auto-sync-on-launch')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('自动同步只从云端拉取到本地'), findsOneWidget);
      expect(find.textContaining('首次同步会拉取全部历史交付物'), findsOneWidget);
    });

    testWidgets('「进入对话时按需同步」默认关，且改动会整份提交', (tester) async {
      SyncSettings? saved;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        showAutoSync: true,
        onSave: (s) async => saved = s,
      );

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-auto-sync-on-group-open')),
      );
      expect(tile.value, isFalse, reason: '首次全量 4.7 GB，不能默认开');

      await tester.tap(
        find.byKey(const ValueKey('settings-auto-sync-on-group-open')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(saved!.auto.onGroupOpen, isTrue);
      expect(saved!.auto.onLaunch, isFalse, reason: '只改这一项，其余保持');
    });

    testWidgets('「按需同步」单独开启也会展示首次全量提示', (tester) async {
      // 它触发的同样是全范围同步，代价与另两项一样——故提示必须一起出现，
      // 否则用户只开这一项时看不到「首次可能很大」的警告。
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        showAutoSync: true,
        initial: const SyncSettings(auto: AutoSyncConfig(onGroupOpen: true)),
      );
      expect(find.textContaining('首次同步会拉取全部历史交付物'), findsOneWidget);
    });

    testWidgets('自动同步的改动参与「有未保存改动」判定', (tester) async {
      await pumpSettings(tester, tab: SettingsTab.sync, showAutoSync: true);
      expect(find.byKey(const ValueKey('settings-save')), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('settings-auto-sync-interval')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('每 15 分钟').last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('settings-save')),
        findsOneWidget,
        reason: 'SyncSettings 的相等性必须包含 auto 字段，否则改了看不到保存按钮',
      );
    });
  });

  group('设置页：桌面能力项按平台显隐', () {
    testWidgets('移动端（isSupported=false）不展示桌面集成项', (tester) async {
      await pumpSettings(tester, desktopInfo: DesktopIntegrationInfo.hidden);

      expect(
        find.byKey(const ValueKey('settings-capabilities')),
        findsNothing,
        reason: '移动端展示托盘/快捷键开关，点了没反应，比不展示更糟',
      );
    });

    testWidgets('桌面端展示桌面集成项，快捷键文案来自注入的 hotkeyLabel', (tester) async {
      await pumpSettings(tester, desktopInfo: _visibleDesktopInfo);

      expect(
        find.byKey(const ValueKey('settings-capabilities')),
        findsOneWidget,
      );
      expect(
        find.text(_visibleDesktopInfo.hotkeyLabel),
        findsOneWidget,
        reason: '快捷键文案由装配层传入（本测试用非默认值），页面不硬编码 Alt+Space',
      );
    });
  });

  group('设置页：导出诊断日志（issue #40）', () {
    testWidgets('未注入 onExportDiagnostics 时不渲染该按钮', (tester) async {
      // 与 onOpenDirectory / loadLaunchAtStartup 同一约定：未注入即隐藏。
      // 移动端不接（`file_selector` 的 `getSaveLocation` 在 Android/iOS 上
      // 未实现），展示一个点了必失败的按钮比不展示更糟。
      await pumpSettings(tester);

      expect(
        find.byKey(const ValueKey('settings-export-diagnostics')),
        findsNothing,
      );
    });

    testWidgets('注入后展示入口，点击调一次回调', (tester) async {
      var calls = 0;
      await pumpSettings(
        tester,
        onExportDiagnostics: () async {
          calls++;
          return DiagnosticsExportOutcome.saved;
        },
      );

      final entry = find.byKey(const ValueKey('settings-export-diagnostics'));
      expect(entry, findsOneWidget);

      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(calls, 1);
    });

    testWidgets('saved 时弹「已导出」提示', (tester) async {
      await pumpSettings(
        tester,
        onExportDiagnostics: () async => DiagnosticsExportOutcome.saved,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      await tester.pumpAndSettle();

      expect(find.text('诊断报告已导出'), findsOneWidget);
    });

    testWidgets('cancelled 时**不弹任何提示**（用户自己点的取消）', (tester) async {
      // 若把取消也提示一下，用户会看到「已取消」或「导出失败」——前者是
      // 噪音，后者是假报错。两者都比沉默差。
      await pumpSettings(
        tester,
        onExportDiagnostics: () async => DiagnosticsExportOutcome.cancelled,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('failed 时弹失败提示（不能沉默）', (tester) async {
      // 静默失败会让用户以为导出成功了，去磁盘里白找一场。
      await pumpSettings(
        tester,
        onExportDiagnostics: () async => DiagnosticsExportOutcome.failed,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      await tester.pumpAndSettle();

      expect(find.text('导出诊断报告失败，请重试'), findsOneWidget);
    });

    testWidgets('unsupported 时如实说「不支持」（不是「失败」）', (tester) async {
      // 两者对用户意味着不同的事：一个是可以换平台，一个是该重试。
      await pumpSettings(
        tester,
        onExportDiagnostics: () async => DiagnosticsExportOutcome.unsupported,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      await tester.pumpAndSettle();

      expect(find.text('当前平台不支持导出诊断报告'), findsOneWidget);
    });

    testWidgets('回调抛异常时页面不崩，而是弹失败提示', (tester) async {
      // 环境信息采集路径可能抛（如平台常量读取失败）。一个诊断功能
      // 不该把设置页搞崩。
      await pumpSettings(
        tester,
        onExportDiagnostics: () async => throw StateError('boom'),
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('导出诊断报告失败，请重试'), findsOneWidget);
    });

    testWidgets('在途时禁用入口（防重复弹保存对话框）', (tester) async {
      // 保存对话框是**模态**的：用户点一下后界面不会立即回来。不置 busy
      // 会让用户再点一下，弹出第二个对话框。
      final gate = Completer<DiagnosticsExportOutcome>();
      await pumpSettings(tester, onExportDiagnostics: () => gate.future);

      await tester.tap(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      // 只推一帧：回调未完成。
      await tester.pump();

      final tile = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      expect(tile.enabled, isFalse);
      expect(tile.onTap, isNull);

      gate.complete(DiagnosticsExportOutcome.saved);
      await tester.pumpAndSettle();

      // 完成后恢复可点。
      final after = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings-export-diagnostics')),
      );
      expect(after.enabled, isTrue);
      expect(after.onTap, isNotNull);
    });
  });

  group('设置页：本地统计与清理', () {
    testWidgets('展示本地统计（目录数/文件数/体积）', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/u/out'),
        localGroups: const [
          LocalGroupStats(
            groupId: _gidA,
            fileCount: 3,
            totalBytes: 1024,
            newestMtime: 1000,
          ),
          LocalGroupStats(
            groupId: _gidB,
            fileCount: 2,
            totalBytes: 2048,
            newestMtime: 1000,
          ),
        ],
      );

      expect(find.text('2 个对话目录'), findsOneWidget);
      expect(find.text('5 个文件'), findsOneWidget);
      expect(find.text('3.0 KB'), findsOneWidget);
    });

    testWidgets('未选目录时清理按钮禁用', (tester) async {
      await pumpSettings(tester, tab: SettingsTab.sync);

      final btn = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('settings-prune')),
      );
      expect(btn.onPressed, isNull);
    });

    testWidgets('清理是两段式：先选策略，再确认（含数量与体积）', (tester) async {
      var executed = 0;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/u/out'),
        localGroups: [
          LocalGroupStats(
            groupId: _gidA,
            fileCount: 3,
            totalBytes: 5 * 1024 * 1024,
            // 很旧的 mtime：超过 30 天
            newestMtime: nowUnix() - 60 * 86400,
          ),
        ],
        onPrune: (_) async {
          executed++;
          return const PruneOutcome(deleted: 1, failed: {});
        },
      );

      await tester.tap(find.byKey(const ValueKey('settings-prune')));
      await tester.pumpAndSettle();

      // 第一段：策略选择
      expect(find.text('清理本地文件'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('settings-prune-next')));
      await tester.pumpAndSettle();

      // 第二段：确认（必须展示将删什么）
      expect(
        find.byKey(const ValueKey('settings-prune-confirm')),
        findsOneWidget,
      );
      expect(find.textContaining('将删除 1 个对话目录'), findsOneWidget);
      // 体积要断言在**确认框内**：统计卡片上也有同一个数字，用全局查找会
      // 误命中它，从而掩盖「确认框没展示体积」这个真实缺陷。
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('5.0 MB'),
        ),
        findsOneWidget,
      );
      expect(executed, 0, reason: '确认前不得执行删除');

      await tester.tap(find.byKey(const ValueKey('settings-prune-confirm')));
      await tester.pumpAndSettle();

      expect(executed, 1);
    });

    testWidgets('在确认框取消则不执行删除', (tester) async {
      var executed = 0;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/u/out'),
        localGroups: [
          LocalGroupStats(
            groupId: _gidA,
            fileCount: 1,
            totalBytes: 10,
            newestMtime: nowUnix() - 60 * 86400,
          ),
        ],
        onPrune: (_) async {
          executed++;
          return const PruneOutcome(deleted: 1, failed: {});
        },
      );

      await tester.tap(find.byKey(const ValueKey('settings-prune')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-prune-next')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(executed, 0, reason: '取消是不可逆删除的最后一道防线');
    });

    testWidgets('没有符合条件的目录时给出提示，不进入确认流程', (tester) async {
      var executed = 0;
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/u/out'),
        // 刚同步过：不满足「超过 30 天」
        localGroups: [
          LocalGroupStats(
            groupId: 'a' * 32,
            fileCount: 1,
            totalBytes: 10,
            newestMtime: nowUnix(),
          ),
        ],
        onPrune: (_) async {
          executed++;
          return const PruneOutcome(deleted: 0, failed: {});
        },
      );

      await tester.tap(find.byKey(const ValueKey('settings-prune')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-prune-next')));
      await tester.pumpAndSettle();

      expect(find.textContaining('没有符合条件'), findsOneWidget);
      expect(executed, 0);
    });

    testWidgets('清理失败时展示失败原因而非静默成功', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        initial: const SyncSettings(localRoot: '/home/u/out'),
        localGroups: [
          LocalGroupStats(
            groupId: 'a' * 32,
            fileCount: 1,
            totalBytes: 10,
            newestMtime: nowUnix() - 60 * 86400,
          ),
        ],
        onPrune: (_) async =>
            const PruneOutcome(deleted: 0, failed: {_gidA: '权限不足'}),
      );

      await tester.tap(find.byKey(const ValueKey('settings-prune')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-prune-next')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-prune-confirm')));
      await tester.pumpAndSettle();

      expect(find.textContaining('权限不足'), findsOneWidget);
    });
  });

  group('设置页：错误处理', () {
    testWidgets('读取设置失败时展示错误与重试', (tester) async {
      await pumpSettings(
        tester,
        loadSettings: () async => throw const StorageError('库损坏'),
      );

      expect(find.textContaining('读取设置失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    });

    testWidgets('保存失败时展示原因并保留未保存改动', (tester) async {
      await pumpSettings(
        tester,
        tab: SettingsTab.sync,
        onSave: (_) async => throw const StorageError('磁盘已满'),
      );

      await tester.tap(find.byKey(const ValueKey('settings-include-media')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();

      expect(find.textContaining('磁盘已满'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-save')),
        findsOneWidget,
        reason: '保存失败后改动应仍视为未保存，用户可重试',
      );
    });

    testWidgets('对话列表读取失败时可重试，且不阻塞其余设置', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SettingsPage(
            // 媒体开关与对话列表都在同步标签里。
            initialTab: SettingsTab.sync,
            loadSettings: () async => const SyncSettings(
              scope: SyncScopeConfig(allGroups: false, groupIds: ['g1']),
            ),
            saveSettings: (_) async {},
            loadGroups: () async => throw const NetworkError('网络不可用'),
            scanGroups: () async => const [],
            executePrune: (_) async =>
                const PruneOutcome(deleted: 0, failed: {}),
            pickDirectory: () async => null,
            desktopInfo: DesktopIntegrationInfo.hidden,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('读取对话列表失败'), findsOneWidget);
      // 其余设置仍可操作（媒体开关仍在）。
      expect(
        find.byKey(const ValueKey('settings-include-media')),
        findsOneWidget,
      );
    });
  });

  group('设置页：开机自启', () {
    // ## 为什么每个用例都要传 `desktopInfo`
    //
    // 桌面集成整段由 `desktopInfo.visible` 把守（移动端不展示），而
    // 测试默认注入 `DesktopIntegrationInfo.hidden`（visible == false）——
    // 不传的话整个区块都不渲染，`find` 全部落空。
    testWidgets('未注入 loadLaunchAtStartup 时不展示该项', (tester) async {
      // 不用 visible 判断展示与否：开关的可点性由 loadLaunchAtStartup
      // 是否注入决定。若用能力实现的状态初始化，会渲染成一个看起来「已关闭」
      // 却点不动的开关——展示骗人的开关比不展示更糟。
      await pumpSettings(tester, desktopInfo: _visibleDesktopInfo);

      expect(
        find.byKey(const ValueKey('settings-launch-at-startup')),
        findsNothing,
      );
    });

    testWidgets('开关初值来自 loadLaunchAtStartup（true）', (tester) async {
      await pumpSettings(
        tester,
        desktopInfo: _visibleDesktopInfo,
        loadLaunchAtStartup: () async => true,
      );

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      expect(tile.value, isTrue);
    });

    testWidgets('开关初值来自 loadLaunchAtStartup（false）', (tester) async {
      await pumpSettings(
        tester,
        desktopInfo: _visibleDesktopInfo,
        loadLaunchAtStartup: () async => false,
      );

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      expect(tile.value, isFalse);
      expect(tile.onChanged, isNotNull, reason: '读到了状态就该可切换');
    });

    testWidgets('切换开关调用 setLaunchAtStartup 并带上新值', (tester) async {
      final received = <bool>[];
      await pumpSettings(
        tester,
        desktopInfo: _visibleDesktopInfo,
        loadLaunchAtStartup: () async => false,
        setLaunchAtStartup: (v) async => received.add(v),
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      await tester.pumpAndSettle();

      expect(received, [true]);
    });

    testWidgets('写完后重读状态：平台接受时开关跟随平台值', (tester) async {
      // ## 为什么必须有这一条（而不是只测「拒绝时弹回」）
      //
      // 「平台拒绝」场景下，无论是否重读，开关都显示 false——测不出重读有
      // 没有发生。要证明重读存在，必须让**平台值与旧值不同**：平台接受写入
      // 后，开关应当跟随平台变为 true。
      //
      // 若去掉重读，`_launchAtStartup` 会一直停留在旧值 false，开关看起来
      // 「点了没反应」——用户会以为设置没生效，反复点。
      var enabled = false;
      await pumpSettings(
        tester,
        desktopInfo: _visibleDesktopInfo,
        loadLaunchAtStartup: () async => enabled,
        // 模拟平台真的写进去了。
        setLaunchAtStartup: (v) async => enabled = v,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      await tester.pumpAndSettle();

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      expect(tile.value, isTrue, reason: '平台已写入，开关必须跟随——否则用户以为点了没反应');
    });

    testWidgets('写完后重读状态：平台拒绝写入时开关弹回（不显示假的成功）', (tester) async {
      // 平台可能拒绝写自启项（Flatpak 沙箱、只读 autostart 目录），而能力层
      // 的 setLaunchAtStartup 内部降级为「记日志 + 不抛」，无法回报成败。
      // 重读让 UI 反映平台事实。
      var enabled = false;
      await pumpSettings(
        tester,
        desktopInfo: _visibleDesktopInfo,
        loadLaunchAtStartup: () async => enabled,
        // 模拟「写不进去」：调用成功但状态没变。
        setLaunchAtStartup: (v) async {},
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      await tester.pumpAndSettle();

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      expect(tile.value, isFalse, reason: '平台没写进去，开关必须弹回——否则用户以为设置成功了');
    });

    testWidgets('读不到状态（抛异常）时禁用开关，不假装「已关闭」', (tester) async {
      await pumpSettings(
        tester,
        desktopInfo: _visibleDesktopInfo,
        loadLaunchAtStartup: () async => throw StateError('无 autostart 目录'),
        setLaunchAtStartup: (v) async {},
      );

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-launch-at-startup')),
      );
      expect(tile.onChanged, isNull, reason: '状态未知时不得让用户以为能切——那会给出一个假的成功感');
    });

    testWidgets('不再展示过时的「待接入（M0 验证项）」文案', (tester) async {
      // 托盘其实已在 desktop_integration.dart 的 _installTrayMenu 接线完成，
      // 旧文案是事实错误。
      await pumpSettings(tester, desktopInfo: _visibleDesktopInfo);

      expect(find.textContaining('待接入'), findsNothing);
      expect(find.textContaining('系统托盘'), findsOneWidget);
    });
  });

  group('设置页：退出登录', () {
    testWidgets('未注入 onSignOut 时不展示入口（无认证的用法）', (tester) async {
      await pumpSettings(tester);
      expect(find.byKey(const ValueKey('settings-sign-out')), findsNothing);
    });

    testWidgets('点击需二次确认：取消则不清会话', (tester) async {
      var calls = 0;
      await pumpSettings(tester, onSignOut: () async => calls++);

      await tester.tap(find.byKey(const ValueKey('settings-sign-out')));
      await tester.pumpAndSettle();

      // 确认框出现，但还没调用。
      expect(
        find.byKey(const ValueKey('settings-sign-out-confirm')),
        findsOneWidget,
      );
      expect(calls, 0, reason: '打开确认框本身不得清会话');

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(calls, 0, reason: '取消后绝不能清会话（登出代价是重走 OIDC 登录）');
      expect(
        find.byKey(const ValueKey('settings-sign-out-confirm')),
        findsNothing,
      );
    });

    testWidgets('确认后调用注入的 onSignOut 恰好一次', (tester) async {
      var calls = 0;
      await pumpSettings(tester, onSignOut: () async => calls++);

      await tester.tap(find.byKey(const ValueKey('settings-sign-out')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-sign-out-confirm')));
      await tester.pumpAndSettle();

      expect(calls, 1);
    });

    testWidgets('登出失败时展示原因，且入口重新可点（可重试）', (tester) async {
      var calls = 0;
      await pumpSettings(
        tester,
        onSignOut: () async {
          calls++;
          throw StateError('网络断了');
        },
      );

      await tester.tap(find.byKey(const ValueKey('settings-sign-out')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-sign-out-confirm')));
      await tester.pumpAndSettle();

      expect(calls, 1);
      expect(find.textContaining('退出登录失败'), findsOneWidget);

      // 失败后必须能再试：否则用户被卡在「登不出去」的状态里。
      final tile = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings-sign-out')),
      );
      expect(tile.enabled, isTrue);
      expect(tile.onTap, isNotNull);
    });

    testWidgets('提交中禁用入口（防重复登出）', (tester) async {
      // 用 Completer 把回调挂起，模拟「请求在途」。
      final gate = Completer<void>();
      await pumpSettings(tester, onSignOut: () => gate.future);

      await tester.tap(find.byKey(const ValueKey('settings-sign-out')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-sign-out-confirm')));
      await tester.pump();

      final tile = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings-sign-out')),
      );
      expect(tile.enabled, isFalse, reason: '在途期间不得再点（避免重复清会话）');
      expect(tile.onTap, isNull);

      gate.complete();
      await tester.pumpAndSettle();

      // 成功之后**仍然**禁用：调用方会导航走本页（登出后回登录页），
      // 若在这里复位，用户会在跳转前的那一帧看到按钮又变回可点，
      // 点下去就是第二次登出。
      final after = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings-sign-out')),
      );
      expect(after.enabled, isFalse, reason: '登出成功后不得复位为可点');
      expect(after.onTap, isNull);
    });
  });
}

/// 展示桌面集成区块时用的信息（等价于桌面端装配层传的值）。
///
/// ## 为什么不再用能力桩
///
/// 页面只读 [DesktopIntegrationInfo]（纯数据），不再持有能力接口
/// ——测试里也不需要实现那个 12 方法的接口，一个 const 值即可。hotkeyLabel
/// 故意用非默认值：能断言「页面展示的是注入的值」而不是巧合的硬编码字符串。
const _visibleDesktopInfo = DesktopIntegrationInfo(
  visible: true,
  hotkeyLabel: 'Ctrl+Shift+K',
);

/// 外观（主题模式）区块测试。
///
/// ## 这个测试防的是什么
///
/// 主题是本仓库唯一的「选中即保存」设置项（其余项都走 draft + 保存按钮）。
/// 这条差异若被后来的改动「统一」掉，失败方式是静默的：用户点了「深色」，
/// 界面没变，而页面也没提示需要保存——他会以为功能坏了。
///
/// 另有一条容易漏的：装配层没注入时**不得显示**该区块。展示一个点了没反应的
/// 三选一，比不展示更糟（与 `onOpenDirectory` 同一约定）。
void _themeModeTests() {
  Future<void> pumpTheme(
    WidgetTester tester, {
    Future<ThemeMode> Function()? load,
    Future<void> Function(ThemeMode)? save,
  }) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: () async => const SyncSettings(),
          saveSettings: (_) async {},
          loadGroups: () async => const [],
          scanGroups: () async => const [],
          executePrune: (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: () async => null,
          desktopInfo: DesktopIntegrationInfo.hidden,
          loadThemeMode: load,
          saveThemeMode: save,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('设置页：外观（主题模式）', () {
    testWidgets('渲染三个选项（跟随系统 / 浅色 / 深色）', (tester) async {
      await pumpTheme(
        tester,
        load: () async => ThemeMode.system,
        save: (_) async {},
      );

      expect(find.byKey(const ValueKey('settings-appearance')), findsOneWidget);
      expect(find.text('跟随系统'), findsOneWidget);
      expect(find.text('浅色'), findsOneWidget);
      expect(find.text('深色'), findsOneWidget);
    });

    testWidgets('回显当前模式（已存 dark 时深色被选中）', (tester) async {
      await pumpTheme(
        tester,
        load: () async => ThemeMode.dark,
        save: (_) async {},
      );

      final group = tester.widget<RadioGroup<ThemeMode>>(
        find.descendant(
          of: find.byKey(const ValueKey('settings-appearance')),
          matching: find.byType(RadioGroup<ThemeMode>),
        ),
      );
      expect(group.groupValue, ThemeMode.dark);
    });

    testWidgets('选择后立即调用保存回调（无需再点保存按钮）', (tester) async {
      ThemeMode? saved;
      await pumpTheme(
        tester,
        load: () async => ThemeMode.system,
        save: (m) async => saved = m,
      );

      await tester.tap(find.byKey(const ValueKey('settings-theme-dark')));
      await tester.pumpAndSettle();

      expect(saved, ThemeMode.dark, reason: '主题必须选中即生效，不能等保存按钮');
      expect(
        find.byKey(const ValueKey('settings-save')),
        findsNothing,
        reason: '主题不该让页面进入「有未保存改动」状态——它已即时保存',
      );
    });

    testWidgets('未注入读写入口时不显示该区块', (tester) async {
      await pumpTheme(tester);

      expect(
        find.byKey(const ValueKey('settings-appearance')),
        findsNothing,
        reason: '装配层没接就不显示——展示一个点了没反应的三选一更糟',
      );
      expect(find.text('跟随系统'), findsNothing);
    });

    testWidgets('只注入读取（无保存）时也不显示，避免半截区块', (tester) async {
      await pumpTheme(tester, load: () async => ThemeMode.system);

      expect(find.byKey(const ValueKey('settings-appearance')), findsNothing);
    });

    testWidgets('保存失败时回滚选中项（界面不显示与库不一致的值）', (tester) async {
      await pumpTheme(
        tester,
        load: () async => ThemeMode.system,
        save: (m) async => throw const StorageError('写库失败'),
      );

      await tester.tap(find.byKey(const ValueKey('settings-theme-dark')));
      await tester.pumpAndSettle();

      final group = tester.widget<RadioGroup<ThemeMode>>(
        find.descendant(
          of: find.byKey(const ValueKey('settings-appearance')),
          matching: find.byType(RadioGroup<ThemeMode>),
        ),
      );
      expect(
        group.groupValue,
        ThemeMode.system,
        reason: '落盘失败必须回滚，否则界面显示的值与库里不一致',
      );
    });
  });
}

/// 用户偏好区块在设置页里的显隐与装配测试。
///
/// ## 这个测试防的是什么
///
/// 与其余可选注入同一约定：**未注入即隐藏**。展示一个加载不出来的偏好表单
/// 比不展示更糟——用户会以为「我的昵称丢了」，而实际只是本端没接这个接口。
///
/// 另防「只注入一半」：只有 load 没有 save 时会渲染出一个能改但存不下的表单，
/// 用户点保存毫无反应。故成对判断。
void _userPreferencesTests() {
  Future<void> pumpPrefs(
    WidgetTester tester, {
    LoadUserPreferences? load,
    SaveUserPreferences? save,
    List<PreferenceAgentOption> agentOptions = const [],
    String fallbackDisplayName = '',
  }) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: () async => const SyncSettings(),
          saveSettings: (_) async {},
          loadGroups: () async => const [],
          scanGroups: () async => const [],
          executePrune: (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: () async => null,
          desktopInfo: DesktopIntegrationInfo.hidden,
          loadPreferences: load,
          savePreferences: save,
          preferenceAgentOptions: agentOptions,
          preferenceFallbackDisplayName: fallbackDisplayName,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  UserPreferences prefs() => const UserPreferences(
    replyLanguage: 'en',
    availableLanguages: ['auto', 'zh-CN', 'en', 'ja'],
    languageLabels: {
      'auto': '跟随输入',
      'zh-CN': '简体中文',
      'en': 'English',
      'ja': '日本語',
    },
    customized: true,
  );

  group('设置页：用户偏好区块的显隐', () {
    testWidgets('未注入时整块不渲染', (tester) async {
      await pumpPrefs(tester);

      expect(
        find.byKey(const ValueKey('settings-user-preferences')),
        findsNothing,
        reason: '装配层没接就不显示',
      );
      expect(find.text('个人偏好'), findsNothing);
    });

    testWidgets('只注入读取（无保存）时也不显示，避免半截区块', (tester) async {
      await pumpPrefs(tester, load: () async => prefs());

      expect(
        find.byKey(const ValueKey('settings-user-preferences')),
        findsNothing,
        reason: '能改但存不下的表单比不展示更糟',
      );
    });

    testWidgets('成对注入时渲染，且语言选项来自响应（非硬编码）', (tester) async {
      await pumpPrefs(
        tester,
        load: () async => prefs(),
        save: ({
          String? displayName,
          String? avatarUrl,
          String? replyLanguage,
          String? defaultAgentId,
          bool? followUpSuggest,
          bool? habitSuggest,
          bool? agentRecommend,
          bool? goalJudge,
          bool? goalDiscovery,
          bool? specJson,
          String? habitNotifyChannels,
        }) async => prefs(),
      );

      expect(
        find.byKey(const ValueKey('settings-user-preferences')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-prefs-reply-language')),
      );
      await tester.pumpAndSettle();
      expect(find.text('日本語'), findsWidgets);
    });

    testWidgets('注入的昵称回落值出现在输入框占位里', (tester) async {
      await pumpPrefs(
        tester,
        load: () async => prefs(),
        save: ({
          String? displayName,
          String? avatarUrl,
          String? replyLanguage,
          String? defaultAgentId,
          bool? followUpSuggest,
          bool? habitSuggest,
          bool? agentRecommend,
          bool? goalJudge,
          bool? goalDiscovery,
          bool? specJson,
          String? habitNotifyChannels,
        }) async => prefs(),
        fallbackDisplayName: 'u1@example.com',
      );

      expect(find.text('u1@example.com'), findsOneWidget);
    });

    testWidgets('agent 列表晚到：下拉出现具体项，且已填草稿不丢', (tester) async {
      // ## 这个用例防的是什么
      //
      // 装配层把 agent 列表包成 `FutureProvider`，首帧给的是空列表
      // （`.value ?? const []`），列表到货后才变非空。若实现改成「loading 时
      // 换成转圈占位」，`UserPreferencesSection` 的 State 会被销毁重建，用户
      // 已填的昵称会**静默消失**——而设置页的约定是「改动不即时落盘、只有点
      // 保存才提交」，用户不会立刻发现草稿没了。
      //
      // 故这里断言两件事：列表到货后下拉确实多出选项，且草稿仍在。
      Future<UserPreferences> save({
        String? displayName,
        String? avatarUrl,
        String? replyLanguage,
        String? defaultAgentId,
        bool? followUpSuggest,
        bool? habitSuggest,
        bool? agentRecommend,
        bool? goalJudge,
        bool? goalDiscovery,
        bool? specJson,
        String? habitNotifyChannels,
      }) async => prefs();

      await pumpPrefs(tester, load: () async => prefs(), save: save);
      // 首帧：列表还没到，下拉只有「自动」。
      expect(
        find.byKey(const ValueKey('settings-prefs-default-agent')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('settings-prefs-display-name')),
        '小明',
      );
      await tester.pump();

      // 列表到货 → 同一棵树重建（State 存活）。
      await pumpPrefs(
        tester,
        load: () async => prefs(),
        save: save,
        agentOptions: const [PreferenceAgentOption(id: 'a1', name: '写作助手')],
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('settings-prefs-display-name')),
            )
            .controller
            ?.text,
        '小明',
        reason: '一个可选下拉晚到不该清掉用户已填的昵称草稿',
      );
      await tester.tap(
        find.byKey(const ValueKey('settings-prefs-default-agent')),
      );
      await tester.pumpAndSettle();
      expect(find.text('写作助手'), findsWidgets);
    });

    testWidgets('注入的 agent 列表出现在默认 Agent 下拉里', (tester) async {
      await pumpPrefs(
        tester,
        load: () async => prefs(),
        save: ({
          String? displayName,
          String? avatarUrl,
          String? replyLanguage,
          String? defaultAgentId,
          bool? followUpSuggest,
          bool? habitSuggest,
          bool? agentRecommend,
          bool? goalJudge,
          bool? goalDiscovery,
          bool? specJson,
          String? habitNotifyChannels,
        }) async => prefs(),
        agentOptions: const [PreferenceAgentOption(id: 'a1', name: '写作助手')],
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-prefs-default-agent')),
      );
      await tester.pumpAndSettle();

      expect(find.text('写作助手'), findsWidgets);
    });
  });
}

/// 设置页的「生物识别解锁」开关（issue #94）。
///
/// ## 这个测试防的是什么
///
/// 门禁开关有三个容易写歪的地方，且都**不会报错**：
///
/// 1. 设备不可用却把开关画成「可用」——用户打开后每次解锁都失败；
/// 2. 读不到状态时回落成「已关闭」——用户以为门禁确实关着；
/// 3. 保存失败却把开关留在新位置——界面显示「已开启」，实际没生效。
void _biometricLockTests() {
  Future<void> pumpLock(
    WidgetTester tester, {
    Future<BiometricLockStatus> Function()? load,
    Future<void> Function(bool)? save,
  }) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: () async => const SyncSettings(),
          saveSettings: (_) async {},
          loadGroups: () async => const [],
          scanGroups: () async => const [],
          executePrune: (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: () async => null,
          desktopInfo: DesktopIntegrationInfo.hidden,
          loadBiometricLock: load,
          saveBiometricLock: save,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('设置页：生物识别解锁', () {
    testWidgets('未注入时不展示该区块（桌面端）', (tester) async {
      await pumpLock(tester);

      expect(find.byKey(const ValueKey('settings-security')), findsNothing);
      expect(find.text('生物识别解锁'), findsNothing);
    });

    testWidgets('可用 + 关闭：开关可点，点击即保存并回显', (tester) async {
      final saved = <bool>[];
      await pumpLock(
        tester,
        load: () async => const BiometricLockStatus(
          enabled: false,
          availability: BiometricAvailability.available,
        ),
        save: (enabled) async => saved.add(enabled),
      );

      expect(find.byKey(const ValueKey('settings-security')), findsOneWidget);
      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-biometric-lock')),
      );
      expect(tile.value, isFalse, reason: '前置条件：初始为关闭');
      expect(tile.onChanged, isNotNull, reason: '设备可用时开关必须可点');

      await tester.tap(find.byKey(const ValueKey('settings-biometric-lock')));
      await tester.pumpAndSettle();

      expect(saved, [true]);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('settings-biometric-lock')),
            )
            .value,
        isTrue,
        reason: '乐观更新：开关要立刻跟手',
      );
    });

    testWidgets('设备不可用：开关禁用，并说明具体原因', (tester) async {
      await pumpLock(
        tester,
        load: () async => const BiometricLockStatus(
          enabled: false,
          availability: BiometricAvailability.noCredentials,
        ),
        save: (_) async {},
      );

      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-biometric-lock')),
      );
      expect(tile.onChanged, isNull, reason: '点不动的开关不能给点击回调');
      expect(
        tester.widget<Text>(find.textContaining('未录入')).data,
        contains('未录入指纹'),
      );
    });

    testWidgets('保存失败：开关回滚到原值（不显示一个假的门禁）', (tester) async {
      await pumpLock(
        tester,
        load: () async => const BiometricLockStatus(
          enabled: false,
          availability: BiometricAvailability.available,
        ),
        save: (_) async => throw StateError('写偏好失败'),
      );

      await tester.tap(find.byKey(const ValueKey('settings-biometric-lock')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('settings-biometric-lock')),
            )
            .value,
        isFalse,
        reason: '落盘失败还显示「已开启」，等于骗用户手机在保护他',
      );
    });
  });
}

/// 「账号安全（Passkey）」入口。
///
/// ## 这个测试防的是什么
///
/// 该入口的失败全部无形：未注入却渲染 → 点了没反应；注入了却静默失败 →
/// 用户以为浏览器坏了。passkey 是本项目唯一的无密码登录路径，找不到入口
/// 等于功能不可用（issue #12 的客户端侧）。
///
/// ## 为什么不测「真的打开了浏览器」
///
/// 打开浏览器是平台能力（`xdg-open` / `url_launcher`），widget 测试里没有
/// 真实浏览器。这里只验证页面契约：**只在注入时渲染、点击必定回调、失败
/// 必定给用户可见提示**。URL 拼接由 `spb_core` 的
/// `account_security_url_test.dart` 覆盖，两端装配由 `dart analyze` 兜住。
void _accountSecurityTests() {
  Future<void> pumpEntry(
    WidgetTester tester, {
    Future<bool> Function()? onOpen,
  }) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: () async => const SyncSettings(),
          saveSettings: (_) async {},
          loadGroups: () async => const [],
          scanGroups: () async => const [],
          executePrune: (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: () async => null,
          desktopInfo: DesktopIntegrationInfo.hidden,
          onOpenAccountSecurity: onOpen,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('设置页：账号安全入口（Passkey）', () {
    testWidgets('未注入时不展示（未配置 issuer 的构建）', (tester) async {
      await pumpEntry(tester);

      expect(
        find.byKey(const ValueKey('settings-account-security')),
        findsNothing,
      );
      expect(find.text('账号安全（Passkey）'), findsNothing);
    });

    testWidgets('注入后展示，并说明是跳去浏览器', (tester) async {
      await pumpEntry(tester, onOpen: () async => true);

      expect(
        find.byKey(const ValueKey('settings-account-security')),
        findsOneWidget,
      );
      expect(find.text('账号安全（Passkey）'), findsOneWidget);
      // 文案必须提到浏览器：否则用户点完看到浏览器弹出来会以为 App 崩了。
      expect(find.text('在浏览器中管理 Passkey 与双因素认证'), findsOneWidget);
    });

    testWidgets('点击触发回调一次', (tester) async {
      var calls = 0;
      await pumpEntry(
        tester,
        onOpen: () async {
          calls++;
          return true;
        },
      );

      await tester.tap(find.byKey(const ValueKey('settings-account-security')));
      await tester.pumpAndSettle();

      expect(calls, 1);
    });

    testWidgets('打开失败时给可见提示（不静默）', (tester) async {
      await pumpEntry(tester, onOpen: () async => false);

      await tester.tap(find.byKey(const ValueKey('settings-account-security')));
      await tester.pumpAndSettle();

      expect(find.text('无法打开浏览器，请在浏览器中手动访问账号安全页'), findsOneWidget);
    });

    testWidgets('回调抛异常也提示（不让它冒泡成红屏）', (tester) async {
      await pumpEntry(tester, onOpen: () async => throw StateError('boom'));

      await tester.tap(find.byKey(const ValueKey('settings-account-security')));
      await tester.pumpAndSettle();

      expect(find.text('无法打开浏览器，请在浏览器中手动访问账号安全页'), findsOneWidget);
    });
  });
}

/// 设置页的「扫一扫登录其他设备」（auth.md §6.104）。
///
/// ## 这组测试防的是什么
///
/// 这条入口存在的前提是**用户已经登录**（登录页只在未登录时出现），所以
/// 它的失败模式都是「已登录用户以为功能坏了」：
/// - 宿主不注入 → 入口不渲染（桌面端无相机），而不是渲染一个点不动的行；
/// - 点了没有任何反应（回调没接上 / busy 卡死）；
/// - 扫到别的码却静默吞掉（用户不知道刚才那一下做了什么）；
/// - 取消却弹错误（用户会以为扫码失败、再去重试）。
void _scanQrLoginTests() {
  Future<void> pumpEntry(
    WidgetTester tester, {
    Future<String?> Function()? onScan,
    void Function(String scene)? onScanned,
  }) async {
    // 与账号安全入口同口径：窗口调高，避免 ListView 惰性构建让条目不在树上。
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: () async => const SyncSettings(),
          saveSettings: (_) async {},
          loadGroups: () async => const [],
          scanGroups: () async => const [],
          executePrune: (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: () async => null,
          onScanQr: onScan,
          onQrScanned: onScanned,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('设置页：扫一扫登录其他设备', () {
    testWidgets('未注入相机时不展示（桌面端）', (tester) async {
      await pumpEntry(tester);

      expect(
        find.byKey(const ValueKey('settings-scan-qr-login')),
        findsNothing,
      );
      expect(find.text('扫一扫登录其他设备'), findsNothing);
    });

    testWidgets('有相机回调才展示，并说清是「扫另一台设备」', (tester) async {
      await pumpEntry(tester, onScan: () async => null, onScanned: (_) {});

      expect(
        find.byKey(const ValueKey('settings-scan-qr-login')),
        findsOneWidget,
      );
      // 文案必须点明方向：用户会在同一个 App 里看到「登录页扫码」与
      // 「设置页扫码」，两处方向不同（这里扫的是别人的码）。
      expect(find.text('用相机扫电脑上登录页的二维码，确认后那台设备即登录'), findsOneWidget);
    });

    testWidgets('扫到登录码 → 交给宿主去确认（本页不导航）', (tester) async {
      var scans = 0;
      final scenes = <String>[];
      await pumpEntry(
        tester,
        onScan: () async {
          scans++;
          return 'https://dever.atjog.com/idp/qr/abc123';
        },
        onScanned: scenes.add,
      );

      await tester.tap(find.byKey(const ValueKey('settings-scan-qr-login')));
      await tester.pumpAndSettle();

      expect(scans, 1);
      expect(scenes, ['abc123']);
      // 扫对了不该同时弹提示（SnackBar 会挡住确认页）。
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('用户取消 → 不弹任何提示', (tester) async {
      final scenes = <String>[];
      await pumpEntry(tester, onScan: () async => null, onScanned: scenes.add);

      await tester.tap(find.byKey(const ValueKey('settings-scan-qr-login')));
      await tester.pumpAndSettle();

      expect(scenes, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('扫到别的二维码 → 给出可操作文案（不静默）', (tester) async {
      final scenes = <String>[];
      await pumpEntry(
        tester,
        onScan: () async => 'https://example.com/product/42',
        onScanned: scenes.add,
      );

      await tester.tap(find.byKey(const ValueKey('settings-scan-qr-login')));
      await tester.pumpAndSettle();

      expect(scenes, isEmpty);
      expect(find.text('这不是 PartyB 的登录码（扫到的是别的二维码）'), findsOneWidget);
    });

    testWidgets('相机打不开（抛异常）→ 提示检查相机权限', (tester) async {
      await pumpEntry(
        tester,
        onScan: () async => throw StateError('camera unavailable'),
        onScanned: (_) {},
      );

      await tester.tap(find.byKey(const ValueKey('settings-scan-qr-login')));
      await tester.pumpAndSettle();

      expect(find.text('没能打开相机，请检查系统里的相机权限后重试'), findsOneWidget);
    });

    testWidgets('相机开着时条目禁用（防重复打开两个相机页）', (tester) async {
      final gate = Completer<String?>();
      await pumpEntry(tester, onScan: () => gate.future, onScanned: (_) {});

      await tester.tap(find.byKey(const ValueKey('settings-scan-qr-login')));
      await tester.pump();

      final tile = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings-scan-qr-login')),
      );
      expect(tile.onTap, isNull);

      // 收尾：取消挂起的 future，避免测试结束时留下未完成的异步。
      gate.complete(null);
      await tester.pumpAndSettle();
    });
  });
}

/// 通知自检入口（issue #90）。
///
/// ## 这个测试防的是什么
///
/// 自检是**用户主动跑的排障工具**，它坏掉的方式都很安静：
/// - 入口在真实现没装配时也显示 → 用户点了永远「初始化失败」，白跑一趟；
/// - 等待点击期间不禁用 → 连点两下发两条通知、两个等待，结论互相覆盖；
/// - 结论只弹 SnackBar → 几秒后消失，用户报障时无话可念、无据可截；
/// - 失败被当成功渲染 → 用户以为通知功能好了。
///
/// 故这里钉住：显隐、单次触发、等待态、结论留存、失败不当成功。
void _notificationSelfTestTests() {
  Future<void> pumpEntry(
    WidgetTester tester, {
    Future<NotificationSelfTestReport> Function()? onRun,
  }) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: () async => const SyncSettings(),
          saveSettings: (_) async {},
          loadGroups: () async => const [],
          scanGroups: () async => const [],
          executePrune: (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: () async => null,
          desktopInfo: DesktopIntegrationInfo.hidden,
          onRunNotificationSelfTest: onRun,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  NotificationSelfTestReport report({
    bool shown = true,
    String? clickedPayload,
    bool initialized = true,
    bool permissionGranted = true,
  }) => NotificationSelfTestReport(
    payload: kNotificationSelfTestPayload,
    initialized: initialized,
    permissionGranted: permissionGranted,
    shown: shown,
    clickedPayload: clickedPayload,
    clickWait: const Duration(seconds: 30),
  );

  group('设置页：通知自检入口', () {
    testWidgets('未注入时不展示（测试 / 无通知平台的装配）', (tester) async {
      await pumpEntry(tester);

      expect(
        find.byKey(const ValueKey('settings-notification-self-test')),
        findsNothing,
      );
      expect(find.text('通知自检'), findsNothing);
    });

    testWidgets('注入后展示，并说明它会做什么', (tester) async {
      await pumpEntry(tester, onRun: () async => report());

      expect(
        find.byKey(const ValueKey('settings-notification-self-test')),
        findsOneWidget,
      );
      expect(find.text('通知自检'), findsOneWidget);
      expect(find.text('发一条测试通知：验证它能否弹出、点击能否回到应用'), findsOneWidget);
    });

    testWidgets('点击触发一次回调，等待期间禁用入口并给出等待文案', (tester) async {
      var calls = 0;
      final gate = Completer<NotificationSelfTestReport>();
      await pumpEntry(
        tester,
        onRun: () {
          calls++;
          return gate.future;
        },
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-notification-self-test')),
      );
      await tester.pump();

      expect(calls, 1);
      expect(find.textContaining('等待你点击'), findsOneWidget);

      // 等待期间再点：不产生第二次调用（否则会发第二条通知、两个等待）。
      await tester.tap(
        find.byKey(const ValueKey('settings-notification-self-test')),
      );
      await tester.pump();
      expect(calls, 1);

      gate.complete(report(clickedPayload: kNotificationSelfTestPayload));
      await tester.pumpAndSettle();
    });

    testWidgets('通过时结论留在页面上（不只是 SnackBar）', (tester) async {
      await pumpEntry(
        tester,
        onRun: () async => report(clickedPayload: kNotificationSelfTestPayload),
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-notification-self-test')),
      );
      await tester.pumpAndSettle();

      // SnackBar 与页面副标题都应带结论：前者即时、后者可截图/可念。
      expect(find.textContaining('自检通过'), findsWidgets);
    });

    testWidgets('没收到点击时不能渲染成通过', (tester) async {
      await pumpEntry(tester, onRun: () async => report(clickedPayload: null));

      await tester.tap(
        find.byKey(const ValueKey('settings-notification-self-test')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('自检通过'), findsNothing);
      expect(find.textContaining('没收到点击'), findsWidgets);
    });

    testWidgets('回调抛异常时给可见提示，不冒泡成红屏', (tester) async {
      await pumpEntry(tester, onRun: () async => throw StateError('boom'));

      await tester.tap(
        find.byKey(const ValueKey('settings-notification-self-test')),
      );
      await tester.pumpAndSettle();

      expect(find.text('通知自检失败，请重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

/// 「后台检查」行（§6.110）。
///
/// ## 这个测试防的是什么
///
/// `WorkManager` 是尽力而为的：没收到通知时，「压根没跑」与「跑了但没有卡」
/// 处置完全不同。所以这一行必须区分三种状态：
/// - 从未成功（还没跑 / 未登录 / 没授权）——不能写成「正常」；
/// - 读过一次但读失败（存储故障）——不能与「从未跑过」混为一谈；
/// - 有真实时刻——展示它，不写「保证送达」。
void _backgroundCheckTests() {
  Future<void> pumpRow(
    WidgetTester tester, {
    required Future<BackgroundCheckReport> Function()? load,
  }) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          loadSettings: () async => const SyncSettings(),
          saveSettings: (_) async {},
          loadGroups: () async => const [],
          scanGroups: () async => const [],
          executePrune: (_) async => const PruneOutcome(deleted: 0, failed: {}),
          pickDirectory: () async => null,
          desktopInfo: DesktopIntegrationInfo.hidden,
          loadBackgroundCheck: load,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('设置页：后台检查读数', () {
    testWidgets('未注入时不展示（桌面端 / iOS 没有后台排程）', (tester) async {
      await pumpRow(tester, load: null);

      expect(
        find.byKey(const ValueKey('settings-background-check')),
        findsNothing,
      );
      expect(find.text('后台检查'), findsNothing);
    });

    testWidgets('从未成功过时明说「尚未成功执行过」', (tester) async {
      await pumpRow(tester, load: () async => BackgroundCheckReport.empty);

      expect(
        find.byKey(const ValueKey('settings-background-check')),
        findsOneWidget,
      );
      expect(find.textContaining('尚未成功执行过'), findsOneWidget);
    });

    testWidgets('有时刻时展示它（今天的用「今天 HH:mm」）', (tester) async {
      final at = DateTime.now();
      await pumpRow(
        tester,
        load: () async => BackgroundCheckReport(
          lastSuccessAt: at,
          last: BackgroundCheckResult(
            outcome: BackgroundCheckOutcome.ok,
            at: at,
            unread: 1,
            fetched: 3,
            shown: 1,
          ),
        ),
      );

      final local = at.toLocal();
      final hh = local.hour.toString().padLeft(2, '0');
      final mm = local.minute.toString().padLeft(2, '0');
      expect(find.textContaining('上次成功：今天 $hh:$mm'), findsOneWidget);
      // 只陈述事实：不给「一定送达」的承诺。
      expect(find.textContaining('保证'), findsNothing);
    });

    testWidgets('从未成功且最近一次是「没权限」时，指出成因而不是只说没跑过', (tester) async {
      await pumpRow(
        tester,
        load: () async => BackgroundCheckReport(
          last: BackgroundCheckResult(
            outcome: BackgroundCheckOutcome.skipped,
            at: DateTime.now(),
            skip: BackgroundCheckSkip.noPermission,
          ),
        ),
      );

      expect(find.textContaining('尚未成功执行过'), findsOneWidget);
      expect(find.textContaining('没有通知权限'), findsOneWidget);
    });

    testWidgets('有成功时刻但最近一次失败时，两件事都说', (tester) async {
      final at = DateTime.now().subtract(const Duration(hours: 3));
      await pumpRow(
        tester,
        load: () async => BackgroundCheckReport(
          lastSuccessAt: at,
          last: BackgroundCheckResult(
            outcome: BackgroundCheckOutcome.failed,
            at: DateTime.now(),
            failure: BackgroundCheckFailure.request,
            error: 'DioException [connection timeout]',
          ),
        ),
      );

      expect(find.textContaining('上次成功：'), findsOneWidget);
      expect(find.textContaining('最近一次：请求失败'), findsOneWidget);
      expect(find.textContaining('connection timeout'), findsOneWidget);
    });

    testWidgets('最近一次成功不重复说（那一轮已由「上次成功」表达）', (tester) async {
      final at = DateTime.now();
      await pumpRow(
        tester,
        load: () async => BackgroundCheckReport(
          lastSuccessAt: at,
          last: BackgroundCheckResult(
            outcome: BackgroundCheckOutcome.ok,
            at: at,
            unread: 0,
            fetched: 0,
            shown: 0,
          ),
        ),
      );

      expect(find.textContaining('最近一次'), findsNothing);
    });

    testWidgets('读取失败与「从未跑过」区分开', (tester) async {
      await pumpRow(tester, load: () async => throw StateError('db locked'));

      expect(find.textContaining('读取失败'), findsOneWidget);
      expect(find.textContaining('尚未成功执行过'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
