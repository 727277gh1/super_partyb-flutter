import 'package:flutter/widgets.dart';

/// 应用是否仍可见。inactive 可能是权限弹窗，也可能是回前台的中间态：
/// 保留上次资格，只有 resumed 才能恢复，hidden/paused/detached 立即收回。
class AppForegroundState with WidgetsBindingObserver {
  AppForegroundState() {
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground =
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached;
    WidgetsBinding.instance.addObserver(this);
  }

  late bool _foreground;
  bool get isForeground => _foreground;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _foreground = true;
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _foreground = false;
      case AppLifecycleState.inactive:
        break;
    }
  }

  void dispose() => WidgetsBinding.instance.removeObserver(this);
}
