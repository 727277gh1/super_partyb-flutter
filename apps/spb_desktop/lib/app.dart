import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import 'desktop_integration.dart';
import 'local_capability_runtime.dart';
import 'providers.dart';
import 'router.dart';
import 'tray_tooltip.dart';

class _NavigateBackIntent extends Intent {
  const _NavigateBackIntent();
}

/// 应用根组件。
///
/// 路由表由 [createDesktopRouter] 提供；页面本身在 `spb_features`。
/// 本文件只负责「装配」：主题 + 路由 + 标题。
///
/// ## 为什么 router 在 `initState` 里创建（而不是 `build` 里）
///
/// `GoRouter` 持有一个 `Navigator` 与路由栈。若在 `build` 里创建，热重载或
/// 父级 rebuild 会产生**新的** GoRouter 实例，导致导航栈被重置（用户会看到
/// 页面莫名跳回首页）。
///
/// [SpbDesktopApp] 自身几乎不会 rebuild（它是 `runApp` 的根），但
/// [createDesktopRouter] 的调用点应保持唯一且稳定，故用 `StatefulWidget`
/// 在 `initState` 里创建一次。
///
/// ## 为什么是 `ConsumerStatefulWidget`
///
/// 路由需要 `refreshListenable`（认证状态变化时重跑重定向守卫，见
/// `providers.dart` 的 [AuthRefreshNotifier]），而它来自 Riverpod 容器。
class SpbDesktopApp extends ConsumerStatefulWidget {
  const SpbDesktopApp({super.key, this.router});

  /// 可选的外部路由实例（测试用）。
  ///
  /// 测试需要主动导航（如验证 `/overlay` 可达），而 router 若在内部
  /// 创建就无法从外部拿到。提供这个钩子比在测试里靠 `GoRouter.of(context)`
  /// 反查更直接、也更稳定（不依赖 widget 树结构）。
  ///
  /// 生产为 null，由内部创建。
  final GoRouter? router;

  @override
  ConsumerState<SpbDesktopApp> createState() => _SpbDesktopAppState();
}

class _SpbDesktopAppState extends ConsumerState<SpbDesktopApp> {
  late final GoRouter _router =
      widget.router ??
      createDesktopRouter(
        refreshListenable: ref.read(authRefreshListenableProvider),
      );

  /// 外部传入的 router 由传入方负责 dispose（生命周期不属于本组件）。
  late final bool _ownsRouter = widget.router == null;

  /// 桌面能力与路由/托盘的接线。null 表示本平台不支持（移动端/测试环境）。
  ///
  /// ## 为什么不是 `late final` 带条件赋值
  ///
  /// `late final X?` 若某条分支不赋值，**读取时抛 LateInitializationError**
  /// （不是返回 null）——`dispose` 里读它会让「移动端卸载」变成崩溃。
  /// 用普通可空字段，初值就是 null。
  ///
  /// ## 为什么在 `initState` 里 attach（而不是 `build`）
  ///
  /// `attach` 会设置平台回调并推送托盘菜单——这是副作用，每次 rebuild 都做
  /// 会反复重建托盘菜单。`attach` 自身幂等，但放在 `initState` 更明确。
  DesktopIntegration? _integration;

  /// 托盘提示的接线。null 表示本平台不支持（移动端/测试环境）。
  TrayTooltipController? _trayTooltip;
  LocalCapabilityPromptBridge? _localCapabilityBridge;

  /// 托盘提示的订阅（同步在途状态变化时重推）。
  ProviderSubscription<bool>? _syncInFlightSub;
  ProviderSubscription<AsyncValue<int>>? _noticeUnreadSub;
  ProviderSubscription<AsyncValue<String>>? _localCapabilityUserSub;
  ProviderSubscription<AuthState>? _localCapabilityAuthSub;
  ProviderSubscription<bool>? _localCapabilityFocusSub;
  String? _localCapabilityUserId;
  Future<void> _localCapabilitySerial = Future<void>.value();

