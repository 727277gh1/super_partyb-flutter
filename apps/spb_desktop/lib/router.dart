import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';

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
import 'pages/shortcuts_page.dart';
import 'pages/work/work_host_pages.dart';
import 'pages/work/work_overview_host_page.dart';
import 'routing/route_paths.dart';
import 'shell/desktop_shell.dart';

export 'routing/route_paths.dart';

/// 桌面端路由表。
///
/// ## 布局形态：不用 StatefulShellRoute
///
/// 桌面端是「列表 + 内容」两栏布局，侧边栏只是**布局**而非独立导航栈。
/// 引入 `StatefulShellRoute` 反而让「点列表项切换对话」多一层 navigator，
/// 且需要处理分支间状态同步。见 `docs/flutter-component-research.md` §1.2
/// 的采纳结论。
///
/// ## 对话页为什么走 path 参数而不是 query
///
/// `/chat/:groupId` 让 URL 可分享、可深链，也让「返回上一个对话」有历史语义。
GoRouter createDesktopRouter({Listenable? refreshListenable}) {
  return GoRouter(
    initialLocation: SpbRoutes.workOverview,
    routes: buildDesktopRoutes(),
    redirect: buildAuthRedirect(fallbackRoute: SpbRoutes.workOverview),
    refreshListenable: refreshListenable,
  );
}

/// 未认证重定向守卫。
///
/// ## 为什么用 `redirect` 而不是在每个页面里判断
///
/// 把守卫放在路由层，意味着「未认证」这件事**只有一个判定点**。若散在各页面
/// 里判断，新增页面时总会漏掉一处，表现为「未登录也能进某个页面，然后在里面
/// 报一堆 401」。
///
/// ## 为什么要跳过 [AuthStatus.unknown]
///
/// 读取凭证是异步的（安全存储要走平台通道）。启动瞬间状态是 [AuthStatus.unknown]：
/// 此时若重定向到登录页，已登录用户会看到登录页闪一下；若放行，未登录用户
/// 会先看到主界面再被踢走。故 unknown 时**不重定向**，由 `refreshListenable`
/// 在判定完成后再次触发本守卫。
///
/// [authState] 为 null 表示**未接入认证**（如未 override provider 的旧测试）：
/// 此时一律放行，避免把「还没接认证」变成「所有人都进不去」。
GoRouterRedirect buildAuthRedirect({
  String fallbackRoute = SpbRoutes.home,
  AuthState Function()? authState,
}) {
  return (context, state) {
    final auth = authState?.call() ?? _authStateFromContext(context);
    if (auth == null || auth.status == AuthStatus.unknown) return null;

    return resolveAuthRedirect(
      authenticated: auth.isAuthenticated,
      matchedLocation: state.matchedLocation,
      // `from` 带 query：只回写 path 会让登录后落到丢掉查询参数的页面
      // （`/settings?tab=sync` 会变回「通用」标签）。理由与移动端同名注释一致。
      targetLocation: _targetLocation(state.uri),
      fromRaw: state.uri.queryParameters['from'],
      loginRoute: SpbRoutes.login,
      fallbackRoute: fallbackRoute,
    );
  };
}

/// 把 [uri] 折成「站内 location」：path 带上 query（有的话）。
///
/// 供认证守卫作为 `from` 的完整目标；不包含 scheme/host，因为 `from` 只接受
/// 站内路径（否则它就是开放重定向入口）。
String _targetLocation(Uri uri) =>
    uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;

