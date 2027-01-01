import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import 'spb_shimmer.dart';

/// A fixed-size loading placeholder for content with a known layout.
///
/// The caller supplies the dimensions so the placeholder reserves the same
/// space as the real content. The visual is excluded from the semantics tree;
/// loading regions should provide one meaningful busy announcement around a
/// group of placeholders instead of making every block speak — [SpbSkeletonList]
/// does that by default, standalone blocks rely on the caller.
///
/// 默认圆角是 [SpbRadius.xsAll]（4）：占位条高度只有 12/16，8 的圆角会被
/// 压成胶囊形，与真实文本行的矩形不符（webapp 的骨架条也用 `rounded` = 4）。
/// 卡片形占位（大块、真卡片）显式传 `SpbRadius.cardAll`。
class SpbSkeleton extends StatelessWidget {
  const SpbSkeleton({
    required this.width,
    required this.height,
    this.borderRadius = SpbRadius.xsAll,
    super.key,
  });

  final double width;
  final double height;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 骨架条不能用两个 `surfaceContainer*` 角色互 lerp：卡片/分组的底色
    // **就是** `surfaceContainerLow`，t=0 时条线与底色完全相同（实测对比度
    // 1.00）——脉动变成「条线冒出来又消失」；亮色整页下两端也只有
    // 1.03~1.07，几乎看不出在动。改用 `onSurface` 的低 alpha 叠层：亮/暗、
    // 页面/卡片/弹层上两端都有可见差（1.10~1.44），与 webapp 的
    // `animate-pulse`（固定色相、只脉动强度）同一取向。
    final onSurface = scheme.onSurface;
    final baseColor = onSurface.withValues(alpha: 0.05);
    final highlightColor = onSurface.withValues(alpha: 0.12);

    return ExcludeSemantics(
      child: SpbShimmer(
        builder: (context, t) => SizedBox(
          width: width,
          height: height,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color.lerp(baseColor, highlightColor, t)!,
              borderRadius: borderRadius,
            ),
          ),
        ),
      ),
    );
  }
}

/// 列表形状的首屏骨架占位：`itemCount` 条等高行，每行「标题 + 副标题」两条线。
///
/// ## 为什么要有它
///
/// 的判据是「**已知布局**的初始内容加载用 `SpbSkeleton`」，但每个列表页
/// 各写一遍行内布局（行高、两条线的比例、内边距）既重复又容易漂移——
/// 搜索结果、待确认列表、habit 列表、twin 的各个 tab 都是同一形状。
///
/// 每行高度默认取当前平台两行 `SpbListRow` 的实测行高（[defaultItemHeight]），
/// 这样内容回来时不会整页跳动；真实行不是两行列表行时由调用方显式传入。
/// 减少动效时 `SpbSkeleton` 自身退化为静态表面，调用方不需要分支。
///
/// 语义同样整块排除：加载区应在外层给一个忙碌播报，而不是让每一行都说话。
class SpbSkeletonList extends StatelessWidget {
  const SpbSkeletonList({
    this.itemCount = 6,
    this.itemHeight,
    this.padding = SpbSpacing.pagePadding,
    this.semanticsLabel = '正在加载',
    super.key,
  });

  /// 占位行数；应大致覆盖一屏可见条目。
  final int itemCount;

  /// 每行的固定高度（含上下留白）。
  ///
  /// 为 null 时取**当前平台两行 `SpbListRow` 的实测行高**（见
  /// [defaultItemHeight]）——骨架的用途就是「内容回来时页面不跳」，行高
  /// 猜错会让列表在替换瞬间整体位移。真实行不是两行列表行（自定义卡片行、
  /// 表单块、零 padding 的 `ListTile`）时再显式传入。
  final double? itemHeight;

  /// 两行 `SpbListRow`（title + subtitle）在当前平台的行高：桌面 58、移动 72。
  ///
  /// 这两个数不是拍的：`SpbListRow` 的高度由 `ListTile` 的主题规则算出
  /// （桌面 `visualDensity.compact` + `minTileHeight: 44`，移动端 M3 默认），
  /// 由 `spb_loading_motion_test.dart` 的对照用例锁定；主题改动导致它们
  /// 漂移时会立刻失败。
  static double defaultItemHeight(BuildContext context) =>
      SpbTheme.isDesktopPlatform(context) ? 58 : 72;

  final EdgeInsetsGeometry padding;

  /// 整块骨架的忙碌播报文案（`Semantics(container, liveRegion)`）。
  ///
  /// 骨架自身整块 `ExcludeSemantics`，读屏用户靠这一个节点知道「在加载」；
  /// 默认「正在加载」，调用点有更具体的说法（如「正在读取工作概览」）时可换。
  final String semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final rowHeight = itemHeight ?? defaultItemHeight(context);
    final rows = <Widget>[
      for (var i = 0; i < itemCount; i++)
        SizedBox(
          key: ValueKey('spb-skeleton-row-$i'),
          width: double.infinity,
          height: rowHeight,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              // 宽度按 index 微调：等宽的一叠占位条看起来像表格而不是列表。
              final titleWidth = width * (0.42 + (i % 3) * 0.08);
              final detailWidth = width * (0.62 - (i % 2) * 0.08);
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SpbSkeleton(width: titleWidth, height: 16),
                  const SizedBox(height: SpbSpacing.sm),
                  SpbSkeleton(width: detailWidth, height: 12),
                ],
              );
            },
          ),
        ),
    ];

    // 整片骨架一个重绘边界：脉动每帧只重绘这一块，不连带页面其余部分。
    return Semantics(
      container: true,
      liveRegion: true,
      label: semanticsLabel,
      child: RepaintBoundary(
        child: ExcludeSemantics(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 高度有界（整页 / tab 主体）：用 ListView，占位多于一屏时可滚。
              if (constraints.hasBoundedHeight) {
                return ListView(padding: padding, children: rows);
              }
              // 高度无界（卡片内、已有 `ListView` 的 item 内）：**不能再套一层
              // viewport**——`ListView` 在无界高度下直接断言失败（实测过：设置页
              // 偏好卡整块掉进「Vertical viewport was given unbounded height」）。
              // 改用 Column 自然撑开。
              //
              // `crossAxisAlignment: stretch` 是必须的：Column 默认 center 会给
              // 每行松约束，行内骨架按「最长那条线」收缩后居中，整片骨架只有
              // 约 3/4 可用宽度、左右不对称——看起来像画歪了。stretch 让每行
              // 与 ListView 分支一样撑满宽度，条线按比例从左侧起。
              return Padding(
                padding: padding,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: rows,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
