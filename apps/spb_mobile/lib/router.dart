import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_ui/spb_ui.dart';

import 'providers.dart';
import 'pages/auth/auth_host_pages.dart';
import 'pages/chat/chat_host_page.dart';
import 'pages/chat/conversation_list_host_page.dart';
import 'pages/chat/pending_confirmations_host_page.dart';
import 'pages/chat/recent_turns_host_page.dart';
import 'pages/chat/search_host_page.dart';
import 'pages/habit/habits_host_page.dart';
import 'pages/memory/memory_host_page.dart';
import 'pages/twin/twin_host_page.dart';
import 'pages/quick_capture/quick_capture_host_page.dart';
import 'pages/settings/settings_host_page.dart';
import 'pages/work/work_host_pages.dart';
import 'pages/work/work_overview_host_page.dart';
import 'routing/route_paths.dart';
import 'shell/mobile_shell.dart';

export 'routing/route_paths.dart';

/// 移动端路由表。
///
/// ## 为什么**没有** `StatefulShellRoute`（也不再有底部标签栏）
///
/// 移动端首页就是对话列表一件事，「新建 / 待确认 / 搜索」是列表自身的动作，
/// 其余顶层入口（对话 / 待确认 / 我的轮次 / 工作概览 / 工作台 / 习惯 / 记忆 /
/// 用户孪生 / 个人助手 / 设置）统一收在**左缘抽屉**里（`SpbMobileShell`，
/// 见 `shell/mobile_navigation.dart`；定义与桌面侧栏共享）。搜索不进抽屉：
/// 它是列表 / 工作概览 AppBar 的常驻动作。
/// 用盒子给一个入口都没有的「设置」标签单独开一条 shell 分支，代价是一整层
/// 导航栈语义：分支栈、`goBranch`、`isActive` 判据、`NavigationBar` 底部安全区
/// ——全部只为「切换时保留状态」，而列表页状态本来就没必要在设置页里活着。
///
/// 换成扁平的根栈之后：
/// - 列表 → 对话 / 待确认 / 我的轮次 / 工作概览 / 习惯 / 记忆 / 用户孪生 用 `go`
///   （同级，返回回列表）；
/// - 列表 → 设置 / 工作台 / 个人助手 / 悬浮输入 用 `push`（压一层，返回即恢复
///   列表原样）。
///
/// 抽屉本身挂在 `ShellRoute` 上（见 [buildMobileRoutes]）：壳只提供「随时能滑出
/// 的导航」，不引入任何分支栈语义。
///
/// 桌面端与这一层结构相同（两栏布局，侧边栏只是布局而非导航栈）。
GoRouter createMobileRouter({
  Listenable? refreshListenable,
  String initialLocation = SpbRoutes.workOverview,
  bool externalQuickCapture = false,
}) {
  return GoRouter(
    initialLocation: initialLocation,
    routes: buildMobileRoutes(),
    redirect: buildAuthRedirect(
      externalQuickCapture: externalQuickCapture,
      fallbackRoute: SpbRoutes.workOverview,
    ),
    refreshListenable: refreshListenable,
  );
}

