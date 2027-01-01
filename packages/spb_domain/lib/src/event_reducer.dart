import 'dart:convert';

import 'package:spb_models/spb_models.dart';

import 'conversation_item.dart';
import 'error_code.dart';
import 'execution_status.dart';
import 'gate_decision.dart';
import 'routing_attribution.dart';
import 'spec_ui.dart';
import 'tts_status.dart';
import 'turn_activity.dart';

part 'event_reducer_items.dart';
part 'event_reducer_messages.dart';
part 'event_reducer_reduction.dart';
part 'event_reducer_tools.dart';

/// 最后一个 turn 的运行状态（webapp `deriveStreamLifecycle` 的客户端等价物）。
///
/// ## 为什么需要它（而不是只有 [EventReducer.inFlightTurnIds]）
///
/// [EventReducer.inFlightTurnIds] 的判据是**流式标记**（`isStreaming` / 未配对的
/// `tool_call`），而流式标记只由**增量帧**（Transient）产生。重开对话时回填的
/// 全是落库的权威帧 → 流式标记恒为空 → 一个仍在服务端运行的 turn 被当成静止。
///
/// 故需要一条与「有没有流式标记」无关的结构推断：**最后一个 turn 有没有终态
/// 事件**（`done` / `error`）。见 [EventReducer.lastTurnRunState]。
///
/// 四种状态与 webapp 的 `StreamLifecycle` 对齐：`idle`（无 turn）/ `preparing`
/// （只有用户消息，agent 还没动）/ `streaming`（已有 agent 侧产物）/
/// `terminal`（收到过终态事件）。**只有前两者之外的两种需要看门狗**。
enum LastTurnRunState {
  /// 时间线里没有任何可归属的 turn。
  idle,

  /// 最后一个 turn 只有用户消息（已提交，agent 尚未产出）。
  preparing,

  /// 最后一个 turn 已有 agent 侧产物（可能仍在跑）。
  streaming,

  /// 最后一个 turn 收到过终态事件（`done` / `error`）。
  terminal,
}

/// 把服务端事件流归约成可渲染的对话项列表。
///
/// ## 核心不变式
///
/// **同一 turn 全部 `message` 事件拼接即完整回复**（Go API 约定，`final_message`
/// 已废弃）。因此归约的关键是正确区分「增量」与「权威帧」：
///
/// | 事件形态 | `transient` | 处理方式 |
/// |---|---|---|
/// | 流式增量 | `true` | **追加**到当前段落 |
/// | 权威帧 | `false` | **替换**当前段落（段级完整文本） |
///
/// 权威帧存在的意义：增量可能在断线期间丢失，权威帧是服务端落库的完整快照，
/// 收到后应覆盖累积结果，避免残缺。
///
/// 第二条不变式：**同一 turn 只渲染一个用户气泡**。`user_message` 由客户端乐观
/// 回显与服务端广播各产生一次（同一 turnId），归约时按 turnId 原位合并。
///
/// ## 为什么是纯函数
///
/// 归约逻辑是对话 UI 的正确性核心，必须能脱离 Flutter 单测。所有状态显式传入，
/// 无隐藏可变状态（对比「在 State 里直接 mutate」的做法）。
///
/// ## 文件布局（2026-12 拆分，单文件曾 1825 行、`reduce` 单函数 949 行）
///
/// | 文件 | 内容 |
/// |---|---|
/// | 本文件 | 对外 API（`reduce` / 查询）、[ReductionResult]、[LastTurnRunState] |
/// | `event_reducer_reduction.dart` | 单趟累加器 `_Reduction`：顶部通道收集 + 按事件族分发 |
/// | `event_reducer_messages.dart` | 用户消息 / 正文 / 思考 / 终态 / 归属判定 |
/// | `event_reducer_tools.dart` | `tool_call` / `tool_result` 的按 (turnId, callId) 合并 |
/// | `event_reducer_items.dart` | 卡片类事件（确认/建议/目标/反馈/文件/习惯/诊断）与合并助手 |
///
/// 拆分的判据是「行为逐条不变」：同库 part 文件保持私有命名空间，
/// 全部既有测试（`event_reducer_test.dart` 等）零改动通过。
class EventReducer {
  const EventReducer();

