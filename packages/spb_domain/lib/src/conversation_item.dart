import 'package:spb_models/spb_models.dart';

import 'deliverable_sync.dart' show ttsRelPrefix;
import 'spec_ui.dart';
import 'tts_audio_path.dart';

/// 对话中可渲染的一项（由事件归约而来）。
///
/// ## 为什么需要归约层
///
/// 服务端事件流是**扁平的**，且 `message`/`thought` 有「增量帧 + 权威帧」两形态。
/// UI 需要的是「一段完整回复」，而不是几百个增量片段。归约层负责：
///
/// 1. **合并增量**：`transient == true` 的 message/thought 追加到当前段落；
/// 2. **权威帧替换**：`transient == false` 的同类事件替换整段（防止增量丢失导致残缺）；
/// 3. **配对工具调用**：`tool_call` 与 `tool_result` 按 `tool_call_id` 合并成一项；
/// 4. **过滤控制事件**：heartbeat / queue_state / gate_* 不进对话列表。
///
/// 这样 UI 只需渲染 `List<ConversationItem>`，无需理解事件流细节。
sealed class ConversationItem {
  const ConversationItem({
    required this.id,
    required this.createdAt,
    this.turnId = '',
  });

  /// 稳定标识：同一逻辑项在多次归约后 id 不变，供 Flutter 列表 diff 使用。
  final String id;
  final DateTime createdAt;
  final String turnId;
}

/// 只保存不可变版本引用，正文由 UI 按需加载。
final class VisualizationItem extends ConversationItem {
  const VisualizationItem({
    required super.id,
    required super.createdAt,
    super.turnId,
    required this.groupId,
    required this.reference,
  });
  final String groupId;
  final VisualizationPublished reference;
}

/// 群聊 `user_message` 的输入来源（`ChatEvent.source`）。
///
/// 与 `/me/turns` 的 `TurnSource` 不同：后者是服务端按轮次派生的来源分类
/// （`chat/mq/schedule/habit/tool_agent/twin`），本枚举只表示这条
/// `user_message` 事件由谁发起。未知值 fail-open 按 [user] 处理，避免服务端
/// 新增来源时客户端崩溃或隐藏消息。
enum UserMessageInputSource {
  user,
  schedule,
  twin,
  system;

  /// 从 `ChatEvent.source` 解析。客户端本地乐观回显用 `client`，与旧数据的
  /// 空串、未知来源一样回落到 [user]。
  static UserMessageInputSource fromEventSource(String? raw) => switch (raw) {
    'twin' => twin,
    'system' => system,
    'schedule' => schedule,
    _ => user,
  };

  /// 气泡/列表上的短标签（普通用户消息不展示，见 [needsLabel]）。
  String get label => switch (this) {
    user => '你',
    schedule => '自动',
    twin => '孪生',
    system => '系统',
  };

  /// 是否需要显式标出来源；普通用户消息保持现有视觉，不增加噪音。
  bool get needsLabel => this != user;
}

/// 用户发出的消息。
final class UserMessageItem extends ConversationItem {
  const UserMessageItem({
    required super.id,
    required super.createdAt,
    required this.text,
    super.turnId,
    this.agentId,
    this.routingReason,
    this.routingSwitched = false,
    this.pending = false,
    this.attachments = const [],
    this.inputSource = UserMessageInputSource.user,
  });

  final String text;
  final List<MessageAttachment> attachments;

  /// 这条消息的发起来源（服务端 `user_message.source`）。
  ///
  /// 默认 [UserMessageInputSource.user]：本地乐观回显、旧事件与未知来源都按
  /// 普通用户输入展示。
  final UserMessageInputSource inputSource;

  /// 发出时选中的 agent（本地乐观回显才有；服务端 `user_message` 事件不带该
  /// 字段，故权威帧合并后会丢失）。用途是「重发」时带上同一个 agent。
  final String? agentId;

  /// 归属判定原因（`routing_selected` 的 `group_decision_reason`，与该消息
  /// 同 turn）。**只存原始值**：中文标签由 UI 经 [routingAttributionNotice]
  /// 解析，这里不做映射，保证归约层不依赖文案。
  ///
  /// null = 服务端没发（旧数据 / 归属事件丢失 / 被「无聊」分类吞掉）。
  final String? routingReason;

  /// 归属判定发生了**静默切换**（`routing_selected` 的 `group_switched`）：
  /// 请求带着一个 group id 进来，但判定选了另一个对话。多数用户根本没意识到
  /// 消息跑去了别的对话，这条徽标是唯一的可见信号（Go 侧专门打了这个标记）。
  final bool routingSwitched;

  /// 尚未拿到服务端确认（请求在飞，issue #52）。
  ///
  /// UI 据此显示「发送中」的加载提示；`ChatStreamController.send` 拿到响应后
  /// 把本地回显原位转正（turnId 落上、pending 置 false），权威 `user_message`
  /// 帧到达时也会把它关掉。**归约层只在本地事件上置 true，恒不为权威帧置 true**
  /// ——服务端落库的消息没有「还没发出去」这个状态。
  final bool pending;
}

/// Agent 的回复段落。
///
/// [isStreaming] 为 true 表示该段仍在接收增量，UI 可显示光标/加载态。
final class AssistantMessageItem extends ConversationItem {
  const AssistantMessageItem({
    required super.id,
    required super.createdAt,
    required this.text,
    super.turnId,
    this.isStreaming = false,
    this.interrupted = false,
    this.agentId,
  });

  final String text;
  final bool isStreaming;
  final bool interrupted;
  final String? agentId;

  AssistantMessageItem copyWith({
    String? text,
    bool? isStreaming,
    bool? interrupted,
  }) => AssistantMessageItem(
    id: id,
    createdAt: createdAt,
    text: text ?? this.text,
    turnId: turnId,
    isStreaming: isStreaming ?? this.isStreaming,
    interrupted: interrupted ?? this.interrupted,
    agentId: agentId,
  );
}

/// 思考过程（可折叠展示）。
final class ThoughtItem extends ConversationItem {
  const ThoughtItem({
    required super.id,
    required super.createdAt,
    required this.text,
    super.turnId,
    this.isStreaming = false,
  });

  final String text;
  final bool isStreaming;

  ThoughtItem copyWith({String? text, bool? isStreaming}) => ThoughtItem(
    id: id,
    createdAt: createdAt,
    text: text ?? this.text,
    turnId: turnId,
    isStreaming: isStreaming ?? this.isStreaming,
  );
}

/// 工具调用（已与结果配对）。
final class ToolCallItem extends ConversationItem {
  const ToolCallItem({
    required super.id,
    required super.createdAt,
    required this.name,
    super.turnId,
    this.args,
    this.output,
    this.isComplete = false,
  });

  final String name;
  final Map<String, dynamic>? args;

  /// null 表示结果尚未返回。
  final String? output;

  final bool isComplete;

  ToolCallItem copyWith({String? output, bool? isComplete}) => ToolCallItem(
    id: id,
    createdAt: createdAt,
    name: name,
    turnId: turnId,
    args: args,
    output: output ?? this.output,
    isComplete: isComplete ?? this.isComplete,
  );
}

