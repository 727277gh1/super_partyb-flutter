part of 'chat_stream_controller.dart';

/// 若 [event] 可以并入 `_buffer.last` 就并入并返回 true。
///
/// ## 为什么合并流式增量（一次真实缺陷）
///
/// 服务端每产出一个 token 就发一条 `transient: true` 的增量事件
/// （`chatexec/pigo_core.go` 的 `handleUpdate` → `flushEventTransient`）。
/// 一个长回复能产出上千条，而 [maxBufferEvents] 是 2000——于是**几轮正常对话
/// 就能把缓冲区灌满**，[_trimBuffer] 随即从头部丢事件。
///
/// 而 [_reduction] 是 `EventReducer.reduce(_buffer)` 的**全量重算**：丢头部
/// 等于把归约的输入掐掉一截，后果不是「少一条事件」而是**整轮对话从时间线上
/// 消失**、或某条回复的**开头被截掉**。用户看到的正是「多轮之后往下滚，
/// 前面的正文没了」。
///
/// 合并后一个回复只占 **1** 个缓冲槽位（归约器本来就是把同 turn 的增量逐条
/// 追加到同一个段落，故**归约结果逐字不变**），2000 的上限不再被流式增量
/// 撑爆。
///
/// ## 为什么必须保留**第一条**的 eventId
///
/// 归约器用首个增量帧的 `eventId`（为空时用首帧元数据生成本地标识）当
/// [AssistantMessageItem.id]，而页面用 `ValueKey(item.id)` 复用 Element。
/// 若合并时改用最后一条的 id / createdAt 等身份字段，流式期间 id
/// 会逐条变化 → Element 反复重建 → `gpt_markdown` 的增量解析缓存（`_engine`）
/// 每次重置 → 气泡**塌成一行再重新打字**（实测：一次 `pump` 内渲染字符数
/// `12912 → 36`）。保留首条的 id 则 id 从段落诞生到被权威帧接管都恒定。
///
/// ## 合并条件为什么这么严
///
/// 只在「紧邻、同 turn、同类型、同 session/agent、且两边都恰好只有一个
/// 文本键、键名相同、值为字符串」时合并。任一不满足就退回独立入缓冲——
/// 合并错了会**篡改正文**（比不合并严重得多），故宁可不合。
bool _coalesceIntoTail(List<ChatEvent> buffer, ChatEvent event) {
  if (!event.isIncremental || buffer.isEmpty) return false;
  final last = buffer.last;
  if (!last.isIncremental) return false;
  if (last.turnId != event.turnId) return false;
  if (last.eventType != event.eventType) return false;
  // sessionId / agentId 理论上随 turn 固定，但归约器会读它们（如
  // `AssistantMessageItem.agentId`）；不一致时合并会把后者覆盖掉，故直接不合并。
  if (last.sessionId != event.sessionId) return false;
  if (last.agentId != event.agentId) return false;

  final prevKey = _singleTextKeyOf(last);
  final nextKey = _singleTextKeyOf(event);
  if (prevKey == null || nextKey != prevKey) return false;

  final prevText = last.payload![prevKey] as String;
  final nextText = event.payload![nextKey] as String;

  buffer[buffer.length - 1] = ChatEvent(
    // 首条的标识（见方法文档：id 必须稳定）。
    eventId: last.eventId,
    userId: last.userId,
    groupId: last.groupId,
    turnId: last.turnId,
    sessionId: last.sessionId,
    agentId: last.agentId,
    eventType: last.eventType,
    seq: last.seq,
    // transient 事件不落库、globalSeq 恒为 null；保留首条的值以保持
    // 合并前后对历史边界和缓存过滤的可见性完全一致。
    globalSeq: last.globalSeq,
    source: last.source,
    createdAt: last.createdAt,
    payload: {...last.payload!, prevKey: prevText + nextText},
    transient: last.transient,
    diagnostic: last.diagnostic,
  );
  return true;
}

/// 若 [event] 的 payload 恰好**只有一个**键且该键属于文本键集合、值为
/// `String`，返回该键名；否则返回 null。
///
/// ## 为什么要求「只有一个键」
///
/// 服务端的增量帧目前只有 `{content: "..."}`（pigo / llm / responses 三个
/// 执行器都是）。但只要带了任何附加键（未来的 `index` / `role` / 完成标记…），
/// 合并就会**丢掉那条附加信息**。要求「唯一键」把这类演进挡在外面——多键时
/// 不合并，行为退回到修复前（只是慢一点，不会错）。
String? _singleTextKeyOf(ChatEvent event) {
  final payload = event.payload;
  if (payload == null || payload.length != 1) return null;
  final entry = payload.entries.first;
  if (!_textPayloadKeys.contains(entry.key)) return null;
  if (entry.value is! String) return null;
  return entry.key;
}

