import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import '../../providers.dart';
import '../../auth_browser.dart';
import 'agent_file_preview_actions.dart';
import '../../routing/route_paths.dart';

typedef ConversationSwitcherSnapshot = ({List<ChatGroup> groups, int revision});

final _conversationSwitcherGroupsProvider =
    FutureProvider.autoDispose<List<ChatGroup>>((ref) {
      ref.watch(sessionRevisionProvider);
      return ref.watch(chatApiProvider).listGroups(limit: 30);
    });

class DesktopConversationLayout extends StatelessWidget {
  const DesktopConversationLayout({
    super.key,
    required this.groupId,
    required this.initialGroups,
    required this.child,
  });

  final String groupId;
  final ConversationSwitcherSnapshot? initialGroups;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Row(
      children: [
        if (constraints.maxWidth >= SpbBreakpoints.medium) ...[
          SizedBox(
            width: SpbBreakpoints.medium / 5,
            child: _ConversationSwitcher(
              groupId: groupId,
              initialGroups: initialGroups,
            ),
          ),
          const VerticalDivider(width: 1),
        ],
        Expanded(
          key: const ValueKey('desktop-conversation-body'),
          child: child,
        ),
      ],
    ),
  );
}

class _ConversationSwitcher extends ConsumerWidget {
  const _ConversationSwitcher({
    required this.groupId,
    required this.initialGroups,
  });