/// 未认证重定向守卫。
///
/// 与桌面端同构（说明见桌面 `router.dart`）：
///
/// - 守卫放在路由层 → 「未认证」只有一个判定点，新增页面不会漏判；
/// - [AuthStatus.unknown] 时**不重定向**（读凭证是异步的，否则已登录用户
///   会看到登录页闪一下），由 `refreshListenable` 在判定完成后重跑；
/// - 未认证时带上 `from` 参数记住原目标，登录后可回跳。
GoRouterRedirect buildAuthRedirect({
  String fallbackRoute = SpbRoutes.conversations,
  AuthState Function()? authState,
  bool externalQuickCapture = false,
}) {
  return (context, state) {
    final auth = authState?.call() ?? _authStateFromContext(context);

    // 外部深链（`partyb://oidc/callback?code=...&state=...`）不是站内路由。
    //
    // WHY 必须在这里拦：回调已由 `AuthDeepLinkReceiver`（`app_links`）独立
    // 处理，但 Flutter 引擎**同时**把同一个 intent 交给 `Router`；go_router
    // 匹配不到就把匹配失败转成一屏错误页，用户看到的是
    // 「GoException: no routes for location: partyb://oidc/callback?...」，
    // 退回首页后才发现其实已登录。
    //
    // 判据用「有 scheme」而不是硬编码 `partyb`：站内导航的 location 永远
    // 是 path-only（`/chat/grp_x`），带 scheme 的一定是外部入口——
    // `partyb://share/...`、`https://...` 同理不该进路由表。
    //
    // 目标按会话状态给：已登录（旧回调链接被重复点开）回首页；未判定 /
    // 未登录停在登录页——回调换 token 完成后 `refreshListenable` 会重跑
    // 守卫把用户送出。桌面端不需要这条：它的回调是 loopback HTTP，
    // 从不经 `Router` 进入（见 `docs/rfc8252-loopback-signin.md`）。
    if (state.uri.scheme.isNotEmpty) {
      // 临时 Activity 登录后仍回到分享草稿；不能被普通深链兜底送到主列表。
      if (externalQuickCapture) {
        if (auth != null && auth.isLocked) {
          return _lockLocation(SpbRoutes.overlay);
        }
        return auth != null && auth.isAuthenticated
            ? SpbRoutes.overlay
            : '${SpbRoutes.login}?from=${Uri.encodeComponent(SpbRoutes.overlay)}';
      }
      // 已锁定（issue #94）时先过门禁：深链不该成为绕过锁屏的入口——从通知 /
      // 浏览器点进来的链接会绕过 App 的冷启动流程。
      if (auth != null && auth.isLocked) return _lockLocation(null);
      // 扫码登录深链（`partyb://qrlogin?scene=...`）：直接落到确认页。
      //
      // WHY 不能走下面的「外部入口→首页」分支：那会把刚打开的确认页顶掉，
      // 用户看到的是「点链接回到了对话列表」，而浏览器那边还在等确认。
      // WHY 在这里换算而不用 null：null 表示「不重定向」，go_router 会拿
      // 带 scheme 的 location 去匹配路由表 → 匹配失败 → 一屏错误页。
      // 未登录时不在这里拦：落到确认页后由路径分支把它带去登录页并记住 from。
      final qrScene = QrLoginUri.parseScene(state.uri);
      if (qrScene != null) {
        final target = SpbRoutes.qrLoginFor(qrScene);
        if (auth != null && auth.isAuthenticated) return target;
        // 未登录：直接去登录页，并把**完整的**确认页地址（含 scene）作为
        // from 带过去。
        //
        // WHY 不 return target 让守卫再跑一遍：实测（go_router 16）从带 scheme
        // 的 location 重定向到站内路径后，守卫**不会**再对该目标执行一次，
        // 于是未登录用户会直接看到确认页、点确认时拿 401。这里一次跳到位，
        // 也不依赖那个实现细节。
        //
        // WHY 用 target 而不是 matchedLocation：matchedLocation 会丢掉
        // `scene`，登录回来就成了「不知道要确认哪一次登录」。
        return '${SpbRoutes.login}?from=${Uri.encodeComponent(target)}';
      }
      return auth != null && auth.isAuthenticated
          ? fallbackRoute
          : SpbRoutes.login;
    }

    if (auth == null || auth.status == AuthStatus.unknown) return null;

    // 已锁定：除锁屏页外一律送去 `/lock`，并把原目标带进 `from`（解锁后
    // 回跳，与登录页同一套白名单校验）。
    if (auth.isLocked) {
      if (state.matchedLocation == SpbRoutes.lock) return null;
      return _lockLocation(_targetLocation(state.uri));
    }

    // 停在锁屏页但已不需要锁（刚解锁 / 用户在锁屏页选了「改用登录」）：
    // 未登录去登录页，已登录回原目标。
    if (state.matchedLocation == SpbRoutes.lock) {
      if (!auth.isAuthenticated) return SpbRoutes.login;
      return _safeFrom(state.uri.queryParameters['from'], SpbRoutes.login) ??
          fallbackRoute;
    }

    return resolveAuthRedirect(
      authenticated: auth.isAuthenticated,
      matchedLocation: state.matchedLocation,
      // `from` 必须带 **query**：确认页的 scene 就在 query 里
      // （`/qr-login?scene=…`）。只回写 `matchedLocation`（path-only）会让
      // 登录回来落到 `/qr-login`、scene 为空 → 确认页报「链接不完整」。
      // 同类问题也影响 `/settings?tab=sync` 这类带查询参数的页面。
      targetLocation: _targetLocation(state.uri),
      fromRaw: state.uri.queryParameters['from'],
      loginRoute: SpbRoutes.login,
      fallbackRoute: fallbackRoute,
    );
  };
}

