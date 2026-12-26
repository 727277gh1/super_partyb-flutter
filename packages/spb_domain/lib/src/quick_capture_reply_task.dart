import 'dart:async';
import 'dart:convert';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';
import 'package:uuid/uuid.dart';

import 'conversation_item.dart';
import 'event_reducer.dart';
import 'reply_activity.dart';

/// 无归属投递后只等待本次请求的回答，不改变主对话控制器的聚焦目标。
/// SSE 实时交付正文预览，持久化轮次和完整分页负责断线补齐及最终正文。
class QuickCaptureReplyTask {
  QuickCaptureReplyTask({
    required this.api,
    required this.userId,
    required this.frames,
    required this.ensureConnected,
    this.pollInterval = const Duration(seconds: 3),
    this.timeout = const Duration(minutes: 10),
    String Function()? requestIdFactory,
  }) : _requestIdFactory = requestIdFactory ?? const Uuid().v4;

  final ChatApi api;
  final String userId;
  final Stream<SseFrame> frames;
  final Future<void> Function() ensureConnected;
  final Duration pollInterval;
  final Duration timeout;
  final String Function() _requestIdFactory;
  Completer<String>? _result;
  StreamSubscription<SseFrame>? _subscription;
  Timer? _poll;
  Timer? _deadline;
  String? _input;
  String? _clientRequestId;
  String? _turnId;
  String? _groupId;

  /// 绑定轮次时顺带记下的展示用身份（**不参与归属校验**）。
  ///
  /// 无归属输入页提交后要告诉用户「这句话进了哪个对话、由哪个 agent 回答」。
  /// 这两个值只用于渲染：归属判定仍只看 `group_id` + `request_id`，
  /// 多一个展示字段不得放宽任何校验。
  String? _groupTitle;
  String _agentId = '';
  final _checkedTurns = <String>{};
  bool _checking = false;
  bool _accepted = false;
  bool _disposed = false;
  int _epoch = 0;
  int _consecutiveFailures = 0;
  Duration _backoff = Duration.zero;
  static const _maxBackoff = Duration(seconds: 15);
  static const _maxCandidateChecksPerCheck = 5;
  static const thinkingStatus = '正在思考…';
  static const executingStatus = '正在执行工具…';
  static const pendingStatus = '任务等待确认，请在主窗口处理；此处继续等待…';
  static const retryStatus = '暂时无法读取回复，正在重试…';
  String? _activity;
  ReplyActivities? _tools;
  void Function(List<ReplyStep>)? _onSteps;
  void Function(String)? _onProgress;
  void Function(String)? _onReplyText;
  void Function(String groupId, String turnId)? _onTurn;
  final _liveEvents = <ChatEvent>[];
  final _liveIds = <String>{};
  String _lastPreview = '';
  Timer? _previewTimer;

  bool get busy => _result != null;
  String get _expectedRequestId => 'mq-$userId:$_clientRequestId';

  Future<String> run(String input, {void Function(String)? onProgress}) {
    if (_disposed || busy) {
      return Future.error(const ValidationError('已有生成任务，请等待或停止等待'));
    }
    final text = input.trim();
    if (text.isEmpty) return Future.error(const ValidationError('请输入需求'));
    // 网络超时后的重试复用幂等键，避免受理响应丢失后重复执行。
    if (_input != text) {
      _input = text;
      _clientRequestId = _requestIdFactory();
    }
    final result = _begin(text, _clientRequestId!, onProgress);
    unawaited(_submit(text, _epoch));
    return result;
  }

  /// 只等待**已经投递**的同一请求，不再次入队。
  ///
  /// 无归属输入页先走带附件的 enqueue 用例，随后才需要播报回复；此时再次调用
  /// [run] 会重复提交。这里复用同一套请求关联、持久化对账和正文交付，只把
  /// 投递步骤交给调用方。
  Future<String> watch({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,

    void Function(List<ReplyStep>)? onSteps,

    /// 累计正文预览；最终完成仍以返回的 Future 为准。
    void Function(String)? onReplyText,
    void Function(String groupId, String turnId)? onTurn,
  }) {
    if (_disposed || busy) {
      return Future.error(const ValidationError('已有生成任务，请等待或停止等待'));
    }
    final text = input.trim();
    if (text.isEmpty) return Future.error(const ValidationError('请输入需求'));
    final id = clientRequestId.trim();
    if (id.isEmpty) {
      return Future.error(const ValidationError('缺少已投递请求的幂等键'));
    }
    final result = _begin(text, id, onProgress);
    _onReplyText = onReplyText;
    _onTurn = onTurn;
    _onSteps = onSteps;
    if (onSteps != null) _tools = ReplyActivities();
    unawaited(ensureConnected().catchError((Object _) {}));
    _accepted = true;
    _onProgress?.call('已提交，正在等待回复…');
    _scheduleCheck(_epoch, immediate: true);
    return result;
  }

