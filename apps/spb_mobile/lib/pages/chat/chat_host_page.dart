import 'dart:async';

import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

import '../../providers.dart';
import 'agent_file_preview_actions.dart';

/// 对话时间线。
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
  void didUpdateWidget(ChatHostPage oldWidget) {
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
  /// `ChatHostPage` 实例（State 不共享），刷新令牌与 `_group` 都不一致。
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
  /// `ChatHostPage` 实例（State 不共享），`_resolvingConfirmations` 的 busy 态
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
  /// 与桌面端同构（见 `ChatHostPage` 在桌面端的同名方法）：groupsync 未启用时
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
  /// 另一个 `ChatHostPage` 实例（State 不共享），写成功后回写的是那个实例的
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
                // 同 `_openSettings` 的理由：新路由会得到另一个 `ChatHostPage`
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
  /// `_settingsBusy`），否则写成功后回写的是另一个 `ChatHostPage` 实例。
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
  /// 不用 provider：这些数据都在 `ChatHostPage` 的 State 里（见本文件多处注释：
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
  /// `_settingsBusy`），否则写成功后回写的是另一个 `ChatHostPage` 实例。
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
      AgentFilePreviewActions(ref, widget.groupId).callbacks();

  static String _optionToAction(String option) => switch (option) {
    '继续' => 'approve',
    '取消' => 'reject',
    _ => option,
  };
}