/// 错误项。
///
/// ## [isRecoverable] 决定是否展示「重发」按钮
///
/// `error` 事件是**回合终态**（`event_reducer.dart` 把它登记进
/// `terminalTurnIds`）：服务端执行失败后本轮不会再产出任何内容。用户唯一的
/// 出路是把这段输入再投一次。
///
/// 「值不值得重发」现在由服务端的 `code` 决定（`ErrorCodes.traits(code).retryable`，
/// 真源是服务端 `chatbus.Retryable`）：OOM 与 `internal_error` 重发必然再撞一次
/// 同样的墙，限流 / 超时 / 挂死则值得再试。历史事件（#182 之前只写了 `content`）
/// 与未来服务端先发的新 code 都**没有** code 可依，归约层按 fail-open 置 true
/// （≈ 今天的行为），不删按钮。
///
/// 构造参数仍保留默认 true：`ErrorItem` 也被非归约路径构造（测试 / 手工拼装的
/// 时间线项），那些地方无从得知 code。
final class ErrorItem extends ConversationItem {
  const ErrorItem({
    required super.id,
    required super.createdAt,
    required this.message,
    super.turnId,
    this.isRecoverable = true,
    this.code,
    this.detail,
  });

  /// 面向用户的文案（服务端 `message`，空时回落 `content` 等兼容键）。
  final String message;

  /// 是否展示「重发」入口（见类文档）。
  final bool isRecoverable;

  /// 服务端 `code`（闭集见 [ErrorCodes]）。`null` = 事件没带 code。
  final String? code;

  /// 原始诊断串（服务端 `detail`）。
  ///
  /// **不进正文**：含英文诊断、路径与命令（`transport: upstream 429` /
  /// `responses invoke: …`）。只在详情面板的「技术详情」展开处出现。
  final String? detail;
}

/// 会话绑定失效诊断（`pigo_session_missing`）。
///
/// ## 它为什么必须渲染（而不是当噪声丢掉）
///
/// Go 侧 `chatexec/pigo_session_file.go` 在执行**前**校验 binding 携入的
/// `session_id` 是否有对应会话文件；幽灵 id 时清空它并让 pigo 自产新会话，
/// 同时发本事件。这不是「又一条内部日志」——它解释了用户会直接感知到的现象：
/// **同一个对话里 agent 突然不记得前面聊过什么**。
///
/// 若不渲染，用户只能看到「上下文莫名丢失」，没有任何可归因的线索；而这条
/// 事件恰恰是唯一说明「服务端已检测到并主动重建了会话」的凭据。
///
/// ## ⚠️ 它是诊断事件，默认**不广播**、但**会落库**
///
/// `Diagnostic: true` 使它受 `runtime.diagnostics_*` 三个开关控制（见 Go
/// `chat/turn_worker.go` 的 `emit`）：默认 `persist=true` / `broadcast=false`。
/// 故它主要在**拉 timeline 历史**时出现，实时 SSE 流里通常看不到。本项的
/// 渲染价值集中在「翻历史时能解释那段上下文为什么断了」。
///
/// 身份键用 [id]（= `ChatEvent.eventId`）：本事件是落库事件，有有效 eventId，
/// 且同一次执行只会产出一条，按事件粒度去重即可（与 [HabitAutoRunItem] 同取向）。
final class DiagnosticNoticeItem extends ConversationItem {
  const DiagnosticNoticeItem({
    required super.id,
    required super.createdAt,
    required this.content,
    super.turnId,
    this.sessionId,
  });

  /// 服务端给出的可读说明（`payload.content`）。
  ///
  /// Go 侧原文是「检测到失效的会话绑定（历史会话文件未落盘），本次将新建会话
  /// 继续」。**原样透传而非客户端另写一句**：服务端最清楚本次降级的具体情形，
  /// 重写会把「为什么」替换成一句泛泛的「会话已重建」。
  final String content;

  /// 失效的会话 id（`payload.session_id`），供排障对日志。
  final String? sessionId;
}

/// 归属判定提示（`routing_selected`）。
///
/// 仅作「孤儿事件」回退：同 turn 的用户气泡不在缓冲里时（空文本消息被跳过 /
/// 缓冲裁剪边界），有信息量的归属事件才落到这里成为独立提示行。
final class RoutingNoticeItem extends ConversationItem {
  const RoutingNoticeItem({
    required super.id,
    required super.createdAt,
    super.turnId,
    this.groupId,
    this.reason,
    this.switched = false,
  });

  final String? groupId;
  final String? reason;

  /// 静默切换标记（`group_switched`）。reason 本身可能「无聊」（如
  /// `classify_reuse`）但切换仍值得看，故归约层凭它放行、UI 凭它选文案。
  final bool switched;
}

/// 待用户确认（`confirmation_required`）。
final class ConfirmationItem extends ConversationItem {
  const ConfirmationItem({
    required super.id,
    required super.createdAt,
    required this.question,
    super.turnId,
    this.options = const [],
    this.resolved = false,
    this.confirmationId = '',
    this.groupId = '',
  });

  final String question;
  final List<String> options;
  final bool resolved;

  /// **确认卡行的 id**（`chat_confirmations.id`），用于调用 resolve 端点。
  ///
  /// ⚠️ 与 [id]（= `ChatEvent.eventId`）**不是同一个值**。Go 侧
  /// `chatgate.emitConfirmationRequired` 发事件时 `ID: NewID()`，而
  /// `confirmationID` 来自 `EnsureConfirmationCard` 插入的卡行——两者独立生成。
  /// 真正的 id 在 payload 的 `confirmation_id` 里（见
  /// `BuildConfirmationRequiredPayload`）。
  ///
  /// 用 [id] 去 resolve 会 404（`UpdateChatConfirmation` 按 id 更新，0 行受影响），
  /// 表现为「点了确认按钮没反应」。
  ///
  /// 为空串表示事件未携带该字段（异常载荷）；此时 UI 应禁用按钮，
  /// 不要退而用 [id] 去试。
  final String confirmationId;

  /// 该确认卡所属的 group（来自事件的 `group_id`）。
  ///
  /// ## 为什么必须带上它（issue #1）
  ///
  /// 真实写端点是 `POST /api/chat/groups/:group_id/confirmations/:id/resolve`
  /// ——**路径里必须有 group_id**（`ext_routes.go:39` 把 handler 挂在
  /// `/api` 组下的 `chat/groups/:group_id/confirmations`）。
  /// 只凭 `confirmation_id` 无法拼出该路径，故归约时把事件里的 group 带上。
  final String groupId;

  /// 是否可调用 resolve 端点。
  ///
  /// 两个 id 都必须齐备：缺 group_id 拼不出真实路径，缺 confirmation_id 服务端
  /// 0 行受影响。
  bool get canResolve =>
      confirmationId.isNotEmpty && groupId.isNotEmpty && !resolved;
}