/// 把 [uri] 折成「站内 location」：path 带上 query（有的话）。
///
/// 供认证守卫作为 `from` 的完整目标。**不包含** scheme/host：
/// `from` 只接受站内路径（否则它是开放重定向入口，见 `_safeFrom`）。
String _targetLocation(Uri uri) =>
    uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;

/// 认证守卫的**纯决策函数**（不碰 `BuildContext` / Riverpod）。
///
/// 与桌面端同构，实现细节与理由见桌面 `router.dart` 的同名函数。摘要：
///
/// - 未认证 → 带上 `from` 去登录页；
/// - 已认证且停在登录页 → **先消费 `from`**（回跳必须由守卫统一决策，
///   否则登录成功瞬间就被 `refreshListenable` 重跑的守卫送走）；
/// - `from` 只接受站内路径（挡绝对 URL 与 `//host` 协议相对 URL），
///   并拒绝回跳到登录页自身（重定向环），非法值静默回落 [fallbackRoute]。
///
/// 抽成纯函数是为了能被精确断言：go_router 对匹配不到的路由会静默回落，
/// 导致「校验失效」与「校验生效」在 widget 测试里表现完全相同。
String? resolveAuthRedirect({
  required bool authenticated,
  required String matchedLocation,
  required String? fromRaw,
  required String loginRoute,
  required String fallbackRoute,
  String? targetLocation,
}) {
  final goingToLogin = matchedLocation == loginRoute;

  if (!authenticated) {
    if (goingToLogin) return null;
    // [targetLocation] 优先：它带着 query，而 `matchedLocation` 只有 path。
    // 回跳目标丢掉 query 是一类难查的缺陷（扫码确认页的 scene、
    // `/settings?tab=sync` 都靠 query），故默认值也只做「没传就退回 path」。
    final target = targetLocation ?? matchedLocation;
    return '$loginRoute?from=${Uri.encodeComponent(target)}';
  }

  if (goingToLogin) return _safeFrom(fromRaw, loginRoute) ?? fallbackRoute;
  return null;
}

/// 构造锁屏页的 location（把原目标塞进 `from`）。
///
/// 与登录页的 `?from=` 同一形态，因此解锁后的回跳可以复用 [_safeFrom] 的
/// 白名单校验：**不接受绝对 URL 与 `//host`**——否则锁屏页会变成开放重定向
/// 的入口（`partyb://` 深链能带着任意 `from` 进来）。
String _lockLocation(String? from) {
  if (from == null || from.isEmpty || from == SpbRoutes.lock) {
    return SpbRoutes.lock;
  }
  return '${SpbRoutes.lock}?from=${Uri.encodeComponent(from)}';
}

/// 校验 `from` 是否为可安全回跳的站内路径，非法返回 null。
String? _safeFrom(String? raw, String loginRoute) {
  // 空串其实已被下面的 `startsWith('/')` 拒绝（`''.startsWith('/') == false`），
  // 显式判一次是为了让「空值非法」这条规则在函数开头就可见，而不必读到
  // 第三行才推断出来。**这属于可读性冗余，不是独立防线**（实测：删掉
  // `raw.isEmpty` 后测试全绿）。
  if (raw == null || raw.isEmpty) return null;
  if (!raw.startsWith('/')) return null;
  if (raw.startsWith('//')) return null;
  if (raw == loginRoute) return null;
  return raw;
}

/// 从 `BuildContext` 读认证状态。
///
/// 用 `listen: false` 是必要的——守卫不在 build 阶段，依赖订阅会抛异常。
AuthState? _authStateFromContext(BuildContext context) {
  try {
    final container = ProviderScope.containerOf(context, listen: false);
    return container.read(authStateProvider);
  } catch (_) {
    // 没有 ProviderScope（如单测直接构造 GoRouter）→ 视为未接入认证。
    return null;
  }
}

