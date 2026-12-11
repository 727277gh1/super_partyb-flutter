/// 一次在途语音请求的取消信号（纯 Dart，不依赖 Dio / Flutter）。
///
/// ## 为什么需要它
///
/// 「谁可以取消」与「怎么取消」必须分开：
/// - `spb_platform`（采集控制器）和 `spb_features`（输入页）知道**什么时候**该
///   取消（用户停止、切后台、切账号、离页、设备抢占、开始下一句）；
/// - 只有装配层（apps）知道**怎么**取消具体传输（Dio `CancelToken`）。
///
/// 若让平台/功能层直接持有 Dio 类型，分层规则立刻被破坏（纯 Dart 包不再能无
/// 头单测）。所以这里只提供最小的「取消信号」，由装配层桥接到真实请求。
///
/// ## 语义约定
///
/// - 取消是**单向且幂等**的：重复 `cancel()` 不重复通知，不改写首个原因；
/// - 已取消后注册的监听器**立即**被同步调用一次，避免竞态漏掉取消；
/// - 监听器抛出的异常不会被吞掉（调用方自己决定处理方式），但一个监听器的
///   异常不应阻止后面的监听器——这里逐个调用并保留首个异常抛出。
library;

import 'dart:async';

/// 在途请求的取消信号。
class CancelSignal {
  CancelSignal();

  bool _cancelled = false;
  String? _reason;
  final _listeners = <void Function(String? reason)>[];
  final _completer = Completer<void>();

  /// 是否已取消。
  bool get isCancelled => _cancelled;

  /// 首个取消原因（仅用于提示/诊断，可含用户可见文案）。
  String? get reason => _reason;

  /// 取消后完成；未取消时永不完成（不要 await 它来等待结果）。
  Future<void> get whenCancel => _completer.future;

  /// 注册取消回调；已取消时立即同步调用一次。
  void addListener(void Function(String? reason) listener) {
    if (_cancelled) {
      listener(_reason);
      return;
    }
    _listeners.add(listener);
  }

  /// 反注册（请求正常结束后调用，避免监听器泄漏）。
  void removeListener(void Function(String? reason) listener) {
    _listeners.remove(listener);
  }

  /// 取消：幂等，只通知一次。
  void cancel([String? reason]) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    final listeners = List.of(_listeners);
    _listeners.clear();
    Object? firstError;
    StackTrace? firstStack;
    for (final listener in listeners) {
      try {
        listener(reason);
      } on Object catch (error, stack) {
        // 不让一个监听器失败挡住其它监听器，但也不静默：收集后重抛首个异常。
        firstError ??= error;
        firstStack ??= stack;
      }
    }
    if (!_completer.isCompleted) _completer.complete();
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }
}
