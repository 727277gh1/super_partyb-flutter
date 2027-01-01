/// 顶层导航目的地（两端共用一份定义）。
///
/// ## 为什么从两端各自的导航表上提到这里
///
/// 桌面侧栏（`desktopNavDestinations`）与移动抽屉（`mobileNavDestinations`）
/// 此前各写一份 id / 文案 / 图标 / 路由，已经漂移过：工作概览只在移动端有、
/// 同一个 `/miniapp/works` 一端叫「工作台」一端叫「小程序」、分组只在移动端。
/// 漂移的后果不是编译错误，而是「同一功能在两端叫两个名字 / 一端没有入口」，
/// 只有人肉比对才能发现。
///
/// 现在 id、文案、图标、路由、分组只在 [spbTopLevelDestinations] 定义一次；
/// 平台差异只留 [SpbTopLevelDestination.push]（移动端整屏页压栈语义，桌面侧栏
/// 常驻不需要）与外壳语法。
///
/// ## 路由字面量
///
/// [SpbNavRoutes] 是这些路径的唯一真源，两端 `SpbRoutes` 的同名常量直接引用
/// 它——否则「共享表用一套字面量、路由表用另一套」只是把漂移挪了个位置。
library;

import 'package:flutter/material.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_ui/spb_ui.dart';

/// 顶层导航用到的站内路由（两端共用）。
class SpbNavRoutes {
  const SpbNavRoutes._();

  static const home = '/';
  static const workOverview = '/?view=work';
  static const confirmations = '/confirmations';
  static const myTurns = '/my-turns';
  static const habits = '/habits';
  static const memories = '/memories';
  static const twin = '/twin';
  static const works = '/miniapp/works';
  static const handsFree = '/hands-free';
  static const settings = '/settings';

  /// 全局搜索（搜消息正文，不是对话标题）。
  ///
  /// **不在导航表里**：它是对话列表 / 工作概览 AppBar 的常驻动作（两端的
  /// `group-list-search` 图标），不是顶层目的地。抽屉/侧栏再放一份等于同屏
  /// 两个「搜索」，而搜索本身是对话的衍生视图——返回即回列表。
  static const search = '/search';
}

/// 顶层导航目的地的稳定 id（选中判定与回调都按 id 比对，不用 index）。
const spbNavChats = 'chats';
const spbNavConfirmations = 'confirmations';
const spbNavMyTurns = 'myTurns';
const spbNavWorkOverview = 'workOverview';
const spbNavWorks = 'works';
const spbNavHabits = 'habits';
const spbNavMemories = 'memories';
const spbNavTwin = 'twin';
const spbNavAssistant = 'assistant';
const spbNavSettings = 'settings';

/// 侧栏/抽屉分组标题。
const spbNavGroupConversations = '会话';
const spbNavGroupWork = '工作';
const spbNavGroupAssistant = '助手';
const spbNavGroupSystem = '其他';

/// 一个顶层导航目的地。
@immutable
class SpbTopLevelDestination {
  const SpbTopLevelDestination({
    required this.id,
    required this.label,
    required this.icon,
    required this.route,
    required this.group,
    this.push = false,
  });

  /// 稳定标识（选中判定与回调都按它比对，不用 index）。
  final String id;

  /// 文案（折叠成窄轨时进 tooltip / 无障碍标签）。
  final String label;

  final IconData icon;

  /// 点击后跳转的站内路由。
  final String route;

  /// 分组标题（会话 / 工作 / 助手 / 其他）。
  final String group;

  /// 移动端点击后是否用 `push` 压栈（默认 `false` 用 `go`）。
  ///
  /// ## 为什么不能一律 `go`
  ///
  /// `/` 的子路由（待确认 / 我的轮次 / 习惯 / 记忆 / 孪生）`go` 后天然是
  /// 「列表 + 当前页」两页栈，AppBar 自动出现返回键。但不在 `/` 之下的整屏
  /// 功能页（设置、工作台、个人助手）`go` 会把栈换成**只有这一页**：返回键
  /// 消失，用户会卡在一个既不能返回也开不了抽屉的页面上。
  ///
  /// 用 `push` 压一层，返回即回进入前那一页（通常是列表），与 §6.115
  /// 「整屏功能页用 push」一致。桌面侧栏常驻，所有目的地一律 `go`，不读本字段。
  final bool push;
}

