import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

import 'spb_sidebar.dart';

/// 移动壳：手势开启的抽屉式导航（左缘滑入）。
///
/// ## 为什么是抽屉而不是底部标签栏
///
/// 移动端的入口有十来个（对话 / 待确认 / 我的轮次 / 工作概览 / 工作台 / 习惯 /
/// 记忆 / 用户孪生 / 个人助手 / 设置），底部标签栏放不下，而首页本身是一条很长
/// 的对话流——底部标签会长期占掉拇指区。原生做法是抽屉：iOS 的
/// `UISplitViewController` compact 态、Android 的 `NavigationDrawer` 都是
/// 「从边缘滑出的一列目的地」。
///
/// ## 抽屉内容复用桌面侧栏
///
/// 目的地列表与桌面 `SpbSidebar` 是同一份数据（同一个 `SpbSidebarDestination`
/// 列表）：两端只是**外壳语法**不同（桌面常驻一列、移动抽屉），入口与选中态
/// 的语义必须一致，否则「桌面有、手机没有」会变成长期漂移。
///
/// ## 手势为什么用 `Listener` 而不是 `GestureDetector`
///
/// 左缘 20dp 的命中条若用 `GestureDetector` 盖在内容上，会把这一条里的**点按**
/// 一起吞掉（`Stack` 命中即止）——AppBar 返回键正好在左缘，用户会点不动它。
/// `Listener` 不参与手势竞技场、也不拦命中：点按照常落到下面的按钮上，只有
/// 「从边缘开始的水平位移」才被我们当作开抽屉。
///
/// 同一套逻辑也处理**关抽屉**：抽屉打开时从抽屉面板上向左拖即可跟手关掉
/// （抽屉里的 `ListView` 只吃纵向滚动，横向位移本来也没人消费）。
///
/// ## 左缘归谁：系统返回手势优先
///
/// 左缘手势**不是**随时都能开抽屉的。两处会抢这条边，抢输的结果是用户以为
/// 「滑一下能开菜单」，实际发生的是**返回 / 退出**：
///
/// 1. **Android 手势导航**：左缘那条带（`MediaQuery.systemGestureInsets.left`）
///    的触摸**根本到不了 Flutter**——系统把它当成返回（根路由上就是退出
///    应用）。故 `systemGestureInsets.left > 0` 时不认这条手势，入口是汉堡
///    按钮（Material 的做法：`NavigationDrawer` 由导航图标打开）。
/// 2. **壳内有可返回的推入页**：iOS 的左缘是 Cupertino 的交互式返回，滑出来
///    本来就该是「回上一页」。故 `childCanPop` 为真时也不认——由调用方把
///    壳内导航栈深度（[SpbShellStackObserver.canPop]）传进来。
///
/// 只有「左缘没人要」（根页、且系统没有返回手势占用）时才用它开抽屉。
///
/// ## 关闭时为什么不保留子树
///
/// 抽屉里只有导航项（无状态、无请求）。关掉就卸载，既不留语义节点（读屏与
/// `find.text` 不该看见一个「不可见的设置入口」），也不用为它维护滚动位置。
class SpbMobileShell extends StatefulWidget {
  const SpbMobileShell({
    required this.child,
    required this.destinations,
    required this.selectedId,
    required this.onSelected,
    this.width = 288,
    this.edgeDragWidth = 20,
    this.childCanPop,
    this.header,
    this.footer,
    super.key,
  });

  /// 当前页面。
  final Widget child;

  final List<SpbSidebarDestination> destinations;
  final String selectedId;
  final ValueChanged<String> onSelected;

  /// 抽屉面板宽度。
  final double width;

  /// 左缘可触发手势的宽度。
  final double edgeDragWidth;

