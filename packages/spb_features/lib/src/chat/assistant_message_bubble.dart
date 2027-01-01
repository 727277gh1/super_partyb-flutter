import 'package:flutter/material.dart';

import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_ui/spb_ui.dart';

import 'markdown_image.dart';
import 'message_action_bar.dart';
import 'perf_probe.dart';

/// Agent 回复气泡（左对齐），用 [GptMarkdown] 渲染 Markdown。
///
/// ## 流式
///
/// [isStreaming] 为 true 时启用逐字 reveal 动画（`fade`），由 `gpt_markdown`
/// 内部驱动：settled 前缀缓存减少重复解析；已挂载长正文仍需布局，不能视为
/// 常量成本。`isStreaming` 置 false 时残余文本 fast-forward 收尾。
///
/// reveal 动画本身就是「仍在生成」的视觉信号，取代了旧版手工拼接的闪烁光标
/// （`SelectableText` 无法在文本流中间内联 widget，`GptMarkdown` 同理；与其
/// 把光标单独摆一行，不如交给库内置的 reveal）。
///
/// ## 选择
///
/// 始终保留 [SelectionArea] 与 [SelectionContainer] 的父链，只在完成后
/// 启用选择。流式中禁选以避免锚点漂移；结束时不卸载 Markdown 解析器。
///
/// ## 数学 / 链接
///
/// 默认 `$...$` **不**当 LaTeX（`useDollarSignsForLatex` 留 false）——agent
/// 回复里 `$HOME` 这类 shell 变量远比公式常见，误判代价更高。`\(...\)` /
/// `\[...\]` 仍按数学渲染（解析失败自动回退为原文本）。
///
/// ## 图片
///
/// Markdown 里的图片走 [markdownImageBuilder]（docs/memory-audit.md G10）：
/// 插件的默认实现不传 `cacheWidth`，一张 4000×3000 的截图就按原图分辨率
/// 解码 ≈ 48MB 位图进全局 imageCache，而它在气泡里最多占 1024dp 宽。
///
/// 链接默认**不**打开：打开 URL 属平台 IO，应由 app 层注入 [onLinkTap]
/// （与 [onDownloadAgentFile] 同一原则：页面只收集意图）。为 null 时链接
/// 照常渲染样式，但不响应点击。
///
/// ## 常驻（keep-alive）——为什么是**有界**的
///
/// [GptMarkdown] 的解析是**最贵的一步**：实测（本机 2026-10，debug）4 段
/// 580 字符的冷重建 **68.0 ms**、20 段 2940 字符 **202.5 ms**、60 段 8900 字符
/// **441.6 ms**；而 Element 复用（暖重建）同内容只需 **16.9 / 30.3 ms**。
/// 冷/暖差 **4–15×**。
///
/// 而 `ListView.builder` 的子项一旦滚出 `cacheExtent` 就被 **dispose**——
/// 缓存（`gpt_markdown` 的 `_settled` 前缀）也跟着没了。长对话上下滚动时，
/// 每次滚回顶部都要把可见的几条长回复重新解析一遍，那就是「滚动不顺」的
/// 主要来源。
///
/// ## ⚠️ 为什么不能无界常驻
///
/// keep-alive 桶中的子项不参与每帧布局/绘制，但其 Element、RenderObject 与
/// 解析结果仍占内存。2000 条历史全常驻会保留 2000 份子树与解析缓存。
///
/// 故常驻是**页面决定的有界策略**（见 `ConversationPage` 的
/// `_keepAliveMinChars` / `_keepAliveWindow`）：只给「够长、值得缓存」且
/// 「最近的若干个」气泡开。本组件只提供一个开关，不做任何策略判断。
class AssistantMessageBubble extends StatefulWidget {
  const AssistantMessageBubble({
    super.key,
    required this.text,
    this.isStreaming = false,
    this.interrupted = false,
    this.onLinkTap,
    this.onContinue,
    this.onRegenerate,
    this.onFeedback,
    this.feedback,
    this.keepAlive = false,
    this.textStyle,
    this.showBubble = true,
  });

  final String text;

