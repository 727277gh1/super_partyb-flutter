import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_pulse.dart';

/// 三点脉动指示（「还在生成」）。
///
/// ## 为什么在 reveal 动画之外还要它
///
/// [AssistantMessageBubble] 的正文已经有 `gpt_markdown` 的逐字淡入——但那只
/// 在**有新 token 时**看得见。模型思考、工具调用、网络等待期间正文不动，
/// 逐字淡入也停着，界面上没有任何「还在跑」的信号（用户会以为卡住了）。
/// 三个点的脉动与 token 流无关，是**持续存在**的状态指示。
///
/// ## 判据
///
/// - 常驻循环动画，唯一判据是 `SpbMotion.allowContinuousMotion`（减少动效
///   **或**动效降档时都不跑，另看 `TickerMode` 让后台路由不驱动）：不满足时
///   停掉订阅、三个点静态显示（同为最暗，不留下「一个亮两个暗」的静止
///   图案）——不是全隐藏，那会让「还在生成」这个信息消失；
/// - 相位来自全进程共享的 [SpbPulse]（周期 [SpbDuration.pulse]）：与骨架
///   脉动同一个相位源，同一屏里的循环指示节奏一致，也不会每实例各养一个
///   ticker；
/// - 三点错开 1/3 周期，每个点按余弦脉动 alpha 0.3→1；
/// - 每点尺寸 6dp，行内排布，`Semantics` 给读屏一个 label。
class SpbTypingDots extends StatefulWidget {
  const SpbTypingDots({super.key, this.color, this.semanticLabel = '正在生成'});

  /// 点的颜色；null 用 `onSurfaceVariant`。
  final Color? color;

  final String semanticLabel;

  @override
  State<SpbTypingDots> createState() => _SpbTypingDotsState();
}

/// 单个点的直径。
///
/// 不叫 `size`：`tools/check_icon_size.sh` 把 `size: <数字>` 当成图标尺寸
/// 字面量拦下来，而这不是图标。
const double _dotDiameter = 6;

class _SpbTypingDotsState extends State<SpbTypingDots> {
  bool? _animated;
  bool _subscribed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 常驻循环动画的唯一判据：减少动效/降档时退订共享相位，
    // 不留一个每帧唤醒的 ticker。
    final animated =
        SpbMotion.allowContinuousMotion(context) &&
        TickerMode.valuesOf(context).enabled;
    if (_animated == animated) return;

    _animated = animated;
    if (animated) {
      if (!_subscribed) {
        SpbPulse.attach();
        _subscribed = true;
      }
    } else if (_subscribed) {
      SpbPulse.detach();
      _subscribed = false;
    }
  }

  @override
  void dispose() {
    if (_subscribed) {
      SpbPulse.detach();
      _subscribed = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color =
        widget.color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    final animated = _animated == true;
    return Semantics(
      label: widget.semanticLabel,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: EdgeInsets.only(right: i < 2 ? SpbSpacing.xs : 0),
              child: AnimatedBuilder(
                animation: SpbPulse.phase,
                builder: (context, _) {
                  // 余弦脉动：0.3（最暗）→ 1（最亮）→ 0.3，三点错开 1/3 周期。
                  final wave = animated
                      ? SpbPulse.wave((SpbPulse.phase.value + i / 3) % 1.0)
                      : 0.0;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.3 + 0.7 * wave),
                      shape: BoxShape.circle,
                    ),
                    child: const SizedBox(
                      width: _dotDiameter,
                      height: _dotDiameter,
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
