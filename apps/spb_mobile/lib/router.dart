import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:url_launcher/url_launcher.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_platform/spb_platform.dart'
    show ExternalQuickCapture, MediaFileCache, MediaCacheLimitException;

import 'providers.dart';

/// 路由路径常量（集中定义，避免 `context.go` 与路由表两处字面量不一致）。
class SpbRoutes {
  const SpbRoutes._();

  static const conversations = '/';
  static const workOverview = '/?view=work';

  static String overviewWork(
    String groupId,
    WorkDetailSection section, {
    GoalTask? task,
  }) => Uri(
    pathSegments: ['', 'work-overview', groupId],
    queryParameters: {
      'section': section.name,
      if (task != null) 'goal': task.goalId,
      if (task != null) 'task': task.taskId,
    },
  ).toString();
  static const settings = '/settings';
  static const notices = '$settings/notices';

  /// 无归属输入窗（带附件，走 `/me/quick-capture/enqueue`）。
  ///
  /// 见 `OverlayQuickCapturePage` 的类文档。
  ///
  /// ## 为什么没有「无附件的同步版」路由
  ///
  /// 本端曾并存一条 `/quick-capture`（走 `/me/quick-capture`，同步返回归属、
  /// 无附件）。它已被删除：**无任何导航调用点**（当时唯一的入口指向本路由），
  /// 而纯文本场景两者行为等价——保留功能
  /// 更弱的那个反而误导用户。桌面端已先做过同一删除（commit 1866b14）。
  static const overlay = '/overlay';

  /// 免手快速对话页（§6.125）：大字布局，进入后自动开麦。
  static const handsFree = '/hands-free';

  /// 小程序工作台：工作列表。
  ///
  /// 挂在 shell **之外**（整屏页，无底部标签栏）。
  static const works = '/miniapp/works';

  /// 工作详情。
  ///
  /// `work.id` **就是 group id**（服务端没有独立的 works 表），故路径参数
  /// 与对话共用同一个 id 空间。
  static String work(String workId) => '/miniapp/works/$workId';

  /// 交付物同步配置（旧「同步页」路径，现为设置页同步标签的重定向目标）。
  ///
  /// 跑同步的区块现在住在「设置」标签的「交付物同步」子标签里（见
  /// [SettingsTab]）。本路径保留只为不炸掉历史入口，路由层会把它重定向
  /// 到 [settingsSyncTab]。**新代码一律用 [settingsSyncTab]**。
  static const sync = '/settings/sync';

  /// 设置页的「交付物同步」标签（与桌面端逐字一致）。
  static const settingsSyncTab = '/settings?tab=sync';

  /// 登录页。
  ///
  /// 路由守卫（`redirect`）与路由表必须用**同一个**字面量，否则守卫会把用户
  /// 重定向到一个不存在的路径，go_router 抛「no routes for location」。
  static const login = '/login';

  /// 本机门禁锁屏页（issue #94）。
  ///
  /// 与 [login] 同一约定：守卫与路由表用同一个常量。
  static const lock = '/lock';

  /// 扫码登录确认页（「在手机上确认另一台设备的登录」）。
  ///
  /// 通过深链 `partyb://qrlogin?scene=...` 或
  /// `https://<host>/idp/qr/<scene>` 进入，scene 以查询参数携带。
  /// 不用 path 参数：scene 是 base64url，虽然目前不含 `/`，但把「可能含 `/`
  /// 的任意 token」放进 path 段是等着某天被转义规则咬一口。
  static const qrLogin = '/qr-login';

  /// 确认页的完整位置（带 scene）。
  static String qrLoginFor(String scene) =>
      '$qrLogin?scene=${Uri.encodeQueryComponent(scene)}';

  static String chat(String groupId, {String? turn}) {
    final anchor = normalizeTurnAnchor(turn);
    return anchor == null
        ? '/chat/$groupId'
        : '/chat/$groupId?$kTurnAnchorParam=$anchor';
  }

  /// 搜索页（搜消息正文，不是对话标题）。
  ///
  /// 挂在首页对话栈下（与 [chat] 同级），故从搜索结果跳到对话后
  /// 按返回键回到搜索结果，再返回回到列表——符合移动端的栈语义。
  static const search = '/search';

  /// 跨 group 待确认收件箱（与 search 同挂在首页对话栈下）。
  static const confirmations = '/confirmations';

  /// 我的最近轮次。
  static const myTurns = '/my-turns';

  /// 习惯管理（规则列表 + 执行历史）。
  ///
  /// 与 [myTurns] 同挂在「对话」导航栈下：它们都是**对话的衍生视图**
  /// （从对话里提取出的轮次/规则/记忆），从对话列表进入比从设置进入更符合
  /// 心智。
  static const habits = '/habits';

  /// 用户记忆（`/api/memories`）：对话里学到的事实 / 偏好 / 目标 / 状态。
  ///
  /// 与 [habits] 同一挂载层级与同一理由：webapp 也把它与习惯并列成一级页面
  /// （`sidebar.tsx` 的 dashboard 导航）。
  static const memories = '/memories';
}

/// 移动端路由表。
///
/// ## 为什么**没有** `StatefulShellRoute`（也不再有底部标签栏）
///
/// 移动端首页就是对话列表一件事，「新建 / 待确认 / 搜索」是列表自身的动作，
/// 其余功能（工作台 / 习惯 / 记忆 / 设置）都是**低频的二级入口**，统一收在
/// 列表 AppBar 的 `≡` 菜单里（宽屏 ≥720dp 时它们常驻成图标）。
/// 用盒子给一个入口都没有的「设置」标签单独开一条 shell 分支，代价是一整层
/// 导航栈语义：分支栈、`goBranch`、`isActive` 判据、`NavigationBar` 底部安全区
/// ——全部只为「切换时保留状态」，而列表页状态本来就没必要在设置页里活着。
///
/// 换成扁平的根栈之后：
/// - 列表 → 对话 / 搜索 / 待确认 / 我的轮次 / 习惯 / 记忆 用 `go`（同级，返回回列表）；
/// - 列表 → 设置 / 工作台 / 悬浮输入 用 `push`（压一层，返回即恢复列表原样）。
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
  return [
    // 登录页在 shell **之外**：它是整屏页面，不应带底部标签栏，
    // 也不应占据某个标签的导航栈（登录成功后不该能「返回」到登录页）。
    GoRoute(
      path: SpbRoutes.login,
      builder: (context, state) => const _LoginPage(),
    ),
    // 锁屏页同样在 shell 之外：整屏页面，也不该占据任何标签的导航栈
    // （解锁后「返回」不该回到锁屏页）。
    GoRoute(
      path: SpbRoutes.lock,
      builder: (context, state) => const _SessionLockPage(),
    ),
    // 扫码登录确认页也在 shell 之外：它来自外部深链，是一次性的「插入」动作，
    // 不属于任何标签的导航栈；完成后应当离开，而不是「返回」到某个 tab。
    GoRoute(
      path: SpbRoutes.qrLogin,
      builder: (context, state) =>
          _QrLoginPage(scene: state.uri.queryParameters['scene'] ?? ''),
    ),
    // 首页对话列表（**唯一的常驻根路由**，没有底部标签栏）。
    //
    // 子路由全部用 `go` 推入（搜索 / 待确认 / 我的轮次 / 习惯 / 记忆 / 对话），
    // 与首页同级入口（设置 / 工作台 / 悬浮窗）用 `push` 压在它之上——`push`
    // 不销毁下层页面，返回时列表的滚动位置与已加载分页都还在。
    GoRoute(
      path: SpbRoutes.conversations,
      builder: (context, state) {
        final delegate = GoRouter.of(context).routerDelegate;
        // 被设置页 / 工作台等 push 覆盖时，本页仍挂在树上但不可见：
        // 用当前落点识别「是否真的在列表页」（决定懒加载与待确认增量）。
        return ListenableBuilder(
          listenable: delegate,
          builder: (context, _) => _ConversationsTab(
            isActive: delegate.state.uri.path == SpbRoutes.conversations,
            showWorkOverview: state.uri.queryParameters['view'] == 'work',
          ),
        );
      },
      routes: [
        GoRoute(
          path: 'chat/:groupId',
          builder: (context, state) => _ChatPage(
            groupId: state.pathParameters['groupId'] ?? '',
            // 深链锚点：只认合法值（非法值当没传）。
            anchorTurnId: normalizeTurnAnchor(
              state.uri.queryParameters[kTurnAnchorParam],
            ),
          ),
        ),
        GoRoute(
          path: 'search',
          builder: (context, state) =>
              _SearchPage(initialQuery: state.uri.queryParameters['q'] ?? ''),
        ),
        GoRoute(
          path: 'confirmations',
          builder: (context, state) => _PendingConfirmationsPage(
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
          builder: (context, state) => const _MyTurnsPage(),
        ),
        GoRoute(
          path: 'habits',
          builder: (context, state) => const _HabitsPage(),
        ),
        GoRoute(
          path: 'memories',
          builder: (context, state) => const _MemoriesPage(),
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
      builder: (context, state) => _SettingsTab(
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
    // 无归属输入窗在 shell **之外**：它是一个整屏的临时页面，不应带标签栏，
    // 也不应占据某个标签的导航栈。
    GoRoute(
      path: SpbRoutes.overlay,
      builder: (context, state) => const _OverlayQuickCapturePage(),
    ),
    GoRoute(
      path: SpbRoutes.handsFree,
      builder: (context, state) =>
          const _OverlayQuickCapturePage(handsFree: true),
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
      builder: (context, state) => const _WorksPage(),
    ),
    GoRoute(
      path: '/miniapp/works/:workId',
      builder: (context, state) =>
          _WorkDetailPage(workId: state.pathParameters['workId'] ?? ''),
    ),
  ];
}

/// 扫码登录确认页（接线到 `QrLoginClient`）。
///
/// 页面本身在 `spb_features`（不依赖 Riverpod / 插件，可独立 widget test），
/// 这里只负责把三个动作接到真实 API 上。
class _QrLoginPage extends ConsumerWidget {
  const _QrLoginPage({required this.scene});

  final String scene;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(qrLoginClientProvider);
    return QrLoginConfirmPage(
      scene: scene,
      // scene 为空说明深链被截断：onLoad 会直接抛出可读文案（不发请求）。
      onLoad: () => client.preview(scene),
      onConfirm: () => client.confirm(scene),
      onDeny: () => client.deny(scene),
      // 完成（确认/拒绝）后离开确认页：它是从外部插入的一次性动作，
      // 留在栈上会让用户按返回又看到「已确认」的空页面。
      onDone: (_) {
        if (context.mounted) Navigator.of(context).maybePop();
      },
    );
  }
}

/// 登录页（接线到认证用例）。
class _LoginPage extends ConsumerWidget {
  const _LoginPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LoginPage(
      state: ref.watch(authStateProvider),
      onSignIn: () => ref.read(authControllerProvider).signIn(),
      // 粘贴导入会话**不注入**：那是桌面端的补丁（Linux 读不到浏览器 Cookie）。
      // 移动端已有深链回调把授权结果送回进程，再摆一个「手抄 id_token」的入口
      // 只会多出两类风险：剪贴板（token 会被前台 App 读到）与钓鱼（照客服指示
      // 粘一个 token 就是登进攻击者账号）。另四条登录路径已覆盖各类环境。
      // 微信一键登录：手机上唯一能「一步到位」的路径（同机无法扫码）。
      // 回调把短码回退交回给登录页展示（唤起不可用时的兜底）。
      onWeChatSignIn: (onShortCode) =>
          ref.read(authControllerProvider).wechatSignIn(onShortCode),
      // 邮箱 magic link：不依赖微信、也不要求走完浏览器 SSO 跳转。
      onEmailSignIn: (email, onSent) =>
          ref.read(authControllerProvider).emailSignIn(email, onSent),
      // 反向登录码（#21）：另一台设备上的小程序出码 → 本机输码。
      // 手机端少见（同机时「微信一键」更直接），但换手机/重装/微信不在本机时
      // 它是唯一能把会话搬过来的路径。
      // 先预览再兑换：码是持有即授权的凭据，必须让用户看到「将登录为 <账号>」。
      onHandoffPreview: (code) => ref.read(handoffPreviewProvider)(code),
      onHandoffSignIn: (code) =>
          ref.read(authControllerProvider).handoffSignIn(code),
      // 短码卡片上的「打开微信」：裸 `weixin://` 只把微信**宿主**带到前台，
      // 不涉及小程序深链（那是主体资质，见 idp#17）。未装微信时 `canLaunchUrl`
      // 为 false → 按钮不渲染（死链按钮比缺按钮更费用户）。
      canOpenWeChatHost: () => canLaunchUrl(Uri.parse('weixin://')),
      openWeChatHost: () => launchUrl(
        Uri.parse('weixin://'),
        mode: LaunchMode.externalApplication,
      ),
      // 扫一扫（相机）：浏览器登录页的「App 扫码」码是
      // `https://<host>/idp/qr/<scene>`，扫到之后与**深链**完全同路：投进
      // `qrLoginSceneProvider`，由 `app.dart` 统一跳确认页。
      //
      // 同机场景用户该用上面的「微信一键」（手机扫不了自己的屏幕）；这条是
      // 「另一台设备上的浏览器要登录本机账号」：PC 出码 → 手机扫 → 手机确认。
      onScanQr: ref.read(qrScannerProvider).isSupported
          ? () => ref.read(qrScannerProvider).scan(context)
          : null,
      onQrScanned: (scene) =>
          ref.read(qrLoginSceneProvider.notifier).set(scene),
    );
  }
}

/// 本机门禁锁屏页（issue #94）的接线。
///
/// 页面在 `spb_features`（可无插件测试），这里只把两个动作接到
/// `AuthStateNotifier`：解锁走 [AuthStateNotifier.unlock]（内部会调
/// `BiometricGate.authenticate` 并复用 `restore()` 读回会话），「改用登录」走
/// `signOut()`——清凭证后守卫自动把人送到 `/login`。
class _SessionLockPage extends ConsumerWidget {
  const _SessionLockPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(biometricLockPolicyProvider);
    return SessionLockPage(
      allowDeviceCredential: policy.allowDeviceCredential,
      onUnlock: () => ref.read(authControllerProvider).unlock(),
      onUseSignIn: () => ref.read(authControllerProvider).signOut(),
    );
  }
}

/// 首页：对话列表。
///
/// 管理动作（改名/归档/删除）交给 `groupActionProvider`（异常 → 用户可读提示
/// 的翻译在那里）。长按条目打开菜单。
///
/// 新建对话直接调 `api.createGroup`：它只有「拿到 ChatGroup 或抛错」一种结果，
/// 没有 `groupActionProvider` 那种多结果语义需要归一化。导航复用 `onOpenGroup`
/// （见桌面端同一处的说明）。
class _ConversationsTab extends ConsumerWidget {
  const _ConversationsTab({
    required this.isActive,
    required this.showWorkOverview,
  });

  final bool isActive;
  final bool showWorkOverview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(chatApiProvider);
    final pending = isActive ? ref.watch(pendingConfirmationsProvider) : null;
    // 刷新/切换账号时 AsyncValue 可能保留旧数据，此处只接受本次成功结果。
    final pendingSummary =
        pending == null || pending.isLoading || pending.hasError
        ? null
        : PendingConfirmationSummary.fromItems(
            pending.requireValue,
            limit: ChatApi.kConfirmationsRequestLimit,
          );
    // 本地交付物统计快照（与桌面端同构）：未加载完/失败时给 null（文件条
    // 不显示，不阻断列表）。加载完成后 provider 发新值，本 widget 重建。
    final fileSummaries = ref.watch(groupFileSummariesProvider).value;
    // agent_id → 名称（服务端 group 列表不带 agent_name，见 `agentNamesProvider`）。
    // 未加载完/失败时给 null：页面回退显示 id，列表不因这条展示细节而阻断。
    final agentNames = ref.watch(agentNamesProvider).value;
    final userId = ref.watch(currentUserIdProvider).value;
    final controller = userId == null || userId.isEmpty
        ? null
        : ref.watch(chatStreamControllerProvider(userId));
    return KeyedSubtree.wrap(
      GroupListPage(
        api: api,
        isActive: isActive,
        showWorkOverview: showWorkOverview,
        overviewGoalUpdates: showWorkOverview ? controller?.goalUpdates : null,
        turnController: controller,
        onOpenTurn: (groupId, turnId) =>
            context.push(SpbRoutes.chat(groupId, turn: turnId)),
        onOpenWorkOverview: () => context.go(SpbRoutes.workOverview),
        onOpenConversationList: () => context.go(SpbRoutes.conversations),
        onOpenWorkDetail: (group, section, {task}) =>
            context.push(SpbRoutes.overviewWork(group.id, section, task: task)),
        onOpenOverviewConfirmations: (confirmation) => context.push(
          confirmation == null
              ? SpbRoutes.confirmations
              : Uri(
                  path: SpbRoutes.confirmations,
                  queryParameters: {'id': confirmation.id},
                ).toString(),
        ),
        // group 变更实时增量更新（新建/删除/归档/改名）。
        //
        // 列表页自己无法收到事件：它不持有 SSE 连接（连接由对话页 `start()`
        // 建立）。本 provider 用 `ensureConnected` 确保连接在，再转发变更流
        // ——详见 provider 文档。
        groupUpdates: ref.watch(groupUpdatesProvider),
        onOpenGroup: (group) => context.go(SpbRoutes.chat(group.id)),
        onGroupAction: ref.watch(groupActionProvider),
        // 结项快照的两个客户端能力（与桌面端同构，实现差异在下面的方法里）。
        onOpenSnapshotSite: _openSnapshotSite,
        onSaveSnapshot: _saveSnapshotFile,
        groupFileSummary: fileSummaries == null
            ? null
            : (groupId) => fileSummaries[groupId],
        agentNameOf: agentNames == null ? null : (id) => agentNames[id],
        onSearch: () {
          if (showWorkOverview) {
            context.push(SpbRoutes.search);
          } else {
            context.go(SpbRoutes.search);
          }
        },
        onOpenConfirmations: () => context.go(SpbRoutes.confirmations),
        pendingConfirmationCount: pendingSummary?.total ?? 0,
        pendingConfirmations: pendingSummary,
        pendingConfirmationsUnavailable:
            pending != null && pending.hasError && !pending.isLoading,
        onRefreshConfirmations: () =>
            ref.invalidate(pendingConfirmationsProvider),
        // 工作台（小程序 BFF）只有移动端接——它是为小程序/移动端做的投影层。
        onOpenWorks: () => context.push(SpbRoutes.works),
        // 习惯：两端都接（端点与页面都是共享的，见 `spb_features` 的 `HabitsPage`）。
        onOpenHabits: () => context.push(SpbRoutes.habits),
        // 记忆：与习惯并列（同属「对话的衍生视图」），两端都接。
        onOpenMemories: () => context.push(SpbRoutes.memories),
        // 全局设置：两端都接。
        //
        // 窄屏进 `≡` 菜单（`menu-group-list-settings`）、宽屏常驻图标
        // （`group-list-settings`）——由 `GroupListPage` 按宽度分档。用 `push`
        // 而不是 `go`：设置是整屏页，返回要回到列表原样（滚动位置不丢）。
        onOpenSettings: () => context.push(SpbRoutes.settings),
        // 对话列表缓存（issue #26 切片 A）。与桌面端同构，理由见桌面端 router 注释：
        // userId 必须走本地优先的 `cachedUserIdProvider`，否则断网时拿不到 userId、
        // 回落失效（而断网正是本功能要覆盖的场景）。
        cache: ref.watch(groupCacheStoreProvider),
        userId: ref.watch(cachedUserIdProvider).value,
        // 无归属入口（§6.7）：个人助手页（§11.24），独立整屏、进入后自动开麦。
        //
        // ## 为什么移动端需要它
        //
        // 此前 `/overlay` 与 `/quick-capture` 两条路由都注册了、页面与测试也在，
        // 但**没有任何导航调用点**——用户碰不到（桌面端靠 Alt+Space 与托盘，
        // 移动端没有快捷键也没有托盘）。移动端只能从列表页进入。
        //
        // 后来 `/quick-capture` 那条被彻底删除（无导航点且功能是它的子集），
        // 本入口就是**唯一**导航入口。
        //
        // 曾经指向 `/overlay`（带附件的快速输入窗）：本入口的语义是「跟助手
        // 对话」，而助手页自己就是整屏页，多绕一层悬浮窗只会让人以为没有这个
        // 页面。快速输入窗仍有入口（系统分享 / 快捷磁贴）。
        //
        // 用 `push` 而非 `go`：整屏临时页，`go` 会把它替进列表所在的分支栈，
        // 返回时列表的滚动位置会丢。
        onOpenAssistant: () => context.push(SpbRoutes.handsFree),
        // 不需要 userId：身份来自网关注入的 `X-User-ID`，请求体里没有 user_id。
        onCreateGroup: (title) => api.createGroup(title: title),
        // 新建入口用 FAB（＋）：桌面端靠 AppBar 图标，移动端靠拇指可达的 FAB。
        // 显式声明而不是让页面读平台（`flutter test` 的 defaultTargetPlatform
        // 恒为 android，桌面用例会跑错分支，见 `GroupListPage.createInFab` 文档）。
        createInFab: true,
      ),
      ref.watch(sessionRevisionProvider),
    );
  }
}

