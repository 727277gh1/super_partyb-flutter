import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

import 'group_management.dart';
import 'twin_exploration_tag.dart';

/// 对话状态徽标（对齐小程序 `work-list` 的 `_StatusChip`）。
///
/// ## 为什么映射在客户端做
///
/// work-list 显示的是服务端投影层下发的 `status_label`（中文），客户端不翻译。
/// 但 group 列表**没有**这个字段（Go `groupToDict` 只给原始 `status`），故
/// 这里只能自己映射。
///
/// 只映射已知两态；**未知值原样显示**——服务端将来新增状态时，宁可露出原始
/// 值，也不要被错标成「进行中」（与 works 的 `displayStatus` 兜底同一取向：
/// 兜底不编造语义）。
class _GroupStatusChip extends StatelessWidget {
  const _GroupStatusChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    // 无状态值（异常载荷/旧缓存）不渲染空胶囊。
    if (status.isEmpty) return const SizedBox.shrink();
    final (SpbPillTone tone, String label) = switch (status) {
      'active' => (SpbPillTone.emphasized, '进行中'),
      'archived' => (SpbPillTone.neutral, '已归档'),
      _ => (SpbPillTone.neutral, status),
    };

    // ：状态变化（进行中 ↔ 已归档）时淡入切换，而不是硬换一个胶囊。
    return AnimatedSwitcher(
      duration: SpbMotion.duration(context, SpbDuration.fast),
      // 默认 Stack 居中对齐；胶囊在标题行里是左对齐排布。
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerLeft,
        children: [...previous, if (current != null) current],
      ),
      child: SpbStatusPill(key: ValueKey(label), label: label, tone: tone),
    );
  }
}

/// 单个对话卡片。常显菜单按钮与长按、右键共用管理入口，删除必须二次确认。
class GroupListTile extends StatelessWidget {
  const GroupListTile({
    super.key,
    required this.group,
    required this.compact,
    this.focusNode,
    this.onTap,
    this.onAction,
    this.actionsEnabled = true,
    this.onOpenSnapshotSite,
    this.fileSummary,
    this.agentNameOf,
    this.pendingCount = 0,
    this.pendingCountIsTruncated = false,
    this.turnLabel,
    this.onOpenFailedTurn,
    this.draftText,
  });

  final int pendingCount;
  final bool pendingCountIsTruncated;
  final String? turnLabel;
  final VoidCallback? onOpenFailedTurn;

  /// 尚未发送的输入草稿；null/空白时不渲染。
  final String? draftText;
  final ChatGroup group;
  final bool compact;
  final FocusNode? focusNode;
  final VoidCallback? onTap;

  /// 为 null 表示不提供管理入口（只读用法）。
  final void Function(GroupAction action)? onAction;

  /// 请求期间保留按钮占位并禁用，避免卡片重排或重复提交。
  final bool actionsEnabled;

  /// 打开快照站点（浏览器）。为 null 时不渲染该入口。
  ///
  /// ## 为什么不用 GroupAction 通道
  ///
  /// 打开站点是**纯客户端动作**（拼 URL + 交给浏览器），不调服务端、不改状态。
  /// 塞进 `GroupAction` 会让 domain 层（`group_management.dart`）出现一个
  /// 打不通端点的分支，且 `GroupManagementUseCase.execute` 的 switch 必须为它
  /// 写一个「什么都不做」的 case——那是把装配层职责漏进领域层。
  final void Function(ArchiveSnapshot snapshot)? onOpenSnapshotSite;

  /// 当前 group 的快照（仅归档行有值，见 [ChatGroup.archiveSnapshot]）。
  ArchiveSnapshot? get _snapshot =>
      group.isArchived ? group.archiveSnapshot : null;

  /// 本地已同步交付物统计（装配层从同步状态库算好传入；null = 不显示文件条）。
  final GroupFileSummary? fileSummary;

  /// `agent_id` → 名称（见 `GroupListPage.agentNameOf`）。
  final String? Function(String agentId)? agentNameOf;

  /// 元信息行要展示的 agent 文本：优先名称，查不到回退 id。
  ///
  /// 空白名称也回退 id：`Agent.name` 允许为空（服务端无 `binding:"required"`），
  /// 渲染一个空串会让「绑定了一个 agent」看起来像没绑定。
  String _agentLabel(String agentId) {
    final name = agentNameOf?.call(agentId);
    if (name == null || name.trim().isEmpty) return agentId;
    return name;
  }

