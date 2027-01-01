import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:spb_design/spb_design.dart';

/// 触感反馈的**唯一入口**。
///
/// ## 为什么不让各页面直接调 `HapticFeedback`
///
/// 1. **桌面端没有震动马达**：直接调 `HapticFeedback.lightImpact()` 在
///    Windows/macOS/Linux 上是白调（平台通道收到后无事可做），但每个调用点
///    都得自己记得判断平台——漏一处就有「有时震有时不震」的观感。
/// 2. **判据必须是主题而不是 `dart:io`**：见 [SpbTheme.isDesktopPlatform]，
///    平台由装配层注入（`SpbTheme.lightFor(TargetPlatform.linux)` 可测），
///    而 `flutter test` 里 `defaultTargetPlatform` 恒为 android。
/// 3. **测试要能断言**（[debugSink]）：真调平台通道的测试只能查通道消息，
///    而这里要断的是**语义**（某动作触发了哪一种触感）。
///
/// ## 强度语义（与既有 `quick_capture` 的用法对齐）
///
/// | 方法 | 场景 |
/// |---|---|
/// | [selectionClick] | 轻量选择（开关拨动、页签/筛选项切换） |
/// | [lightImpact] | 普通动作落地（发送消息、确认卡的「确认」） |
/// | [mediumImpact] | 不可逆动作落地（删除/归档确认后） |
abstract final class SpbHaptics {
  /// 测试替身：非 null 时**不**调平台通道，只把类型报给 sink。
  ///
  /// 测试里 `addTearDown(() => SpbHaptics.debugSink = null)`。
  @visibleForTesting
  static void Function(SpbHapticKind kind)? debugSink;

  /// 轻量选择（开关拨动、选项切换）。
  static void selectionClick(BuildContext context) =>
      _fire(context, SpbHapticKind.selectionClick);

  /// 普通动作落地（发送、确认）。
  static void lightImpact(BuildContext context) =>
      _fire(context, SpbHapticKind.lightImpact);

  /// 不可逆动作落地（删除/归档确认后）。
  static void mediumImpact(BuildContext context) =>
      _fire(context, SpbHapticKind.mediumImpact);

  static void _fire(BuildContext context, SpbHapticKind kind) {
    // 桌面端直接返回：没有马达，也不该让调用点各自判平台。
    if (SpbTheme.isDesktopPlatform(context)) return;
    final sink = debugSink;
    if (sink != null) {
      sink(kind);
      return;
    }
    switch (kind) {
      case SpbHapticKind.selectionClick:
        unawaited(HapticFeedback.selectionClick());
      case SpbHapticKind.lightImpact:
        unawaited(HapticFeedback.lightImpact());
      case SpbHapticKind.mediumImpact:
        unawaited(HapticFeedback.mediumImpact());
    }
  }
}

/// [SpbHaptics] 的触感强度档（测试断言用）。
enum SpbHapticKind { selectionClick, lightImpact, mediumImpact }
