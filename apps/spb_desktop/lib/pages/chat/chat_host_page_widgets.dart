part of 'chat_host_page.dart';

// 本文件承载对话页的**同库展示组件**：三栏布局（`DesktopConversationLayout`）、
// 会话切换列表与可收起的详情侧栏。页面状态与时间线装配留在 `_ChatPageState`
// 所在的库根文件。

typedef ConversationSwitcherSnapshot = ({List<ChatGroup> groups, int revision});

final _conversationSwitcherGroupsProvider =
    FutureProvider.autoDispose<List<ChatGroup>>((ref) {
      ref.watch(sessionRevisionProvider);
      return ref.watch(chatApiProvider).listGroups(limit: 30);
    });

/// 对话页的三栏布局：导航侧栏（壳层）+ 会话列表 + 时间线（内含详情侧栏）。
///
/// 列表 / 时间线两栏交给 [SpbListDetailLayout]：宽窗并排、窄窗只留时间线
/// （会话列表仍在导航侧栏的「对话」目的地里，窄窗走的是「列表页 → 推入
/// 详情页」那条路，不是在详情页里再塞一列）。选中项就是当前路由的 groupId，
/// 由路由持有，故来回拖窗口跨断点时选中态不会重置。
///
/// 会话列表宽度可拖（分隔线是 [SpbResizeHandle]），默认 200、夹在
/// 180–360、落盘在 prefs。它与右侧详情侧栏（默认 320）是两块独立的面板：
/// 一个切对话，一个看交付物 / 待办 / 诊断。
class DesktopConversationLayout extends ConsumerStatefulWidget {
  const DesktopConversationLayout({
    super.key,
    required this.groupId,
    required this.initialGroups,
    required this.child,
  });

  final String groupId;
  final ConversationSwitcherSnapshot? initialGroups;
  final Widget child;

  @override
  ConsumerState<DesktopConversationLayout> createState() =>
      _DesktopConversationLayoutState();
}

class _DesktopConversationLayoutState
    extends ConsumerState<DesktopConversationLayout> {
  static const double _defaultWidth = 200;
  static const double _minWidth = 180;
  static const double _maxWidth = 360;
  static const String _prefKey = 'chat.switcherWidth';

  double _width = _defaultWidth;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreWidth());
  }

  Future<void> _restoreWidth() async {
    try {
      final raw = await ref.read(preferencesStoreProvider).getString(_prefKey);
      final value = double.tryParse(raw ?? '');
      if (value == null || !mounted) return;
      setState(() => _width = value.clamp(_minWidth, _maxWidth));
    } catch (e) {
      SpbLog.warn('会话列表宽度读取失败，使用默认值', {'error': '$e'});
    }
  }

  void _persistWidth() {
    unawaited(() async {
      try {
        await ref
            .read(preferencesStoreProvider)
            .setString(_prefKey, _width.round().toString());
      } catch (e) {
        SpbLog.warn('会话列表宽度落盘失败', {'error': '$e'});
      }
    }());
  }

  @override
  Widget build(BuildContext context) => SpbListDetailLayout(
    hasSelection: true,
    listWidth: _width,
    listMinWidth: _minWidth,
    listMaxWidth: _maxWidth,
    onListWidthChanged: (value) => setState(() => _width = value),
    onListWidthChangeEnd: _persistWidth,
    listKey: const ValueKey('desktop-conversation-switcher-pane'),
    detailKey: const ValueKey('desktop-conversation-body'),
    list: _ConversationSwitcher(
      groupId: widget.groupId,
      initialGroups: widget.initialGroups,
    ),
    detail: widget.child,
  );
}

class _ConversationSwitcher extends ConsumerWidget {
  const _ConversationSwitcher({
    required this.groupId,
    required this.initialGroups,
  });

