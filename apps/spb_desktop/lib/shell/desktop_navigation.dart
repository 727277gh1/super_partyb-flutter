import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:spb_features/spb_features.dart';

/// 桌面壳侧栏的一个导航目的地。
///
/// 目的地定义在共享包（[SpbTopLevelDestination] / [spbTopLevelDestinations]），
/// 与移动抽屉同一份真源：id、文案、图标、路由、分组只在 `spb_features` 写一次。
/// 桌面侧栏常驻，点击一律 `go`，不读共享定义的移动端 `push` 字段。
typedef DesktopNavDestination = SpbTopLevelDestination;

/// 桌面壳的顶层目的地（顺序即侧栏顺序）。
///
/// ## 为什么这些项在侧栏而不是各页 AppBar
///
/// 此前顶层入口散在对话列表的 AppBar（待确认 / 工作台 / 习惯 / 记忆 /
/// 孪生 / 设置）与溢出菜单里：用户要先回列表才看得见它们，而且窄窗下大半被
/// 收进溢出菜单。侧栏是桌面原生的答案（macOS sidebar / Windows
/// `NavigationView` / GNOME 侧栏）。
///
/// 各页 AppBar 里的入口**保留**：侧栏是「随时可达」，AppBar 是「就地可达」，
/// 两者不冲突（且删掉会打断既有的键盘/测试路径）。搜索只在 AppBar：它是
/// 对话列表 / 工作概览的常驻动作，不是顶层目的地。
const desktopNavDestinations = spbTopLevelDestinations;

const desktopNavChats = spbNavChats;
const desktopNavConfirmations = spbNavConfirmations;
const desktopNavMyTurns = spbNavMyTurns;
const desktopNavWorkOverview = spbNavWorkOverview;
const desktopNavWorks = spbNavWorks;
const desktopNavHabits = spbNavHabits;
const desktopNavMemories = spbNavMemories;
const desktopNavTwin = spbNavTwin;
const desktopNavAssistant = spbNavAssistant;
const desktopNavSettings = spbNavSettings;

/// 按当前站内位置（含 query）算出侧栏应高亮哪一项。
///
/// `/?view=work` 与 `/` 是同一 path 的两个目的地，故入参是完整 [Uri] 而不是
/// path 字符串（此前桌面只传 path，导致启动落在工作概览时侧栏高亮「对话」）。
String desktopNavSelectionFor(Uri uri) => spbNavSelectionFor(uri);

/// 按 id 找目的地；未知 id 返回 null（调用方应忽略而不是抛异常）。
DesktopNavDestination? desktopNavDestinationById(String id) =>
    spbNavDestinationById(id);

/// 侧栏目的地的数字快捷键（Cmd/Ctrl + 1..9, 0）：**按 id 显式映射**。
///
/// ## 为什么不再按列表下标取
///
/// 原先快捷键是 `desktopNavDigitKeys[index]`，菜单里插一项就会静默改掉所有
/// 后续项的快捷键（加「个人助手」时把 Ctrl+9 从设置挪走、设置变成 Ctrl+0）。
/// 显式映射后新增/重排目的地不会影响既有快捷键；没登记的项不绑快捷键。
const desktopNavShortcutKeys = <String, LogicalKeyboardKey>{
  spbNavChats: LogicalKeyboardKey.digit1,
  spbNavConfirmations: LogicalKeyboardKey.digit2,
  spbNavMyTurns: LogicalKeyboardKey.digit3,
  spbNavWorkOverview: LogicalKeyboardKey.digit4,
  spbNavWorks: LogicalKeyboardKey.digit5,
  spbNavHabits: LogicalKeyboardKey.digit6,
  spbNavMemories: LogicalKeyboardKey.digit7,
  spbNavTwin: LogicalKeyboardKey.digit8,
  spbNavAssistant: LogicalKeyboardKey.digit9,
  spbNavSettings: LogicalKeyboardKey.digit0,
};

/// 某个目的地绑定的数字键；未登记返回 null（不绑快捷键）。
LogicalKeyboardKey? desktopNavShortcutKeyFor(String id) =>
    desktopNavShortcutKeys[id];
