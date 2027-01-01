import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'desktop_navigation.dart';

/// macOS 全局菜单栏的菜单表。
///
/// ## 为什么只有 macOS
///
/// macOS 应用**必须有**系统菜单栏（Apple HIG：菜单栏是应用的命令总入口，
/// 也是 Cmd+Q / Cmd+H / Cmd+C 这些系统快捷键的载体）。Windows / Linux 的
/// 原生应用没有这条常驻菜单栏：Windows 11 用 NavigationView + 命令栏，
/// GNOME 用 HeaderBar 菜单。给它们塞一条可见的 Material `MenuBar` 只会得到
/// web 观感（一条横在内容上方的文字栏），故**有意不做**；那边的入口是侧栏
/// （[desktopNavDestinations]）+ 快捷键。
///
/// ## 为什么编辑菜单要自己写
///
/// `PlatformMenuBar` 会**整体替换** macOS 的主菜单。Runner 的
/// `MainMenu.xib` 里原有的「编辑」菜单是绑到原生 selector 的（Cut/Copy/
/// Paste/Undo/Redo/Select All），一旦换成 Flutter 菜单，这些项就消失了——
/// 用户会立刻发现 Cmd+C / Cmd+V 在输入框里没反应。
///
/// 故这里用 `onSelectedIntent` 把标准文本意图发到当前焦点控件（`EditableText`
/// 与 `UndoHistory` 注册了对应的 Action）：
/// [UndoTextIntent] / [RedoTextIntent] / [CopySelectionTextIntent] /
/// [PasteTextIntent] / [SelectAllTextIntent]。
///
/// ⚠️ 未在 macOS 真机验证：首次 macOS 打包后需确认输入框里 Cmd+C/V/X/Z/A 与
/// 中文输入法都正常。若发现回归，最小回退是删掉本文件并移除
/// `PlatformMenuBar`（保留 nib 的原生菜单）。
///
/// ## 为什么用 `PlatformProvidedMenuItem.hasMenu` 包一层
///
/// 那些系统提供的菜单项（关于/隐藏/退出/最小化/缩放/全屏）只有 macOS 支持；
/// 在别的平台构造它们会在 debug 下抛异常。包一层后本函数在 Linux/Windows
/// 的测试里也能安全调用（只用来断言我们自己的菜单项）。
List<PlatformMenu> buildDesktopMenus({
  required void Function(String route) onNavigate,
  required VoidCallback onOpenShortcuts,
}) {
  final appItems = <PlatformMenuItem>[
    if (_has(PlatformProvidedMenuItemType.about))
      const PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.about),
    if (_has(PlatformProvidedMenuItemType.servicesSubmenu))
      const PlatformProvidedMenuItem(
        type: PlatformProvidedMenuItemType.servicesSubmenu,
      ),
  ];
  final visibilityItems = <PlatformMenuItem>[
    if (_has(PlatformProvidedMenuItemType.hide))
      const PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.hide),
    if (_has(PlatformProvidedMenuItemType.hideOtherApplications))
      const PlatformProvidedMenuItem(
        type: PlatformProvidedMenuItemType.hideOtherApplications,
      ),
    if (_has(PlatformProvidedMenuItemType.showAllApplications))
      const PlatformProvidedMenuItem(
        type: PlatformProvidedMenuItemType.showAllApplications,
      ),
  ];
  final windowItems = <PlatformMenuItem>[
    if (_has(PlatformProvidedMenuItemType.minimizeWindow))
      const PlatformProvidedMenuItem(
        type: PlatformProvidedMenuItemType.minimizeWindow,
      ),
    if (_has(PlatformProvidedMenuItemType.zoomWindow))
      const PlatformProvidedMenuItem(
        type: PlatformProvidedMenuItemType.zoomWindow,
      ),
    if (_has(PlatformProvidedMenuItemType.toggleFullScreen))
      const PlatformProvidedMenuItem(
        type: PlatformProvidedMenuItemType.toggleFullScreen,
      ),
  ];

  return <PlatformMenu>[
    PlatformMenu(
      label: 'Super PartyB',
      menus: <PlatformMenuItem>[
        ...appItems,
        if (visibilityItems.isNotEmpty)
          PlatformMenuItemGroup(members: visibilityItems),
        if (_has(PlatformProvidedMenuItemType.quit))
          const PlatformProvidedMenuItem(
            type: PlatformProvidedMenuItemType.quit,
          ),
      ],
    ),
    const PlatformMenu(
      label: '编辑',
      menus: <PlatformMenuItem>[
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformMenuItem(
              label: '撤销',
              shortcut: SingleActivator(LogicalKeyboardKey.keyZ, meta: true),
              onSelectedIntent: UndoTextIntent(SelectionChangedCause.keyboard),
            ),
            PlatformMenuItem(
              label: '重做',
              shortcut: SingleActivator(
                LogicalKeyboardKey.keyZ,
                meta: true,
                shift: true,
              ),
              onSelectedIntent: RedoTextIntent(SelectionChangedCause.keyboard),
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformMenuItem(
              label: '剪切',
              shortcut: SingleActivator(LogicalKeyboardKey.keyX, meta: true),
              onSelectedIntent: CopySelectionTextIntent.cut(
                SelectionChangedCause.keyboard,
              ),
            ),
            PlatformMenuItem(
              label: '拷贝',
              shortcut: SingleActivator(LogicalKeyboardKey.keyC, meta: true),
              onSelectedIntent: CopySelectionTextIntent.copy,
            ),
            PlatformMenuItem(
              label: '粘贴',
              shortcut: SingleActivator(LogicalKeyboardKey.keyV, meta: true),
              onSelectedIntent: PasteTextIntent(SelectionChangedCause.keyboard),
            ),
            PlatformMenuItem(
              label: '全选',
              shortcut: SingleActivator(LogicalKeyboardKey.keyA, meta: true),
              onSelectedIntent: SelectAllTextIntent(
                SelectionChangedCause.keyboard,
              ),
            ),
          ],
        ),
      ],
    ),
    PlatformMenu(
      label: '视图',
      menus: <PlatformMenuItem>[
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            for (final destination in desktopNavDestinations)
              PlatformMenuItem(
                label: destination.label,
                shortcut: switch (desktopNavShortcutKeyFor(destination.id)) {
                  // Cmd+1..9/0：macOS 切换侧栏/标签项的惯例（按 id 显式映射，
                  // 重排/新增目的地不会改掉既有快捷键）。
                  final key? => SingleActivator(key, meta: true),
                  null => null,
                },
                onSelected: () => onNavigate(destination.route),
              ),
          ],
        ),
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformMenuItem(
              label: '键盘快捷键…',
              shortcut: const SingleActivator(LogicalKeyboardKey.f1),
              onSelected: onOpenShortcuts,
            ),
          ],
        ),
      ],
    ),
    if (windowItems.isNotEmpty) PlatformMenu(label: '窗口', menus: windowItems),
    PlatformMenu(
      label: '帮助',
      menus: <PlatformMenuItem>[
        PlatformMenuItem(label: '键盘快捷键…', onSelected: onOpenShortcuts),
      ],
    ),
  ];
}

bool _has(PlatformProvidedMenuItemType type) =>
    PlatformProvidedMenuItem.hasMenu(type);
