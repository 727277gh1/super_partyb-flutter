import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

/// 路由路径常量。
///
/// WHY 集中定义：`context.go(...)` 与路由表两处必须一致，散落的字符串字面量
/// 一旦有一处拼错，编译器不会报错、运行时才表现为「点了没反应」。
class SpbRoutes {
  const SpbRoutes._();

  /// 顶层导航共用的路径常量集中在 [SpbNavRoutes]（两端同一份真源）。
  static const home = SpbNavRoutes.home;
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

  /// 全局悬浮输入窗（带附件）。
  ///
  /// ## 为什么只有这一条（曾经的 `/quick-capture` 已删）
  ///
  /// 旧路由走 `POST /me/quick-capture`（同步、返回 groupId、**无附件**），
  /// 而本路由走 `POST /me/quick-capture/enqueue`（异步、带附件）。两者的
  /// 差别只在「有无附件」：纯文本场景行为等价，故同一入口不需要两个页面
  /// ——保留一个功能更弱的反而会让用户选了它之后发现贴不了图。
  ///
  /// 旧路由的类注释自称「主窗口内的调试入口」，但全仓并无任何导航调用点
  /// （`Alt+Space` 与托盘「快速输入」都指向本路由）。保留一条不可达且功能
  /// 更弱的重复页面只会让下一个人以为它有用户。
  static const overlay = '/overlay';

  /// 免手快速对话页（§6.125）：大字布局，进入后自动开麦。
  static const handsFree = SpbNavRoutes.handsFree;

  /// 交付物同步配置（旧「同步页」路径，现为设置页同步标签的重定向目标）。
  ///
  /// 跑同步的区块现在住在设置页的「交付物同步」标签里（见 [SettingsTab]）。
  /// 本路径保留是为了不炸掉历史入口（旧快捷方式 / 旧文档），路由层会把
  /// 它重定向到 [settingsSyncTab]。**新代码一律用 [settingsSyncTab]**。
  static const sync = '/settings/sync';

  /// 设置页的「交付物同步」标签。
  ///
  /// 配置与执行在同一屏：目录/范围/过滤决定「拉什么」，按钮决定「什么时候
  /// 拉」，自动同步决定「不用我点也拉」——拆开后用户无法在同一屏核对
  /// 「为什么没自动下载」。见 [SettingsTab.sync]。
  static const settingsSyncTab = '/settings?tab=sync';

  /// 登录页。
  ///
  /// ## 为什么用常量而不是内联字符串
  ///
  /// 路由守卫（`redirect`）与路由表必须用**同一个**字面量，否则守卫会把
  /// 用户重定向到一个不存在的路径，go_router 会抛「no routes for location」。
  static const login = '/login';

  /// 对话时间线路径。
  ///
  /// [turn] 非空时带上深链锚点（`?turn=<turnId>`）：进入后直接落到那一轮
  /// （见 `ConversationPage.anchorTurnId` 与 `docs/api-contract.md` 的说明）。
  /// 锚点值是服务端的 `turn_id`（搜索命中 / 轮次列表都带着它），**不是**「第 N 轮」。
  static String chat(String groupId, {String? turn}) {
    final anchor = normalizeTurnAnchor(turn);
    return anchor == null
        ? '/chat/$groupId'
        : '/chat/$groupId?$kTurnAnchorParam=$anchor';
  }

  static const chatPattern = '/chat/:groupId';

  /// 搜索页（搜消息正文，不是对话标题）。
  static const search = SpbNavRoutes.search;

  /// 跨 group 待确认收件箱。
  static const confirmations = SpbNavRoutes.confirmations;

  /// 我的最近轮次。
  static const myTurns = SpbNavRoutes.myTurns;

  /// 习惯管理（规则列表 + 执行历史）。
  static const habits = SpbNavRoutes.habits;

  /// 用户记忆（`/api/memories`）：对话里学到的事实 / 偏好 / 目标 / 状态。
  ///
  /// 与 [habits] 并列（同为「对话的衍生视图」），路径与移动端逐字一致。
  static const memories = SpbNavRoutes.memories;

  /// 用户孪生（`/me/twin/*`）：探索收件箱、画像与经历、持续关注、对外委托。
  ///
  /// 与 [habits] / [memories] 并列（同为「对话的衍生视图」），路径与另一端逐字
  /// 一致。入口在对话列表 AppBar 的低频入口（与 habits / memories 同档），
  /// 设置页的 `settings-twin-entry` 保留作兜底。
  static const twin = SpbNavRoutes.twin;

  /// 小程序工作台：工作列表。
  ///
  /// 与移动端**路径逐字一致**（`/miniapp/works`）：`work.id` 就是 group id
  /// （服务端没有独立的 works 表），两端共用同一 id 空间。
  static const works = SpbNavRoutes.works;

  /// 工作详情。
  static String work(String workId) => '/miniapp/works/$workId';

  /// 键盘快捷键速查。`F1` 打开。
  static const shortcuts = '/shortcuts';
}