  /// 正文文字样式；null 用 [SpbType.body]。
  ///
  /// 助手页（免手）的字号层级要求正文不小于反馈文字，故由调用方抬高到
  /// `titleLarge`；对话页保持默认，不因一个入口改掉整页的排版节奏。
  final TextStyle? textStyle;

  /// 是否绘制内层气泡容器。
  ///
  /// 助手页把「正文 + 头像 + 播报按钮」放在同一张卡片里，再套一层气泡会
  /// 出现双层圆角与两层底色；对话页保持默认 true。
  final bool showBubble;

  /// 该段是否仍在接收增量。true 时启用 reveal 动画。
  final bool isStreaming;
  final bool interrupted;

  /// 链接点击回调。null 时链接不响应点击（仅样式）。
  ///
  /// 签名与 `GptMarkdown.onLinkTap` 一致：`(url, title)`。
  final void Function(String url, String title)? onLinkTap;

  /// 被中断后继续本轮对话。
  final VoidCallback? onContinue;

  /// 重新生成这条回复（以同轮用户原话再跑一轮）。
  final VoidCallback? onRegenerate;

  /// 本地反馈（true = 有帮助，false = 没帮助）。
  final ValueChanged<bool>? onFeedback;

  /// 当前已选反馈；null 表示尚未反馈。
  final bool? feedback;

  /// 是否滚出视口后仍保留 Element（从而保留 Markdown 解析缓存）。
  ///
  /// 默认 **false**：短回复解析很快，不值得付出子树常驻内存。
  /// 由调用方按「长度阈值 + 最近窗口」决定，见类文档。
  final bool keepAlive;

  @override
  State<AssistantMessageBubble> createState() => _AssistantMessageBubbleState();
}