  final String groupId;
  final ConversationSwitcherSnapshot? initialGroups;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = initialGroups;
    final revision = ref.watch(sessionRevisionProvider);
    final groups = snapshot != null && snapshot.revision == revision
        ? AsyncData(snapshot.groups)
        : ref.watch(_conversationSwitcherGroupsProvider);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              title: const Text('对话'),
              trailing: IconButton(
                tooltip: '打开对话列表',
                icon: const Icon(Icons.list_alt_outlined),
                onPressed: () => context.go(SpbRoutes.home),
              ),
            ),
            Expanded(
              child: groups.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => Center(
                  child: TextButton(
                    onPressed: () =>
                        ref.invalidate(_conversationSwitcherGroupsProvider),
                    child: const Text('重试加载对话'),
                  ),
                ),
                data: (items) => SpbVerticalListFocus(
                  child: ListView.builder(
                    key: const ValueKey('desktop-conversation-switcher'),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final selected = item.id == groupId;
                      return SpbVerticalListFocus.item(
                        context,
                        key: ValueKey(('conversation-row', item.id)),
                        index: index,
                        builder: (focusNode) => ListTile(
                          key: ValueKey('switch-conversation-${item.id}'),
                          focusNode: focusNode,
                          selected: selected,
                          title: Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: selected && focusNode == null
                              ? null
                              : () {
                                  if (selected) return;
                                  context.pushReplacement(
                                    SpbRoutes.chat(item.id),
                                    extra: (groups: items, revision: revision),
                                  );
                                },
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 对话时间线。
///
/// 进入时把控制器聚焦到该 group（`switchGroup` 会回填 timeline）；
/// 退出时 Provider autoDispose 自动断开 SSE。
class ChatHostPage extends ConsumerStatefulWidget {
  const ChatHostPage({super.key, required this.groupId, this.anchorTurnId});

  final String groupId;

  /// 深链锚点（`?turn=<turnId>`）：由路由参数取来，透传给对话页落位。
  /// 空 = 没有锚点（普通进入）。
  final String? anchorTurnId;

  @override
  ConsumerState<ChatHostPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatHostPage> {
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

  /// 是否正在解析 userId（防重复请求：`initState` 与 `didUpdateWidget` 都可能触发）。
  bool _resolvingUser = false;

  /// 「解析/聚焦期间又被请求了一次」的标志（见 [_resolveUserAndFocus]）。
  bool _resolveAgain = false;

  /// 已聚焦的 `userId:groupId`，避免重复 start。
  ///
  /// ## 为什么去重键要含 userId 而非只用 groupId
  ///
  /// 只用 groupId 时，若 userId 从「未就绪」变成「已就绪」（或未来切换账号），
  /// 键不变 → 去重拦住 → **新 userId 的控制器永不被 start**（这正是 issue #2
  /// 描述的那个时序）。带上 userId 后，userId 一变就是一次新的聚焦。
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

  /// 侧边栏是否展开。
  bool _showSidebar = false;

  /// 侧边栏是否**曾经**展开过。
  ///
  /// ## 为什么需要它（与 [_showSidebar] 一起用）
  ///
  /// 收起侧边栏时如果直接从树里移除，`ChatSidebar` 连同它下面所有面板的
  /// `Element` 会被销毁——再展开时是全新的 `ListView`，`ScrollPosition`
  /// 归零，`ChatSidebar._index` 也重置回第一个 tab。用户报的「切换侧边栏
  /// 后滚动条置顶」就是这个。
  ///
  /// 修法是用 `Offstage` 保留挂载（实测 `RenderOffstage.performLayout` 在
  /// offstage 时**仍会 layout 子树**，只跳过 paint/hitTest/语义，故
  /// State、Element、RenderObject 全部活着）。
  ///
  /// ## 但**不能**无条件 Offstage
  ///
  /// 「默认折叠时不该取数」是既有且有意保留的语义（`router_workbench_test`
  /// 的「默认不展开：开关存在但侧边栏不可见，未取数」钉住了它）——
  /// `GroupDeliverablesPanel.initState` 会立即 `_load()` 发一次 HTTP。
  /// 无条件 `Offstage` 会让每个对话页一打开就为一个用户没看过的面板付一次
  /// 请求（正是 issue #16 在 `ChatSidebar` 内部解决掉的那类浪费）。
  ///
  /// 故判据是「**曾经**展开过」：从未展开 → 根本不构建（不取数）；
  /// 展开过一次之后 → 永远保留挂载（收起/再展开状态不丢）。
  bool _sidebarEverShown = false;

  /// 当前对话的权威 ChatGroup（设置 tab 的目标文本与三个开关的真源）。
  ///
  /// 由 `GET /chat/groups/:id` 取得，写操作成功后用其响应覆盖（见
  /// [GroupSettingsUseCase] 的说明：写端点只回布尔，权威状态必须回读）。
  ChatGroup? _group;

  /// 拉取 group 失败的原因（可直接展示）。
  ///
  /// ## 为什么需要显式错误态而不是「永远转圈」
  ///
  /// 加载失败时若仍渲染进度指示器，用户看到的是**永不结束的转圈**——既不知道
  /// 出了问题，也没法重试。且无限动画会让 `pumpAndSettle` 永不收敛（测试里
  /// 表现为超时，真实环境里表现为耗电的持续重绘）。
  String? _groupError;

  /// 设置写操作是否在途（面板用它禁用全部控件，防并发提交把 CAS 打成 409）。
  bool _settingsBusy = false;

  /// 开新会话是否在途（同 Agent 开新会话会调 `/sessions/switch`）。
  ///
  /// 该动作会归档旧绑定 + 写新绑定，是**非幂等**的（并发调用会把绑定顺序打乱，
  /// 最后落库的未必是用户最后选的那个）。故在途时禁用入口。
  ///
  /// ⚠️ **选 agent 不走它**：选择是纯本地的（见 [_localChoice]），没有在途
  /// 状态可言。
  bool _switchingAgent = false;

  /// 交付物刷新令牌：自增 int。
  ///
  /// 由本 State 监听 controller.items：出现新的 `AgentFileItem`（agent 产出了
  /// 文件）时 bump。面板只比较令牌是否变化，不依赖 controller——故面板可在
  /// 无头环境用内存桩完整验证。
  int _deliverablesReloadToken = 0;

  /// 进入本对话时探测到的同步需求（null = 未探测 / 已忽略）。
  ///
  /// ## 为什么由本 State 持有而不是 provider
  ///
  /// 它的生命周期就是「这个对话页这一次打开」：切 group 要重新探测、忽略
  /// 之后要消失。做成 provider 反而要处理「哪个 group 的哪次结果」的失效
  /// 问题，而 State 天然随页面/groupId 变化。
  GroupSyncCheckResult? _syncCheck;

  /// 探测是否在途（防重复：`didUpdateWidget` 与登录态变化都可能触发）。
  bool _checkingSync = false;

  /// 用户点了「立即同步」且正在进行。
  bool _syncingFromHint = false;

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

  /// controller.items 的订阅（dispose 时释放）。
  StreamSubscription<List<ConversationItem>>? _itemsSub;

  /// controller.gateDecisions 的订阅（与 items 平行，见领域层说明）。
  StreamSubscription<List<GateDecision>>? _gateSub;

  /// controller.activities 的订阅（与 items 平行，见领域层说明）。
  StreamSubscription<Map<String, TurnActivitySnapshot>>? _activitiesSub;

  /// 最近一次归约出的对话项快照。
  ///
  /// ## 为什么在 State 里存一份而不是每次 build 读 controller.snapshot
  ///
  /// 待办面板（按 turn 分组）与工具调用面板都需要这份数据，而 `snapshot`
  /// 是同步 getter——在 build 里读它不会建立依赖，items 变化时**不会**触发
  /// 重建（Flutter 无法感知）。存在 State 里 + 订阅流推送时 setState，
  /// 才是正确的响应式接线。
  List<ConversationItem> _items = const [];

  /// 最近一次归约出的 gate 决策快照（同上）。
  List<GateDecision> _gateDecisions = const [];

  /// 最近一次归约出的执行中活动快照（同上，按 turnId 索引）。
  Map<String, TurnActivitySnapshot> _activities = const {};

  /// controller.contextUsage 的订阅（与 activities 平行，见领域层说明）。
  StreamSubscription<ContextUsage?>? _contextUsageSub;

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

  /// 正在提交的确认卡行 id（供待办面板防重复点 + 显示 spinner）。
  final _resolvingConfirmations = <String>{};

  /// 正在提交归属反馈的回执 token（防重复点击）。
  final _resolvingFeedback = <String>{};

  /// 上次见过的 `AgentFileItem` id 集合：用于判定「新出现」。
  ///
  /// 以「上次见过的 id 集合」为基线，每次 items 更新里若出现不在基线的文件 id，
  /// 就 bump 令牌。比「只看 items.length 增长」更准：历史回填、去重、软删都会
  /// 让长度变化但不代表新文件。
  Set<String> _seenFileItemIds = {};

  /// 上次见过的确认卡身份集合：用于判定「待确认集合是否变了」。
  ///
  /// 元素形如 `'<confirmation_id>:<resolved>'`——把 `resolved` 也编进身份，
  /// 因为「一张卡被解决」同样是待确认集合的变化（角标要减 1）。只比较
  /// `confirmation_id` 会漏掉这条路径。
  ///
  /// ## 为什么是可空（null 表示「从未同步」）而不是空集合
  ///
  /// 用 `isEmpty` 判定首次同步有个错：**一个本来就没有确认卡的对话**，
  /// 首次同步后集合仍是空的，于是第二张卡真的到来时也会被当成「首次」而跳过
  /// 刷新。null 把「没同步过」与「同步过且为空」区分开。
  Set<String>? _seenConfirmationIds;

  /// 是否正在拉取 group（防重复请求）。
  bool _loadingGroup = false;

  /// 「拉取期间又被请求了一次」的标志（见 [_loadGroup]）。
  ///
  /// 与 [_resolveAgain] 同一取向：在途时**不能**直接丢弃后来的请求。
  bool _groupReloadAgain = false;

  @override
  void initState() {
    super.initState();
    // 在首帧后解析：`ref.watch` 在 initState 里不可用。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resolveUserAndFocus();
      _loadGroup();
    });
  }

  @override
  void dispose() {
    _itemsSub?.cancel();
    _gateSub?.cancel();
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
  void didUpdateWidget(ChatHostPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.groupId != widget.groupId) {
      // 先置空再拉：不置空会让新对话的设置 tab 短暂显示上一个对话的目标与开关
      // （State 被 Flutter 复用，_group 不会自动失效）。
      _group = null;
      _groupError = null;
      // 上一个对话的同步提示对新对话无意义（它说的是那个 group 的文件）。
      _syncCheck = null;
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
      // 不 rethrow：调用方是 UI 回调（结果无人消费），上抛只会变成未捕获的
      // 异步异常（§6.24）。错误已经提示过了。
    } finally {
      if (mounted) setState(() => _switchingAgent = false);
    }
  }

  /// 把服务端失败翻成用户能看懂的一句话。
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

  /// 拉取当前 group 的权威状态（设置 tab 的初始值 + AppBar 的 agent 标签）。
  ///
  /// 失败不阻断对话页（聊天与设置是两件事），但必须**如实报错**：设置 tab
  /// 显示重试入口，而不是一个永不结束的转圈。
  ///
  /// ## 为什么是 `do/while` 重跑而不是「在途时直接 return」
  ///
  /// 本方法被 `initState`、`didUpdateWidget`、切换 agent、设置写入后多处调用。
  /// 若在途时直接丢弃后来的请求，「切换 agent 后重拉」会在页面刚挂载（首拉
  /// 还在途）时被**静默跳过**——AppBar 的标签停在旧 agent，没有错误、没有日志，
  /// 用户只看到「切了但没变」。
  ///
  /// 故用重跑标志：在途期间又有人请求时只置标志，当前这一轮结束后再跑一轮
  /// （最多多一轮，不会无限递归——每轮开头清标志）。与 [_resolveUserAndFocus]
  /// 同一取向。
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
        setState(() {
          _group = group;
          _groupError = null;
        });
      } while (_groupReloadAgain && mounted);
    } on SpbError catch (e) {
      SpbLog.warn('读取对话设置失败', {
        'groupId': widget.groupId,
        'error': e.toString(),
      });
      if (mounted) setState(() => _groupError = describeGroupSettingsError(e));
    } finally {
      _loadingGroup = false;
    }
  }

  /// 执行一个设置写操作：成功后用返回的权威 group 覆盖本地。
  ///
  /// ## 为什么 busy 是一个全局布尔而不是按动作区分
  ///
  /// 这几个设置都写同一个 `metadata`（goal_gate / follow_up_suggest / tts 共处
  /// 一个 JSON 列），服务端用乐观锁（CAS）写入。两个并发写会让其中一个拿到
  /// 409。故同一时刻只允许一个设置在途——粒度再细也不能让它们并行。
  Future<void> _runSetting(Future<ChatGroup> Function() action) async {
    if (_settingsBusy) return;
    setState(() => _settingsBusy = true);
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
    }
  }

  void _showSettingsError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ==================== 任务清单（任务 tab）====================

  /// 当前 goal 快照（无 goal 或 `current_goal` 缺失时为空快照）。
  ///
  /// ## 为什么从 `_group.currentGoal` 取而不是单独发一次 HTTP
  ///
  /// `_group` 的 `current_goal` 由 `GET /chat/groups/:id` 首次填充，此后由
  /// `goal_updated` SSE 事件实时覆盖（见 [_onGoalUpdated]）。它携带的
  /// goal/tasks/progress 由与 `GET /goals/current` **完全相同**的 DTO 函数
  /// 生成（Go `goalToDTO`/`taskToDTO`/`progressFromTasks`），故是权威且最新的。
  /// 另发一次请求只会拿到同一份数据，还可能与 SSE 竞争。
  GoalSnapshot get _goalSnapshot =>
      GoalSnapshot.fromJson(_group?.currentGoal ?? const {});

  /// 当前 goal 的行 id（任务端点的路径参数）。无 goal 时为空串。
  String get _goalId => _goalSnapshot.goal?.id ?? '';

  /// 任务 tab 的徽标：未完成任务数（`skipped` 也算完成，见 [GoalTaskStatus]）。
  int get _unfinishedTaskCount {
    final tasks = _goalSnapshot.tasks;
    if (tasks.isEmpty) return 0;
    return tasks.where((t) => !t.isCompleted).length;
  }

  /// 执行一个任务写操作，成功后重新拉取 group 以拿到权威快照。
  ///
  /// ## 为什么是 write → re-read 而不是用响应体直接改本地
  ///
  /// 各写端点的响应形状不一致：`setTaskStatus` 回 `{task, progress}`、
  /// `reorder` 回 `{items}`、`deleteTask` 回 `{deleted}`、`resetForExpand` 回
  /// 被删/保留清单。逐个写本地归一化逻辑会与 `goal_updated` 事件路径产生
  /// 两套真相。统一回读 `getGroup` 与设置面板同一约定（写端点只回局部状态，
  /// 权威状态必须回读），也顺带让「任务」与「设置」两个 tab 拿到同一份
  /// `_group` 对象。
  ///
  /// ## 为什么复用 `_settingsBusy`
  ///
  /// 与设置写入共享一个 busy 位：两者都会触发 `_group` 替换，并发会让面板在
  /// 中途看到不一致的快照（且都会重写 metadata / 任务表）。粒度过细没有收益。
  ///
  /// ## [requireGoal]：目标历史面板必须能跳过 `_goalId` 校验
  ///
  /// 任务类写操作都以 `_goalId` 为路径参数，无 goal 时路径会拼成空串
  /// （服务端 404），故默认拦在客户端。
  ///
  /// 但**切回历史目标恰恰发生在「当前没有目标」时**：用户先清除了目标
  /// （`ChatApi.setGroupGoal` 置 archived），`_goalId` 变空，此时历史面板的
  /// 「切回」是唯一的恢复入口。若也拦，就形成了一个死局——有历史但回不去。
  /// 故历史面板显式传 `requireGoal: false`。
  Future<void> _runGoalWrite(
    Future<void> Function() action, {
    bool requireGoal = true,
  }) async {
    if (_settingsBusy) return;
    if (requireGoal && _goalId.isEmpty) {
      _showSettingsError('当前对话没有目标，无法操作任务');
      return;
    }
    setState(() => _settingsBusy = true);
    try {
      await action();
      // 回读权威状态（同时刷新 goal / tasks / progress）。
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
    }
  }

  /// 头部刷新按钮：只重拉 group，不执行写操作。
  Future<void> _reloadGoalTasks() async {
    if (_settingsBusy) return;
    setState(() => _settingsBusy = true);
    try {
      await _loadGroup();
    } finally {
      if (mounted) setState(() => _settingsBusy = false);
    }
  }

  /// 把任务写操作的错误翻成用户能看懂的一句话。
  ///
  /// `SpbError.message` 是给开发者看的（`HttpError` 的消息就是 `"HTTP 409"`），
  /// 直接展示等于没说。服务端在 `{error: "..."}` 里给了具体原因（如
  /// `task_id 已存在: TASK-001`），优先用它。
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
  /// 本方法被 `initState` 与 `didUpdateWidget` 都调，而它 await 了整条链
  /// （`currentUserIdProvider.future` → `_focus` → `_checkGroupSync`）。
  /// 若在途时直接 return，那么「用户在聚焦还没跑完时就切到了另一个对话」会让
  /// **新的 groupId 既不被聚焦、也不被探测**，且没有任何重试点——页面看起来
  /// 停在加载态（或显示上一个对话的时间线）。
  ///
  /// 故用一个「重跑」标志：在途期间又有人请求时只置标志，当前这一轮结束后
  /// 再跑一轮（最多多一轮，不会无限递归——每轮开头清标志）。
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
        // `_focus` 失败不得阻断后面的探测：前者是「让时间线连上」，后者是
        // 「问一句有没有未同步的交付物」。两件事互不依赖，合并在一个 try 里
        // 会让一次聚焦异常把一个无关的探测也取消掉。
        try {
          await _focus(userId);
        } on SpbError catch (e) {
          SpbLog.warn('聚焦当前对话失败', {
            'group': widget.groupId,
            'error': e.toString(),
          });
        }
        // 探测放在聚焦之后：先让时间线连上（用户立刻看到内容），再在后台问
        // 「有没有交付物没同步」。反过来会让打开对话多等一次 HTTP 往返。
        // `_checkGroupSync` 自带 try/catch，不会抛。
        await _checkGroupSync();
      } while (_resolveAgain && mounted);
    } on SpbError catch (e) {
      // 取身份失败（未登录 / 网络不可达）：保持加载态并记录。
      // 不构造空 userId 的控制器——那只会发出畸形请求。
      SpbLog.warn('解析当前用户失败，对话页停留在加载态', {'error': e.toString()});
    } finally {
      _resolvingUser = false;
    }
  }

  /// 进入对话时判定「本对话有没有未同步到本地目录的交付物」。
  ///
  /// ## 为什么在这里（而不是 ConversationPage 里）
  ///
  /// 页面（`spb_features`）不掌握「游标 / updated_at / 同步目录」这些概念，
  /// 与它不掌握归约逻辑同一取向。判定与触发都是装配层的事，页面只渲染
  /// 一个纯展示组件 [GroupSyncHint]。
  ///
  /// ## 三重门控（任一不满足就不探测）
  ///
  /// 1. **用户开了这个开关**（`auto.onGroupOpen`，默认关）——不探测即零开销；
  /// 2. **已配置可同步**（有目录、范围非空）——没目录时判定必然 unknown，
  ///    探测只是白跑一次 HTTP；
  /// 3. **冷却期未到**——见 [GroupSyncThrottle]（被过滤掉的文件不抬水位，
  ///    会让判定长期命中）。
  ///
  /// ## 为什么判定与同步分两步
  ///
  /// 判定命中只意味着「有东西没同步」。直接开始拉会让用户在毫无预告的情况下
  /// 看到下载。故先显示提示条，由用户点「立即同步」。
  Future<void> _checkGroupSync() async {
    if (!mounted || _checkingSync) return;
    _checkingSync = true;
    final groupId = widget.groupId;
    try {
      final settings = await ref.read(loadSyncSettingsProvider)();
      if (!mounted) return;
      // 门控早退必须留痕。
      //
      // ## 为什么是 `info` 而不是 `debug`
      //
      // `SpbLog._minLevel` 默认就是 `info`，**debug 在生产被过滤**——而
      // 「用户说开了功能但提示条从不出现」最难排查的一类恰恰是这里：所有
      // 证据都只在他本机的 debug 日志里。诊断报告（AGENTS.md §6.20）只收
      // 运行时可见的日志，故必须是 info 级。
      if (!settings.auto.onGroupOpen || !settings.canSync) {
        SpbLog.info('进入对话的同步探测被门控跳过', {
          'group': groupId,
          'on_group_open': settings.auto.onGroupOpen,
          'can_sync': settings.canSync,
          'has_local_root': settings.hasLocalRoot,
          'is_single_group': settings.scope.isSingleGroup,
          'selected_groups': settings.scope.groupIds.length,
        });
        return;
      }

      final throttle = ref.read(groupSyncThrottleProvider);
      if (!throttle.allows(groupId)) {
        SpbLog.info('进入对话触发同步仍在冷却期，跳过', {'group': groupId});
        return;
      }

      final result = await ref.read(checkGroupSyncNeedProvider)(groupId);
      if (!mounted) return;
      // 判定期间用户可能已切走（异步返回）：只接受仍指向当前对话的结果，
      // 否则会把上一个对话的提示条画在新对话上。
      if (widget.groupId != groupId) return;
      if (!result.isStale) {
        SpbLog.info('进入对话的同步判定：无需同步', {
          'group': groupId,
          'need': result.need.name,
        });
        setState(() => _syncCheck = null);
        return;
      }
      // 展示提示不是同步尝试：用户只是切走时，下次进入仍应看到提示。
      // 冷却只在同步成功或用户明确忽略时记录。
      SpbLog.info('进入对话的同步判定：有未同步交付物', {
        'group': groupId,
        'pending': result.pendingCount,
      });
      setState(() => _syncCheck = result);
    } on SpbError catch (e) {
      // 探测失败不影响对话：静默降级（提示条不出现），只记日志。
      // 用户仍可手动同步——那条路径的失败有明确反馈。
      // 用 info：debug 在生产被过滤，探测失败就变成完全不可见（见上）。
      SpbLog.info('进入对话时探测同步需求失败', {'group': groupId, 'error': e.toString()});
    } catch (e) {
      // 非 SpbError 的探测失败（issue #67 附带项）：原本会逃逸到全局错误处理，
      // 有 installGlobalErrorHandlers 兜底不会崩，但那是「应用级异常」的语义；
      // 探测失败本应只是「这轮不提示」——与上一分支同款静默降级 + info 留痕。
      SpbLog.info('进入对话时探测同步需求失败（非预期异常）', {
        'group': groupId,
        'error': e.toString(),
      });
    } finally {
      _checkingSync = false;
    }
  }

  /// 用户在提示条上点了「立即同步」。
  ///
  /// 只同步**这个 group**（[SyncSingleGroupScope]）：列举前缀收窄到它的子树，
  /// 且**不推进** workspace 共享游标——故不会让其它 group 里未同步的文件
  /// 被 `updated_since` 永久过滤掉（见 `SyncSingleGroupScope` 的文档）。
  Future<void> _syncFromHint() async {
    if (_syncingFromHint) return;
    final groupId = widget.groupId;
    setState(() => _syncingFromHint = true);
    try {
      final report = await ref.read(runGroupSyncActionProvider)(groupId);
      if (!mounted) return;
      // 同步刚往同步目录写了文件，而「打开 / 定位」的可用性来自
      // [deliverableLocalIndexProvider]（一个 FutureProvider，读完就缓存）。
      // 不 invalidate 的话：提示条消失了，但侧边栏里那些文件仍然显示为
      // 「未同步」——用户点了「已同步 N 个」，却找不到能打开的那几个。
      //
      // 只 invalidate 本地索引、**不** bump `_deliverablesReloadToken`：远端
      // 清单没有变（同步只写本地），bump 只会多一次无意义的 HTTP。
      ref.invalidate(deliverableLocalIndexProvider(groupId));
      if (!report.hasFailures) {
        ref.read(groupSyncThrottleProvider).markTriggered(groupId);
      }
      // 在途时可能切换对话：旧任务不能清掉新 group 的提示或显示错归属的结果。
      if (widget.groupId != groupId) return;
      setState(() {
        _syncCheck = report.hasFailures
            ? GroupSyncCheckResult(
                groupId: groupId,
                need: GroupSyncNeed.stale,
                pendingCount: report.failed.length,
              )
            : null;
      });
      _showSettingsError(
        report.failed.isEmpty
            ? '已同步 ${report.downloaded} 个交付物'
            : '已同步 ${report.downloaded} 个，${report.failed.length} 个失败',
      );
    } on SpbError catch (e) {
      if (!mounted || widget.groupId != groupId) return;
      _showSettingsError(e.message);
    } finally {
      if (mounted) setState(() => _syncingFromHint = false);
    }
  }

  Future<void> _focus(String userId) async {
    final key = '$userId:${widget.groupId}';
    if (!mounted || _focused == key) return;
    _focused = key;

    final controller = ref.read(chatStreamControllerProvider(userId));
    // 聚焦新 group 时重置「见过的文件 id」基线：切对话不应把旧对话里看到的
    // 文件当作「新出现」去刷新新对话的面板。
    _seenFileItemIds = {};
    // 同理重置确认卡基线（见该字段文档：null = 从未同步）。
    _seenConfirmationIds = null;
    if (_itemsSub == null) {
      // 只订阅一次（controller 是 user 级单例，切 group 复用同一实例）：
      // 监听 items 流，出现新的 AgentFileItem 时 bump 交付物刷新令牌。
      _itemsSub = controller.items.listen(_onItemsChanged);
      // 立即同步一次当前快照，避免错过订阅前已存在的文件。
      _onItemsChanged(controller.snapshot);
    }
    if (_gateSub == null) {
      // gate 决策走独立流（见领域层 GateDecision 类文档）。
      _gateSub = controller.gateDecisions.listen(_onGateDecisionsChanged);
      _onGateDecisionsChanged(controller.gateDecisionsSnapshot);
    }
    if (_activitiesSub == null) {
      // 执行中活动快照走独立流（见 TurnActivitySnapshot 类文档）。
      // 与 gate 同取向：先订阅再同步一次快照，避免错过订阅前已到达的事件。
      _activitiesSub = controller.activities.listen(_onActivitiesChanged);
      _onActivitiesChanged(controller.activitiesSnapshot);
    }
    if (_contextUsageSub == null) {
      // 上下文用量走独立流（见 ContextUsage 类文档）。与 activities 同取向：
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

  /// AppBar 标题：进入对话后显示**对话名**（[ChatGroup.title]）。
  ///
  /// ## 为什么不是固定的「对话」
  ///
  /// 列表页的 AppBar 已经叫「对话」。若对话页也叫「对话」，用户点进去后
  /// 完全看不出自己是否真的进入了某个对话，也看不出进的是哪一个——尤其
  /// 桌面端从搜索结果 / 待确认列表跳进来时。
  ///
  /// ## 为什么未就绪时退回「对话」而不是空串
  ///
  /// `_group` 由 `GET /chat/groups/:id` 异步拉取。空标题会让 AppBar 只剩
  /// 图标，看起来像渲染坏了；而标题宽度变化会拖动右侧图标（与「停止按钮
  /// 选禁用而非隐藏」同一取舍：AppBar 布局要稳定）。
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

    // 桌面端：对话页 + 可折叠侧边栏（交付物 / 待办 / 诊断）。移动端
    // （spb_mobile）不传 actions 也不包 Row，保持原样（见 AGENTS.md §6.4）。
    final conversation = ConversationPage(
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
      // 会在预算内自动向上补页，补不到才提示（与移动端构造点必须一致）。
      anchorTurnId: widget.anchorTurnId,
      // 侧边栏开关（仅桌面端渲染本页）。
      actions: [
        // Agent 切换：
        //
        // 放在 AppBar 而非侧边栏 tab：它是「这段对话由谁回答」的全局属性，
        // 用户在对话过程中随时可能要换，不该先展开侧边栏再切 tab。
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
        ),
        IconButton(
          key: const ValueKey('toggle-deliverables'),
          icon: Icon(
            _showSidebar ? Icons.view_sidebar : Icons.view_sidebar_outlined,
          ),
          tooltip: _showSidebar ? '隐藏侧边栏' : '显示侧边栏',
          onPressed: () => setState(() {
            _showSidebar = !_showSidebar;
            // 一旦展开过就永不再卸载（见 [_sidebarEverShown]）。
            if (_showSidebar) _sidebarEverShown = true;
          }),
        ),
      ],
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
      //
      // 不需要 userId：该端点的路径里没有 user_id（与消息流端点不同），
      // 身份来自网关注入的 `X-User-ID`。
      onCancelTurn: (turnId) => api.cancelTurn(turnId),
      // 「立即发送」：把服务端缓冲区里 pending 的消息立即合并成 turn。
      //
      // 返回 FlushResult：服务端在「多条 pending 且未指定策略」时返回
      // **HTTP 200 + confirmation_required**（什么都没提交），组件层据此弹
      // 策略选择（选项来自服务端的 `options`，不硬编码）。
      onFlush: ref.read(flushMessagesProvider(widget.groupId)),
      onFlushWithStrategy: ref.read(flushWithStrategyProvider(widget.groupId)),
      // 清空上下文（同 group 新会话）：输入栏的独立按钮，带确认框。
      // 与 webapp 同位置、同文案（docs/design-decisions/chat.md §6.66）。
      onNewSession: _startNewSession,
      // 执行中活动指示（turn_activity）：长 turn 的静默期给用户可见进展。
      //
      // 传「流 + 首帧快照」两份：快照是同步初值（避免事件在订阅前已到达时
      // 要等下一次心跳才出现），流是后续增量。
      activities: controller.activities,
      activitiesSnapshot: _activities,
      // 上下文用量（context_update）：贴时间线顶部的诊断读数。
      // 与移动端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      contextUsage: controller.contextUsage,
      contextUsageSnapshot: _contextUsage,
      // group token 消耗（usage-summary 基线 + token_usage 增量）：与上下文
      // 水位同区但各成一行。与另一端同步接线（两端构造点必须一致，否则
      // 一端功能缺失而测试仍绿）。
      usageSummary: controller.usageSummary,
      usageSummarySnapshot: _usageSummary,
      // 等待/重试提示（queue_state / retry_scheduled）：与活动指示共用槽位。
      // 与移动端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      executionStatus: controller.executionStatus,
      executionStatusSnapshot: _executionStatus,
      // 首 token之前的分发进度（dispatch_stage）：与等待提示不同槽位（更早）。
      // 与另一端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      dispatchProgress: controller.dispatchProgress,
      dispatchProgressSnapshot: _dispatchProgress,
      // 语音播报状态（tts_*）：只做状态展示，不引入播放（AGENTS.md §11）。
      // 与移动端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      ttsStatus: controller.ttsStatus,
      ttsStatusSnapshot: _ttsStatus,
      // 超时兜底（长时间无进展）：停掉流式光标 + 提示条，但**不禁用**取消。
      // 与移动端同步接线（两端构造点必须一致，否则一端功能缺失而测试仍绿）。
      staleTurnIds: controller.staleTurnIds,
      staleTurnIdsSnapshot: _staleTurnIds,
      // 离线写队列（issue #30）：断网时用户发的消息进「待发送」条而不是
      // 时间线——入队时还没有 turnId，而归约器按 turnId 去重，无 turnId 的
      // 本地项会在服务端 `user_message` 到达后渲染成两个气泡。
      //
      // 队列由 `outboxQueueProvider`（**非** autoDispose）持有：重试计时器
      // 必须活得比本页久，否则「断网发一条 → 退出对话 → 网络恢复」后消息
      // 永远不会被重试。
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
      // 且 `ChatHostPage` 未带 key、State 被复用，故页面无法自行察觉切换，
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
      // 图片类交付物在时间线内联显示缩略图。走 `UfsApi.thumbnail`（默认 256，
      // 服务端合法档位之一）。未注入时卡片退化为图标——见
      // `ConversationPage.onLoadThumbnailAgentFile`。
      //
      // 失败/501 由 `UfsApi.thumbnail` 归一为 null，卡片侧再退化为图标；
      // 这里不再包一层 try/catch（抛出的都是真异常，卡片自己会接住并记日志）。
      onLoadThumbnailAgentFile: _agentFilePreviewCallbacks().loadThumbnail,
      // 打开 / 定位**本地副本**。桌面端注入真实平台能力（`xdg-open` / `open`
      // / `explorer`，见 `bootstrap.dart` 的 `PlatformDesktopCapabilities`）。
      //
      // ⚠️ 移动端**有意不装配**这两个回调：它注入的是
      // `NoopDesktopCapabilities`，`openFile` / `revealPath` 恒 false，接上只会
      // 让用户点「打开」得到「无法打开文件」。回调为 null 时卡片不渲染菜单项
      // ——这正是 issue #6 要求的「菜单不出现，而不是出现后失败」。
      onOpenAgentFile: (file) => _openAgentFile(file),
      onRevealAgentFile: (file) => _revealAgentFile(file),
      // 预览优先读取已同步 / 已下载的本地副本，不可用时再访问 UFS。
      onPreviewAgentFile: _agentFilePreviewCallbacks(),
      // 打开 Markdown 回复里的链接。
      //
      // 走与 OIDC 登录同一个入口（`openInBrowser`，三平台分派在
      // `spb_platform` 的 `spawnSystemOpen`），不另引 `url_launcher`
      // ——理由见 `auth_browser.dart` 的注释。
      // 失败只记日志：链接点不开不该弹错误打断阅读。
      onOpenLink: (url, _) => unawaited(
        openInBrowser(url)
            .catchError((Object e) => SpbLog.warn('打开链接失败', {'error': '$e'})),
      ),
      onResolveConfirmation: _resolveConfirmation,
      onResolveFeedback: _resolveFeedback,
      onAcceptHabit: _acceptHabit,
      onEditAndAcceptHabit: _editAndAcceptHabit,
      onDismissHabit: _dismissHabit,
      onSnoozeHabit: _snoozeHabit,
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
      //
      // 发的是 `_effectiveAgentId` 而不是原始本地值：AppBar 标签显示的就是它
      // ——「标签写谁就发给谁」。若发原始值，新打开的对话（本地值仍为 null）
      // 会在标签写着「写作助手」时以 `routing.mode=auto` 发出去，服务端
      // `auto_agent` 可能换个人回答，且那个 agent 没有绑定行 → 拿不到 session
      // （见 super_partyb AGENTS.md 的「自动路由的代价」）。
      onSendAttachments: (submission) => submission.send(
        api: ref.read(chatApiProvider),
        controller: ref.read(chatStreamControllerProvider(userId)),
        groupId: widget.groupId,
        agentId: _effectiveAgentId,
      ),
      onSend: (text) => ref
          .read(chatStreamControllerProvider(userId))
          .send(
            input: text,
            agentId: _effectiveAgentId,
            routingMode: _effectiveAgentId == null ? 'auto' : 'manual',
          ),
      // 失败 turn 的重发：锁定**原 group + 原 agent**，`routingMode: manual`
      // 避免再次触发归属歧义确认。
      //
      // ## 为什么换一个新的 `request_id`
      //
      // `send` 不传 `requestId` 时服务端每次新建 turn。若沿用失败那轮的 id，
      // 服务端按 `(user_id, request_id)` 幂等命中会直接返回**那个已失败的
      // turn**，等于什么都没做（webapp `ChatMessageList.tsx:313` 的注释专门
      // 记了这一点）。故这里不传 requestId，由服务端生成。
      onRetryTurn: (text, agentId) => ref
          .read(chatStreamControllerProvider(userId))
          .send(
            input: text,
            groupId: widget.groupId,
            agentId: agentId ?? _effectiveAgentId,
            routingMode: 'manual',
          )
          .then((_) => null),
      // spec 卡动作：copy_text 已由页面内部回填输入框（_draft 通道），
      // 这里只需处理 send_next_input（直接发送）。goal_gate 的 spec 无动作，
      // 此分支当前不会命中，保留是为了服务端新增动作类型时老客户端仍能工作。
      onSpecAction: (action) {
        if (action.type == SpecUiActionType.sendNextInput &&
            action.nextInput.isNotEmpty) {
          unawaited(
            ref
                .read(chatStreamControllerProvider(userId))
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
      // 对话内搜索（搜的是**已加载的时间线**，含 agent 回复）。
      //
      // ## 为什么显式打开
      //
      // `ConversationPage.enableSearch` 默认 `false`：移动端 AppBar 在窄屏
      // 没有余量（issue #31），故不能默认开。桌面端有宽屏余量，显式打开。
      //
      // 忘了这一行**不会让任何页面测试失败**（页面测试自己传参），只会让
      // 用户界面上入口静默消失——`apps/spb_desktop/test/widget_test.dart`
      // 有一条从 router 层断言的用例专门钉住它。
      enableSearch: true,
    );

    // 「本对话有交付物未同步」提示条。
    //
    // ## 为什么包在对话页**外面**而不是塞进 ConversationPage
    //
    // 1. 语义上它属于**装配层**：判定要读同步游标与用户配置，而页面不掌握
    //    这些概念（见 `_checkGroupSync`）。
    // 2. 实际好处：`ConversationPage` 已有 46 个构造参数，且两端接线由
    //    `tools/check_wiring_parity.sh` 逐参数比对。加一个「只有桌面端会传」
    //    的参数就得再往守卫的豁免清单里加一条，而豁免清单每多一条，守卫能
    //    发现真实差异的能力就少一分。
    //
    // 位置选在 Scaffold **之上**（整页顶部）：它是关于「这个对话的产出」
    // 的整页级提示，不是某一轮 turn 的状态——故与 `ConversationPage` 内部
    // 那些状态条（活动 / 等待 / 离线）不在同一层级。
    final check = _syncCheck;
    Widget withHint(Widget child) {
      if (check == null) return child;
      return Column(
        children: [
          Material(
            // 提示条自带背景色，但外层 Material 提供 Scaffold 之上的
            // elevation/裁剪上下文（否则 Material 3 的 tint 会叠到页面底色上）。
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: SafeArea(
              bottom: false,
              child: GroupSyncHint(
                pendingCount: check.pendingCount,
                syncing: _syncingFromHint,
                onSync: _syncingFromHint ? null : () => _syncFromHint(),
                onDismiss: _syncingFromHint
                    ? null
                    : () {
                        ref
                            .read(groupSyncThrottleProvider)
                            .markTriggered(widget.groupId);
                        setState(() => _syncCheck = null);
                      },
              ),
            ),
          ),
          Expanded(child: child),
        ],
      );
    }

    // 从未展开过：完全不构建侧边栏（不取数，见 [_sidebarEverShown]）。
    if (!_sidebarEverShown) return withHint(conversation);

    // 待办面板按 turn 聚合待确认卡。groupItemsByTurn 是纯函数（领域层），
    // 分组逻辑与侧边栏渲染解耦。
    final turns = groupItemsByTurn(_items);
    // 本对话的待确认同步项（「工作区待处理」分区 + 待办徽标共用同一份数据）。
    // 取数住在 provider 里（`groupSyncTodoProvider`）：面板只在被切到的 tab 里
    // 构建，而徽标在没打开面板时就要是对的。
    final syncTodo =
        ref.watch(groupSyncTodoProvider(widget.groupId)).value ??
        const SyncTodoFeedState(loading: true);

    return withHint(
      Row(
        children: [
          Expanded(child: conversation),
          // 收起用 `Offstage` 而不是从树里移除：后者会销毁整个侧边栏子树，
          // 再展开时滚动位置归零、选中的 tab 重置回「交付物」、并重新发一轮
          // HTTP（用户报的「切换侧边栏后滚动条置顶」）。
          //
          // 代价：收起时子树仍占内存（实测 ~360 个 Element + ~157 个
          // RenderObject ≈ 130 KB，加上已加载的交付物清单，5666 个文件时
          // 约 2.6 MB）。只在「确实展开过」时出现，且换来了再展开零延迟、
          // 零请求、状态全在。详见 AGENTS.md §6.46。
          Offstage(
            offstage: !_showSidebar,
            child: Row(
              children: [
                // 侧边栏宽度固定：交付物树/待办列表都是窄列表，定宽比自适应更可预测
                // （自适应会随文件名长度抽动，阅读时很干扰）。
                const VerticalDivider(width: 1, thickness: 1),
                SizedBox(
                  width: 320,
                  child: ChatSidebar(
                    onClose: () => setState(() => _showSidebar = false),
                    tabs: [
                      ChatSidebarTab(
                        label: '交付物',
                        icon: Icons.folder_outlined,
                        content: GroupDeliverablesPanel(
                          // groupId 变化时面板自行清空本地路径并重拉（见其类文档）。
                          groupId: widget.groupId,
                          // tab 标签已显示「交付物」，面板内不再重复标题（仅保留刷新按钮 +
                          // 文件计数这个工具条），避免与 tab 标签在视觉上紧邻重复。
                          title: '',
                          // 用 provider 取数：注入的是**不带参数的取数函数**，
                          // groupId 已由面板自己传入。
                          loadFiles: () => Future.microtask(
                            () => ref.refresh(
                              groupDeliverablesProvider(widget.groupId).future,
                            ),
                          ),
                          onDownload: (file) =>
                              ref.read(downloadDeliverableProvider)(file),
                          onOpen: (path) =>
                              ref.read(openDeliverableProvider)(path),
                          onReveal: (path) =>
                              ref.read(revealDeliverableProvider)(path),
                          // 应用内预览（与时间线卡片同一套能力）。不接的话，
                          // 「看一眼这份产出」必须先在侧栏下载、再去文件管理器
                          // 里用系统程序打开——面板本身又是最方便浏览产出的入口。
                          onPreview: _agentFilePreviewCallbacks(),
                          // 已同步到本地目录的交付物直接可打开（不必先在本面板下载）。
                          //
                          // 用 `watch` 而不是 `read`：索引是异步加载的（FutureProvider），
                          // watch 让「加载完成」触发本页重建，菜单项从禁用变为可用；
                          // read 会永远拿到第一次构建时那个「尚未加载」的版本。
                          resolveLocalPath: ref.watch(
                            resolveLocalDeliverableProvider(widget.groupId),
                          ),
                          // SSE 推送新文件时 bump（见 _onItemsChanged）。
                          reloadToken: _deliverablesReloadToken,
                        ),
                      ),
                      ChatSidebarTab(
                        label: '待办',
                        icon: Icons.checklist_outlined,
                        // 徽标 = 两类待办**分别计数**（`3+1` 而不是 `4`）：确认卡
                        // 阻塞对话，同步事项不阻塞，相加会虚报「有多少事在等我」。
                        badge: todoBadgeLabel(
                          turns.fold(
                            0,
                            (sum, t) => sum + t.pendingConfirmations.length,
                          ),
                          syncTodo.enabled ? syncTodo.items.length : 0,
                        ),
                        // 徽标是 `3+1` 这种非加法，必须给一句解释（悬停可见、
                        // 读屏可读），否则用户会把它当「4 件事」。
                        badgeTooltip: todoBadgeHint(
                          turns.fold(
                            0,
                            (sum, t) => sum + t.pendingConfirmations.length,
                          ),
                          syncTodo.enabled ? syncTodo.items.length : 0,
                        ),
                        content: GroupTodosPanel(
                          turns: turns,
                          onResolveConfirmation: _resolveConfirmation,
                          resolvingIds: _resolvingConfirmations,
                          // 切 group 时清空折叠状态（旧对话的展开位置对新对话无意义）。
                          reloadKey: widget.groupId,
                          // tab 标签已命名「待办」，不重复面板标题。
                          showHeader: false,
                          // 「工作区待处理」分区（groupsync 挂起的文件）。
                          syncSection: _syncTodoSection(syncTodo, turns),
                        ),
                      ),
                      ChatSidebarTab(
                        label: '设置',
                        icon: Icons.tune,
                        content: _group == null
                            // 权威状态未就绪：不能渲染面板——面板的每个控件都要读
                            // metadata（键缺失会被当成「全部关闭」），先渲染会显示一个
                            // 假的「全关」状态，用户可能在加载完成前就去点它。
                            ? GroupSettingsLoading(
                                error: _groupError,
                                onRetry: _loadGroup,
                              )
                            : GroupSettingsPanel(
                                group: _group!,
                                busy: _settingsBusy,
                                // tab 标签已命名「设置」，不重复面板标题。
                                showHeader: false,
                                // 每个回调都只带**变化的那一个键**，由
                                // GroupSettingsUseCase 补一次 getGroup 拿权威状态
                                // （写端点只回布尔）。
                                onSaveGoal: (text) => _runSetting(
                                  () => ref
                                      .read(groupSettingsUseCaseProvider)
                                      .saveGoal(widget.groupId, text),
                                ),
                                onToggleGoalGate: (enabled) => _runSetting(
                                  () => ref
                                      .read(groupSettingsUseCaseProvider)
                                      .toggleGoalGate(widget.groupId, enabled),
                                ),
                                onSaveMaxAutoTurns: (turns) => _runSetting(
                                  () => ref
                                      .read(groupSettingsUseCaseProvider)
                                      .saveMaxAutoTurns(widget.groupId, turns),
                                ),
                                // 群级 follow-up-suggest / habit-suggest 开关已随
                                // 服务端移除（2026-11）：准入迁到 /me/preferences
                                // 个人运行时开关（设置页个人偏好卡）。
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
                                    ),
                                // 重新生成标题（Go 210db5f3）：重置后下一轮
                                // turn 成功完成时 Title Gate 自动重新起名。
                                // 走 GroupSettingsUseCase 写后回读权威 group
                                //（标题回占位符立即反映到 AppBar）。
                                onRegenerateTitle: () => _runSetting(
                                  () => ref
                                      .read(groupSettingsUseCaseProvider)
                                      .regenerateTitle(widget.groupId),
                                ),
                              ),
                      ),
                      ChatSidebarTab(
                        label: '目标',
                        icon: Icons.history,
                        content: GoalHistoryPanel(
                          // 历史列表是**独立端点**（`GET /chat/groups/:id/goals`），
                          // 与 `_group.currentGoal` 快照不同源。故不用 `_group`，
                          // 由面板自己拉；写完后它也会自己回读（见面板的 `_run`）。
                          load: () => ref
                              .read(goalApiProvider)
                              .listGoals(widget.groupId),
                          currentGoalId: _goalId.isEmpty ? null : _goalId,
                          busy: _settingsBusy,
                          // tab 标签已命名「目标」，不重复面板标题。
                          showHeader: false,
                          // 切对话时重拉（Flutter 会复用面板 State）。
                          reloadToken: widget.groupId,
                          onSwitch: (goalId) => _runGoalWrite(
                            // 切回必须允许「当前无目标」——那正是它存在的场景。
                            () => ref
                                .read(goalApiProvider)
                                .switchGoal(widget.groupId, goalId),
                            requireGoal: false,
                          ),
                          onSetStatus: (goalId, status) => _runGoalWrite(
                            // 同上：给一个无当前目标的对话归档旧目标，是清理历史的
                            // 正常用法。
                            () => ref
                                .read(goalApiProvider)
                                .updateGoalStatus(goalId, status),
                            requireGoal: false,
                          ),
                          // 新建目标（issue #17）。`requireGoal: false`：正是**没有**
                          // 当前目标时才最需要它。
                          //
                          // `tasksSource: manual` 必须显式传：它决定重新展开时能否
                          // 覆盖任务清单，`manual` = 人工创建，LLM 展开不会覆盖。
                          // `autoStart` 来自新建对话框的“创建后开启「自动实现目标」”勾选
                          //（Go 040855fe 的 auto_start，非 null 即提交）。
                          onCreate: (goalText, {autoStart = false}) =>
                              _runGoalWrite(
                                () => ref
                                    .read(goalApiProvider)
                                    .createGoal(
                                      widget.groupId,
                                      goalText: goalText,
                                      tasksSource: GoalTasksSource.manual,
                                      autoStart: autoStart,
                                    ),
                                requireGoal: false,
                              ),
                        ),
                      ),
                      ChatSidebarTab(
                        label: '任务',
                        icon: Icons.flag_outlined,
                        // 徽标 = 未完成任务数（用户一眼看出还剩几件事）。
                        // 单一来源，直接转成文案（徽标是 String，见
                        // `ChatSidebarTab.badge` 的说明：待办要能显示 `3+1`）。
                        badge: _unfinishedTaskCount > 0
                            ? '$_unfinishedTaskCount'
                            : null,
                        content: GoalTasksPanel(
                          // 快照来自 `_group.currentGoal`，而它由 `goal_updated` SSE
                          // 事件实时刷新（见 `_onGoalUpdated`）——本面板不自己轮询。
                          snapshot: _goalSnapshot,
                          decisions: _gateDecisions,
                          busy: _settingsBusy,
                          // tab 标签已命名「任务」，不重复面板标题。
                          showHeader: false,
                          // 切对话时清掉新增框里的半截草稿。
                          reloadToken: widget.groupId,
                          onReload: _reloadGoalTasks,
                          onSetStatus: (taskId, status) => _runGoalWrite(
                            () => ref
                                .read(goalApiProvider)
                                .setTaskStatus(_goalId, taskId, status),
                          ),
                          onCreate: ({required title, description}) =>
                              _runGoalWrite(
                                () => ref
                                    .read(goalApiProvider)
                                    .createTask(
                                      _goalId,
                                      title: title,
                                      description: description,
                                      // ⚠️ 必须显式传 manual：服务端只在 origin != 'llm' 时
                                      // 把 tasks_source 置为 manual，否则人工新增的任务会在
                                      // 下次 LLM 展开时被当作可覆盖项删掉。
                                      origin: GoalTaskOrigin.manual,
                                    ),
                              ),
                          // 编辑任务标题/描述。
                          //
                          // ⚠️ 服务端语义：`''` = 清除、`null` = 不改。面板已把
                          // 输入框的当前值（含空串）显式传下来，故这里**不能**再用
                          // `?? ` 或条件判断把它转回 null——那会把「用户清空描述」
                          // 变成「不修改描述」。
                          onUpdateTask: (taskId, {title, description}) =>
                              _runGoalWrite(
                                () => ref
                                    .read(goalApiProvider)
                                    .updateTask(
                                      _goalId,
                                      taskId,
                                      title: title,
                                      description: description,
                                    ),
                              ),
                          onDelete: (taskId) => _runGoalWrite(
                            () => ref
                                .read(goalApiProvider)
                                .deleteTask(_goalId, taskId),
                          ),
                          onReorder: (taskIds) => _runGoalWrite(
                            () => ref
                                .read(goalApiProvider)
                                .reorderTasks(_goalId, taskIds),
                          ),
                          onResetForExpand: () => _runGoalWrite(
                            () => ref
                                .read(goalApiProvider)
                                .resetForExpand(_goalId),
                          ),
                        ),
                      ),
                      // 执行计划 tab：查看计划，停用「自动实现目标」待执行计划。
                      //
                      // ## 为什么与「任务」分开而不是并入
                      //
                      // 「任务」是当前目标的任务清单（`chat_goal_tasks`），本 tab 是
                      // **到点自动接着跑**的排程（`chat_turn_schedules`）。前者回答
                      // 「还剩什么事」，后者回答「它接下来还要自己跑几次、怎么叫停」
                      // ——不同实体、不同端点、不同时间方向（将来时 vs 现在时）。
                      ChatSidebarTab(
                        label: '执行计划',
                        icon: Icons.schedule_outlined,
                        content: AutoSchedulesPanel(
                          // 列表是独立端点（`GET /api/chat/groups/:id/auto-schedules`），
                          // 与 `_group` 快照不同源。用例内部会先取 `_group` 的
                          // activeSession.agentId，再本地按 group 过滤（见其类文档）。
                          load: () => ref
                              .read(autoSchedulesUseCaseProvider)
                              .load(widget.groupId),
                          onStopAll: () => ref
                              .read(autoSchedulesUseCaseProvider)
                              .stopAll(widget.groupId),
                          // tab 标签已命名「执行计划」，不重复面板标题。
                          showHeader: false,
                          // 切对话时重拉（Flutter 会复用面板 State）。
                          reloadToken: widget.groupId,
                        ),
                      ),
                      // 动态 tab：**始终可见**，不再只在非发布构建展示。
                      //
                      // 此前它叫「诊断」，由 `showDebugPanelProvider`（=
                      // `!SpbEnv.isRelease`）门控，理由是「工具入参与 gate 决策是
                      // 内部视图」。但那让**发布版的用户**完全无法回答两个最常
                      // 报障的问题——「它卡在哪一步」「它为什么自己又跑了一轮」，
                      // 而时间线折叠之后也需要一个替代视图承接被收起的过程信息。
                      //
                      // 内容仍是只读事实（工具调用 + gate 决策 + 当前状态），不含
                      // 凭据、不含管理面操作，没有理由藏起来。逐条仍默认折叠。
                      ChatSidebarTab(
                        label: '动态',
                        icon: Icons.monitor_heart_outlined,
                        content: GroupActivityPanel(
                          items: _items,
                          activities: _activities,
                          decisions: _gateDecisions,
                          staleTurnIds: _staleTurnIds,
                          executionStatus: _executionStatus,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 提交确认卡选择（内联卡与待办面板共用）。
  ///
  /// ## 为什么要记 busy 集合
  ///
  /// 同一张卡在两处可点（时间线内联 + 侧边栏待办）。若只靠按钮自身禁用，
  /// 两处的 busy 状态互不相知，用户可以在侧边栏点一下、又回时间线再点一下。
  /// busy 集合按 confirmationId 去重，两处共享。
  ///
  /// 动作文案 → 服务端 action 的映射见 [_optionToAction]。
  void _resolveConfirmation(
    String groupId,
    String confirmationId,
    String option,
  ) {
    if (_resolvingConfirmations.contains(confirmationId)) return;
    setState(() => _resolvingConfirmations.add(confirmationId));
    // 动作文案 → 服务端 action。
    //
    // 真实路径：POST /api/chat/groups/:group_id/confirmations/:id/resolve
    // （挂载点 ext_routes.go:39 的 registerConfirmRoutes + router.go 的 /api 组）。
    // 服务端 `misc.go:resolve` 绑定 `{action, comment}`，且把 action 写进
    // `resolved_action`；status 固定为 `resolved`（见 `chat_confirmations`
    // 的 CHECK 约束：pending|resolved|expired|cancelled）。
    // 故这里必须传**动作**而非 `resolved` 这类状态词。
    ref
        .read(chatApiProvider)
        .resolveConfirmation(
          groupId,
          confirmationId,
          action: _optionToAction(option),
        )
        .whenComplete(() {
          // 成功与失败都解锁：失败时应允许重试（不重抛、不弹错误打断阅读，
          // 与内联路径的既有行为一致）。
          if (mounted) {
            setState(() => _resolvingConfirmations.remove(confirmationId));
          }
        })
        .catchError((Object e) {
          debugPrint('确认提交失败: $e');
        });
  }

  /// 提交归属反馈（「这条消息归到这个对话对吗」）。
  ///
  /// ## 为什么这里**不**吞异常（与 [_resolveConfirmation] 不同）
  ///
  /// 确认卡失败后服务端会在同一个 turn 内回 `confirmation_resolved`/
  /// `confirmation_expired` 重新收敛，UI 不会卡在中间态。归属反馈没有这条
  /// 回路：回执是一次性 CAS，失败就是失败，必须把错误交给页面去提示。
  ///
  /// 此前这里 `.catchError(debugPrint)`，加上请求体键名错误，就变成了用户
  /// 报障的「点了没反应」（见 `ChatApi.resolveFeedback` 的说明）。
  ///
  /// busy 集合按 token 去重——页面内 busy 已有一层，这里是第二层（
  /// 与 [_resolvingConfirmations] 同样防止「两处可点」时的重复提交）。
  Future<void> _resolveFeedback(String token, bool correct) async {
    if (_resolvingFeedback.contains(token)) return;
    setState(() => _resolvingFeedback.add(token));
    try {
      await ref.read(chatApiProvider).resolveFeedback(token, correct: correct);
    } finally {
      if (mounted) setState(() => _resolvingFeedback.remove(token));
    }
  }

  /// 接受习惯建议。
  ///
  /// ## 为什么用 `HabitApi` 而不是 `ChatStreamController`
  ///
  /// 建议卡虽在对话里，但它的端点是 `/api/chat/habit-suggestions/:id/resolve`
  /// （属习惯域，不是发消息）。走发消息通道会把「接受建议」变成一条普通用户
  /// 消息——服务端不认这种回执，且会在时间线里多出一条毫无意义的用户气泡。
  ///
  /// 成功/失败都只记日志：**结果的权威呈现是 `habit_suggestion_resolved`
  /// 事件**（服务端 resolve 后会广播，归约器把卡片换成结果行）。在这里乐观
  /// 更新本地状态反而会与事件打架（重放/延迟到达时出现双重状态）。
  void _acceptHabit(HabitSuggestionItem s) {
    unawaited(
      ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.accept,
          )
          .catchError((Object e) {
            debugPrint('接受习惯建议失败: $e');
            _showHabitError('接受失败，请重试');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
    );
  }

  /// 就地编辑后接受（`action=edit_and_accept` + `pattern_patch`）。
  ///
  /// ## 为什么不做乐观更新
  ///
  /// 与 [_acceptHabit] 同约定：结果的权威来源是服务端随后推送的
  /// `habit_suggestion_resolved` 事件（归约器会原地更新卡片）。乐观更新会让
  /// 「patch 被服务端静默忽略」（如格式不对——`applyPatternPatch` 不报错）
  /// 的情况显示成「已按你的修改生效」。
  ///
  /// 失败只记日志 + 弹提示：事件不会到来，卡片会继续停在未处理态，用户可重试。
  void _editAndAcceptHabit(HabitSuggestionItem s, Map<String, dynamic> patch) {
    unawaited(
      ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.editAndAccept,
            patternPatch: patch,
          )
          .catchError((Object e) {
            debugPrint('编辑并接受习惯建议失败: $e');
            _showHabitError('保存失败，请重试');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
    );
  }

  /// 忽略习惯建议（服务端写 24h 冷却窗口）。
  void _dismissHabit(HabitSuggestionItem s) {
    unawaited(
      ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.dismiss,
          )
          .catchError((Object e) {
            debugPrint('忽略习惯建议失败: $e');
            _showHabitError('操作失败，请重试');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
    );
  }

  /// 稍后提醒。
  ///
  /// `snooze_until` 由 [HabitSnoozeOption.until] 算（UTC）——**不在本处手写
  /// 时间计算**：服务端解析失败会静默回退冷却时长（不报错），格式错了用户会
  /// 发现「明明选了 1 小时后，却要等一天」。
  void _snoozeHabit(HabitSuggestionItem s, HabitSnoozeOption option) {
    unawaited(
      ref
          .read(habitApiProvider)
          .resolveSuggestion(
            s.suggestionId,
            action: HabitSuggestionAction.snooze,
            snoozeUntil: option.until(DateTime.now()),
          )
          .catchError((Object e) {
            debugPrint('延后习惯建议失败: $e');
            _showHabitError('操作失败，请重试');
            return const HabitSuggestionResolveResult(resolved: false);
          }),
    );
  }

  void _showHabitError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// 监听 controller.gateDecisions：更新诊断面板数据。
  void _onGateDecisionsChanged(List<GateDecision> decisions) {
    if (!mounted) return;
    setState(() => _gateDecisions = decisions);
  }

  /// 监听 controller.staleTurnIds：驱动对话页的超时兜底提示。
  ///
  /// 集合通常只有 0 或 1 个元素（同一 group 的 turn 串行执行）。
  void _onStaleTurnIdsChanged(Set<String> ids) {
    if (!mounted) return;
    setState(() => _staleTurnIds = ids);
  }

  /// 监听 controller.activities：驱动对话页的空窗期进度指示。
  void _onActivitiesChanged(Map<String, TurnActivitySnapshot> activities) {
    if (!mounted) return;
    setState(() => _activities = activities);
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

  /// 监听 controller.executionStatus：驱动对话页的等待/重试提示。
  void _onExecutionStatusChanged(ExecutionStatus? status) {
    if (!mounted) return;
    setState(() => _executionStatus = status);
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

  /// 「工作区待处理」分区（待办面板顶部，与确认卡分区并列）。
  ///
  /// 服务端 groupsync 未启用（`enabled: false`）时返回 null：那是「用户无从
  /// 处理」的状态（worker 没跑），占一块待办面板的位置只会让人以为出了别的问题。
  ///
  /// 数据与动作都注入：动作直接调 API（与设置页那个区块共用同一个端点，
  /// 只是范围从「同步范围」收窄到本对话）。
  ///
  /// ## 没有东西可展示时返回 null，而不是注入一个空区块
  ///
  /// `WorkspaceSyncTodoSection` 自己会把「无待确认项」渲染成 `SizedBox.shrink()`，
  /// 但对 `GroupTodosPanel` 而言「注入了 syncSection」就等于「这块有内容」——
  /// 它据此决定要不要渲染「没有待处理的确认」占位。groupsync 正常开启而本对话
  /// 没有挂起文件时（**最常见**的状态），注入一个空区块会让待办面板整块变空白。
  /// 故这里先把空态短路成 null。
  Widget? _syncTodoSection(SyncTodoFeedState state, List<TurnGroup> turns) {
    if (!state.enabled) return null;
    if (state.items.isEmpty && state.error == null) return null;
    return WorkspaceSyncTodoSection(
      items: state.items,
      enabled: state.enabled,
      loading: state.loading,
      error: state.error,
      // 重拉而不是重建 provider：后者会让徽标与面板短暂回到「加载中」。
      onRetry: () =>
          ref.read(groupSyncTodoFeedProvider(widget.groupId)).refresh(),
      // 复用 build 里已算好的 turns（不重复分组）。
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

  /// 监听 controller.items：更新待办面板数据，并在出现新的 `AgentFileItem`
  /// 时 bump 交付物刷新令牌。
  ///
  /// ## 为什么用「见过 id 集合」而不是 items.length
  ///
  /// 长度增长不代表有新文件：向上翻历史回填会让长度增加，去重会减少，
  /// 软删会让文件消失。以「上次见过的文件 id」为基线，只在新 id 出现时刷新。
  ///
  /// ## 为什么只 bump 令牌，不直接调 provider
  ///
  /// 面板可能未展开（`groupDeliverablesProvider` 是 autoDispose，无人监听时
  /// 本就不该取数）。bump 令牌是无副作用的；展开后首帧会拉到最新。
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
    _seenFileItemIds = ids;

    // 待确认集合的身份（见 `_seenConfirmationIds` 的文档）。
    final confIds = <String>{
      for (final item in items)
        if (item is ConfirmationItem) '${item.confirmationId}:${item.resolved}',
    };
    final baseline = _seenConfirmationIds;
    _seenConfirmationIds = confIds;
    // 首次建基线不刷新（对话列表页本就在拉，再刷一次是重复请求）；
    // 之后只要集合有增/减/状态变化就刷新角标。
    final confirmationsChanged =
        baseline != null && !_setEquals(baseline, confIds);

    // 系统通知由应用级 NoticeCenter 消费站内通知，避免 SSE 与轮询重复提醒。

    if (!mounted) return;
    // 同一次 setState 里同时更新待办面板的数据与交付物刷新令牌：
    // items 流推送时两者都要变，分开 setState 会多一次重建。
    //
    // 「动态」面板不在这里另存一份工具调用快照——它直接从 `_items` 派生
    // （多一份派生缓存就多一处会与 `_items` 不同步的地方）。
    setState(() {
      _items = items;
      if (!isFirstSync && hasNew) _deliverablesReloadToken++;
    });

    // 对话页处理确认后使首页数据失效，下次返回时重新查询。
    // 必须失效源列表；只刷新派生计数会继续读取旧的缓存结果。
    if (confirmationsChanged) {
      ref.invalidate(pendingConfirmationsProvider);
    }
  }

  /// 集合内容相等（`Set` 的 `==` 是**引用**相等，不能用）。
  static bool _setEquals(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  /// 下载 agent 文件产物到本地（时间线卡片的「下载」按钮）。
  /// 与交付物面板共用下载入口，成功后刷新当前面板。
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

  /// 用默认程序打开 agent 文件；本地没有则先下载再打开。
  //
  // ## 为什么是「先下载再打开」而不是「未下载就报错」
  //
  // 交付物面板靠**同步目录索引**判断可打开性（`resolveLocalPath`），而时间线
  // 卡不掌握那个索引（见 `AgentFileCard` 的类文档：**有意不接**
  // `resolveLocalPath`）。若因此要求「必须先手动点一次下载」，用户看到的就是
  // 一个永远报「无法打开文件」的菜单项。自动补下载让这个动作真正可用，
  // 且复用同一条下载链路（同一落地目录、同一路径穿越防御）。
  //
  // 返回 false = 未能发起（无 id / 已删除 / 下载不到字节 / 平台不支持），
  // 卡片据此给一句反馈，不静默无响应。
  Future<bool> _openAgentFile(AgentFileItem file) async {
    final path = await _ensureAgentFileLocal(file);
    if (path == null) return false;
    return ref.read(desktopCapabilitiesProvider).openFile(path);
  }

  /// 在文件管理器中定位 agent 文件（同样本地没有则先下载）。
  Future<bool> _revealAgentFile(AgentFileItem file) async {
    final path = await _ensureAgentFileLocal(file);
    if (path == null) return false;
    return ref.read(desktopCapabilitiesProvider).revealPath(path);
  }

  /// 打开 / 定位与下载共用记录，已有本地副本时不再重复请求。
  Future<String?> _ensureAgentFileLocal(AgentFileItem file) async {
    final id = file.ufsFileId;
    if (id == null || id.isEmpty || file.isDeleted) return null;
    final entry = agentFileDownloadEntry(file, widget.groupId);
    final synced = await AgentFilePreviewActions(
      ref,
      widget.groupId,
    ).syncedAgentFilePath(file, entry);
    if (synced != null) return synced;
    final existing = await ref
        .read(downloadedFileStoreProvider)
        .localPath(widget.groupId, entry);
    if (existing != null) return existing;
    final path = await ref.read(downloadDeliverableProvider)(entry);
    return path.isEmpty ? null : path;
  }

  AgentFilePreviewCallbacks _agentFilePreviewCallbacks() =>
      AgentFilePreviewActions(ref, widget.groupId).callbacks();

  /// 选项文案映射为服务端 action。
  ///
  /// 服务端只把 action 存进 `resolved_action`（当前无下游消费者），故映射错误
  /// 不会造成功能异常；但保留正确语义以便将来接入。
  static String _optionToAction(String option) => switch (option) {
    '继续' => 'approve',
    '取消' => 'reject',
    _ => option,
  };
}