/// 跨 group 待确认收件箱（移动端，语义同桌面端 `_PendingConfirmationsPage`）。
class _PendingConfirmationsPage extends ConsumerStatefulWidget {
  const _PendingConfirmationsPage({this.confirmationId, this.groupId});

  final String? confirmationId;
  final String? groupId;

  @override
  ConsumerState<_PendingConfirmationsPage> createState() =>
      _PendingConfirmationsPageState();
}

class _PendingConfirmationsPageState
    extends ConsumerState<_PendingConfirmationsPage> {
  /// groupId → title 缓存（有界，[GroupTitleCache]，docs/memory-audit.md G3）。
  /// 与桌面端同构：预取只查缺的，淘汰只导致下次重新拉取。
  final _titles = GroupTitleCache();
  bool _initialFetch = true;

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(chatApiProvider);
    ref.listen(pendingConfirmationsProvider, (_, _) {});
    return PendingConfirmationsPage(
      initialConfirmationId: widget.confirmationId,
      groupId: widget.groupId,
      queryLimit: ChatApi.kConfirmationsRequestLimit,
      fetch: () async {
        final pending = _initialFetch
            ? ref.read(pendingConfirmationsProvider.future)
            : ref.refresh(pendingConfirmationsProvider.future);
        _initialFetch = false;
        final items = await pending;
        final ids = items
            .where(
              (item) =>
                  (widget.confirmationId == null ||
                      item.id == widget.confirmationId) &&
                  (widget.groupId == null || item.groupId == widget.groupId),
            )
            .map((item) => item.groupId)
            .toSet();
        await Future.wait(
          ids.where((id) => id.isNotEmpty && !_titles.contains(id)).map((
            id,
          ) async {
            try {
              final group = await api.getGroup(id);
              _titles.remember(id, group.title);
            } on SpbError catch (error) {
              SpbLog.debug('待确认卡片预取对话标题失败', {
                'group_id': id,
                'error': error.toString(),
              });
            }
          }),
        );
        return items;
      },
      groupTitleOf: (gid) => _titles.titleOf(gid),
      // 待确认事项属于**某一轮**：带锚点进去才能直接看到它上下文。
      onOpenGroup: (groupId, turnId) =>
          context.push(SpbRoutes.chat(groupId, turn: turnId)),
      onResolve: (c, action) async {
        await api.resolveConfirmation(c.groupId, c.id, action: action);
        if (mounted) ref.invalidate(pendingConfirmationsProvider);
      },
    );
  }
}

/// 搜索页（接线到注入的搜索实现）。
///
/// 点击命中项 `push` 而不是 `go`：搜索页要留在栈里，从对话返回时能回到
/// 搜索结果继续看下一条。用 `go` 会替换整个栈，返回直接跳回对话列表，
/// 用户得重新搜一次。
class _SearchPage extends ConsumerWidget {
  const _SearchPage({this.initialQuery = ''});

  final String initialQuery;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SearchPage(
      search: ref.watch(searchChatProvider),
      initialQuery: initialQuery,
      onOpenHit: (hit) => context.push(
        // 带上 turn 锚点：命中的就是**某一轮**，跳到会话内那一轮而不是只切会话。
        SpbRoutes.chat(hit.groupId, turn: hit.turnId),
      ),
    );
  }
}

/// 我的最近轮次（移动端，语义同桌面端 `_MyTurnsPage`）。
class _MyTurnsPage extends ConsumerWidget {
  const _MyTurnsPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(chatApiProvider);
    return MyTurnsPage(
      // 透传页面上的筛选条件（days/source/status/groupId → 服务端 query）。
      fetch: ({days, status, source, groupId}) => api.listMyTurns(
        days: days,
        status: status,
        source: source,
        groupId: groupId,
      ),
      // 关键词搜索（issue #18）。与 fetch 分开注入：两个端点的参数集不相交，
      // 合并会让「搜索时也把筛选条件发下去」变成容易顺手写出的 bug，而服务端
      // 会静默忽略它们。
      search: (query) => api.searchMyTurns(query: query),
      // 点击一行 → 弹轮次详情（issue #19）。
      //
      // 不再只是 `context.go(chat(groupId))`：那样只能跳到对话列表，
      // 用户看不到「这一轮到底发生了什么」。turnId 现在会传进来，
      // 故可以直接拉详情。
      onOpenTurn: (groupId, turnId) =>
          _showTurnDetail(context, ref, groupId, turnId),
    );
  }

  /// 弹「轮次详情」底部弹层。
  ///
  /// ## 为什么用 `showModalBottomSheet`（与 AGENTS.md §6.10 的两端载体差异一致）
  ///
  /// 移动端小屏放不下桌面端那种常驻/大尺寸对话框，底部弹层是既有载体选择
  /// （`_openDeliverables` / `_openSettings` 等同款）。桌面端用 `showDialog`。
  ///
  /// ## 为什么只接 `onDownload`
  ///
  /// 移动端注入 `NoopDesktopCapabilities`，`openFile` / `revealPath` 恒 false。
  /// 接上会让用户点「打开」得到「无法打开文件」——比不展示该项更困惑（面板在
  /// 回调为 null 时不渲染对应菜单项）。与 `_openDeliverables` 的既有取舍一致。
  Future<void> _showTurnDetail(
    BuildContext context,
    WidgetRef ref,
    String groupId,
    String turnId,
  ) async {
    final loader = ref.read(loadTurnDetailProvider);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.85,
        child: TurnDetailSheet(
          groupId: groupId,
          turnId: turnId,
          load: loader.call,
          // 不注入文件回调：下载 / 打开 / 预览的实现是 `_ChatPageState` 的
          // 私有方法（`_ensureAgentFileLocal` 等），从本页取不到；把它们提成
          // provider 属独立重构，不在本 issue 范围。未注入时 `AgentFileCard`
          // 只渲染文件信息、不渲染菜单项（其既有约定）。
        ),
      ),
    );
  }
}

/// 习惯管理页。
///
/// 与桌面端 `_HabitsPage` 逐字同构（除导航：移动端 `context.go` 到对话是同级
/// 推进，返回键回习惯页；桌面端两栏布局下同一动作会替换右栏内容）。
class _HabitsPage extends ConsumerStatefulWidget {
  const _HabitsPage();

  @override
  ConsumerState<_HabitsPage> createState() => _HabitsPageState();
}

class _HabitsPageState extends ConsumerState<_HabitsPage> {
  /// groupId → title 缓存（`/api/habits/runs` 只给 id）。
  /// 有界（[GroupTitleCache]，docs/memory-audit.md G3）。
  final _titles = GroupTitleCache();

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(habitApiProvider);
    return HabitsPage(
      loadHabits: () => api.listHabits(),
      loadRuns: (filter) async {
        // 服务端 `GET /api/habits/runs?days=&trigger_reason=` 直接筛选，
        // 且响应带 `daily_budget`（今日已用/上限）。
        final result = await api.listAllRunsWithBudget(
          days: filter.days,
          triggerReason: filter.reason?.wire,
        );
        final runs = result.items;
        // 预取涉及的 group 标题（缺失则静默）。
        await Future.wait(
          runs.map((r) async {
            final gid = r.deliveryGroupId ?? r.originGroupId;
            if (gid.isEmpty || _titles.contains(gid)) return;
            try {
              final g = await ref.read(chatApiProvider).getGroup(gid);
              _titles.remember(gid, g.title);
            } on Object catch (e) {
              // 标题查不到不该让整个列表失败（展示「未知对话」）。
              SpbLog.debug('运行记录预取对话标题失败', {
                'group_id': gid,
                'error': e.toString(),
              });
            }
          }),
        );
        return result;
      },
      groupTitleOf: (gid) => _titles.titleOf(gid),
      onTrigger: (h) => api.triggerHabit(h.id),
      onPause: (h) => api.pauseHabit(h.id),
      onResume: (h) async => api.resumeHabit(h.id),
      onArchive: (h) => api.archiveHabit(h.id),
      onCreate: (draft) async {
        final r = await api.createHabit(
          topicKey: draft.topicKey,
          acceptanceLevel: draft.acceptanceLevel,
          triggerConfig: draft.triggerConfig,
        );
        return r.patternId;
      },
      // 习惯执行产生的对话就是普通对话，直接跳过去（带 turn 锚点：用户点的
      // 是「那一次执行」，落到那一轮而非对话末尾）。
      onOpenTurn: (groupId, turnId) =>
          context.go(SpbRoutes.chat(groupId, turn: turnId)),
      // 编辑 + 按规则查记录：与桌面端逐字同构。
      onEdit: (h, patch) => api.patchHabit(
        h.id,
        topicKey: patch.topicKey,
        acceptanceLevel: patch.acceptanceLevel,
        triggerConfig: patch.triggerConfig,
        preferredAgentId: patch.preferredAgentId,
      ),
      loadHabitRuns: (patternId) => api.listHabitRuns(patternId),
      // 建议收件箱 + 洞察摘要：与桌面端逐字同构（同一套端点与同一页面）。
      loadSuggestions: (filter) => api.listSuggestions(filter: filter),
      resolveSuggestion: (s, action, {snooze}) => api
          .resolveSuggestion(
            s.id,
            action: action,
            snoozeUntil: snooze?.until(DateTime.now()),
          )
          .then((_) {}),
      unresolveSuggestion: api.unresolveSuggestion,
      loadInsights: (days) => api.habitInsights(days: days),
    );
  }
}

/// 用户记忆页。
///
/// 与 [HabitsPage] 同一装配取向：页面只收回调，HTTP 与错误翻译在这里完成。
/// 来源对话标题按需预取（`/api/memories` 只给 `sourceGroupId`），查不到就静默
/// 退化成显示 id——标题只是辅助信息，不该让整页失败。
class _MemoriesPage extends ConsumerStatefulWidget {
  const _MemoriesPage();

  @override
  ConsumerState<_MemoriesPage> createState() => _MemoriesPageState();
}

class _MemoriesPageState extends ConsumerState<_MemoriesPage> {
  /// groupId → title 缓存（有界，[GroupTitleCache]，docs/memory-audit.md G3）。
  final _titles = GroupTitleCache();

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(memoryApiProvider);
    return MemoryPage(
      loadMemories:
          (status, {int limit = kMemoryPageSize, int offset = 0}) async {
            final items = await api.listMemories(
              status: status,
              limit: limit,
              offset: offset,
            );
            await Future.wait(
              items.map((m) async {
                final gid = m.sourceGroupId;
                if (gid == null || gid.isEmpty || _titles.contains(gid)) return;
                try {
                  final g = await ref.read(chatApiProvider).getGroup(gid);
                  _titles.remember(gid, g.title);
                } on Object catch (e) {
                  // 标题查不到不该让列表失败（展示 id 即可）。
                  SpbLog.debug('记忆来源对话标题预取失败', {
                    'group_id': gid,
                    'error': e.toString(),
                  });
                }
              }),
            );
            return items;
          },
      updateMemory: (id, {content, category, status}) => api.updateMemory(
        id,
        content: content,
        category: category,
        status: status,
      ),
      archiveMemory: api.archiveMemory,
      // 记忆的来源就是普通对话：`go` 到那一轮会让返回栈直接回到列表
      // （与习惯执行记录的 `onOpenTurn` 同一取向）。
      onOpenGroup: (gid) => context.go(SpbRoutes.chat(gid)),
      groupTitleOf: (gid) => _titles.titleOf(gid),
    );
  }
}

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
class _SettingsTab extends ConsumerWidget {
  const _SettingsTab({this.initialTab = SettingsTab.general, this.caseRef});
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
      // 而 `UserPreferencesCard` 的 State 一直存活，**用户已填的草稿不丢**。
      // 理由详见 `preferenceAgentOptionsProvider` 的文档。
      preferenceAgentOptions:
          ref.watch(preferenceAgentOptionsProvider).value ?? const [],
      preferenceFallbackDisplayName:
          ref.watch(currentUserProvider).value?.displayNameFallback ?? '',
      onOpenMyTurns: () => context.go(SpbRoutes.myTurns),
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
      // `_openAccountSecurityPage` 与 `SpbEnv.accountSecurityUrl` 的文档。
      onOpenAccountSecurity: _openAccountSecurityPage,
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

/// 解析设置页路由的 `?tab=` 参数（与桌面端同一语义）。
///
/// 只有 `tab=sync` 有意义；未知值一律回「通用」。
SettingsTab _settingsTabFromQuery(GoRouterState state) =>
    state.uri.queryParameters['tab'] == 'sync'
    ? SettingsTab.sync
    : SettingsTab.general;

/// 对话时间线。
class _ChatPage extends ConsumerStatefulWidget {
  const _ChatPage({required this.groupId, this.anchorTurnId});

  final String groupId;

  /// 深链锚点（`?turn=<turnId>`）：由路由参数取来，透传给对话页落位。
  /// 空 = 没有锚点（普通进入）。
  final String? anchorTurnId;