class _AssistantMessageBubbleState extends State<AssistantMessageBubble>
    with AutomaticKeepAliveClientMixin {
  final _selectionDelegate = StaticSelectionContainerDelegate();
  final _selectionAreaKey = GlobalKey<SelectionAreaState>();

  // Markdown 缓存的 span 不随回调 identity 失效；稳定入口须读取当前 widget，
  // 否则切换回调或从 null 启用链接后仍会执行旧闭包。
  void _onLinkTap(String url, String title) =>
      widget.onLinkTap?.call(url, title);

  @override
  void dispose() {
    _selectionDelegate.dispose();
    super.dispose();
  }

  @override
  bool get wantKeepAlive => widget.keepAlive;

  @override
  void didUpdateWidget(AssistantMessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isStreaming && widget.isStreaming) {
      // 超时恢复等路径会重新进入流式。先撤掉选区/手柄，再禁用容器，
      // 否则上层仍把手柄发给已 disabled 的 SelectionContainer。
      _selectionAreaKey.currentState?.selectableRegion.clearSelection();
    }
    // ## 为什么必须显式调 `updateKeepAlive()`
    //
    // `AutomaticKeepAliveClientMixin` 的 `build` **只会申请、永不释放**：
    //
    // ```dart
    // if (wantKeepAlive && _keepAliveHandle == null) _ensureKeepAlive();
    // ```
    //
    // 而唯一会释放的是 `updateKeepAlive()`（wantKeepAlive 转 false 时）与
    // `deactivate()`。后者的前提是「被移出树」——可一旦 keep-alive 生效，它就
    // 永远不会被移出树。
    //
    // 于是窗口往前滑（新消息到来使尾部窗口移动）后，曾经进过窗口的气泡会
    // **永久常驻**，常驻数量随对话长度无界增长——正是「有界」要防的那件事。
    // 实测（2026-10，本机）：20 条长回复滚到顶部时 20 个全部留在树上（应为
    // 12 + 视口内）。
    //
    // ⚠️ 只比 `keepAlive`：其余字段变化不影响 keep-alive 状态。
    if (oldWidget.keepAlive != widget.keepAlive) updateKeepAlive();
  }

  /// 正文的选区包装：流式中禁选（锚点会随增量漂移），完成后启用。
  ///
  /// 抽成方法是因为气泡容器有无两态共用同一套选区语义——两处各写一遍，
  /// 迟早会出现「无容器那态忘了禁选」。
  Widget _selectable(Widget md, bool isStreaming) => SelectionArea(
    key: _selectionAreaKey,
    child: Builder(
      builder: (context) => isStreaming
          ? SelectionContainer.disabled(child: md)
          : SelectionContainer(
              // disabled → enabled 时必须显式传入上层 registrar；
              // 此次是 widget 更新，未必触发 didChangeDependencies。
              registrar: SelectionContainer.maybeOf(context),
              delegate: _selectionDelegate,
              child: md,
            ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    // AutomaticKeepAliveClientMixin 要求：必须在 build 里调用 super，
    // 否则 keep-alive 不生效（不会报错，只是默默失效）。
    super.build(context);
    PerfProbe.assistantBubbleBuilds++;

    final text = widget.text;
    final isStreaming = widget.isStreaming;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final dir = Directionality.of(context);
    final reduceMotion = SpbMotion.reduceMotion(context);

    // 等待反馈由轮次状态栏统一承担，空正文不再生成第二个 loading 气泡。
    if (text.isEmpty && isStreaming) return const SizedBox.shrink();

    final md = GptMarkdown(
      text,
      // 流式逐字淡入；非流式时 reveal 引擎直接 snap 到末尾，无动画、无 ticker。
      // 减少动效时直接落到无动画，避免逐字淡入仍产生持续视觉变化。
      animation: reduceMotion
          ? GptMarkdownAnimation.none
          : GptMarkdownAnimation.fade,
      // 块级元素（表格 / 代码围栏 / 公式）淡入。**不用** growIn——它会改变
      // 布局高度，与 `conversation_page` 的「跟随底部」逻辑打架（见其
      // `_followBottom` 注释：流式期间 maxScrollExtent 惰性估算，块高度
      // 抖动会让跟随断续）。
      blockAnimation: reduceMotion
          ? GptMarkdownBlockAnimation.none
          : GptMarkdownBlockAnimation.fadeIn,
      isStreaming: isStreaming,
      // 桌面端更快收尾：reveal 不应明显落后于 token 流。引擎在落后超过
      // ~0.4s 时会自动提速追赶，这里只是抬高基线。
      charactersPerSecond: 600,
      textDirection: dir,
      style: (widget.textStyle ?? SpbType.body(textTheme))?.copyWith(
        color: scheme.onSurface,
      ),
      styleSheet: _styleSheet(scheme),
      // 图片解码降采样（docs/memory-audit.md G10）。不传时插件用
      // `Image(image: NetworkImage(url))`——无 ResizeImage，按原图分辨率解码。
      imageBuilder: markdownImageBuilder,
      onLinkTap: _onLinkTap,
    );

    return MessageActionSurface(
      builder: (context, reveal) => Align(
        alignment: Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.interrupted)
              Text(
                '已中断',
                style: SpbType.listMeta(textTheme)
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            if (widget.showBubble)
              Container(
                padding: SpbSpacing.bubblePadding,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: SpbRadius.bubbleAll,
                ),
                child: _selectable(md, isStreaming),
              )
            else
              _selectable(md, isStreaming),
            // 整条正文的复制入口。
            //
            // ## 为什么**仅**非流式显示
            //
            // 流式中 [text] 每帧都在变，此时复制拿到的是半截内容：用户以为复制了
            // 完整回复，粘出来却是残句。因此与流式禁选一起，仅在完成后启用。
            //
            // ## 为什么在气泡**下方**而不是内部
            //
            // 助手气泡占满宽度且内含 Markdown（可能有表格/代码块），把按钮放进
            // 气泡内会与内容挤在一起，也会被 `SelectionArea` 圈进去（选中文本时
            // 连按钮一起选）。放外侧下方，左对齐，视觉上仍归属于这条消息。
            //
            // ## 流式期间这里放三点脉动
            //
            // `gpt_markdown` 的逐字淡入只在**有新 token** 时看得见：思考、工具
            // 调用、网络等待期间正文不动，界面就没有任何「还在跑」的信号。三点
            // 脉动与 token 流无关，是持续存在的状态指示。两者共用一个位置，
            // 用 `AnimatedSwitcher` 过渡（硬切会让按钮「跳」出来）。
            AnimatedSwitcher(
              duration: SpbMotion.duration(context, SpbDuration.fast),
              // Stack 默认居中对齐；这里要贴左（与气泡左边对齐）。
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.centerLeft,
                children: [...previous, if (current != null) current],
              ),
              child: isStreaming
                  ? const Padding(
                      key: ValueKey('assistant-typing-dots'),
                      padding: EdgeInsets.only(top: SpbSpacing.xs),
                      child: SpbTypingDots(),
                    )
                  : Padding(
                      key: const ValueKey('assistant-copy-button'),
                      padding: EdgeInsets.zero,
                      child: MessageActionBar(
                        reveal: reveal,
                        primary: [CopyIconButton(text: text)],
                        secondary: [
                          if (widget.interrupted && widget.onContinue != null)
                            IconButton(
                              key: const ValueKey('assistant-continue'),
                              tooltip: '继续生成',
                              iconSize: SpbSpacing.lg,
                              onPressed: widget.onContinue,
                              icon: Icon(
                                Icons.play_arrow_rounded,
                                color: scheme.primary,
                              ),
                            ),
                          if (widget.onRegenerate != null)
                            IconButton(
                              key: const ValueKey('assistant-regenerate'),
                              tooltip: '重新生成',
                              iconSize: SpbSpacing.lg,
                              onPressed: widget.onRegenerate,
                              icon: Icon(
                                Icons.refresh,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          if (widget.onFeedback != null) ...[
                            IconButton(
                              key: const ValueKey('assistant-feedback-up'),
                              tooltip: '有帮助',
                              iconSize: SpbSpacing.lg,
                              onPressed: () => widget.onFeedback!(true),
                              icon: Icon(
                                widget.feedback == true
                                    ? Icons.thumb_up
                                    : Icons.thumb_up_outlined,
                                color: widget.feedback == true
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('assistant-feedback-down'),
                              tooltip: '没帮助',
                              iconSize: SpbSpacing.lg,
                              onPressed: () => widget.onFeedback!(false),
                              icon: Icon(
                                widget.feedback == false
                                    ? Icons.thumb_down
                                    : Icons.thumb_down_outlined,
                                color: widget.feedback == false
                                    ? scheme.error
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
            ),
            if (!isStreaming && text.isNotEmpty)
              Semantics(
                liveRegion: true,
                container: true,
                label: '回复已完成',
                child: const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }

  /// 用本仓库设计令牌微调 Markdown 各元素的呈现。
  ///
  /// 只覆盖**外观**（圆角 / 间距 / 颜色取自 ColorScheme），结构交给库默认。
  /// 字段留空即回退到库默认值，故追加样式不会改动未提及的元素。
  static GptMarkdownStyleSheet _styleSheet(ColorScheme scheme) =>
      GptMarkdownStyleSheet(
        // 代码块：比气泡底色再沉一档，并收敛圆角到设计令牌。
        codeBlock: CodeBlockStyle(
          backgroundColor: scheme.surfaceContainerHigh,
          borderColor: SpbLine.hairline(scheme),
          borderRadius: const Radius.circular(SpbRadius.sm),
        ),
        // 行内 `code`：与代码块同色系，保持视觉一致。
        inlineCode: InlineCodeStyle(
          backgroundColor: scheme.surfaceContainerHigh,
          borderColor: SpbLine.hairline(scheme),
          borderRadius: const Radius.circular(SpbRadius.xs),
        ),
        // 引用条：用 outline 而非默认的 onSurfaceVariant，与卡片边框同语义。
        blockQuote: BlockQuoteStyle(
          barColor: scheme.outline,
          backgroundColor: scheme.surfaceContainerHigh,
        ),
        // 表格：单元格内边距与卡片对齐。
        table: TableStyle(
          borderColor: SpbLine.hairline(scheme),
          cellPadding: const EdgeInsets.symmetric(
            horizontal: SpbSpacing.sm,
            vertical: SpbSpacing.xs,
          ),
          headerBackground: scheme.surfaceContainerHigh,
        ),
        // 链接：用 primary 色显式标出（默认取 theme.linkColor，桌面端未配置）。
        link: LinkStyle(color: scheme.primary),
      );
}
