import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 内容切换的进入过渡：`index` 变化时让**新内容**沿横轴轻滑入 + 淡入。
///
/// ## 为什么是「只做进入」而不是双页 crossfade
///
/// 真正的 fade-through 需要先让旧内容淡出（约 150ms）再让新内容淡入，用户
/// 点一下 tab 要等 300ms 才看到内容；桌面端鼠标操作频繁，这个延迟比动画本身
/// 更明显。这里旧内容在切换的同一帧被替换，新内容立刻开始淡入 + 微位移
/// （150ms）——内容可见时间不变，但避免了「硬切」的闪现感。
///
/// ## 为什么不重建子树
///
/// 调用方通常把 `IndexedStack` / 保留状态的列表放在 [child] 里（侧边栏 tab
/// 要保留展开的目录树、设置页要保留草稿）。本组件只包一层合成层的
/// `FadeTransition` / `SlideTransition`，**不**用 `AnimatedSwitcher` 换 key：
/// 子树 Element / State 原样保留，滚动位置与输入内容不丢。
///
/// ## 档位与减少动效
///
/// | 条件 | 表现 |
/// |---|---|
/// | 系统「减少动效」 | 原样返回 child（不包任何层，一帧到位） |
/// | 远端降档（[SpbMotionTier.reduced]） | 只淡入（不做横向位移） |
/// | 本机全量档 | 淡入 + 横向 3% 位移（合成层，不触发布局） |
///
/// 首次挂载**不**播动画（控制器初值 1）：首屏不该再淡入一次。
class SpbSharedAxisSwitch extends StatefulWidget {
  const SpbSharedAxisSwitch({
    required this.index,
    required this.child,
    super.key,
  });

  /// 当前内容的下标。变化即重播进入过渡。
  final int index;

  final Widget child;

  @override
  State<SpbSharedAxisSwitch> createState() => _SpbSharedAxisSwitchState();
}

class _SpbSharedAxisSwitchState extends State<SpbSharedAxisSwitch>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SpbDuration.fast,
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 动画途中系统切到「减少动效」：立刻收敛，别让过渡跑完。
    if (SpbMotion.reduceMotion(context) && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant SpbSharedAxisSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) return;
    if (SpbMotion.reduceMotion(context)) {
      _controller.stop();
      _controller.value = 1;
      return;
    }
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (SpbMotion.reduceMotion(context)) return widget.child;

    final curved = CurvedAnimation(
      parent: _controller,
      curve: SpbCurves.standard,
    );
    final faded = FadeTransition(opacity: curved, child: widget.child);
    if (!SpbMotion.allowExpressiveMotion(context)) return faded;

    return SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(0.03, 0),
        end: Offset.zero,
      ).animate(curved),
      child: faded,
    );
  }
}