  /// 归约结果。
  ///
  /// [items] 按时间正序（旧 → 新）；[lastEventId] 是最后一个**落库**事件的 ID，
  /// 供 SSE 断线重连作 cursor（Transient 事件无有效 ID，不能用作游标）。
  static ReductionResult reduce(Iterable<ChatEvent> events) {
    final reduction = _Reduction();
    for (final ev in events) {
      reduction.apply(ev);
    }
    return reduction.toResult();
  }

  /// 把 `FollowUpSuggestionItem` 钉到**所属 turn 的末尾**。
  ///
  /// 为什么不能只靠 seq 排序：2026-11-18 起服务端把「后续提问建议」改成
  /// **正文之前**发布（super_partyb `chatexec/pigo_followup.go` 的顺序反转）。
  /// 旧措辞是「先写正文、再发建议」，在 tool-loop 里不可执行——正文写完再调工具，
  /// 工具返回后模型必然还要再说一句话，于是把正文重写一遍，同一 turn 落两份完整
  /// 答案（两个气泡、TTS 念两遍、IM 回执拼两遍；现场见 super_partyb
  /// `apps/go-api/docs/2026-11-18-followup-suggest-ordering.md`）。顺序反转后建议事件
  /// 的 seq 小于正文帧，按 seq 排就会**先出现卡片、后出现答案**。
  ///
  /// 建议卡语义上是「读完之后可以继续问什么」，永远属于 turn 尾部，因此这里按
  /// 归属重排：同一 turn 内非建议项保持原有相对顺序，建议项整体后移到最后。
  /// 不删不改内容（与「过滤重复」不同），重放幂等：已排好的列表再跑一遍不变。
  static List<ConversationItem> _pinFollowUpsToTurnEnd(
    List<ConversationItem> items,
  ) {
    // 需要重排的 turn：其建议项后面还有同 turn 的其他项。
    // 空 turnId（不应存在）无从判断边界，保持原位。
    final needs = <String>{};
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item is! FollowUpSuggestionItem || item.turnId.isEmpty) continue;
      for (var j = i + 1; j < items.length; j++) {
        final later = items[j];
        if (later.turnId != item.turnId) continue;
        if (later is FollowUpSuggestionItem) continue;
        needs.add(item.turnId);
        break;
      }
    }
    if (needs.isEmpty) return items;

    final result = List<ConversationItem>.of(items);
    for (final turnId in needs) {
      final slots = <int>[];
      for (var i = 0; i < result.length; i++) {
        if (result[i].turnId == turnId) slots.add(i);
      }
      final rest = <ConversationItem>[];
      final followUps = <ConversationItem>[];
      for (final i in slots) {
        final item = result[i];
        (item is FollowUpSuggestionItem ? followUps : rest).add(item);
      }
      final merged = <ConversationItem>[...rest, ...followUps];
      for (var k = 0; k < slots.length; k++) {
        result[slots[k]] = merged[k];
      }
    }
    return result;
  }

  /// 仍在进行中的 turn id 集合。
  ///
  /// ## 它解决什么问题
  ///
  /// 「超时兜底」（距最后一条事件过久仍未收到 `done` 时停掉流式光标）需要知道
  /// **哪些 turn 还在跑**。归约结果本身不携带这个答案：`done` 丢失后流式标记
  /// 永远为 true，而 UI 无从区分「刚起跑」与「卡死十分钟」。
  ///
  /// ## 为什么算「未完成的工具调用」也算进行中
  ///
  /// 长工具（构建 / 大范围检索 / 下载）期间既没有正文也没有思考，只有一条
  /// `tool_call`。只看 [AssistantMessageItem.isStreaming] 会漏掉这一段——而它
  /// 恰恰是最容易长时间静默、最需要兜底的情形。
  ///
  /// ## 为什么是纯查询而不是给 [reduce] 加参数
  ///
  /// 「强制封段」会制造两个真实缺陷：
  ///
  /// 1. **重复气泡**：该段 `isStreaming` 变 false 后，若 turn 其实仍在跑、增量帧
  ///    恢复到达，归约器的段落索引是从头重建的，会新建一个
  ///    [AssistantMessageItem]——同一个 turn 渲染出两个气泡。
  /// 2. **编造**：[`_sealStreaming`] 会把未配对的工具调用写成
  ///    `isComplete: true, output: '(无输出)'`，而 turn 可能还在后台跑。
  ///
  /// 故归约结果保持不变，只把「谁在跑」这个事实**派生**出来，由消费方决定
  /// 怎么呈现（webapp 的 `deriveStreamLifecycle` 同一取向）。
  ///
  /// ## 回填出来的历史 turn 不在其中（已知边界）
  ///
  /// 流式增量是 Transient（不落库），timeline 回填拿到的 `message` 全是权威帧
  /// （`isStreaming == false`）。故「重开对话时服务端仍在跑」本函数返回空。
  /// 这个形态由 [lastTurnRunState] 覆盖（判据不同：结构推断而非流式标记）。
  static Set<String> inFlightTurnIds(Iterable<ConversationItem> items) {
    final ids = <String>{};
    for (final it in items) {
      // turnId 为空无法关联到任何 turn（历史数据或异常载荷）。
      if (it.turnId.isEmpty) continue;
      final inFlight = switch (it) {
        AssistantMessageItem(:final isStreaming) => isStreaming,
        ThoughtItem(:final isStreaming) => isStreaming,
        ToolCallItem(:final isComplete) => !isComplete,
        _ => false,
      };
      if (inFlight) ids.add(it.turnId);
    }
    return ids;
  }

  /// 最后一个 turn 的运行状态（**结构推断**，与流式标记无关）。
  ///
  /// ## 它解决什么问题（issue #9 / AGENTS.md §5.8 的「B1b」）
  ///
  /// [inFlightTurnIds] 判的是**流式标记**，而流式标记只由增量帧产生。重开一个
  /// 对话时，回填的事件全是落库的权威帧 → 标记恒为空 → 一个仍在服务端运行的
  /// turn 被渲染成静止。本函数按 webapp `deriveStreamLifecycle` 的判据换成
  /// **结构推断**，从而覆盖该场景。
  ///
  /// ## 判据（逐条对齐 webapp）
  ///
  /// 1. 取时间线里**最后一个非空 turnId**（跳过 `router` 伪 turn）；
  /// 2. 该 turn 命中 [ReductionResult.terminalTurnIds] → [LastTurnRunState.terminal]；
  /// 3. 该 turn 有 agent 侧项 → [LastTurnRunState.streaming]；
  /// 4. 只有用户项 → [LastTurnRunState.preparing]；
  /// 5. 无任何可归属项 → [LastTurnRunState.idle]。
  ///
  /// ## 为什么「有 agent 侧项」就够，不需要看流式标记
  ///
  /// agent 侧项（正文 / 思考 / 工具调用 / 错误 / 文件产物）意味着服务端**至少
  /// 开始产出了**。若没有终态，它就可能仍在跑。这比「有没有流式标记」更可靠：
  /// 后者依赖 Transient 增量帧是否恰好在本连接上到达过。
  ///
  /// ## 为什么要把 [ReductionResult.terminalTurnIds] 作为入参
  ///
  /// 终态（`done` / `error`）**不产出 item**，故无法从 [items] 反推。必须由
  /// 归约器在遍历事件时记录（见该字段的说明）。不传它时视为「没有任何 turn
  /// 收到过终态」——那会把所有历史 turn 都判成可能在跑，**不要**在生产路径上
  /// 省略该参数。
  ///
  /// ## 为什么是「最后一个 turn」而不是「所有 turn」
  ///
  /// 同一 group 的 turn 是排队串行执行的（Go `chat/queue_state` 语义），不会
  /// 有两个 turn 同时跑。取最后一个即可回答「现在是不是还在跑」，且避免了
  /// 「很久以前那个没收到的 done」把当前对话永远判成运行中。
  static LastTurnRunState lastTurnRunState(
    Iterable<ConversationItem> items, {
    Set<String> terminalTurnIds = const {},
  }) => lastTurnRun(items, terminalTurnIds: terminalTurnIds).state;

  /// 一次扫描同时给出「最后一个 turn 的运行态」与**那个 turn 的 id**。
  ///
  /// [lastTurnRunState] 与 [lastRunningTurnId] 都是它的投影。需要两者时用本
  /// 函数，别连着调那两个：同一份时间线会被扫两遍（2000 项的时间线在一次
  /// build 里扫两遍，是 §6.47 明令要避免的那类浪费）。
  ///
  /// `state == idle` 时 `turnId` 为空串（没有可归属的 turn）。
  static ({LastTurnRunState state, String turnId}) lastTurnRun(
    Iterable<ConversationItem> items, {
    Set<String> terminalTurnIds = const {},
  }) {
    // 1) 最后一个非空 turnId。
    //
    // `router` 是服务端用于归属判定的伪 turn，不代表一次执行。
    final list = items.toList();
    var lastTurnId = '';
    for (final it in list.reversed) {
      if (it.turnId.isEmpty) continue;
      if (it.turnId == 'router') continue;
      lastTurnId = it.turnId;
      break;
    }
    if (lastTurnId.isEmpty) {
      return (state: LastTurnRunState.idle, turnId: '');
    }

    var hasAgentSide = false;
    var hasUserSide = false;
    for (final it in list) {
      if (it.turnId != lastTurnId) continue;
      switch (it) {
        case AssistantMessageItem():
        case ThoughtItem():
        case ToolCallItem():
        case ErrorItem():
        case AgentFileItem():
        case GoalProgressItem():
        case HabitAutoRunItem():
          hasAgentSide = true;
        case UserMessageItem():
          hasUserSide = true;
        case _:
          break;
      }
    }

    // 2) 终态优先：有终态事件即「本轮不会再产出」。
    if (terminalTurnIds.contains(lastTurnId)) {
      return (state: LastTurnRunState.terminal, turnId: lastTurnId);
    }
    // 3) 已有 agent 产物且无终态 → 可能仍在跑（这正是重开对话的场景）。
    if (hasAgentSide) {
      return (state: LastTurnRunState.streaming, turnId: lastTurnId);
    }
    // 4) 只有用户消息 → 已提交，agent 尚未动。
    if (hasUserSide) {
      return (state: LastTurnRunState.preparing, turnId: lastTurnId);
    }
    return (state: LastTurnRunState.idle, turnId: lastTurnId);
  }

  /// 最后一个 turn 是否**可能仍在服务端运行**（重开对话场景的看门狗判据）。
  ///
  /// 等价于「[lastTurnRunState] 为 [LastTurnRunState.streaming] 或
  /// [LastTurnRunState.preparing]」。
  ///
  /// ## 为什么 `preparing` 也算
  ///
  /// `preparing` 是「用户消息已落库、agent 还没产出任何东西」——这正是
  /// 排队/起跑的空窗期，**最需要**兜底（服务端可能已崩且永远不会发 `done`）。
  /// 对齐 webapp：`deriveStreamLifecycle` 的 `preparing` 同样不是终态。
  ///
  /// ## 语义是提示，不是终态
  ///
  /// 返回 true **不**意味着 turn 一定在跑，只意味着「没有证据说明它停了」。
  /// 消费方（看门狗）据此武装计时器，**不得**据此写库或禁用取消
  /// （与 [inFlightTurnIds] 同一取向，见 AGENTS.md §5.8 的三条不变式）。
  static bool lastTurnMayBeRunning(
    Iterable<ConversationItem> items, {
    Set<String> terminalTurnIds = const {},
  }) {
    final state = lastTurnRunState(items, terminalTurnIds: terminalTurnIds);
    return state == LastTurnRunState.streaming ||
        state == LastTurnRunState.preparing;
  }

  /// 最后一个可能仍在跑的 turn 的 id；无则空串。
  ///
  /// 看门狗需要它来武装**那一个**计时器（与 [inFlightTurnIds] 返回集合不同：
  /// 这里只关心最后一个 turn，因为同 group 的 turn 串行执行）。
  static String lastRunningTurnId(
    Iterable<ConversationItem> items, {
    Set<String> terminalTurnIds = const {},
  }) {
    final run = lastTurnRun(items, terminalTurnIds: terminalTurnIds);
    if (run.state != LastTurnRunState.streaming &&
        run.state != LastTurnRunState.preparing) {
      return '';
    }
    return run.turnId;
  }

  /// 把权威快照接回它自己那段流式文本（接上则返回被替换的索引，否则 null）。
  ///
  /// 服务端对同一段文本先发 `transient: true` 增量、再发一份权威快照（`message_end`
  /// 携带全量文本）。前端契约是「增量追加、快照替换」，但 `tool_call` 是段落边界
  /// （pigo 的 toolCalls 增量帧先于本轮 message_end 到达），快照到达时
  /// `current*Idx` 已被清空——旧逻辑于是新建一段，同一段文本被渲染两次。
  /// 生产表现：客户端出现重复的思考内容，刷新后消失（增量不落库，回放只剩快照）。
  ///
  /// ## 判据
  ///
  /// - **索引来自 pending\*Idx**：只有增量帧会设置它，故它一定指向「本段流式文本」，
  ///   不会误抓上一轮的段落（历史回放里没有增量，永远不会命中）。
  /// - **同 turn**：跨 turn 的残留索引不得接管（防御断线/重放顺序错乱）。
  /// - **不比较文本**：快照是段内完整文本，增量可能被限流丢帧而短一截；
  ///   按索引接管正是为了在丢帧时也能收敛到一份。
  static int? _adoptPending(
    List<ConversationItem> items,
    int? pendingIdx,
    String turnId,
    String text, {
    required bool isThought,
  }) {
    if (pendingIdx == null || pendingIdx >= items.length) return null;
    final item = items[pendingIdx];
    if (item.turnId != turnId) return null;
    if (isThought) {
      if (item is! ThoughtItem) return null;
      items[pendingIdx] = item.copyWith(text: text, isStreaming: false);
    } else {
      if (item is! AssistantMessageItem) return null;
      items[pendingIdx] = item.copyWith(text: text, isStreaming: false);
    }
    return pendingIdx;
  }
}