/// 认证守卫的**纯决策函数**（不碰 `BuildContext` / Riverpod）。
///
/// ## 为什么把决策抽出来单测，而不是只测路由的最终落点
///
/// 守卫本体要 `BuildContext` 与 Riverpod 容器，只能通过 widget 测试观察
/// 「最终停在哪个路由」。但 go_router 对**匹配不到任何路由**的跳转目标会
/// **静默回落**——于是「白名单校验失效，把 `https://evil.com` 放了过去」与
/// 「校验生效，回落到首页」在 widget 测试里表现得**完全一样**（实测：删掉
/// 校验后集成测试仍然全绿）。安全边界必须能被精确断言，故抽成本函数。
///
/// 返回值语义与 go_router 的 `redirect` 一致：`null` = 放行（不做重定向）。
///
/// ## 为什么回跳必须在守卫里做，而不是在登录页里 `context.go`
///
/// 登录成功那一刻 `authState` 变为 authenticated，`refreshListenable`
/// 会重跑本守卫。若这里无条件返回首页，用户会在登录页 builder 有机会执行
/// 之前就被送走——`from` 永远没机会生效（这正是修复前的状态：参数被写入
/// 却无人读取）。
///
/// 反过来把回跳放在登录页的按钮回调里同样是错的：那会与守卫竞争（两个
/// 重定向源抢同一次导航），且「已认证用户带着 `from` 直接打开 /login」
/// （刷新页面、旧书签）这条路径拿不到回跳。守卫是唯一的判定点。
///
/// ## `from` 的校验是安全边界，不是可选健壮性
///
/// `from` 来自 URL query，是**完全由用户控制的输入**。若直接拿去跳转，
/// 应用就成了开放重定向（open redirect）跳板：
///
/// - `from=https://evil.com` —— 绝对 URL，登录后直接落到钓鱼站；
/// - `from=//evil.com` —— **协议相对 URL**（RFC 3986 §4.2），解析结果同样是
///   `https://evil.com`。只判「以 `/` 开头」会把它放过去，所以必须单独挡。
///
/// 攻击面在于「用户被诱导点一个看起来是本站的链接」，登录完成后地址栏是
/// 真的外站，而用户刚在真正的本站输入过凭证——这正是钓鱼需要的信任转移。
///
/// 另外拒绝 `from == loginRoute`：那会让「已认证访问 /login」这条分支把用户
/// 重定向回 /login，go_router 检测到重定向环会抛异常；「回跳到登录页」本身
/// 也没有语义。
///
/// 非法值一律回落到 [fallbackRoute]，**静默丢弃而不是报错**：用户只是想
/// 登录，不该因为一个被篡改的参数而看到错误页。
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
    // 记住原本要去的页面，登录成功后回跳（go_router 的 `from` 约定）。
    // [targetLocation] 带着 query（`matchedLocation` 只有 path），缺它会在
    // 回跳后丢掉查询参数（移动端扫码确认页的 scene 就是靠它）。
    final target = targetLocation ?? matchedLocation;
    return '$loginRoute?from=${Uri.encodeComponent(target)}';
  }

  if (goingToLogin) return _safeFrom(fromRaw, loginRoute) ?? fallbackRoute;
  return null;
}

/// 校验 `from` 是否为可安全回跳的站内路径，非法返回 null。
///
/// 规则见 [resolveAuthRedirect] 的说明（开放重定向防护 + 重定向环防护）。
String? _safeFrom(String? raw, String loginRoute) {
  if (raw == null || raw.isEmpty) return null;
  if (!raw.startsWith('/')) return null;
  // `//host` 是协议相对 URL，必须挡掉。
  if (raw.startsWith('//')) return null;
  // 回跳到登录页自身会构成重定向环。
  if (raw == loginRoute) return null;
  return raw;
}

/// 从 `BuildContext` 读认证状态。
///
/// 用 `ProviderScope.containerOf(context, listen: false)` 而非在守卫签名里
/// 拿 `ref`：go_router 的 `redirect` 签名只有 `(context, state)`，没有 ref。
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