  /// 打开菜单并把用户选择交给 [onAction]。
  Future<void> _openMenu(BuildContext context, [Offset? globalPosition]) async {
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final anchor = context.findRenderObject()! as RenderBox;
    // 按钮/语义动作锚定控件下沿；手势锚定指针，均转换到当前 Overlay 坐标。
    final position = globalPosition == null
        ? Rect.fromPoints(
            anchor.localToGlobal(
              Offset(0, anchor.size.height),
              ancestor: overlay,
            ),
            anchor.localToGlobal(
              anchor.size.bottomRight(Offset.zero),
              ancestor: overlay,
            ),
          )
        : overlay.globalToLocal(globalPosition) & Size.zero;
    final action = await showMenu<GroupAction>(
      context: context,
      position: RelativeRect.fromRect(position, Offset.zero & overlay.size),
      items: [
        const PopupMenuItem(
          key: ValueKey('group-action-rename'),
          value: RenameGroup(''),
          child: SpbListRow(
            dense: true,
            leading: Icon(Icons.edit_outlined),
            title: Text('重命名'),
          ),
        ),
        if (group.isArchived)
          const PopupMenuItem(
            key: ValueKey('group-action-unarchive'),
            value: UnarchiveGroup(),
            child: SpbListRow(
              dense: true,
              leading: Icon(Icons.unarchive_outlined),
              title: Text('取消归档'),
            ),
          )
        else
          const PopupMenuItem(
            key: ValueKey('group-action-archive'),
            value: ArchiveGroup(),
            child: SpbListRow(
              dense: true,
              leading: Icon(Icons.archive_outlined),
              title: Text('归档'),
            ),
          ),
        // 结项快照动作：只在「已归档且快照可用」时出现。
        //
        // ## 为什么拆成下载 / 重部署 / 发布三项而不是一个「结项记录」子菜单
        //
        // 三项的触发条件与风险都不同：下载要求 ready；重部署在 pending/failed
        // 时才有意义；发布是不可逆对外动作。子菜单会多一层点击，而这三项本身
        // 频率很低——直接列出更清楚。
        if (_snapshot != null) ...[
          const PopupMenuDivider(),
          if (_snapshot!.isReady && _snapshot!.downloadAvailable) ...[
            if (_snapshot!.links?.markdown != null)
              PopupMenuItem(
                key: const ValueKey('group-action-download-md'),
                value: DownloadSnapshot(_snapshot!.id, 'markdown'),
                child: const SpbListRow(
                  dense: true,
                  leading: Icon(Icons.description_outlined),
                  title: Text('下载结项记录（Markdown）'),
                ),
              ),
            if (_snapshot!.links?.html != null)
              PopupMenuItem(
                key: const ValueKey('group-action-download-html'),
                value: DownloadSnapshot(_snapshot!.id, 'html'),
                child: const SpbListRow(
                  dense: true,
                  leading: Icon(Icons.html_outlined),
                  title: Text('下载结项记录（HTML）'),
                ),
              ),
          ],
          // 重部署：pending 卡住 / failed / 站点被 UFS 重启重置时可用。
          // 不限制条件——ready 时重部署也是合法操作（改了站点源想重编译）。
          PopupMenuItem(
            key: const ValueKey('group-action-redeploy-site'),
            value: RedeploySnapshotSite(_snapshot!.id),
            child: const SpbListRow(
              dense: true,
              leading: Icon(Icons.refresh),
              title: Text('重新部署站点'),
            ),
          ),
          // 环境由服务端明确给出，旧缓存或未知环境不提供公开入口。
          if (_snapshot!.site.canPublish)
            PopupMenuItem(
              key: const ValueKey('group-action-publish-site'),
              value: PublishSnapshotSite(_snapshot!.id),
              child: const SpbListRow(
                dense: true,
                leading: Icon(Icons.publish_outlined),
                title: Text('公开发布站点'),
              ),
            ),
        ],
        const PopupMenuDivider(),
        const PopupMenuItem(
          key: ValueKey('group-action-delete'),
          value: DeleteGroup(),
          child: SpbListRow(
            dense: true,
            leading: Icon(Icons.delete_outline),
            title: Text('删除'),
          ),
        ),
      ],
    );
    if (action == null || !context.mounted) return;

    // 「重命名」的菜单项带的是空标题（菜单在打开前还不知道用户要输入什么），
    // 真正的新标题在这里收集。
    if (action is RenameGroup) {
      final title = await _promptRename(context);
      if (title == null) return;
      onAction?.call(RenameGroup(title));
      return;
    }

    if (action is PublishSnapshotSite) {
      final confirmed = await showSpbConfirmDialog(
        context,
        dialogKey: const ValueKey('snapshot-publish-dialog'),
        title: '公开发布结项站点？',
        message: '发布后，任何拿到链接的人都能阅读对话摘要和工作区信息。请确认内容可以公开。',
        confirmLabel: '确认公开',
        confirmKey: const ValueKey('snapshot-publish-confirm'),
      );
      if (!confirmed || !context.mounted) return;
      SpbHaptics.mediumImpact(context);
    }

    // 删除不可恢复，必须确认。
    if (action is DeleteGroup) {
      final confirmed = await _confirmDelete(context);
      if (confirmed != true || !context.mounted) return;
      SpbHaptics.mediumImpact(context);
    }

    onAction?.call(action);
  }