/// 归约输出。
class ReductionResult {
  const ReductionResult({
    required this.items,
    required this.lastEventId,
    this.gateDecisions = const [],
    this.activities = const {},
    this.contextUsage,
    this.executionStatus,
    this.ttsStatus = const TtsStatus.idle(),
    this.terminalTurnIds = const {},
  });

  final List<ConversationItem> items;

  /// 最后一个落库事件的 ID，用作 SSE 重连 cursor。
  final String lastEventId;

  /// Gate 决策（`adaptive_decision` / `goal_gate_decision`）单独通道。
  ///
  /// ## 为什么不在 [items] 里
  ///
  /// 时间线只放用户可见的对话内容（见 `ConversationItem` 类文档）。
  /// Gate 决策是控制流诊断信息，夹在消息之间会干扰阅读，但又是
  /// 「agent 为什么自己又跑了一轮」的关键排障依据。故走独立通道，
  /// 由侧边栏诊断面板消费（对齐 webapp `WorkbenchGatePanel`）。
  final List<GateDecision> gateDecisions;

  /// 执行中活动快照（`turn_activity`），按 turnId 索引。
  ///
  /// ## 为什么不在 [items] 里
  ///
  /// 与 [gateDecisions] 同因：时间线只放用户可见的对话内容。进度提示是
  /// **状态指示**——它每 15s 刷新一次，进时间线会不断插入/更新条目、把对话
  /// 冲得七零八落，而且历史回放时早已过期（Transient 不落库，故断线重连后
  /// 本映射为空，需等下一个心跳）。故走独立通道，由对话页在空窗期消费。
  ///
  /// ## 为什么是 Map 而不是 List
  ///
  /// 语义是「每个 turn 当前的活动状态」，同 turn 多条只保留最新（越新越准）。
  /// Map 天然表达这一点，消费方按 turnId 直查，无需自己扫描去重。
  ///
  /// 值为 null 与「不存在该键」等价（都用 `activities[turnId]` 取）。
  final Map<String, TurnActivitySnapshot> activities;