/// 桌面端路由表（不含 `GoRouter` 实例）。
///
/// 独立导出供测试构造自己的 `GoRouter`（测试需要指定 `initialLocation`
/// 并在 pumpWidget 前拿到实例以主动导航）。
///
/// ## 为什么全部用 `pageBuilder` + [desktopPage]（**无过渡**）
///
/// ## 转场：内容区淡入 + 微位移（不是全窗缩放）
///
/// 早先这里是无条件 `NoTransitionPage`（§6.96）：为了避开 Windows 默认
/// `ZoomPageTransitionsBuilder` 的**整页离屏快照 + 每帧整窗缩放混合**（450ms，
/// 每帧都脏整窗），把所有转场一起删了。但 §6.96 的「传输层」补充已经用真机
/// 读数反驳了 WARP 假设（`raster=7.3ms` 属硬件光栅正常水平），且 #110/#112
/// 已标记 not-doing。也就是说：**被删掉的转场的依据已不成立**。
///
/// 恢复的不是原过渡，而是成本结构不同的那一档：
///
/// - `FadeTransition` + 极小位移（合成层，**不做**整页离屏快照、**不做**缩放、
///   **不做** scrim 逐像素混合）——这三点才是原过渡贵的根；
/// - 时长取 `SpbDuration.fast`（150ms，比原 450ms 短两三分之二）；
/// - 减少动效（`SpbMotion.reduceMotion`）时直接返回 child（一帧到位）。
///
/// 远端会话（`SpbMotionTier.reduced`）回退到轻量档：单页淡入 + 微位移，
/// 不做双页混合（`SpbMotion.allowExpressiveMotion` 为 false）；
/// 本机全量档走 shared-axis X（进入页从右滑入 + 淡入，退出页向左轻移 + 微暗）。
/// 两档都只走合成层，也都不关一次性过渡。
///
/// 反证：只要有一条路由回退到 `builder:`，那条用例就会拿到 450ms 的
/// `transitionDuration`（Windows 缩放过渡的实际时长，实测值）而变红。
///
/// ## 为什么移动端不跟着改
///
/// 移动端的左右滑入是**平台约定**（Android/iOS 用户靠它判断层级关系），且它
/// 走的是真正的 GPU 合成。这边只改桌面端。
List<RouteBase> buildDesktopRoutes() {
  return [
    GoRoute(
      path: SpbRoutes.login,
      pageBuilder: (context, state) =>
          desktopPage(state, const LoginHostPage()),
    ),
    // 桌面壳：ShellRoute 把侧栏摆在路由页面外层，页面切换时侧栏常驻。
    //
    // ## 为什么不是 StatefulShellRoute
    //
    // 那会给每个分支建独立 Navigator 与状态，而这里**只有一个**导航栈：
    // 侧栏是「跳到某个顶层目的地」，不是「切到某个 tab」。
    ShellRoute(
      // 外壳页**不播转场**：它是常驻框架，动的是里面那一页。默认的
      // `MaterialPage` 在 Windows 上会拿到 450ms 的 Zoom 转场（整窗缩放 +
      // 离屏快照），正是 `desktopPage` 要躲的成本。
      pageBuilder: (context, state, child) => NoTransitionPage<void>(
        key: state.pageKey,
        child: DesktopShell(location: state.uri, child: child),
      ),
      routes: [
        GoRoute(
          path: SpbRoutes.home,
          pageBuilder: (context, state) {
            final delegate = GoRouter.of(context).routerDelegate;
            // 子路由和移动端 tab 会保留列表实例；用当前落点识别真正返回列表。
            return desktopPage(
              state,
              ListenableBuilder(
                listenable: delegate,
                builder: (context, _) => ConversationListHostPage(
                  isActive: delegate.state.uri.path == SpbRoutes.home,
                  showWorkOverview: state.uri.queryParameters['view'] == 'work',
                ),
              ),
            );
          },
          routes: [
            GoRoute(
              path: 'chat/:groupId',
              pageBuilder: (context, state) {
                final groupId = state.pathParameters['groupId'] ?? '';
                final extra = state.extra;
                return desktopPage(
                  state,
                  DesktopConversationLayout(
                    groupId: groupId,
                    initialGroups: extra is ConversationSwitcherSnapshot
                        ? extra
                        : null,
                    child: ChatHostPage(
                      groupId: groupId,
                      anchorTurnId: normalizeTurnAnchor(
                        state.uri.queryParameters[kTurnAnchorParam],
                      ),
                    ),
                  ),
                );
              },
            ),
            GoRoute(
              path: 'search',
              pageBuilder: (context, state) => desktopPage(
                state,
                SearchHostPage(
                  initialQuery: state.uri.queryParameters['q'] ?? '',
                ),
              ),
            ),
            GoRoute(
              path: 'confirmations',
              pageBuilder: (context, state) => desktopPage(
                state,
                PendingConfirmationsHostPage(
                  confirmationId: state.uri.queryParameters['id'],
                  groupId: state.uri.queryParameters['group'],
                ),
              ),
            ),
            GoRoute(
              path: 'work-overview',
              redirect: (context, state) => SpbRoutes.workOverview,
            ),
            GoRoute(
              path: 'work-overview/:groupId',
              pageBuilder: (context, state) =>
                  desktopPage(state, _workOverviewDetail(state)),
            ),
            GoRoute(
              path: 'my-turns',
              pageBuilder: (context, state) =>
                  desktopPage(state, const RecentTurnsHostPage()),
            ),
            GoRoute(
              path: 'habits',
              pageBuilder: (context, state) =>
                  desktopPage(state, const HabitsHostPage()),
            ),
            GoRoute(
              path: 'memories',
              pageBuilder: (context, state) =>
                  desktopPage(state, const MemoryHostPage()),
            ),
            GoRoute(
              path: 'twin',
              pageBuilder: (context, state) =>
                  desktopPage(state, const TwinHostPage()),
            ),
            GoRoute(
              path: 'settings',
              pageBuilder: (context, state) => desktopPage(
                state,
                SettingsHostPage(
                  initialTab: _settingsTabFromQuery(state),
                  caseRef: state.uri.queryParameters['case_ref'],
                ),
              ),
              routes: [
                GoRoute(
                  path: 'notices',
                  pageBuilder: (context, state) => desktopPage(
                    state,
                    Consumer(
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
                ),
                // 旧「交付物同步页」的兼容重定向：跑同步的区块已并入设置页的
                // 「交付物同步」标签（历史与理由见 [SettingsTab] 文档）。
                GoRoute(
                  path: 'sync',
                  redirect: (context, state) => SpbRoutes.settingsSyncTab,
                ),
              ],
            ),
            // 小程序工作台：与移动端同路径。两条路由**不会互相抢匹配**
            // （`/miniapp/works` 是 2 段，`/miniapp/works/:workId` 是 3 段，
            // 段数不同），故不依赖声明顺序——移动端有回归用例守着同一结论。
            GoRoute(
              path: 'miniapp/works',
              pageBuilder: (context, state) =>
                  desktopPage(state, const WorksHostPage()),
            ),
            GoRoute(
              path: 'miniapp/works/:workId',
              pageBuilder: (context, state) => desktopPage(
                state,
                WorkDetailHostPage(
                  workId: state.pathParameters['workId'] ?? '',
                ),
              ),
            ),
            // 个人助手：在壳内（侧栏可达）。它同时是免手悬浮窗的页面：
            // 420×640 的悬浮形态由 DesktopShell 按窗口宽度隐藏侧栏，主窗则
            // 常驻侧栏。
            GoRoute(
              path: '/hands-free',
              pageBuilder: (context, state) => desktopPage(
                state,
                const QuickCaptureHostPage(handsFree: true),
              ),
            ),
          ],
        ),
      ],
    ),
    GoRoute(
      path: '/overlay',
      pageBuilder: (context, state) =>
          desktopPage(state, const QuickCaptureHostPage()),
    ),

    // 键盘快捷键速查：F1 打开。
    GoRoute(
      path: '/shortcuts',
      pageBuilder: (context, state) =>
          desktopPage(state, const ShortcutsPage()),
    ),
  ];
}

/// 桌面端的页面载体：**短促淡入 + 微位移**（不是零时长，也不是全窗缩放）。
///
/// 成本结构与 `ZoomPageTransitionsBuilder` 的区别见 [buildDesktopRoutes]：
/// 只做合成层的 opacity/transform，不做整页离屏快照与整窗混合。
///
/// `key` 必须用 `state.pageKey`：它由 go_router 按 location 生成，决定了
/// 「换个对话 = 换页面」；自己生成 key 会让切对话时复用同一个 route，页面的
/// `initState` 不再重跑（表现为「点了没反应」）。
Page<void> desktopPage(GoRouterState state, Widget child) =>
    CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: SpbDuration.fast,
      reverseTransitionDuration: SpbDuration.fast,
      transitionsBuilder: desktopTransitionBuilder,
      child: child,
    );

/// 桌面页面转场的实现：**shared-axis X + 淡入**（本机）/ **淡入 + 微位移**（降档）。
///
/// - 系统「减少动效」：原样返回 child（一帧到位）；
/// - 远端降档（`SpbMotionTier.reduced`）：单页淡入 + 12px 竖微位移，只一层合成；
/// - 本机全量档：进入页从右滑入 + 淡入，退出页向左轻移 + 微暗，两页沿同一
///   横轴交接（shared-axis X）。只包 `FadeTransition` / `SlideTransition`，
///   不做整页离屏快照、不做缩放。
///
/// 独立成函数而不是内联，是为了让 `router_transitions_test.dart` 能直接断言
/// 「减少动效时原样返回 child」与「降档回退到单页淡入」——那些没法从 widget
/// 树里可靠地读出来（页面自己可能也有 `FadeTransition`）。
Widget desktopTransitionBuilder(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  if (SpbMotion.reduceMotion(context)) return child;
  final curved = CurvedAnimation(
    parent: animation,
    curve: SpbCurves.standard,
    reverseCurve: SpbCurves.exit,
  );
  // 降档：短促淡入 + 竖微位移（单页合成，不做双页混合）。
  if (!SpbMotion.allowExpressiveMotion(context)) {
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.012),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
  // 本机全量：shared-axis X。只走合成层（opacity / transform）。
  final outgoing = CurvedAnimation(
    parent: secondaryAnimation,
    curve: SpbCurves.standard,
    reverseCurve: SpbCurves.exit,
  );
  return SlideTransition(
    position: Tween<Offset>(
      begin: Offset.zero,
      end: const Offset(-0.008, 0),
    ).animate(outgoing),
    child: FadeTransition(
      opacity: Tween<double>(begin: 1, end: 0.86).animate(outgoing),
      child: FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0.02, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      ),
    ),
  );
}

/// 解析设置页路由的 `?tab=` 参数。
///
/// 只有 `tab=sync` 有意义；未知值一律回「通用」——把打错的参数变成
/// 「落在第一个标签」比拋异常更符合路由参数的宽容语义。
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
