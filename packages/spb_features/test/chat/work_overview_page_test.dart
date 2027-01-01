import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

/// 工作概览首页：先给「要不要我出手」的结论（hero），再给指标与条目。
ChatGroup _group({
  required String id,
  required String title,
  Map<String, dynamic>? currentGoal,
  String status = 'active',
}) => ChatGroup(
  id: id,
  userId: 'usr_1',
  title: title,
  status: status,
  createdAt: DateTime(2024, 3, 5),
  updatedAt: DateTime(2024, 3, 5),
  currentGoal: currentGoal,
);

ChatConfirmation _confirmation({
  required String id,
  required String groupId,
  String reason = '是否继续执行任务？',
}) => ChatConfirmation(
  id: id,
  turnId: 'turn_$id',
  groupId: groupId,
  userId: 'usr_1',
  kind: 'continue_suggestion',
  status: 'pending',
  createdAt: DateTime(2024, 3, 5),
  decision: {'decision': 'need_confirmation', 'reason': reason},
);

const _blockedGoal = {
  'goal': {'id': 'goal1', 'goal_text': '完成发布', 'current_task_id': 'TASK-002'},
  'tasks': [
    {
      'goal_id': 'goal1',
      'task_id': 'TASK-001',
      'title': '整理资料',
      'status': 'completed',
    },
    {
      'goal_id': 'goal1',
      'task_id': 'TASK-002',
      'title': '检查签名',
      'status': 'error_stopped',
    },
  ],
  'progress': {'total': 2, 'completed': 0, 'error_stopped': 1, 'blocked': 1},
};

