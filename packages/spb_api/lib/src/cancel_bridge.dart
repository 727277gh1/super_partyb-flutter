/// 平台取消信号 → Dio [CancelToken] 的桥接。
///
/// 装配层（`apps/*/providers.dart`）用它把「谁该取消」（平台/页面持有的
/// [CancelSignal]）与「怎么取消」（Dio 的 `CancelToken`）接上；平台与功能层
/// 因此都不需要 import dio，分层规则不被破坏。
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:spb_core/spb_core.dart';

/// 把 [signal] 桥接成一个 [CancelToken]。
///
/// - [signal] 为 null 时不创建 token（保持「不传即旧行为」）；
/// - [signal] 已取消时返回一个**已取消**的 token，调用方据此不发请求；
/// - 桥接在 token 取消（含请求正常结束后的释放）时反注册，避免监听器泄漏。
CancelToken? cancelTokenFor(CancelSignal? signal, {String? reason}) {
  if (signal == null) return null;
  final token = CancelToken();
  final text = reason ?? '请求已取消';
  if (signal.isCancelled) {
    token.cancel(text);
    return token;
  }
  void listener(String? signalReason) {
    if (!token.isCancelled) token.cancel(signalReason ?? text);
  }

  signal.addListener(listener);
  unawaited(
    token.whenCancel.then(
      (_) => signal.removeListener(listener),
      onError: (_) {
        signal.removeListener(listener);
      },
    ),
  );
  return token;
}
