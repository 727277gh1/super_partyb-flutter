import 'package:flutter/material.dart';

import 'fonts.dart';

/// 语义化文字令牌（字号层次）。
///
/// ## 为什么需要它
///
/// Material 3 的 `labelSmall` 是 **11px**，且其 `letterSpacing: 0.5` 是为
/// 拉丁字母小标签设计的。列表页的时间/状态/来源几乎全用了 `labelSmall`，
/// 侧边栏角标甚至硬编码 `fontSize: 10`——中文字形笔画密度高，小字号下的
/// 可读性衰减比拉丁字母快得多，这是「列表文字偏小」的根因。
///
/// 本类把「某类 UI 文字该多大」收敛为**一处**定义：页面按语义取用，
/// 不再各自挑 TextTheme 槽位（挑槽位的人未必记得每个槽位的实际字号）。
///
/// | 语义 | 令牌 | 实际样式 |
/// |---|---|---|
/// | 列表/面板里的次要信息行（时间/状态/来源/数量/错误说明） | [listMeta] | `bodySmall`（12 / w400） |
/// | 徽标 / 状态 chip / 导航 tab 标签 | [badge] | `labelMedium`（12 / w500） |
/// | 角标（Badge）里的数字 | [badgeCount] | `labelSmall` 归零 letterSpacing + 抬到 12（w500）+ 等宽数字 |
/// | 控件标签（按钮文字 / 表单字段标签 / 分区小标题） | [label] | `labelLarge`（14 / w500） |
/// | 行标题（列表行 / 面板内小标题） | [rowTitle] | `titleSmall`（14 / w500） |
/// | 会变的数字（计时 / 进度 / 阈值 / 计数） | [numeric] | 指定 base（默认 [listMeta]）+ 等宽数字 |
/// | 等宽文字（登录码 / 工具入参 / 文件内容） | [mono] | `listMeta` 或指定 base + `monospace` + CJK 回退 |
/// | 正文（对话气泡、卡片说明） | [body] | `bodyMedium`（桌面 14 / 移动 15，w400） |
/// | 块标题（卡片 / 面板区块标题） | [cardTitle] | `titleMedium`（16 / w600） |
/// | 页面标题（AppBar 标题） | [pageTitle] | `titleLarge`（桌面 28 / 移动 26，w600） |
/// | Hero 标题（登录页 / 空态） | [display] | `headlineLarge`（32 / w600） |
///
/// ⚠️ 没有 `caption` / `overline` 令牌：M3 里它们由 `bodySmall` /
/// `labelSmall` 兼任，而本仓的「说明文字」已经是 [listMeta]（12）——
/// 再分一档只会多一个 11px 入口（刚把它清掉）。
///
/// 下界由 `packages/spb_design/test/tokens_test.dart` 钉住：**所有**令牌
/// 不小于 12（角标数字也不例外），且令牌之间的**相对顺序**也被钉住
/// （元数据 < 正文 < 块标题 < 页面标题）。
///
/// ## 四条用字规则（`tools/check_type_tokens.sh` 查前两条）
///
/// 1. **不要在页面里写死字号**：`copyWith(fontSize: …)` / `TextStyle(fontSize: 数字)`
///    一律禁止（绘制场景见 [metaSize]）。想把字改小，先改这里的令牌并跑测试。
/// 2. **`labelSmall` 不是「小一号的正文」**：11px 只允许出现在**纯装饰**或
///    **受 golden 锁定的位置**，且必须在该行（或前两行）写
///    `// 字号守卫豁免：<理由>`——守卫脚本据此放行。
/// 3. **小字号不再叠加透明度**：字号已经在下界时，颜色直接用
///    `onSurfaceVariant` / `onSecondaryContainer` 原色，**不要**再
///    `.withValues(alpha: 0.7)`。小字号 + 低对比度是乘法叠加，不是加法
/// （修过 6 处：`队列：总计 N，你的 M`、`最近：xxx`、`N 段` 等
///    都因此变得几乎读不清）。
/// 4. **层次靠字重，不靠再缩小**：已经 12px 的标签要更显眼，加 `w600` 或换主色，
///    而不是回到 11px。
class SpbType {
  const SpbType._();