/// 归属反馈请求（`routing_feedback_request`）。
///
/// 服务端在 **turn 完成后**发出，问用户「这条消息归到这个对话对吗」。
///
/// ## 为什么不在入队时问（服务端的设计理由，客户端照抄其语义）
///
/// 「归属对不对」只有在用户**看到回答之后**才能答——归属对不对，恰恰要靠
/// 回答是否接得上上下文来判断。入队时问等于让用户猜。
///
/// ## 为什么从 `options` 渲染而不解析 payload 里的 `spec`
///
/// Go 侧 `feedbackRequestPayload` 的注释明示：**Options 是语义真源**（所有
/// 渠道都靠它），Spec 只是其中一种呈现。且 spec 按钮走 `send_next_input`
/// 消息通道（会产生一条用户消息），而客户端可直接调 `resolveFeedback`
/// （一次性 CAS、不产生用户消息）——后者更优。
final class FeedbackRequestItem extends ConversationItem {
  const FeedbackRequestItem({
    required super.id,
    required super.createdAt,
    required this.token,
    super.turnId,
    this.question = '',
    this.options = const [],
    this.chosenGroupId,
    this.evaluatedTurnId,
    this.resolved = false,
  });

  /// 回执锚点（= 请求事件的 event id）。
  ///
  /// 服务端用它直查请求、校验归属、一次性消费。为空表示异常载荷，
  /// 此时 UI 必须禁用按钮——不要用 [id] 去试。
  final String token;

  final String question;

  /// 选项的展示文字（语义真源，来自 payload 的 `options[].label`）。
  final List<String> options;

  /// 当时归到的对话（供 UI 展示「归到《X》对吗」）。
  final String? chosenGroupId;

  /// 被评价的 turn（标注将附到它上面）。
  ///
  /// 与 [turnId] 语义不同：请求事件在完成它的 turn 上，而标注写回被评价的
  /// turn。归约时按它做幂等（对齐服务端的 partial unique index）。
  final String? evaluatedTurnId;

  /// 用户是否已作答（`routing_feedback` 已到达，或本地提交成功后本地标记）。
  final bool resolved;

  /// 是否已超过服务端下发的有效期（卡片无法再作答）。
  ///
  /// ## 为什么需要它（而不是靠 404 兜底）
  ///
  /// 请求事件的 payload 不带 `expires_at`，而回执过期后服务端统一返 404。
  /// 没有本判据时，「还没答」与「已经失效」在客户端看来完全一样——用户点
  /// 一张早就过期的卡得到 404，表现就是「点了没反应」（下一轮才提示「已失效」，
  /// 但那已经是失败之后）。
  ///
  /// 现在卡片自己在渲染时就置灰，用户一眼看出「这张已经不能答了」。
  ///
  /// `ttl == null`（服务端未下发 / 旧版后端）时恒为 false——保持旧行为，
  /// **不要**退化成「全部失效」。
  ///
  /// [now] 可注入，便于测试固定时钟（默认取当前时间）。
  bool isExpired({Duration? ttl, DateTime? now}) {
    if (ttl == null || resolved) return false;
    final at = now ?? DateTime.now();
    return at.difference(createdAt) > ttl;
  }

  /// 是否可提交回执。
  ///
  /// 缺 token 时服务端直查不到请求，提交必然失败。
  ///
  /// ⚠️ 本 getter **不包含**有效期判定（它拿不到 TTL）——调用方需另行调用
  /// [isExpired]，两者都满足才能点。保留本 getter 的原语义，避免把所有调用点
  /// 都改成必须传 TTL。
  bool get canResolve => token.isNotEmpty && !resolved;

  /// 复制并覆盖部分字段（标记已解决时用）。
  ///
  /// 必须带上 [token]：标记已解决**只是渲染状态**，若丢失它，后续任何需要
  /// 重新读取该项的场景都会退化成不可 resolve（服务端按 token 直查）。
  FeedbackRequestItem copyWith({bool? resolved}) => FeedbackRequestItem(
    id: id,
    createdAt: createdAt,
    turnId: turnId,
    token: token,
    question: question,
    options: options,
    chosenGroupId: chosenGroupId,
    evaluatedTurnId: evaluatedTurnId,
    resolved: resolved ?? this.resolved,
  );
}

/// 后续提问建议（`follow_up_suggested`）。
final class FollowUpSuggestionItem extends ConversationItem {
  const FollowUpSuggestionItem({
    required super.id,
    required super.createdAt,
    required this.suggestions,
    this.agentIds = const [],
    super.turnId,
  });

  final List<String> suggestions;

  /// 每条建议适用的 agent（与 [suggestions] **按下标一一对应**，缺失为 null）。
  ///
  /// Go 侧注释：本条建议更适合由哪个 agent 回答（已由服务端校验为 active）。
  /// 点击建议时除追加文本外还应把选中 Agent 切过去——对齐 webapp
  /// FollowUpSuggestCard（先切人再追加，与「选人再提问」的直觉一致）。
  /// 历史建议（功能上线前落库）无此字段，按下标对位 null。
  final List<String?> agentIds;

  /// 下标 [i] 的建议适用的 agent；越界或未标注返回 null。
  String? agentIdAt(int i) =>
      i >= 0 && i < agentIds.length ? agentIds[i] : null;
}

/// 目标进度卡（`goal_gate_decision` 的 spec_schema 渲染产物）。
///
/// 服务端把任务表判定结果编译成 JsonUiSchema（card + progress + metric，
/// `chatgate/goal_gate_spec.go` buildTaskSpec）。归约时保留**原始 spec**、
/// 不在归约层展开字段——进度卡的消费场景是「时间线里看到当轮进度」，
/// 展开字段就得同步维护两份真源；渲染层从 spec 读，与服务端产出一致。
///
/// 这是 webapp 的对应行为：goal_gate_decision 带 spec_schema 时每 turn 取
/// 最后一条（多轮续跑只展示最新进度），渲染进时间线。
final class GoalProgressItem extends ConversationItem {
  const GoalProgressItem({
    required super.id,
    required super.createdAt,
    required this.spec,
    super.turnId,
  });

  /// 解析后的 spec 文档；服务端产出损坏（解析返回 null 的情形）时为 null，
  /// UI 据此跳过渲染。
  final SpecUiDocument? spec;
}

/// 目标自动推进停止（`goal_gate_stopped`）。
///
/// ## 为什么它必须渲染
///
/// 这是 Goal Gate **终止**的唯一用户可见信号：目标达成、达到自动轮次上限、
/// 任务受阻/出错——任何一种都意味着「agent 不会再自己往下跑了」。若不渲染，
/// 用户看到的是「它突然不动了」，只能靠猜。
///
/// 与 [GoalProgressItem] 的分工：进度卡回答「跑到哪了」（每轮一条），本项回答
/// 「为什么停」。两者是同一 turn 上的不同事件，各自成项、互不替换。
///
/// ## 与 `goal_gate_decision` 的关键区别：本事件**不保证**带 spec
///
/// `goal_gate_decision` 走 `buildTaskSpec` 编译出 JsonUiSchema，故能用
/// [GoalProgressItem] 渲染成卡片。而 `goal_gate_stopped` 的 payload 只有
/// `reason` / `auto_turn_count` / `max_auto_turns` / `detail` 这类扁平字段
/// （见 Go `chatgate/goal_gate.go` 的三处 emit），**没有** `spec_schema`。
/// 故文案必须由客户端按 [reason] 映射（服务端 payload 无通用 `content` 字段，
/// 照抄 miniapp `timeline/normalize.ts` 的 `goalGateStoppedContent`）。
///
/// ## 幂等
///
/// 事件是落库的（非 Transient，`emitEvent` 走持久化 emit），有有效 eventId。
/// 同一次判定只会产出一条，按事件 id 去重即可。
final class GoalGateStoppedItem extends ConversationItem {
  const GoalGateStoppedItem({
    required super.id,
    required super.createdAt,
    required this.reason,
    super.turnId,
    this.detail,
    this.autoTurnCount,
    this.maxAutoTurns,
  });

