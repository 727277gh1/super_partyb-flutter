import 'package:flutter/material.dart';
import 'package:spb_design/spb_design.dart';

/// 首字母头像：用名称首字符 + 现成的 `ColorScheme` 容器角色表达的轻量头像。
///
/// ## 为什么不用 `CircleAvatar.backgroundImage`
///
/// 客户端没有头像图床：`ChatGroup` / agent 都没有可用的图片 URL，
/// `CircleAvatar.backgroundImage` 需要一个真实图片源（网络或资产），拿不到时
/// 只剩一片空白或一次失败的 `NetworkImage` 加载。首字母色块**零网络、零资产**
/// 就能给列表行一个可辨识的视觉锚点——同一个名字永远拿到同一组色，翻页后不会
/// 「变色」。
///
/// ## 为什么颜色只取 `ColorScheme` 容器角色
///
/// **不新增任何硬编码色值**（`Color(0x…)` / `Colors.xxx`）：硬编码色不进
/// `ThemeData`，深色主题下对比度会掉，也没法被 golden 与对比度测试钉住
/// （/ T11 的同一教训）。故在 `primaryContainer` /
/// `secondaryContainer` / `tertiaryContainer` 三组里按**名称的稳定哈希**选
/// 一组，前景用对应的 `on*Container`——三组都由 M3 保证「容器 + 容器上前景」
/// 的对比度。
///
/// ## 为什么哈希要自己写
///
/// `String.hashCode` 是运行期实现细节（不同 Dart 版本/平台没有跨进程保证），
/// 而「同一个名字永远拿到同色」是用户能感知的稳定性。这里用一小段 FNV-1a
/// 逐码元计算，结果只依赖字符串本身。
///
/// ## 尺寸
///
/// 默认取 `SpbSpacing.xxl`（32，对齐 4dp 栅格）——头像不是图标，`SpbIconSize`
/// 的语义档（16/18/20/24）都偏小；调用方要更大/更小时传令牌值，不要写字面量
/// （`tools/check_icon_size.sh` 会拦）。
///
/// ## 大字号下不溢出
///
/// 字母由 `FittedBox(scaleDown)` 兜底：字号按边长比例算，系统把字体放大到
/// 2–3 倍时字母会**缩回容器内**而不是撑破圆形（同 「量容器，不量窗口」）。
class SpbLetterAvatar extends StatelessWidget {
  const SpbLetterAvatar({
    super.key,
    required this.name,
    this.size = SpbSpacing.xxl,
  });

  /// 名称：取其首字符显示，并作为语义标签。
  final String name;

  /// 边长（正方形，圆形裁剪）。必须传令牌值。
  final double size;

  /// 名称的首字符（`trim` 后）；空串/全空白回退 `?`。
  static String initialOf(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    return String.fromCharCode(trimmed.runes.first);
  }

  /// 名称 → 稳定桶号（FNV-1a，只依赖字符串本身，不依赖运行期哈希种子）。
  static int stableBucket(String name, int buckets) {
    var hash = 0x811c9dc5;
    for (final unit in name.trim().runes) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash % buckets;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = <(Color, Color)>[
      (scheme.primaryContainer, scheme.onPrimaryContainer),
      (scheme.secondaryContainer, scheme.onSecondaryContainer),
      (scheme.tertiaryContainer, scheme.onTertiaryContainer),
    ];
    final (background, foreground) =
        palette[stableBucket(name, palette.length)];

    return Semantics(
      label: name.trim().isEmpty ? initialOf(name) : name.trim(),
      excludeSemantics: true,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: background, shape: BoxShape.circle),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: EdgeInsets.all(size * 0.18),
            child: Text(
              initialOf(name),
              // 字号按边长取（不写字面量，见 `tools/check_type_tokens.sh`）。
              style: TextStyle(
                color: foreground,
                fontSize: size * 0.42,
                fontWeight: FontWeight.w600,
                height: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