  /// 本次等待解析到的 turn/group；供调用方在同一请求上继续读取 TTS 产物。
  String? get groupId => _groupId;
  String? get turnId => _turnId;

  /// 目标对话标题（服务端 `group_title`，可能为空）。
  String? get groupTitle => _groupTitle;

  /// 回答这条消息的 agent id；SSE 事件里才有，纯轮询路径可能为空。
  String get agentId => _agentId;

  Future<String> _begin(
    String text,
    String clientRequestId,
    void Function(String)? onProgress,
  ) {
    _input = text;
    _clientRequestId = clientRequestId;
    _turnId = _groupId = null;
    _groupTitle = null;
    _agentId = '';
    _checkedTurns.clear();
    _checking = false;
    _accepted = false;
    _consecutiveFailures = 0;
    _backoff = Duration.zero;
    _activity = null;
    _onReplyText = null;
    _onTurn = null;
    _liveEvents.clear();
    _liveIds.clear();
    _lastPreview = '';
    _onProgress = onProgress;
    final result = _result = Completer<String>();
    final epoch = ++_epoch;
    _subscription = frames.listen((frame) => _onFrame(frame, epoch));
    _deadline = Timer(timeout, () {
      if (_active(epoch)) _fail('等待回复超时；可重试等待或在主窗口查看任务');
    });
    return result.future;
  }

  bool _active(int epoch) => !_disposed && _result != null && epoch == _epoch;

  Future<void> _submit(String text, int epoch) async {
    try {
      _onProgress?.call('正在提交…');
      // 不等待 SSE 建连才投递；即使建连失败，持久化对账仍能恢复。
      unawaited(ensureConnected().catchError((Object _) {}));
      await api.enqueueQuickCapture(
        input: text,
        clientRequestId: _clientRequestId,
      );
      if (!_active(epoch)) return;
      _accepted = true;
      _onProgress?.call('已提交，正在等待回复…');
      _scheduleCheck(epoch, immediate: true);
    } on SpbError catch (error) {
      if (_active(epoch)) _finish(error: error);
    } catch (_) {
      // 非契约异常只转成可操作提示，不把网络或服务端原始内容写入日志。
      if (_active(epoch)) _fail('提交失败，请重试');
    }
  }

  void _onFrame(SseFrame frame, int epoch) {
    if (!_active(epoch) || frame.isComment || frame.data.isEmpty) return;
    try {
      final json = jsonDecode(frame.data);
      if (json is! Map<String, dynamic>) return;
      final event = ChatEvent.fromJson(json);
      if (event.userId != userId) return;
      if (event.eventType == EventTypes.userMessage &&
          event.payload?['request_id'] == _expectedRequestId &&
          event.turnId.isNotEmpty &&
          event.groupId.isNotEmpty) {
        _bindTurn(event.groupId, event.turnId, agentId: event.agentId);
      }
      if (!_active(epoch)) return;
      if (event.turnId == _turnId && event.groupId == _groupId) {
        if (event.transient || _liveIds.add(event.eventId)) {
          _appendLive(event);
          if (_tools?.add(event) ?? false) _onSteps?.call(_tools!.snapshot());
          if (!_active(epoch)) return;
          // 与 group 页共用归约器；节流避免每个 token 都重建页面。
          _previewTimer ??= Timer(const Duration(milliseconds: 50), () {
            _previewTimer = null;
            if (_active(epoch)) _publishPreview(_liveEvents);
          });
        }
        final activity = switch (event.eventType) {
          EventTypes.toolCall => executingStatus,
          EventTypes.toolResult || EventTypes.thought => thinkingStatus,
          EventTypes.message => '正在生成回复…',
          _ => null,
        };
        // 思考、工具参数和结果只更新状态；正文由共用归约器处理增量与快照。
        if (activity != null && activity != _activity) {
          _activity = activity;
          _onProgress?.call(activity);
        }
      }
      if (_accepted &&
          event.turnId == _turnId &&
          const {
            EventTypes.userMessage,
            EventTypes.done,
            EventTypes.error,
            EventTypes.queueState,
          }.contains(event.eventType)) {
        _scheduleCheck(epoch, immediate: true);
      }
    } on FormatException {
      // SSE 上还包含不属于 ChatEvent 的控制帧。
    } on TypeError {
      // 不猜测未知载荷的归属。
    }
  }

