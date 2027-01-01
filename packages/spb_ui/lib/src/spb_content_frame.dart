import 'package:flutter/widgets.dart';

import 'package:spb_design/spb_design.dart';

/// 宽屏阅读宽度约束。
///
/// ## 为什么需要它
///
/// `SpbBreakpoints` 定义了紧凑 / 中 / 展开三档，但仓库里只有 5 个文件真的按它
/// 分支（`work_overview_page`、`conversation_page`、`group_list_page`、
/// `message_composer`、`agent_file_preview`）。其余列表页（记忆 / 我的轮次 /
/// 搜索 / 习惯 / 孪生 / 通知 / 作品）在 1400dp 以上的桌面窗口里**没有任何宽度
/// 上限**：一行正文从左边缘拉到右边缘，眼睛要在 1600dp 的行宽里找回行首。
///
/// ## 只在「展开」档生效
///
/// `constraints.maxWidth < SpbBreakpoints.expanded` 时**原样返回 [child]**，
/// 一个像素都不改。理由是现有页面在紧凑 / 中档的排版是既有 golden 与上百条
/// 断言钉住的，本轮只补「超宽屏没人管」这一段；同时保证给页面加上它不会改变
/// 任何既有测试的渲染结果。
///
/// ## 只能放在有界宽度处
///
/// 读的是 [LayoutBuilder] 的 `maxWidth`，放进横向无界的宿主（`Row` 的
/// `Expanded` 之外、横向 `ListView` 的子项）会得到 `infinity`，此时同样原样
/// 返回。纵向无界不受影响（`ListView` 的 child 也一样能包）。
class SpbContentFrame extends StatelessWidget {
  const SpbContentFrame({
    super.key,
    required this.child,
    this.maxWidth = readingMaxWidth,
  });

  /// 展开档下的内容最大宽度。
  ///
  /// 840dp ≈ 中文正文 14dp 字号下 60 字一行，是常见的阅读舒适上限；再宽也
  /// 不会更好读，窄于它则按内容自身宽度。选它而不是 720（紧凑阈值）是因为
  /// 列表行里常带右侧操作按钮，太窄会把标题挤成两行。
  static const double readingMaxWidth = 840;

  final Widget child;

  /// 覆盖默认的 [readingMaxWidth]。
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < SpbBreakpoints.expanded) return child;
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            // `width: infinity` 把「最多 840」变成「恰好 840」：否则
            // `Center` 传下去的是松约束，`Column(crossAxisAlignment: stretch)`
            // 会按最宽子项收缩，列表反而变窄（且随文案长短跳）。
            child: SizedBox(width: double.infinity, child: child),
          ),
        );
      },
    );
  }
}
