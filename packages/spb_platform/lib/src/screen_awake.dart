import 'package:wakelock_plus/wakelock_plus.dart';

/// 保持屏幕常亮的平台能力。
///
/// 免手页需要用户在不触碰屏幕的情况下完成「说 → 等 → 听回复」；系统自动熄屏
/// 会让应用进入后台，随后采集停止、播放暂停。这里只提供**屏幕常亮**，不申请
/// 麦克风/音频后台服务权限，也不持有 CPU partial wake lock。
///
/// 调用方必须成对释放：页面关闭、进入后台或不再需要免手交互时立即关闭，
/// 不能把常亮留给其他页面。
abstract interface class ScreenAwake {
  /// 打开/关闭屏幕常亮；重复调用应幂等。
  Future<void> setEnabled(bool enabled);
}

/// `wakelock_plus` 的真实实现（Android/iOS/macOS/Windows/Linux）。
class WakelockScreenAwake implements ScreenAwake {
  const WakelockScreenAwake();

  @override
  Future<void> setEnabled(bool enabled) => WakelockPlus.toggle(enable: enabled);
}

/// 测试与不支持平台使用的空实现。
class NoopScreenAwake implements ScreenAwake {
  const NoopScreenAwake();

  @override
  Future<void> setEnabled(bool enabled) async {}
}