  void _appendLive(ChatEvent event) {
    final last = _liveEvents.lastOrNull;
    final payload = event.payload;
    final previous = last?.payload;
    if (event.isIncremental &&
        last != null &&
        last.isIncremental &&
        last.eventType == event.eventType &&
        last.sessionId == event.sessionId &&
        last.agentId == event.agentId &&
        payload?.length == 1 &&
        previous?.length == 1 &&
        payload!.keys.single == previous!.keys.single &&
        const {'text', 'content', 'message'}.contains(payload.keys.single) &&
        payload.values.single is String &&
        previous.values.single is String) {
      final key = payload.keys.single;
      _liveEvents[_liveEvents.length - 1] = ChatEvent.fromJson({
        ...last.toJson(),
        'payload': {key: '${previous[key]}${payload[key]}'},
      });
    } else {
      _liveEvents.add(event);
    }
  }

  void _bindTurn(
    String groupId,
    String turnId, {
    String? agentId,
    String? groupTitle,
  }) {
    if (_turnId == turnId && _groupId == groupId) {
      // 同一轮次可能先由 SSE 事件绑定、再由轮询补齐标题。
      if (_groupTitle == null && groupTitle != null) _groupTitle = groupTitle;
      if (_agentId.isEmpty && agentId != null) _agentId = agentId;
      return;
    }
    // 只允许原请求认领一次，迟到帧不能重新绑定。
    if (_turnId != null) return;
    _turnId = turnId;
    _groupId = groupId;
    if (agentId != null && agentId.isNotEmpty) _agentId = agentId;
    if (groupTitle != null && groupTitle.isNotEmpty) _groupTitle = groupTitle;
    _onTurn?.call(groupId, turnId);
  }

  String _replyText(Iterable<ChatEvent> events) =>
      EventReducer.reduce(events).items
          .whereType<AssistantMessageItem>()
          .map((item) => item.text)
          .where((text) => text.trim().isNotEmpty)
          .join('\n\n');

  void _publishPreview(Iterable<ChatEvent> events) {
    final text = _replyText(events);
    if (text.trim().isEmpty || text == _lastPreview) return;
    _lastPreview = text;
    _onReplyText?.call(text);
  }

  void _scheduleCheck(int epoch, {bool immediate = false}) {
    if (!_active(epoch) || !_accepted || _checking) return;
    _poll?.cancel();
    final wait = immediate ? Duration.zero : pollInterval;
    // 429/上游抖动后退避；SSE 触发的立即检查也不能绕过退避。
    final delay = wait > _backoff ? wait : _backoff;
    _poll = Timer(delay, () => _check(epoch));
  }

  Duration _retryDelay(int failures) {
    final shift = failures <= 1 ? 0 : (failures - 1).clamp(0, 3);
    final delay = pollInterval * (1 << shift);
    return delay > _maxBackoff ? _maxBackoff : delay;
  }