  @override
  ConsumerState<_ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<_ChatPage> {
  /// 已解析的 userId。为 null 表示 `GET /api/auth/me` 尚未返回。
  ///
  /// ## 为什么必须显式持有它（issue #2）
  ///
  /// 控制器 provider 是 `family`，构造它需要**真实的** userId。若在 userId 未就绪
  /// 时就构造，会得到连 `/users//chat/stream` 的控制器，且后续 provider 重建出
  /// 正确实例时，旧实例的 `start()` 已经跑过——新实例永远不被 start。
  /// 故 build 在 userId 就绪前只渲染加载态。
  String? _userId;

  /// 聚焦前就持有控制器，避免首帧 build 建立 watch 前被 autoDispose 释放。
  /// Widget 卸载时由 Riverpod 关闭；切换用户时显式关闭旧订阅。
  ProviderSubscription<ChatStreamController>? _controllerSubscription;

  /// 本对话「接下来由谁回答」的**本地选择**（`null` = 未覆盖，沿用服务端绑定）。
  ///
  /// 两个写入点（语义完全一致，都是本地值）：
  /// - AppBar 的 [AgentSwitcher]（`selectAgent` 回调）；
  /// - 建议卡上的 `agent_id` 标注（follow_up 卡片「先切人再追加」）。
  ///
  /// 读取点：发送时经 [ConversationPage.onSend] 作为 `agent_id` 透传，服务端
  /// 在入队事务里据此 `ReplaceBinding`（归档旧 owner 绑定 + 写新绑定）。
  ///
  /// ## 为什么是**持久**的（对齐 webapp）
  ///
  /// webapp 的选择是 `agentByGroup[groupId]`，选完一直生效到用户改选或重新
  /// 加载页面（`BOOTSTRAP` 用 `group.active_session` 覆盖回服务端绑定）。
  /// 本状态与之对齐：**发送成功后不清**——清了就等于「每条消息都要重新选一次
  /// Agent」，而 AppBar 上明明写着当前是谁。
  ///
  /// ## 选择存在**应用级** store 里，不是本 State 的字段
  ///
  /// 语义是「**这个对话**接下来由谁回答」，生命周期与对话绑定而不是与某次
  /// 页面实例绑定：选完返回列表再进来，AppBar 仍应写用户选的那个（含
  /// 「自动路由」），下一条消息也仍按同一模式发出。webapp 的
  /// `agentByGroup[groupId]` 就是应用级 map，本处与之对齐。
  ///
  /// 曾把选择放在 State 字段里，代价是**返回即丢**：重进对话回落成服务端
  /// 绑定值 → 界面显示某个具体 agent（不是用户选的），且发送时带 `manual`
  /// ——用户选的「自动」被静默改成「手动指定某人」。故这里只读 store，
  /// 键是 `widget.groupId`（换对话天然不串味，无需在 [didUpdateWidget] 清）。
  AgentChoice? get _localChoice =>
      ref.read(agentChoiceStoreProvider).choiceFor(widget.groupId);

  /// 「本对话当前由谁回答」的**有效**值：
  ///
  /// - 显式选过「自动」→ null（走 `routing.mode=auto`，不带 `agent_id`）；
  /// - 显式选过某个 agent → 该 id；
  /// - 没选过 → 服务端绑定 `activeSession.agentId`（兜底，不是权威）。
  ///
  /// AppBar 标签、菜单勾选、发送的 `agent_id`、「同 Agent 开新会话」都用它
  /// ——四者必须同源，否则会出现「标签写着 A，发出去的是自动路由」这类
  /// 自相矛盾。
  String? get _effectiveAgentId {
    final choice = _localChoice;
    if (choice is AgentChoiceAgent) return choice.agentId;
    if (choice is AgentChoiceAuto) return null;
    return _group?.activeSession?.agentId;
  }

  /// 是否正在解析 userId（防重复请求）。
  bool _resolvingUser = false;

  /// 「解析/聚焦期间又被请求了一次」的标志（见 [_resolveUserAndFocus]）。
  bool _resolveAgain = false;

  /// 已聚焦的 `userId:groupId`。去重键必须含 userId：只用 groupId 时，
  /// userId 从「未就绪」变为「已就绪」不会改变键，于是新 userId 的控制器
  /// 永不被 start（issue #2 的时序）。
  String? _focused;

  /// 已建立 SSE 连接的 userId。
  ///
  /// ## 为什么需要它（切 group 不重连）
  ///
  /// SSE 是 **user 级订阅**：同一 userId 下换 group 只需换聚焦目标，连接本身
  /// 应复用。而 `SseClient.connect()` 会把 `_lastEventId` 置 null（游标清零），
  /// 于是「切对话就重连」会**丢掉续接能力**——断线重连时无法带 cursor 回放，
  /// 只能整段重拉。
  ///
  /// 故：首次聚焦该 userId 用 `start()`（建连），此后用 `switchGroup()`
  /// （只清缓冲 + 重新回填，不重连）。
  String? _connectedUserId;

  /// controller.activities 的订阅（与桌面端同取向）。
  ///
  /// 移动端此前只订阅 `items`（未订阅 gate 决策），活动指示是它接入的
  /// 第二条独立流。
  StreamSubscription<Map<String, TurnActivitySnapshot>>? _activitiesSub;

  /// controller.contextUsage 的订阅（与 activities 平行，见领域层说明）。
  StreamSubscription<ContextUsage?>? _contextUsageSub;

  /// 当前对话的权威 ChatGroup（设置弹层的目标文本与开关的真源）。
  ///
  /// 移动端没有侧边栏，故设置入口是 AppBar 的一个按钮 → 底部弹层。真源与桌面端
  /// 一致：`GET /chat/groups/:id`，写操作成功后用其响应覆盖。
  ChatGroup? _group;

  /// 设置写操作是否在途（面板用它禁用全部控件，防并发提交把 CAS 打成 409）。
  bool _settingsBusy = false;

  /// agent 切换是否在途。
  ///
  /// 切换会归档旧绑定 + 写新绑定，是**非幂等**的（并发切换会把绑定顺序打乱，
  /// 最后落库的未必是用户最后选的那个）。故在途时禁用入口。
  bool _switchingAgent = false;

  /// 已发过 group 拉取（防重复请求）。
  bool _loadingGroup = false;

  /// 「拉取期间又被请求了一次」的标志（见 [_loadGroup]）。
  ///
  /// 与 [_resolveAgain] 同一取向：在途时**不能**直接丢弃后来的请求。
  bool _groupReloadAgain = false;

  /// 最近一次归约出的执行中活动快照（按 turnId 索引）。
  ///
  /// 存 State 而非在 build 里读 `controller.activitiesSnapshot`：后者是同步
  /// getter，建立不了依赖，事件到达时不会触发重建。
  Map<String, TurnActivitySnapshot> _activities = const {};

  /// 最近一次归约出的上下文用量快照（同上）。
  ///
  /// 为 null 表示尚无可用用量数据（服务端未发射或载荷无法解析），
  /// 页面据此隐藏用量区。
  ContextUsage? _contextUsage;

  /// controller.usageSummary 的订阅（group 级 token 消耗合计）。
  ///
  /// 与 [_contextUsageSub] 平行，但**是两个量**：本流是「这个对话总共烧了
  /// 多少 token」（账单），contextUsage 是「当前占多少上下文窗口」（水位）。
  StreamSubscription<GroupUsageSummary?>? _usageSummarySub;

  /// 最近一次 group 用量合计（`usage-summary` 基线 + `token_usage` 增量）。
  ///
  /// 为 null 表示尚无数据（未拉取 / 拉取失败 / 该 group 无记录），
  /// 页面据此隐藏消耗区——不用 0 伪造「消耗为 0」。
  GroupUsageSummary? _usageSummary;

  /// controller.executionStatus 的订阅（queue_state / retry_scheduled）。
  StreamSubscription<ExecutionStatus?>? _executionStatusSub;

  /// 最近一次归约出的等待/重试状态；null 表示当前无等待。
  ExecutionStatus? _executionStatus;

  /// controller.dispatchProgress 的订阅（`dispatch_stage`，issue #114）。
  ///
  /// 首 token **之前**的等待：分类归属 / 匹配 Agent / 入队。与
  /// [ExecutionStatus]（建 turn 之后）不重叠，故两条流各自一份状态。
  StreamSubscription<DispatchStageProgress?>? _dispatchProgressSub;

  /// 最近一次分发进度；null 表示没有在飞的分发。
  DispatchStageProgress? _dispatchProgress;

  /// controller.ttsStatus 的订阅（tts_started / tts_completed / tts_failed）。
  StreamSubscription<TtsStatus?>? _ttsStatusSub;

  /// controller.staleTurnIds 的订阅（超时兜底：长时间无进展的 turn）。
  ///
  /// 判据（「距最后一次事件」）与计时都在控制器里：它看得见 `turn_activity`
  /// 这类**不进 items** 的续期信号。本页只消费结果，不自建计时。
  StreamSubscription<Set<String>>? _staleTurnIdsSub;

  /// 最近一次超时集合（同上，存在 State 里才能触发重建）。
  Set<String> _staleTurnIds = const {};

  /// controller.goalUpdates 的订阅（goal_updated）。
  ///
  /// 事件携带与 `GET /goals/current` 同构的完整快照，故直接套进 _group
  /// 即可，无需再发一次 HTTP（见 GoalUpdate 类文档）。
  StreamSubscription<GoalUpdate>? _goalUpdatesSub;

  /// controller.groupUpdates 的订阅（本页只关心 metadata 变更）。
  ///
  /// ## 为什么对话页也要订阅（列表页已经在用了）
  ///
  /// `group_metadata_updated` 是 Goal Gate **后台**自动停用时的唯一通知：
  /// 服务端改了 `chat_groups.metadata`（`markGoalGateCompleted` 写
  /// `gate["enabled"] = false`），但没有任何 HTTP 响应回到客户端。
  /// 不消费它，设置面板会继续显示「自动实现目标：开」——事实性错误。
  ///
  /// 列表页虽也收到该事件，但 `GroupListPage._onGroupUpdate` 对
  /// `GroupUpdateOp.metadata` 是**刻意忽略**的（它只渲染标题与状态，
  /// metadata 的开关在对话页/设置面板编辑）。故本页必须自己订阅。
  StreamSubscription<GroupUpdate>? _groupUpdatesSub;

  /// 最近一次归约出的播报状态；null 表示本群未开语音/尚无事件。
  TtsStatus? _ttsStatus;

  /// controller.items 的订阅（交付物弹层的刷新令牌用）。
  ///
  /// ## 为什么要订阅（本页此前只订阅独立流）
  ///
  /// 交付物弹层的内容由 UFS 取数，与时间线无关；但 agent 新产出文件时
  /// **时间线不会自己刷新**——`agent.file.*` 事件只改变归约结果。若不监听
  /// `items`，用户必须手动点刷新才能看到刚产出的文件。
  StreamSubscription<List<ConversationItem>>? _itemsSub;

  /// 最近一次归约出的对话项（供交付物弹层的刷新令牌与后续待办弹层复用）。
  List<ConversationItem> _items = const [];

  /// 交付物弹层的刷新令牌：出现新的 agent 文件时自增。
  ///
  /// 面板按令牌值变化重拉，而不是比较取数闭包的函数身份（后者每次 build
  /// 都是新闭包，会变成每次 rebuild 都重拉）。见 `GroupDeliverablesPanel`
  /// 的「刷新模型」类文档。
  int _deliverablesReloadToken = 0;

  /// 「见过的文件 id」基线，用于判断新文件（与桌面端同取向）。
  final _seenFileItemIds = <String>{};

  /// 上次见过的确认卡身份集合：用于判定「待确认集合是否变了」。
  ///
  /// 元素形如 `'<confirmation_id>:<resolved>'`——把 `resolved` 也编进身份，
  /// 因为「一张卡被解决」同样是待确认集合的变化（角标要减 1）。
  ///
  /// ## 为什么是可空（null 表示「从未同步」）而不是空集合
  ///
  /// 用 `isEmpty` 判定首次同步有个错：**一个本来就没有确认卡的对话**，
  /// 首次同步后集合仍是空的，于是第二张卡真的到来时也会被当成「首次」而跳过
  /// 刷新。null 把「没同步过」与「同步过且为空」区分开。
  Set<String>? _seenConfirmationIds;

  /// 正在提交作答的确认卡行 id（与桌面端同名集合，两端共享 busy 语义）。
  ///
  /// ## 为什么按卡行 id 去重
  ///
  /// 同一张卡可能在两处可点（时间线内联渲染 + 待办弹层）。若只靠按钮自身
  /// 禁用，两处的 busy 状态互不相知，用户可以在弹层点一下、又回时间线再点
  /// 一下。集合按 `confirmationId`（**卡行 id，不是事件 id**，见
  /// `ConfirmationItem` 的类文档）去重。
  final _resolvingConfirmations = <String>{};

  /// 本对话时间线里已出现的 agent 文件数（去重后），供 AppBar 徽标。
  ///
  /// 与 `_seenFileItemIds` 不同：后者是「刷新令牌的基线」，切对话时会清空；
  /// 本值直接反映 `_items`，切对话后由 `_onItemsChanged` 重新填入。
  int get _agentFileCount => _items
      .whereType<AgentFileItem>()
      .where((f) => !f.isDeleted)
      .map((f) => f.ufsFileId ?? f.relativePath)
      .where((id) => id.isNotEmpty)
      .toSet()
      .length;

  /// 本对话待处理的确认卡数（供 AppBar 徽标）。
  ///
  /// 用 [ConfirmationItem.canResolve] 而非 `!resolved`：前者额外要求
  /// `confirmationId` 与 `groupId` 齐备。只统计能真正提交的卡——否则用户点开
  /// 弹层会看到一张按钮点不动、也没解释的卡（异常载荷的卡）。
  int get _pendingConfirmationCount =>
      _items.whereType<ConfirmationItem>().where((c) => c.canResolve).length;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resolveUserAndFocus();
      _loadGroup();
    });
  }

  @override
  void dispose() {
    _itemsSub?.cancel();
    _activitiesSub?.cancel();
    _contextUsageSub?.cancel();
    _usageSummarySub?.cancel();
    _executionStatusSub?.cancel();
    _dispatchProgressSub?.cancel();
    _ttsStatusSub?.cancel();
    _staleTurnIdsSub?.cancel();
    _goalUpdatesSub?.cancel();
    _groupUpdatesSub?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(_ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.groupId != widget.groupId) {
      // 先置空再拉：State 被 Flutter 复用，不置空会让新对话的设置弹层
      // 短暂显示上一个对话的目标与开关。
      _group = null;
      // 本地 agent 选择**不用**在这里清：它存在应用级 store 里、以 groupId
      // 为键（见 [_localChoice]），换对话天然不串味；带进新对话的只会是**该
      // 对话自己**的历史选择，那正是我们要的（webapp 的 `agentByGroup` 同一
      // 语义）。
      _resolveUserAndFocus();
      _loadGroup();
    }
  }

  /// 清空上下文：归档旧绑定、写一条新绑定（AI 从此不记得之前的对话内容）。
  ///
  /// 与 webapp 输入栏的同名按钮（`startNewConversation`）同一动作，也是本页
  /// **唯一**调 `POST /chat/groups/:gid/sessions/switch` 的地方。
  ///
  /// ## 为什么只有它需要服务端调用
  ///
  /// 换 agent 不需要（选中的 agent 随下一条消息的 `agent_id` 发出，服务端在
  /// 入队事务里重绑，见 [_localChoice]）。而「清空上下文」要求**现在**就
  /// 划出分界线——它没有「下一条消息」可以搭载，故必须显式调端点。
  ///
  /// ## 成功后做什么
  ///
  /// 1. **重拉 group**：服务端刚换了 binding（`activeSession` 变了），本地
  ///    `_group` 已过期；
  /// 2. 弹一句「已清空上下文」。
  ///
  /// 确认框在 `MessageComposer`（拥有按钮的那个组件），不在这里：它是 UI 决策，
  /// 放在两个 router 里就变成两份实现。也不清本地 agent 选择——清空上下文
  /// 保留当前 agent，这是它与「换 agent」的唯一区别。
  ///
  /// ## 有意**不**刷新时间线
  ///
  /// 历史消息属于这个 group，归档 binding 不改变它们（服务端不动
  /// `chat_events`）；SSE 是 user 级订阅，也不因它而重连。故重拉时间线只会
  /// 让列表闪一下、把用户正在读的位置打乱，没有任何新信息。
  ///
  /// 失败弹 SnackBar：这是用户主动发起的动作，静默失败会让用户以为已经清空了，
  /// 接着发消息却发现模型还记得上一段。
  Future<void> _startNewSession() async {
    if (_switchingAgent) return;
    final agentId = _effectiveAgentId ?? '';
    if (agentId.isEmpty) return;
    setState(() => _switchingAgent = true);
    try {
      await ref
          .read(agentsApiProvider)
          .switchGroupAgent(
            widget.groupId,
            agentId: agentId,
            forceNewSession: true,
          );
      if (!mounted) return;
      await _loadGroup();
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('已清空上下文')));
      }
    } on SpbError catch (e) {
      SpbLog.warn('清空上下文失败', {
        'groupId': widget.groupId,
        'agentId': agentId,
        'error': e.toString(),
      });
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(_describeNewSessionError(e))));
      }
      // 不 rethrow：调用方是 UI 回调（结果无人消费），
      // 上抛只会变成未捕获的异步异常（§6.24）。错误已经提示过了。
    } finally {
      if (mounted) setState(() => _switchingAgent = false);
    }
  }

  /// 把「清空上下文」的失败翻成用户能看懂的一句话。
  ///
  /// `HttpError.message` 恒为 `"HTTP 400"`，服务端文案在 `body` 里
  /// （见 `AgentsApi._unwrap`），故必须从 body 提取。
  static String _describeNewSessionError(SpbError e) {
    if (e is HttpError) {
      final body = e.body ?? '';
      // 404 = agent 已被删除（列表可能是在它删除前拉的）。
      if (e.isNotFound) return '这个 Agent 已不存在，请重新打开列表选择';
      if (body.contains('agentId')) return '清空上下文失败：Agent 参数无效';
      if (e.statusCode == 401) return '登录已过期，请重新登录';
      return '清空上下文失败（HTTP ${e.statusCode}）';
    }
    if (e is NetworkError) return '网络连接失败，请检查网络后重试';
    return e.message;
  }

  /// 拉取当前 group 的权威状态（设置弹层的初始值 + AppBar 的 agent 标签）。
  ///
  /// 失败只记日志、不阻断对话页：设置入口仍可点开，显示的是「未配置」形态。
  ///
  /// ## 为什么是 `do/while` 重跑而不是「在途时直接 return」
  ///
  /// 本方法被 `initState`、`didUpdateWidget`、切换 agent 多处调用。若在途时
  /// 直接丢弃后来的请求，「切换 agent 后重拉」会在页面刚挂载（首拉还在途）
  /// 时被**静默跳过**——AppBar 的标签停在旧 agent，没有错误、没有日志，用户
  /// 只看到「切了但没变」。与 [_resolveUserAndFocus] 同一取向。
  Future<void> _loadGroup() async {
    if (!mounted) return;
    if (_loadingGroup) {
      _groupReloadAgain = true;
      return;
    }
    _loadingGroup = true;
    try {
      do {
        _groupReloadAgain = false;
        if (!mounted) return;
        final group = await ref.read(chatApiProvider).getGroup(widget.groupId);
        if (!mounted) return;
        setState(() => _group = group);
      } while (_groupReloadAgain && mounted);
    } on SpbError catch (e) {
      SpbLog.warn('读取对话设置失败', {
        'groupId': widget.groupId,
        'error': e.toString(),
      });
    } finally {
      _loadingGroup = false;
    }
  }

  /// 打开交付物底部弹层（按对话浏览本次产出）。
  ///
  /// ## 为什么用 `showModalBottomSheet` 而不是新路由
  ///
  /// 与 [_openSettings] / [_openGoalTasks] 同一理由：新路由会得到另一个
  /// `_ChatPage` 实例（State 不共享），刷新令牌与 `_group` 都不一致。
  /// 弹层共享同一份 State。
  ///
  /// ## 为什么只接下载，不接打开 / 定位
  ///
  /// 移动端注入的是 `NoopDesktopCapabilities`（见 providers.dart），
  /// `openFile` / `revealPath` 恒返回 false。若接上，用户点「打开」会得到
  /// 「无法打开文件」——比一开始就不展示该项更让人困惑。面板在 `onOpen` /
  /// `onReveal` 为 null 时不渲染对应菜单项，故这里只传 `onDownload`，退化为
  /// 「只读浏览 + 下载」（与 `_downloadAgentFile` 的既有取舍一致）。
  ///
  /// 同理不传 `resolveLocalPath`：它查的是**同步目录**索引，而本弹层回答的是
  /// 「这个对话产出了什么」（远端），两者用途不同。
  ///
  /// ## 但预览要接（2026-11）
  ///
  /// 预览不属于上段的「桌面能力」：它是**应用内渲染**（text / image）或
  /// 跳系统浏览器（external），移动端完全能做——而移动端原本在这里只有
  /// 下载，看一眼产出得先落盘再去文件管理器找。现与时间线卡片共用同一个
  /// 预览页与同一套能力（`_agentFilePreviewCallbacks`）。
  Future<void> _openDeliverables() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.8,
          child: GroupDeliverablesPanel(
            // groupId 变化时面板自行清空本地路径并重拉（见其类文档）。
            groupId: widget.groupId,
            // 弹层自带拖拽条，面板标题会与它重复；只保留工具条（刷新 + 计数）。
            title: '',
            loadFiles: () => Future.microtask(
              () =>
                  ref.refresh(groupDeliverablesProvider(widget.groupId).future),
            ),
            onDownload: (file) => ref.read(downloadDeliverableProvider)(file),
            // 应用内预览（与时间线卡片同一套能力）：交付物弹层以前只能
            // 「下载 / 跳系统程序」，而移动端只有下载——看一眼产出得先落盘
            // 再去找。这里接上与时间线同一个预览页。
            onPreview: _agentFilePreviewCallbacks(),
            // SSE 推送新文件时 bump（见 _onItemsChanged）。
            reloadToken: _deliverablesReloadToken,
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
  /// `_ChatPage` 实例（State 不共享），`_resolvingConfirmations` 的 busy 态
  /// 与时间线内联卡就不一致了。
  Future<void> _openTodos() async {
    final tick = ValueNotifier<int>(0);
    _todosTick = tick;
    try {
      await showModalBottomSheet<void>(
        context: context,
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
              turns: groupItemsByTurn(_items),
              onResolveConfirmation: _resolveConfirmation,
              resolvingIds: _resolvingConfirmations,
              // 切 group 时清空折叠状态（旧对话的展开位置对新对话无意义）。
              reloadKey: widget.groupId,
              // 弹层自带拖拽条，不再重复面板标题。
              showHeader: false,
              // 「工作区待处理」分区：数据来自页面 provider（弹层是独立 route，
              // 靠 `_todosTick` 哨兵跟随刷新，见 [_bumpOpenSheets]）。
              syncSection: _syncTodoSection(groupItemsByTurn(_items)),
            ),
          ),
        ),
      );
    } finally {
      // 关掉后摘掉哨兵：否则事件会持续 bump 一个无人监听的 notifier，
      // 而 dispose 之后的写入会抛。
      _todosTick = null;
      tick.dispose();
    }
  }

  /// 「工作区待处理」分区（待办弹层顶部，与确认卡分区并列）。
  ///
  /// 与桌面端同构（见 `_ChatPage` 在桌面端的同名方法）：groupsync 未启用时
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
  Widget? _syncTodoSection(List<TurnGroup> turns) {
    final state =
        ref.read(groupSyncTodoProvider(widget.groupId)).value ??
        const SyncTodoFeedState(loading: true);
    if (!state.enabled) return null;
    if (state.items.isEmpty && state.error == null) return null;
    return WorkspaceSyncTodoSection(
      items: state.items,
      enabled: state.enabled,
      loading: state.loading,
      error: state.error,
      onRetry: () =>
          ref.read(groupSyncTodoFeedProvider(widget.groupId)).refresh(),
      // 复用调用方已算好的 turns（不重复分组）。
      turnLabels: {
        for (final t in turns)
          if (t.turnId.isNotEmpty && t.userInput.isNotEmpty)
            t.turnId: t.userInput,
      },
      resolve: (review, action) => ref
          .read(chatApiProvider)
          .resolveWorkspaceSyncReview(
            groupId: widget.groupId,
            reviewId: review.id,
            revision: review.revision,
            action: action,
          ),
    );
  }

  /// 提交确认卡作答。
  ///
  /// ## 动作文案 → 服务端 action
  ///
  /// 真实路径：`POST /api/chat/groups/:group_id/confirmations/:id/resolve`。
  /// 服务端把 `action` 写进 `resolved_action`，`status` 固定为 `resolved`
  /// （受 CHECK 约束：pending|resolved|expired|cancelled）。故必须传**动作**
  /// 而非状态词，映射见 [_optionToAction]。
  ///
  /// ## 成功与失败都解锁
  ///
  /// 失败时应允许重试（不重抛、不弹错误打断阅读，与内联路径的既有行为
  /// 一致）。服务端 CAS 保证重复请求无数据错误。
  void _resolveConfirmation(
    String groupId,
    String confirmationId,
    String option,
  ) {
    if (_resolvingConfirmations.contains(confirmationId)) return;
    setState(() => _resolvingConfirmations.add(confirmationId));
    // 转一次：待办弹层里的 busy 态是**唯一**的“我点上了”反馈，而弹层不会
    // 跟着页面 setState 重建（见 [_todosTick]）。
    _bumpOpenSheets();
    ref
        .read(chatApiProvider)
        .resolveConfirmation(
          groupId,
          confirmationId,
          action: _optionToAction(option),
        )
        .whenComplete(() {
          if (mounted) {
            setState(() => _resolvingConfirmations.remove(confirmationId));
            _bumpOpenSheets();
          }
        })
        .catchError((Object e) {
          debugPrint('确认提交失败: $e');
        });
  }

  /// 打开设置底部弹层。
  ///
  /// ## 为什么用 `showModalBottomSheet` 而不是新路由
  ///
  /// 设置弹层需要读写 `_group` / `_settingsBusy` 这两个 State，而新路由会得到
  /// 另一个 `_ChatPage` 实例（State 不共享），写成功后回写的是那个实例的
  /// `_group`——关掉弹层回到对话页又变回旧值。用弹层共享同一份 State，
  /// 也让「保存中」的 busy 态自然覆盖整个面板。
  Future<void> _openSettings() async {
    final group = _group;
    if (group == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        // 弹层需要跟随外层 setState 重建（写成功后 _group 换了新对象），
        // 故用 StatefulBuilder + 每次 build 重新读 _group。
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.8,
            // 设置与「执行计划」共用同一弹层（而不是新加第 7 个 AppBar 入口——
            // AppBar 已有 6 个，再加会挤压标题，见 AGENTS.md §6.10）。
            //
            // 两块各自可滚（都是 ListView），故用 Column + Expanded 给它们
            // 有界高度：弹层总高固定，两块按 3:2 分。
            child: Column(
              children: [
                Expanded(
                  flex: 3,
                  child: GroupSettingsPanel(
                    group: _group ?? group,
                    busy: _settingsBusy,
                    // 弹层自带拖拽条，不再重复面板标题。
                    showHeader: false,
                    onSaveGoal: (text) => _runSetting(
                      () => ref
                          .read(groupSettingsUseCaseProvider)
                          .saveGoal(widget.groupId, text),
                      onChanged: setSheetState,
                    ),
                    onToggleGoalGate: (enabled) => _runSetting(
                      () => ref
                          .read(groupSettingsUseCaseProvider)
                          .toggleGoalGate(widget.groupId, enabled),
                      onChanged: setSheetState,
                    ),
                    onSaveMaxAutoTurns: (turns) => _runSetting(
                      () => ref
                          .read(groupSettingsUseCaseProvider)
                          .saveMaxAutoTurns(widget.groupId, turns),
                      onChanged: setSheetState,
                    ),
                    // 群级 follow-up-suggest / habit-suggest 开关已随服务端移除
                    // （2026-11）：准入迁到 /me/preferences 个人运行时开关。
                    onSaveTts:
                        ({
                          enabled,
                          narrateThinking,
                          narrationMode,
                          fileSummary,
                        }) => _runSetting(
                          () => ref
                              .read(groupSettingsUseCaseProvider)
                              .saveTts(
                                widget.groupId,
                                enabled: enabled,
                                narrateThinking: narrateThinking,
                                narrationMode: narrationMode,
                                fileSummary: fileSummary,
                              ),
                          onChanged: setSheetState,
                        ),
                    // 重新生成标题（Go 210db5f3）：与桌面端同构，走
                    // GroupSettingsUseCase 写后回读权威 group。
                    onRegenerateTitle: () => _runSetting(
                      () => ref
                          .read(groupSettingsUseCaseProvider)
                          .regenerateTitle(widget.groupId),
                      onChanged: setSheetState,
                    ),
                  ),
                ),
                const Divider(height: 1),
                // 「执行计划」section。
                //
                // ## 为什么放在设置弹层里而不是单独一个 AppBar 入口
                //
                // 它是**当前对话的配置类信息**（「它接下来还要自己跑几次、
                // 怎么叫停」），与设置同属「调整这个对话」的语境；且 AppBar
                // 已有 6 个入口，再加会挤压标题（AGENTS.md §6.10）。
                //
                // ## 为什么用同一份 State 而不开新路由
                //
                // 同 `_openSettings` 的理由：新路由会得到另一个 `_ChatPage`
                // 实例，`_settingsBusy` 不共享，两处写操作会互相覆盖。
                Expanded(
                  flex: 2,
                  child: AutoSchedulesPanel(
                    // 列表是独立端点，与 `_group` 快照不同源。用例内部会先取
                    // `activeSession.agentId`，再本地按 group 过滤（见其类文档）。
                    load: () => ref
                        .read(autoSchedulesUseCaseProvider)
                        .load(widget.groupId),
                    onStopAll: () => ref
                        .read(autoSchedulesUseCaseProvider)
                        .stopAll(widget.groupId),
                    // 弹层自带拖拽条，且本 section 上方已有分割线，不重复标题。
                    showHeader: false,
                    // 切对话时重拉（Flutter 会复用面板 State）。
                    reloadToken: widget.groupId,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 执行一个设置写操作：成功后用返回的权威 group 覆盖本地。
  ///
  /// [onChanged] 是弹层自己的 setState（弹层不在本 State 的 build 子树里，
  /// 外层 setState 不会重建它）。
  Future<void> _runSetting(
    Future<ChatGroup> Function() action, {
    StateSetter? onChanged,
  }) async {
    if (_settingsBusy) return;
    setState(() => _settingsBusy = true);
    onChanged?.call(() {});
    try {
      final updated = await action();
      if (mounted) setState(() => _group = updated);
    } on GroupSettingsFailure catch (e) {
      _showSettingsError(e.message);
    } on SpbError catch (e) {
      // 纵深防御：[GroupSettingsUseCase] 已把 SpbError 翻成
      // [GroupSettingsFailure]，漏到这里说明翻译层自己出了问题。
      SpbLog.warn('设置失败（未经翻译）', {'error': e.toString()});
      _showSettingsError('设置失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _settingsBusy = false);
      onChanged?.call(() {});
    }
  }

  void _showSettingsError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ==================== 任务清单 ====================

  /// 当前 goal 快照（无 goal 或 `current_goal` 缺失时为空快照）。
  ///
  /// 与桌面端逐字同构：快照来自 `_group.currentGoal`（首次由
  /// `GET /chat/groups/:id` 填充，此后由 `goal_updated` SSE 覆盖），
  /// 不另发 HTTP。
  GoalSnapshot get _goalSnapshot =>
      GoalSnapshot.fromJson(_group?.currentGoal ?? const {});

  /// 当前 goal 的行 id（任务端点的路径参数）。无 goal 时为空串。
  String get _goalId => _goalSnapshot.goal?.id ?? '';

  /// 打开任务清单底部弹层。
  ///
  /// 同 [_openSettings]：用弹层而非新路由，共享同一份 State（`_group` /
  /// `_settingsBusy`），否则写成功后回写的是另一个 `_ChatPage` 实例。
  Future<void> _openGoalTasks() async {
    if (_group == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.8,
            child: GoalTasksPanel(
              snapshot: _goalSnapshot,
              // 移动端当前**不**消费 gate 决策（没有诊断 tab/面板）。
              // 传空列表而不是新接一条订阅：本任务只加任务清单，接诊断是
              // 另一个能力（桌面端已从 `controller.gateDecisions` 订阅）。
              // 面板在列表为空时整块不渲染，故这里不产生空壳。
              busy: _settingsBusy,
              // 弹层自带拖拽条，不再重复面板标题。
              showHeader: false,
              reloadToken: widget.groupId,
              onReload: () => _runGoalWrite(null, onChanged: setSheetState),
              onSetStatus: (taskId, status) => _runGoalWrite(
                () => ref
                    .read(goalApiProvider)
                    .setTaskStatus(_goalId, taskId, status),
                onChanged: setSheetState,
              ),
              onCreate: ({required title, description}) => _runGoalWrite(
                () => ref
                    .read(goalApiProvider)
                    .createTask(
                      _goalId,
                      title: title,
                      description: description,
                      // 与桌面端同一取舍：必须显式 manual，否则人工新增的任务会
                      // 在下次 LLM 展开时被当作可覆盖项删掉。
                      origin: GoalTaskOrigin.manual,
                    ),
                onChanged: setSheetState,
              ),
              // 编辑任务标题/描述。
              //
              // ⚠️ 服务端语义：`''` = 清除、`null` = 不改。面板已把输入框的
              // 当前值（含空串）显式传下来，故这里不能再转回 null。
              onUpdateTask: (taskId, {title, description}) => _runGoalWrite(
                () => ref
                    .read(goalApiProvider)
                    .updateTask(
                      _goalId,
                      taskId,
                      title: title,
                      description: description,
                    ),
                onChanged: setSheetState,
              ),
              onDelete: (taskId) => _runGoalWrite(
                () => ref.read(goalApiProvider).deleteTask(_goalId, taskId),
                onChanged: setSheetState,
              ),
              onReorder: (taskIds) => _runGoalWrite(
                () => ref.read(goalApiProvider).reorderTasks(_goalId, taskIds),
                onChanged: setSheetState,
              ),
              onResetForExpand: () => _runGoalWrite(
                () => ref.read(goalApiProvider).resetForExpand(_goalId),
                onChanged: setSheetState,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 顶部操作：Agent、交付物与待办始终可见；低频入口在窄屏收进菜单。
  ///
  /// ConversationPage 按聊天栏的实际宽度把常用操作分到独立工具行，避免
  /// 长 Agent 名挤掉标题。菜单仍由页面渲染，才能复用它的对话内搜索状态。
  List<Widget> _appBarActions() {
    final narrow = SpbBreakpoints.isCompact(MediaQuery.sizeOf(context).width);
    final syncTodo =
        ref.watch(groupSyncTodoProvider(widget.groupId)).value ??
        const SyncTodoFeedState(loading: true);
    // 两类待办**分别计数**（`3+1` 而不是 `4`）：确认卡阻塞对话，同步事项不阻塞。
    final syncTodoCount = syncTodo.enabled ? syncTodo.items.length : 0;
    final todoBadge = todoBadgeLabel(_pendingConfirmationCount, syncTodoCount);
    // `3+1` 是非加法，长按/读屏必须能读到一句解释（见 `todoBadgeHint`）。
    final todoHint = todoBadgeHint(_pendingConfirmationCount, syncTodoCount);
    return [
      // Agent 切换：
      //
      // 放在聊天顶部：它是「这段对话由谁回答」的全局属性，
      // 用户在对话过程中随时可能要换，不该先开设置弹层再切。
      //
      // `_group` 未就绪时 `currentAgentId` 为 null，入口会显示「自动路由」
      // ——这与真实状态（尚未拉取）可能不符，但两种情形下下一条消息确实都
      // 走 `routing.mode=auto`，且比隐藏入口让用户以为「本端不支持切 agent」
      // 要好。
      AgentSwitcher(
        loadAgents: ref.watch(loadAgentsProvider),
        // 选 agent = 纯本地（对齐 webapp 的 `setAgentForGroup`）：不发请求、
        // 不弹确认，随下一条消息的 `agent_id` 生效。写进应用级 store（键是
        // groupId），故**返回列表再进来选择仍在**（见 [_localChoice]）。
        selectAgent: (agentId) => setState(() {
          ref
              .read(agentChoiceStoreProvider)
              .remember(
                widget.groupId,
                // null = 用户明确选了自动路由（三态之一，见 AgentChoice）。
                agentId == null
                    ? const AgentChoiceAuto()
                    : AgentChoiceAgent(agentId),
              );
        }),
        currentAgentId: _effectiveAgentId,
        // 窄屏由 ConversationPage 把这些操作移到独立工具行，保留当前名称。
      ),
      // 交付物入口（按对话浏览本次产出的文件）。
      //
      // ## 为什么与设置/任务分开
      //
      // 它是**只读浏览 + 下载**，而设置弹层是表单、任务弹层是可编辑列表。
      // 混在一起会让弹层变成多套交互的堆叠，且交付物的刷新（`agent.file.*`
      // 事件）会与表单草稿编辑互相干扰。
      //
      // ## 为什么徽标是「本对话已出现的 agent 文件数」而不是权威文件数
      //
      // 权威值要跑一轮 UFS 分页（生产实测单 group 可达数千条），而 AppBar
      // 在首帧就要渲染。徽标只回答「这个对话有没有产出」这个粗粒度问题，
      // 精确计数在弹层里（面板工具条）。取不到时（未就绪 / 事件未到）
      // 不显示徽标，不谎报 0。
      //
      // 与「任务清单」不同，本入口**不要求** `_group` 就绪：交付物取数只用
      // `widget.groupId`（URL 里已有），group 拉取失败不该连带屏蔽它。
      IconButton(
        key: const ValueKey('open-group-deliverables'),
        icon: Badge.count(
          count: _agentFileCount,
          isLabelVisible: _agentFileCount > 0,
          child: const Icon(Icons.folder_outlined),
        ),
        tooltip: '交付物',
        onPressed: _openDeliverables,
      ),
      // 待办入口（跨轮次聚合未解决确认卡）。
      //
      // ## 为什么与交付物分开
      //
      // 交付物回答「这个对话产出了什么」（只读浏览），待办回答「现在有什么
      // 在等我」（可作答）。两者数据源不同（UFS 远端 vs 时间线归约），且
      // 待办需要 busy 态与写端点，合成一个弹层会让两套交互堆叠。
      //
      // ## 徽标是「确认卡数 + 同步事项数」，但**不合并**
      //
      // 确认卡数来自时间线归约（无需请求），同步事项来自
      // `groupSyncTodoProvider`（与弹层面板同一份数据）。两者相加会虚报
      // 「有多少事在等我」（同步事项不阻塞），故显示 `3+1`（判据在
      // `todoBadgeLabel`，与 webapp 共用一套）。
      //
      // 与交付物同理，**不要求** `_group` 就绪：确认卡来自时间线归约，
      // 与 group 快照无关。
      IconButton(
        key: const ValueKey('open-group-todos'),
        icon: Badge(
          isLabelVisible: todoBadge != null,
          label: Text(todoBadge ?? ''),
          child: const Icon(Icons.pending_actions_outlined),
        ),
        // 有徽标时把解释文案顶到 tooltip：手机没有悬停，长按是唯一入口。
        tooltip: todoHint ?? '待办',
        onPressed: _openTodos,
      ),
      // 宽屏：低频入口直接摆出来（与既有行为一致，测试路径不变）。
      if (!narrow) ...[
        IconButton(
          key: const ValueKey('open-group-settings'),
          icon: const Icon(Icons.tune),
          tooltip: '对话设置',
          onPressed: _group == null ? null : _openSettings,
        ),
        IconButton(
          key: const ValueKey('open-goal-tasks'),
          icon: const Icon(Icons.checklist_outlined),
          tooltip: '任务清单',
          onPressed: _group == null ? null : _openGoalTasks,
        ),
        IconButton(
          key: const ValueKey('open-goal-history'),
          icon: const Icon(Icons.history),
          tooltip: '目标历史',
          onPressed: _group == null ? null : _openGoalHistory,
        ),
        IconButton(
          key: const ValueKey('open-group-activity'),
          icon: const Icon(Icons.monitor_heart_outlined),
          tooltip: '动态',
          onPressed: _openActivitySheet,
        ),
      ],
    ];
  }

  /// 窄屏溢出菜单的条目（宽屏返回 null）。
  ///
  /// 宽屏的「对话设置 / 任务清单 / 目标历史」由 [_appBarActions] 摆成独立
  /// 图标，故这里不重复给条目；「对话内搜索」则由页面的独立图标提供
  /// （`enableSearch`，见 build）。
  List<ConversationOverflowItem>? _overflowItems() {
    final narrow = SpbBreakpoints.isCompact(MediaQuery.sizeOf(context).width);
    if (!narrow) return null;
    final groupReady = _group != null;
    return [
      ConversationOverflowItem(
        key: const ValueKey('menu-group-settings'),
        icon: Icons.tune,
        label: '对话设置',
        onTap: groupReady ? _openSettings : null,
      ),
      ConversationOverflowItem(
        key: const ValueKey('menu-goal-tasks'),
        icon: Icons.checklist_outlined,
        label: '任务清单',
        onTap: groupReady ? _openGoalTasks : null,
      ),
      ConversationOverflowItem(
        key: const ValueKey('menu-goal-history'),
        icon: Icons.history,
        label: '目标历史',
        onTap: groupReady ? _openGoalHistory : null,
      ),
      // 「动态」：现在这一轮在干什么 + 工具调用。
      //
      // 与其余低频入口同档（多一步不痛），但它**不要求** `_group` 就绪：
      // 内容全部来自时间线归约与 SSE 快照，与 group 拉取无关——group 拉取
      // 失败时用户恰恰更需要知道「它还在跑吗」。
      ConversationOverflowItem(
        key: const ValueKey('menu-group-activity'),
        icon: Icons.monitor_heart_outlined,
        label: '动态',
        onTap: _openActivitySheet,
      ),
    ];
  }

  /// 有打开的弹层时各转一次（见 [_activityTick] / [_todosTick] 的文档）。
  ///
  /// 两个弹层互斥（都是 `showModalBottomSheet`），故同一个回调里两个都转——
  /// 比让每处调用方自己判断「现在开的是哪个」更不容易漏。
  void _bumpOpenSheets() {
    _activityTick?.value++;
    _todosTick?.value++;
  }

  /// 「动态」弹层打开时的刷新哨兵；null 表示当前没有打开的弹层。
  ///
  /// ## 为什么需要它
  ///
  /// `showModalBottomSheet` 是**独立 route**：页面的 `setState` 不会让它重建。
  /// 而本面板的内容全是实时状态（当前轮次在干什么、调了几个工具），打开后
  /// 就静止等于在骗用户——那正是这个面板存在的唯一理由。
  ///
  /// 因此四个相关的事件回调（items / activities / executionStatus /
  /// staleTurnIds）都 bump 它，弹层用 `ValueListenableBuilder` 重建自己。
  ///
  /// 不用 provider：这些数据都在 `_ChatPage` 的 State 里（见本文件多处注释：
  /// 用弹层而非新路由正是为了共享这份 State）。
  ValueNotifier<int>? _activityTick;

  /// 「待办」弹层打开时的刷新哨兵；null 表示当前没有打开的弹层。
  ///
  /// ## 为什么它也必须存在（与 [_activityTick] 同一根因）
  ///
  /// `_openTodos` 的 builder 闭包在弹层打开时**只跑一次**，而它捕获的是那一刻的
  /// `_items` 与 `_resolvingConfirmations`。而这两个值随后都会变：SSE 推来
  /// `done` / 确认卡被解决 → `_items` 换新；点「确认」→ 该 id 进 busy 集。
  /// 页面 `setState` 只重建页面，弹层是**独立 route**，于是打开着的待办列表
  /// 一直停在旧数据上：卡还在、按钮还能点、busy 转圈永远不出现（用户以为没点上，
  /// 再点一次又是一次 POST）。这与 [_activityTick] 是同一类缺陷，修法也相同。
  ValueNotifier<int>? _todosTick;

  /// 打开「动态」底部弹层。
  ///
  /// 同 [_openSettings] / [_openGoalTasks]：用弹层而非新路由，共享同一份
  /// State（`_items` / `_activities` / `_executionStatus` / `_staleTurnIds`）。
  ///
  /// ## 为什么移动端不显示 gate 决策
  ///
  /// 移动端没有订阅 `controller.gateDecisions`（既有行为）。传 `null` 而不是
  /// 空列表：空列表会渲染一个「还没有 gate 决策」的空态，那是**假的结论**
  /// （真相是本端没接这条数据）。面板在 null 时整块不渲染。
  Future<void> _openActivitySheet() async {
    final tick = ValueNotifier<int>(0);
    _activityTick = tick;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (sheetContext) => ValueListenableBuilder<int>(
          valueListenable: tick,
          builder: (context, _, child) => SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.8,
            child: GroupActivityPanel(
              items: _items,
              activities: _activities,
              staleTurnIds: _staleTurnIds,
              executionStatus: _executionStatus,
              decisions: null,
            ),
          ),
        ),
      );
    } finally {
      // 关掉后必须摘掉哨兵：否则事件会持续 bump 一个已无人监听的 notifier，
      // 而 dispose 之后的写入会抛。
      _activityTick = null;
      tick.dispose();
    }
  }

  /// 打开目标版本历史底部弹层。
  ///
  /// 同 [_openGoalTasks]：用弹层而非新路由，共享同一份 State（`_group` /
  /// `_settingsBusy`），否则写成功后回写的是另一个 `_ChatPage` 实例。
  Future<void> _openGoalHistory() async {
    if (_group == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.8,
            child: GoalHistoryPanel(
              // 历史列表是独立端点，与 `_group.currentGoal` 快照不同源。
              load: () => ref.read(goalApiProvider).listGoals(widget.groupId),
              currentGoalId: _goalId.isEmpty ? null : _goalId,
              busy: _settingsBusy,
              // 弹层自带拖拽条，不再重复面板标题。
              showHeader: false,
              reloadToken: widget.groupId,
              // ⚠️ requireGoal: false —— 切回必须允许「当前无目标」：那正是它
              // 存在的场景（用户清除了目标后，历史面板是唯一恢复入口）。
              // 若也拦 `_goalId` 为空，就形成「有历史但回不去」的死局。
              onSwitch: (goalId) => _runGoalWrite(
                () => ref
                    .read(goalApiProvider)
                    .switchGoal(widget.groupId, goalId),
                requireGoal: false,
                onChanged: setSheetState,
              ),
              onSetStatus: (goalId, status) => _runGoalWrite(
                () =>
                    ref.read(goalApiProvider).updateGoalStatus(goalId, status),
                requireGoal: false,
                onChanged: setSheetState,
              ),
              // 新建目标（issue #17）。`requireGoal: false`：正是**没有**当前
              // 目标时才最需要它。
              //
              // `tasksSource: manual` 必须显式传：它决定重新展开时能否覆盖
              // 任务清单，`manual` = 人工创建，LLM 展开不会覆盖。
              // `autoStart` 来自新建对话框的“创建后开启「自动实现目标」”勾选
              //（Go 040855fe 的 auto_start，非 null 即提交）。与桌面端逐字同构。
              onCreate: (goalText, {autoStart = false}) => _runGoalWrite(
                () => ref
                    .read(goalApiProvider)
                    .createGoal(
                      widget.groupId,
                      goalText: goalText,
                      tasksSource: GoalTasksSource.manual,
                      autoStart: autoStart,
                    ),
                requireGoal: false,
                onChanged: setSheetState,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 执行一个任务写操作（`action` 为 null 时只重拉）。
  ///
  /// 与桌面端 `_runGoalWrite` 同一取舍：写端点响应形状各异（`{task,progress}`
  /// / `{items}` / `{deleted}` / 被删保留清单），逐个写本地归一化会与
  /// `goal_updated` 事件路径产生两套真相，故统一 write → re-read。
  Future<void> _runGoalWrite(
    Future<void> Function()? action, {
    bool requireGoal = true,
    StateSetter? onChanged,
  }) async {
    if (_settingsBusy) return;
    if (requireGoal && _goalId.isEmpty) {
      _showSettingsError('当前对话没有目标，无法操作任务');
      return;
    }
    setState(() => _settingsBusy = true);
    onChanged?.call(() {});
    try {
      if (action != null) await action();
      await _loadGroup();
    } on SpbError catch (e) {
      SpbLog.warn('任务操作失败', {
        'groupId': widget.groupId,
        'goalId': _goalId,
        'error': e.toString(),
      });
      _showSettingsError(_describeGoalError(e));
    } finally {
      if (mounted) setState(() => _settingsBusy = false);
      onChanged?.call(() {});
    }
  }

  /// 把任务写操作的错误翻成用户能看懂的一句话（与桌面端同一取舍）。
  String _describeGoalError(SpbError e) {
    if (e is HttpError) {
      return switch (e.statusCode) {
        404 => '任务或目标不存在（可能已被删除），已刷新列表',
        409 => '任务编号已存在，请换一个标题后重试',
        400 => '请求被拒绝：${e.message}',
        _ => '操作失败（HTTP ${e.statusCode}），请稍后重试',
      };
    }
    if (e is AuthError) return '登录已失效，请重新登录';
    return '操作失败，请稍后重试';
  }

  /// 先解析 userId，再聚焦到当前 group。
  ///
  /// ## 为什么是 `do/while` 重跑而不是「在途时直接 return」
  ///
  /// 本方法被 `initState` 与 `didUpdateWidget` 都调，而它 await 了
  /// `currentUserIdProvider.future` 与 `_focus`（后者内部会回填 timeline）。
  /// 若在途时直接 return，那么「用户在聚焦还没跑完时就切到了另一个对话」会让
  /// **新的 groupId 永不被聚焦**（`_focused` 仍记着旧的 key），页面停在加载态。
  ///
  /// 故用一个「重跑」标志：在途期间又有人请求时只置标志，当前这一轮结束后
  /// 再跑一轮（最多多一轮，不会无限递归——每轮开头清标志）。与桌面端同构。
  Future<void> _resolveUserAndFocus() async {
    if (!mounted) return;
    if (_resolvingUser) {
      _resolveAgain = true;
      return;
    }
    _resolvingUser = true;
    try {
      do {
        _resolveAgain = false;
        if (!mounted) return;
        // 必须先 await 到真实 id：`currentUserIdProvider` 首次读取必然 pending，
        // 直接读 `.value` 只会拿到 null（issue #2 的根因）。
        final userId = await ref.read(currentUserIdProvider.future);
        if (!mounted) return;
        if (_userId != userId) {
          _controllerSubscription?.close();
          _controllerSubscription = ref.listenManual(
            chatStreamControllerProvider(userId),
            (_, _) {},
          );
        }
        setState(() => _userId = userId);
        await _focus(userId);
      } while (_resolveAgain && mounted);
    } on SpbError catch (e) {
      SpbLog.warn('解析当前用户失败，对话页停留在加载态', {'error': e.toString()});
    } finally {
      _resolvingUser = false;
    }
  }

  /// 聚焦到当前 group。
  ///
  /// 用 `_focused` 去重：`start`/`switchGroup` 会清空缓冲并重新回填 timeline，
  /// 若每次 rebuild 都调用会导致列表反复闪烁。
  Future<void> _focus(String userId) async {
    final key = '$userId:${widget.groupId}';
    if (!mounted || _focused == key) return;
    _focused = key;

    final controller = ref.read(chatStreamControllerProvider(userId));
    // 交付物刷新令牌的基线：切对话时清空「见过的文件 id」，否则上一个对话里
    // 见过的文件会把新对话的文件当成「旧文件」而不触发刷新。
    _seenFileItemIds.clear();
    // 同理重置确认卡基线（见该字段文档：null = 从未同步）。
    _seenConfirmationIds = null;
    if (_itemsSub == null) {
      // 只订阅一次（controller 是 user 级单例，切 group 复用同一实例）。
      // 立即同步一次当前快照，避免错过订阅前已存在的文件。
      _itemsSub = controller.items.listen(_onItemsChanged);
      _onItemsChanged(controller.snapshot);
    }
    if (_activitiesSub == null) {
      // 执行中活动快照走独立流（见领域层 TurnActivitySnapshot 类文档）。
      // 先订阅再同步一次快照，避免错过订阅前已到达的事件。
      _activitiesSub = controller.activities.listen(_onActivitiesChanged);
      _onActivitiesChanged(controller.activitiesSnapshot);
    }
    if (_contextUsageSub == null) {
      // 上下文用量走独立流（见领域层 ContextUsage 类文档）。与 activities 同取向：
      // 先订阅再同步一次快照，避免错过订阅前已到达的事件。
      _contextUsageSub = controller.contextUsage.listen(_onContextUsageChanged);
      _onContextUsageChanged(controller.contextUsageSnapshot);
    }
    if (_usageSummarySub == null) {
      // group token 消耗走独立流（见 ChatStreamController.usageSummary）。
      // 同样先订阅再同步一次快照：基线是在 start/switchGroup 里异步拉的，
      // 晚于本页挂载到达，但**早于**它到达的情况也存在（复用已建立的控制器）。
      _usageSummarySub = controller.usageSummary.listen(_onUsageSummaryChanged);
      _onUsageSummaryChanged(controller.usageSummarySnapshot);
    }
    if (_executionStatusSub == null) {
      // 等待/重试状态走独立流（见 ExecutionStatus 类文档）。
      _executionStatusSub = controller.executionStatus.listen(
        _onExecutionStatusChanged,
      );
      _onExecutionStatusChanged(controller.executionStatusSnapshot);
    }
    if (_dispatchProgressSub == null) {
      // 首 token之前的分发进度走独立流（见 DispatchStageProgress 类文档）。
      // 与 activities 同取向：先订阅再同步一次快照。
      //
      // 服务端 `SPB_DISPATCH_EVENTS` 关闭时这条流永远不会有值（连 null 都
      // 不会推），页面拿到的 `_dispatchProgress` 恒为 null → 零行为变化。
      _dispatchProgressSub = controller.dispatchProgress.listen(
        _onDispatchProgressChanged,
      );
      _onDispatchProgressChanged(controller.dispatchProgressSnapshot);
    }
    if (_ttsStatusSub == null) {
      // 语音播报状态走独立流（见 TtsStatus 类文档）。
      _ttsStatusSub = controller.ttsStatus.listen(_onTtsStatusChanged);
      _onTtsStatusChanged(controller.ttsStatusSnapshot);
      if (_staleTurnIdsSub == null) {
        // 超时兜底集合走独立流（见 ChatStreamController.staleTurnIds）。
        // 与 activities 同取向：先订阅再同步一次快照。
        _staleTurnIdsSub = controller.staleTurnIds.listen(
          _onStaleTurnIdsChanged,
        );
        _onStaleTurnIdsChanged(controller.staleTurnIdsSnapshot);
      }
    }
    // 目标变更通知走独立流（见 GoalUpdate 类文档）。
    //
    // ⚠️ 该事件在服务端漏设 Transient（见 GoalUpdate 的类文档），
    // 控制器已按事件类型把它挡在游标推进之外——此处只消费快照。
    _goalUpdatesSub ??= controller.goalUpdates.listen(_onGoalUpdated);
    // group 变更通知走独立流。本页只处理 metadata 分支（见 _onGroupMetadataChanged）。
    _groupUpdatesSub ??= controller.groupUpdates.listen(
      _onGroupMetadataChanged,
    );
    if (_connectedUserId == userId || controller.isConnected) {
      // 同一 userId 内切 group：复用已有连接（不调 connect，游标保留）。
      await controller.switchGroup(widget.groupId);
      _connectedUserId = userId;
    } else {
      // 首次聚焦：建立 SSE 连接。
      await controller.start(groupId: widget.groupId);
      _connectedUserId = userId;
    }
  }

  /// 监听 controller.staleTurnIds：驱动对话页的超时兜底提示。
  ///
  /// 集合通常只有 0 或 1 个元素（同一 group 的 turn 串行执行）。
  void _onStaleTurnIdsChanged(Set<String> ids) {
    if (!mounted) return;
    setState(() => _staleTurnIds = ids);
    _bumpOpenSheets();
  }

  /// 监听 controller.activities：驱动对话页的空窗期进度指示。
  void _onActivitiesChanged(Map<String, TurnActivitySnapshot> activities) {
    if (!mounted) return;
    setState(() => _activities = activities);
    _bumpOpenSheets();
  }

  /// 监听 controller.contextUsage：驱动对话页顶部的用量读数。
  ///
  /// 快照可为 null（尚无数据），直接存下即可——页面按 `hasData` 决定是否渲染。
  void _onContextUsageChanged(ContextUsage? usage) {
    if (!mounted) return;
    setState(() => _contextUsage = usage);
  }

  /// 监听 controller.usageSummary：驱动对话页顶部的 token 消耗读数。
  void _onUsageSummaryChanged(GroupUsageSummary? summary) {
    if (!mounted) return;
    setState(() => _usageSummary = summary);
  }

  /// 监听 controller.items：出现新的 agent 文件时 bump 交付物刷新令牌。
  ///
  /// ## 为什么只 bump 令牌，不直接调 provider
  ///
  /// 弹层可能未打开（`groupDeliverablesProvider` 是 autoDispose，无人监听时
  /// 本就不该取数）。bump 令牌是无副作用的；打开弹层后首帧会拉到最新。
  void _onItemsChanged(List<ConversationItem> items) {
    final ids = <String>{};
    for (final item in items) {
      if (item is AgentFileItem && !item.isDeleted) {
        final id = item.ufsFileId;
        if (id != null && id.isNotEmpty) ids.add(id);
      }
    }
    // 首次建立基线：不 bump（避免刚打开页面就多拉一次——首帧本就要拉）。
    final isFirstSync = _seenFileItemIds.isEmpty;
    final hasNew = ids.difference(_seenFileItemIds).isNotEmpty;
    _seenFileItemIds
      ..clear()
      ..addAll(ids);

    // 系统通知由应用级 NoticeCenter 消费站内通知，避免 SSE 与轮询重复提醒。

    if (!mounted) return;
    setState(() {
      _items = items;
      if (!isFirstSync && hasNew) _deliverablesReloadToken++;
    });
    // 弹层（「动态」/「待办」）是独立 route，页面 setState 不会让它们重建
    // → 显式转一次（见 [_activityTick] / [_todosTick]）。
    _bumpOpenSheets();

    // 对话页处理确认后使首页数据失效，下次返回时重新查询。
    // 必须失效源列表；只刷新派生计数会继续读取旧的缓存结果。
    //
    // 首次建基线不刷新：对话列表页本就在拉，再刷一次是重复请求。
    final confIds = <String>{
      for (final item in items)
        if (item is ConfirmationItem) '${item.confirmationId}:${item.resolved}',
    };
    final baseline = _seenConfirmationIds;
    _seenConfirmationIds = confIds;
    if (baseline != null && !_setEquals(baseline, confIds)) {
      ref.invalidate(pendingConfirmationsProvider);
    }
  }

  /// 集合内容相等（`Set` 的 `==` 是**引用**相等，不能用）。
  static bool _setEquals(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  /// 监听 controller.executionStatus：驱动对话页的等待/重试提示。
  void _onExecutionStatusChanged(ExecutionStatus? status) {
    if (!mounted) return;
    setState(() => _executionStatus = status);
    _bumpOpenSheets();
  }

  /// 监听 controller.dispatchProgress：驱动对话页的分发进度条。
  void _onDispatchProgressChanged(DispatchStageProgress? progress) {
    if (!mounted) return;
    setState(() => _dispatchProgress = progress);
  }

  /// 监听 controller.ttsStatus：驱动对话页的播报状态条。
  void _onTtsStatusChanged(TtsStatus? status) {
    if (!mounted) return;
    setState(() => _ttsStatus = status);
  }

  /// 监听 controller.goalUpdates：实时刷新本对话的目标快照。
  ///
  /// ## 为什么直接套快照而不重新拉 group
  ///
  /// 事件 payload 的 goal/tasks/progress 由与 `GET /goals/current` 完全
  /// 相同的 DTO 函数生成（Go `goalToDTO`/`taskToDTO`/`progressFromTasks`），
  /// 是服务端刻意的防漂移设计。重发 HTTP 只为拿已在手里的数据是白费一次
  /// 往返，且会打断设置面板里的草稿编辑。
  ///
  /// ## 三条守卫
  ///
  /// 1. **只处理本对话的变更**：SSE 是 user 级订阅，会收到别的 group 的
  ///    goal 变更（agent 可能在别处改任务）；套错会把本页目标改掉。
  /// 2. **_group 未就绪时忽略**：初始 `_loadGroup` 会拿到最新状态，此处
  ///    无事可做（也不能拿 null 去拼快照）。
  /// 3. **快照为 null 时忽略**：goal 字段缺失的异常载荷不得清空现有目标
  ///    （否则面板上的目标会凭空消失）。
  /// 监听 controller.groupUpdates：把变更套进 _group（metadata / title 两个分支）。
  ///
  /// ## 处理哪两个分支
  ///
  /// - **metadata**：设置面板的开关由它渲染，Goal Gate 自动停用要实时套上；
  /// - **title**：AppBar 正在渲染标题。改名可以发生在别处（列表页菜单 /
  ///   另一台设备），对话页必须实时跟上，否则「改了名，AppBar 还是旧的」
  ///   （issue #87）。手动改名是 `group_updated(op=title)`，Title Gate
  ///   重置/重命名是 `group_title_updated`——两者都归一到该分支。
  ///
  /// 其余 op（created / deleted / archived…）与本页无关：列表页自己订阅
  /// 同一条流处理。
  ///
  /// ## 守卫
  ///
  /// 1. **_group 未就绪时忽略**：初始 `_loadGroup` 会拿到最新状态。
  /// 2. **只套本对话**：SSE 是 user 级订阅，会收到别的 group 的变更
  ///    （`groupUpdates` 刻意不过滤 group）。套错会把本页开关/标题改掉。
  /// 3. **无变化跳过**：判定逻辑在 `GroupUpdate.applyTo`（两端共用）——
  ///    op 不适用 / 字段缺失 / groupId 不匹配时返回**原对象**，据此跳过
  ///    无意义的 setState。
  ///
  /// ## 为什么 metadata 整体替换而不深合并
  ///
  /// payload 的 metadata 是**完整**的 `chat_groups.metadata`（Go
  /// `updateGroupMetadata` 返回整个 map）。服务端的删除语义是「把键移除」
  /// （关闭 tts 时整块删 `metadata.tts`），深合并会让「已关」的开关
  /// 继续显示为开。
  void _onGroupMetadataChanged(GroupUpdate update) {
    if (!mounted) return;
    final group = _group;
    if (group == null) return;
    final next = update.applyTo(group);
    if (identical(next, group)) return;
    setState(() => _group = next);
  }

  void _onGoalUpdated(GoalUpdate update) {
    if (!mounted) return;
    if (update.groupId != widget.groupId) return;
    final group = _group;
    if (group == null) return;
    final snapshot = update.snapshot;
    if (snapshot == null) return;
    setState(() => _group = group.withCurrentGoal(snapshot));
  }

  /// AppBar 标题：进入对话后显示**对话名**（[ChatGroup.title]）。
  ///
  /// 与桌面端逐字同构（见 `apps/spb_desktop/lib/router.dart` 的同名 getter）。
  /// 未就绪时退回「对话」：空标题会让 AppBar 只剩图标，且宽度变化会拖动
  /// 右侧 5 个常驻图标（窄屏本已紧张，见 issue #31）。
  String get _appBarTitle {
    final title = _group?.title.trim() ?? '';
    return title.isEmpty ? '对话' : title;
  }

  @override
  Widget build(BuildContext context) {
    final userId = _userId;
    // userId 未就绪：不构造控制器（`family` 需要非空 id），显示加载态。
    if (userId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('对话')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final controller = ref.watch(chatStreamControllerProvider(userId));
    final api = ref.watch(chatApiProvider);
    // 待确认同步项由 provider 驱动（轮询 + `todo.changed`），**不经过时间线事件**
    // → 页面 setState 与 [_bumpOpenSheets] 都不会被它触发。而待办弹层是独立
    // route，页面重建到不了它，于是「弹层开着时又挂起一个文件」会一直看不到。
    // 这里显式转一次哨兵（与 `_onItemsChanged` 同一手法）。
    ref.listen(groupSyncTodoProvider(widget.groupId), (_, _) {
      if (mounted) _bumpOpenSheets();
    });

    return ConversationPage(
      controller: controller,
      voiceRecorder: ref.watch(voiceRecorderProvider),
      onTranscribeAudio: (recording) async {
        final result = await ref
            .read(speechApiProvider)
            .transcribe(
              audio: recording.bytes,
              filename: recording.filename,
              contentType: recording.contentType,
            );
        return result.text;
      },
      loadVisualization: api.visualizationRevision,
      onVisualizationForeground: controller.setVisualizationForeground,
      title: _appBarTitle,
      // 深链锚点（`/chat/{gid}?turn={turnId}`）：目标轮不在已加载区间时，页面
      // 会在预算内自动向上补页，补不到才提示（与桌面端构造点必须一致）。
      anchorTurnId: widget.anchorTurnId,
      // 对话内搜索（搜已加载的时间线，含 agent 回复）。
      //
      // ## 为什么按宽度给（issue #33）
      //
      // 窄屏：不摆图标，改由溢出菜单收纳（见下方 [_overflowItems]）。AppBar
      // 在窄屏本就溢出（issue #31），直接加图标会让溢出量从 66px 涨到 114px。
      //
      // 宽屏：摆独立图标。此前恒为 `false`，而 [_overflowItems] 在宽屏又返回
      // `null` —— 两个入口同时消失，搜索在 ≥720dp（平板/折叠屏展开/横屏手机）
      // **彻底不可达**。宽屏 AppBar 有 720dp 余量，多一个 48dp 图标不会溢出。
      enableSearch: !SpbBreakpoints.isCompact(MediaQuery.sizeOf(context).width),
      // 对话设置入口（目标 + goal gate / tts 开关）。
      //
      // 移动端没有侧边栏，故走 AppBar 按钮 → 底部弹层；桌面端同一份
      // [GroupSettingsPanel] 挂在侧边栏「设置」tab 上（见 desktop router）。
      //
      // 权威 group 未就绪时**禁用而非隐藏**：AppBar 宽度恒定，不会因加载完成
      // 而拖动其余图标（与停止按钮同一取舍）。
      //
      // ## 窄屏（issue #31）：低频率入口收进溢出菜单
      //
      // 7 个常驻元素合计约 366dp，在 ≤412dp 宽度下溢出（360dp 达 66px）。
      // 故窄屏把「对话设置 / 任务清单 / 目标历史」收进一个 PopupMenuButton
      // （净省 2 个图标的宽度 = 96dp），保留带徽标的交付物/待办与 AgentSwitcher
      // ——它们回答「现在有什么在等我」，需要一眼可见。
      //
      // 用 `SpbBreakpoints.isCompact`（< 720dp）作阈值而不是「刚好放得下」的
      // 实测值：720 以上是桌面端宽屏，也是既有测试窗口（默认 800dp）所在区间
      // ——后者让全部既有用例的交互路径**不变**（它们直接 find 那些 ValueKey）。
      actions: _appBarActions(),
      // 窄屏（issue #31）：三个低频入口收进溢出菜单。
      //
      // 宽屏返回 null，此时页面不渲染溢出菜单（入口以独立图标摆出，与既有
      // 行为一致，既有测试路径不变）。
      overflowItems: _overflowItems(),
      // 待处理收件箱消息（可撤销）。
      //
      // 撤销需要 userId，而页面不该知道 userId 从哪来——故在这里闭包捕获
      // （本 State 已经解析出了真实 userId，见 _resolveUserAndFocus）。
      loadPending: () => api.pendingMessages(userId, groupId: widget.groupId),
      undoPending: (messageId) => api.undoMessage(userId, messageId),
      // 切换 group 时重新加载：Flutter 会复用本页 State，
      // 不靠这个键就会一直显示上一个 group 的待处理消息。
      pendingReloadKey: widget.groupId,
      // 停止生成：`POST /chat/turns/:turn_id/cancel`。
      // 路径里没有 user_id，身份来自网关注入的 `X-User-ID`。
      onCancelTurn: (turnId) => api.cancelTurn(turnId),
      // 「立即发送」：把服务端缓冲区里 pending 的消息立即合并成 turn。
      // 与桌面端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      onFlush: ref.read(flushMessagesProvider(widget.groupId)),
      onFlushWithStrategy: ref.read(flushWithStrategyProvider(widget.groupId)),
      // 清空上下文（同 group 新会话）：输入栏的独立按钮，带确认框。
      // 与 webapp 同位置、同文案（docs/design-decisions/chat.md §6.66）。
      onNewSession: _startNewSession,
      // 执行中活动指示（turn_activity）：长 turn 的静默期给用户可见进展。
      // 与桌面端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      activities: controller.activities,
      activitiesSnapshot: _activities,
      // 上下文用量（context_update）：贴时间线顶部的诊断读数。
      // 与桌面端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      contextUsage: controller.contextUsage,
      contextUsageSnapshot: _contextUsage,
      // group token 消耗（usage-summary 基线 + token_usage 增量）：与上下文
      // 水位同区但各成一行。与另一端同步接线（两端构造点必须一致，否则
      // 一端功能缺失而测试仍绿）。
      usageSummary: controller.usageSummary,
      usageSummarySnapshot: _usageSummary,
      // 等待/重试提示（queue_state / retry_scheduled）：与活动指示共用槽位。
      // 与桌面端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      executionStatus: controller.executionStatus,
      executionStatusSnapshot: _executionStatus,
      // 首 token之前的分发进度（dispatch_stage）：与等待提示不同槽位（更早）。
      // 与另一端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      dispatchProgress: controller.dispatchProgress,
      dispatchProgressSnapshot: _dispatchProgress,
      // 语音播报状态（tts_*）：只做状态展示，不引入播放（AGENTS.md §11）。
      // 与桌面端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      ttsStatus: controller.ttsStatus,
      ttsStatusSnapshot: _ttsStatus,
      // 超时兜底（长时间无进展）：停掉流式光标 + 提示条，但**不禁用**取消。
      // 与桌面端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      staleTurnIds: controller.staleTurnIds,
      staleTurnIdsSnapshot: _staleTurnIds,
      // 离线写队列（issue #30）：断网时用户发的消息进「待发送」条而不是
      // 时间线——入队时还没有 turnId，而归约器按 turnId 去重，无 turnId 的
      // 本地项会在服务端 `user_message` 到达后渲染成两个气泡。
      //
      // 与桌面端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      outboxEntries: ref.watch(outboxQueueProvider).entries,
      outboxSnapshot: ref.watch(outboxQueueProvider).snapshot,
      onCancelOutbox: (id) => ref.read(outboxQueueProvider).cancel(id),
      onRetryOutbox: (id) => ref.read(outboxQueueProvider).retryNow(id),
      onRemoveOutbox: (id) => ref.read(outboxQueueProvider).remove(id),
      // 向上翻页：加载更早历史。
      //
      // 直接委托给控制器：游标（缓冲区最小 globalSeq）与去重都是**领域状态**，
      // 页面与 router 都不应该知道它。返回值 `hasMore` 由页面用来决定是否
      // 继续触发（false = 已到最早）。
      onLoadOlder: controller.loadOlder,
      // 当前对话的身份：换了 group 要重置「已到最早」的翻页标记。
      //
      // 控制器实例在切 group 时**不变**（`switchGroup` 复用同一条 SSE），
      // 且 `_ChatPage` 未带 key、State 被复用，故页面无法自行察觉切换，
      // 必须显式告知。
      historyKey: widget.groupId,
      // 手动重连：断线/重连失败时用户不必干等退避计时器。
      //
      // family 的键必须是 **userId**（provider 的键就是它，SSE 是 user 级订阅，
      // 一个 userId 一条连接）。传 groupId 会命中另一个 family 条目，创建出一个
      // **多余的、无人监听的控制器**。
      //
      // 注：写错键**不会**导致「点了没反应」——`sseClientProvider` 是跨对话共享的
      // 单例（见其文档），`reconnect()` 最终只是 `_sse.resume()`，而那个共享 client
      // 上确实有 `_path`。故错误键只是白建一个对象，不会坏功能。仍然写对，是因为
      // 「聚焦哪个 group、游标停在哪」都归控制器所有，重建一个空控制器来表达动作
      // 是错的意思表达；且一旦将来控制器不再是无状态转发（例如加了本地重试计数），
      // 这种「靠共享单例兜住」的写法就会真的出错。
      //
      // 用 `ref.read` 而非 `ref.watch`：这是**动作**不是数据依赖，用 watch 会在
      // 每次连接状态变化时重建本 widget。
      onReconnect: () =>
          ref.read(chatStreamControllerProvider(userId)).reconnect(),
      onDownloadAgentFile: (file) => _downloadAgentFile(file, userId),
      // 图片类交付物在时间线内联显示缩略图（与桌面端同源，走 `UfsApi.thumbnail`）。
      onLoadThumbnailAgentFile: _agentFilePreviewCallbacks().loadThumbnail,
      // 文件预览（text / image / external 三类）。
      //
      // 与桌面端的**关键差异**：移动端能接 `openExternal`，但不能接
      // #6 的 `onOpenAgentFile` / `onRevealAgentFile`。两者不是同一件事：
      // - 打开/定位需要「本地副本 + 系统文件管理器」→ 移动端无此能力
      //   （`NoopDesktopCapabilities` 恒 false）；
      // - 预览是**应用内渲染**（text/image），external 走 `url_launcher`
      //   跳系统浏览器——两者都不需要桌面能力。
      //
      // 故「移动端完全不做文件能力」是错的：预览恰恰是移动端最该有的（屏幕
      // 小、下载后更不方便找）。
      onPreviewAgentFile: _agentFilePreviewCallbacks(),
      // ⚠️ **有意不装配**打开/定位回调（issue #6）：
      //
      // 本端注入的是 `NoopDesktopCapabilities`（见 `providers.dart`），
      // `openFile` / `revealPath` 恒返回 false。接上会让用户点「打开」得到
      // 「无法打开文件」——比菜单项根本不出现更困惑（回调为 null 时
      // `AgentFileCard` 不渲染对应项）。
      //
      // 要真正支持需引入 `open_filex` / `share_plus` + Android FileProvider
      // 配置 + 真机验证（本机无 `/dev/kvm`，模拟器不可用），见 AGENTS.md §6.9.1。
      // 当前退化为「只读浏览 + 下载」。
      // 打开 Markdown 回复里的链接。失败只记日志（点不开不该打断阅读）。
      //
      // 用 `unawaited` 而非 `await`：回调签名是 void（发起即返回），
      // 且失败已在内部消化。
      onOpenLink: (url, _) {
        unawaited(
          launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)
              .then((ok) {
                if (!ok) SpbLog.warn('打开链接返回 false', {'url': url});
              })
              .catchError((Object e) {
                SpbLog.warn('打开链接失败', {'url': url, 'error': '$e'});
              }),
        );
      },
      onResolveConfirmation: (groupId, confirmationId, option) {
        // 真实路径：POST /api/chat/groups/:group_id/confirmations/:id/resolve
        // （挂载点 ext_routes.go:39）。服务端 `misc.go:resolve` 绑定
        // `{action, comment}`，把 action 写进 `resolved_action`，status 固定
        // `resolved`（受 CHECK 约束：pending|resolved|expired|cancelled）。
        // 故必须传**动作**而非状态词。
        api
            .resolveConfirmation(
              groupId,
              confirmationId,
              action: _optionToAction(option),
            )
            .catchError((Object e) => debugPrint('确认提交失败: $e'));
      },
      // 归属反馈：POST /chat/feedback/:token/resolve（可视化渠道直接解决，
      // 不经消息通道；一次性 CAS）。与桌面端 _resolveFeedback 同语义。
      //
      // ⚠️ **不吞异常**：回执没有「服务端稍后用事件收敛」的回路，失败就是失败，
      // 必须交给页面提示（页面在失败时保留可点，不把卡片变成只读）。此前这里
      // `.catchError(debugPrint)`，叠加请求体键名错误，就成了「点了没反应」。
      onResolveFeedback: (token, correct) =>
          api.resolveFeedback(token, correct: correct),
      // 习惯建议：接受/忽略/稍后。与桌面端逐字同构——端点是习惯域的
      // `/api/chat/habit-suggestions/:id/resolve`，**不走发消息通道**。
      //
      // 结果的权威呈现是 `habit_suggestion_resolved` 事件（服务端广播后归约器
      // 把卡片换成结果行），故这里不乐观更新本地状态。
      onAcceptHabit: (s) => ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.accept,
          )
          .catchError((Object e) {
            debugPrint('接受习惯建议失败: $e');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
      onEditAndAcceptHabit: (s, patch) => ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.editAndAccept,
            // patch 的字段集由服务端下发的 editable_fields 决定（见
            // HabitSuggestionEditor），这里原样透传，不做二次筛选。
            patternPatch: patch,
          )
          .catchError((Object e) {
            debugPrint('编辑并接受习惯建议失败: $e');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
      onDismissHabit: (s) => ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.dismiss,
          )
          .catchError((Object e) {
            debugPrint('忽略习惯建议失败: $e');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
      onSnoozeHabit: (s, option) => ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.snooze,
            // `until` 返回 UTC RFC3339 无毫秒（服务端解析失败会静默回退冷却
            // 时长，不报错——格式错了用户只能发现「时间不对」）。
            snoozeUntil: option.until(DateTime.now()),
          )
          .catchError((Object e) {
            debugPrint('延后习惯建议失败: $e');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
      // 本对话当前选中的 agent 随**每条**消息透传（AppBar 选择与建议卡标注共用
      // 同一个本地值）。之所以自建 onSend 而非用默认 controller.send：默认路径
      // 没有地方带 agentId。
      //
      // 传 `routingMode: manual` 与 webapp 一致（`sendMessage` 里
      // `routing: { mode: currentAgentId ? 'manual' : 'auto' }`）：没选 agent 时
      // 交回服务端路由。
      //
      // 发完**不清**（对齐 webapp 的 `agentByGroup[groupId]`）：清了就等于
      // 「每条消息都要重新选一次 Agent」，而 AppBar 上明明写着当前是谁。
      // 不必清的理由见 [_localChoice]（键是 groupId，换对话不串味）。
      onSendAttachments: (submission) => submission.send(
        api: ref.read(chatApiProvider),
        controller: ref.read(chatStreamControllerProvider(userId)),
        groupId: widget.groupId,
        agentId: _effectiveAgentId,
      ),
      onSend: (text) => controller.send(
        input: text,
        // 发的是 `_effectiveAgentId` 而不是原始本地值：AppBar 标签显示的就是
        // 它——「标签写谁就发给谁」。否则新打开的对话（本地值仍为 null）会在
        // 标签写着某个 agent 时以 `auto` 发出去，服务端 `auto_agent` 可能换
        // 个人回答，且那个 agent 没有绑定行 → 拿不到 session。
        agentId: _effectiveAgentId,
        routingMode: _effectiveAgentId == null ? 'auto' : 'manual',
      ),
      // 失败 turn 的重发：锁定原 group + 原 agent，`manual` 路由跳过归属判定。
      // 不传 requestId → 服务端新建 turn（沿用旧 id 会幂等命中那个已失败的 turn）。
      onRetryTurn: (text, agentId) => controller
          .send(
            input: text,
            groupId: widget.groupId,
            agentId: agentId ?? _effectiveAgentId,
            routingMode: 'manual',
          )
          .then((_) => null),
      // spec 卡动作：copy_text 已由页面内部回填输入框（_draft 通道），
      // 这里只处理 send_next_input（直接发送）。
      onSpecAction: (action) {
        if (action.type == SpecUiActionType.sendNextInput &&
            action.nextInput.isNotEmpty) {
          unawaited(
            controller
                .send(input: action.nextInput, agentId: _effectiveAgentId)
                .then((_) => null)
                .catchError((Object e) {
                  debugPrint('spec 动作发送失败: $e');
                  return null;
                }),
          );
        }
      },
      // 建议卡标注了 agent_id：把它写进**同一个**本地选择（AppBar 的 agent
      // 标签随后就会跟着变）——对齐 webapp FollowUpSuggestCard 的「先切人再追加」，
      // 那边也是写 `agentByGroup[groupId]`，与选择器共用同一个值。
      onSelectAgent: (agentId) => setState(() {
        ref
            .read(agentChoiceStoreProvider)
            .remember(widget.groupId, AgentChoiceAgent(agentId));
      }),
    );
  }

  /// 下载 agent 文件产物到本地（复用桌面端的语义，详见桌面 router）。
  ///
  /// 与交付物面板共用账号下载目录，成功后刷新当前面板。
  Future<void> _downloadAgentFile(AgentFileItem file, String userId) async {
    final id = file.ufsFileId;
    if (id == null || id.isEmpty || file.isDeleted) return;
    final path = await ref.read(downloadDeliverableProvider)(
      agentFileDownloadEntry(file, widget.groupId),
    );
    if (path.isNotEmpty && mounted) {
      setState(() => _deliverablesReloadToken++);
    }
  }

  AgentFilePreviewCallbacks _agentFilePreviewCallbacks() =>
      _AgentFilePreviewActions(ref, widget.groupId).callbacks();

  static String _optionToAction(String option) => switch (option) {
    '继续' => 'approve',
    '取消' => 'reject',
    _ => option,
  };
}

Widget _workOverviewDetail(GoRouterState state) {
  final query = state.uri.queryParameters;
  final section = WorkDetailSection.values
      .where((section) => section.name == query['section'])
      .firstOrNull;
  return _WorkOverviewDetail(
    groupId: state.pathParameters['groupId'] ?? '',
    section: section ?? WorkDetailSection.overview,
    goalId: query['goal'],
    taskId: query['task'],
  );
}

final _overviewWorkProvider = FutureProvider.autoDispose
    .family<ChatGroup, String>((ref, groupId) {
      ref.watch(sessionRevisionProvider);
      return ref.watch(chatApiProvider).getGroup(groupId);
    });

class _WorkOverviewDetail extends ConsumerWidget {
  const _WorkOverviewDetail({
    required this.groupId,
    required this.section,
    this.goalId,
    this.taskId,
  });

  final String groupId;
  final WorkDetailSection section;
  final String? goalId;
  final String? taskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = _overviewWorkProvider(groupId);
    final pending = ref.watch(pendingConfirmationsProvider);
    final confirmations = pending.isLoading || pending.hasError
        ? null
        : PendingConfirmationSummary.fromItems(
            pending.requireValue,
            limit: ChatApi.kConfirmationsRequestLimit,
          );
    final localFiles = ref.watch(groupFileSummariesProvider).value?[groupId];
    return ref
        .watch(provider)
        .when(
          loading: () => Scaffold(
            appBar: AppBar(title: const Text('工作详情')),
            body: const Center(child: CircularProgressIndicator()),
          ),
          error: (_, _) => Scaffold(
            appBar: AppBar(title: const Text('工作详情')),
            body: Center(
              child: TextButton(
                onPressed: () => ref.invalidate(provider),
                child: const Text('工作详情读取失败，重试'),
              ),
            ),
          ),
          data: (group) => WorkOverviewDetailPage(
            group: group,
            initialSection: section,
            goalId: goalId,
            taskId: taskId,
            confirmations: confirmations,
            confirmationsUnavailable: pending.hasError && !pending.isLoading,
            localFiles: localFiles,
            onOpenConfirmations: () => context.push(
              Uri(
                path: SpbRoutes.confirmations,
                queryParameters: {'group': groupId},
              ).toString(),
            ),
            onOpenConversation: () => context.push(SpbRoutes.chat(groupId)),
            loadLatestTurn: () async {
              final turns = await ref
                  .read(chatApiProvider)
                  .listTurns(groupId, limit: 1);
              return turns.firstOrNull;
            },
            onOpenTurn: (turnId) =>
                context.push(SpbRoutes.chat(groupId, turn: turnId)),
            onReload: () => ref.refresh(provider.future).then<void>((_) {}),
            deliverablesBuilder: (context) => Consumer(
              builder: (context, ref, _) {
                final downloads = ref
                    .watch(downloadedFilePathsProvider(groupId))
                    .value;
                return GroupDeliverablesPanel(
                  groupId: groupId,
                  showLocalSource: true,
                  resolveLocalPath: (file) {
                    final local = downloads?[file.id];
                    return local != null &&
                            downloadedFileMatchesVersion(local.file, file)
                        ? local.path
                        : null;
                  },
                  title: '',
                  loadFiles: () => Future.microtask(
                    () =>
                        ref.refresh(groupDeliverablesProvider(groupId).future),
                  ),
                  onDownload: (file) =>
                      ref.read(downloadDeliverableProvider)(file),
                  onPreview: _AgentFilePreviewActions(ref, groupId).callbacks(),
                );
              },
            ),
          ),
        );
  }
}

class _AgentFilePreviewActions {
  const _AgentFilePreviewActions(this.ref, this.groupId);

  final WidgetRef ref;
  final String groupId;

  /// 预览能力打包（时间线卡片 / 交付物弹层**共用同一份**）。
  ///
  /// ## 为什么抽成方法
  ///
  /// 两个入口（`ConversationPage.onPreviewAgentFile` 与
  /// `GroupDeliverablesPanel.onPreview`）必须给出**同一套**能力：取字节、
  /// 缩略图占位、外部通道、地图跳转。各自内联一份构造的后果不是编译错误，
  /// 而是「时间线里能预览、交付物弹层里点预览没反应」这类只在真机上才
  /// 能看出的差异（判据同 `tools/check_wiring_parity.sh` 守的接线一致）。
  ///
  /// 每次调用返回新对象：卡片/面板都不比较回调 identity（只按文件身份判
  /// 是否重拉），故不需要缓存。
  AgentFilePreviewCallbacks callbacks() => AgentFilePreviewCallbacks(
    loadBytes: _loadAgentFileBytes,
    loadMedia: _loadAgentMedia,
    createMediaPlayer: ref.read(mediaPlaybackFactoryProvider),
    // 图片先出 256px 缩略图占位、原图到位后替换（两段式）。
    // 复用卡片内联那条缩略图链路，不额外发明尺寸。
    loadThumbnail: (file) => _loadAgentFileThumbnail(file),
    openExternal: _openAgentFileExternal,
    // map spec 的地点行：跳高德。移动端本就是「跳出去打开」的语义，
    // 故这里与 `openExternal` 用同一个 `url_launcher` 入口。
    openMapMarker: _openMapMarker,
  );

  Future<String?> _loadAgentMedia(
    AgentFileItem file,
    MediaFileCache cache,
  ) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return null;
    // 在 await 前捕获 API，退出页面后不再访问已释放的 WidgetRef。
    final ufs = ref.read(ufsApiProvider);
    final local = await _localAgentFilePath(
      file,
      agentFileDownloadEntry(file, groupId),
    );
    if (local != null) return local;
    if ((file.sizeBytes ?? 0) > cache.maxBytes) {
      throw const MediaCacheLimitException();
    }
    return cache.load(
      key: '$fileId:${file.contentRevision}',
      extension: fileExtensionOf(file.fileName),
      download: () async => (await ufs.downloadStream(fileId)).bytes,
    );
  }

  /// 拉取 agent 文件缩略图（仅图片类）。详见桌面端同名方法。
  Future<List<int>?> _loadAgentFileThumbnail(AgentFileItem file) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return null;
    return ref.read(ufsApiProvider).thumbnail(fileId);
  }

  /// 预览先读已下载的副本；本地不可读时再请求远端，不为预览额外落盘。
  Future<List<int>?> _loadAgentFileBytes(AgentFileItem file) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return null;
    final local = await _readLocalAgentFile(file);
    if (local != null) return local;
    final res = await ref.read(ufsApiProvider).downloadStream(fileId);
    if (res.notModified) return null;
    final builder = BytesBuilder(copy: false);
    var size = 0;
    await for (final chunk in res.bytes) {
      if (size + chunk.length > kMaxInlinePreviewBytes) return null;
      size += chunk.length;
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<List<int>?> _readLocalAgentFile(AgentFileItem file) async {
    final entry = agentFileDownloadEntry(file, groupId);
    final path = await _localAgentFilePath(file, entry);
    if (path == null) return null;
    final local = File(path);
    if (await local.length() > kMaxInlinePreviewBytes) return null;
    return local.readAsBytes();
  }

  Future<String?> _localAgentFilePath(
    AgentFileItem file,
    UfsFileEntry entry,
  ) async {
    try {
      final root = await ref.read(syncLocalRootProvider.future);
      if (root != null && root.trim().isNotEmpty) {
        final stateStore = ref.read(syncStateStoreProvider);
        final workspace = await stateStore.load(workspaceStateKey);
        final workspaceRel = resolveLocalDeliverablePath(
          workspace,
          groupId,
          entry.path,
        );
        if (workspaceRel != null &&
            syncedFileMatchesAgentRevision(
              workspace.files[workspaceRel]!,
              file,
            )) {
          final path = p.join(root, workspaceRel);
          if (await File(path).exists()) return path;
        }

        final singleGroup = await stateStore.load(groupId);
        final singleRel = resolveLocalDeliverablePath(
          singleGroup,
          groupId,
          entry.path,
          layout: DeliverableSyncLayout.singleGroup,
        );
        if (singleRel != null &&
            syncedFileMatchesAgentRevision(
              singleGroup.files[singleRel]!,
              file,
            )) {
          final path = p.join(root, singleRel);
          if (await File(path).exists()) return path;
        }
      }
    } on Object catch (e) {
      SpbLog.debug('读取移动端同步副本失败，继续查下载记录', {'error': '$e'});
    }
    return ref.read(downloadedFileStoreProvider).localPath(groupId, entry);
  }

  /// 在高德地图打开一个地点（map spec 的地点行，issue #12）。
  ///
  /// URL 拼接留在装配层（页面不掌握高德 URI 形状）；与
  /// `_openAgentFileExternal` 共用 `url_launcher`，只是目标域名不同。
  Future<bool> _openMapMarker(MapMarker marker) async {
    final url = Uri.parse(amapMarkerUrl(marker));
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on Object catch (e) {
      SpbLog.warn('打开高德地图失败', {'error': '$e'});
      return false;
    }
  }

  /// 在系统浏览器中打开 UFS 预览面（external 类）。
  ///
  /// 与桌面端的差异只有「用哪个打开器」：移动端用 `url_launcher` 而非
  /// `openInBrowser`（后者在 `spb_platform` 里只实现桌面三平台）。这与
  /// `onOpenLink` 的做法一致。
  ///
  /// 三条物理通道与判据**与桌面端完全相同**（判型在领域层的
  /// [resolveExternalPreviewChannel]，镜像小程序 `previewMode()`）：
  /// - html/xhtml/svg → 一次性预览会话（浏览器免登录）；
  /// - 图片/音视频/PDF → 媒体签名 URL（原生播放器带不了 `Authorization`）；
  /// - Office/压缩包/未知 → 旧预览页（需浏览器侧网关登录会话）。
  ///
  /// 各通道凭证都短期（ticket 2m / 媒体签名 30m），故每次点击现取、不缓存。
  ///
  /// URL 拼接同样留在装配层（页面不掌握 UFS 基地址与预览页路由）；ticket 与
  /// 媒体 URL 由服务端按 `PREVIEW_PUBLIC_BASE_URL` / `UFS_MEDIA_PUBLIC_BASE_URL`
  /// 生成，不在此拼。
  Future<bool> _openAgentFileExternal(AgentFileItem file) async {
    final fileId = file.ufsFileId;
    if (fileId == null || fileId.isEmpty || file.isDeleted) return false;
    final url = Uri.parse(await _agentFilePreviewUrl(file, fileId));
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on Object catch (e) {
      SpbLog.warn('打开 UFS 预览页失败', {'error': '$e'});
      return false;
    }
  }

  /// 解析预览入口地址：按通道建，失败回落旧预览页。
  Future<String> _agentFilePreviewUrl(AgentFileItem file, String fileId) async {
    final channel = resolveExternalPreviewChannel(
      mimeType: file.mimeType,
      fileName: file.relativePath.isEmpty ? file.fileName : file.relativePath,
    );
    try {
      final url = switch (channel) {
        ExternalPreviewChannel.htmlSession =>
          (await ref.read(ufsApiProvider).createPreviewSession(fileId)).url,
        ExternalPreviewChannel.mediaAccess => (await createPreviewMediaAccess(
          ref.read(ufsApiProvider),
          fileId: fileId,
          mimeType: file.mimeType,
          fileName: file.relativePath.isEmpty
              ? file.fileName
              : file.relativePath,
          sizeBytes: file.sizeBytes,
        )).url,
        ExternalPreviewChannel.legacyPreviewPage => _legacyAgentFilePreviewUrl(
          fileId,
        ),
      };
      // 服务端下发的 host 是**部署知识**（`UFS_PREVIEW_PUBLIC_BASE_URL` /
      // `UFS_MEDIA_PUBLIC_BASE_URL`），客户端不拼也不掌握备用域名。开页前探
      // 一次 TCP：不通就回落旧预览页（它挂在已被启动探测选中的 `ufsBaseUrl`
      // 上）。不探的话，用户只会在浏览器里看到一张死页面，而客户端拿到的
      // `openInBrowser` 返回值仍是 true。
      if (channel != ExternalPreviewChannel.legacyPreviewPage &&
          !await probeUrl(Uri.parse(url))) {
        SpbLog.info('预览域不可达，回落到旧预览页', {
          'file_id': fileId,
          'channel': channel.name,
          'host': Uri.parse(url).host,
        });
        return _legacyAgentFilePreviewUrl(fileId);
      }
      return url;
    } on Object catch (e) {
      SpbLog.info('预览通道不可用，回落到旧预览页', {
        'file_id': fileId,
        'channel': channel.name,
        'error': '$e',
      });
      return _legacyAgentFilePreviewUrl(fileId);
    }
  }

  /// 旧预览页：需要浏览器侧的网关登录会话（见 `docs/api-contract.md` §5.2）。
  String _legacyAgentFilePreviewUrl(String fileId) =>
      '${SpbEndpoints.current.ufsBaseUrl}/preview.html'
      '?file_id=${Uri.encodeQueryComponent(fileId)}';
}

/// 悬浮输入窗页面。
/// 工作列表页（小程序工作台）。
///
/// 点条目进入详情——workId 就是 group id。
class _WorksPage extends ConsumerWidget {
  const _WorksPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return WorksPage(
      loadWorks: ref.watch(loadMiniappWorksProvider),
      onOpenWork: (work) => context.push(SpbRoutes.work(work.id)),
      // 新建后直接进详情：新工作的标题是占位符「新会话」，列表里一堆同名条目
      // 看不出哪个是自己刚建的；进详情才能看到状态与进度。
      //
      // ## 为什么在这里导航，而不是在 WorksPage 内部
      //
      // 导航目标是装配层的事（与 `onOpenWork` 同一约定）。且本页拿到的是
      // `workId` 而非完整的 `MiniappWork`，页面内部造不出来。
      onCreateWork: () async {
        final workId = await ref.read(createMiniappWorkProvider)();
        // `push` 的 Future 在**目标路由 pop 时**才完成，不是导航完成时——
        // 等它会把本回调挂到用户返回为止。故显式 unawaited。
        if (context.mounted) unawaited(context.push(SpbRoutes.work(workId)));
        return workId;
      },
    );
  }
}

/// 工作详情页。
///
/// ## 为什么用 `family(workId)` 而不是在页面内部取
///
/// 六个注入点全部依赖 workId，若在页面内部从路由读，页面就得知道路由——那是
/// app 装配层的事。用 family 把它变成构造参数，页面保持纯注入（可测）。
///
/// 用 `context.push` 而非 `go`：详情是从列表**深入**的一层，返回应回到列表
/// 并保留滚动位置。
class _WorkDetailPage extends ConsumerWidget {
  const _WorkDetailPage({required this.workId});

  final String workId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return WorkDetailPage(
      loadDetail: ref.watch(loadMiniappWorkDetailProvider(workId)),
      loadEvents: ref.watch(loadMiniappWorkEventsProvider(workId)),
      loadArtifacts: ref.watch(loadMiniappArtifactsProvider(workId)),
      downloadArtifact: ref.watch(downloadMiniappArtifactProvider(workId)),
      saveArtifact: ref.watch(saveMiniappArtifactProvider),
      sendMessage: ref.watch(sendMiniappMessageProvider(workId)),
      complete: ref.watch(completeMiniappWorkProvider(workId)),
      stop: ref.watch(stopMiniappWorkProvider(workId)),
      resolveConfirmation: ref.watch(resolveMiniappConfirmationProvider),
      onUploadFile: ref.watch(uploadMiniappFileProvider(workId)),
    );
  }
}

/// 带附件的无归属输入窗。
///
/// ## 移动端为何也接入它
///
/// 移动端**没有**拖拽，但有系统文件选择器（`pickFilesForOverlay()` 走
/// `file_selector`，Android/iOS 均已实现），故「带附件提交」在手机上同样
/// 成立——而且手机上「拍照/选图再问」比桌面端更常见。
///
/// ## 为什么注入 `NoopDragDropCapability`
///
/// 不伪造拖拽能力：`desktop_drop` 在 Android/iOS 上不支持拖入，假装支持会
/// 让用户看到一个永远不触发的拖拽提示。空实现下页面**只少一个拖拽区**，
/// 「添加文件」按钮与附件列表完全照常（见 `OverlayQuickCapturePage` 的
/// `_pickFiles`）。
///
/// ## 为什么提交成功后不导航
///
/// enqueue 是异步投递（worker 消费后才建 turn），本页拿不到 groupId。
/// 与桌面端一致：结果由对话列表订阅 SSE 呈现。导航到「对话」列表让用户
/// 能立刻看到新对话出现。
class _OverlayQuickCapturePage extends ConsumerWidget {
  const _OverlayQuickCapturePage({this.handsFree = false});

  /// 免手模式只换布局与默认开麦；提交、语音会话与发送门控完全复用。
  final bool handsFree;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final useCase = ref.watch(quickCaptureEnqueueUseCaseProvider);
    final external = ref.watch(externalQuickCaptureProvider);
    final userId = ref.watch(currentUserIdProvider).value;
    // 助手页标题用的 agent 名称表；未加载完成时传 null（页面显示「助手」）。
    final agentNames = ref.watch(agentNamesProvider).value;
    if (external != null && !ref.watch(authStateProvider).isAuthenticated) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    void close() {
      if (external != null) {
        unawaited(ref.read(externalQuickCaptureBridgeProvider).finish());
      } else if (context.mounted) {
        if (context.canPop()) {
          context.pop();
        } else {
          context.go(SpbRoutes.conversations);
        }
      }
    }

    var capture = external;
    if (external?.readClipboard == true) {
      final clipboard = ref.watch(quickCaptureClipboardProvider);
      if (clipboard.isLoading) {
        // 先绘制首帧，让 Android 获得焦点；不能在 main 的 load 中等待剪贴板。
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) close();
          },
          child: Scaffold(
            appBar: AppBar(
              title: const Text('快速对话'),
              leading: IconButton(
                tooltip: '关闭',
                onPressed: close,
                icon: const Icon(Icons.close),
              ),
            ),
            body: const Center(child: CircularProgressIndicator()),
          ),
        );
      }
      capture =
          clipboard.value ??
          const ExternalQuickCapture(
            text: '',
            files: [],
            error: '无法读取剪贴板，请长按输入框粘贴，或直接输入。',
          );
    }

    final foreground = ref.watch(appForegroundProvider);
    if (handsFree) {
      return AssistantPage(
        voiceActivation: ref.watch(voiceActivationProvider),
        // 决策只产出候选：是否发送仍由页面/领域资格决定（V2 不自动发送）。
        voiceDecide: ref.watch(voiceDecisionApiProvider).decide,
        voiceEdit: ref.watch(voiceDraftEditApiProvider).edit,
        // 可取消注入：离页/停止/切账号/手改草稿时真正中止在途请求。
        voiceDecideCancellable: cancellableVoiceDecide(
          ref.watch(voiceDecisionApiProvider),
        ),
        voiceEditCancellable: cancellableVoiceDraftEdit(
          ref.watch(voiceDraftEditApiProvider),
        ),
        // 移动端用 `push` 压一层设置页，本页（连同草稿）仍在栈上，
        // 故声明「打开设置不会弄丢草稿」，不弹无意义的丢弃确认框。
        settingsDiscardsDraft: false,
        // 快捷入口（长按图标 / 桌面小组件）投来的「录一条语音命令」意图：
        // 由本页开麦并负责整个命令模式，见 `VoiceCommandIntent` 的说明。
        commandIntent: ref.watch(voiceCommandIntentProvider),
        handsFreeWakeIntent: handsFree
            ? ref.watch(handsFreeWakeIntentProvider)
            : null,
        onOpenSettings: () async {
          if (!context.mounted) return;
          // `push` 的 Future 在设置页 pop 时才完成，等它会把命令模式挂到用户返回为止。
          unawaited(context.push(SpbRoutes.settings));
        },
        onOpenHandsFree: handsFree || external != null
            ? null
            : () {
                if (context.canPop()) {
                  context.pushReplacement(SpbRoutes.handsFree);
                } else {
                  context.go(SpbRoutes.handsFree);
                }
              },
        initialText: capture?.text ?? '',
        initialFiles: capture?.files ?? const [],
        initialError: capture?.error,
        submit:
            ({
              required input,
              required attachments,
              onUploadProgress,
              attempt,
              canEnqueue,
            }) => useCase.submit(
              input: input,
              attachments: attachments,
              onUploadProgress: onUploadProgress,
              attempt: attempt,
              canEnqueue: canEnqueue,
              requireAllAttachments: external != null,
            ),
        submissionStore: ref.watch(submissionAttemptStoreProvider),
        submissionAccountId: () => ref.read(currentUserIdProvider).value ?? '',
        submissionActive: () => foreground.isForeground,
        voiceSendSettings: ref.watch(voiceSendSettingsProvider),
        handsFreeTtsEnabled:
            ref
                .watch(voiceSendPreferencesProvider)
                .value
                ?.handsFreeTtsEnabled ??
            false,
        onHandsFreeTtsChanged: (enabled) => ref
            .read(voiceSendPreferencesProvider.notifier)
            .setHandsFreeTtsEnabled(enabled),
        // 免手页始终观察已受理请求的正文；开启播报时随提交请求启用目标群 TTS。
        loadTurns: HandsFreeTurnLoader(api: ref.read(chatApiProvider)).call,
        createVoiceReply: !handsFree || userId == null || userId.isEmpty
            ? null
            : () {
                final stream = ref.read(chatStreamControllerProvider(userId));
                return QuickCaptureVoiceReply(
                  api: ref.read(chatApiProvider),
                  userId: userId,
                  frames: ref.read(sseClientProvider).frames,
                  ensureConnected: stream.ensureConnected,
                );
              },
        loadVoiceReplyMedia: (file, cache) => loadAgentMediaFromUfs(
          ufs: ref.read(ufsApiProvider),
          file: file,
          cache: cache,
        ),
        createVoiceReplyPlayer: ref.watch(mediaPlaybackFactoryProvider),
        screenAwake: ref.watch(screenAwakeProvider),
        // 助手页标题里的 agent 名：服务端 group 列表不带名字，名称表在装配层。
        // 只在轮次绑定后才有 agent_id，未知名时页面显示中性的「助手」。
        agentNameOf: agentNames == null ? null : (id) => agentNames[id],
        autoStartVoice: handsFree,
        dragDrop: ref.watch(dragDropCapabilityProvider),
        onClose: close,
      );
    }
    return OverlayQuickCapturePage(
      voiceActivation: ref.watch(voiceActivationProvider),
      // 决策只产出候选：是否发送仍由页面/领域资格决定（V2 不自动发送）。
      voiceDecide: ref.watch(voiceDecisionApiProvider).decide,
      voiceEdit: ref.watch(voiceDraftEditApiProvider).edit,
      // 可取消注入：离页/停止/切账号/手改草稿时真正中止在途请求。
      voiceDecideCancellable: cancellableVoiceDecide(
        ref.watch(voiceDecisionApiProvider),
      ),
      voiceEditCancellable: cancellableVoiceDraftEdit(
        ref.watch(voiceDraftEditApiProvider),
      ),
      // 移动端用 `push` 压一层设置页，本页（连同草稿）仍在栈上，
      // 故声明「打开设置不会弄丢草稿」，不弹无意义的丢弃确认框。
      settingsDiscardsDraft: false,
      // 快捷入口（长按图标 / 桌面小组件）投来的「录一条语音命令」意图：
      // 由本页开麦并负责整个命令模式，见 `VoiceCommandIntent` 的说明。
      commandIntent: ref.watch(voiceCommandIntentProvider),
      handsFreeWakeIntent: handsFree
          ? ref.watch(handsFreeWakeIntentProvider)
          : null,
      onOpenSettings: () async {
        if (!context.mounted) return;
        // `push` 的 Future 在设置页 pop 时才完成，等它会把命令模式挂到用户返回为止。
        unawaited(context.push(SpbRoutes.settings));
      },
      onOpenHandsFree: handsFree || external != null
          ? null
          : () {
              if (context.canPop()) {
                context.pushReplacement(SpbRoutes.handsFree);
              } else {
                context.go(SpbRoutes.handsFree);
              }
            },
      initialText: capture?.text ?? '',
      initialFiles: capture?.files ?? const [],
      initialError: capture?.error,
      submit:
          ({
            required input,
            required attachments,
            onUploadProgress,
            attempt,
            canEnqueue,
          }) => useCase.submit(
            input: input,
            attachments: attachments,
            onUploadProgress: onUploadProgress,
            attempt: attempt,
            canEnqueue: canEnqueue,
            requireAllAttachments: external != null,
          ),
      submissionStore: ref.watch(submissionAttemptStoreProvider),
      submissionAccountId: () => ref.read(currentUserIdProvider).value ?? '',
      submissionActive: () => foreground.isForeground,
      voiceSendSettings: ref.watch(voiceSendSettingsProvider),
      handsFreeTtsEnabled:
          ref.watch(voiceSendPreferencesProvider).value?.handsFreeTtsEnabled ??
          false,
      onHandsFreeTtsChanged: (enabled) => ref
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeTtsEnabled(enabled),
      // 免手页始终观察已受理请求的正文；开启播报时随提交请求启用目标群 TTS。
      loadTurns: HandsFreeTurnLoader(api: ref.read(chatApiProvider)).call,
      createVoiceReply: !handsFree || userId == null || userId.isEmpty
          ? null
          : () {
              final stream = ref.read(chatStreamControllerProvider(userId));
              return QuickCaptureVoiceReply(
                api: ref.read(chatApiProvider),
                userId: userId,
                frames: ref.read(sseClientProvider).frames,
                ensureConnected: stream.ensureConnected,
              );
            },
      loadVoiceReplyMedia: (file, cache) => loadAgentMediaFromUfs(
        ufs: ref.read(ufsApiProvider),
        file: file,
        cache: cache,
      ),
      createVoiceReplyPlayer: ref.watch(mediaPlaybackFactoryProvider),
      screenAwake: ref.watch(screenAwakeProvider),
      // 助手页标题里的 agent 名：服务端 group 列表不带名字，名称表在装配层。
      // 只在轮次绑定后才有 agent_id，未知名时页面显示中性的「助手」。
      agentNameOf: agentNames == null ? null : (id) => agentNames[id],
      autoStartVoice: handsFree,
      dragDrop: ref.watch(dragDropCapabilityProvider),
      onClose: close,
    );
  }
}

/// 在系统浏览器中打开归档结项站点。
///
/// 与桌面端 `_openSnapshotSite` 同一套 URL 补全规则（相对路径按 origin 拼），
/// 差异只在跳转方式：移动端用 `url_launcher`（`spb_platform` 的
/// `openInBrowser` 只实现桌面三平台，与 `_openAgentFileExternal` 同理）。
Future<bool> _openSnapshotSite(ArchiveSnapshot snapshot) async {
  final raw = snapshot.site.accessUrl;
  if (raw == null || raw.isEmpty) return false;
  final url = resolveArchiveSiteUrl(
    raw,
    ufsBaseUrl: SpbEndpoints.current.ufsBaseUrl,
  );
  if (url == null) return false;
  try {
    return await launchUrl(url, mode: LaunchMode.externalApplication);
  } on Object catch (e) {
    SpbLog.warn('打开结项站点失败', {'error': '$e'});
    return false;
  }
}

/// 在系统浏览器中打开 IdP 的「账号安全」页（Passkey / 双因素认证）。
///
/// ## 为什么是浏览器而不是 App 内的 passkey 注册
///
/// passkey 的信任根是 **RP 域名**（生产 `dever.atjog.com`）。浏览器里 origin
/// 天然就是它；App 内直连平台原生 API（Android Credential Manager /
/// iOS ASAuthorization）还要求域名归属证明（`assetlinks.json` 里的签名证书
/// 指纹、associated domains + Apple 团队 ID），且 clientData 的 origin 会变成
/// `android:apk-key-hash:…` 这类 opaque 值、需要服务端逐条放行。前置齐备前
/// 硬做只会得到一个「点了没反应」的入口。追踪见 id-provider#12 的后续 issue。
///
/// 用 `LaunchMode.externalApplication`（系统浏览器）而**不是**应用内 WebView：
/// WebView 里没有平台认证器，passkey 的 ceremony 根本无法完成——这正是本入口
/// 必须跳出去的原因（与 `_openSnapshotSite` 同一模式）。
Future<bool> _openAccountSecurityPage() async {
  final url = SpbEnv.accountSecurityUrl;
  if (url == null) {
    // issuer 未配置的自定义构建：入口本不该展示，走到这里是装配层漏检。
    SpbLog.warn('账号安全页不可用：SPB_OIDC_ISSUER 未配置');
    return false;
  }
  try {
    return await launchUrl(url, mode: LaunchMode.externalApplication);
  } on Object catch (e) {
    SpbLog.warn('打开账号安全页失败', {'error': '$e'});
    return false;
  }
}

/// 保存快照下载的字节到本地。
///
/// 移动端没有「另存为」对话框（`file_selector` 的 `getSaveLocation` 在
/// Android/iOS 未实现），故与 `_downloadAgentFile` 同一做法：落到应用支持
/// 目录，用户通过系统文件管理器或分享面板取用。
///
/// 布局 `downloads/archive/<文件名>`：与 `downloads/agent/` 分开（前者是
/// 历史存档，后者是工作产物）。
Future<void> _saveSnapshotFile(String fileName, List<int> bytes) async {
  // 只取 basename，杜绝 `../` 穿越（即便上游已清洗）。
  final safe = p.basename(fileName);
  if (safe.isEmpty || safe == '.' || safe == '..') {
    throw ArgumentError('非法的文件名：$fileName');
  }
  final dir = await getApplicationSupportDirectory();
  final root = Directory(p.join(dir.path, 'downloads', 'archive'));
  if (!await root.exists()) await root.create(recursive: true);
  await File(p.join(root.path, safe)).writeAsBytes(bytes, flush: true);
}