/// 两端共用的顶层导航目的地（顺序即侧栏/抽屉顺序）。
///
/// 搜索不在此表：它是对话列表 / 工作概览 AppBar 的常驻动作（见
/// [SpbNavRoutes.search]）。
const spbTopLevelDestinations = <SpbTopLevelDestination>[
  SpbTopLevelDestination(
    id: spbNavChats,
    label: '对话',
    icon: Icons.forum_outlined,
    route: SpbNavRoutes.home,
    group: spbNavGroupConversations,
  ),
  SpbTopLevelDestination(
    id: spbNavConfirmations,
    label: '待确认',
    icon: Icons.pending_actions_outlined,
    route: SpbNavRoutes.confirmations,
    group: spbNavGroupConversations,
  ),
  SpbTopLevelDestination(
    id: spbNavMyTurns,
    label: '我的轮次',
    icon: Icons.history,
    route: SpbNavRoutes.myTurns,
    group: spbNavGroupConversations,
  ),
  SpbTopLevelDestination(
    id: spbNavWorkOverview,
    label: '工作概览',
    icon: Icons.dashboard_outlined,
    route: SpbNavRoutes.workOverview,
    group: spbNavGroupWork,
  ),
  SpbTopLevelDestination(
    id: spbNavWorks,
    label: '工作台',
    icon: Icons.work_outline,
    route: SpbNavRoutes.works,
    group: spbNavGroupWork,
    push: true,
  ),
  SpbTopLevelDestination(
    id: spbNavHabits,
    label: '习惯',
    icon: Icons.repeat_outlined,
    route: SpbNavRoutes.habits,
    group: spbNavGroupAssistant,
  ),
  SpbTopLevelDestination(
    id: spbNavMemories,
    label: '记忆',
    icon: Icons.psychology_outlined,
    route: SpbNavRoutes.memories,
    group: spbNavGroupAssistant,
  ),
  SpbTopLevelDestination(
    id: spbNavTwin,
    label: '用户孪生',
    icon: Icons.auto_awesome_outlined,
    route: SpbNavRoutes.twin,
    group: spbNavGroupAssistant,
  ),
  SpbTopLevelDestination(
    id: spbNavAssistant,
    label: '个人助手',
    icon: Icons.smart_toy_outlined,
    route: SpbNavRoutes.handsFree,
    group: spbNavGroupAssistant,
    push: true,
  ),
  SpbTopLevelDestination(
    id: spbNavSettings,
    label: '设置',
    icon: Icons.settings_outlined,
    route: SpbNavRoutes.settings,
    group: spbNavGroupSystem,
    push: true,
  ),
];

/// 按 id 找目的地；未知 id 返回 null（调用方应忽略而不是抛异常）。
SpbTopLevelDestination? spbNavDestinationById(String id) {
  for (final destination in spbTopLevelDestinations) {
    if (destination.id == id) return destination;
  }
  return null;
}

/// 路径是否落在 [route] 这一段上（精确或 `/` 段边界，不是裸 `startsWith`）。
bool _matchesPath(String path, String route) {
  final base = route.split('?').first;
  if (base == '/') return path == '/';
  return path == base || path.startsWith('$base/');
}

/// 按当前落点算出侧栏/抽屉应高亮哪一项。
///
/// - 子页面（`/chat/:id`、`/settings/notices`、`/miniapp/works/:id`）高亮所属
///   那一项，否则用户进对话后侧栏会「什么都没选中」；
/// - `/?view=work` 是列表页的工作概览视图，单独算 [spbNavWorkOverview]
///   （同一个 path 只有 query 不同）；
/// - 搜索（`/search`）与未知路径回落到 [spbNavChats]（首页），与路由守卫的
///   fallback 一致。
String spbNavSelectionFor(Uri uri) {
  final path = uri.path;
  if (path == SpbNavRoutes.home) {
    return uri.queryParameters['view'] == 'work'
        ? spbNavWorkOverview
        : spbNavChats;
  }
  if (_matchesPath(path, SpbNavRoutes.confirmations)) {
    return spbNavConfirmations;
  }
  if (_matchesPath(path, SpbNavRoutes.myTurns)) return spbNavMyTurns;
  if (_matchesPath(path, SpbNavRoutes.works)) return spbNavWorks;
  if (_matchesPath(path, SpbNavRoutes.habits)) return spbNavHabits;
  if (_matchesPath(path, SpbNavRoutes.memories)) return spbNavMemories;
  if (_matchesPath(path, SpbNavRoutes.twin)) return spbNavTwin;
  if (_matchesPath(path, SpbNavRoutes.handsFree)) return spbNavAssistant;
  if (_matchesPath(path, SpbNavRoutes.settings)) return spbNavSettings;
  return spbNavChats;
}

/// 把共享目的地表转成 `SpbSidebarDestination`（桌面侧栏与移动抽屉复用）。
///
/// [pendingBadge] 只挂在「待确认」一项上：它是唯一需要计数提示的目的地
/// （列表 AppBar 的同名动作也带计数，两处口径一致）。
List<SpbSidebarDestination> spbSidebarDestinations({String? pendingBadge}) => [
  for (final destination in spbTopLevelDestinations)
    SpbSidebarDestination(
      id: destination.id,
      label: destination.label,
      icon: destination.icon,
      group: destination.group,
      badgeLabel: destination.id == spbNavConfirmations ? pendingBadge : null,
    ),
];

/// 待确认角标的文案（0 项返回 null，不画角标）。
///
/// 截断时加 `+`：与列表 AppBar 的角标口径一致（`pendingConfirmations?.isTruncated`）。
String? spbPendingConfirmationsBadge(ConfirmationsPage page) {
  final summary = PendingConfirmationSummary.fromItems(
    page.items,
    limit: ChatApi.kConfirmationsRequestLimit,
    serverTotal: page.total,
  );
  if (summary.total <= 0) return null;
  return '${summary.total}${summary.isTruncated ? '+' : ''}';
}