  /// 停止原因（`payload.reason`）。
  ///
  /// 值域与 Go `chatgate/goal_gate.go` 的三处 emit 对齐（2026-10 滚动规划改造后）：
  /// `goal_completed`（:540 目标达成，唯一判据 goal.status=completed）、
  /// `max_auto_turns_reached`（:340 熔断）、`planning_stalled`（:454 连续规划轮
  /// 无产出）、`goal_not_active`（:393 目标 paused/archived）、以及 :521
  /// `stopReason`（`task_blocked` / `task_error_stopped` / `waiting_on_dependency`）。
  /// 历史值 `no_tasks`（滚动规划改造前「空表即停机」）已不再产生，映射保留以兼容
  /// 历史事件。
  ///
  /// **保持 String 而非 enum**：服务端可能新增原因，归入 [unknown] 枚举会让
  /// 新原因静默走 default（表现为「停止原因不显示」），而本项的价值恰在文案。
  final String reason;

  /// 判定详情（`payload.detail`，只有 :416 的停止态分支带）。
  final String? detail;

  /// 已自动推进的轮次（`payload.auto_turn_count`）。
  final int? autoTurnCount;

  /// 熔断上限（`payload.max_auto_turns`）。
  final int? maxAutoTurns;

  /// 用户可读文案。
  ///
  /// 映射规则与 miniapp `goalGateStoppedContent()` 逐条一致——两端对同一份
  /// payload 必须给出同一句话，否则「同一个目标达成」在手机上和在桌面上
  /// 显示不同结论，排障时会互相矛盾。
  ///
  /// 新增 reason 时同步改三处：本 switch、miniapp `timeline/normalize.ts`、
  /// webapp 时间线。漏映射不会报错——只会退化成下面的兜底文案，用户看不出
  /// 「规划推不动」与「目标已暂停」的区别（miniapp `7a952437` 修的正是这个）。
  ///
  /// 未识别 reason 时仍说明「自动实现目标」已停止，让用户知道当前状态。
  String get message {
    switch (reason) {
      case 'goal_completed':
        return '目标已实现，「自动实现目标」已关闭';
      case 'max_auto_turns_reached':
        return '「自动实现目标」已达自动轮次上限，发送新消息可恢复';
      case 'planning_stalled':
        return '连续规划未产出任务，「自动实现目标」已暂停，需人工介入';
      case 'goal_not_active':
        return '目标已暂停或归档，「自动实现目标」已停止';
      case 'no_tasks':
        return '目标尚无任务列表，请先拆解任务后再启用「自动实现目标」';
      case 'task_blocked':
        return '存在受阻任务，「自动实现目标」已暂停，需人工介入';
      case 'task_error_stopped':
        return '存在出错停止的任务，「自动实现目标」已暂停，需人工介入';
      default:
        return '「自动实现目标」已停止';
    }
  }

  /// 轮次进度文案（`「自动实现目标」已执行 3/10 轮`）；两个计数都缺时返回 null。
  String? get turnCountLabel {
    final count = autoTurnCount;
    final max = maxAutoTurns;
    if (count == null && max == null) return null;
    if (count == null) return '上限 $max 轮';
    if (max == null) return '「自动实现目标」已执行 $count 轮';
    return '「自动实现目标」已执行 $count/$max 轮';
  }
}

/// 自动续跑已排程（`schedule_created`）。
///
/// ## 为什么归约层要处理它（而非静默丢弃）
///
/// 它是 Goal Gate 自动续跑时**唯一的「即将继续」信号**。此前它落在归约器的
/// `default:` 分支被静默丢弃，于是用户看到界面静止不动，不知道 agent 是
/// 「在等一会儿接着跑」还是「已经停了」——而这两个结论由 [GoalGateStoppedItem]
/// （已停）与本项（即将继续）分别表达，只渲染其中一个都会让人误判。
///
/// ## payload 字段（来自唯一产出点，非推测）
///
/// `chatgate/goal_gate.go:519` 发
/// `{schedule_id, reason:"done", status, delay_seconds, source:"goal_gate",
/// auto_turn_count, max_auto_turns}`。⚠️ **没有** `scheduled_at` / `next_run_at`
/// / `run_at`——服务端给的是**相对时长**（见
/// [ChatEvent.scheduleDelaySeconds] 的说明）。
///
/// ## 幂等
///
/// 事件落库（非 Transient），有有效 eventId，且每次排程只发一条。按事件 id
/// 去重即可（归约器按 id 去重，见 reducer 的 `_dedupe`）。
final class ScheduleCreatedItem extends ConversationItem {
  const ScheduleCreatedItem({
    required super.id,
    required super.createdAt,
    super.turnId,
    this.delaySeconds,
    this.reason = '',
    this.autoTurnCount,
    this.maxAutoTurns,
  });

  /// 距下次自动继续的秒数（`payload.delay_seconds`）。
  ///
  /// 可为 null（异常载荷）：此时文案**不编造秒数**，退化为
  /// `「自动实现目标」已安排下一轮执行`（见 [userText]）。
  final int? delaySeconds;

  /// 排程原因（`payload.reason`）。生产实测值为 `done`（上一轮正常结束）。
  ///
  /// 保持 String 而非 enum：服务端可能新增原因，归入枚举会让新值静默走
  /// default，而本项的价值恰在文案（同 [GoalGateStoppedItem.reason]）。
  final String reason;

  /// 已自动推进的轮次（`payload.auto_turn_count`）。
  final int? autoTurnCount;

  /// 自动推进上限（`payload.max_auto_turns`）。
  final int? maxAutoTurns;

  /// 用户可读文案。
  ///
  /// ## 为什么不编造秒数
  ///
  /// [delaySeconds] 缺失时只说已安排下一轮执行，**不**兜底成「30 秒」
  /// 之类。一个编造的时间会让用户真的去等它，而实际触发时刻无人知道——
  /// 宁可少说，不可说错（同 [GoalGateStoppedItem.message] 的兜底取向）。
  ///
  /// ## 为什么把轮次进度拼进同一句
  ///
  /// 本项在时间线里是一条轻量提示，不像 [GoalGateStoppedItem] 那样有副文案
  /// 行。拆成两句会让它在长对话里占两行而信息量不变。
  String get userText {
    final progress = _turnProgress;
    final delay = delaySeconds;
    if (delay == null) {
      return progress == null
          ? '「自动实现目标」已安排下一轮执行'
          : '「自动实现目标」已安排下一轮执行（$progress）';
    }
    return progress == null
        ? '「自动实现目标」将在 $delay 秒后继续执行'
        : '「自动实现目标」将在 $delay 秒后继续执行（$progress）';
  }