  final String groupId;
  final ConversationSwitcherSnapshot? initialGroups;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = initialGroups;
    final revision = ref.watch(sessionRevisionProvider);
    final groups = snapshot != null && snapshot.revision == revision
        ? AsyncData(snapshot.groups)
        : ref.watch(_conversationSwitcherGroupsProvider);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              title: const Text('对话'),
              trailing: IconButton(
                tooltip: '打开对话列表',
                icon: const Icon(Icons.list_alt_outlined),
                onPressed: () => context.go(SpbRoutes.home),
              ),
            ),
            Expanded(
              child: groups.when(
                loading: () => const SpbSkeletonList(),
                error: (_, _) => Center(
                  child: TextButton(
                    onPressed: () =>
                        ref.invalidate(_conversationSwitcherGroupsProvider),
                    child: const Text('重试加载对话'),
                  ),
                ),
                data: (items) => SpbVerticalListFocus(
                  child: ListView.builder(
                    key: const ValueKey('desktop-conversation-switcher'),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final selected = item.id == groupId;
                      return SpbVerticalListFocus.item(
                        context,
                        key: ValueKey(('conversation-row', item.id)),
                        index: index,
                        builder: (focusNode) => ListTile(
                          key: ValueKey('switch-conversation-${item.id}'),
                          focusNode: focusNode,
                          selected: selected,
                          title: Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: selected && focusNode == null
                              ? null
                              : () {
                                  if (selected) return;
                                  context.pushReplacement(
                                    SpbRoutes.chat(item.id),
                                    extra: (groups: items, revision: revision),
                                  );
                                },
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 侧边栏收起/展开的宽度动画。
///
/// ## 为什么用「裁剪」而不是「让内容重排」
///
/// 侧边栏里是交付物树 / 待办列表这类窄列表。若动画直接改宽度，子树每帧
/// 重新布局（文字换行、列表项重建），收起/展开会看到内容在抽动，长对话
/// 下还会掉帧。这里让子树**保持定宽**（`OverflowBox` 放开约束），动画只
/// 改外层宽度并 `ClipRect` —— 期间子树零重排，只是被裁掉。
///
/// ## 为什么动画结束还要 `Offstage`
///
/// `ClipRect` 只停绘制，子树仍然参与 layout。收起到位后切 `Offstage`，
/// 把 layout / paint / hitTest / 语义一起关掉，与 「收起不销毁子树」
/// 的既有结论一致（State、Element、ScrollPosition 全部保留）。
///
/// ## 展开要立刻上屏
///
/// 收起是「等动画结束再 Offstage」，展开则必须在宽度开始增长的**同一帧**
/// 就把子树放出来，否则会看到一条空白的区域先长出来、内容最后才出现。
class _CollapsibleSidePanel extends StatefulWidget {
  const _CollapsibleSidePanel({
    required this.expanded,
    required this.width,
    required this.child,
  });

  final bool expanded;
  final double width;
  final Widget child;

  @override
  State<_CollapsibleSidePanel> createState() => _CollapsibleSidePanelState();
}

class _CollapsibleSidePanelState extends State<_CollapsibleSidePanel> {
  /// 完全收起后为 true（子树 Offstage）。
  late bool _offstage = !widget.expanded;

  @override
  void didUpdateWidget(_CollapsibleSidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded && _offstage) {
      setState(() => _offstage = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final duration = SpbMotion.duration(context, SpbDuration.fast);
    // 减少动效时 `AnimatedContainer` 不保证触发 onEnd，故直接按目标态算。
    final offstage = duration == Duration.zero ? !widget.expanded : _offstage;

    return AnimatedContainer(
      duration: duration,
      curve: SpbCurves.standard,
      width: widget.expanded ? widget.width : 0,
      onEnd: () {
        if (!widget.expanded && !_offstage) {
          setState(() => _offstage = true);
        }
      },
      child: Offstage(
        offstage: offstage,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.centerLeft,
            minWidth: widget.width,
            maxWidth: widget.width,
            child: SizedBox(width: widget.width, child: widget.child),
          ),
        ),
      ),
    );
  }
}
