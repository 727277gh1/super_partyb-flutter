import 'package:flutter/material.dart';

import 'package:spb_design/spb_design.dart';

import '../chat/assistant_message_bubble.dart';

/// 助手页（免手快速对话）的纯展示组件。
///
/// ## 为什么单独一个文件
///
/// 页面的 State 已经承担语音相位、决策、改写、播报与门控；把「助手长什么样」
/// 也塞进同一个 5000 行文件，会让每次改版都要在最贵的逻辑里找渲染代码。
/// 这里的每个组件都是**无状态**的：入参是已经算好的 view model 与回调，
/// 不读页面字段、不碰 `setState`。
///
/// ## 为什么不放 `spb_ui`
///
/// 这些组件带业务语义（「助手身份」「播报状态」「一问一答」），`spb_ui`
/// 只放无业务语义的通用件（见 AGENTS §4 的判据表）。

/// 助手身份：**由回复轮次解析**，不是本地猜测的「上次落点」。
///
/// ## 为什么提交前是空的
///
/// 无归属入口在提交前没有 group：归属由服务端分类链判定（§6.7），客户端
/// 若拿「上次落点」当当前 group 展示，用户会以为这句话一定发进那个对话。
/// 故身份只在轮次绑定后（`group_id` / `agent_id` 到达）才出现，之前显示
/// 中性的「助手」。
@immutable
class AssistantIdentity {
  const AssistantIdentity({
    this.agentId = '',
    this.agentName = '',
    this.groupTitle = '',
  });

  final String agentId;

  /// agent 展示名；空表示宿主没提供名称表（服务端 group 列表不带 agent 名）。
  final String agentName;

  /// 目标对话标题（服务端 `group_title`，可能为空）。
  final String groupTitle;

  /// 是否已知道「在跟谁说话」。
  bool get isKnown => agentName.isNotEmpty || groupTitle.isNotEmpty;

  /// 标题：agent 名优先，其次对话标题，都没有时退回「助手」。
  String get label => agentName.isNotEmpty
      ? agentName
      : (groupTitle.isNotEmpty ? groupTitle : '助手');

  /// 副标题：对话标题（与标题重复时不显示）。
  String get subtitle =>
      groupTitle.isNotEmpty && groupTitle != label ? groupTitle : '';

  /// 头像上的首字：中文取首字，英文名取首字母。
  String get initial {
    final text = agentName.trim();
    if (text.isEmpty) return '助';
    return text.characters.first.toUpperCase();
  }

  AssistantIdentity copyWith({
    String? agentId,
    String? agentName,
    String? groupTitle,
  }) => AssistantIdentity(
    agentId: agentId ?? this.agentId,
    agentName: agentName ?? this.agentName,
    groupTitle: groupTitle ?? this.groupTitle,
  );

  /// 是否与另一个身份是「同一个助手」。
  ///
  /// 对话流里的身份只在**与顶栏不同**时才重复出现：同一 agent 每条都带
  /// 头像与名字是噪音（会话页也不这么排），但换 agent 的那一轮必须标注——
  /// 服务端分类链会把不同句子落到不同 group（§6.7）。
  bool sameAssistantAs(AssistantIdentity other) =>
      agentId == other.agentId && label == other.label;

  @override
  bool operator ==(Object other) =>
      other is AssistantIdentity &&
      other.agentId == agentId &&
      other.agentName == agentName &&
      other.groupTitle == groupTitle;

  @override
  int get hashCode => Object.hash(agentId, agentName, groupTitle);
}

/// 助手页顶栏：身份 + 采集状态（麦克风图标）+ 关闭。
///
/// 状态文字与图标都随真实相位变化：麦克风已暂停就不挂「正在听」的图标
/// （§6.125 §2「状态条必须说真话」）。图标是**有语义的**，故带
/// `Semantics(label:)`；文字同时存在，颜色不承担唯一语义。
class AssistantHeader extends StatelessWidget {
  const AssistantHeader({
    super.key,
    required this.identity,
    required this.status,
    required this.statusIcon,
    required this.statusColor,
    required this.onClose,
    this.captureActive = false,
    this.onToggleCapture,
    this.listening = false,
    this.statusMaxLines = 2,
  });