/// 服务端可能用来承载流式文本的键（对齐 [ChatEvent.text] 的读取顺序）。
const Set<String> _textPayloadKeys = {'text', 'content', 'message'};

/// 找到「至少丢掉 [minDrop] 条、且落在轮次边界上」的裁剪点；无边界返回 null。
///
/// 从 `minDrop` 往后找第一个 turnId 与它的**前一条**不同的位置——那里是
/// 一轮的起点，从它开始丢就完整丢掉了前面若干轮。
///
/// ## 为什么是「向后找」而不是「就近取整」
///
/// 向后找只会**多丢**、不会少丢：缓冲区一定回到上限以下（上限的硬保证）。
/// 就近取整则可能丢得不够，于是下一批事件到达时又要再裁一次——而那时新的一轮
/// 可能已经开始了，反而更容易切错。
int? _turnBoundaryAtOrAfter(List<ChatEvent> buffer, int minDrop) {
  for (var i = minDrop; i < buffer.length; i++) {
    if (buffer[i].turnId != buffer[i - 1].turnId) return i;
  }
  return null;
}

/// 丢弃缓冲区里最旧的事件，使其不超过 [maxBufferEvents]。
///
/// ## 为什么从头部丢
///
/// [_buffer] 按 globalSeq 升序（见 [TimelineHistory] 的排序），头部
/// 最旧。时间线以「最新」为焦点（打开即滚到底部、新事件从尾部追加），故丢
/// 头部对用户可感知的影响最小。
///
/// ## 为什么以**整轮**为粒度（一次真实缺陷）
///
/// 原先直接 `removeRange(0, excess)`，边界落在哪条事件上完全看运气。而
/// [_reduction] 是 `EventReducer.reduce(_buffer)` 的全量重算：切在一轮对话
/// 中间就等于**把那轮的头部删掉**——用户看到回复少了一段开头；切在两轮之间
/// 的某条落库事件上，则整轮的用户消息可能先被丢掉，只剩一条「无主的 agent
/// 回复」。
///
/// 故改为「以 turnId 的连续段为粒度」：裁剪点只会落在一轮的**起点**上，
/// 前面若干轮整段丢弃——宁可多丢一两轮，也不留半轮。
///
/// ## 为什么有单轮兜底
///
/// 缓冲区里**只有一个 turn** 时（首屏回填了一轮超长对话、或翻页翻进了同一轮），
/// 按整轮丢就等于「全丢」，比原来的「丢一半」更糟。那时退回逐条丢头部，并
/// 记一条 warn——这是有意的降级，不是遗漏。
///
/// ## 为什么不抬高翻页游标
///
/// 只丢事件，保留 [TimelineHistory.oldest]，防止下一次请求重新拉回刚裁掉的事件。
///
/// ## 已知边界：[loadOlder] 在触顶时的翻页会「白拉」
///
/// 缓冲区触顶时，[loadOlder] 先往头部 `insertAll` 再调本方法，而本方法仍从
/// 头部丢——刚插进去的那页会被原样丢掉，用户看到「翻页转了一圈什么都没变」。
/// 这是**修复前就存在**的独立缺陷（不是本次引入），且修它要改翻页语义
/// （是「前插时临时提高上限」还是「翻页时暂停裁剪」需要产品决定），故本次
/// 不动，只在此记录。
bool _trimBufferEvents(
  List<ChatEvent> buffer, {
  required int limit,
  required void Function(int dropped, {required bool perTurn}) recordTrim,
  required bool singleTurnWarned,
}) {
  final excess = buffer.length - limit;
  if (excess <= 0) return singleTurnWarned;

  final cut = _turnBoundaryAtOrAfter(buffer, excess);
  if (cut == null) {
    // 整个缓冲区都在同一个 turn 里，没有边界可切——退回逐条丢头部。
    buffer.removeRange(0, excess);
    recordTrim(excess, perTurn: false);
    // 只在本降级时段的第一条记 warn（见 `_singleTurnTrimWarned`）。
    if (!singleTurnWarned) {
      SpbLog.warn('事件缓冲区超限但无法按轮裁剪（整个缓冲区属于同一轮），退回逐条丢弃', {
        'dropped': excess,
        'kept': buffer.length,
        'limit': limit,
        'turnId': buffer.isEmpty ? '' : buffer.first.turnId,
      });
      return true;
    }
    return singleTurnWarned;
  }
  if (cut <= 0) return singleTurnWarned;

  buffer.removeRange(0, cut);
  recordTrim(cut, perTurn: true);
  return false;
}
