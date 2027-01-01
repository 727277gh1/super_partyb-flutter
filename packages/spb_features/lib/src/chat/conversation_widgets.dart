import 'package:flutter/material.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

/// 溢出菜单的一项（窄屏时收纳 AppBar 的低频入口）。
///
/// 见 [ConversationPage.overflowItems] 与 issue #31。
class ConversationOverflowItem {
  const ConversationOverflowItem({
    required this.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  /// 菜单项的测试键。
  ///
  /// **不要**复用宽屏那个 `IconButton` 的 key：同一个 key 指向两种交互会让
  /// 断言的含义随窗口宽度漂移（宽屏找到按钮、窄屏找到菜单项）。
  final Key key;

  final IconData icon;

  final String label;

  /// 点击动作。null = 该项禁用（如 `_group` 未就绪）。
  ///
  /// ## 为什么是禁用而不是不传这一项
  ///
  /// 与 AppBar 图标同一取舍（见 [ConversationPage.actions] 的注释）：入口
  /// 消失会让用户以为「本端不支持这个功能」，而置灰只说明「现在还用不了」。
  final VoidCallback? onTap;
}

/// 习惯规则校准（`habit_pattern_recalibrated`）：一行弱化提示。
///
/// ## 为什么是「提示行」而不是卡片
///
/// 它没有可点的动作（不是确认、不是建议），信息量只有「谁、从什么级别到什么
/// 级别、为什么」。做成卡片会与建议卡/自动执行卡抢视觉权重，而用户此刻要看的
/// 是回复本身。样式与 [ConversationDiagnosticNotice] 同一族：浅色窄条 + 图标，不用告警色
/// （这不是错误，是服务端按反馈做出的**正常调整**）。
class ConversationHabitRecalibrationRow extends StatelessWidget {
  const ConversationHabitRecalibrationRow({super.key, required this.item});

  final HabitRecalibrationItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: ValueKey('habit-recalibration-${item.id}'),
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: SpbSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.tune,
              size: SpbSpacing.lg,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: SpbSpacing.sm),
            Expanded(
              child: SelectableText(
                item.summary,
                style: SpbType.listMeta(Theme.of(context).textTheme)
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 未知事件类型（契约漂移的可见出口，见 [UnknownEventItem] 的类文档）。
///
/// ## 为什么必须渲染，哪怕它「不该出现」
///
/// 这一行的存在本身就是信号：客户端版本落后于服务端，某个时间线事件它不认识。
/// 静默丢弃时用户只会觉得「回答缺了一块」，没有任何可归因线索；而这一行至少
/// 给出类型名，排障者能直接对照服务端目录。
///
/// 样式刻意**弱化**（比诊断条更轻）：它不是服务端故障，而是本客户端的覆盖缺口，
/// 不该在视觉上压过正文本体。
class ConversationUnknownEventRow extends StatelessWidget {
  const ConversationUnknownEventRow({super.key, required this.item});

  final UnknownEventItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final times = item.count > 1 ? '（×${item.count}）' : '';
    return Padding(
      key: ValueKey('unknown-event-${item.id}'),
      padding: const EdgeInsets.symmetric(vertical: SpbSpacing.xs),
      child: Text(
        '未知事件：${item.eventType}$times（客户端可能需要升级）',
        // 弱化但不越界（#127）：`outline` 是边框角色，12px 文字用它只有
        // 4.27:1；CJK 斜体是引擎的**合成倾斜**，可读性比拉丁字母更差。
        // 这条是「客户端覆盖缺口」的兼容性提示（不是要用户处理的告警），
        // 故取文字角色 onSurfaceVariant，层级靠括号里的说明而不是靠颜色。
        style: SpbType.listMeta(Theme.of(context).textTheme)
            ?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }
}

/// 语音播报状态条：展示播报进行到哪一步 / 为什么失败。
///
/// ## 只做状态展示（不播放）
///
/// 本组件**只**渲染一行状态文字，不提供播放控件，也不持有音频句柄；
/// 音频文件本身仍走交付物同步（见 `tts_audio_path.dart`）。
///
/// ## 三态文案
///
/// | 阶段 | 文案 | 来源 |
/// |---|---|---|
/// | idle | （不展示） | —— 由调用方 [TtsStatus.hasStatus] 拦住 |
/// | started | 正在生成语音… | 逐字对齐 webapp `ChatMessageList` |
/// | completed | 语音已生成 | 本轮额外展示（见下） |
/// | failed | 服务端 `message`，兜底「语音生成失败。」 | webapp 同 |
///
/// ## ⚠️ 与 webapp 的**有意偏离**：completed 也展示
///
/// webapp 的注释写明「完成不额外提示」（`ttsStatus === "starting"` 与
/// `"failed"` 两个分支，无 completed 分支）。本任务验收明确要求「三种状态
/// 各自渲染」，且完成态确实承载信息（分段数），故这里显式展示。
/// 若将来要求逐字对齐 webapp，删掉 completed 分支即可。
class ConversationTtsStatusBar extends StatelessWidget {
  const ConversationTtsStatusBar({super.key, required this.status});

  final TtsStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final failed = status.phase == TtsPhase.failed;
    final parts = status.parts;

    return Material(
      key: const ValueKey('conversation-tts-status'),
      // 失败用 errorContainer 与其它状态条区分：它是**需要用户知道**的负面
      // 结果（服务端文案也强调「本次文本回复不受影响」，即"别担心，但要知道"）；
      // 进行中/完成用中性的 surfaceContainerHighest（同上下文用量条）。
      color: failed ? scheme.errorContainer : scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.md,
          vertical: SpbSpacing.sm,
        ),
        child: Row(
          children: [
            if (status.phase == TtsPhase.started)
              SpbSpinner(color: scheme.onSurfaceVariant)
            else
              Icon(
                failed ? Icons.warning_amber_outlined : Icons.graphic_eq,
                size: SpbSpacing.lg,
                color: failed
                    ? scheme.onErrorContainer
                    : scheme.onSurfaceVariant,
              ),
            const SizedBox(width: SpbSpacing.sm),
            Expanded(
              child: Text(
                _text(status),
                key: const ValueKey('conversation-tts-status-text'),
                style: textTheme.bodySmall?.copyWith(
                  color: failed
                      ? scheme.onErrorContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            // 已完成段数：只在有值时显示（started 阶段无从得知）。
            if (parts != null && parts > 0 && status.phase != TtsPhase.failed)
              Text(
                '$parts 段',
                key: const ValueKey('conversation-tts-status-parts'),
                style: SpbType.listMeta(textTheme)
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );
  }

  /// 状态文案。
  ///
  /// 失败优先用服务端给的 `message`（已是可直接展示的中文，且区分「全失败」与
  /// 「部分成功」两种情形），缺失时兜底——与 webapp 的
  /// `turn.ttsErrorMessage || "语音生成失败。"` 同口径。
  static String _text(TtsStatus s) {
    switch (s.phase) {
      case TtsPhase.idle:
        // 调用方用 hasStatus 拦住 idle，不应走到这里；给出空串而非抛异常，
        // 避免上游漏判时把整页崩掉。
        return '';
      case TtsPhase.started:
        return '正在生成语音…';
      case TtsPhase.completed:
        return '语音已生成';
      case TtsPhase.failed:
        final msg = s.message;
        return (msg != null && msg.isNotEmpty) ? msg : '语音生成失败。';
    }
  }
}

/// 顶部读数区：token 消耗（账单）+ 上下文窗口（水位）。
///
/// ## 为什么贴在时间线顶部
///
/// 它是**资源占用读数**（每次压缩 / 每轮收尾刷新），与「当前在聊什么」无关，
/// 故贴顶常驻；而 `TurnStatusStrip` 描述的是「正在跑的那个 turn」，
/// 语义上属于时间线底部。两者位置不同是**有意**的，不要为了对称把它们并排。
///
/// ## 两行的语义不同，不可合并
///
/// - 「Token 消耗」（[GroupUsageSummary]）：`token_usage` 事件求和，**计费口径**
///   ——这个对话总共烧了多少 token，单调递增；
/// - 「上下文」（[ContextUsage]）：`context_update` 快照，**窗口水位**
///   ——当前占多少窗口，compaction 后会变小。
///
/// 塞进同一个「已用 / 窗口」会得到一个既不解释账单也不解释压缩的数字
/// （webapp `WorkbenchStatusSidebar` 的注释逐字说明过这一点）。
///
/// ## 对齐 webapp
///
/// `apps/webapp/messages/zh.json`：`tokensBurned`/`tokenInput`/`tokenOutput`/
/// `tokenCached`/`tokenRequests`/`contextWindow`。取值口径与
/// `WorkbenchStatusSidebar` 一致：
///
/// - 消耗 = `input + output`（**cached 不加总**——它是 input 的子集，加了就
///   重复计数）；只在 `calls > 0`（有账单记录）时渲染，否则连零行都不出
///   ——「还没有记录」与「消耗为 0」是两回事；
/// - 缓存只在 `cached_tokens > 0` 时括注；
/// - 上下文只在 `used` 与 `size` 都已知时显示 token 行；
/// - 费用只在 `amount > 0` 时显示（Go 后端从不发射，实际运行时不存在）。
///
/// ## `first_at` 的提示
///
/// `token_usage` 事件从引入该能力的部署时点起才有，数字不覆盖更早的历史 turn。
/// 故把首条事件时间以 Tooltip（移动端长按）的形式挂在消耗行上：
/// 「统计自 X 起（更早的会话无记录）」——不弹、不阻塞，但想核实的人能找到。
class ConversationUsageBar extends StatefulWidget {
  const ConversationUsageBar({
    super.key,
    required this.contextUsage,
    required this.groupUsage,
  });

  final ContextUsage? contextUsage;
  final GroupUsageSummary? groupUsage;

  @override
  State<ConversationUsageBar> createState() => ConversationUsageBarState();
}

/// 默认**收起为一行**，点按展开明细。
///
/// 早期实现把「Token 消耗 / 输入输出明细 / 上下文水位」纵向堆三行，占掉
/// 接近三行正文的高度——它是**读数**，不该比正文更占地方。现改为：
///
/// - 收起态：`Wrap` 并排「Token 消耗 150 · 请求 3 次」与「上下文 50K / 200K」
/// （窄屏 Wrap 自动换行到第二行——仍是行内折行，不会溢出）；
/// - 明细行（输入 / 缓存 / 输出）**只在展开时**渲染，右上角箭头提示可展开；
/// - 整条 bar 可点（`behavior: translucent`，空白处也算命中）。
class ConversationUsageBarState extends State<ConversationUsageBar> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final totals = (widget.groupUsage != null && widget.groupUsage!.hasData)
        ? widget.groupUsage!.totals
        : null;
    final usage = (widget.contextUsage != null && widget.contextUsage!.hasData)
        ? widget.contextUsage
        : null;
    final cost = usage?.cost;
    final style = textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);

    final chips = <Widget>[
      if (totals != null)
        Text(
          'Token 消耗 ${formatTokenCount(totals.burnedTokens)} · 请求 ${totals.calls} 次',
          key: const ValueKey('conversation-usage-tokens'),
          style: style,
        ),
      if (usage != null)
        Text(
          // 只在两端都已知时拼「X / Y」：只有 used 时拼出「12K / null」
          // 比只显示「12K」更糟（用户会以为窗口未知是缺陷）。
          (usage.used != null && usage.size != null)
              ? '上下文 ${formatTokenCount(usage.used!)} / ${formatTokenCount(usage.size!)}'
              : '上下文 ${formatTokenCount(usage.used ?? usage.size ?? 0)}',
          key: const ValueKey('conversation-context-usage-tokens'),
          style: style,
        ),
      // 费用：Go 后端从不发射（见 ContextUsage 类文档），故实际运行时
      // 这一段不渲染。不用 0 伪造——「未提供」与「花了 0 元」是两回事。
      if (cost != null && cost.amount > 0)
        Text(
          '费用 \$${cost.amount.toStringAsFixed(4)} ${cost.currency}',
          key: const ValueKey('conversation-context-usage-cost'),
          style: SpbType.listMeta(textTheme)
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
    ];

    final hasDetail = totals != null;

    return Material(
      key: const ValueKey('conversation-context-usage'),
      // 与连接/活动条区分：用量是中性读数而非「临时状态」，用 surfaceContainer
      // 而非 secondaryContainer，视觉上不与「正在执行」混淆。
      color: scheme.surfaceContainerHighest,
      child: SpbPressable(
        // 没有明细可展开时整个收起点按无意义，不吞手势。
        onTap: hasDetail ? () => setState(() => _expanded = !_expanded) : null,
        borderRadius: BorderRadius.zero,
        hoverBorder: false,
        hoverElevation: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: SpbSpacing.md,
            vertical: SpbSpacing.xs,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    Icons.data_usage,
                    size: SpbSpacing.md,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: SpbSpacing.sm),
                  Expanded(
                    // Wrap 而非 Row：320dp 下放不下时折到第二行（仍是行内折行，
                    // 不会 RenderFlex overflow），AGENTS.md 的窄屏取向。
                    child: Wrap(
                      spacing: SpbSpacing.md,
                      runSpacing: 2,
                      children: chips,
                    ),
                  ),
                  if (hasDetail)
                    Tooltip(
                      message: _expanded ? '收起明细' : '展开明细（输入 / 缓存 / 输出）',
                      child: Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up
                            : Icons.keyboard_arrow_down,
                        size: SpbSpacing.lg,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              // 明细行只在展开时渲染——收起态只保留一行读数。
              SpbCollapsible(
                key: const ValueKey('conversation-usage-detail-size'),
                expanded: hasDetail && _expanded,
                child: totals == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(
                          top: SpbSpacing.xs,
                          left: SpbSpacing.md + SpbSpacing.sm,
                        ),
                        child: ConversationUsageTotalsLines(totals: totals),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 消耗的明细行（**只在展开时**渲染）。
///
/// 总量行（「Token 消耗 X · 请求 N 次」）已上提为收起态的 chip（见
/// [ConversationUsageBarState]），这里只剩「输入 / 缓存 / 输出」一行：拆出去的目的是
/// 让默认视图只占一行，明细点开才看。
///
/// 缓存是 input 的子集：只括注，不参与加总（加总即双计）。
class ConversationUsageTotalsLines extends StatelessWidget {
  const ConversationUsageTotalsLines({super.key, required this.totals});

  final GroupUsageTotals totals;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final style = textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final cached = totals.cachedTokens;
    final firstAt = totals.firstAtTime;

    final detail =
        '输入 ${formatTokenCount(totals.inputTokens)}'
        '${cached > 0 ? '（缓存 ${formatTokenCount(cached)}）' : ''}'
        ' · 输出 ${formatTokenCount(totals.outputTokens)}';

    Widget line = Text(
      detail,
      key: const ValueKey('conversation-usage-breakdown'),
      style: style,
    );

    if (firstAt != null) {
      line = Tooltip(
        message:
            '统计自 ${firstAt.year}-'
            '${firstAt.month.toString().padLeft(2, '0')}-'
            '${firstAt.day.toString().padLeft(2, '0')}'
            ' 起（更早的会话无记录）',
        child: line,
      );
    }
    return line;
  }
}

/// token 数文案（与 webapp `formatTokenCount` 逐字对齐）。
///
/// webapp 口径：≥ 1000 时用 K，整数不带小数（`12K`）、非整数一位小数（`12.5K`）；
/// < 1000 时直接输出数字。
///
/// 负数按 0 处理：服务端异常载荷不应产出「已用 -1」这种读数。
@visibleForTesting
String formatTokenCount(int n) {
  if (n <= 0) return '0';
  if (n >= 1000) {
    final k = n / 1000;
    return k % 1 == 0 ? '${k.toInt()}K' : '${k.toStringAsFixed(1)}K';
  }
  return '$n';
}

/// 离线时间线提示条（issue #26 切片 B / issue #29）。
///
/// ## 为什么需要它
///
/// 回填失败时用缓存渲染，若不给任何提示，用户看到的是**一份陈旧且不再更新
/// 的历史**——他会以为「对方没再说话」，而不是「我掉线了」。
///
/// ## 为什么没有「重试」按钮（与 `GroupListPage._CacheNotice` 不同）
///
/// 列表页那条可以「重试」是因为重试的代价小（一次列表请求）。对话页的重试
/// 要重拉整段 timeline 并**重建缓冲**，而重连本身已有入口（AppBar 的连接
/// 指示器 `onReconnect`）——再加一个按钮会让两个入口做同一件事，且用户很难
/// 分辨它们。故这里只陈述事实。
///
/// ## 为什么没有时间戳（同样与列表页那条不同）
///
/// 列表缓存的 `fetchedAt` 是**整表写入**的单一时刻，问「多旧」有意义。
/// timeline 缓存是**增量 upsert**（分页逐段追加），整 group 没有单一写入
/// 时刻；拿最大/最小 `cachedAt` 都不代表「这份历史有多旧」。与其编一个
/// 看起来精确实则误导的时间，不如只说「可能不是最新」。
class ConversationOfflineTimelineNotice extends StatelessWidget {
  const ConversationOfflineTimelineNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      key: const ValueKey('conversation-offline-timeline'),
      // 与 `GroupListPage._CacheNotice` 同色：提示而非警告（数据是**有效**的，
      // 只是旧）——与错误色区分开。
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SpbSpacing.md,
          vertical: SpbSpacing.sm,
        ),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off,
              size: SpbIconSize.compact,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: SpbSpacing.sm),
            Expanded(
              child: Text(
                // 不写「已中断」也不写「正在重试」：与 `TurnStatusKind.stalled` 同一
                // 原则——客户端不跟踪重试，没有证据就不编造。
                '离线数据 · 当前显示的是本地缓存的历史',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「回到最新」浮动按钮（锚点态专用，见 `_ConversationPageState._backToLatest`）。
///
/// ## 为什么是浮在时间线底部，而不是放进 AppBar
///
/// 回答的是「我被送到历史里了，怎么回去」——这是**与滚动位置相关**的动作，
/// 放在它影响的那个区域（时间线底部，也就是「最新」的方向）；放进 AppBar 会
/// 与一堆全局入口并列，看起来像「刷新」而不是「回到底部」。
///
/// ## `notice` 槽位（issue #87 的回归修法）
///
/// 锚点解析失败（目标轮不在已加载范围且补页无果）时，**没有**任何入口能让
/// 用户把 URL 里的 `?turn=` 交出去——提示是 SnackBar，几秒就消失，而锚点
/// 值仍挂在 widget 上：随后的每一批 items 都会重试一次注定失败的定位，且
/// 期间用户永远不能跟随新消息（`_following` 恰好在启动时刻被关掉了）。
/// 故这里复用本按钮的浮层位置作为常驻出口：`notice` 非 null 时它变成一条
/// **提示卡**（不可点「回到最新」，点它=放弃该锚点）——锚点态的两个出口
/// （「回到最新」/「找不到」）共用同一个视觉位置，用户不需要学第二个 UI。
///
/// 纯展示组件（只收回调与提示文案），故不需要任何页面状态。
class ConversationBackToLatestButton extends StatelessWidget {
  const ConversationBackToLatestButton({
    super.key,
    required this.onTap,
    this.notice,
  });

  final VoidCallback onTap;

  /// 非 null = 锚点解析失败态：渲染提示卡而不是「回到最新」。
  final String? notice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (notice != null) {
      return SpbGlassSurface(
        key: const ValueKey('conversation-anchor-notice'),
        borderRadius: SpbRadius.cardAll,
        child: SpbPressable(
          borderRadius: SpbRadius.cardAll,
          hoverBorder: false,
          hoverElevation: false,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SpbSpacing.md,
              vertical: SpbSpacing.sm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.manage_search,
                  size: SpbIconSize.inline,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: SpbSpacing.sm),
                Flexible(
                  child: Text(
                    notice!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: SpbSpacing.sm),
                Text(
                  '返回最新',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return SpbGlassSurface(
      key: const ValueKey('conversation-back-to-latest'),
      borderRadius: BorderRadius.circular(SpbRadius.pill),
      child: SpbPressable(
        borderRadius: BorderRadius.circular(SpbRadius.pill),
        hoverBorder: false,
        hoverElevation: false,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: SpbSpacing.md,
            vertical: SpbSpacing.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.arrow_downward,
                size: SpbIconSize.inline,
                color: scheme.primary,
              ),
              const SizedBox(width: SpbSpacing.xs),
              Text(
                '回到最新',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 上翻查看历史时新消息到达的入口：显示数量，点一下回到最新。
class ConversationNewMessagesButton extends StatelessWidget {
  const ConversationNewMessagesButton({
    super.key,
    required this.count,
    required this.onTap,
  });

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = '$count 条新消息';
    return Semantics(
      liveRegion: true,
      button: true,
      label: label,
      child: SpbGlassSurface(
        key: const ValueKey('conversation-new-messages'),
        borderRadius: BorderRadius.circular(SpbRadius.pill),
        child: SpbPressable(
          borderRadius: BorderRadius.circular(SpbRadius.pill),
          hoverBorder: false,
          hoverElevation: false,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SpbSpacing.md,
              vertical: SpbSpacing.md,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.arrow_downward,
                  size: SpbIconSize.inline,
                  color: scheme.primary,
                ),
                const SizedBox(width: SpbSpacing.xs),
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 连接状态指示（AppBar 右侧）。
///
/// 非已连接态时变为可点的「重连」入口；已连接态是纯展示。
/// AppBar 上的溢出菜单（窄屏收纳低频入口）。
///
/// ## 为什么用 `PopupMenuButton` 而不是 `MenuAnchor`
///
/// `PopupMenuButton` 自带定位、键盘导航与关闭语义，且 `itemBuilder` 在每次
/// 打开时重建——后者正好让「`_group` 刚加载完」这类状态在下次打开菜单时生效。
/// `MenuAnchor` 需要自己管 `MenuController` 与关闭时机，收益为零。
///
/// ## 菜单项的禁用而不是隐藏
///
/// [ConversationOverflowItem.onTap] 为 null 的项渲染成**禁用**（`enabled: false`），
/// 与 AppBar 图标同一取舍：入口消失会让用户以为「本端不支持」，置灰只说明
/// 「现在还用不了」。
class ConversationOverflowMenu extends StatelessWidget {
  const ConversationOverflowMenu({
    super.key,
    required this.items,
    required this.onSearch,
    this.onTurns,
  });

  /// 调用方交来的低频入口；null = 没有（此时菜单里只有页面自己的两项）。
  final List<ConversationOverflowItem>? items;

  /// 「在本对话中搜索」的动作（由页面提供，见 [ConversationPage.overflowItems]）。
  final VoidCallback onSearch;

  /// 轮次列表（§6.94）；null = 轮次太少，不摆这一项。
  final VoidCallback? onTurns;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<VoidCallback>(
      popUpAnimationStyle: spbOverlayAnimationStyle(context),
      key: const ValueKey('conversation-overflow-menu'),
      tooltip: '更多',
      // 回调用 `value` 而不是 `onSelected` + 枚举：条目本身就是「做什么」，
      // 再引入一个枚举只会多一层需要同步维护的映射。禁用项不进入
      // `onSelected`（`PopupMenuItem.enabled: false` 不可点）。
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        for (final item in items ?? const <ConversationOverflowItem>[])
          PopupMenuItem<VoidCallback>(
            key: item.key,
            value: item.onTap,
            enabled: item.onTap != null,
            child: ConversationOverflowMenuRow(
              icon: item.icon,
              label: item.label,
            ),
          ),
        // 轮次列表：窄屏没有刻度条，这是会话内跳轮的唯一入口。它不依赖
        // `_group`（数据就是已加载时间线），故与搜索一样常可用。
        if (onTurns != null) ...[
          const PopupMenuDivider(),
          PopupMenuItem<VoidCallback>(
            key: const ValueKey('menu-conversation-turns'),
            value: onTurns,
            child: const ConversationOverflowMenuRow(
              icon: Icons.list_alt,
              label: '轮次列表',
            ),
          ),
        ],
        // 搜索始终可用（它不依赖 `_group`）：搜的是已加载的时间线。
        const PopupMenuDivider(),
        PopupMenuItem<VoidCallback>(
          key: const ValueKey('menu-conversation-search'),
          value: onSearch,
          child: const ConversationOverflowMenuRow(
            icon: Icons.search_outlined,
            label: '在本对话中搜索',
          ),
        ),
      ],
    );
  }
}

/// 溢出菜单的一行（图标 + 文案）。
class ConversationOverflowMenuRow extends StatelessWidget {
  const ConversationOverflowMenuRow({
    super.key,
    required this.icon,
    required this.label,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: SpbSpacing.lg),
      const SizedBox(width: SpbSpacing.md),
      Text(label),
    ],
  );
}

class ConversationConnectionIndicator extends StatelessWidget {
  const ConversationConnectionIndicator({
    super.key,
    required this.state,
    this.onReconnect,
  });

  final SseState? state;

  /// 手动重连回调。为 null（或已连接）时不可点。
  final VoidCallback? onReconnect;

  /// 是否渲染点击手势。
  ///
  /// ## 为什么已连接态必须**不渲染**手势，而不是渲染一个 `onTap: null`
  ///
  /// 指示器就在 AppBar 右侧、紧邻常用区域。已连接时它每秒都会重绘（心跳虽不进
  /// 业务流，但状态流会在重连时变动），一个仍然存在的 `InkWell` 会：
  /// 1. 在水波纹与 `Semantics` 上把图标宣告成「可点」，而它其实什么都不做；
  /// 2. 在触屏上把「误碰一下」变成一次无意义的重连（重连会 teardown 当前流，
  ///    正在传输的帧会被丢掉）。
  ///
  /// 故这里按状态换 widget 树，而不是给同一个树换个空回调。
  bool get _clickable => onReconnect != null && state != SseState.connected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color color, String tooltip) = switch (state) {
      SseState.connected => (
        Icons.cloud_done_outlined,
        SpbStatusColors.of(context).success,
        '已连接',
      ),
      SseState.connecting => (Icons.cloud_queue, scheme.primary, '连接中'),
      SseState.reconnecting => (Icons.cloud_sync, scheme.error, '重连中…'),
      SseState.failed => (Icons.cloud_off, scheme.error, '连接失败'),
      SseState.idle || null => (Icons.cloud_outlined, scheme.outline, '未连接'),
    };

    // 内边距在两个分支下**相同**：否则可点/不可点切换时图标会左右移动
    // （与停止按钮选「禁用而非隐藏」同一个理由：AppBar 宽度必须恒定）。
    final iconWidget = SizedBox.square(
      dimension: SpbTheme.isDesktopPlatform(context) ? 32 : 48,
      child: Center(
        child: Icon(icon, size: SpbSpacing.lg, color: color),
      ),
    );

    return Tooltip(
      key: const ValueKey('conversation-connection-indicator'),
      message: _clickable ? '$tooltip（点击重连）' : tooltip,
      child: _clickable
          ? InkWell(
              onTap: onReconnect,
              customBorder: const CircleBorder(),
              child: iconWidget,
            )
          : iconWidget,
    );
  }
}

/// 归属判定提示。
class ConversationRoutingNotice extends StatelessWidget {
  const ConversationRoutingNotice({super.key, this.reason});

  final String? reason;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 文案与气泡徽标共用同一映射（[routingAttributionNotice]）：新建/切换用
    // 短标签，未知原因原样透传；映射后仍为 null（理论上到不了——归约层已把
    // 无聊孤儿丢弃）时退回旧的通用文案。
    final notice = routingAttributionNotice(reason: reason);
    final text = notice?.label ?? '已自动判定归属';
    return Align(
      alignment: Alignment.center,
      child: Text(
        text,
        style: SpbType.listMeta(Theme.of(context).textTheme)
            ?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }
}

/// 错误项。
/// 目标自动推进停止提示（`goal_gate_stopped`）。
///
/// ## 为什么用窄条而不是错误卡
///
/// 「自动推进停止」不是错误：`goal_completed` 是**成功终态**。用
/// `ErrorBanner` 的红底会让「目标已实现」看起来像失败。故与
/// [ConversationRoutingNotice] 同一形式（居中窄条 + 弱化色），只在有轮次信息时补一行副文案。
///
/// ## 文案来自领域层，不在这里 switch reason
///
/// 映射规则（reason → 中文）属于领域知识，且需与 miniapp 逐条一致，故放在
/// [GoalGateStoppedItem.message]（可无头单测）。本组件只负责排版。
class ConversationGoalGateStoppedNotice extends StatelessWidget {
  const ConversationGoalGateStoppedNotice({super.key, required this.item});

  final GoalGateStoppedItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final turns = item.turnCountLabel;

    return Align(
      alignment: Alignment.center,
      child: Column(
        key: const ValueKey('goal-gate-stopped-notice'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            item.message,
            textAlign: TextAlign.center,
            style: SpbType.listMeta(textTheme)
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (turns != null)
            Text(
              turns,
              textAlign: TextAlign.center,
              style: SpbType.listMeta(textTheme)
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

/// 任务轮次诊断提示（`goal_gate_replan`）。
///
/// ## 为什么和「已停止」分开一个组件
///
/// [ConversationGoalGateStoppedNotice] 说的是「停了，需要人动」，本项说的是「还在跑，但这
/// 一轮先回头审计划」——**结论相反**。两者会在自动推进过程中交替出现（诊断轮
/// 之后可能正常续跑，也可能撞上限变停机）。同一样式会让用户把「它还在自己
/// 折腾」误读成「它停了」，而那恰好是他决定要不要手动介入的瞬间。
///
/// ## 为什么用 troubleshoot 图标而不是 info
///
/// 「诊断规划」是**检查/排查**语义，troubleshoot（放大镜+扳手）能直接传达；
/// info 已归 [ConversationDiagnosticNotice]（会话绑定失效），复用会让两种完全不同的事件
/// 在视觉上撞车。
///
/// ## 文案来自领域层
///
/// 缺 `task_title` / `rounds` 时的退化规则属领域知识（且要避免「占用 0 轮」这种
/// 自相矛盾的兜底），故放在 [GoalGateReplanItem.userText]（可无头单测）。
/// 本组件只负责排版。
class ConversationGoalGateReplanNotice extends StatelessWidget {
  const ConversationGoalGateReplanNotice({super.key, required this.item});

  final GoalGateReplanItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Align(
      alignment: Alignment.center,
      child: Row(
        key: const ValueKey('goal-gate-replan-notice'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.troubleshoot_outlined,
            size: SpbSpacing.lg,
            color: scheme.primary,
          ),
          const SizedBox(width: SpbSpacing.xs),
          Flexible(
            child: Text(
              item.userText,
              textAlign: TextAlign.center,
              style: SpbType.listMeta(textTheme)
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// 自动续跑排程提示（`schedule_created`）。
///
/// ## 为什么与 [ConversationGoalGateStoppedNotice] 同形式但分开一个组件
///
/// 两者语义相反（即将继续 vs 已停止），且**可能交替出现**（一轮排程 → 下轮
/// 熔断停止）。用同一组件会让「停止」与「继续」看起来一模一样，而那正是用户
/// 最需要分清的两个结论。故文案与图标都不同，排版形式保持一致（都是居中窄条）。
///
/// ## 为什么用 timer 图标而不是 info
///
/// 「过多久会接着跑」是**时间**语义，timer 能直接传达「等待中」。
/// 用 info 会与 [ConversationDiagnosticNotice] 的图标撞车。
///
/// ## 文案来自领域层
///
/// 秒数与轮次的拼接规则属领域知识（且需处理字段缺失的退化），故放在
/// [ScheduleCreatedItem.userText]（可无头单测）。本组件只负责排版。
class ConversationScheduleCreatedNotice extends StatelessWidget {
  const ConversationScheduleCreatedNotice({super.key, required this.item});

  final ScheduleCreatedItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Align(
      alignment: Alignment.center,
      child: Row(
        key: const ValueKey('schedule-created-notice'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.timer_outlined,
            size: SpbSpacing.lg,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: SpbSpacing.xs),
          Flexible(
            child: Text(
              item.userText,
              textAlign: TextAlign.center,
              style: SpbType.listMeta(textTheme)
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// 诊断提示（`pigo_session_missing`）。
///
/// ## 为什么单独一个组件而不是复用 [ConversationRoutingNotice]
///
/// 两者的可见度不同：归属判定是每次路由都可能出现的常规信息，而「会话绑定
/// 失效」是**罕见且重要**的降级事件（用户会直接感知为上下文丢失）。用同一
/// 弱化样式会让这条关键线索在长对话里被忽略。故用带图标的浅色窄条，但**不用**
/// 错误红底——服务端已经处理了（新建会话继续），用户需要的是解释而非告警。
class ConversationDiagnosticNotice extends StatelessWidget {
  const ConversationDiagnosticNotice({super.key, required this.item});

  final DiagnosticNoticeItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SpbCard.group(
      key: const ValueKey('diagnostic-notice'),
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: SpbSpacing.cardPadding,
        child: Row(
          children: [
            Icon(
              Icons.info_outline,
              size: SpbSpacing.lg,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: SpbSpacing.sm),
            Expanded(
              child: SelectableText(
                item.content,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