  final AssistantIdentity identity;

  /// 状态文字（已按相位算好）。
  final String status;

  /// 状态图标：听 → 麦克风；暂停 → 关闭的麦克风；错误 → 错误图标。
  final IconData statusIcon;

  /// 状态色调（listening / busy / paused / error 各一档）。
  final Color statusColor;

  /// 是否正在采集：为真时图标带一圈静态光环（**不做**循环动画，
  /// 无限动画会让 widget test 的 `pumpAndSettle` 永不收敛）。
  final bool listening;

  final VoidCallback onClose;
  final int statusMaxLines;

  /// 采集是否已开启（决定开关的图标与语义，不是状态图标的重复）。
  ///
  /// 顶栏里的两个麦克风族图形分工不同：左边 `statusIcon` 只**表达状态**
  /// （在听 / 已暂停 / 播报中 / 出错），右边这个开关只**表达动作**
  /// （开始听 / 结束听写）。旧版把开关放在页面底部按钮条里，状态说
  /// 「未开始采集」而开关隔着整屏，用户得把两句拼起来才知道下一步点哪里
  /// （§11.27）。
  final bool captureActive;

  /// 采集开关；null 表示当前不可切换（正在发送 / 正在生成，与旧按钮同门控）。
  final VoidCallback? onToggleCapture;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _AssistantAvatar(initial: identity.initial),
        const SizedBox(width: SpbSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      identity.label,
                      key: const ValueKey('hands-free-agent-name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (identity.subtitle.isNotEmpty) ...[
                    const SizedBox(width: SpbSpacing.sm),
                    Flexible(
                      child: Text(
                        identity.subtitle,
                        key: const ValueKey('hands-free-group-title'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SpbType.listMeta(textTheme)
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: SpbSpacing.xxs),
              Row(
                children: [
                  _StatusMic(
                    icon: statusIcon,
                    color: statusColor,
                    listening: listening,
                  ),
                  const SizedBox(width: SpbSpacing.xs),
                  Expanded(
                    // 免手场景主要靠耳朵：状态变化用 liveRegion 播报；
                    // 视觉上最多两行，长错误全文留在语义标签里。
                    child: Semantics(
                      liveRegion: true,
                      label: status,
                      excludeSemantics: true,
                      child: Text(
                        status,
                        key: const ValueKey('hands-free-status'),
                        maxLines: statusMaxLines,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleMedium?.copyWith(
                          color: statusColor,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        // 采集开关：`overlay-continuous-voice` 是历史 key，测试与宿主都按它
        // 定位「开始听 / 结束听写」这个动作；控件从底部按钮条搬到顶栏，
        // key 保持不变以免连坐 40+ 处断言（§11.27）。
        IconButton.filledTonal(
          key: const ValueKey('overlay-continuous-voice'),
          onPressed: onToggleCapture,
          tooltip: captureActive ? '结束听写' : '开始听',
          icon: Icon(captureActive ? Icons.stop_circle_outlined : Icons.mic),
        ),
        IconButton(
          key: const ValueKey('hands-free-close'),
          onPressed: onClose,
          tooltip: '关闭',
          icon: const Icon(Icons.close),
        ),
      ],
    );
  }
}

class _AssistantAvatar extends StatelessWidget {
  const _AssistantAvatar({required this.initial});

  final String initial;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      // 头像本身不携带信息（名字就在旁边），对读屏隐藏避免重复。
      excludeSemantics: true,
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.primaryContainer,
          shape: BoxShape.circle,
        ),
        child: Text(
          initial,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: scheme.onPrimaryContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// 采集状态图标：麦克风族。
///
/// 听 → `mic`，未开始 → `mic_none`，暂停/关闭 → `mic_off`，错误 → `error_outline`。
/// 正在听时外面套一圈静态光环表示「开着的」——颜色之外还有形状差异，
/// 色觉障碍用户也能分辨。
class _StatusMic extends StatelessWidget {
  const _StatusMic({
    required this.icon,
    required this.color,
    required this.listening,
  });

  final IconData icon;
  final Color color;
  final bool listening;

  @override
  Widget build(BuildContext context) {
    final glyph = Icon(
      icon,
      key: const ValueKey('hands-free-status-icon'),
      size: 20,
      color: color,
    );
    if (!listening) return glyph;
    return Container(
      padding: const EdgeInsets.all(SpbSpacing.xxs),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.14),
      ),
      child: glyph,
    );
  }
}

/// 回复播报（TTS）的状态图标。
///
/// ## 为什么从「重播最近回复」大按钮改成图标
///
/// 免手页的主路径是「说完就发、听回复」，播报控制是**对当前这条回复**的
/// 次要动作；一个占满宽度的大按钮会把视线从正文拉走，也把固定操作条的
/// 唯一主按钮（发送）稀释成两个同级入口（§6.125 §11.16）。
///
/// 图标**表达状态**而不只是入口：
///
/// | 状态 | 图标 | 可点 | 含义 |
/// |---|---|---|---|
/// | 准备中 | `volume_up` + 禁用 | 否 | 语音还在合成/下载 |
/// | 播放中 | `volume_up`（实心色） | 是 | 再点从头重播 |
/// | 可播未播 | `volume_up` | 是 | 有语音，等用户点 |
/// | 本轮静音 | `volume_mute` | 是 | 自动播报关了，仍可手动播 |
/// | 不可用 | `volume_off` | 否 | 该群没开语音回复 |
///
/// 颜色不承担唯一语义：每种状态都有 tooltip 与语义标签说明。
enum AssistantTtsState {
  hidden,
  preparing,

  /// 正在播**思考旁白**（生成阶段的服务端填充语），正式回复语音还没到。
  ///
  /// 免手首播会把思考旁白与正式回复按到达顺序串成一条队列（§11.23），
  /// 所以用户先听到的是「让我看一下…」这类话。它与回复语音同属播报族，
  /// 但要能分辨：否则用户以为答案已经开始，却半天听不到正文。
  ///
  /// ## 判据是「正式回复语音还没到」，不是「当前段是旁白」
  ///
  /// 播放器当前段序号住在 `AgentMediaPreview` 内部（`playlistIndex` 只在
  /// 原生列表模式可信，单段回退模式下恒为 0），页面拿不到。而旁白**只在**
  /// 正式回复语音尚未到达时才被接入队列（`appendAudio` 丢弃迟到的旁白），
  /// 所以「队列里有旁白 且 正式回复前缀仍是空」在语义上等价于「此刻出声的
  /// 是旁白」。回复语音一到就切回 [playing]——那一刻起用户听到的会是正文，
  /// 哪怕旁白还剩半句（这种重叠不做二次判断，状态不该比音频更细）。
  thinking,
  playing,
  ready,
  muted,
  unavailable,
}

class AssistantTtsButton extends StatelessWidget {
  const AssistantTtsButton({
    super.key,
    required this.state,
    required this.onReplay,
  });

  final AssistantTtsState state;
  final VoidCallback? onReplay;

  static String labelFor(AssistantTtsState state) => switch (state) {
    AssistantTtsState.hidden => '',
    AssistantTtsState.preparing => '正在准备语音回复',
    AssistantTtsState.thinking => '正在播放思考旁白，正式回复随后开始',
    AssistantTtsState.playing => '正在播放回复语音，点按从头重播',
    AssistantTtsState.ready => '重播最近回复',
    AssistantTtsState.muted => '本次不自动播报，点按播放回复语音',
    AssistantTtsState.unavailable => '本群未开启语音回复',
  };

  @override
  Widget build(BuildContext context) {
    if (state == AssistantTtsState.hidden) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final enabled =
        state != AssistantTtsState.preparing &&
        state != AssistantTtsState.unavailable &&
        // 思考旁白阶段不给可点入口：此刻「重播」会按 §11.23 的规则把队列
        // 换成正式回复（还没到就是空队列），点了等于把正在播的声音掐掉。
        state != AssistantTtsState.thinking &&
        onReplay != null;
    final icon = switch (state) {
      AssistantTtsState.preparing => Icons.volume_up,
      AssistantTtsState.thinking => Icons.record_voice_over,
      AssistantTtsState.playing => Icons.volume_up,
      AssistantTtsState.ready => Icons.volume_up,
      AssistantTtsState.muted => Icons.volume_mute,
      AssistantTtsState.unavailable => Icons.volume_off,
      AssistantTtsState.hidden => Icons.volume_off,
    };
    final color = switch (state) {
      AssistantTtsState.playing => scheme.primary,
      AssistantTtsState.preparing ||
      AssistantTtsState.thinking ||
      AssistantTtsState.unavailable => scheme.onSurfaceVariant,
      _ => scheme.onSurface,
    };
    return IconButton(
      key: const ValueKey('hands-free-replay-reply'),
      onPressed: enabled ? onReplay : null,
      tooltip: labelFor(state),
      iconSize: 22,
      icon: Icon(icon, color: enabled ? color : scheme.onSurfaceVariant),
    );
  }
}

/// 助手「正在准备回复」：三点 + 文案 + 可选次要动作。
///
/// ## 为什么从页面底部的一条进度条挪到对话流里
///
/// 旧实现把 `LinearProgressIndicator` + 「停止等待」摆在 `_buildVoiceReplySection`
/// （草稿、提示之后）——等待状态与它要变成的那条回复隔着一屏，用户看不出
/// 「这是在等谁的回复」，看起来像页面另挂了一条与对话无关的进度条。
/// 挪到助手那一侧之后，等待本身就是对话的一部分：谁在准备回答、准备到哪一步。
///
/// 三点是**静态**的（递减透明度），不做循环动画：无限动画会让 widget test 的
/// `pumpAndSettle` 永不收敛（同 `_StatusMic` 的光环）。
class AssistantThinking extends StatelessWidget {
  const AssistantThinking({
    super.key,
    required this.label,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  /// 状态文案（如「正在想…」）；同时作为读屏的 liveRegion 文本。
  final String label;

  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: SpbRadius.cardAll,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SpbSpacing.md,
          SpbSpacing.sm,
          SpbSpacing.sm,
          SpbSpacing.xs,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                _TypingDots(color: scheme.primary),
                const SizedBox(width: SpbSpacing.sm),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      label,
                      key: const ValueKey('hands-free-thinking'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // 次要动作单独占一行：`停止等待（不撤回消息）` 在 360 dp +
            // 系统字号 3.0 下与三点、文案挤在同一行会溢出（§11.14）。
            if (onAction != null)
              TextButton(
                key: actionKey,
                onPressed: onAction,
                child: Text(actionLabel ?? ''),
              ),
          ],
        ),
      ),
    );
  }
}

/// 三个静态点（递减透明度）：表达「对方正在输入」而不引入循环动画。
class _TypingDots extends StatelessWidget {
  const _TypingDots({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      // 三点不携带信息（文案就在旁边），对读屏隐藏避免重复。
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final alpha in const [0.9, 0.55, 0.3])
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color.withValues(alpha: alpha),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 一问一答：用户那句（右对齐气泡）+ 助手回复（头像 + Markdown 正文）。
///
/// 用户侧用 `secondaryContainer` 气泡、助手侧不套气泡——对话流里两侧形态
/// 不同，用户才能一眼分清「我说的」与「助手说的」，而不是靠对齐猜。
class AssistantExchange extends StatelessWidget {
  const AssistantExchange({
    super.key,
    required this.utterance,
    required this.reply,
    required this.identity,
    required this.ttsState,
    required this.onReplay,
    this.streaming = false,
    this.selected = false,
    this.onSelect,
    this.textStyle,
    this.bodyKey,
    this.selectKey,
    this.preview = false,
    this.showIdentity = true,
  });

  /// 用户说的那句；空表示没有可展示的输入（如语音命令未产生正文）。
  final String utterance;

  /// 助手回复正文（Markdown）。
  final String reply;

  final AssistantIdentity identity;
  final AssistantTtsState ttsState;
  final VoidCallback? onReplay;

  /// 正文是否仍在增量到达（启用逐字 reveal）。
  final bool streaming;

  /// 是否处于「回看之前的回复」选中态。
  final bool selected;

  /// 点按助手块切到这条回复（回看/重播）。
  final VoidCallback? onSelect;

  final TextStyle? textStyle;

  /// 正文块的锚点（页面据此把滚动区带到**正文开头**）。
  ///
  /// 不能拿整张卡片当锚点：卡片包含用户那句与头像行，整块高度可能超过视口，
  /// `Scrollable.ensureVisible` 会认为「已经可见」而不动——结果正文仍藏在
  /// 折叠线下面。
  final Key? bodyKey;

  /// 整块的可点区域键（「回看更早一轮」的入口）。
  final Key? selectKey;

  /// 预览模式：正文只取前几行，**不**走 Markdown 解析。
  ///
  /// `GptMarkdown` 的解析是这条链路上最贵的一步（4 段 580 字符实测 68 ms）：
  /// 展开历史时一次解析五条长回复会把免手页卡住。预览只用来「认出那是哪一轮」
  /// 并点进去；点中后正文在流里按 Markdown 全量渲染。
  final bool preview;

  /// 是否在助手块里重复身份（头像 + 名字）。
  ///
  /// 顶栏已给出当前身份，同一 agent 的每一轮默认不再重复；只有那一轮的
  /// 身份与顶栏不同（换 agent 的历史轮次）才显示。
  final bool showIdentity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final body = preview
        ? Text(
            reply,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: (textStyle ?? textTheme.titleMedium)?.copyWith(height: 1.4),
          )
        : AssistantMessageBubble(
            key: const ValueKey('hands-free-reply-text'),
            text: reply,
            isStreaming: streaming,
            showBubble: false,
            textStyle: textStyle ?? textTheme.titleLarge,
            // 链接默认不打开：开 URL 属平台 IO，本页没有注入点。为 null 时
            // `GptMarkdown` 只渲染样式、不响应点击（与气泡组件的约定一致）。
            onLinkTap: null,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (utterance.trim().isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Container(
              key: const ValueKey('hands-free-utterance'),
              constraints: const BoxConstraints(maxWidth: 520),
              margin: const EdgeInsets.only(
                left: SpbSpacing.xxl,
                bottom: SpbSpacing.sm,
              ),
              padding: SpbSpacing.bubblePadding,
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: SpbRadius.bubbleAll,
              ),
              child: Text(
                // 长草稿不能把对话流撑成一堵墙：用户那句在流里只取与前几轮
                // 同量级的篇幅（完整内容仍在下方草稿框里）。
                maxLines: 8,
                overflow: TextOverflow.ellipsis,
                utterance.trim(),
                style: (textStyle ?? textTheme.bodyLarge)?.copyWith(
                  color: scheme.onSecondaryContainer,
                ),
              ),
            ),
          ),
        InkWell(
          key: selectKey,
          onTap: onSelect,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: selected ? scheme.surfaceContainerHigh : scheme.surface,
              borderRadius: SpbRadius.cardAll,
              border: Border.all(
                color: selected ? scheme.primary : scheme.outlineVariant,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                SpbSpacing.md,
                SpbSpacing.sm,
                SpbSpacing.sm,
                SpbSpacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showIdentity)
                    Row(
                      children: [
                        _AssistantAvatar(initial: identity.initial),
                        const SizedBox(width: SpbSpacing.sm),
                        Expanded(
                          child: Text(
                            identity.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SpbType.cardTitle(textTheme)
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        AssistantTtsButton(state: ttsState, onReplay: onReplay),
                      ],
                    ),
                  if (reply.trim().isNotEmpty)
                    Padding(
                      key: bodyKey,
                      padding: EdgeInsets.only(
                        top: showIdentity ? SpbSpacing.xs : 0,
                        right: SpbSpacing.sm,
                      ),
                      child: body,
                    ),
                  // 身份行省略时，播报图标落在正文右下：读起来是
                  // 「对这条回复做点什么」，而不是又一条状态行。
                  if (!showIdentity && ttsState != AssistantTtsState.hidden)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: AssistantTtsButton(
                        state: ttsState,
                        onReplay: onReplay,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
