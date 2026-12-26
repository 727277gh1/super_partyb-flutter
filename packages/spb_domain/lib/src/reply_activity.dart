import 'package:spb_models/spb_models.dart';

/// 传给助手页的白名单。原始工具名、参数、思考与输出均不进入展示模型。
enum ReplyAction {
  read,
  search,
  find,
  command,
  edit,
  write,
  web,
  other;

  static ReplyAction fromName(String? name) =>
      switch (name?.trim().toLowerCase()) {
        'read' => read,
        'grep' => search,
        'find' || 'ls' => find,
        'bash' => command,
        'edit' => edit,
        'write' => write,
        'web_search' => web,
        _ => other,
      };
}

enum ReplyActionState { running, completed, failed }

typedef ReplyStep = ({ReplyAction action, ReplyActionState state, int count});

/// 一个实例只接收已校验归属的同一轮事件。持久化回放可补齐漏掉的调用，
/// 延迟到达的 running 或较早的轮询快照不能覆盖已收到的结果。
class ReplyActivities {
  final _calls =
      <String, ({int? seq, ReplyAction action, ReplyActionState state})>{};

  bool add(ChatEvent event) {
    final result = event.eventType == EventTypes.toolResult;
    if (!result && event.eventType != EventTypes.toolCall) return false;
    final id = event.toolCallId;
    if (id == null || id.isEmpty) return false;
    final previous = _calls[id];
    final action = ReplyAction.fromName(event.toolName);
    final failed =
        event.payload?['error'] == true || event.payload?['status'] == 'failed';
    final next = (
      seq: !result && !event.transient ? event.seq : previous?.seq,
      action: previous == null || previous.action == ReplyAction.other
          ? action
          : previous.action,
      state: failed || previous?.state == ReplyActionState.failed
          ? ReplyActionState.failed
          : result
          ? ReplyActionState.completed
          : previous?.state ?? ReplyActionState.running,
    );
    if (previous == next) return false;
    _calls[id] = next;
    return true;
  }

  List<ReplyStep> snapshot() {
    final calls = _calls.values.toList();
    // 瞬时执行帧没有可靠的 seq。等权威帧补齐前沿用到达顺序。
    if (calls.every((call) => call.seq != null)) {
      calls.sort((a, b) => a.seq!.compareTo(b.seq!));
    }
    final steps = <ReplyStep>[];
    for (final call in calls) {
      final last = steps.lastOrNull;
      final same =
          last != null &&
          last.action == call.action &&
          last.state == call.state;
      if (same) steps.removeLast();
      steps.add((
        action: call.action,
        state: call.state,
        count: same ? last.count + 1 : 1,
      ));
    }
    return List.unmodifiable(steps);
  }
}