  /// 轮次进度（`第 2/5 轮`）；两个计数都缺时返回 null。
  String? get _turnProgress {
    final count = autoTurnCount;
    final max = maxAutoTurns;
    if (count == null && max == null) return null;
    if (count == null) return '上限 $max 轮';
    if (max == null) return '第 $count 轮';
    return '第 $count/$max 轮';
  }

  @override
  bool operator ==(Object other) =>
      other is ScheduleCreatedItem &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.turnId == turnId &&
      other.delaySeconds == delaySeconds &&
      other.reason == reason &&
      other.autoTurnCount == autoTurnCount &&
      other.maxAutoTurns == maxAutoTurns;

  @override
  int get hashCode => Object.hash(
    id,
    createdAt,
    turnId,
    delaySeconds,
    reason,
    autoTurnCount,
    maxAutoTurns,
  );

  @override
  String toString() =>
      'ScheduleCreatedItem(id: $id, delaySeconds: $delaySeconds, '
      'reason: $reason, autoTurnCount: $autoTurnCount, '
      'maxAutoTurns: $maxAutoTurns)';
}

/// 任务轮次诊断通知（`goal_gate_replan`）。
///
/// ## 为什么要有这一条
///
/// 同一任务累计占用轮次达阈值时，服务端把本轮换成「先诊断规划」的诊断轮——
/// 也就是说用户会看到**一轮没有正文推进的回复**。没有这条提示，他只能看到
/// 「agent 又废话了一轮」，不知道这是平台主动的止损动作。
///
/// 与 [GoalGateStoppedItem] 的区别：后者说「已经停了」，本项说「还在跑，但先
/// 回头审一遍计划」。两者都是「这一轮为什么不像在推进」的凭据，但结论相反，
/// 故用不同文案与图标（与 webapp `ChatMessageList` 的两张提示卡同构）。
///
/// 服务端 payload：`{task_id, rounds, threshold}` + 可选
/// `{max_rounds_per_task, reason, task_title}`（唯一产出点 `chatgate/goal_gate.go`）。
final class GoalGateReplanItem extends ConversationItem {
  const GoalGateReplanItem({
    required super.id,
    required super.createdAt,
    super.turnId,
    this.taskTitle = '',
    this.rounds,
    this.threshold,
    this.reason = '',
  });

  /// 任务标题（`payload.task_title`），可为空（服务端不一定带）。
  final String taskTitle;

  /// 该任务累计已占用的轮次（`payload.rounds`）。
  final int? rounds;

  /// 触发诊断的轮次阈值（`payload.threshold`）。
  ///
  /// 只作诊断信息保留，**不进文案**：阈值来自服务端 config，可能被部署覆盖，
  /// 写死的数字一旦与线上不一致，用户会以为「它有 bug」（同
  /// [WorkspaceSyncReview] 不复写阈值的取向）。
  final int? threshold;

  /// 诊断原因（`payload.reason`）。生产实测可为空（阈值触发不带 reason）。
  final String reason;

  /// 用户可读文案。
  ///
  /// 与 webapp `ChatMessageList` 的 `goalGateReplanNotice` 同一句话，只做了两处
  /// **不编造**的退化：
  ///   - 缺 `task_title` 时用「当前任务」，不显示占位符 `—`（webapp 那边为对齐
  ///     i18n 插值用了 `—`，这里没有插值约束）；
  ///   - 缺 `rounds`（或 ≤0）时用「多轮」，**不兜底成 0 轮**——「占用 0 轮」是
  ///     一句自相矛盾的话，而轮次数正是这条提示唯一的量化依据。
  String get userText {
    final title = taskTitle.trim().isEmpty ? '当前任务' : '任务「${taskTitle.trim()}」';
    final count = rounds;
    final used = count != null && count > 0 ? '已占用 $count 轮仍未完成' : '已占用多轮仍未完成';
    return '$title$used，本轮先诊断规划是否合理。';
  }

  @override
  bool operator ==(Object other) =>
      other is GoalGateReplanItem &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.turnId == turnId &&
      other.taskTitle == taskTitle &&
      other.rounds == rounds &&
      other.threshold == threshold &&
      other.reason == reason;

  @override
  int get hashCode =>
      Object.hash(id, createdAt, turnId, taskTitle, rounds, threshold, reason);

  @override
  String toString() =>
      'GoalGateReplanItem(id: $id, taskTitle: $taskTitle, rounds: $rounds, '
      'threshold: $threshold, reason: $reason)';
}

/// 习惯候选建议卡（`habit_suggestion_created` / `habit_suggestion_resolved`）。
///
/// ## 为什么归约层要处理它（而非静默丢弃）
///
/// 该事件由 `workers/habit/timeline_events.go` 的 `TimelineEmitter` 落库并广播，
/// 会随普通时间线一起到达（客户端拉 timeline 时不带 `event_type` 过滤，服务端
/// `chat.go` 在无过滤时返回全部）。它**不是**控制事件——它是用户在对话里看到
/// 「检测到一个习惯，要不要采纳」的**唯一**入口，webapp 与小程序都渲染它。
/// 若不显式处理，它会落到归约器的 `default:` 分支被静默丢弃，用户永远看不到
/// 建议（与 `agent.file.*` 曾被吞掉 2927 条是同一类缺陷）。
///
/// ## 为什么按 suggestionId 幂等，而不是 turnId
///
/// `habit_suggestion_resolved` 附在**与 created 同一个 turn** 上（服务端 resolve
/// 时重新取该 group 最近一条 turn，见 `TimelineEmitter.Emit`），所以同一 turn
/// 上会先有一条 created、后有一条 resolved。按 turnId 合并会把两张卡（不同
/// 建议）错并成一张；按 [suggestionId] 合并才能「created 建卡、resolved 就地
/// 更新同一张卡」。
///
/// 另一重必要性：SSE cursor 回放与 timeline 回填存在交叠窗口，同一事件会被
/// 归约两次，不幂等会看到重复卡片。
final class HabitSuggestionItem extends ConversationItem {
  const HabitSuggestionItem({
    required super.id,
    required super.createdAt,
    required this.suggestionId,
    super.turnId,
    this.topicKey = '',
    this.triggerType = HabitTriggerType.timeBased,
    this.triggerConfig,
    this.preferredAgentId,
    this.targetAcceptanceLevel,
    this.confidence,
    this.reasons = const [],
    this.evidence = const {},
    this.editableFields = const [],
    this.userFeedback,
    this.resolvedPatternId,
    this.snoozeUntil,
  });

  /// 建议 id（`habit_runs.id`）。**身份键**，跨 created/resolved 两个事件不变。
  final String suggestionId;

  /// 主题 key（`rule_draft.topic_key`）。
  final String topicKey;

  final HabitTriggerType triggerType;

  /// 建议的触发配置（watch 与 time_based 形状不同，见 [HabitTriggerConfig]）。
  final HabitTriggerConfig? triggerConfig;

  final String? preferredAgentId;

  /// 采纳后应使用的接受级别。
  final HabitAcceptanceLevel? targetAcceptanceLevel;

  final double? confidence;
  final List<String> reasons;
  final Map<String, dynamic> evidence;
  final List<String> editableFields;

  /// 用户反馈（null = 仍待处理）。
  final HabitUserFeedback? userFeedback;

  /// accept 后建出的 pattern id（resolved 事件的 `resolved_pattern_id`）。
  final String? resolvedPatternId;

