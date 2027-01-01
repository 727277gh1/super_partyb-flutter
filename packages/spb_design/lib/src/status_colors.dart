import 'package:flutter/material.dart';

import 'webapp_palette.dart';

/// 状态语义色：`success` / `warning` / `info` 三组，各带容器色与容器上的前景色。
///
/// 取值来自 webapp 的 `globals.css`（`--success` / `--warning` / `--info`，
/// 经 [SpbWebappPalette] 生成）；容器色是 `background` 与语义色的
/// alpha 混合派生（light 0.08 / dark 0.18），推导规则见
/// `tools/sync_webapp_colors.sh`。
///
/// ## 为什么需要它（M3 没有 success 角色）
///
/// Material 3 的 `ColorScheme` 只有 `error` 一个**状态**角色，其余都是
/// 主色/次色/第三色的「角色色」。在本类出现之前，本仓库把「正向」和「警告」
/// 都压在 `tertiary` 上，于是同一个语义在不同页面拿到了不同颜色：
///
/// | 语义 | 改动前 | 改动后 |
/// |---|---|---|
/// | `HintKind.warn`（`hint_line.dart`） | `secondary` | [warning] |
/// | `HintKind.warn`（`assistant_page.dart`） | `tertiary` | [warning] |
/// | 完成 / 已连接 / 成功 / 目标完成 | `tertiary` | [success] |
/// | 即将过期 / 阻塞 / 已变化待确认 | `tertiary` | [warning] |
/// | `HintKind.info` | `tertiary` | [info] |
///
/// 同一语义两处不同色时，用户无法靠颜色判断严重程度——这正是要收敛的东西。
///
/// ## 为什么不直接写 `Colors.green`
///
/// 1. **深色主题下对比度会掉**（webapp 的 `globals.css` 专门为暗色把 success
///    提亮到 55% 亮度才够用）；
/// 2. 硬编码色不进 `ThemeData`，没法被 golden / 对比度测试钉住。
///
/// 故做成 `ThemeExtension`：明暗两套值由 [SpbTheme] 注入，`SpbStatusColors.of`
/// 在没有注入时（测试里直接 `MaterialApp(home: …)`）按亮度回退到同一套值，
/// **不会返回 null**。
///
/// ## 数值是被测试钉住的
///
/// `test/tokens_test.dart` 锁住：三个前景色对其所在背景（`surface`）的对比度
/// ≥ 4.5:1（它们会被当**文字色**用，见 `HintLine`），以及容器前景对容器底色
/// ≥ 4.5:1。改色值必须同时改测试，别只是"看着还行"。
@immutable
class SpbStatusColors extends ThemeExtension<SpbStatusColors> {
  const SpbStatusColors({
    required this.success,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.info,
    required this.infoContainer,
    required this.onInfoContainer,
  });

  /// 正向语义（完成 / 成功 / 已连接 / 目标完成）：文字与图标色。
  final Color success;

  /// 正向语义的容器底色（卡片 / 胶囊底色）。
  final Color successContainer;

  /// 压在 [successContainer] 上的前景色。
  final Color onSuccessContainer;

  /// 警告语义（即将过期 / 阻塞 / 需重新确认）：文字与图标色。
  final Color warning;
  final Color warningContainer;
  final Color onWarningContainer;

  /// 信息语义（一次性提示里的「没听清，请重说」这类）：文字与图标色。
  final Color info;
  final Color infoContainer;
  final Color onInfoContainer;

  /// 浅色主题取值（webapp `:root` 真源）。对比度见类文档。
  static final SpbStatusColors light = _from(SpbWebappPalette.light);

  /// 深色主题取值（webapp `.dark` 真源）。
  static final SpbStatusColors dark = _from(SpbWebappPalette.dark);

  static SpbStatusColors _from(SpbWebappPalette p) => SpbStatusColors(
    success: p.success,
    successContainer: p.successContainer,
    onSuccessContainer: p.onSuccessContainer,
    warning: p.warning,
    warningContainer: p.warningContainer,
    onWarningContainer: p.onWarningContainer,
    info: p.info,
    infoContainer: p.infoContainer,
    onInfoContainer: p.onInfoContainer,
  );

  /// 取当前主题的状态色。
  ///
  /// 主题未注入（裸 `MaterialApp`，常见于只测单个组件的用例）时按亮度回退到
  /// [light] / [dark]，**不返回 null**——否则每个调用点都要写 `??` 兜底。
  static SpbStatusColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<SpbStatusColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  SpbStatusColors copyWith({
    Color? success,
    Color? successContainer,
    Color? onSuccessContainer,
    Color? warning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? info,
    Color? infoContainer,
    Color? onInfoContainer,
  }) => SpbStatusColors(
    success: success ?? this.success,
    successContainer: successContainer ?? this.successContainer,
    onSuccessContainer: onSuccessContainer ?? this.onSuccessContainer,
    warning: warning ?? this.warning,
    warningContainer: warningContainer ?? this.warningContainer,
    onWarningContainer: onWarningContainer ?? this.onWarningContainer,
    info: info ?? this.info,
    infoContainer: infoContainer ?? this.infoContainer,
    onInfoContainer: onInfoContainer ?? this.onInfoContainer,
  );

  @override
  SpbStatusColors lerp(ThemeExtension<SpbStatusColors>? other, double t) {
    if (other is! SpbStatusColors) return this;
    return SpbStatusColors(
      success: Color.lerp(success, other.success, t)!,
      successContainer: Color.lerp(
        successContainer,
        other.successContainer,
        t,
      )!,
      onSuccessContainer: Color.lerp(
        onSuccessContainer,
        other.onSuccessContainer,
        t,
      )!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      onWarningContainer: Color.lerp(
        onWarningContainer,
        other.onWarningContainer,
        t,
      )!,
      info: Color.lerp(info, other.info, t)!,
      infoContainer: Color.lerp(infoContainer, other.infoContainer, t)!,
      onInfoContainer: Color.lerp(onInfoContainer, other.onInfoContainer, t)!,
    );
  }
}