  /// 列表/面板里的次要信息行：相对时间、状态词、来源、所属群名、数量、错误说明。
  ///
  /// 取 `bodySmall`（12px / w400）：它是「需要**读懂**的正文级小字」，
  /// 不是装饰。颜色（如 `onSurfaceVariant`）由调用处 `copyWith` 补充。
  ///
  /// 聊天内面板（`turn_detail_panel` / `conversation_page` 状态条等）与
  /// 列表页**同一语义**，也用本令牌。
  static TextStyle? listMeta(TextTheme textTheme) => textTheme.bodySmall;

  /// 小号强调文字：状态 chip、徽标文字、导航 tab 标签这类
  /// 「面积小但要一眼识别」的标签。
  ///
  /// 取 `labelMedium`（12px / w500）：与 [listMeta] 同字号但加粗，
  /// 与列表元数据拉开层次靠字重而不是靠缩小字号。
  static TextStyle? badge(TextTheme textTheme) => textTheme.labelMedium;

  /// 角标（`Badge` / 计数胶囊）里的数字。
  ///
  /// `labelSmall` 本身是 11px（Flutter 自家 `Badge` 的默认），它的
  /// `letterSpacing: 0.5` 对数字只有害处（视觉更散），归零。
  ///
  /// 字号**抬到 12**：11 曾是全仓唯一低于可读下界的字号，而它恰好
  /// 用在「最需要被看见」的未读数上。抬到 12 后与 [badge] 同字号，靠 w500
  /// 与主色区分（`Badge` 的背景本来就是强调色）。
  ///
  /// ⚠️ **不要**用硬编码 `fontSize: 10`：那是全应用最小的字，
  /// 却放在最需要被看见的未读数上。
  static TextStyle? badgeCount(TextTheme textTheme) =>
      textTheme.labelSmall?.copyWith(
        letterSpacing: 0,
        fontSize: metaSize,
        // 未读数会变（1 → 2 → 10），等宽数字让胶囊不会左右跳。
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// 控件标签：按钮文字、表单字段标签、分区小标题（`labelLarge` 14 / w500）。
  ///
  /// ## 为什么需要它
  ///
  /// `labelLarge` 在页面里有 24 处直接取用（按钮文字、表单字段标签、设置页
  /// 分区标题），却一直没有令牌：它和 [badge]（`labelMedium` 12）是不同一档，
  /// 写代码的人得去记「按钮是 labelLarge 不是 labelMedium」——正是
  /// [listMeta] 文档里那句「挑槽位的人未必记得每个槽位的实际字号」。
  ///
  /// `SpbTheme` 的三类按钮 `textStyle` 也钉在本令牌上，所以按钮文字与
  /// 页面里手写的控件标签不会漂成两套。
  static TextStyle? label(TextTheme textTheme) => textTheme.labelLarge;

  /// 行标题：列表行 / 面板内小标题（`titleSmall` 14 / w500）。
  ///
  /// 与 [cardTitle]（`titleMedium` 16）差一档：块标题管「一个区块叫什么」，
  /// 行标题管「这一行是什么」。桌面端 `listTileTheme.titleTextStyle` 也钉在
  /// 同一个槽位上，故列表行的两种画法（`ListTile` 与自绘行）字号一致。
  static TextStyle? rowTitle(TextTheme textTheme) => textTheme.titleSmall;

  /// 正文：对话气泡、卡片里的说明段落。
  ///
  /// 取 `bodyMedium`：**桌面 14 / 移动 15**（w400， 的移动端 +1 档）。
  /// 与 [listMeta]（12）拉开一档，比 [cardTitle]（16）低一档——两端都成立。
  static TextStyle? body(TextTheme textTheme) => textTheme.bodyMedium;

  /// 块标题：卡片标题、面板区块标题（`spec_ui_card` 的 card、文件预览卡等）。
  ///
  /// 取 `titleMedium`（16px / w500）。注意**列表行标题**是另一档
  /// （`titleSmall` 14，由 `SpbTheme` 的 `listTileTheme.titleTextStyle` 钉在
  /// 桌面端）——「块标题 16 > 行标题 14 > 正文 14 > 元数据 12」是本仓库的
  /// 层次约定，`tokens_test.dart` 钉住顺序。
  static TextStyle? cardTitle(TextTheme textTheme) =>
      textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600);