  /// 收集新标题；返回 null 表示取消、输入为空、或标题未改动。
  Future<String?> _promptRename(BuildContext context) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDialog(initialTitle: group.title),
    );
    final trimmed = result?.trim();
    // 空标题服务端会拒绝（且「改成空」几乎不可能是用户意图），本地直接拦掉。
    if (trimmed == null || trimmed.isEmpty) return null;
    // 没改动就别发请求（省一次往返，也避免把列表里的 updated_at 白白推新）。
    if (trimmed == group.title) return null;
    return trimmed;
  }

  /// 删除确认；返回 null 表示用户取消。
  Future<bool?> _confirmDelete(BuildContext context) => showSpbConfirmDialog(
    context,
    dialogKey: const ValueKey('group-delete-dialog'),
    title: '删除对话',
    message: '「${group.title}」将被永久删除，且无法恢复。',
    confirmLabel: '删除',
    confirmKey: const ValueKey('group-delete-confirm'),
    destructive: true,
  ).then((confirmed) => confirmed ? true : null);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final summary = GroupGoalSummary(
      GoalSnapshot.fromJson(group.currentGoal ?? const {}),
    );
    final progress = summary.progress;
    final desktop = SpbTheme.isDesktopPlatform(context);
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    // 宽度由外层传入：多列等高卡片使用 IntrinsicHeight，内部不能嵌 LayoutBuilder。
    final stacked = largeText || (onAction != null && compact);
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          group.title,
          style: SpbType.rowTitle(textTheme),
          maxLines: largeText ? 2 : 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (isTwinExplorationGroup(group)) ...[
          const SizedBox(height: SpbSpacing.xxs),
          const TwinExplorationTag(),
        ],
      ],
    );
    final status = _GroupStatusChip(status: group.status);
    final updatedAt = Text(
      _relativeTime(group.updatedAt),
      style: SpbType.listMeta(textTheme)
          ?.copyWith(color: scheme.onSurfaceVariant),
    );

    final menuButton = onAction == null
        ? null
        : _GroupMenuButton(
            onPressed: actionsEnabled ? (anchor) => _openMenu(anchor) : null,
          );
    final turnStatus = _GroupTurnLine(
      label: turnLabel,
      onOpenFailure: onOpenFailedTurn,
    );

    // 信息卡（对齐小程序 work-card 的密度）：标题行 + 目标行 + 进度条 +
    // 文件条 + 元信息行。各段**缺数据即不渲染**，避免满屏空占位。
    //
    // ## 与旧 ListTile 的取舍
    //
    // 旧行只有标题 + 相对时间；但 `GET /chat/groups` 本就每行携带
    // `current_goal`（含 progress）/ `active_session` / `goal`，全部被丢弃了。
    // 卡片把这些字段兑现成 UI，而长按/右键菜单、Semantics 与点击行为不变。
    final content = desktop
        ? _DesktopGroupContent(
            group: group,
            summary: summary,
            pendingCount: pendingCount,
            pendingCountIsTruncated: pendingCountIsTruncated,
            turnStatus: turnStatus,
            updatedAt: updatedAt,
            menuButton: menuButton,
            draftText: draftText,
            agentLabel: group.activeSession == null
                ? null
                : _agentLabel(group.activeSession!.agentId),
            fileSummary: fileSummary,
            snapshotBadge: _snapshot == null
                ? null
                : _SnapshotBadge(
                    snapshot: _snapshot!,
                    onOpenSite:
                        _snapshot!.site.isOpenable && onOpenSnapshotSite != null
                        ? () => onOpenSnapshotSite!(_snapshot!)
                        : null,
                  ),
          )
        : Padding(
            // 卡片内边距：水平/垂直都留足呼吸感，避免标题、状态与元信息挤成一团。
            padding: const EdgeInsets.symmetric(
              horizontal: SpbSpacing.lg,
              vertical: SpbSpacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: stacked
                      ? CrossAxisAlignment.start
                      : CrossAxisAlignment.center,
                  children: [
                    // 首字母头像：列表行的辨识锚点。颜色只取容器角色，
                    // 不新增色值；`Semantics` 已由整行标题承担，故头像仍可
                    // 读（`SpbLetterAvatar` 自带 label）而不重复念整行。
                    SpbLetterAvatar(name: group.title),
                    const SizedBox(width: SpbSpacing.sm),
                    Expanded(
                      child: stacked
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                title,
                                const SizedBox(height: SpbSpacing.xs),
                                Wrap(
                                  spacing: SpbSpacing.sm,
                                  runSpacing: SpbSpacing.xs,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [status, updatedAt],
                                ),
                              ],
                            )
                          : title,
                    ),
                    if (!stacked) ...[
                      const SizedBox(width: SpbSpacing.sm),
                      status,
                      const SizedBox(width: SpbSpacing.sm),
                      updatedAt,
                    ],
                    if (menuButton != null) ...[
                      const SizedBox(width: SpbSpacing.xs),
                      menuButton,
                    ],
                  ],
                ),
                if (draftText != null && draftText!.trim().isNotEmpty) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  Row(
                    children: [
                      Icon(
                        Icons.edit_note,
                        size: SpbSpacing.md,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: SpbSpacing.xs),
                      Expanded(
                        child: Text(
                          '草稿：${draftText!.trim()}',
                          key: ValueKey('group-draft-preview-${group.id}'),
                          style: SpbType.listMeta(textTheme)
                              ?.copyWith(color: scheme.primary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
                turnStatus,
                // 待处理提示优先于目标与元信息；图标配文字，不只靠颜色区分。
                if (pendingCount > 0) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  _GroupAttentionLine(
                    icon: Icons.pending_actions_outlined,
                    label:
                        '待你确认 · ${pendingCountIsTruncated ? '至少 ' : ''}$pendingCount 项',
                    color: scheme.primary,
                  ),
                ],
                if (summary.needsAttention) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  _GroupAttentionLine(
                    icon: summary.errorCount > 0
                        ? Icons.error_outline
                        : Icons.pause_circle_outline,
                    label: _taskAttentionLabel(summary),
                    color: summary.errorCount > 0
                        ? scheme.error
                        : scheme.onSurfaceVariant,
                  ),
                ],
                // ── 目标行：结构化 goal 优先，旧列兑底（ChatGroup.currentGoalText）──
                if (group.currentGoalText.isNotEmpty) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  Text(
                    group.currentGoalText,
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                // ── 进度行：服务端 goal 快照的 progress（迁移 0022 后的字段）──
                if (progress != null && progress.total > 0) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  // 用 fraction 而不是 percent/100：服务端 percent 是整数截断，
                  // 1/3 会被舍成 33%（对齐 works_page 的同一取舍）。
                  LinearProgressIndicator(value: progress.ratio),
                  const SizedBox(height: SpbSpacing.xs),
                  Text(
                    '${progress.completed}/${progress.total} 步'
                    '${summary.currentTaskLabel == null ? '' : ' · ${summary.currentTaskLabel}'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: SpbType.listMeta(textTheme)
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
                // ── 文件条：本地已同步交付物统计（纯本地数据，零网络）──
                if (fileSummary != null && !fileSummary!.isEmpty) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  Row(
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        size: SpbSpacing.md,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: SpbSpacing.xs),
                      Expanded(
                        child: Text(
                          _fileSummaryText(),
                          style: SpbType.listMeta(textTheme)
                              ?.copyWith(color: scheme.onSurfaceVariant),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
                // ── 元信息行：绑定 agent + 结项快照徽标 ──
                if (group.activeSession != null || _snapshot != null) ...[
                  const SizedBox(height: SpbSpacing.sm),
                  Row(
                    children: [
                      if (group.activeSession != null) ...[
                        Icon(
                          Icons.smart_toy_outlined,
                          size: SpbSpacing.md,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: SpbSpacing.xs),
                        Flexible(
                          child: Text(
                            // 优先 agent 名称（注入映射），查不到回退 id。
                            _agentLabel(group.activeSession!.agentId),
                            style: SpbType.listMeta(textTheme)
                                ?.copyWith(color: scheme.onSurfaceVariant),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: SpbSpacing.sm),
                      ],
                      // 结项快照状态徽标：只在归档行且有快照时出现。
                      //
                      // ## 为什么在元信息行而不是 trailing
                      //
                      // 「有没有结项记录」属于元信息，与「绑定了哪个 agent」
                      // 同一层级；塞进标题行会与归档徽标/时间挤在一起。
                      //
                      // ## 为什么 pending/failed 也要显示
                      //
                      // 用户点了归档后最想知道的是「结项记录好了没」。只显示 ready
                      // 会让生成中的状态看起来像「没做」。
                      if (_snapshot != null)
                        _SnapshotBadge(
                          snapshot: _snapshot!,
                          // 站点可打开时徽标变成可点入口（常显，不依赖 hover——
                          // 触屏没有 hover）。站点不可用时保持纯展示。
                          onOpenSite:
                              _snapshot!.site.isOpenable &&
                                  onOpenSnapshotSite != null
                              ? () => onOpenSnapshotSite!(_snapshot!)
                              : null,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          );

    // 桌面行以底部分隔线区分；移动卡片保留圆角边框。
    //
    // ## 为什么要自己给边框
    //
    // `spb_design` 的 `CardTheme` 是 `elevation: 0`（无阴影），卡片色与页面
    // 底色只差一档（`surfaceContainerLow` vs `surface`）。单列时这层差异还够
    // 分辨，**并排多列**时相邻卡片会糊成一片。1px 描边既能分开相邻卡片，也
    // 不引入阴影（阴影逐张绘制，滚动时是持续成本）。
    //
    // ## 底色必须自己填（别再传 null）
    //
    // `Material(type: card, color: null)` 吃的是 `ThemeData.cardColor`（默认
    // `surface`），不是 `CardTheme.color`——于是卡片底与页面底**完全同色**，
    // 只剩那圈描边在撑形状。深色下 `--border`（#1E4651）是青绿、`surface` 是
    // 近黑（#060A0C），对比 1.94:1，每张卡片就成了一环亮边（浅色下
    // #DBE0E1/F7FCFD 只有 1.29:1，所以看不出来）。填上 `surfaceContainerLow`
    // 后卡片自己读得出是一块，与 `SpbCard` 的「底色分层」也是同一套语言。
    //
    // 描边同时降到 0.5 alpha（与 `dividerTheme` 同一处理）：深色下对比从
    // 1.94:1 回到 1.2:1 量级，与浅色一致，只做「分开相邻卡片」这一件事。
    final line = scheme.outlineVariant.withValues(alpha: 0.5);
    final card = Material(
      // 用 Material 保留整行语义：Card 内部固定插一个
      // 语义边界（`semanticContainer: true` 时 `Semantics(container: true)`，
      // 为 false 时反而变 `Semantics(explicitChildNodes: true)`），两种都把
      // 标题文字拆成**子节点**、把长按/右键菜单的语义动作留在外层——实测
      // 语义树变成「外层有 actions 无 label / 子层有 label 无 actions」，
      // 屏幕阅读器聚焦到的是一个没名字的按钮。Material 不碰语义，合并行为与
      // 改造前一致（issue #24 的 `accessibility_test.dart` 就是这条守卫）。
      //
      type: desktop ? MaterialType.canvas : MaterialType.card,
      color: desktop ? scheme.surface : scheme.surfaceContainerLow,
      elevation: 0,
      // 让水波纹被裁到圆角内，否则矩形水波纹会从圆角里露出直角。
      clipBehavior: Clip.antiAlias,
      shape: desktop
          ? Border(bottom: BorderSide(color: line))
          : RoundedRectangleBorder(
              borderRadius: SpbRadius.cardAll,
              side: BorderSide(color: line),
            ),
      child: InkWell(focusNode: focusNode, onTap: onTap, child: content),
    );

    if (onAction == null || !actionsEnabled) {
      // 只读用法也要可点：旧 ListTile 自带 onTap 水波纹，卡片化后补上。
      return card;
    }

    // 用 GestureDetector 包一层而不是 ListTile.onLongPress：
    // 需要同时拿到右键的**指针位置**（菜单要出现在鼠标处），而
    // ListTile 的 onLongPress 不带位置参数。
    //
    // ## 为什么包 Semantics（issue #24）
    //
    // 常显按钮支持键盘和读屏；仍保留整卡的自定义动作，让读屏用户聚焦标题时
    // 也能直接打开菜单。Flutter 不会从 GestureDetector 自动推断该动作。
    //
    // 用 `Semantics` 而非 `onLongPress` 参数：后者会挂上真正的长按手势，
    // 与上面只挂 onLongPressStart 的意图冲突。这里只补语义动作（屏幕阅读器
    // 的「长按」手势会触发它），手势层仍归 GestureDetector。
    return Semantics(
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        const CustomSemanticsAction(label: '对话操作（重命名/归档/删除）'): () {
          _openMenu(context);
        },
      },
      child: SpbPressable(
        onTap: null,
        onLongPressStart: (details) =>
            _openMenu(context, details.globalPosition),
        onSecondaryTapDown: (details) =>
            _openMenu(context, details.globalPosition),
        // 点击（进对话）交给卡片内层 InkWell。
        child: card,
      ),
    );
  }

  String _taskAttentionLabel(GroupGoalSummary summary) {
    final counts = [
      if (summary.errorCount > 0) '${summary.errorCount} 项任务失败',
      if (summary.blockedCount > 0) '${summary.blockedCount} 项任务阻塞',
    ].join(' · ');
    final task = summary.problemTask;
    if (task == null) return counts;
    final title = task.title.trim().isEmpty ? task.taskId : task.title.trim();
    final reason = task.errorReason?.trim();
    return '$counts · $title${reason == null || reason.isEmpty ? '' : '：$reason'}';
  }

  /// 文件条文案：`18 个文件 · 3.4 MB · 3 天前同步`。
  ///
  /// 时间缺失（旧版本状态没有 updated_at）时只显示数量与体积。
  String _fileSummaryText() {
    final s = fileSummary!;
    final at = s.lastSyncedAt;
    final synced = at == null ? '' : ' · ${_relativeTime(at)}同步';
    return '${s.fileCount} 个文件 · ${formatByteSize(s.totalBytes)}$synced';
  }

  /// 相对时间（「3 分钟前」）：走共享 `relativeTimeLabel`。
  ///
  /// 不用绝对时间戳：对话列表里用户关心的是「多久没动过」，
  /// 而精确到秒的时间需要用户自己做减法。
  static String _relativeTime(DateTime t) => relativeTimeLabel(t);
}

/// 桌面单列的三个信息层次；只负责展示，整行导航与管理动作由外层统一处理。
class _DesktopGroupContent extends StatelessWidget {
  const _DesktopGroupContent({
    required this.group,
    required this.summary,
    required this.pendingCount,
    required this.pendingCountIsTruncated,
    required this.turnStatus,
    required this.updatedAt,
    this.menuButton,
    this.agentLabel,
    this.fileSummary,
    this.snapshotBadge,
    this.draftText,
  });

  final ChatGroup group;
  final GroupGoalSummary summary;
  final int pendingCount;
  final bool pendingCountIsTruncated;
  final Widget turnStatus;
  final Widget updatedAt;
  final Widget? menuButton;
  final String? agentLabel;
  final GroupFileSummary? fileSummary;
  final Widget? snapshotBadge;
  final String? draftText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    final task = summary.currentTaskLabel?.trim();
    final goal = group.currentGoalText.trim();
    final preview = task != null && task.isNotEmpty ? '当前任务：$task' : goal;
    final progress = summary.progress;
    final metadata = <String>[
      if (group.isArchived)
        '已归档'
      else if (group.status.isNotEmpty && group.status != 'active')
        group.status,
      if (agentLabel != null) agentLabel!,
      if (progress != null && progress.total > 0)
        '${progress.completed}/${progress.total} 步',
      if (fileSummary != null && !fileSummary!.isEmpty)
        '已同步 ${fileSummary!.fileCount} 个文件',
    ];
    final indicators = <Widget>[
      if (pendingCount > 0)
        _GroupSummaryTag(
          label: '待确认${pendingCountIsTruncated ? '至少' : ''} $pendingCount',
          color: scheme.onPrimaryContainer,
          background: scheme.primaryContainer,
        ),
      if (summary.errorCount > 0)
        _GroupSummaryTag(
          label: '失败 ${summary.errorCount}',
          color: scheme.onErrorContainer,
          background: scheme.errorContainer,
        ),
      if (summary.blockedCount > 0)
        _GroupSummaryTag(
          label: '阻塞 ${summary.blockedCount}',
          color: scheme.onSurfaceVariant,
          background: scheme.surfaceContainerHighest,
        ),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SpbSpacing.lg,
        vertical: SpbSpacing.md,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 窄窗口与大字号优先留出标题空间；按钮始终在右侧，不随标签换行移动。
          final stacked = constraints.maxWidth < 760 || largeText;
          final title = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                group.title,
                style: SpbType.cardTitle(theme.textTheme),
                maxLines: largeText ? 2 : 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (isTwinExplorationGroup(group)) ...[
                const SizedBox(height: SpbSpacing.xxs),
                const TwinExplorationTag(),
              ],
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: stacked
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: [
                  SpbLetterAvatar(name: group.title),
                  const SizedBox(width: SpbSpacing.sm),
                  Expanded(
                    child: stacked
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              title,
                              const SizedBox(height: SpbSpacing.xs),
                              Wrap(
                                spacing: SpbSpacing.sm,
                                runSpacing: SpbSpacing.xs,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [...indicators, updatedAt],
                              ),
                            ],
                          )
                        : title,
                  ),
                  if (!stacked) ...[
                    for (final indicator in indicators) ...[
                      const SizedBox(width: SpbSpacing.sm),
                      indicator,
                    ],
                    const SizedBox(width: SpbSpacing.lg),
                    updatedAt,
                  ],
                  if (menuButton != null) ...[
                    const SizedBox(width: SpbSpacing.sm),
                    menuButton!,
                  ],
                ],
              ),
              if (draftText != null && draftText!.trim().isNotEmpty) ...[
                const SizedBox(height: SpbSpacing.sm),
                Row(
                  children: [
                    Icon(
                      Icons.edit_note,
                      size: SpbSpacing.md,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: SpbSpacing.xs),
                    Expanded(
                      child: Text(
                        '草稿：${draftText!.trim()}',
                        key: ValueKey('group-draft-preview-${group.id}'),
                        style: SpbType.listMeta(theme.textTheme)
                            ?.copyWith(color: scheme.primary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
              turnStatus,
              if (preview.isNotEmpty) ...[
                const SizedBox(height: SpbSpacing.sm),
                Text(
                  preview,
                  style: SpbType.body(theme.textTheme)
                      ?.copyWith(color: scheme.onSurfaceVariant),
                  maxLines: largeText ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              if (metadata.isNotEmpty || snapshotBadge != null) ...[
                const SizedBox(height: SpbSpacing.md),
                Wrap(
                  spacing: SpbSpacing.md,
                  runSpacing: SpbSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (metadata.isNotEmpty)
                      Text(
                        metadata.join(' · '),
                        style: SpbType.listMeta(theme.textTheme)
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    if (snapshotBadge != null) snapshotBadge!,
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _GroupTurnLine extends StatelessWidget {
  const _GroupTurnLine({this.label, this.onOpenFailure});

  final String? label;
  final VoidCallback? onOpenFailure;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (label == null && onOpenFailure == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: SpbSpacing.xs),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: SpbSpacing.sm,
        children: [
          if (label != null && (label != '最近一轮失败' || onOpenFailure == null))
            Text(label!, style: SpbType.listMeta(theme.textTheme)),
          if (onOpenFailure != null)
            TextButton.icon(
              onPressed: onOpenFailure,
              icon: Icon(Icons.error_outline, color: theme.colorScheme.error),
              label: const Text('最近一轮失败 · 查看'),
            ),
        ],
      ),
    );
  }
}

/// 只强调需要关注的数量；原因与任务明细在对话内查看。
class _GroupSummaryTag extends StatelessWidget {
  const _GroupSummaryTag({
    required this.label,
    required this.color,
    required this.background,
  });

  final String label;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: SpbSpacing.sm,
      vertical: SpbSpacing.xxs,
    ),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(SpbRadius.pill),
    ),
    child: Text(
      label,
      style: SpbType.badge(Theme.of(context).textTheme)?.copyWith(color: color),
    ),
  );
}

/// 两端共用按钮和菜单锚点，避免各自复制删除确认等管理流程。
class _GroupMenuButton extends StatelessWidget {
  const _GroupMenuButton({this.onPressed});

  final void Function(BuildContext anchor)? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('group-actions-menu'),
    tooltip: '对话操作',
    icon: const Icon(Icons.more_horiz),
    color: Theme.of(context).colorScheme.onSurfaceVariant,
    visualDensity: VisualDensity.standard,
    constraints: const BoxConstraints(
      minWidth: kMinInteractiveDimension,
      minHeight: kMinInteractiveDimension,
    ),
    onPressed: onPressed == null ? null : () => onPressed!(context),
  );
}

/// 提示仍属于卡片主点击区域，不增加窄小按钮或嵌套手势。
class _GroupAttentionLine extends StatelessWidget {
  const _GroupAttentionLine({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ExcludeSemantics(
        child: Icon(icon, size: SpbSpacing.lg, color: color),
      ),
      const SizedBox(width: SpbSpacing.xs),
      Expanded(
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );
}

/// 结项快照的状态徽标（只读，不可点）。
///
/// ## 为什么是徽标而不是按钮
///
/// 列表行已经有一个点击目标（打开对话）和一个菜单入口（长按/右键）。再塞
/// 一个可点元素会让「点哪里发生什么」变得难以预测——尤其桌面端行高有限。
/// 动作统一收进菜单（见 `GroupListTile._openMenu`），徽标只表达状态。
///
/// ## 六种状态的映射
///
/// | 快照 | 站点 | 徽标 |
/// |------|------|------|
/// | pending | — | 结项记录生成中 |
/// | failed | — | 结项记录生成失败 |
/// | ready | ready | 结项记录 |
/// | ready | pending | 结项记录（站点渲染中） |
/// | ready | failed/none | 结项记录（站点不可用） |
///
/// 与 webapp 的 `ArchiveSnapshotEntry` 同一套判定，但那边是**按钮**（有
/// 下载/重部署动作），这边只显示状态——动作在菜单里。
class _SnapshotBadge extends StatelessWidget {
  const _SnapshotBadge({required this.snapshot, this.onOpenSite});

  final ArchiveSnapshot snapshot;

  /// 打开站点。null = 站点不可用或未注入，此时徽标是纯展示。
  ///
  /// ## 为什么入口挂在徽标上而不是 trailing 的图标按钮
  ///
  /// trailing 的 chevron 语义是「进入对话」。再放一个图标按钮会与它并列，
  /// 用户无法从图标区分「哪个是进对话、哪个是开站点」。徽标本身写的是
  /// 「结项记录」，点它开结项站点是自然的映射。
  ///
  /// ## 为什么不用 hover 才显示的按钮
  ///
  /// 触屏没有 hover，那样移动端永远看不到入口。
  final VoidCallback? onOpenSite;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final (icon, label, color) = switch (snapshot) {
      ArchiveSnapshot(isPending: true) => (
        Icons.hourglass_empty,
        '结项记录生成中',
        scheme.onSurfaceVariant,
      ),
      ArchiveSnapshot(isFailed: true) => (
        Icons.error_outline,
        '结项记录生成失败',
        scheme.error,
      ),
      // ready：站点状态只影响「能不能在线看」，不影响「有没有结项记录」。
      // 站点 ready 用强调色，其余用中性色——避免「站点失败」被误读成
      // 「结项失败」。
      ArchiveSnapshot(isReady: true) when snapshot.site.isReady => (
        Icons.menu_book_outlined,
        '结项记录',
        scheme.primary,
      ),
      ArchiveSnapshot(isReady: true) => (
        Icons.menu_book_outlined,
        '结项记录',
        scheme.onSurfaceVariant,
      ),
      // 兜底：服务端将来新增 status 时不让徽标消失（静默丢信息比显示
      // 一个笼统标签更糟）。
      _ => (Icons.help_outline, '结项记录', scheme.onSurfaceVariant),
    };

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: SpbSpacing.md, color: color),
        const SizedBox(width: SpbSpacing.xs),
        // 状态词（含 error 语义色）必须能读懂，用 12px 而非 11px。
        Text(label, style: SpbType.badge(textTheme)?.copyWith(color: color)),
        if (onOpenSite != null) ...[
          const SizedBox(width: SpbSpacing.xs),
          // 用 `open_in_new` 而不是 chevron：明确「会跳出去」。
          Icon(Icons.open_in_new_outlined, size: SpbSpacing.md, color: color),
        ],
      ],
    );

    if (onOpenSite == null) return row;

    // 可点时有最小触摸区域（`InkWell` 默认只在内容范围内响应，徽标本身
    // 只有十几像素高，直接点很难命中）。
    return Semantics(
      button: true,
      label: '打开结项站点',
      child: InkWell(
        onTap: onOpenSite,
        borderRadius: BorderRadius.circular(SpbSpacing.xs),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: row,
        ),
      ),
    );
  }
}

/// 重命名对话框。
///
/// ## 为什么是 StatefulWidget 而不是在 `_promptRename` 里建 controller
///
/// 对话框关闭时有一个**退场动画**（约 150ms），期间 `TextField` 仍在树上、
/// 仍会读 controller。若在 `await showDialog(...)` 返回后立刻 `dispose()`，
/// 动画帧里就会抛「A TextEditingController was used after being disposed」。
///
/// 交给 StatefulWidget 后，Flutter 会在对话框**真正从树上移除后**才调用
/// [State.dispose]——时序天然正确，不必手写延迟。
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('group-rename-dialog'),
      title: const Text('重命名对话'),
      content: TextField(
        key: const ValueKey('group-rename-field'),
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: '标题'),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('group-rename-confirm'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
