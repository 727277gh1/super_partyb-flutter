import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

/// 路由路径常量（集中定义，避免 `context.go` 与路由表两处字面量不一致）。
class SpbRoutes {
  const SpbRoutes._();

  /// 顶层导航共用的路径常量集中在 [SpbNavRoutes]（两端同一份真源）。
  static const conversations = SpbNavRoutes.home;
  static const workOverview = SpbNavRoutes.workOverview;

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
  static const settings = SpbNavRoutes.settings;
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
  static const handsFree = SpbNavRoutes.handsFree;

  /// 小程序工作台：工作列表。
  ///
  /// 挂在 shell **之外**（整屏页，无底部标签栏）。
  static const works = SpbNavRoutes.works;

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
  static const search = SpbNavRoutes.search;

  /// 跨 group 待确认收件箱（与 search 同挂在首页对话栈下）。
  static const confirmations = SpbNavRoutes.confirmations;

  /// 我的最近轮次。
  static const myTurns = SpbNavRoutes.myTurns;

  /// 习惯管理（规则列表 + 执行历史）。
  ///
  /// 与 [myTurns] 同挂在「对话」导航栈下：它们都是**对话的衍生视图**
  /// （从对话里提取出的轮次/规则/记忆），从对话列表进入比从设置进入更符合
  /// 心智。
  static const habits = SpbNavRoutes.habits;

  /// 用户记忆（`/api/memories`）：对话里学到的事实 / 偏好 / 目标 / 状态。
  ///
  /// 与 [habits] 同一挂载层级与同一理由：webapp 也把它与习惯并列成一级页面
  /// （`sidebar.tsx` 的 dashboard 导航）。
  static const memories = SpbNavRoutes.memories;

  /// 用户孪生（`/me/twin/*`）：探索收件箱、画像与经历、持续关注、对外委托。
  ///
  /// 与 [habits] / [memories] 并列（同为「对话的衍生视图」），路径与另一端逐字
  /// 一致。入口在对话列表 AppBar 的低频入口（与 habits / memories 同档），
  /// 设置页的 `settings-twin-entry` 保留作兜底。
  static const twin = SpbNavRoutes.twin;
}
