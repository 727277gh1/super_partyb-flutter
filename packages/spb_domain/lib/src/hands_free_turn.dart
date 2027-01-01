import 'package:spb_api/spb_api.dart';

import 'conversation_item.dart';
import 'event_reducer.dart';

/// 助手页的一轮对话：用户那句话与该轮的回答正文。
///
/// ## 为什么助手页读 group 的 turn 而不是自己存一份
///
/// 助手页没有自己的会话：它只是**跨 group 的 turn 视图 + 控制层**（§11.29）。
/// 用户说一句，服务端分类链决定落到哪个 group，回答就是那个 group 的一轮；
/// 把回复正文再抄进页面自己的列表，等于维护第二份会漂移的真相——切账号、
/// 换设备、从别的入口发同一句话，页面看到的都对不上。
///
/// 所以本类只做一件事：把 group 时间线归约出来的项按轮聚合成「可展示的一问
/// 一答」。它**不含**音频、思考过程、工具调用与错误项：那些是对话页的细节，
/// 助手页只回答「刚才问了什么、它回了什么、谁回的」。
class HandsFreeTurn {
  const HandsFreeTurn({
    required this.turnId,
    required this.input,
    required this.reply,
    this.agentId = '',
  });

  /// 服务端轮次 id（同一 group 内唯一）。助手页用它排除「当前正在看的这一轮」。
  final String turnId;

  /// 用户那一侧（`UserMessageItem.text`）；只有助手主动发言的轮为空。
  final String input;

  /// 助手那一侧：该轮所有 [AssistantMessageItem] 按出现顺序拼成的正文。
  final String reply;

  /// 回答这一轮的 agent id（多 agent 时取第一段非空的那个）；未知为空。
  final String agentId;
}

/// 从 group 时间线归约出的项里取最近的若干轮（旧 → 新）。
///
/// 规则：
/// - **一轮 = 一个 `turnId`**。一个群可以把同一轮 fanout 给多个 agent，那会
///   产生多条 [AssistantMessageItem]；助手页只表达「这一轮回答了什么」，故按
///   出现顺序拼成一段正文（分两次回答之间空一行）。
/// - **只算有内容的轮**：既没有用户输入也没有助手正文的轮（纯思考、工具调用、
///   错误项）不出现——它们没有可回看的东西。
/// - 没有 `turnId` 的项不参与聚合（无法判断属于哪一轮，宁可丢掉也不猜）。
/// - 返回**最后** [limit] 轮，顺序与时间线一致（旧在前）。
List<HandsFreeTurn> handsFreeTurnsOf(
  Iterable<ConversationItem> items, {
  int limit = 6,
}) {
  final order = <String>[];
  final inputs = <String, String>{};
  final replies = <String, List<String>>{};
  final agents = <String, String>{};

  for (final item in items) {
    final turnId = item.turnId;
    if (turnId.isEmpty) continue;
    switch (item) {
      case UserMessageItem():
        // 孪生/系统/排程输入不是用户原话，不能冒充助手页历史里的「我问了什么」。
        // 该轮若只有这类输入，仍会因助手回复而保留（用户侧为空）。
        if (item.inputSource != UserMessageInputSource.user) break;
        final text = item.text.trim();
        if (text.isEmpty) break;
        // 同一轮里用户只发一句；重复项（乐观回显 + 权威帧）保留先到的那条。
        inputs.putIfAbsent(turnId, () => text);
        order.add(turnId);
      case AssistantMessageItem():
        final text = item.text.trim();
        if (text.isEmpty) break;
        replies.putIfAbsent(turnId, () => []).add(text);
        order.add(turnId);
        final agent = item.agentId ?? '';
        if (agent.isNotEmpty) agents.putIfAbsent(turnId, () => agent);
      default:
        break;
    }
  }

  final seen = <String>{};
  final turns = <HandsFreeTurn>[];
  for (final turnId in order) {
    if (!seen.add(turnId)) continue;
    final input = inputs[turnId] ?? '';
    final reply = (replies[turnId] ?? const []).join('\n\n');
    if (input.isEmpty && reply.isEmpty) continue;
    turns.add(
      HandsFreeTurn(
        turnId: turnId,
        input: input,
        reply: reply,
        agentId: agents[turnId] ?? '',
      ),
    );
  }
  if (limit > 0 && turns.length > limit) {
    return turns.sublist(turns.length - limit);
  }
  return turns;
}

/// 从 group 时间线读最近几轮（助手页历史入口的默认实现）。
///
/// ## 为什么用时间线而不是 `listTurns`
///
/// `ChatTurn` 只有用户输入与服务端状态，**没有回答正文**；助手页要展示「一问
/// 一答」，正文只能来自时间线事件（归约出 [AssistantMessageItem]）。为此多拉
/// 一页事件是值得的：同一份归约器与对话页共用，不会出现两套「一轮是什么」的
/// 定义（§11.29）。
///
/// 失败不抛出：历史是回看用的附加信息，拿不到时少一个入口，而不是给正在说话
/// 的用户弹一条与当下无关的错误。
class HandsFreeTurnLoader {
  const HandsFreeTurnLoader({
    required this.api,
    this.limit = 6,
    this.eventLimit = 60,
  });

  final ChatApi api;

  /// 返回的最大轮数（含当前轮，页面会再排掉当前轮自己）。
  final int limit;

  /// 拉取的事件条数上限。一轮可能有多条事件（增量/权威/工具），故比轮数大。
  final int eventLimit;

  Future<List<HandsFreeTurn>> call(String groupId) async {
    if (groupId.isEmpty) return const [];
    try {
      final page = await api.groupTimeline(groupId, limit: eventLimit);
      // timeline 的返回顺序取决于服务端实现；归约器假定按时间正序，这里显式
      // 按 globalSeq 排一次（与 `ChatStreamController._backfill` 同一处理）。
      final events = page.items.toList()
        ..sort((a, b) => (a.globalSeq ?? 0).compareTo(b.globalSeq ?? 0));
      return handsFreeTurnsOf(EventReducer.reduce(events).items, limit: limit);
    } catch (_) {
      // 历史是回看用的附加信息：拉不到就当这个 group 没有更早的轮次。
      // 调用方（助手页）据此不显示历史入口，而不是把网络错误弹给正在说话的
      // 用户；错误本身已由底层 Dio/日志链路记录，这里不重复记。
      return const [];
    }
  }
}