  Future<void> _check(int epoch) async {
    if (!_active(epoch) || _checking) return;
    _checking = true;
    var retryableFailure = false;
    try {
      if (_turnId == null) {
        // 摘要仅用于发现候选；绝不按正文、时间或“最新回复”绑定任务。
        final recent = await api.listMyTurns(limit: 200, days: 1);
        if (!_active(epoch)) return;
        // 每轮只查少量候选：网关 /pba/chat/* 有 IP 级限流（30/min、burst 20），
        // 历史 turn 很多时一次性逐个 getTurn 会把令牌桶打空，导致后续 timeline
        // 持续 429。新 turn 一旦创建就在列表顶部，下一轮重新取列表即可发现。
        var checked = 0;
        for (final candidate in recent) {
          if (!_active(epoch) || _turnId != null) break;
          if (_checkedTurns.contains(candidate.turnId)) continue;
          if (checked >= _maxCandidateChecksPerCheck) break;
          checked++;
          final turn = await api.getTurn(candidate.turnId);
          if (!_active(epoch)) return;
          if (turn.userId == userId && turn.requestId == _expectedRequestId) {
            _bindTurn(
              turn.groupId,
              turn.id,
              // 标题只在**摘要**里有（`group_title` 由列表批量补齐）；
              // 轮次详情没有这个字段，别在那里取。
              groupTitle: candidate.groupTitle,
            );
            break;
          }
          _checkedTurns.add(candidate.turnId);
          // SSE 已绑定轮次（user_message 先于轮询到达）时立即止损，
          // 不再继续扫描列表里更早的候选。
          if (_turnId != null) break;
        }
      }
      if (!_active(epoch) || _turnId == null) return;
      final turn = await api.getTurn(_turnId!);
      if (!_active(epoch)) return;
      if (turn.id != _turnId ||
          turn.groupId != _groupId ||
          turn.userId != userId ||
          turn.requestId != _expectedRequestId) {
        _fail('回复归属无法确认，请在主窗口查看');
        return;
      }
      if (turn.isFailed ||
          turn.status == 'cancelled' ||
          turn.isCanceled ||
          turn.errorCount > 0) {
        // 终态后再次生成应建立新请求，网络错误和停止等待仍复用原键。
        _input = null;
        _fail('任务失败或已取消，请在主窗口查看');
        return;
      }
      if (turn.isPending) {
        _onProgress?.call(pendingStatus);
        return;
      }
      if (!turn.isCompleted) {
        _onProgress?.call(_activity ?? '正在生成回复…');
      }
      final events = <ChatEvent>[];
      final seenCursors = <String>{};
      String? cursor;
      var complete = false;
      // 必须翻到本轮 user_message；命中一页就停会截断跨页的回答。
      for (var page = 0; page < 50; page++) {
        final response = await api.groupTimeline(
          turn.groupId,
          limit: 500,
          beforeGlobalSeq: cursor,
        );
        if (!_active(epoch)) return;
        events.addAll(
          response.items.where(
            (event) =>
                event.userId == userId &&
                event.turnId == turn.id &&
                event.groupId == turn.groupId &&
                !event.transient,
          ),
        );
        complete = events.any(
          (event) =>
              event.eventType == EventTypes.userMessage &&
              event.payload?['request_id'] == _expectedRequestId,
        );
        if (complete) break;
        cursor = response.nextCursor;
        if (response.items.isEmpty ||
            cursor == null ||
            cursor.isEmpty ||
            !seenCursors.add(cursor)) {
          break;
        }
      }
      if (!complete) {
        if (!turn.isCompleted) return;
        _fail('无法读取完整回复，请在主窗口查看');
        return;
      }
      if (events.any((event) => event.eventType == EventTypes.error)) {
        _input = null;
        _fail('任务产生错误，请在主窗口查看');
        return;
      }
      final unique = {
        for (final event in events) event.eventId: event,
      }.values.toList()..sort((a, b) => a.seq.compareTo(b.seq));
      if (_tools case final tools?) {
        var changed = false;
        for (final event in unique) {
          if (tools.add(event)) changed = true;
        }
        if (changed) _onSteps?.call(tools.snapshot());
        if (!_active(epoch)) return;
      }
      // 无实时正文时也显示落库的中间段；有增量时不让较旧的轮询覆盖它。
      if (!_liveEvents.any((event) => event.eventType == EventTypes.message) &&
          !turn.isCompleted) {
        _publishPreview(unique);
      }
      if (!_active(epoch) || !turn.isCompleted) return;
      // completed 元数据可能先于末尾事件可见；等 done 落库后再最终交付。
      if (!events.any((event) => event.eventType == EventTypes.done)) return;
      final text = _replyText(unique);
      if (text.trim().isEmpty) {
        _fail('任务已完成，但没有可填入的回答正文');
      } else {
        _finish(text: text);
      }
    } on SpbError {
      retryableFailure = true;
      _consecutiveFailures++;
      _backoff = _retryDelay(_consecutiveFailures);
      if (_active(epoch)) _onProgress?.call(retryStatus);
    } catch (_) {
      // 解析错误不能降级为猜测正文；向用户说明需在主窗口查看。
      if (_active(epoch)) _fail('无法解析回复，请在主窗口查看');
    } finally {
      // 旧请求返回时不能复位新任务的标记或计时器。
      if (_active(epoch)) {
        _checking = false;
        if (!retryableFailure) {
          _consecutiveFailures = 0;
          _backoff = Duration.zero;
        }
        _scheduleCheck(epoch);
      }
    }
  }

  void _fail(String message) => _finish(error: ValidationError(message));

  void _finish({String? text, SpbError? error}) {
    final result = _result;
    _result = null;
    _epoch++;
    _poll?.cancel();
    _deadline?.cancel();
    unawaited(_subscription?.cancel());
    _subscription = null;
    _onProgress = null;
    _tools = null;
    _onSteps = null;
    _onReplyText = null;
    _onTurn = null;
    _previewTimer?.cancel();
    _previewTimer = null;
    _liveEvents.clear();
    _liveIds.clear();
    if (result == null) return;
    if (error != null) {
      result.completeError(error);
    } else {
      result.complete(text!);
    }
  }

  /// 只停止本机等待和自动填充，不撤销已投递的服务端任务。
  void cancel() {
    if (busy) _fail('已停止等待；服务端任务仍可在主窗口查看');
  }

  /// 用户明确开始另一项生成时才更换幂等键。
  void reset() {
    cancel();
    _input = null;
    _clientRequestId = null;
  }

  void dispose() {
    cancel();
    _disposed = true;
  }
}
