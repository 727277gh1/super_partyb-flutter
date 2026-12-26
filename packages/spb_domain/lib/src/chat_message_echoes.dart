import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

/// 管理当前时间线上的本地回显。请求在飞时用本地 ID 定位，群忙排队后
/// 用 inbox_message_id 对齐，最后交给归约器按 turnId 与权威帧合并。
class ChatMessageEchoes {
  ChatMessageEchoes({
    required this.userId,
    required List<ChatEvent> buffer,
    required this.onChanged,
  }) : _buffer = buffer;

  final String userId;
  final List<ChatEvent> _buffer;
  final void Function() onChanged;
  final _deferred = <String, _DeferredEcho>{};
  int _echoSeq = 0;
  bool _disposed = false;
  String _lastSentTurnId = '';
  String get lastSentTurnId => _lastSentTurnId;
  Duration settleTimeout = const Duration(minutes: 10);
  Duration absorbWindow = const Duration(hours: 6);

  String inject({
    required String input,
    required String groupId,
    String? turnId,
    String? agentId,
    DateTime? createdAt,
    bool pending = false,
  }) {
    final now = createdAt ?? DateTime.now().toUtc();
    // 同一微秒内可能有多次回显，序号在切组时也不能复用。
    final id = 'local-${now.microsecondsSinceEpoch}-${_echoSeq++}';
    if (_disposed) return id;
    _buffer.add(
      ChatEvent(
        eventId: id,
        userId: userId,
        groupId: groupId,
        turnId: turnId ?? '',
        eventType: EventTypes.userMessage,
        seq: 0,
        source: 'client',
        createdAt: now,
        payload: {
          'input': input,
          if (agentId != null) 'agent_id': agentId,
          if (pending) 'pending': true,
        },
        transient: true,
      ),
    );
    if (turnId != null && turnId.isNotEmpty) _lastSentTurnId = turnId;
    onChanged();
    return id;
  }

  void accepted(String echoId, SendMessageResult result) {
    if (_disposed) return;
    if (!result.deferred) {
      _settleLocalEcho(echoId, result.groupId, result.turnId);
      return;
    }
    // 切组、重新聚焦或裁剪后原气泡已消失，迟到的响应不能再注册计时器。
    if (!_buffer.any((e) => e.eventId == echoId)) return;
    final inboxId = result.inboxMessageId;
    if (inboxId == null || inboxId.isEmpty) {
      SpbLog.warn('deferred 响应缺少 inbox_message_id，按普通响应落地');
      _settleLocalEcho(echoId, result.groupId, '');
      return;
    }
    _trackDeferredEcho(echoId, result.groupId, inboxId);
  }

  void _trackDeferredEcho(String echoId, String groupId, String inboxId) {
    final previous = _deferred[inboxId];
    if (previous != null) {
      // 幂等重试仍是同一条排队消息。保留原位置和期限；原回显被裁剪后才换用新回显。
      if (_buffer.any((event) => event.eventId == previous.echoId)) {
        if (echoId != previous.echoId) remove(echoId);
        return;
      }
      _deferred.remove(inboxId);
      previous.cancel();
    }
    // SSE 可能先于 HTTP 响应到达。只在登记时查找已有权威帧，无需额外缓存。
    for (final event in _buffer.reversed) {
      if (event.eventType == EventTypes.userMessage &&
          event.payload?['inbox_message_id'] == inboxId &&
          _matches(event, groupId)) {
        _settleLocalEcho(echoId, groupId, event.turnId);
        return;
      }
    }
    _deferred[inboxId] = _DeferredEcho(
      echoId: echoId,
      groupId: groupId,
      // 先关「发送中」，保留登记供迟到的续跑消息对齐。
      settle: Timer(settleTimeout, () => _settleLocalEcho(echoId, groupId, '')),
      expire: Timer(absorbWindow, () => _deferred.remove(inboxId)?.cancel()),
    );
  }

  static bool _matches(ChatEvent event, String groupId) =>
      event.turnId.isNotEmpty &&
      (event.groupId.isEmpty || groupId.isEmpty || event.groupId == groupId);

  void absorb(ChatEvent event) {
    if (_deferred.isEmpty || event.eventType != EventTypes.userMessage) return;
    final inboxId = event.payload?['inbox_message_id'];
    if (inboxId is! String) return;
    final echo = _deferred[inboxId];
    if (echo == null || !_matches(event, echo.groupId)) return;
    _deferred.remove(inboxId);
    echo.cancel();
    _settleLocalEcho(
      echo.echoId,
      event.groupId.isEmpty ? echo.groupId : event.groupId,
      event.turnId,
    );
  }

  /// 反馈类响应不建 turn，也要清掉 pending。原气泡已移除时不能重新插入。
  void _settleLocalEcho(String echoId, String groupId, String turnId) {
    final index = _buffer.indexWhere((e) => e.eventId == echoId);
    if (index < 0) return;
    final original = _buffer[index];
    _buffer[index] = ChatEvent(
      eventId: echoId,
      userId: original.userId,
      groupId: groupId,
      turnId: turnId,
      eventType: EventTypes.userMessage,
      seq: 0,
      source: 'client',
      createdAt: original.createdAt,
      payload: {...?original.payload}..remove('pending'),
      transient: true,
    );
    if (turnId.isNotEmpty) _lastSentTurnId = turnId;
    onChanged();
  }

  void remove(String echoId) {
    if (_disposed) return;
    final before = _buffer.length;
    _buffer.removeWhere((e) => e.eventId == echoId);
    if (_buffer.length != before) onChanged();
  }

  void reset() {
    for (final echo in _deferred.values) {
      echo.cancel();
    }
    _deferred.clear();
    _lastSentTurnId = '';
  }

  void dispose() {
    _disposed = true;
    reset();
  }
}

class _DeferredEcho {
  _DeferredEcho({
    required this.echoId,
    required this.groupId,
    required this.settle,
    required this.expire,
  });

  final String echoId;
  final String groupId;
  final Timer settle;
  final Timer expire;

  void cancel() {
    settle.cancel();
    expire.cancel();
  }
}