  /// snooze 的截止时刻（resolved 事件的 `snooze_until`）。
  final DateTime? snoozeUntil;

  /// 是否仍可操作。
  ///
  /// 与 `FeedbackRequestItem.canResolve` 同思路：服务端 resolve 用 CAS，
  /// 已处理过的建议再提交会 409。本地据此禁用按钮，避免用户点了才被拒。
  bool get canResolve => userFeedback == null;

  /// 是否可编辑（服务端 `editable_fields` 非空）。
  ///
  /// 与 `HabitSuggestion.canEdit` 同一语义，但本类是真源——卡片与编辑器都从
  /// 归约后的时间线项渲染，而不是从列表端点的 `HabitSuggestion`。
  ///
  /// 为 false 时 UI 应**隐藏**编辑入口（而不是渲染成禁用按钮）：服务端没给
  /// 可编辑字段时，对话框会是一个空白表单，提交出的 patch 是 `{}`。
  bool get canEdit => editableFields.isNotEmpty;

  /// 是否已被接受（含 edit_and_accept，两者在服务端都写 `accept_rule`）。
  bool get isAccepted => userFeedback == HabitUserFeedback.accepted;

  /// 从**列表端点**的建议（`GET /api/chat/habit-suggestions`）构造时间线项。
  ///
  /// ## 为什么需要这个转换
  ///
  /// 「建议收件箱」页拿到的是一批 `HabitSuggestion`（`spb_models`），而卡片
  /// （[HabitSuggestionCard]）渲染的是归约后的 [HabitSuggestionItem]。两者字段
  /// 高度重叠但**不是同一个类**（前者是 HTTP 契约，后者带 `turnId` 等归约状态）。
  /// 与其在页面里手抄一份字段映射，不如集中在这里——映射错一个字段就是
  /// 「卡片显示未命名 / 无理由」，且不会报错。
  ///
  /// ## 三处刻意的字段缺口
  ///
  /// - [id]：列表项没有 eventId，用 `suggestionId` 兜底（同一批内唯一，够用）。
  /// - [editableFields]：**列表端点不下发**它（`habitRunToMap` 没有该字段），
  ///   故转换后 [canEdit] 恒为 false——收件箱里不会出现「编辑并接受」按钮。
  ///   这是对的：服务端只从事件 payload 下发白名单，客户端自行填一份会让用户
  ///   编辑出服务端不接受的 patch。
  /// - [resolvedPatternId] / [snoozeUntil]：列表端点把它们埋在
  ///   `feedback_payload` 里（键 `resolved_pattern_id` / `snooze_until`），
  ///   而不是顶层——这里显式挖出来，否则已处理项会显示成「已采纳」（没有
  ///   「习惯已生效」）与「已延后」（没有具体时刻）。
  static HabitSuggestionItem fromSuggestion(HabitSuggestion s) =>
      HabitSuggestionItem(
        id: s.id,
        createdAt: s.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0),
        suggestionId: s.id,
        topicKey: s.topicKey,
        triggerType: s.triggerType,
        triggerConfig: s.triggerConfig,
        preferredAgentId: s.preferredAgentId,
        targetAcceptanceLevel: s.targetAcceptanceLevel,
        confidence: s.confidence,
        reasons: s.reasons,
        evidence: s.evidence,
        editableFields: s.editableFields,
        userFeedback: s.userFeedback,
        resolvedPatternId: _feedbackString(
          s.feedbackPayload,
          'resolved_pattern_id',
        ),
        snoozeUntil: _feedbackTime(s.feedbackPayload, 'snooze_until'),
      );

  static String? _feedbackString(Map<String, dynamic>? payload, String key) {
    final v = payload?[key];
    return v is String && v.isNotEmpty ? v : null;
  }

  /// 从 `feedback_payload` 取时刻。
  ///
  /// 与 `ChatEvent.habitSnoozeUntil` 同约定转本地时区：服务端存的是 UTC 串，
  /// 不转的话 UI 会把「明天 09:00」显示成「今天 01:00」。
  static DateTime? _feedbackTime(Map<String, dynamic>? payload, String key) {
    final s = _feedbackString(payload, key);
    return s == null ? null : DateTime.tryParse(s)?.toLocal();
  }

  HabitSuggestionItem copyWith({
    HabitUserFeedback? userFeedback,
    String? resolvedPatternId,
    DateTime? snoozeUntil,
  }) => HabitSuggestionItem(
    id: id,
    createdAt: createdAt,
    turnId: turnId,
    suggestionId: suggestionId,
    topicKey: topicKey,
    triggerType: triggerType,
    triggerConfig: triggerConfig,
    preferredAgentId: preferredAgentId,
    targetAcceptanceLevel: targetAcceptanceLevel,
    confidence: confidence,
    reasons: reasons,
    evidence: evidence,
    editableFields: editableFields,
    userFeedback: userFeedback ?? this.userFeedback,
    resolvedPatternId: resolvedPatternId ?? this.resolvedPatternId,
    snoozeUntil: snoozeUntil ?? this.snoozeUntil,
  );
}

/// 习惯自动执行完成（`habit_auto_run_completed`）——习惯回环的 **Reward 环**。
///
/// ## 为什么归约层要处理它（而非静默丢弃）
///
/// 它是「服务端自动帮你把习惯跑了一轮」的**唯一用户可见回执**。不显式处理就会
/// 落到归约器的 `default:` 分支被静默丢弃（与 `agent.file.*` 曾被吞 2927 条、
/// `habit_suggestion_created` 曾被丢是同一类缺陷）。
///
/// ## ⚠️ Go 侧当前不产出该事件
///
/// 详见 [EventTypes.habitAutoRunCompleted] 的说明：Python 时代有、Go 迁移时刻意
/// 未补（`turn_terminal.go:35` 明说不做）。本类按**已冻结的契约**实现，
/// 事件补齐后即刻生效，无需再改客户端。
///
/// ## 为什么是独立项而非合并进 [HabitSuggestionItem]
///
/// 两者的生命周期完全不同：建议卡有 created → resolved 两态且要用户作答；
/// 本项是**终态通知**（一次性、无需操作）。合进去会让卡片多出一堆对本事件
/// 无意义的字段（`userFeedback` / `canResolve` / 触发配置…），且 `suggestion_id`
/// 与 `habit_run_id` 不是同一个键——按错键合并会把两条真实事件错并成一张。
///
/// ## 身份键用 eventId（不是 runId）
///
/// 服务端一条完成事件对应一次执行，`habit_run_id` 理论上唯一；但用 eventId 与
/// 其余「无状态生命周期」项一致（如 [GoalProgressItem]），且能在 SSE 回放与
/// timeline 回填交叠时按事件粒度去重（见 [_upsertHabitAutoRun]）。
final class HabitAutoRunItem extends ConversationItem {
  const HabitAutoRunItem({
    required super.id,
    required super.createdAt,
    this.topicKey = '',
    this.runId,
    this.patternId,
    this.serverSummary,
    super.turnId,
  });

  /// 主题 key（`topic_key`）。空串表示载荷没给——卡片应回退到「未命名习惯」。
  final String topicKey;

  /// 本次执行记录 id（`habit_run_id`），供深链到执行历史。
  final String? runId;