/// 移动端路由表（不含 `GoRouter` 实例）。
///
/// 独立导出供测试构造自己的 `GoRouter`（测试需指定 `initialLocation`
/// 并在 pumpWidget 前拿到实例以主动导航）。
List<RouteBase> buildMobileRoutes() {
  // 壳内导航栈深度：左缘手势要知道「当前页能不能返回」才能决定归谁
  // （能返回时左缘是平台的返回手势，不是开抽屉）。
  final shellStack = SpbShellStackObserver();
  return [
    // 登录页在 shell **之外**：它是整屏页面，不应带底部标签栏，
    // 也不应占据某个标签的导航栈（登录成功后不该能「返回」到登录页）。
    GoRoute(
      path: SpbRoutes.login,
      builder: (context, state) => const LoginHostPage(),
    ),
    // 锁屏页同样在 shell 之外：整屏页面，也不该占据任何标签的导航栈
    // （解锁后「返回」不该回到锁屏页）。
    GoRoute(
      path: SpbRoutes.lock,
      builder: (context, state) => const SessionLockHostPage(),
    ),
    // 扫码登录确认页也在 shell 之外：它来自外部深链，是一次性的「插入」动作，
    // 不属于任何标签的导航栈；完成后应当离开，而不是「返回」到某个 tab。
    GoRoute(
      path: SpbRoutes.qrLogin,
      builder: (context, state) =>
          QrLoginHostPage(scene: state.uri.queryParameters['scene'] ?? ''),
    ),
    // 移动壳（`ShellRoute`）：左缘手势抽屉 + 当前路由页面。
    //
    // 壳内的路由：首页对话列表（含全部子路由）、设置、个人助手、工作台。
    // 壳外的路由：登录 / 锁屏 / 扫码确认（整屏一次性）与无归属输入窗
    // （`/overlay` 是临时悬浮输入，不该带可滑出的导航抽屉）。
    ShellRoute(
      observers: [shellStack],
      builder: (context, state, child) => MobileShell(
        location: state.uri,
        childCanPop: () => shellStack.canPop,
        child: child,
      ),
      routes: [
        // 首页对话列表（**唯一的常驻根路由**，没有底部标签栏）。
        //
        // 子路由全部用 `go` 推入（搜索 / 待确认 / 我的轮次 / 习惯 / 记忆 / 对话），
        // 与首页同级入口（设置 / 个人助手 / 工作台 / 悬浮窗）用 `push` 压在它
        // 之上——`push` 不销毁下层页面，返回时列表的滚动位置与已加载分页都还在。
        GoRoute(
          path: SpbRoutes.conversations,
          builder: (context, state) {
            final delegate = GoRouter.of(context).routerDelegate;
            // 被设置页 / 工作台等 push 覆盖时，本页仍挂在树上但不可见：
            // 用当前落点识别「是否真的在列表页」（决定懒加载与待确认增量）。
            return ListenableBuilder(
              listenable: delegate,
              builder: (context, _) => ConversationListHostPage(
                isActive: delegate.state.uri.path == SpbRoutes.conversations,
                showWorkOverview: state.uri.queryParameters['view'] == 'work',
              ),
            );
          },
          routes: [
            GoRoute(
              path: 'chat/:groupId',
              builder: (context, state) => ChatHostPage(
                groupId: state.pathParameters['groupId'] ?? '',
                // 深链锚点：只认合法值（非法值当没传）。
                anchorTurnId: normalizeTurnAnchor(
                  state.uri.queryParameters[kTurnAnchorParam],
                ),
              ),
            ),
            GoRoute(
              path: 'search',
              builder: (context, state) => SearchHostPage(
                initialQuery: state.uri.queryParameters['q'] ?? '',
              ),
            ),
            GoRoute(
              path: 'confirmations',
              builder: (context, state) => PendingConfirmationsHostPage(
                confirmationId: state.uri.queryParameters['id'],
                groupId: state.uri.queryParameters['group'],
              ),
            ),
            GoRoute(
              path: 'work-overview',
              redirect: (context, state) => SpbRoutes.workOverview,
            ),
            GoRoute(
              path: 'work-overview/:groupId',
              builder: (context, state) => _workOverviewDetail(state),
            ),
            GoRoute(
              path: 'my-turns',
              builder: (context, state) => const RecentTurnsHostPage(),
            ),
            GoRoute(
              path: 'habits',
              builder: (context, state) => const HabitsHostPage(),
            ),
            GoRoute(
              path: 'memories',
              builder: (context, state) => const MemoryHostPage(),
            ),
            GoRoute(
              path: 'twin',
              builder: (context, state) => const TwinHostPage(),
            ),
          ],
        ),
        // 设置页：整屏 push 进入（不再占一个底部标签位）。
        //
        // 它自带 Scaffold / AppBar / PopScope（`SettingsPage`），放哪里都成立；
        // 从列表 `push` 进来，返回即回列表（草稿保护由 `PopScope` 负责，
        // 见 §6.53）。
        GoRoute(
          path: SpbRoutes.settings,
          builder: (context, state) => SettingsHostPage(
            initialTab: _settingsTabFromQuery(state),
            caseRef: state.uri.queryParameters['case_ref'],
          ),
          routes: [
            GoRoute(
              path: 'notices',
              builder: (context, state) => Consumer(
                builder: (context, ref, _) {
                  final center = ref.watch(noticeCenterProvider);
                  return NoticeCenterPage(
                    key: ObjectKey(center),
                    center: center,
                    onOpen: context.go,
                  );
                },
              ),
            ),
            // 旧「交付物同步页」的兼容重定向（见桌面端同名注释）。
            GoRoute(
              path: 'sync',
              redirect: (context, state) => SpbRoutes.settingsSyncTab,
            ),
          ],
        ),
        // 个人助手：整屏助手页，但在壳内（抽屉可达，也是后续设首页的前置）。
        // 它自带顶栏（无 AppBar），汉堡按钮加在 AssistantHeader 里；
        // 抽屉里用 `push` 进入，返回回到进入前那一页。
        GoRoute(
          path: SpbRoutes.handsFree,
          builder: (context, state) =>
              const QuickCaptureHostPage(handsFree: true),
        ),
      ],
    ),
    // 无归属输入窗在 shell **之外**：它是一个整屏的临时页面，不应带标签栏，
    // 也不应占据某个标签的导航栈。
    GoRoute(
      path: SpbRoutes.overlay,
      builder: (context, state) => const QuickCaptureHostPage(),
    ),
    // 小程序工作台同样在 shell **之外**：工作列表与详情都是整屏页（详情页
    // 底部有消息输入框，再叠一层标签栏会挤掉内容）。
    //
    // 两条路由**不会互相抢匹配**：`/miniapp/works` 是 2 段，`/miniapp/works/:workId`
    // 是 3 段，段数不同（实测：即使把 `:workId` 那条写在前面，`/miniapp/works`
    // 仍匹配到列表页）。故这里不依赖声明顺序——但有回归用例守着，
    // 以防将来有人把它改成嵌套子路由而引入歧义。
    GoRoute(
      path: SpbRoutes.works,
      builder: (context, state) => const WorksHostPage(),
    ),
    GoRoute(
      path: '/miniapp/works/:workId',
      builder: (context, state) =>
          WorkDetailHostPage(workId: state.pathParameters['workId'] ?? ''),
    ),
  ];
}

/// 解析设置页路由的 `?tab=` 参数（与桌面端同一语义）。
///
/// 只有 `tab=sync` 有意义；未知值一律回「通用」。
SettingsTab _settingsTabFromQuery(GoRouterState state) =>
    state.uri.queryParameters['tab'] == 'sync'
    ? SettingsTab.sync
    : SettingsTab.general;

Widget _workOverviewDetail(GoRouterState state) {
  final query = state.uri.queryParameters;
  final section = WorkDetailSection.values
      .where((section) => section.name == query['section'])
      .firstOrNull;
  return WorkOverviewHostPage(
    groupId: state.pathParameters['groupId'] ?? '',
    section: section ?? WorkDetailSection.overview,
    goalId: query['goal'],
    taskId: query['task'],
  );
}