/// 一屏放得下 hero + 指标条 + 三行卡，免得断言被视口截断。
void _useTallSurface(
  WidgetTester tester, {
  Size size = const Size(1000, 1400),
}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Widget _page({
  required List<ChatGroup> groups,
  MeOverview? overview,
  bool overviewUnavailable = false,
  Map<String, String> moreHints = const {},
  Map<String, VoidCallback> moreActions = const {},
  ValueChanged<String>? onOpenGroupId,
  VoidCallback? onCreateConversation,
  void Function(String groupId, String turnId)? onOpenTurn,
  PendingConfirmationSummary? confirmations,
  bool confirmationsUnavailable = false,
  bool loading = false,
  bool loadFailed = false,
  bool fromCache = false,
  bool hasMore = false,
  GroupFileSummary? Function(String groupId)? fileSummaryOf,
  void Function(ChatConfirmation?)? onOpenConfirmations,
  void Function(ChatGroup, WorkDetailSection, {GoalTask? task})? onOpenWork,
  Map<String, GroupTurnSummary>? turnSummaries,
}) => MaterialApp(
  theme: SpbTheme.light(),
  home: WorkOverviewPage(
    groups: groups,
    loading: loading,
    hasMore: hasMore,
    fromCache: fromCache,
    loadFailed: loadFailed,
    confirmations: confirmations,
    confirmationsUnavailable: confirmationsUnavailable,
    overview: overview,
    overviewUnavailable: overviewUnavailable,
    moreHints: moreHints,
    moreActions: moreActions,
    onOpenGroupId: onOpenGroupId,
    onCreateConversation: onCreateConversation,
    onOpenTurn: onOpenTurn,
    onRefresh: () async {},
    onLoadMore: () {},
    onOpenConversations: () {},
    onOpenConfirmations: onOpenConfirmations ?? (_) {},
    onOpenWork: onOpenWork ?? (_, _, {task}) {},
    onAssistant: () {},
    fileSummaryOf: fileSummaryOf,
    turnSummaries: turnSummaries,
  ),
);

/// 构造一份 `/me/overview` 载荷（`attention.items` 可按需给）。
MeOverview _overview({
  int attentionTotal = 0,
  List<Map<String, dynamic>> items = const [],
  bool truncated = false,
  int confirmation = 0,
  int failedTurn = 0,
  int taskIssue = 0,
  int worksTotal = 1,
  int worksActive = 0,
  int worksWithIssues = 0,
  int completedCount = 0,
  int completedDelta = 0,
}) => MeOverview.fromJson({
  'generated_at': DateTime.now().toUtc().toIso8601String(),
  'attention': {
    'total': attentionTotal,
    'counts': {
      'confirmation': confirmation,
      'failed_turn': failedTurn,
      'task_issue': taskIssue,
    },
    'items': items,
    'truncated': truncated,
  },
  'works': {
    'total': worksTotal,
    'active': worksActive,
    'with_issues': worksWithIssues,
  },
  'completed_turns': {
    'days': 7,
    'count': completedCount,
    'previous': completedCount - completedDelta,
    'delta': completedDelta,
  },
});

void main() {
  testWidgets('首屏层级：hero 结论在最前，指标条次之，条目在后', (tester) async {
    _useTallSurface(tester);
    final groups = [
      _group(id: 'g1', title: '发布版本', currentGoal: _blockedGoal),
      _group(id: 'g2', title: '处理反馈'),
    ];
    final confirmations = PendingConfirmationSummary.fromItems([
      _confirmation(id: 'cf_1', groupId: 'g1'),
      _confirmation(id: 'cf_2', groupId: 'g2'),
    ], limit: 50);
    await tester.pumpWidget(
      _page(
        groups: groups,
        confirmations: confirmations,
        fileSummaryOf: (id) => id == 'g1'
            ? const GroupFileSummary(fileCount: 3, totalBytes: 120)
            : null,
      ),
    );
    await tester.pumpAndSettle();

    final hero = find.byKey(const ValueKey('work-overview-hero'));
    expect(hero, findsOneWidget);
    // hero 就是结论：三件事（2 待确认 + 1 个有异常任务的工作）与构成。
    expect(
      find.descendant(of: hero, matching: find.text('3 件事需要你处理')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: hero, matching: find.text('2 项待确认 · 1 项失败 · 1 项阻塞')),
      findsOneWidget,
    );

    final worksCard = find.byKey(const ValueKey('work-overview-stat-works'));
    final issuesCard = find.byKey(const ValueKey('work-overview-stat-issues'));
    final filesCard = find.byKey(const ValueKey('work-overview-stat-files'));
    expect(
      find.descendant(of: worksCard, matching: find.text('2')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: issuesCard, matching: find.text('1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: issuesCard, matching: find.text('1 项失败 · 1 项阻塞')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: filesCard, matching: find.text('3')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: filesCard, matching: find.text('1 个工作有本地副本')),
      findsOneWidget,
    );

    // 顺序：hero → 指标条 → 待你处理条目 → 当前工作预览。
    expect(
      tester.getTopLeft(hero).dy,
      lessThan(tester.getTopLeft(worksCard).dy),
      reason: '结论在指标之前',
    );
    expect(
      tester.getTopLeft(worksCard).dy,
      lessThan(
        tester
            .getTopLeft(
              find.byKey(
                const ValueKey('work-overview-row-home-confirmations'),
              ),
            )
            .dy,
      ),
      reason: '指标条在待处理条目之前',
    );
    expect(
      tester
          .getTopLeft(
            find.byKey(const ValueKey('work-overview-row-home-confirmations')),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(
              find.byKey(const ValueKey('work-overview-row-preview-work-g1')),
            )
            .dy,
      ),
      reason: '待处理在进展预览之前',
    );

    // 颜色只承载含义：只有异常指标上 errorContainer，其余保持中性卡面。
    final scheme = SpbTheme.light().colorScheme;
    expect(tester.widget<SpbCard>(issuesCard).color, scheme.errorContainer);
    expect(tester.widget<SpbCard>(worksCard).color, isNull);
    expect(tester.widget<SpbCard>(filesCard).color, isNull);
  });

  testWidgets('hero 动作与指标卡直达对应分区', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本', currentGoal: _blockedGoal)],
        confirmations: PendingConfirmationSummary.fromItems([
          _confirmation(id: 'cf_1', groupId: 'g1'),
        ], limit: 50),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('work-overview-hero-action')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '待你处理'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('work-overview-stat-works')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '当前工作'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('work-overview-stat-issues')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '异常任务'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('work-overview-stat-files')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '交付物'), findsOneWidget);
  });

  testWidgets('待确认状态未核实时 hero 与指标都不编造计数', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        confirmationsUnavailable: true,
      ),
    );
    await tester.pumpAndSettle();

    final hero = find.byKey(const ValueKey('work-overview-hero'));
    expect(
      find.descendant(of: hero, matching: find.text('待确认状态未核实')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: hero, matching: find.text('稍后刷新重试')),
      findsOneWidget,
    );
    expect(find.textContaining('项待确认'), findsNothing);
  });

  testWidgets('首屏没有缓存时先给骨架，不把加载中显示成 0', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_page(groups: const [], loading: true));
    // 骨架里的 shimmer 会一直排帧，这里只推一帧，不等动画收敛。
    await tester.pump();

    expect(find.bySemanticsLabel('正在读取工作概览'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('work-overview-stat-works')),
      findsNothing,
      reason: '骨架期间不出指标卡，避免把未知显示成 0',
    );

    // 读取失败且窗口为空：数值给「—」，不是 0。
    await tester.pumpWidget(_page(groups: const [], loadFailed: true));
    await tester.pumpAndSettle();
    for (final key in const [
      'work-overview-stat-works',
      'work-overview-stat-issues',
    ]) {
      final card = find.byKey(ValueKey(key));
      expect(
        find.descendant(of: card, matching: find.text('—')),
        findsOneWidget,
      );
      expect(find.descendant(of: card, matching: find.text('0')), findsNothing);
    }
  });

  testWidgets('列表行卡片带语义色图标、状态胶囊、进度条与相对时间', (tester) async {
    _useTallSurface(tester);
    final opened = <(String, WorkDetailSection)>[];
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本', currentGoal: _blockedGoal)],
        confirmations: PendingConfirmationSummary.fromItems([
          _confirmation(id: 'cf_1', groupId: 'g1'),
        ], limit: 50),
        onOpenWork: (group, section, {task}) => opened.add((group.id, section)),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('work-overview-row-preview-work-g1'));
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.byType(SpbCard)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('待你确认')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('2024-03-05')),
      findsOneWidget,
      reason: '行尾给出最近更新时间',
    );
    expect(
      find.descendant(of: row, matching: find.byType(SpbStatusPill)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.byType(LinearProgressIndicator)),
      findsOneWidget,
      reason: '进度用细进度条扫视，不用读文字',
    );
    final bar = tester.widget<LinearProgressIndicator>(
      find.descendant(of: row, matching: find.byType(LinearProgressIndicator)),
    );
    expect(bar.value, 0);
    expect(bar.semanticsLabel, '进度 0/2');

    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(opened, [('g1', WorkDetailSection.overview)]);
  });

  testWidgets('服务端 total 在手时 hero 给确定数字，不再写「至少」', (tester) async {
    _useTallSurface(tester);
    // 窗口满（1 条 = limit）但服务端说共 3 条：数字确定，不标「至少」/「+」。
    final authoritative = PendingConfirmationSummary.fromItems(
      [_confirmation(id: 'cf_1', groupId: 'g1')],
      limit: 1,
      serverTotal: 3,
    );
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        confirmations: authoritative,
      ),
    );
    await tester.pumpAndSettle();

    final hero = find.byKey(const ValueKey('work-overview-hero'));
    expect(
      find.descendant(of: hero, matching: find.text('3 项待确认')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: hero, matching: find.textContaining('至少')),
      findsNothing,
    );

    // 旧服务端（无 total）+ 满页：退回窗口推断，数字带「+」而不冒充确定值。
    final legacy = PendingConfirmationSummary.fromItems([
      _confirmation(id: 'cf_1', groupId: 'g1'),
    ], limit: 1);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        confirmations: legacy,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-overview-hero')),
        matching: find.text('1+ 项待确认'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('没有需要处理的事时不占首屏：隐藏待你处理、hero 给结论', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final hero = find.byKey(const ValueKey('work-overview-hero'));
    expect(
      find.descendant(of: hero, matching: find.text('当前没有需要你处理的事')),
      findsOneWidget,
    );
    expect(find.text('待你处理'), findsNothing);
    expect(
      find.byKey(const ValueKey('work-overview-hero-action')),
      findsNothing,
      reason: '无事可处理时不给主按钮',
    );
  });

  testWidgets('/me/overview 在手：hero 与指标用权威计数，并标数据截至', (tester) async {
    _useTallSurface(tester);
    final overview = MeOverview.fromJson({
      'generated_at': DateTime.now()
          .toUtc()
          .subtract(const Duration(minutes: 2))
          .toIso8601String(),
      'attention': {
        'total': 7,
        'counts': {'confirmation': 4, 'failed_turn': 2, 'task_issue': 1},
        'items': <dynamic>[],
        'truncated': false,
      },
      'works': {'total': 40, 'active': 5, 'with_issues': 3},
      'completed_turns': {'days': 7, 'count': 14, 'previous': 12, 'delta': 2},
    });
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overview: overview,
        // 窗口里只加载到 1 条确认：hero 必须用权威 7，而不是窗口的 1。
        confirmations: PendingConfirmationSummary.fromItems([
          _confirmation(id: 'cf_1', groupId: 'g1'),
        ], limit: 50),
      ),
    );
    await tester.pumpAndSettle();

    final hero = find.byKey(const ValueKey('work-overview-hero'));
    expect(
      find.descendant(of: hero, matching: find.text('7 件事需要你处理')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: hero,
        matching: find.text('4 项待确认 · 1 个工作有任务异常 · 2 个工作最近一轮失败'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-overview-stat-works')),
        matching: find.text('40'),
      ),
      findsOneWidget,
      reason: '当前工作用服务端总数（不受 30 条分页限制）',
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-overview-stat-issues')),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('计数由服务端汇总'), findsOneWidget);
    expect(find.textContaining('数据截至'), findsOneWidget);
    expect(find.textContaining('统计范围 最近 30 天'), findsNothing);
  });

  testWidgets('无 overview（旧服务端）退回窗口口径，仍写统计范围', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('统计范围 最近 30 天'), findsOneWidget);
    expect(find.textContaining('数据截至'), findsNothing);
  });

  testWidgets('无事可处理时用 completed_turns 给参照系', (tester) async {
    _useTallSurface(tester);
    final overview = MeOverview.fromJson({
      'generated_at': DateTime.now().toUtc().toIso8601String(),
      'attention': {
        'total': 0,
        'counts': {'confirmation': 0, 'failed_turn': 0, 'task_issue': 0},
        'items': <dynamic>[],
        'truncated': false,
      },
      'works': {'total': 2, 'active': 0, 'with_issues': 0},
      'completed_turns': {'days': 7, 'count': 14, 'previous': 12, 'delta': 2},
    });
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overview: overview,
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final hero = find.byKey(const ValueKey('work-overview-hero'));
    expect(
      find.descendant(of: hero, matching: find.text('当前没有需要你处理的事')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: hero,
        matching: find.textContaining('近 7 天完成 14 轮，比上周多 2 轮'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('待你处理以 attention.items 为主源：服务端排序、窗口外也在列表里', (tester) async {
    _useTallSurface(tester);
    final opened = <String>[];
    ChatConfirmation? openedConfirmation;
    final overview = _overview(
      attentionTotal: 3,
      failedTurn: 1,
      confirmation: 1,
      taskIssue: 1,
      worksTotal: 1,
      worksWithIssues: 2,
      items: [
        {
          'kind': 'failed_turn',
          'group_id': 'g_out',
          'group_title': '窗口外的工作',
          'turn_id': 't9',
          'created_at': DateTime.now()
              .toUtc()
              .subtract(const Duration(hours: 1))
              .toIso8601String(),
        },
        {
          'kind': 'confirmation',
          'group_id': 'g1',
          'confirmation_id': 'cf_1',
          'title': '服务端给的问题',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
        {
          'kind': 'task_issue',
          'group_id': 'g_out2',
          'group_title': '另一个窗口外的工作',
          'error_count': 2,
          'blocked_count': 1,
        },
      ],
    );
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overview: overview,
        confirmations: PendingConfirmationSummary.fromItems([
          _confirmation(id: 'cf_1', groupId: 'g1', reason: '窗口内的正文'),
        ], limit: 50),
        onOpenGroupId: opened.add,
        onOpenConfirmations: (c) => openedConfirmation = c,
      ),
    );
    await tester.pumpAndSettle();

    // 顺序跟服务端一致：失败轮次在最前（此前页面按「确认优先」）。
    final rows = tester
        .widgetList<Padding>(
          find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith(
                  'work-overview-row-',
                ),
          ),
        )
        .map((w) => (w.key! as ValueKey<String>).value)
        .toList();
    expect(
      rows.indexOf('work-overview-row-failure-g_out-t9'),
      lessThan(rows.indexOf('work-overview-row-confirm-cf_1')),
    );

    // 窗口外的失败轮次也能列出来（此前只在窗口内合成，会缺这一行）。
    expect(find.text('窗口外的工作'), findsOneWidget);
    expect(find.text('另一个窗口外的工作'), findsOneWidget);
    // 确认行优先用窗口内的正文（富信息仍来自 /chat/confirmations）。
    expect(find.text('窗口内的正文'), findsOneWidget);

    await tester.tap(find.text('另一个窗口外的工作'));
    await tester.pumpAndSettle();
    expect(opened, ['g_out2'], reason: '窗口外没有 ChatGroup，退到对话');

    await tester.tap(find.text('窗口内的正文'));
    await tester.pumpAndSettle();
    expect(openedConfirmation?.id, 'cf_1');
  });

  testWidgets('attention 被截断时说明还有多少件没列出来', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overview: _overview(
          attentionTotal: 25,
          confirmation: 25,
          truncated: true,
          worksTotal: 1,
          items: [
            {
              'kind': 'confirmation',
              'group_id': 'g1',
              'confirmation_id': 'cf_1',
              'title': '要确认',
            },
          ],
        ),
        confirmations: PendingConfirmationSummary.fromItems([
          _confirmation(id: 'cf_1', groupId: 'g1'),
        ], limit: 50),
      ),
    );
    await tester.pumpAndSettle();

    // 待你处理分区由「查看全部待处理」进入（只有确认时 hero 的动作是打开确认列表）。
    await tester.tap(find.text('查看全部待处理'));
    await tester.pumpAndSettle();
    expect(find.text('25 件事需要你处理'), findsOneWidget);
    expect(find.text('还有 24 件未列出（共 25 件）'), findsOneWidget);
  });

  testWidgets('当前工作只加载了一页时写出「已加载 N / 共 M」', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        hasMore: true,
        overview: _overview(worksTotal: 40),
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('work-overview-stat-works')));
    await tester.pumpAndSettle();
    expect(find.text('已加载 1 / 共 40 个工作'), findsOneWidget);
    expect(find.text('加载更多工作'), findsOneWidget);
  });

  testWidgets('「更多」入口带一行已有数据源的提示', (tester) async {
    _useTallSurface(tester);
    var openedNotices = 0;
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overview: _overview(worksTotal: 1),
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
        moreActions: {'通知中心': () => openedNotices++},
        moreHints: const {'通知中心': '3 条未读'},
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('通知中心'), findsOneWidget);
    expect(find.text('3 条未读'), findsOneWidget);
    await tester.tap(find.text('通知中心'));
    expect(openedNotices, 1);
  });

  testWidgets('聚合请求失败时口径行写「计数未核实」而不是默默退回窗口', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overviewUnavailable: true,
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('计数未核实'), findsOneWidget);
    expect(find.textContaining('统计范围 最近 30 天'), findsOneWidget);
  });

  testWidgets('工作详情页写同一个「数据截至」', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: SpbTheme.light(),
        home: WorkOverviewDetailPage(
          group: _group(id: 'g1', title: '发布版本', currentGoal: _blockedGoal),
          initialSection: WorkDetailSection.overview,
          generatedAt: DateTime.now().subtract(const Duration(minutes: 3)),
          onOpenConversation: () {},
          deliverablesBuilder: (_) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('计数由服务端汇总'), findsOneWidget);
    expect(find.textContaining('数据截至'), findsOneWidget);
  });

  testWidgets('概览可以直接新建对话；未注入入口时不渲染按钮', (tester) async {
    _useTallSurface(tester);
    var created = 0;
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overview: _overview(worksTotal: 1),
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
        onCreateConversation: () => created++,
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('work-overview-create'));
    expect(button, findsOneWidget);
    expect(find.byTooltip('新建对话'), findsOneWidget);
    await tester.tap(button);
    expect(created, 1);

    // 宿主未注入（没有 onCreateGroup）时不留一个点不动的按钮。
    await tester.pumpWidget(
      _page(
        groups: [_group(id: 'g1', title: '发布版本')],
        overview: _overview(worksTotal: 1),
        confirmations: PendingConfirmationSummary.fromItems(
          const [],
          limit: 50,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('work-overview-create')), findsNothing);
  });

  testWidgets('分区切换经共享轴过渡，列表行错峰入场', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(
      _page(
        groups: [
          _group(id: 'g1', title: '发布版本', currentGoal: _blockedGoal),
          _group(id: 'g2', title: '处理反馈'),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SpbSharedAxisSwitch), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('work-overview-stat-works')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('work-overview-row-work-g2')),
        matching: find.byType(SpbEntranceFade),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('work-overview-row-work-g1')),
      findsOneWidget,
    );
  });
}