  /// 页面标题：AppBar / 页面级大标题（桌面 28 / 移动 26，w600）。
  ///
  /// 取 `titleLarge`：它是 M3 唯一的「页面标题」槽位，但此前**没有任何令牌
  /// 指向它**，于是 AppBar 标题吃的是未经 CJK 校正的原始几何，且与 [cardTitle]
  /// (16) 之间的落差不属于任何约定——同一条「页面 > 块 > 行 > 正文 > 元数据」
  /// 的层次链在页面这一级断了。
  ///
  /// 把字号从 22 拉到 **28**（移动 26）、字重从 w500 抬到 w600：
  /// 之前页面标题与块标题只差 6px、字重只差 100，「页面锚点」几乎读不出来，
  /// 整页看起来像一张网页。现在字号本身承担层次（桌面 28 vs 正文 14 = 2×），
  /// 不再只靠字重。
  ///
  /// 层次顺序 `body < cardTitle < pageTitle` 由 `tokens_test.dart` 钉住。
  static TextStyle? pageTitle(TextTheme textTheme) =>
      textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600);

  /// Hero 标题：登录页、空状态、结果页的主标题（32 / w600）。
  ///
  /// 取 `headlineLarge`（M3 的 32 槽位）——它是「一屏只有一个」的层级，
  /// 与 [pageTitle]（28）拉开一档，页面标题仍然管 AppBar。
  static TextStyle? display(TextTheme textTheme) =>
      textTheme.headlineLarge?.copyWith(fontWeight: FontWeight.w600);

  /// 等宽文字：登录码、工具入参/结果预览、文件内容预览。
  ///
  /// ## 为什么把「等宽」做成令牌，而不是各处 `fontFamily: 'monospace'`
  ///
  /// 等宽字体**四个平台都不含 CJK**（Windows 是 Consolas，Linux 是
  /// DejaVu Sans Mono）。只写 `fontFamily` 时，工具入参里的中文只能靠引擎
  /// 隐式回退——字形不可控（见 [SpbFonts] 类文档）。所以这里把**两件事**
  /// 绑在一起：`monospace` + `SpbFonts.monoFallback`。
  ///
  /// 各调用点原先各写一遍，其中「登录码」那一处就漏了 fallback（码是字母
  /// 数字，暂时没暴露，但下一个人复制这段样式给中文用就会中招）。
  ///
  /// [base] 不给时取 [listMeta]（12px，正文级小字）；工具卡标题这类要更大时
  /// 传 `textTheme.labelLarge`。
  static TextStyle? mono(TextTheme textTheme, {TextStyle? base}) =>
      (base ?? listMeta(textTheme))?.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: SpbFonts.monoFallback,
      );

  /// 会变的数字：计时（`12 秒`）、进度（`已过 3 步`）、播放位置（`0:42 / 3:10`）、
  /// 阈值（`0.32`）、计数徽标。
  ///
  /// ## 为什么需要等宽数字
  ///
  /// 默认字形下数字是**比例宽度**（`1` 比 `0` 窄），于是每秒刷新的计时器、
  /// 每步刷新的计数、拖动中的播放位置会**逐帧左右抖**——读者会下意识盯着
  /// 跳动而不是数字本身。`FontFeature.tabularFigures()` 让每个数字占同一宽度，
  /// 整行文字稳定。
  ///
  /// ## 什么时候不要用
  ///
  /// 静态文案里的数字（「近 7 天」「共 3 项」）不会变，用 [listMeta] / [body]
  /// 即可；`mono` 是给**等宽字体族**（代码 / 登录码）的，与「等宽数字」是两件事
  /// ——把中文计时文案换成 `monospace` 会连字形一起换掉。
  ///
  /// [base] 不给时取 [listMeta]（12）；正文级数字传 [body] 之类。
  /// ⚠️ 会**覆盖** [base] 自带的 `fontFeatures`：本令牌只表达「等宽数字」这一件事。
  static TextStyle? numeric(TextTheme textTheme, {TextStyle? base}) =>
      (base ?? listMeta(textTheme))?.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// 元数字号（pt），**仅供绘制场景**取用：`CustomPainter` 里的 `TextPainter`
  /// 拿不到 `TextTheme`（它只要 `TextStyle`）。
  ///
  /// 与 [listMeta] 是同一个字号的两种形态，二者相等由
  /// `tokens_test.dart` 钉住——改这里必须同时改那边。
  static const double metaSize = 12.0;
}