  /// 上下文用量与费用快照（`context_update`）。
  ///
  /// ## 为什么不在 [items] 里
  ///
  /// 与 [gateDecisions] / [activities] 同因：用量是**状态**而非对话正文。
  /// 夹在消息之间会把对话冲散，而它是持续变化的一行数字（webapp 同样把它
  /// 放在右侧状态侧边栏，见 `WorkbenchStatusSidebar`）。
  ///
  /// ## 为什么是单个值而不是 Map
  ///
  /// 用量描述的是「当前这个上下文窗口」，与具体哪个 turn 无关：
  /// 同一 turn 内 telemetry 与 compaction 会交替播报，各自只带部分字段，
  /// 归约时逐字段合并成**一个**快照（见 [ContextUsage.mergedWith]）。
  ///
  /// 为 null 表示缓冲区里没有任何可识别的 `context_update`（含服务端未发射、
  /// 或事件只带无法解析的异常载荷）——UI 应**隐藏**该区域而非显示 0。
  final ContextUsage? contextUsage;

  /// 执行等待/重试状态（`queue_state` / `retry_scheduled`）。
  ///
  /// ## 为什么不在 [items] 里
  ///
  /// 与 [gateDecisions] / [activities] / [contextUsage] 同因：它是**状态提示**
  /// 而非对话正文。它回答的是「为什么还没有回复」——夹在消息之间会与真正的
  /// 回复混淆，而它本质上是「此刻在等」的瞬时判断。
  ///
  /// ## 与 [activities] 的区别（UI 用同一个槽位）
  ///
  /// [activities] 是「已在跑但没正文」，本字段是「还没开始跑（等名额/等重试）」。
  /// 两者互斥展示，本字段**优先**（对齐 webapp `turn.activity && !turn.queueReason`）。
  ///
  /// 为 null 表示当前无等待（服务端未发射、已起跑/已回复、或已终态）。
  final ExecutionStatus? executionStatus;

