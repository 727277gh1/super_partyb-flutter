import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

/// 弹出菜单等弹层的打开动画样式。
///
/// ## 为什么需要它
///
/// 框架给弹层的默认时长比本仓的 [SpbDuration.fast]（150ms）慢一倍：
/// `PopupMenuButton` 300ms（`_kMenuDuration`）、`MenuAnchor` 500ms 开 /
/// 150ms 关。桌面端弹一次菜单要等 300ms 才站稳，用起来是「拖」的；曲线默认
/// 还是 `Curves.linear`，匀速弹出没有减速收尾，观感更「网页」。
///
/// 这里把时长收到 [SpbDuration.fast]、曲线收到 [SpbCurves.standard]；减少
/// 动效时返回 [AnimationStyle.noAnimation]（归零，不是缩短）。
///
/// ## 覆盖范围（框架**没有**主题级入口）
///
/// | 组件 | 入口 | 处置 |
/// |---|---|---|
/// | `PopupMenuButton` | `popUpAnimationStyle` | 调用点传 `spbOverlayAnimationStyle` |
/// | `showModalBottomSheet` | `sheetAnimationStyle` | 调用点传 `spbSheetAnimationStyle` |
/// | `showDialog` | `animationStyle` | 不必（框架 150ms 已是 fast） |
/// | `MenuAnchor` | **无此参数** | 做不到（框架固定 500ms） |
///
/// `PopupMenuThemeData` / `DialogThemeData` 都没有 `animationStyle` 字段，
/// 故只能调用点逐个传——这也是它是个**函数**而不是 `ThemeData` 里一行的原因。
AnimationStyle spbOverlayAnimationStyle(BuildContext context) {
  final duration = SpbMotion.duration(context, SpbDuration.fast);
  if (duration == Duration.zero) return AnimationStyle.noAnimation;
  return AnimationStyle(
    duration: duration,
    reverseDuration: duration,
    curve: SpbCurves.standard,
  );
}

/// 底部弹层（`showModalBottomSheet`）的打开动画样式。
///
/// 框架默认进入 250ms / 退出 200ms（`_kBottomSheetEnterDuration` /
/// `_kBottomSheetExitDuration`），与本仓桌面节奏（`SpbDuration.fast` 150ms）
/// 不一致；统一收到 [spbOverlayAnimationStyle] 的同一套参数，减少动效时
/// 返回 [AnimationStyle.noAnimation]（归零，不是缩短）。
///
/// ⚠️ `BottomSheetThemeData` 没有 `animationStyle` 字段，只能在每个
/// `showModalBottomSheet` 调用点传 `sheetAnimationStyle:`（由
/// `tools/check_overlay_animation.sh` 守卫）。
AnimationStyle spbSheetAnimationStyle(BuildContext context) =>
    spbOverlayAnimationStyle(context);
