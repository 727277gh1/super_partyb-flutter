import 'dart:async';

import 'package:spb_api/spb_api.dart';

/// 订阅用户级 SSE。连接本身归 provider 所有，这里只管理本控制器的订阅。
class ChatStreamConnection {
  ChatStreamConnection({
    required SseClient client,
    required this.userId,
    required this.onFrame,
    required this.onError,
    required this.onConnected,
    required this.onHistoryReady,
    required this.initialCursor,
  }) : _sse = client;

  final SseClient _sse;
  final String userId;
  final void Function(SseFrame) onFrame;
  final void Function(Object) onError;
  final void Function() onConnected;
  final void Function() onHistoryReady;
  final String? Function() initialCursor;

  final _states = StreamController<SseState>.broadcast();
  StreamSubscription<SseFrame>? _frameSub;
  StreamSubscription<SseState>? _stateSub;
  bool _disposed = false;
  bool _connectRequested = false;
  Object? _pendingFocus;
  // 列表页等的是用户级连接，不能绑到某一次对话回填。
  Completer<void>? _connectionWaiter;

  bool get isConnected => _frameSub != null;
  Stream<SseState> get states => _states.stream;
  SseState get state => _sse.state;
  String? get lastEventId => _sse.lastEventId;
  void recordEventId(String id) => _sse.recordEventId(id);

  /// 切组复用连接。若首次建连还在等旧对话的历史，改由新对话的首屏给出游标。
  Future<void> focus(Future<void>? history, {required bool connect}) {
    if (_disposed) return Future.value();
    if (connect) _connectRequested = true;
    if (history == null) return _ready();
    final focus = Object();
    _pendingFocus = focus;
    return _prepare(history, focus);
  }

  Future<void> _prepare(Future<void> history, Object focus) async {
    try {
      await history;
    } catch (error, stack) {
      if (focus == _pendingFocus) {
        _pendingFocus = null;
        _connectRequested = false;
        _connectionWaiter?.completeError(error, stack);
        _connectionWaiter = null;
      }
      rethrow;
    }
    if (focus == _pendingFocus) await _ready();
  }

  Future<void> ensureConnected() {
    if (_disposed || isConnected) return Future.value();
    if (_pendingFocus != null) {
      _connectRequested = true;
      return (_connectionWaiter ??= Completer<void>()).future;
    }
    return _connect();
  }

  Future<void> _ready() {
    _pendingFocus = null;
    final waiter = _connectionWaiter;
    _connectionWaiter = null;
    final result = _publishAndConnect();
    waiter?.complete(result);
    return result;
  }

  Future<void> _publishAndConnect() async {
    // 先发布历史，网络建连失败也能看到已加载的内容。
    onHistoryReady();
    if (_connectRequested) {
      _connectRequested = false;
      await _connect();
    }
  }

  Future<void> _connect() {
    _frameSub ??= _sse.frames.listen(onFrame, onError: onError);
    _stateSub ??= _sse.states.listen((state) {
      if (_disposed) return;
      _states.add(state);
      if (state == SseState.connected) onConnected();
    });
    return _sse.connect(
      path: '/users/$userId/chat/stream',
      initialCursor: initialCursor(),
    );
  }

  Future<void> reconnect() => _disposed ? Future.value() : _sse.resume();

  Future<bool> recoverIfStalled(Duration threshold, {DateTime? now}) async {
    if (_disposed || !isConnected) return false;
    final stalled = switch (state) {
      SseState.connecting || SseState.reconnecting => false,
      SseState.failed || SseState.idle => true,
      SseState.connected => _sse.isSilentFor(threshold, now: now),
    };
    if (!stalled) return false;
    await reconnect();
    return true;
  }

  Future<void> dispose() async {
    _disposed = true;
    _pendingFocus = null;
    _connectionWaiter?.complete();
    _connectionWaiter = null;
    await Future.wait([
      if (_frameSub != null) _frameSub!.cancel(),
      if (_stateSub != null) _stateSub!.cancel(),
      _states.close(),
    ]);
  }
}