  /// 命中的习惯规则 id（`habit_pattern_id`）。
  final String? patternId;

  /// 服务端原始摘要（`summary`）。
  ///
  /// 仅在排障/兜底时使用：主文案由卡片自行拼（与 webapp 一致），见
  /// [ChatEvent.habitAutoRunSummary] 的说明。
  final String? serverSummary;

  /// 主题展示名：`topic_key` 的分隔符换成空格。
  ///
  /// 与 [HabitSuggestionCard] 同一取舍：`topic_key` 是机器键，不能编造中文名
  /// （服务端没有 topic 标题表），但也不应把 `weekly-report` 原样丢给用户。
  String get topicLabel {
    if (topicKey.isEmpty) return '未命名习惯';
    return topicKey.replaceAll(RegExp(r'[._-]+'), ' ');
  }
}

/// 服务端新增、本仓尚未实现的事件（契约漂移的唯一可见出口）。
///
/// ## 为什么必须有这一项（issue #116 / #117）
///
/// 本仓的事件分流是**按类型**的 `switch`，`default:` 兜住一切。于是「服务端新增了
/// 一个时间线事件」的后果不是报错，而是**静默丢帧**：用户只看到回答少了点什么，
/// 所有测试照常绿。这个形态在本仓历史上已发生过两次（`agent.file.*` 吞掉 2927 条、
/// `goal_gate_stopped` 声明了却无 case）。
///
/// 现在 `EventTypes.shouldSurfaceUnknown` 会把「不认识 + 落库 + 非诊断」的事件
/// 变成这一项，页面上渲染成一行「未知事件（`<type>`）×N」——**可见的降级**比
/// 静默丢弃好：用户知道该升级客户端，排障者有了类型名。
///
/// ## 为什么不透传 payload
///
/// payload 可能含工作区路径、stderr、session id（见 #115 的「不做通用 payload 透传」）。
/// 这一项只带**类型名与计数**，足够定位，不足以泄露。
///
/// ## 为什么按 (turnId, eventType) 合并并计数
///
/// 未知类型可能在一次执行里来几百条（若它其实是新的心跳类）。一条一行会刷屏；
/// 合并成「(type) ×N」既保留信息又不淹没历史。身份键固定为
/// `unknown:<turnId>:<eventType>`，列表 diff 与重放都不会跳。
final class UnknownEventItem extends ConversationItem {
  const UnknownEventItem({
    required super.id,
    required super.createdAt,
    required this.eventType,
    super.turnId,
    this.count = 1,
  });

  /// 服务端声明的事件类型（原样，不做本地化猜测）。
  final String eventType;

  /// 本 turn 里该类型出现的次数（同 id 合并时递增）。
  final int count;

  /// 递增一次，保留首次到达的 `createdAt` 与 id（重放不漂移）。
  UnknownEventItem bumped() => UnknownEventItem(
    id: id,
    createdAt: createdAt,
    turnId: turnId,
    eventType: eventType,
    count: count + 1,
  );
}

/// 习惯规则校准（`habit_pattern_recalibrated`）。
///
/// ## 为什么它单独一个项，而不并进 [HabitSuggestionItem] / [HabitAutoRunItem]
///
/// 三者是习惯回环的不同环节：建议是「要不要开始」，自动执行是「这一轮帮你跑了」，
/// 校准是「根据反馈把打扰级别的规则改了」。最后一件直接改变**将来会被打扰多少**，
/// 用户最容易困惑「为什么它突然不提醒我了 / 突然又提醒了」——必须有自己的解释行。
///
/// ## 为什么本仓此前会漏掉它
///
/// Go 侧有产出点、webapp 已经渲染（`chat-timeline.ts` 的
/// `formatHabitPatternRecalibrationSummary`）、服务端目录也写着
/// `consumers: ["webapp","miniapp","flutter"]`，但本仓归约器**没有 case**，
/// 事件落到 `default:` 静默丢弃。这条正是 #116 的目录对拍测试抓出来的第一只真 bug。
///
/// 文案对齐 webapp（`apps/webapp/src/lib/habit-timeline.mts`），不另写一套口径。
final class HabitRecalibrationItem extends ConversationItem {
  const HabitRecalibrationItem({
    required super.id,
    required super.createdAt,
    super.turnId,
    this.topicKey = '',
    this.previousLevel = '',
    this.nextLevel = '',
    this.reason = '',
    this.blockingRatio,
    this.acceptanceRatio,
  });

  final String topicKey;

  /// 校准前的打扰级别（`previous_acceptance_level`），如 `auto_run`。
  final String previousLevel;

  /// 校准后的打扰级别（`next_acceptance_level`），如 `confirm_required`。
  final String nextLevel;

  /// `blocking_feedback`（降级）/ `acceptance_feedback`（升级）/ 其他。
  final String reason;

  /// 降级依据：本轮被阻塞的比例（0–1）。
  final double? blockingRatio;

  /// 升级依据：本轮被接受的比例（0–1）。
  final double? acceptanceRatio;

  /// 主题展示名：与 [HabitAutoRunItem.topicLabel] 同一取舍（机器键不原样示人）。
  String get topicLabel {
    if (topicKey.isEmpty) return '未命名习惯';
    return topicKey.replaceAll(RegExp(r'[._-]+'), ' ');
  }

  /// 级别展示名：`confirm_required` → `confirm required`（下划线换空格）。
  static String levelLabel(String raw) =>
      raw.isEmpty ? '未知级别' : raw.replaceAll(RegExp(r'[._-]+'), ' ');

  /// 时间线摘要，对齐 webapp 的三分支文案。
  String get summary {
    final from = levelLabel(previousLevel);
    final to = levelLabel(nextLevel);
    final rate = _rate();
    switch (reason) {
      case 'blocking_feedback':
        return '习惯规则已降级 · $topicLabel · $from → $to$rate';
      case 'acceptance_feedback':
        return '习惯规则已升级 · $topicLabel · $from → $to$rate';
      default:
        return '习惯规则已重新校准 · $topicLabel · $from → $to';
    }
  }

  String _rate() {
    final ratio = reason == 'blocking_feedback'
        ? blockingRatio
        : reason == 'acceptance_feedback'
        ? acceptanceRatio
        : null;
    if (ratio == null) return '';
    final kind = reason == 'blocking_feedback' ? '阻塞' : '接受';
    return '（$kind ${(ratio * 100).round()}%）';
  }
}

/// Agent 产出的文件（`agent.file.*`）。
///
/// ## 为什么 [id] 用归一化的相对路径，而非 eventId
///
/// 同一文件的 created → modified → deleted 是**多条事件**，但应收敛成**一张卡**。
/// 若用 eventId 作 id，每条事件各成一项，用户会看到同一文件出现 2–3 次。
/// 用归一化路径（`'/'` 归一、首尾去斜杠、`\\` 转正斜杠）作身份键，
/// 归约时原地更新同一张卡。
///
/// ## 为什么 deleted 不删卡而是置 [action]=deleted
///
/// 用户应看到「这个文件被删了」（卡片置灰、禁用下载），而不是它凭空消失——
/// 后者会让人怀疑「文件到底生成了没有」。对齐 webapp `mergeFileEventLifecycle`。
final class AgentFileItem extends ConversationItem {
  const AgentFileItem({
    required super.id,
    required super.createdAt,
    required this.relativePath,
    required this.fileName,
    required this.displayName,
    required this.action,
    super.turnId,
    this.ufsFileId,
    this.mimeType,
    this.sizeBytes,
    this.ttsKind,
    this.modifiedAt,
    this.deletedAt,
  });

