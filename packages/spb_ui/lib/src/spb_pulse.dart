import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'package:spb_design/spb_design.dart';

/// 全进程共享的脉动相位源（0 → 1 线性循环，全周期 [SpbDuration.pulse]）。
///
/// ## 为什么共享，而不是每个组件一个 `AnimationController`
///
/// 循环动画（骨架脉动、三点脉动）若各自持有 controller：
///
/// - **相位不统一**：`ListView` 懒加载、滚出缓存区销毁再建的行从 t=0 重新
///   起步，整片骨架明暗错开，滚动时看起来像噪点闪；
/// - ticker 数量随实例线性增长（一屏骨架十几个），每帧各自 tick 一次。
///
/// 这里只保留**一个** [Ticker] 与一个相位 [ValueNotifier]：所有实例读同一
/// 相位，任何时刻整片同明同暗。引用计数：第一个订阅者启动 ticker，最后一个
/// 退订时停掉并归零——没有订阅者时不产生任何帧。
///
/// 只提供 phase（0 → 1 线性循环）；波形（余弦、错峰）由使用方用 [wave]
/// 与相位偏移决定。
class SpbPulse {
  SpbPulse._();

  static final SpbPulse _instance = SpbPulse._();

  /// 当前相位 0 → 1（线性循环）。
  static ValueListenable<double> get phase => _instance._phase;

  /// 余弦波：0 → 1 → 0，两端速度为 0。
  ///
  /// 线性 `repeat(reverse: true)` 的三角波在折返点速度突变，看起来一顿一顿；
  /// 余弦在两端自然停住。
  static double wave(double phase) => 0.5 - 0.5 * math.cos(2 * math.pi * phase);

  /// 增加一个订阅者；第一个订阅者启动 ticker。
  static void attach() => _instance._attach();

  /// 减少一个订阅者；最后一个退订时停掉 ticker 并把相位归零
  /// （下次出现从 0 起步，不从上一轮的中途相位开始）。
  static void detach() => _instance._detach();

  final ValueNotifier<double> _phase = ValueNotifier<double>(0);

  int _subscribers = 0;
  Ticker? _ticker;
  Duration _elapsedBase = Duration.zero;
  Duration _lastTickElapsed = Duration.zero;

  void _attach() {
    if (_subscribers++ > 0) return;
    _elapsedBase = _elapsedBase + _lastTickElapsed;
    _lastTickElapsed = Duration.zero;
    _ticker ??= Ticker(_onTick);
    _ticker!.start();
  }

  void _detach() {
    if (_subscribers == 0) return;
    if (--_subscribers > 0) return;
    _ticker?.stop();
    _elapsedBase = Duration.zero;
    _lastTickElapsed = Duration.zero;
    _phase.value = 0;
  }

  void _onTick(Duration elapsed) {
    _lastTickElapsed = elapsed;
    final period = SpbDuration.pulse.inMicroseconds;
    final total = (_elapsedBase + elapsed).inMicroseconds;
    _phase.value = (total % period) / period;
  }
}