  /// 语音播报状态（`tts_started` / `tts_completed` / `tts_failed`）。
  ///
  /// ## 为什么不在 [items] 里
  ///
  /// 与 [gateDecisions] / [activities] / [contextUsage] / [executionStatus] 同因：
  /// 它是**状态指示**而非对话正文。语音是文本回复的衍生物，夹进时间线会让人
  /// 以为「又多了一条回复」。
  ///
  /// 取「最近一条」而非按 turnId 查表：终态事件在 turn 结束后才到达，那时已
  /// 没有流式项可关联（详见归约器内的注释）。
  ///
  /// 非空：无播报事件时为 [TtsPhase.idle]（UI 用 [TtsStatus.hasStatus] 判断）。
  final TtsStatus ttsStatus;

  /// 收到过终态事件（`done` / `error`）的 turn 集合。
  ///
  /// ## 为什么必须由归约器派生（不能从 [items] 反推）
  ///
  /// `done` 不产出任何 item——它只把流式段落标记为完成。故「已完成的 turn」与
  /// 「回填出来、仍在跑的 turn」在 [items] 里**完全一致**，无法区分。想回答
  /// 「重开对话时服务端是不是还在跑」（issue #9），只能靠这里记录的终态。
  ///
  /// ## 消费方
  ///
  /// [EventReducer.lastTurnMayBeRunning] 把它作为「该 turn 是否仍在跑」的判据，
  /// 供 `ChatStreamController` 的超时看门狗在流式标记为空时兜底。
  final Set<String> terminalTurnIds;
}
