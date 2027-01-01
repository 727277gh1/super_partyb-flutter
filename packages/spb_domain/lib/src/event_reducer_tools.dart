part of 'event_reducer.dart';

/// `tool_call`：工具调用是**段落边界**，且同一调用会收到两条事件（按 id 合并）。
void _applyToolCall(_Reduction r, ChatEvent ev) {
  // 工具调用是**段落边界**：pigo 多轮工具调用时，每个工具轮各自产生一份
  // 完整的权威 message 帧（`pigo_core.go` 的 `segmentFlushed` 在
  // `turn_start`/`turn_end` 重置），而 Go 侧明确约定
  // 「最终回复 = 同 turn 全部 message 权威帧拼接」。
  //
  // 因此这里必须闭合当前 assistant/thought 段落。否则下一轮的权威帧会
  // 走 `currentAssistantIdx` 的「替换」分支，把上一轮的文本整个覆盖掉——
  // 表现为多轮工具调用的回复只剩最后一段，中间内容静默丢失。
  r.currentAssistantIdx = null;
  r.currentThoughtIdx = null;

  // 同一工具调用会收到**两条** tool_call 事件（同 `id`）：
  //   ① 权威帧（message_end）带完整 arguments（`handleAuthoritative` →
  //      `emitToolCall`，Go 侧有 `emittedToolCall` 去重）；
  //   ② `tool_execution_start` 帧：`{"id", "name", "status": "running"}`，
  //      无参数——Go 注释自称「补充执行开始状态，供调试/实时消费者使用」
  //      （`c8041a65` 引入，webapp 用 `dedupeToolCallsById` 按 id 合并）。
  //
  // 若当新行处理：②会再开一行且**覆盖**索引，
  // `tool_result` 只回填到②——①永远停在无结果态、②只有名字没参数，
  // 用户看到的就是「两个气泡，一个有数据一个没数据」（2026-11 生产实测）。
  // 故按 (turnId, callId) 合并：已见过的键就地更新（补参数 / 保留首见
  // 信息），不新开行。无 id 的事件无法关联，保持旧行为（独立成行）。
  final items = r.items;
  final callKey = ev.toolCallId == null
      ? null
      : '${ev.turnId}\x1f${ev.toolCallId!}';
  final existingToolIdx = callKey == null ? null : r.toolIdxById[callKey];
  if (existingToolIdx != null &&
      existingToolIdx < items.length &&
      items[existingToolIdx] is ToolCallItem) {
    final prev = items[existingToolIdx] as ToolCallItem;
    items[existingToolIdx] = ToolCallItem(
      id: prev.id,
      createdAt: prev.createdAt,
      name: ev.toolName ?? prev.name,
      turnId: prev.turnId,
      args: ev.toolArgs ?? prev.args,
      output: prev.output,
      isComplete: prev.isComplete,
    );
    return;
  }
  if (callKey != null) r.toolIdxById[callKey] = items.length;
  items.add(
    ToolCallItem(
      id: ev.eventId,
      createdAt: ev.createdAt,
      name: ev.toolName ?? 'unknown',
      turnId: ev.turnId,
      args: ev.toolArgs,
      isComplete: false,
    ),
  );
}

/// `tool_result`：与 `tool_call` 同键（turnId + call_id）回填结果。
void _applyToolResult(_Reduction r, ChatEvent ev) {
  // 与 toolCall 同键（turnId + call_id）：跨 turn 撞名不得串行。
  final items = r.items;
  final callKey = ev.toolCallId == null
      ? null
      : '${ev.turnId}\x1f${ev.toolCallId!}';
  final idx = callKey == null ? null : r.toolIdxById[callKey];
  final output = ev.toolOutput ?? ev.text;
  if (idx != null && idx < items.length && items[idx] is ToolCallItem) {
    items[idx] = (items[idx] as ToolCallItem).copyWith(
      output: output,
      isComplete: true,
    );
  } else {
    // 结果先于调用到达（或缺失 call）——独立成项，不丢弃信息。
    // 同步登记键：若随后的重复 tool_call（tool_execution_start，
    // 同 id 无参数）到达，会合并进本行而不是再开一行。
    if (callKey != null) {
      r.toolIdxById[callKey] = items.length;
    }
    items.add(
      ToolCallItem(
        id: ev.eventId,
        createdAt: ev.createdAt,
        name: ev.toolName ?? 'unknown',
        turnId: ev.turnId,
        output: output,
        isComplete: true,
      ),
    );
  }
}