  /// 归一化的相对路径（作 [id] 与唯一身份）。删除事件也靠它收敛。
  final String relativePath;

  /// 真实文件名（含扩展名）：预览类型判定 / UFS 跳转依赖它，勿用 [displayName]。
  final String fileName;

  /// 用户可见展示名：`nice_name` 优先，否则等于 [fileName]。
  final String displayName;

  /// 生命周期最新状态（created/modified/deleted）。卡片徽标据此展示，
  /// deleted 时禁用全部下载/预览入口（UFS 已软删）。
  final String action;

  /// UFS 文件 id。删除事件无此字段（null）→ 下载入口禁用。
  final String? ufsFileId;

  final String? mimeType;

  /// 删除事件无此字段（null）。
  final int? sizeBytes;

  /// 若为 TTS 语音产物则为对应流种类，否则 null（普通文件卡）。
  //
  // 由归约器用 [parseTTSAudioPath] 计算后注入。null 表示非 TTS 产物，
  // 渲染为普通文件卡；非 null 渲染为语音条目（[TtsStreamKind.narration] 默认折叠）。
  final TtsStreamKind? ttsKind;

  /// 同一文件的后续生命周期时间点（卡片副行展示「创建 → 更新 → 删除」）。
  /// 首次创建时间用基类的 [createdAt]（归约时保持首次出现的时间作错锚点）。
  final DateTime? modifiedAt;
  final DateTime? deletedAt;

  /// 是否已被删除（UFS 软删，下载入口应禁用）。
  bool get isDeleted => action == 'deleted';

  /// 内容修订令牌：判断「同一个 `ufsFileId` 下内容是否可能已变」。
  ///
  /// ## 为什么需要它
  ///
  /// UFS 覆盖写是 `ReplaceContentAndCreateVersion`：**id 不变、内容变**
  /// （生产数据：6948 个 group 文件里 4974 个 `updated_at > created_at`）。
  /// 按 id 记忆化的缓存（对话页缩略图，docs/memory-audit.md G8 / issue #70）
  /// 若只看 id，就会在覆盖写之后继续展示旧内容直到切对话。
  ///
  /// ## 为什么取这五个字段
  ///
  /// 它们都随 `agent.file.*` 事件更新，且 `_mergeAgentFile` 会保留最新非空值：
  /// `action`（created/modified/deleted）、`modifiedAt`（modify 事件时间）、
  /// `deletedAt`、`sizeBytes`、`mimeType`。**`createdAt` 故意不取**：归约时它
  /// 锚定首次出现，覆盖写不会变（取了也检测不到变化）。
  ///
  /// 用 record 而不是拼字符串：`==` 是逐字段结构比较，不会因 `toString` 撞值
  /// 而误判。
  Object get contentRevision =>
      (action, modifiedAt, deletedAt, sizeBytes, mimeType);

  /// 从一条 `agent.file.*` 事件构造文件项。
  ///
  /// ## 为什么需要它（而不是让调用方自己拼）
  ///
  /// 判据不止「读几个字段」：路径要归一化（`\\` → `/`、折叠重复斜杠、去首尾
  /// 斜杠）才能得到与归约器**一致**的身份键，还要判 TTS 产物前缀、算展示名
  /// 回退。详情面板（[TurnDetailPanel]）逐事件渲染、不走归约，若自己拼一份，
  /// 两份规则就会各自漂移——典型症状是「同一个文件在对话页显示已删除，在详情
  /// 页还能下载」。故把它作为**唯一工厂**暴露出来，归约器与本工厂共用实现。
  ///
  /// ## 返回 null 的两种情形（都是异常载荷，不是正常删除）
  ///
  /// 1. 路径归一化后为空（无 `relative_path` / `path` / `name` 可用）；
  /// 2. **非删除**事件缺 `ufs_file_id`（删除事件本就没有该字段，不算异常）。
  ///
  /// 与归约器 [_mergeAgentFile] 的判据逐条一致：归约时这两种情况是 `return`
  /// （丢弃该事件），本工厂用 null 表达同一语义，由调用方决定丢弃还是兜底。
  static AgentFileItem? fromEvent(ChatEvent ev) {
    final action = ev.agentFileAction;
    if (action == null) return null;

    final identity = _normalizeRelPath(ev.relativePath);
    if (identity.isEmpty) return null;

    final isDeleted = action == 'deleted';
    if (!isDeleted && (ev.ufsFileId == null || ev.ufsFileId!.isEmpty)) {
      return null;
    }

    final fileName = _basename(identity);
    final displayName = ev.displayName.isEmpty ? fileName : ev.displayName;
    final relPath = ev.relativePath;

    return AgentFileItem(
      id: identity,
      createdAt: ev.createdAt,
      turnId: ev.turnId,
      relativePath: relPath,
      fileName: fileName,
      displayName: displayName,
      action: action,
      ufsFileId: ev.ufsFileId,
      mimeType: ev.mimeType,
      sizeBytes: ev.sizeBytes,
      ttsKind: relPath.startsWith(_ttsProductPrefix)
          ? parseTTSAudioPath(relPath)?.kind
          : null,
      modifiedAt: action == 'modified' ? ev.createdAt : null,
      deletedAt: action == 'deleted' ? ev.createdAt : null,
    );
  }

  /// 归一化相对路径作身份键。
  ///
  /// 与归约器（`EventReducer` 的 `_normalizeRelPath`）逐条一致：`\\` → `/`、
  /// 折叠重复斜杠、去首尾斜杠。对齐 webapp `normalizeRelPath`。
  ///
  /// 单独定义而不从归约器取：`conversation_item.dart` 是归约器的**依赖**（归约
  /// 器 `import 'conversation_item.dart'`），反向引用会形成循环 import。两处
  /// 各一行纯字符串处理，且都有测试钉住同一组用例。
  static String _normalizeRelPath(String path) => path
      .replaceAll('\\', '/')
      .replaceAll(RegExp(r'/+'), '/')
      .replaceFirst(RegExp(r'^/+'), '')
      .replaceFirst(RegExp(r'/+$'), '');

  static String _basename(String identity) {
    if (identity.isEmpty) return '';
    final i = identity.lastIndexOf('/');
    return i >= 0 ? identity.substring(i + 1) : identity;
  }

  /// TTS 产物目录前缀。
  ///
  /// 复用 `ttsRelPrefix`（`deliverable_sync.dart`）——它锚定路径**开头**，与
  /// 后端 `groupsync.turnIDFromPath` 的 `HasPrefix` 一致。写死字面量会与
  /// 归约器各留一份，改一处漏一处。
  static const _ttsProductPrefix = ttsRelPrefix;

  /// 是否为图片（缩略图自动内联渲染的依据）。
  bool get isImage {
    final mt = mimeType;
    if (mt == null) return false;
    return mt.toLowerCase().startsWith('image/');
  }
}
