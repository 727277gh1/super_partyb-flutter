import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

/// 键盘快捷键速查。
///
/// ## 为什么需要它
///
/// 客户端已经有一批键盘快捷键（`Alt+←` 返回、`Esc` 取消、`Enter` 发送、
/// `↑/↓` 选 Agent、`Ctrl+V` 粘贴…），但它们**散落在各页面与悬浮窗里**，
/// 没有任何一处能一次看完。桌面端用户不读源码，没有速查表就不知道它们存在
/// ——等价于没有这些快捷键。
///
/// ## 为什么用独立路由而不是弹对话框
///
/// 快捷键在 `MaterialApp.shortcuts` 里注册，而 `MaterialApp.builder` 的
/// `context` 在 `Navigator` **之上**，那里 `showDialog` 找不到 `Navigator`。
/// 走一条路由（`_router.push`）既不依赖上下文层级，也能用上统一的页面转场。
class ShortcutsPage extends StatelessWidget {
  const ShortcutsPage({super.key});

  /// 快捷键清单（**只列真实已注册的**）。
  ///
  /// 每加一条快捷键就应该往这里加一行——不然速查表会变成过期的文档。
  static const _groups = <(String, List<(String, String)>)>[
    ('全局', [('Alt + ←', '返回上一页'), ('F1', '打开这份快捷键速查')]),
    (
      '对话',
      [
        ('Enter', '发送消息'),
        ('Esc', '取消当前编辑 / 关闭浮层'),
        ('↑ / ↓', '在 Agent 选择器里移动'),
        ('Enter', '确认选择 Agent'),
      ],
    ),
    (
      '悬浮输入窗',
      [('Enter', '提交'), ('Ctrl + V', '粘贴（含图片）'), ('Esc', '关闭悬浮窗（有草稿时先确认）')],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('键盘快捷键')),
      body: SpbContentFrame(
        child: ListView(
          padding: SpbSpacing.pagePadding,
          children: [
            for (final (title, rows) in _groups) ...[
              Padding(
                padding: const EdgeInsets.only(
                  top: SpbSpacing.lg,
                  bottom: SpbSpacing.sm,
                ),
                child: SectionTitle(title, highlight: true),
              ),
              SpbCard.group(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (keys, description) in rows)
                      SpbListRow(
                        title: Text(
                          description,
                          style: SpbType.rowTitle(textTheme),
                        ),
                        trailing: _KeyCaps(keys: keys),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 键帽：把 `Alt + ←` 这样的组合键渲染成一个个小圆角块。
class _KeyCaps extends StatelessWidget {
  const _KeyCaps({required this.keys});

  final String keys;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final parts = keys.split(' + ');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < parts.length; i++) ...[
          if (i > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SpbSpacing.xxs),
              child: Text(
                '+',
                style: SpbType.listMeta(textTheme)
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(SpbRadius.xs),
              border: Border.all(color: SpbLine.hairline(scheme)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SpbSpacing.sm,
                vertical: SpbSpacing.xxs,
              ),
              child: Text(
                parts[i],
                style: SpbType.mono(
                  textTheme,
                  base: textTheme.labelMedium,
                )?.copyWith(color: scheme.onSurface),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