  /// 认证状态的订阅（登录/登出时武装或暂停自动同步）。
  ProviderSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    ref.read(appForegroundProvider);
    // 离线写队列（issue #30）：**必须在这里预热**。
    //
    // ## 为什么不能等对话页来读
    //
    // `outboxQueueProvider` 的构造里挂了 `ref.listen(currentUserIdProvider...)`
    // ——那是队列「恢复上次未发完的条目」的唯一入口。而 Riverpod 的 provider
    // 是**惰性**的：没人读就永不构造。若只在 `ConversationPage` 里读，则
    // 「断网发一条 → 关掉对话页 → 重启 App」后队列不会恢复，消息要等用户
    // 再次打开某个对话才被重试（甚至永远不重试）。
    //
    // 预热后，重试计时器与 `drain` 从 App 启动起就在跑。
    ref.read(outboxQueueProvider);
    _installNotifications();
    _installAutoSync();
    _installLocalCapabilities();
    // 移动端的能力是 NoopDesktopCapabilities，attach 会自行跳过。
    // 但移动端连 spb_desktop 都不该走，故这里只在桌面端接线。
    final caps = ref.read(desktopCapabilitiesProvider);
    if (caps.isSupported) {
      _integration = DesktopIntegration(
        capabilities: caps,
        router: _router,
        // ## 为什么都是**读 provider** 而不是捕获当前值
        //
        // 目录与配置都可能随时被改（同步页）。`onSyncNow` 走的
        // `runSyncActionProvider` 本就读最新值；目录同理——每次调用时现读。
        onSyncNow: () => ref.read(runSyncActionProvider)(),
        onOpenSyncDirectory: () async {
          final root = ref.read(syncLocalRootProvider).value;
          if (root == null || root.trim().isEmpty) return;
          await caps.revealPath(root);
        },
        // 托盘菜单推送时取值（见该字段文档：快照会让「先启动后配置」永久禁用）。
        isSyncConfigured: () =>
            ref.read(syncLocalRootProvider).value?.trim().isNotEmpty ?? false,
        onHandsFreeWake: () => ref.read(handsFreeWakeIntentProvider).request(),
        handsFreeWakeEnabled: () =>
            ref
                .read(voiceSendPreferencesProvider)
                .value
                ?.handsFreeWakeEnabled ??
            false,
      )..attach();
      _installTrayTooltip(caps);
    }
  }

  void _installLocalCapabilities() {
    final bridge = ref.read(localCapabilityPromptBridgeProvider);
    _localCapabilityBridge = bridge;
    bridge.openSettings = () => _router.go(SpbRoutes.settings);
    bridge.openSearch = (query) => _router.go(
      Uri(path: SpbRoutes.search, queryParameters: {'q': query}).toString(),
    );
    bridge.present = (call) async {
      final context = _router.routerDelegate.navigatorKey.currentContext;
      if (context == null) return null;
      return showLocalCapabilityConfirmation(context, call: call);
    };
    _localCapabilityUserSub = ref.listenManual<AsyncValue<String>>(
      currentUserIdProvider,
      (_, next) {
        if (!next.isLoading && next.hasValue) {
          unawaited(_activateLocalCapabilities(next.requireValue));
        }
      },
    );
    _localCapabilityAuthSub = ref.listenManual<AuthState>(authStateProvider, (
      _,
      next,
    ) {
      if (next.isUnauthenticated) unawaited(_revokeLocalCapabilities());
    });
    _localCapabilityFocusSub = ref.listenManual<bool>(
      windowFocusedProvider,
      (_, focused) => unawaited(
        ref.read(localCapabilityRuntimeManagerProvider).setForeground(focused),
      ),
    );
    final user = ref.read(currentUserIdProvider);
    if (!user.isLoading && user.hasValue) {
      unawaited(_activateLocalCapabilities(user.requireValue));
    }
  }

  Future<void> _activateLocalCapabilities(String userId) {
    final operation = _localCapabilitySerial.then(
      (_) => _activateLocalCapabilitiesNow(userId),
    );
    _localCapabilitySerial = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _activateLocalCapabilitiesNow(String userId) async {
    try {
      final previous = _localCapabilityUserId;
      final manager = ref.read(localCapabilityRuntimeManagerProvider);
      if (previous != null && previous != userId) {
        await manager.revoke(previous);
      }
      _localCapabilityUserId = userId;
      final grants = await LocalCapabilityGrantsStore.forUser(
        ref.read(preferencesStoreProvider),
        userId,
      ).read();
      await manager.reconcile(userId, grants);
    } on Object catch (error) {
      debugPrint('本地能力前台协调未能启动：${error.runtimeType}');
    }
  }

  Future<void> _revokeLocalCapabilities() async {
    await _localCapabilitySerial;
    final userId = _localCapabilityUserId;
    _localCapabilityUserId = null;
    if (userId != null) {
      await ref.read(localCapabilityRuntimeManagerProvider).revoke(userId);
    }
  }

  /// 接线托盘提示：把「同步状态」反映到托盘上。
  ///
  /// ## 为什么订阅「同步在途」而不是「同步结果」
  ///
  /// 提示文本要反映**当下**状态（同步中 / 空闲）。同步结束后必须回到
  /// 「空闲」——一个永久显示「同步中…」的托盘提示比没有提示更糟（用户会
  /// 以为卡住了）。`syncInFlightProvider` 在 `finally` 里复位，正好覆盖
  /// 成功与失败两条路径。
  ///
  /// ## 为什么在 `initState` 里订阅而不是在 `build` 里 `ref.listen`
  ///
  /// `ref.listen` 只能在 `build` 阶段调用（Riverpod 的约束）。本组件的
  /// `build` 在 `initState` 之后才跑，但订阅若放 `build` 里会**每次 rebuild
  /// 重复注册**（虽然 Riverpod 会去重，但语义上「订阅生命周期 = 组件生命
  /// 周期」用 `listenManual` 表达更准确，且能显式 dispose）。
  void _installTrayTooltip(DesktopCapabilities caps) {
    final controller = TrayTooltipController(
      capabilities: caps,
      // 目录来自 provider（可能在设置页被改），故每次读最新值而不是快照。
      syncConfigured: () =>
          ref.read(syncLocalRootProvider).value?.trim().isNotEmpty ?? false,
      syncing: () => ref.read(syncInFlightProvider),
      unreadCount: () => ref.read(noticeUnreadProvider).value ?? 0,
    );
    _trayTooltip = controller;
    _noticeUnreadSub = ref.listenManual(
      noticeUnreadProvider,
      (_, _) => controller.push(),
    );

    // 先推一次当前状态：否则托盘会一直显示托盘库的默认值，直到用户第一次
    // 同步——而「未配置同步目录」这个信息恰恰在用户还没同步时最有用。
    controller.push();

    _syncInFlightSub = ref.listenManual<bool>(syncInFlightProvider, (_, _) {
      controller.push();
    });
  }

  /// 接线自动同步（启动 / 登录态变化 / 设置变更）。
  ///
  /// ## 为什么在这里预热
  ///
  /// 与 `outboxQueueProvider` 同一理由：provider 是**惰性**的，没人读就永不
  /// 构造。若只在设置页里读，则「用户开了自动同步但从不打开设置页」这个
  /// **最常见**的情形下，排程器根本不会被创建——自动同步等于没开。
  ///
  /// ## 为什么订阅认证状态，而不是只在启动时 reconcile 一次
  ///
  /// 启动时 `authState` 是 [AuthStatus.unknown]（正在读凭证），此时**不能**
  /// 武装：拿不到 token 会白跑一轮。而 `unknown → authenticated` 是异步
  /// 发生的（可能在几秒后），故必须订阅。
  ///
  /// 登出也必须响应（→ `pause`）：否则登出后计时器仍在跑，每轮都在无凭证
  /// 状态下抛 401。
  void _installAutoSync() {
    // 先读一次触发订阅注册（`listenManual` 不读不生效）。
    //
    // ## 为什么用 `listenManual` 而不是 `ref.listen`
    //
    // `ref.listen` 只能在 `build` 期间调用；本方法是 `initState` 里的副作用，
    // 与 `_installTrayTooltip` 同一约束（见那里的说明）。
    _authSub = ref.listenManual<AuthState>(authStateProvider, (previous, next) {
      if (previous?.status == next.status) return;
      unawaited(ref.read(reconcileAutoSyncProvider)());
    });
    // 启动时的那一次 reconcile：`authState` 此刻多半还是 unknown，
    // `reconcileAutoSync` 会 pause（无害），真正的武装发生在状态变化时。
    unawaited(ref.read(reconcileAutoSyncProvider)());
  }

  /// 接线本地通知（issue #21）。
  ///
  /// ## 三件事
  ///
  /// 1. **初始化插件**（Android 需 Activity 已就绪、iOS 需在 runApp 之后设置
  ///    delegate，故不能更早）；
  /// 2. **接上点击导航**：点通知跳到该对话（payload 是 `/chat/{groupId}`）；
  /// 3. **订阅窗口焦点**：通知判定要「窗口在后台才发」。
  ///
  /// ## 为什么在 `initState` 里而不是 `main`
  ///
  /// 导航需要 `_router`，而它在 `initState` 才创建（见类文档：不能放 `build`
  /// 里，否则热重载会重置导航栈）。
  void _installNotifications() {
    final sink = ref.read(notificationSinkProvider);
    final notifier = ref.read(confirmationNotifierProvider);

    // 插件初始化是异步的（平台通道）；失败时内部已静默降级（见
    // `LocalNotificationSink.initialize`），故不需要 await 后再判断。
    if (sink is LocalNotificationSink) {
      unawaited(sink.initialize());
      // 启动就请求一次权限（`ensurePermission` 幂等，只有第一次真的问）。
      //
      // ## 为什么不能等到「确认卡在后台到达」那一刻再请求
      //
      // 判定流程是「先 `ensurePermission()`，false 就直接不发」，而 Android 13+
      // 在**后台**发起的权限请求会等到用户回到应用才弹框——于是首条确认卡通知
      // 会在用户看见权限框之前就被丢弃，且不会重发（id 已记入判重集合）。启动后
      // 在用户看得见应用时问，才是 `ConfirmationNotifier` 文档里说的「可解释的
      // 时机」。Linux/Windows 无权限概念（同步返回 true），零成本。
      unawaited(notifier.ensurePermission());
    }

    // 点击通知 → 跳到该对话。用 `go`（不是 `push`）：用户点通知的意图是
    // 「去那里」，而不是「在当前栈上再压一层」。
    //
    // ## 为什么用 `context.go` 而不是 `_router.go`
    //
    // 两者等价（本组件是 `MaterialApp.router` 的根，`context` 就在路由树下）。
    // 用 `_router` 更直接，但需要把 `initState` 里的接线推迟到首帧后
    // （`_router` 此时已存在，故其实可以）——选择 `_router` 是为了不依赖
    // `context` 在 `initState` 阶段的可用性（`GoRouter.of(context)` 在
    // `initState` 里拿不到 InheritedWidget）。
    // ## 为什么是 `revealWindow` 而不是 `showWindow`
    //
    // `showWindow` 按角色**导航**（`main` → 首页，托盘/快捷键的语义），而它
    // 的导航发生在 `windowManager.show()/focus()` 之后——也就是**晚于**下面
    // 这行 `_router.go(payload)`。用 `showWindow` 时那个迟到的 `go('/')` 会把
    // 刚设好的 `/chat/{groupId}` 顶掉，用户点完通知回到的是对话列表（不是
    // 对应 group）。`revealWindow` 只负责「窗口出现在眼前」，路由归本回调。
    notifier.attach(
      onNavigate: (payload) {
        unawaited(
          ref.read(desktopCapabilitiesProvider).revealWindow(WindowRole.main),
        );
        _router.go(payload);
      },
    );

    // 冷启动的启动详情（issue #86）：App 被杀后点通知，payload 不走 onSelect
    // （那只覆盖进程存活时的点击），要单独读一次 launch details。
    //
    // ## 为什么可以与 onSelect 并存而不会导航两次
    //
    // 冷启动时 onSelect 根本不会为这次点击触发——它注册在 initialize 之后，
    // 而启动点击发生在插件初始化之前（平台把它放进 launch details 等我们取）。
    // 两者覆盖的是**互斥的**两个生命周期阶段。读一次即消费，不重复导航。
    if (sink is LocalNotificationSink) {
      unawaited(
        sink.launchDetails().then((details) {
          final payload = details?.notificationResponse?.payload;
          if (details?.didNotificationLaunchApp != true ||
              payload == null ||
              payload.isEmpty) {
            return; // 普通启动 / 空 payload → 打开主窗口（默认路由）。
          }
          // 首帧后再导航：initState 阶段路由栈尚未完全就绪，直接 go 可能
          // 被首帧的初始路由覆盖。微任务不保险，用首帧回调。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _router.go(payload);
          });
        }),
      );
    }

    // 窗口焦点 → 通知判定。真实实现会推送；Noop/测试桩不推（保持初始 true）。
    final caps = ref.read(desktopCapabilitiesProvider);
    if (caps is WindowFocusTarget) {
      // 先提升成局部变量：Dart 的类型提升不穿透 `is` 检查到后续的 cascade
      // （与 `desktop_integration.dart` 里 `WindowDisplayTarget` 同一原因）。
      final focus = caps as WindowFocusTarget;
      focus.onFocus = () {
        ref.read(windowFocusedProvider.notifier).set(true);
        unawaited(ref.read(noticeCenterProvider)?.refresh());
      };
      focus.onBlur = () => ref.read(windowFocusedProvider.notifier).set(false);
      _focusTarget = focus;
    }
  }

  /// 焦点接线点（dispose 时摘除）。
  WindowFocusTarget? _focusTarget;

  @override
  void dispose() {
    // 先摘焦点接线（它引用 `ref`，容器可能先于组件销毁）。
    final focus = _focusTarget;
    if (focus != null) {
      focus
        ..onFocus = null
        ..onBlur = null;
    }
    _syncInFlightSub?.close();
    _noticeUnreadSub?.close();
    _localCapabilityUserSub?.close();
    _localCapabilityAuthSub?.close();
    _localCapabilityFocusSub?.close();
    final bridge = _localCapabilityBridge;
    if (bridge != null) {
      bridge.present = null;
      bridge.openSettings = null;
      bridge.openSearch = null;
    }
    _authSub?.close();
    _trayTooltip?.dispose();
    _integration?.detach();
    if (_ownsRouter) _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 应用级常驻，切离对话页也持续接收所有通知类型。
    final notices = ref.watch(noticeCenterProvider);
    final focused = ref.watch(windowFocusedProvider);
    final voiceActivation = ref.watch(voiceActivationProvider);
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    return MaterialApp.router(
      title: 'Super PartyB',
      debugShowCheckedModeBanner: false,
      shortcuts: isWindows
          ? {
              ...WidgetsApp.defaultShortcuts,
              const SingleActivator(
                LogicalKeyboardKey.arrowLeft,
                alt: true,
                includeRepeats: false,
              ): const _NavigateBackIntent(),
            }
          : null,
      theme: SpbTheme.light(),
      darkTheme: SpbTheme.dark(),
      // 用户选择的主题模式（跟随系统 / 浅色 / 深色），持久化在
      // `ui.theme_mode`。默认 system = 跟随系统，与改动前行为一致。
      themeMode: ref.watch(themeModeProvider),
      // 远端桌面会话（RDP）下强制关闭动效（issue #110 / §6.96）。
      //
      // ## 为什么改在 `builder` 里覆写 `MediaQuery`
      //
      // `MaterialApp.builder` 位于 `MediaQuery` **之下**（引擎已注入真实的
      // `disableAnimations`：Windows 的「减少动效」开关、Android 的
      // “Remove animations”、iOS 的“减弱动态效果”），故这里覆写只影响本 App
      // 的子树，不污染宿主，也不需要每个页面各写一遍。
      //
      // 用 `copyWith(disableAnimations: true)` 而不是自己算时长：读取该开关的
      // 组件（`turn_status.dart` 的 spinner、`turn_rail.dart` 的过渡、框架自身
      // 的隐式动画）会**自动**归零，不必逐处接线——这也正是「全局没有接线」
      // 那条记在 issue #110 里的缺口。
      //
      // ## 为什么不是「有远端会话才降级」（即只在 RDP 里生效）
      //
      // 路由过渡本身已经在 `router.dart` 里**无条件**改成零时长（见那里的
      // 说明）：桌面端的切页不需要缩放过渡，本地有 GPU 时那层也只是白付钱。
      // 这里只处理「常驻动画」（连续帧），它们是 RDP 特有的成本。
      builder: (context, child) {
        // `builder` 的 child 在 MaterialApp 内部可能为 null（它要等路由
        // 构建完）；返回空盒子而**不是** null——否则框架会插一个红屏。
        if (child == null) return const SizedBox.shrink();
        child = NoticeBanner(
          center: notices,
          focused: focused,
          onOpen: _router.go,
          child: child,
        );
        if (voiceActivation != null) {
          child = ListenableBuilder(
            listenable: _router.routeInformationProvider,
            child: child,
            builder: (context, page) => VoiceActivationIndicator(
              // push / pushReplacement 打开的免手页不一定反映在外部 URI 上。
              showIndicator:
                  _router.routerDelegate.currentConfiguration.matches.isEmpty ||
                  _router
                          .routerDelegate
                          .currentConfiguration
                          .last
                          .matchedLocation !=
                      SpbRoutes.handsFree,
              controller: voiceActivation,
              onOpen: () => unawaited(
                ref
                    .read(desktopCapabilitiesProvider)
                    .showWindow(
                      voiceActivation.phase == VoiceActivationPhase.enrolling
                          ? WindowRole.settings
                          : WindowRole.quickCapture,
                    ),
              ),
              child: page!,
            ),
          );
        }
        if (isWindows) {
          child = Actions(
            actions: {
              _NavigateBackIntent: CallbackAction<_NavigateBackIntent>(
                onInvoke: (_) {
                  // 走系统返回的路由处理，让弹窗和 PopScope 先处理返回。
                  unawaited(_router.routerDelegate.popRoute());
                  return null;
                },
              ),
            },
            child: child,
          );
        }
        if (!ref.watch(remoteSessionProvider)) return child;
        final media = MediaQuery.maybeOf(context);
        if (media == null || media.disableAnimations) return child;
        return MediaQuery(
          data: media.copyWith(disableAnimations: true),
          child: child,
        );
      },
      routerConfig: _router,
    );
  }
}
