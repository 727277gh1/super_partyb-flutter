import 'package:spb_features/spb_features.dart';
import 'package:spb_ui/spb_ui.dart';

/// 移动壳抽屉的导航目的地。
///
/// 目的地定义在共享包（[SpbTopLevelDestination] / [spbTopLevelDestinations]），
/// 与桌面侧栏同一份真源：id、文案、图标、路由、分组只在 `spb_features` 写一次，
/// 避免两端各维护一份而漂移（曾出现「工作台 vs 小程序」、桌面缺工作概览）。
typedef MobileNavDestination = SpbTopLevelDestination;

/// 移动壳抽屉的顶层目的地（顺序即抽屉顺序）。
///
/// 搜索不在此表：它是对话列表 / 工作概览 AppBar 的常驻动作
/// （`group-list-search`），抽屉里再放一份等于同屏两个「搜索」。
const mobileNavDestinations = spbTopLevelDestinations;

const mobileNavChats = spbNavChats;
const mobileNavConfirmations = spbNavConfirmations;
const mobileNavMyTurns = spbNavMyTurns;
const mobileNavWorkOverview = spbNavWorkOverview;
const mobileNavWorks = spbNavWorks;
const mobileNavHabits = spbNavHabits;
const mobileNavMemories = spbNavMemories;
const mobileNavTwin = spbNavTwin;
const mobileNavAssistant = spbNavAssistant;
const mobileNavSettings = spbNavSettings;

/// 抽屉目的地对应的 `SpbSidebarDestination`（复用桌面侧栏组件）。
List<SpbSidebarDestination> get mobileNavSidebarDestinations =>
    spbSidebarDestinations();

/// 按当前落点（含 query）算出抽屉应高亮哪一项。
String mobileNavSelectionFor(Uri uri) => spbNavSelectionFor(uri);

/// 按 id 找目的地；未知 id 返回 null（调用方应忽略而不是抛异常）。
MobileNavDestination? mobileNavDestinationById(String id) =>
    spbNavDestinationById(id);
