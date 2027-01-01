import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

/// 内容的展开 / 收起：尺寸与透明度一起过渡。
///
/// ## 为什么需要它
///
/// 全仓展开/收缩此前有三种做法：`ExpansionTile`（Material 默认 200ms +
/// `Curves.easeIn`，不是仓库令牌）、`AnimatedSize`（各处自己写时长）、
/// `if` / `Visibility` 硬切（个人助手页的「查看对话详情」与编辑器展开）——
/// 同一件事三种节奏；硬切那两处用户只觉得「点了没反应」。
///
/// ## 判据
///
/// - 尺寸走 `SizeTransition`、内容同时走 `FadeTransition`，时长
///   [SpbDuration.normal]（可覆盖）、曲线 [SpbCurves.standard]；收起是反向
///   播同一条曲线；
/// - 完全收起后**卸载** child：不再占布局、不跑内部 Future / 动画（与
///   `Visibility(maintainState: false)` 同语义）；
/// - 减少动效时**不建过渡层**：直接给 child 或 `SizedBox.shrink()`，一帧到位；
/// - `Semantics(expanded:)` 让读屏知道当前展开状态。
class SpbCollapsible extends StatefulWidget {
  const SpbCollapsible({
    required this.expanded,
    required this.child,
    this.duration = SpbDuration.normal,
    this.maintainState = false,
    super.key,
  });

  /// 目标状态；变化时正向 / 反向播过渡。
  final bool expanded;

  /// 展开后显示的内容；完全收起后不挂载。
  final Widget child;

  /// 过渡时长（减少动效时走一帧到位分支，不使用本值）。
  final Duration duration;

  /// 收起后是否保留 child（默认**卸载**）。
  ///
  /// 传 `true` 用于「收起不能丢状态」的表单（如登录页其他登录方式里已填的
  /// 邮箱与错误）：child 仍挂载但被裁到 0 高、`TickerMode` 停掉内部动画。
  final bool maintainState;

  @override
  State<SpbCollapsible> createState() => _SpbCollapsibleState();
}

class _SpbCollapsibleState extends State<SpbCollapsible>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.expanded ? 1 : 0,
  );

  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: SpbCurves.standard,
  );

  /// 减少动效（系统偏好）：在 `didChangeDependencies` 里读，不在
  /// `didUpdateWidget` 里依赖 InheritedWidget。
  bool _reduceMotion = false;

  /// child 是否挂载：完全收起（dismissed）后卸载（`maintainState` 时恒挂载）。
  bool _mounted = false;

  @override
  void initState() {
    super.initState();
    _mounted = widget.expanded;
    _controller.addStatusListener(_onStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = SpbMotion.reduceMotion(context);
    if (_reduceMotion) {
      // 系统要求减少动效：立刻到位，不留中间态。
      final target = widget.expanded ? 1.0 : 0.0;
      if (_controller.value != target) _controller.value = target;
    }
  }

  void _onStatus(AnimationStatus status) {
    final mounted = status != AnimationStatus.dismissed;
    if (mounted != _mounted) setState(() => _mounted = mounted);
  }

  @override
  void didUpdateWidget(SpbCollapsible oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    if (widget.expanded == oldWidget.expanded) return;
    if (_reduceMotion) {
      _controller.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_reduceMotion) {
      return Semantics(
        expanded: widget.expanded,
        child: widget.expanded
            ? widget.child
            : widget.maintainState
            ? Offstage(child: widget.child)
            : const SizedBox.shrink(),
      );
    }
    return Semantics(
      expanded: widget.expanded,
      child: SizeTransition(
        sizeFactor: _curve,
        // 从顶部展开（旧 `axisAlignment: -1` 的等价写法）。
        alignment: const AlignmentDirectional(-1, -1),
        child: FadeTransition(
          opacity: _curve,
          // 收起后内部动画一律停表（`maintainState` 保留的那棵子树也不例外）。
          child: widget.maintainState
              // 保留子树：完全收起后藏进 `Offstage`（不再布局，同 `ExpansionTile`）。
              ? Offstage(
                  offstage: !_mounted,
                  child: TickerMode(
                    enabled: widget.expanded,
                    child: widget.child,
                  ),
                )
              : _mounted
              ? TickerMode(enabled: widget.expanded, child: widget.child)
              : const SizedBox.shrink(),
        ),
      ),
    );
  }
}