  /// 壳内当前路由是否能返回（导航栈深度 > 1，见 [SpbShellStackObserver]）。
  ///
  /// 为真时左缘属于平台的返回手势（iOS 边缘返回），不再用它开抽屉——否则
  /// 一次滑动会同时「开抽屉」与「退一页」，用户看到的是莫名其妙的退出。
  ///
  /// **是取值函数而不是 bool**：这个值在**内层 Navigator 构建时**才更新
  /// （push 发生在 Navigator 的 build 里），而壳的 build 早于它——把 bool 传
  /// 进来会永远慢一拍（刚推入的那一页仍被当成根页）。手势按下那一刻取才是
  /// 准确的；也顺带避免「build 期间通知重建」。
  final bool Function()? childCanPop;

  final Widget? header;
  final Widget? footer;

  @override
  State<SpbMobileShell> createState() => _SpbMobileShellState();
}

class _SpbMobileShellState extends State<SpbMobileShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SpbDuration.normal,
  );

  /// 正在跟手拖拽的指针（null = 没有拖拽）。
  int? _pointer;
  double _dragStartX = 0;
  double _dragOrigin = 0;

  /// 最近一次移动的位移与时刻（估速度用：`PointerMoveEvent.velocity` 只有
  /// 触屏平台会填，鼠标/测试里是 null）。
  double _lastDx = 0;
  Duration _lastAt = Duration.zero;

  /// 系统返回手势是否占着左缘（`build` 里读一次 `systemGestureInsets`）。
  bool _systemOwnsEdge = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _openDrawer() {
    _controller.animateTo(1, curve: SpbCurves.standard);
  }

  void _closeDrawer() {
    _controller.animateBack(0, curve: SpbCurves.standard);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
    final x = event.localPosition.dx;
    final value = _controller.value;
    // 关闭态：只认左缘起手（且那条边得归我们，见类文档「左缘归谁」）；
    // 打开态：只认落在抽屉面板上的起手。
    final edgeOpenAllowed =
        !_systemOwnsEdge && !(widget.childCanPop?.call() ?? false);
    final fromEdge = value == 0 && edgeOpenAllowed && x <= widget.edgeDragWidth;
    final fromPanel = value > 0 && x <= widget.width;
    if (!fromEdge && !fromPanel) return;
    _pointer = event.pointer;
    _dragStartX = x;
    _dragOrigin = value;
    _lastDx = 0;
    _lastAt = event.timeStamp;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    _lastDx = event.localPosition.dx - _dragStartX;
    _lastAt = event.timeStamp;
    final next = (_dragOrigin + _lastDx / widget.width).clamp(0.0, 1.0);
    _controller.value = next;
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    // 甩一下也认：只拖了 20% 但收手够快，就按方向走。
    final elapsedMs = (event.timeStamp - _lastAt).inMilliseconds;
    final speed = elapsedMs <= 0
        ? 0.0
        : _lastDx / widget.width / (elapsedMs / 1000);
    final open = speed.abs() > 1.2 ? speed > 0 : _controller.value >= 0.4;
    if (open) {
      _openDrawer();
    } else {
      _closeDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    // 左缘归谁：系统返回手势（Android 手势导航）或壳内可返回的推入页
    // （iOS 边缘返回）。两者都让出去——用户在那条边上滑出来的是「返回」。
    _systemOwnsEdge = MediaQuery.systemGestureInsetsOf(context).left > 0;
    return SpbDrawerScope(
      openDrawer: _openDrawer,
      closeDrawer: _closeDrawer,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final value = _controller.value;
          return PopScope(
            canPop: value == 0,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && _controller.value > 0) _closeDrawer();
            },
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerEnd,
              onPointerCancel: _onPointerEnd,
              child: Stack(
                children: [
                  widget.child,
                  if (value > 0) ...[
                    Positioned.fill(
                      child: GestureDetector(
                        key: const ValueKey('mobile-shell-scrim'),
                        behavior: HitTestBehavior.opaque,
                        onTap: _closeDrawer,
                        child: ColoredBox(
                          color: Theme.of(context).colorScheme.scrim
                              .withValues(alpha: 0.32 * value),
                        ),
                      ),
                    ),
                    Positioned(
                      left: -widget.width * (1 - value),
                      top: 0,
                      bottom: 0,
                      width: widget.width,
                      child: _DrawerPanel(
                        width: widget.width,
                        destinations: widget.destinations,
                        selectedId: widget.selectedId,
                        onSelected: (id) {
                          _closeDrawer();
                          widget.onSelected(id);
                        },
                        header: widget.header,
                        footer: widget.footer,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DrawerPanel extends StatelessWidget {
  const _DrawerPanel({
    required this.width,
    required this.destinations,
    required this.selectedId,
    required this.onSelected,
    required this.header,
    required this.footer,
  });

  final double width;
  final List<SpbSidebarDestination> destinations;
  final String selectedId;
  final ValueChanged<String> onSelected;
  final Widget? header;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 面板底色铺满到屏幕顶底（状态栏 / 手势条下面也是抽屉的底色），
    // 内容用安全区缩进——否则第一项会压在系统状态栏下面。
    final safe = MediaQuery.paddingOf(context);
    return DecoratedBox(
      key: const ValueKey('mobile-shell-drawer'),
      decoration: BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.24),
            blurRadius: SpbSpacing.lg,
            offset: const Offset(2, 0),
          ),
        ],
      ),
      child: SpbSidebar(
        destinations: destinations,
        selectedId: selectedId,
        onSelected: onSelected,
        width: width,
        header: header,
        footer: footer,
        contentPadding: EdgeInsets.only(top: safe.top, bottom: safe.bottom),
        rowMinHeight: 48,
      ),
    );
  }
}

/// 把抽屉的开关能力交给子树（AppBar 的汉堡按钮读它）。
///
/// 没有壳时（单测直接 pump 页面、或桌面端）[maybeOf] 返回 null，
/// [SpbDrawerButton] 于是不渲染——页面不需要知道自己在不在壳里。
class SpbDrawerScope extends InheritedWidget {
  const SpbDrawerScope({
    required this.openDrawer,
    required this.closeDrawer,
    required super.child,
    super.key,
  });

  final VoidCallback openDrawer;
  final VoidCallback closeDrawer;

  static SpbDrawerScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SpbDrawerScope>();

  @override
  bool updateShouldNotify(SpbDrawerScope oldWidget) =>
      openDrawer != oldWidget.openDrawer ||
      closeDrawer != oldWidget.closeDrawer;
}

/// AppBar 的抽屉按钮（汉堡）：打开最近的 [SpbMobileShell] 抽屉。
///
/// 没有壳祖先时返回 `SizedBox.shrink()`（不占位、不显示一个点了没反应的按钮）。
class SpbDrawerButton extends StatelessWidget {
  const SpbDrawerButton({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = SpbDrawerScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    return IconButton(
      key: const ValueKey('mobile-drawer-button'),
      tooltip: '打开导航',
      icon: const Icon(Icons.menu),
      onPressed: scope.openDrawer,
    );
  }
}

/// 追踪壳内导航栈深度：壳要知道「当前页能不能返回」才能决定左缘归谁。
///
/// 挂在 go_router 的 `ShellRoute(observers: [...])` 上——壳内那个 Navigator 的
/// 路由进出都会回调到这里。壳自身在 Navigator **之外**（`ShellRoute` 的
/// builder 拿到的 `child` 才是那个 Navigator），所以 `ModalRoute.of(context)`
/// 问不到壳内的栈，只能这样旁路观测。
///
/// 只暴露**普通 bool** 而不是 `ValueNotifier`：这个值只被手势按下那一刻读一次
/// （见 [SpbMobileShell.childCanPop]），没有任何人要重建。
class SpbShellStackObserver extends NavigatorObserver {
  int _depth = 0;

  /// 壳内当前路由是否能返回（栈深 > 1）。
  bool get canPop => _depth > 1;

  void _sync(int depth) => _depth = depth < 0 ? 0 : depth;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(_depth + 1);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(_depth - 1);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(_depth - 1);

  // didReplace 不改变栈深（换的是同一层）。
}
