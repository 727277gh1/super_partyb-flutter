import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

void main() {
  late Dio dio;
  late DioAdapter adapter;
  late ChatApi api;

  setUp(() {
    dio = createDio(baseUrl: 'https://api.test/pba');
    adapter = DioAdapter(dio: dio);
    api = ChatApi(dio);
  });

  /// `groupRowToDict` 的真实输出形状（`internal/server/chat.go`）。
  Map<String, dynamic> groupJson({
    required String id,
    String title = '某个对话',
    String status = 'active',
    String updatedAt = '2024-03-05T08:09:10Z',
    Map<String, dynamic>? extra,
  }) => {
    'id': id,
    'user_id': 'usr_1',
    'title': title,
    'status': status,
    'created_at': '2024-03-05T08:00:00Z',
    'updated_at': updatedAt,
    ...?extra,
  };

  /// 带 `current_goal` 快照的 group（服务端 `loadGroupGoalSnapshots` 批量
  /// 下发，`goalSnapshotDTO` 形状：`{goal, tasks, progress}`）。
  Map<String, dynamic> groupWithGoalJson({
    required String id,
    String title = '有目标的对话',
    String goalText = '把 500 报错定位并修掉',
    String? currentTaskId = 'TASK-005',
  }) => groupJson(
    id: id,
    title: title,
    extra: {
      'goal': '', // 旧列空：currentGoalText 应回落不到它
      'current_goal': {
        'goal': {
          'id': 'goal_1',
          'group_id': id,
          'goal_text': goalText,
          'status': 'active',
          'tasks_source': 'llm_expand',
          if (currentTaskId != null) 'current_task_id': currentTaskId,
          'created_at': '2024-03-05T08:00:00Z',
          'updated_at': '2024-03-05T08:00:00Z',
        },
        'tasks': <Map<String, dynamic>>[],
        'progress': {
          'total': 7,
          'completed': 4,
          'in_progress': 1,
          'blocked': 0,
          'error_stopped': 0,
          'pending': 2,
          'percent': 57,
        },
      },
    },
  );

  /// 挂一页 groups 响应。
  void mockPage({
    required int offset,
    required List<Map<String, dynamic>> items,
    int limit = 30,
  }) {
    adapter.onGet(
      '/chat/groups',
      (server) => server.reply(200, {'items': items}),
      queryParameters: {'limit': limit, 'offset': offset},
    );
  }

  /// 等 dio mock 的响应落地。
  ///
  /// ⚠️ 用 [WidgetTester.pump] 推进**假时区**，不能用 `runAsync`：
  /// dio 的 mock 响应是在一个 `Timer` 里 resolve 的，而 `testWidgets` 默认跑在
  /// FakeAsync 时区——`runAsync` 跑真实时区，**不会推进假时钟**，Timer 永远不触发，
  /// 页面会一直停在 loading（实测：连续 6 次 runAsync + pump 后仍只有 AppBar）。
  /// `pump(Duration)` 显式推进假时钟，Timer 才会触发。
  Future<void> settleIo(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  testWidgets('筛选结果不足一屏时仍可加载下一页', (tester) async {
    Map<String, dynamic> failedGroup(String id, String title) => groupJson(
      id: id,
      title: title,
      extra: {
        'current_goal': {
          'progress': {'error_stopped': 1},
        },
      },
    );

    mockPage(
      offset: 0,
      limit: 2,
      items: [
        failedGroup('failed-1', '第一页失败对话'),
        groupJson(id: 'active', title: '其他对话'),
      ],
    );
    mockPage(offset: 2, limit: 2, items: [failedGroup('failed-2', '第二页失败对话')]);
    await tester.pumpWidget(
      MaterialApp(
        home: GroupListPage(api: api, pageSize: 2, onOpenWorkOverview: () {}),
      ),
    );
    await settleIo(tester);
    await tester.tap(find.byTooltip('筛选已加载的对话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('任务失败'));
    await tester.pumpAndSettle();
    expect(find.text('第一页失败对话'), findsOneWidget);
    expect(find.text('其他对话'), findsNothing);
    await tester.tap(find.text('加载更多对话'));
    await settleIo(tester);
    expect(find.text('第二页失败对话'), findsOneWidget);
    expect(find.text('加载更多对话'), findsNothing);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    ThemeData? theme,
    void Function(ChatGroup)? onOpenGroup,
    Future<ChatGroup> Function(String)? onCreateGroup,
    GroupActionHandler? onGroupAction,
    Stream<GroupUpdate>? groupUpdates,
    PendingConfirmationSummary? pendingConfirmations,
    bool pendingConfirmationsUnavailable = false,
    VoidCallback? onRefreshConfirmations,
    VoidCallback? onOpenHabits,
    VoidCallback? onOpenTwin,
    VoidCallback? onOpenSettings,
    GroupCacheStore? cache,
    String? userId,
    Future<bool> Function(ArchiveSnapshot)? onOpenSnapshotSite,
    Future<void> Function(String, List<int>)? onSaveSnapshot,
    Map<String, GroupFileSummary>? fileSummary,
    String? Function(String agentId)? agentNameOf,
    int pageSize = 30,
    // 默认按**移动端**装配：新建入口是 FAB。桌面端载体（AppBar ＋）由
    // `createInFab: false` 覆盖，见「新建入口载体」用例。
    bool createInFab = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: GroupListPage(
          api: api,
          onOpenGroup: onOpenGroup,
          onCreateGroup: onCreateGroup,
          createInFab: createInFab,
          onGroupAction: onGroupAction,
          groupUpdates: groupUpdates,
          pendingConfirmations: pendingConfirmations,
          pendingConfirmationsUnavailable: pendingConfirmationsUnavailable,
          onRefreshConfirmations: onRefreshConfirmations,
          onOpenHabits: onOpenHabits,
          onOpenTwin: onOpenTwin,
          onOpenSettings: onOpenSettings,
          cache: cache,
          userId: userId,
          onOpenSnapshotSite: onOpenSnapshotSite,
          onSaveSnapshot: onSaveSnapshot,
          groupFileSummary: fileSummary == null
              ? null
              : (groupId) => fileSummary[groupId],
          agentNameOf: agentNameOf,
          pageSize: pageSize,
        ),
      ),
    );
    await settleIo(tester);
  }

  /// 内存版 [GroupCacheStore]（页面单测不造 drift 库）。
  ///
  /// 语义与 `DriftGroupCacheStore` 对齐到「页面依赖的部分」：整表替换、
  /// 按 user 隔离、读失败返回空。**不做**坏行跳过/排序等实现细节——那些由
  /// `spb_data` 的测试覆盖（见 `database_test.dart`）。
  late FakeGroupCacheStore fakeCache;
  setUp(() => fakeCache = FakeGroupCacheStore());

  /// 一份服务端 `POST /chat/groups` 的响应体（`groupToDict` 的形状）。
  Map<String, dynamic> createdJson({
    String id = 'g_new',
    String title = '新对话',
  }) => groupJson(id: id, title: title);

  testWidgets('渲染对话列表（标题 + 相对时间）', (tester) async {
    mockPage(
      offset: 0,
      items: [
        groupJson(id: 'g1', title: '报错排查'),
        groupJson(id: 'g2', title: '第二个对话'),
      ],
    );
    await pumpPage(tester);

    expect(find.text('报错排查'), findsOneWidget);
    expect(find.text('第二个对话'), findsOneWidget);
    expect(find.text('对话'), findsOneWidget); // AppBar 标题
  });

  testWidgets('按更新时间分为今天 / 昨天 / 上周 / 上月 / 很久以前', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    String iso(DateTime local) => local.toUtc().toIso8601String();
    mockPage(
      offset: 0,
      items: [
        groupJson(id: 'g_today', title: '今天的对话', updatedAt: iso(now)),
        groupJson(
          id: 'g_yesterday',
          title: '昨天的对话',
          updatedAt: iso(today.subtract(const Duration(days: 1))),
        ),
        groupJson(
          id: 'g_week',
          title: '上周的对话',
          updatedAt: iso(today.subtract(const Duration(days: 3))),
        ),
        groupJson(
          id: 'g_month',
          title: '上月的对话',
          updatedAt: iso(today.subtract(const Duration(days: 10))),
        ),
        groupJson(
          id: 'g_old',
          title: '很久以前的对话',
          updatedAt: iso(today.subtract(const Duration(days: 40))),
        ),
      ],
    );
    await pumpPage(tester);
    await tester.pumpAndSettle();

    final labels = ['今天', '昨天', '上周', '上月', '很久以前'];
    final keys = [
      'group-section-today',
      'group-section-yesterday',
      'group-section-lastWeek',
      'group-section-lastMonth',
      'group-section-longAgo',
    ];
    for (var i = 0; i < labels.length; i++) {
      expect(find.text(labels[i]), findsOneWidget);
      expect(find.byKey(ValueKey(keys[i])), findsOneWidget);
    }
    final tops = [
      for (final key in keys) tester.getRect(find.byKey(ValueKey(key))).top,
    ];
    for (var i = 1; i < tops.length; i++) {
      expect(tops[i], greaterThan(tops[i - 1]), reason: '分组应按最近到最久排列');
    }
    expect(find.text('今天的对话'), findsOneWidget);
    expect(find.text('很久以前的对话'), findsOneWidget);
  });

  testWidgets('卡片之间与卡片内都留出呼吸间距', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    mockPage(
      offset: 0,
      items: [
        groupJson(id: 'g1', title: '第一张'),
        groupJson(id: 'g2', title: '第二张'),
      ],
    );
    await pumpPage(tester);
    await tester.pumpAndSettle();

    final r1 = tester.getRect(find.byKey(const ValueKey('g1')));
    final r2 = tester.getRect(find.byKey(const ValueKey('g2')));
    expect(r2.top - r1.bottom, greaterThanOrEqualTo(SpbSpacing.lg));
    // 卡片内边距从 12/8 提到 16/12 后，单行卡片高度不低于 48。
    expect(r1.height, greaterThanOrEqualTo(48));
  });

  testWidgets('孪生探索群展示「孪生探索」胶囊，普通群不展示', (tester) async {
    mockPage(
      offset: 0,
      items: [
        groupJson(
          id: 'g_twin',
          title: '探索群A',
          extra: {
            'metadata': {'kind': 'twin_exploration'},
          },
        ),
        groupJson(id: 'g_plain', title: '我自己的群'),
      ],
    );
    await pumpPage(tester);

    expect(
      find.byKey(const ValueKey('twin-exploration-tag')),
      findsOneWidget,
      reason: '只有 metadata.kind=twin_exploration 的群带标识',
    );
    expect(find.text('孪生探索'), findsOneWidget);
  });

  testWidgets('孪生探索群在桌面单列布局同样展示胶囊', (tester) async {
    mockPage(
      offset: 0,
      items: [
        groupJson(
          id: 'g_twin',
          title: '探索群A',
          extra: {
            'metadata': {'kind': 'twin_exploration'},
          },
        ),
      ],
    );
    await pumpPage(tester, theme: SpbTheme.lightFor(TargetPlatform.linux));

    expect(find.byKey(const ValueKey('twin-exploration-tag')), findsOneWidget);
  });

  testWidgets('归档对话显示「已归档」标记', (tester) async {
    // 归档状态必须可见，否则用户会奇怪为什么这个对话不更新。
    mockPage(
      offset: 0,
      items: [groupJson(id: 'g1', title: '旧对话', status: 'archived')],
    );
    await pumpPage(tester);

    expect(find.text('已归档'), findsOneWidget);
  });

  testWidgets('状态徽标：活跃显示「进行中」，归档显示「已归档」', (tester) async {
    // 状态必须常显在同一视觉位置（对齐小程序 work-list 的状态 chip）：
    // 只在归档行出现「已归档」文字时，用户无法一眼比较各对话的状态。
    mockPage(
      offset: 0,
      items: [
        groupJson(id: 'g1', title: '活跃对话'),
        groupJson(id: 'g2', title: '旧对话', status: 'archived'),
      ],
    );
    await pumpPage(tester);

    expect(find.text('进行中'), findsOneWidget);
    expect(find.text('已归档'), findsOneWidget);
  });

  testWidgets('未知状态原样显示（不误标成「进行中」）', (tester) async {
    // 服务端将来新增状态时，宁可露出原始值，也不要错误地显示成进行中。
    mockPage(
      offset: 0,
      items: [groupJson(id: 'g1', title: '暂停中', status: 'paused')],
    );
    await pumpPage(tester);

    expect(find.text('进行中'), findsNothing);
    expect(find.text('paused'), findsOneWidget);
  });

  testWidgets('点击条目回调携带该 ChatGroup', (tester) async {
    final opened = <ChatGroup>[];
    mockPage(
      offset: 0,
      items: [groupJson(id: 'g1', title: '点我')],
    );
    await pumpPage(tester, onOpenGroup: opened.add);

    await tester.tap(find.text('点我'));
    await tester.pump();

    expect(opened, hasLength(1));
    expect(opened.single.id, 'g1');
  });

  testWidgets('空列表显示空状态', (tester) async {
    mockPage(offset: 0, items: []);
    await pumpPage(tester);

    expect(find.text('还没有对话'), findsOneWidget);
  });

  testWidgets('空列表带「新建对话」CTA，点击走既有 onCreateGroup', (tester) async {
    final titles = <String>[];
    mockPage(offset: 0, items: []);
    await pumpPage(
      tester,
      onCreateGroup: (title) async {
        titles.add(title);
        return ChatGroup.fromJson(createdJson(id: 'g_new', title: title));
      },
    );

    final cta = find.byKey(const ValueKey('group-list-empty-create'));
    expect(cta, findsOneWidget, reason: '空态应当给出下一步动作，不只告知「空」');

    await tester.tap(cta);
    await tester.pumpAndSettle();

    expect(titles, [defaultGroupTitle], reason: 'CTA 必须复用既有建对话回调');
  });

  testWidgets('未注入 onCreateGroup 时空态不渲染 CTA（点了没反应的按钮更糟）', (tester) async {
    mockPage(offset: 0, items: []);
    await pumpPage(tester);

    expect(find.text('还没有对话'), findsOneWidget);
    expect(find.byKey(const ValueKey('group-list-empty-create')), findsNothing);
  });

  testWidgets('空列表仍可下拉刷新（EmptyState 嵌在可滚动 ListView 里）', (tester) async {
    // ## 这条防的是什么（#126）
    //
    // 空态从「无滚动的 Center」改成共享 `StatusSurface` 后，最容易踩的坑是
    // 无条件用 `minHeight: constraints.maxHeight`——空态一旦被放进 `ListView`
    // （为了让空列表也能下拉），高度就是无界的。形态退回成全屏 `Center`
    // 时下拉刷新会静默失效，且不会有任何异常可抓。
    mockPage(offset: 0, items: []);
    await pumpPage(tester);

    expect(find.text('还没有对话'), findsOneWidget);
    expect(
      find.byType(RefreshIndicator),
      findsOneWidget,
      reason: '空态必须在 RefreshIndicator 覆盖范围内',
    );

    adapter.onGet(
      '/chat/groups',
      (server) => server.reply(200, {
        'items': [groupJson(id: 'g_new', title: '刷新后的对话')],
      }),
      queryParameters: {'limit': 30, 'offset': 0},
    );
    // ⚠️ 不模拟下拉手势（假时钟下不可靠，见本文件「离线缓存」那段注释）：
    // 直接走 `RefreshIndicator.onRefresh`，与手势触发的是同一条刷新路径。
    // ⚠️ 不能 `await`：刷新链会等 Dio 的响应，而假时钟要 `pump` 才推进。
    final indicator = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    unawaited(indicator.onRefresh());
    await settleIo(tester);

    expect(find.text('刷新后的对话'), findsOneWidget);
    expect(find.text('还没有对话'), findsNothing);
  });

  testWidgets('首屏加载失败显示整页错误与重试', (tester) async {
    adapter.onGet(
      '/chat/groups',
      (server) => server.reply(500, {'error': 'boom'}),
      queryParameters: {'limit': 30, 'offset': 0},
    );
    await pumpPage(tester);

    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('返回不足一页时显示「没有更多了」', (tester) async {
    // 1 条 < pageSize 30 → 到底。
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester);

    // 底部 footer 需要滚到可见区域才被构建（ListView.builder 惰性）。
    expect(find.text('没有更多了'), findsOneWidget);
  });

  testWidgets('offset 分页：滚到底加载下一页', (tester) async {
    mockPage(
      offset: 0,
      items: List.generate(30, (i) => groupJson(id: 'g$i', title: '对话 $i')),
    );
    await pumpPage(tester);

    // 第二页。
    mockPage(
      offset: 30,
      items: [groupJson(id: 'g100', title: '第二页的对话')],
    );

    // 滚到底触发 _onScroll 预加载。
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await settleIo(tester);
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await settleIo(tester);

    expect(find.text('第二页的对话'), findsOneWidget);
  });

  testWidgets('新建对话：不弹输入框，直接用默认占位标题建并进入该对话', (tester) async {
    final titles = <String>[];
    final opened = <ChatGroup>[];
    mockPage(
      offset: 0,
      items: [groupJson(id: 'g1', title: '已有的')],
    );
    await pumpPage(
      tester,
      onOpenGroup: opened.add,
      onCreateGroup: (title) async {
        titles.add(title);
        return ChatGroup.fromJson(createdJson(id: 'g_new', title: title));
      },
    );

    await tester.tap(find.byKey(const ValueKey('group-list-create-fab')));
    await tester.pumpAndSettle();

    // 不再有「输入标题」对话框：点了就建。
    expect(
      find.byKey(const ValueKey('group-create-dialog')),
      findsNothing,
      reason: '建对话的真实意图是「开个干净上下文继续聊」，不该先逼用户起名字',
    );
    expect(titles, [defaultGroupTitle]);
    expect(titles.single, '新对话');
    // 建完直接进入该对话——建完还停在列表页会让用户多一步。
    expect(opened, hasLength(1));
    expect(opened.single.id, 'g_new');
  });

  testWidgets('新建对话：成功后把新对话插到列表最前', (tester) async {
    mockPage(
      offset: 0,
      items: [groupJson(id: 'g1', title: '已有的')],
    );
    await pumpPage(
      tester,
      onCreateGroup: (title) async =>
          ChatGroup.fromJson(createdJson(id: 'g_new', title: title)),
    );

    await tester.tap(find.byKey(const ValueKey('group-list-create-fab')));
    await tester.pumpAndSettle();

    // 列表里能看到新项（不必等下拉刷新）。
    expect(find.text(defaultGroupTitle), findsOneWidget);
  });

  testWidgets('新建对话：往返期间禁用入口（连点不会建出两个）', (tester) async {
    var called = 0;
    final pending = Completer<ChatGroup>();
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(
      tester,
      onCreateGroup: (title) {
        called++;
        return pending.future;
      },
    );

    await tester.tap(find.byKey(const ValueKey('group-list-create-fab')));
    await tester.pump();

    // 入口现在是 FAB（不是 AppBar 的 IconButton）：两者都能表达「往返期间禁用」。
    FloatingActionButton entry() => tester.widget<FloatingActionButton>(
      find.byKey(const ValueKey('group-list-create-fab')),
    );
    expect(entry().onPressed, isNull, reason: '请求还在飞时再点一次会建出两个对话');

    pending.complete(ChatGroup.fromJson(createdJson()));
    await tester.pumpAndSettle();
    expect(called, 1);
    expect(entry().onPressed, isNotNull);
  });

  testWidgets('新建对话：失败时提示且不进入对话', (tester) async {
    final opened = <ChatGroup>[];
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(
      tester,
      onOpenGroup: opened.add,
      onCreateGroup: (title) async => throw const NetworkError('网络请求失败'),
    );

    await tester.tap(find.byKey(const ValueKey('group-list-create-fab')));
    await tester.pumpAndSettle();

    expect(find.textContaining('创建失败'), findsOneWidget);
    expect(opened, isEmpty, reason: '没建成就跳走会让用户以为成功了，然后看到一个不存在的对话');
  });

  testWidgets('新建入口载体：createInFab=false 时在 AppBar（桌面端）', (tester) async {
    // ## 为什么需要这条
    //
    // 载体由 `createInFab` 声明（而不是读 `Theme.platform`）：`flutter test`
    // 的 `defaultTargetPlatform` 恒为 android，桌面端 router 的用例读平台会
    // 跑错分支且**断言不会红**（的假绿）。故这里反向钉住桌面载体。
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(
      tester,
      theme: SpbTheme.lightFor(TargetPlatform.linux),
      onCreateGroup: (_) async => ChatGroup.fromJson(createdJson()),
      createInFab: false,
    );

    expect(find.byKey(const ValueKey('group-list-create')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('group-list-create-fab')),
      findsNothing,
      reason: '桌面端同一动作不该有两个入口（AppBar ＋ 与 FAB 重复）',
    );
  });

  testWidgets('未注入 onCreateGroup 时不展示新建入口', (tester) async {
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester);

    expect(
      find.byKey(const ValueKey('group-list-create-fab')),
      findsNothing,
      reason: '入口存在但点了没反应，比没有入口更糟（同 onSearch / onOpenWorks 约定）',
    );
  });

  testWidgets('习惯入口：注入了才展示，点击调回调', (tester) async {
    var opened = 0;
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester, onOpenHabits: () => opened++);

    await tester.tap(find.byKey(const ValueKey('group-list-habits')));
    await tester.pump();

    expect(opened, 1);
  });

  testWidgets('未注入 onOpenHabits 时不展示习惯入口（只读装配不炸）', (tester) async {
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester);

    expect(find.byKey(const ValueKey('group-list-habits')), findsNothing);
  });

  testWidgets('孪生入口：注入了才展示，点击调回调', (tester) async {
    var opened = 0;
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester, onOpenTwin: () => opened++);

    await tester.tap(find.byKey(const ValueKey('group-list-twin')));
    await tester.pump();

    expect(opened, 1);
  });

  testWidgets('未注入 onOpenTwin 时不展示孪生入口（只读装配不炸）', (tester) async {
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester);

    expect(find.byKey(const ValueKey('group-list-twin')), findsNothing);
  });

  testWidgets('设置入口：注入了才展示，点击调回调', (tester) async {
    var opened = 0;
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester, onOpenSettings: () => opened++);

    await tester.tap(find.byKey(const ValueKey('group-list-settings')));
    await tester.pump();

    expect(opened, 1);
  });

  testWidgets('未注入 onOpenSettings 时不展示设置入口（只读装配不炸）', (tester) async {
    mockPage(offset: 0, items: [groupJson(id: 'g1')]);
    await pumpPage(tester);

    expect(
      find.byKey(const ValueKey('group-list-settings')),
      findsNothing,
      reason: '入口存在但点了没反应，比没有入口更糟（同 onSearch / onOpenWorks 约定）',
    );
  });

  testWidgets('offset 分页去重：重复返回同一 id 不产生重复项', (tester) async {
    // offset 分页在列表变动时会重复返回同一项。若不去重，
    // Flutter 会因重复 Key 抛异常（或渲染出两个条目）。
    mockPage(
      offset: 0,
      items: List.generate(30, (i) => groupJson(id: 'g$i', title: '对话 $i')),
    );
    await pumpPage(tester);

    // 第二页把 g0 又返回了一次（模拟窗口移动）。
    mockPage(
      offset: 30,
      items: [
        groupJson(id: 'g0', title: '对话 0'),
        groupJson(id: 'g_new', title: '真正的新对话'),
      ],
    );

    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await settleIo(tester);

    // 不崩溃，且新项出现、g0 仍只有一个。
    expect(find.text('真正的新对话'), findsOneWidget);
  });

  group('group_updated 实时增量更新', () {
    /// 造一条 group 变更通知。
    GroupUpdate update(
      GroupUpdateOp op, {
      String groupId = 'g1',
      String? title,
      String? status,
    }) => GroupUpdate(
      op: op,
      groupId: groupId,
      title: title,
      status: status,
      at: DateTime(2024, 3, 5, 8, 30),
    );

    testWidgets('op: created → 列表新增一项（用服务端权威行）', (tester) async {
      // created 的快照刻意最小化（只有 id/title/status，没有时间戳与
      // active_session），故页面要读回权威行。
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '已有的')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      // 新建的那个 group 的权威行。
      adapter.onGet(
        '/chat/groups/g_new',
        (server) => server.reply(200, groupJson(id: 'g_new', title: '别处建的对话')),
      );

      await pumpPage(tester, groupUpdates: stream.stream);
      expect(find.text('别处建的对话'), findsNothing);

      stream.add(update(GroupUpdateOp.created, groupId: 'g_new'));
      await settleIo(tester);

      expect(
        find.text('别处建的对话'),
        findsOneWidget,
        reason: 'A 端建组，B 端列表必须实时出现（服务端广播 group_updated 的存在理由）',
      );
    });

    testWidgets('op: created 重复推送不重复插入', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '已有的')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      adapter.onGet(
        '/chat/groups/g_new',
        (server) => server.reply(200, groupJson(id: 'g_new', title: '新来的')),
      );

      await pumpPage(tester, groupUpdates: stream.stream);

      stream.add(update(GroupUpdateOp.created, groupId: 'g_new'));
      await settleIo(tester);
      stream.add(update(GroupUpdateOp.created, groupId: 'g_new'));
      await settleIo(tester);

      // 重复 Key 会让 Flutter 直接抛异常，故「不崩溃 + 只有一个」都要断言。
      expect(find.text('新来的'), findsOneWidget);
    });

    testWidgets('op: deleted → 从列表移除', (tester) async {
      mockPage(
        offset: 0,
        items: [
          groupJson(id: 'g1', title: '要删的'),
          groupJson(id: 'g2', title: '保留的'),
        ],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(tester, groupUpdates: stream.stream);
      expect(find.text('要删的'), findsOneWidget);

      stream.add(update(GroupUpdateOp.deleted));
      await settleIo(tester);

      expect(find.text('要删的'), findsNothing);
      expect(find.text('保留的'), findsOneWidget, reason: '只移除被删的那一项');
    });

    testWidgets('op: title → 标题就地更新', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '旧标题')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(tester, groupUpdates: stream.stream);

      stream.add(update(GroupUpdateOp.title, title: '新标题'));
      await settleIo(tester);

      expect(find.text('新标题'), findsOneWidget);
      expect(find.text('旧标题'), findsNothing);
    });

    testWidgets('op: title 不带标题时不动（不把名字清空）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '原标题')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(tester, groupUpdates: stream.stream);

      // 异常载荷：op=title 却没带 title。
      stream.add(update(GroupUpdateOp.title));
      await settleIo(tester);

      expect(find.text('原标题'), findsOneWidget);
    });

    testWidgets('op: archived → 显示归档标记且条目留在原位', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '活跃的')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(tester, groupUpdates: stream.stream);
      expect(find.text('已归档'), findsNothing);

      stream.add(update(GroupUpdateOp.archived, status: 'archived'));
      await settleIo(tester);

      expect(find.text('已归档'), findsOneWidget);
      expect(find.text('活跃的'), findsOneWidget, reason: '本页是单列表 + 归档角标，不移出列表');
    });

    testWidgets('op: active → 归档标记消失', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '恢复的', status: 'archived')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(tester, groupUpdates: stream.stream);
      expect(find.text('已归档'), findsOneWidget);

      stream.add(update(GroupUpdateOp.active, status: 'active'));
      await settleIo(tester);

      expect(find.text('已归档'), findsNothing);
    });

    testWidgets('op: metadata → 不触发列表变化（本页不渲染 metadata）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '不动我')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(tester, groupUpdates: stream.stream);

      stream.add(update(GroupUpdateOp.metadata));
      await settleIo(tester);

      expect(find.text('不动我'), findsOneWidget);
    });

    testWidgets('变更的 group 不在已加载页时忽略（不凭空插入）', (tester) async {
      // 改名/归档不是「新出现」的语义。凭空插入会让用户看到一个
      // 从未加载过的条目——下次翻页拉到它时又会重复。
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '已加载的')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(tester, groupUpdates: stream.stream);

      stream.add(
        update(GroupUpdateOp.title, groupId: 'g_unknown', title: '没加载过'),
      );
      await settleIo(tester);

      expect(find.text('没加载过'), findsNothing);
      expect(find.text('已加载的'), findsOneWidget);
    });

    testWidgets('未注入 groupUpdates 时不崩溃（保持纯拉取用法）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '只读')],
      );
      await pumpPage(tester);

      expect(find.text('只读'), findsOneWidget);
    });
  });

  // ── 对话列表缓存回落（issue #26 切片 A）──────────────────────────────
  //
  // 本组的核心命题：**断网冷启动时列表不再是白屏**。反向验证（去掉回落分支）
  // 会让「网络失败时回落缓存」这条失败，而其余用例不受影响。
  group('缓存回落（issue #26）', () {
    testWidgets('网络失败时回落缓存并展示（不显示错误页）', (tester) async {
      // 1) 先在**在线**状态下拉一次，把结果写进缓存。
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '缓存里的对话')],
      );
      await pumpPage(tester, cache: fakeCache, userId: 'usr_1');
      expect(find.text('缓存里的对话'), findsOneWidget);
      expect(fakeCache.saved, hasLength(1), reason: '网络成功后必须写缓存');

      // 2) 断网：同样的页面重新挂载（新 tester 树）。
      await tester.pumpWidget(const SizedBox()); // 卸载，让新页面重新 initState
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(500, {'error': 'offline'}),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await pumpPage(tester, cache: fakeCache, userId: 'usr_1');

      // 关键断言：内容来自缓存，**不是**整页错误。
      expect(find.text('缓存里的对话'), findsOneWidget);
      expect(
        find.byType(ErrorState),
        findsNothing,
        reason: '回落成功不得渲染错误页（那会盖掉缓存内容）',
      );
      expect(
        find.byKey(const ValueKey('group-list-cache-notice')),
        findsOneWidget,
      );
      expect(find.textContaining('离线数据'), findsOneWidget);
    });

    testWidgets('回落时不显示重试按钮以外的错误态（无整页错误）', (tester) async {
      await fakeCache.save('usr_1', [
        ChatGroup.fromJson(groupJson(id: 'g_cached', title: '仅缓存有')),
      ]);
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(500, {'error': 'offline'}),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await pumpPage(tester, cache: fakeCache, userId: 'usr_1');

      expect(find.text('仅缓存有'), findsOneWidget);
      expect(find.byType(ErrorState), findsNothing);
      // 提示条里有「重试」按钮（下拉刷新也能重试）。
      expect(find.text('重试'), findsOneWidget);
    });

    testWidgets('缓存为空时仍然显示错误页（回落无内容可用）', (tester) async {
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(500, {'error': 'offline'}),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await pumpPage(tester, cache: fakeCache, userId: 'usr_1');

      expect(find.byType(ErrorState), findsOneWidget);
      expect(
        find.byKey(const ValueKey('group-list-cache-notice')),
        findsNothing,
      );
    });

    testWidgets('不注入 cache 时行为完全不变（纯拉取）', (tester) async {
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(500, {'error': 'boom'}),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await pumpPage(tester); // 不传 cache / userId

      expect(find.byType(ErrorState), findsOneWidget);
      expect(
        find.byKey(const ValueKey('group-list-cache-notice')),
        findsNothing,
      );
    });

    testWidgets('只给 cache 不给 userId 时不启用缓存（静默降级）', (tester) async {
      // userId 是缓存行的归属键；缺它无法定位行，故不启用（不报错）。
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(500, {'error': 'boom'}),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await pumpPage(tester, cache: fakeCache); // userId 为 null

      expect(find.byType(ErrorState), findsOneWidget);
      expect(fakeCache.loadedUserIds, isEmpty, reason: '无 userId 不该查缓存');
    });

    testWidgets('网络成功后清除离线提示（提示条不永久残留）', (tester) async {
      await fakeCache.save('usr_1', [
        ChatGroup.fromJson(groupJson(id: 'g_old', title: '旧缓存')),
      ]);
      // 先失败 → 回落。
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(500, {'error': 'offline'}),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await pumpPage(tester, cache: fakeCache, userId: 'usr_1');
      expect(
        find.byKey(const ValueKey('group-list-cache-notice')),
        findsOneWidget,
      );

      // 再点提示条里的「重试」，这次网络成功。
      //
      // ⚠️ 不用 `tester.drag` 触发 RefreshIndicator：那需要走完一整套下拉手势
      // 动画，在 `testWidgets` 的假时钟下不可靠（实测 drag 后列表未刷新）。
      // 提示条里的「重试」按钮是**同一条** `_refresh` 路径，且点击是确定性的。
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(200, {
          'items': [groupJson(id: 'g_new', title: '网络新数据')],
        }),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await tester.tap(find.text('重试'));
      await settleIo(tester);

      expect(find.text('网络新数据'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('group-list-cache-notice')),
        findsNothing,
        reason: '网络成功必须清掉离线提示，否则永久残留',
      );
    });

    testWidgets('写入缓存的是累积后的完整列表（整表替换语义）', (tester) async {
      // 若只把新页写进缓存，第二页会把第一页删掉（save 是先删后插）。
      mockPage(
        offset: 0,
        items: List.generate(30, (i) => groupJson(id: 'g$i', title: '对话 $i')),
      );
      await pumpPage(tester, cache: fakeCache, userId: 'usr_1', pageSize: 30);

      mockPage(
        offset: 30,
        items: [groupJson(id: 'g100', title: '第二页')],
      );
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await settleIo(tester);
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await settleIo(tester);

      expect(
        fakeCache.saved.last,
        hasLength(31),
        reason: '缓存必须是累积的 31 条，而不是只有第二页的 1 条',
      );
    });
  });

  // ── 本地变更后写缓存（issue #28）─────────────────────────────────────
  //
  // 切片 A 只在**网络成功**路径写缓存，于是「新建 / 改名 / 删除后立刻断网重启」
  // 会看到变更前的旧列表——比没有缓存更容易误导（用户以为对话丢了 / 没删掉）。
  //
  // 本组的每条用例都能被反向验证抓住：去掉 `_saveCache()` 调用即失败。
  group('本地变更写缓存（issue #28）', () {
    /// 取最后一次写入的缓存内容（无写入时为 null）。
    List<ChatGroup>? lastSaved() =>
        fakeCache.saved.isEmpty ? null : fakeCache.saved.last;

    testWidgets('新建对话后写缓存（断网重启能看到它）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '已有的')],
      );
      await pumpPage(
        tester,
        cache: fakeCache,
        userId: 'usr_1',
        onCreateGroup: (title) async =>
            ChatGroup.fromJson(createdJson(id: 'g_new', title: title)),
      );
      // 初始加载已写一次（只有 g1）。
      expect(lastSaved(), hasLength(1));

      await tester.tap(find.byKey(const ValueKey('group-list-create-fab')));
      await tester.pumpAndSettle();

      expect(
        lastSaved()?.map((g) => g.id),
        containsAll(<String>['g1', 'g_new']),
        reason: '新建后缓存必须包含新对话，否则断网重启它就不见了',
      );
    });

    testWidgets('SSE op=created 后写缓存（别处建的对话也落缓存）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '已有的')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);
      adapter.onGet(
        '/chat/groups/g_new',
        (server) => server.reply(200, groupJson(id: 'g_new', title: '别处建的')),
      );

      await pumpPage(
        tester,
        groupUpdates: stream.stream,
        cache: fakeCache,
        userId: 'usr_1',
      );
      expect(lastSaved(), hasLength(1));

      stream.add(
        GroupUpdate(
          op: GroupUpdateOp.created,
          groupId: 'g_new',
          title: '别处建的',
          at: DateTime(2024, 3, 5, 8, 30),
        ),
      );
      await settleIo(tester);

      expect(
        lastSaved()?.map((g) => g.id),
        containsAll(<String>['g1', 'g_new']),
        reason: 'SSE 建的对话也要落缓存——它同样不经过网络成功路径',
      );
    });

    testWidgets('SSE op=deleted 后写缓存（删掉的不能留在缓存里）', (tester) async {
      mockPage(
        offset: 0,
        items: [
          groupJson(id: 'g1', title: '要删的'),
          groupJson(id: 'g2', title: '保留的'),
        ],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(
        tester,
        groupUpdates: stream.stream,
        cache: fakeCache,
        userId: 'usr_1',
      );

      stream.add(
        GroupUpdate(
          op: GroupUpdateOp.deleted,
          groupId: 'g1',
          at: DateTime(2024, 3, 5, 8, 30),
        ),
      );
      await settleIo(tester);

      expect(lastSaved()?.map((g) => g.id), [
        'g2',
      ], reason: '删除后缓存里不能再有它，否则断网重启会看到一个点进去 404 的条目');
    });

    testWidgets('SSE op=title 后写缓存（改名后断网重启看到新标题）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '旧标题')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      await pumpPage(
        tester,
        groupUpdates: stream.stream,
        cache: fakeCache,
        userId: 'usr_1',
      );

      stream.add(
        GroupUpdate(
          op: GroupUpdateOp.title,
          groupId: 'g1',
          title: '新标题',
          at: DateTime(2024, 3, 5, 8, 30),
        ),
      );
      await settleIo(tester);

      expect(lastSaved()?.single.title, '新标题');
    });

    testWidgets('管理动作（改名）后写缓存', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '旧名字')],
      );
      await pumpPage(
        tester,
        cache: fakeCache,
        userId: 'usr_1',
        onGroupAction: (group, action) async => GroupActionApplied(
          group: ChatGroup.fromJson(groupJson(id: 'g1', title: '改过的名字')),
        ),
      );

      await tester.longPress(find.text('旧名字'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('group-rename-field')),
        '改过的名字',
      );
      await tester.tap(find.byKey(const ValueKey('group-rename-confirm')));
      await tester.pumpAndSettle();

      expect(lastSaved()?.single.title, '改过的名字');
    });

    testWidgets('管理动作（删除）后写缓存', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '要删的')],
      );
      await pumpPage(
        tester,
        cache: fakeCache,
        userId: 'usr_1',
        // 删除成功 = group 为 null（见 GroupActionApplied 文档）。
        onGroupAction: (group, action) async => const GroupActionApplied(),
      );
      expect(lastSaved(), hasLength(1));

      await tester.longPress(find.text('要删的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();

      expect(lastSaved(), isEmpty, reason: '删掉最后一个对话后缓存必须清空，否则断网重启它还在');
    });

    testWidgets('未注入 cache 时本地变更不报错（纯拉取用法）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '只读')],
      );
      final stream = StreamController<GroupUpdate>.broadcast();
      addTearDown(stream.close);

      // 不传 cache / userId：变更路径上的 _saveCache 应静默 return。
      await pumpPage(tester, groupUpdates: stream.stream);

      stream.add(
        GroupUpdate(
          op: GroupUpdateOp.deleted,
          groupId: 'g1',
          at: DateTime(2024, 3, 5, 8, 30),
        ),
      );
      await settleIo(tester);

      expect(tester.takeException(), isNull);
    });
  });

  // ==================== 信息卡（goal / 进度 / agent / 文件条） ====================

  group('信息卡渲染', () {
    testWidgets('同卡展示待确认、异常原因和任务名，点击仍进入所属对话', (tester) async {
      final group = groupWithGoalJson(id: 'g1');
      final goal = group['current_goal'] as Map<String, dynamic>;
      goal['tasks'] = [
        {
          'id': 'row5',
          'task_id': 'TASK-005',
          'title': '发布客户端',
          'status': 'in_progress',
        },
        {
          'task_id': 'TASK-003',
          'title': '构建检查',
          'status': 'error_stopped',
          'error_reason': '测试未通过',
        },
      ];
      (goal['progress'] as Map<String, dynamic>)['error_stopped'] = 1;
      mockPage(
        offset: 0,
        items: [
          group,
          groupJson(id: 'g2'),
        ],
      );
      final summary = PendingConfirmationSummary.fromItems([
        ChatConfirmation.fromJson({
          'id': 'c1',
          'group_id': 'g1',
          'status': 'pending',
        }),
      ], limit: 1);
      String? opened;
      await pumpPage(
        tester,
        pendingConfirmations: summary,
        onOpenGroup: (group) => opened = group.id,
      );
      expect(find.text('待你确认 · 至少 1 项'), findsOneWidget);
      expect(find.text('1 项任务失败 · 构建检查：测试未通过'), findsOneWidget);
      expect(find.text('4/7 步 · 发布客户端'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('待你确认 · 至少 1 项')).dy,
        lessThan(tester.getTopLeft(find.text('把 500 报错定位并修掉')).dy),
      );
      await tester.tap(find.text('待你确认 · 至少 1 项'));
      expect(opened, 'g1');
      await pumpPage(
        tester,
        pendingConfirmations: PendingConfirmationSummary.fromItems(
          [],
          limit: 50,
        ),
      );
      expect(find.textContaining('待你确认'), findsNothing);
    });

    testWidgets('确认查询失败给重试入口，不显示零项待确认', (tester) async {
      mockPage(offset: 0, items: [groupJson(id: 'g1')]);
      var retries = 0;
      await pumpPage(
        tester,
        pendingConfirmationsUnavailable: true,
        onRefreshConfirmations: () => retries++,
      );
      expect(find.text('待确认信息暂不可用'), findsOneWidget);
      expect(find.textContaining('待你确认'), findsNothing);
      await tester.tap(find.text('重试'));
      expect(retries, 1);
    });

    for (final dark in [false, true]) {
      for (final layout in [
        (const Size(320, 812), 2.0),
        (const Size(375, 812), 1.0),
        (const Size(812, 375), 1.0),
        (const Size(1280, 800), 2.0),
      ]) {
        testWidgets('待处理卡片布局 ${layout.$1} 字号 ${layout.$2} 深色 $dark', (
          tester,
        ) async {
          tester.view.physicalSize = layout.$1;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final group = groupWithGoalJson(id: 'g1', title: '发布桌面客户端');
          final goal = group['current_goal'] as Map<String, dynamic>;
          goal['tasks'] = [
            {
              'task_id': 'TASK-005',
              'title': '验证安装包并检查签名与兼容性',
              'status': 'in_progress',
            },
            {
              'task_id': 'TASK-003',
              'title': '构建安装包',
              'status': 'error_stopped',
              'error_reason': '等待修复构建环境缺少的依赖后继续验证',
            },
          ];
          (goal['progress'] as Map<String, dynamic>)['error_stopped'] = 1;
          mockPage(offset: 0, items: [group]);
          final semantics = tester.ensureSemantics();
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: dark
                    ? SpbTheme.darkFor(TargetPlatform.android)
                    : SpbTheme.lightFor(TargetPlatform.android),
                home: MediaQuery(
                  data: MediaQueryData(
                    textScaler: TextScaler.linear(layout.$2),
                    disableAnimations: true,
                  ),
                  child: GroupListPage(
                    api: api,
                    onOpenGroup: (_) {},
                    onGroupAction: (_, _) async => const GroupActionApplied(),
                    onOpenConfirmations: () {},
                    pendingConfirmationCount: 50,
                    pendingConfirmations: PendingConfirmationSummary.fromItems([
                      for (var i = 0; i < 50; i++)
                        ChatConfirmation.fromJson({
                          'id': 'c$i',
                          'group_id': 'g1',
                          'status': 'pending',
                        }),
                    ], limit: 50),
                  ),
                ),
              ),
            );
            await settleIo(tester);
            expect(tester.takeException(), isNull);
            expect(find.text('待你确认 · 至少 50 项'), findsOneWidget);
            expect(tester.getSize(find.text('发布桌面客户端')).width, greaterThan(40));
            final menuButton = find.byTooltip('对话操作');
            expect(tester.getSize(menuButton).width, greaterThanOrEqualTo(48));
            expect(tester.getSize(menuButton).height, greaterThanOrEqualTo(48));
            expect(
              tester.getRect(menuButton).right,
              lessThanOrEqualTo(
                tester.getRect(find.byKey(const ValueKey('g1'))).right,
              ),
            );
            expect(find.bySemanticsLabel(RegExp('.*待你确认.*')), findsWidgets);
            expect(
              tester.getRect(find.text('50+')).right,
              lessThanOrEqualTo(layout.$1.width),
            );
            expect(
              tester.getSize(find.byKey(const ValueKey('g1'))).height,
              greaterThan(48),
            );
          } finally {
            semantics.dispose();
          }
        });
      }
    }

    testWidgets('带 goal 快照：显示目标文本 + 进度条 + 当前任务', (tester) async {
      mockPage(offset: 0, items: [groupWithGoalJson(id: 'g1')]);
      await pumpPage(tester);

      expect(find.text('把 500 报错定位并修掉'), findsOneWidget);
      expect(find.text('4/7 步 · TASK-005'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('旧列 goal 兑底：无 current_goal 时显示旧列文本', (tester) async {
      // 迁移 0022 后旧列不再被写入，但存量 group 可能只有旧列。
      mockPage(
        offset: 0,
        items: [
          groupJson(id: 'g1', extra: {'goal': '旧列目标'}),
        ],
      );
      await pumpPage(tester);

      expect(find.text('旧列目标'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('无 goal：不渲染目标行与进度条（缺数据即不渲染）', (tester) async {
      mockPage(offset: 0, items: [groupJson(id: 'g1')]);
      await pumpPage(tester);

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('0/0 步'), findsNothing);
    });

    testWidgets('total=0 的 progress 不画进度条（避免 0/0）', (tester) async {
      mockPage(
        offset: 0,
        items: [
          groupJson(
            id: 'g1',
            extra: {
              'current_goal': {
                'goal': {
                  'id': 'goal_1',
                  'group_id': 'g1',
                  'goal_text': '有 goal 无任务',
                  'status': 'active',
                  'created_at': '2024-03-05T08:00:00Z',
                  'updated_at': '2024-03-05T08:00:00Z',
                },
                'tasks': <Map<String, dynamic>>[],
                'progress': null,
              },
            },
          ),
        ],
      );
      await pumpPage(tester);

      expect(find.text('有 goal 无任务'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('绑定 agent：未注入名称映射时回退显示 agent_id', (tester) async {
      mockPage(
        offset: 0,
        items: [
          groupJson(
            id: 'g1',
            extra: {
              'active_session': {
                'agent_id': 'claude',
                'session_id': 'sess_1',
                'joined_at': '2024-03-05T08:00:00Z',
              },
            },
          ),
        ],
      );
      await pumpPage(tester);

      expect(find.text('claude'), findsOneWidget);
      expect(find.byIcon(Icons.smart_toy_outlined), findsOneWidget);
    });

    testWidgets('注入名称映射：元信息行显示 agent 名称而不是 id', (tester) async {
      mockPage(
        offset: 0,
        items: [
          groupJson(
            id: 'g1',
            extra: {
              'active_session': {'agent_id': 'claude', 'session_id': 'sess_1'},
            },
          ),
        ],
      );
      await pumpPage(
        tester,
        // claude → 小助手；其余 id 查不到（模拟 `/api/agents` 只返回 active，
        // 已归档 agent 不在表里）。
        agentNameOf: (id) => id == 'claude' ? '小助手' : null,
      );

      expect(find.text('小助手'), findsOneWidget);
      // 内部标识不该再出现在卡片上（服务端列表只给 id，名称由装配层映射）。
      expect(find.text('claude'), findsNothing);
    });

    testWidgets('名称缺失（空串/查不到）时回退 id，不渲染空白', (tester) async {
      mockPage(
        offset: 0,
        items: [
          groupJson(
            id: 'g1',
            extra: {
              'active_session': {'agent_id': 'ghost_agent'},
            },
          ),
        ],
      );
      await pumpPage(tester, agentNameOf: (_) => '');

      // 空白名称会让「绑定了 agent」看起来像没绑定，故必须回退 id。
      expect(find.text('ghost_agent'), findsOneWidget);
      expect(find.byIcon(Icons.smart_toy_outlined), findsOneWidget);
    });

    testWidgets('未绑定 agent：不渲染元信息行的 agent 段', (tester) async {
      mockPage(offset: 0, items: [groupJson(id: 'g1')]);
      await pumpPage(tester);

      expect(find.byIcon(Icons.smart_toy_outlined), findsNothing);
    });

    testWidgets('注入统计快照：显示文件条（数量 + 体积 + 同步时间）', (tester) async {
      mockPage(offset: 0, items: [groupJson(id: 'g1')]);
      await pumpPage(
        tester,
        fileSummary: {
          'g1': const GroupFileSummary(
            fileCount: 18,
            totalBytes: 3 * 1024 * 1024,
            lastSyncedAt: null,
          ),
        },
      );

      expect(find.text('18 个文件 · 3.0 MB'), findsOneWidget);
      expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
    });

    testWidgets('文件条带同步时间', (tester) async {
      mockPage(offset: 0, items: [groupJson(id: 'g1')]);
      await pumpPage(
        tester,
        fileSummary: {
          'g1': GroupFileSummary(
            fileCount: 2,
            totalBytes: 300,
            lastSyncedAt: DateTime.now().subtract(const Duration(days: 3)),
          ),
        },
      );

      expect(find.textContaining('2 个文件 · 300 B · 3 天前同步'), findsOneWidget);
    });

    testWidgets('未注入统计（或查不到该 group）：不渲染文件条', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '没文件的')],
      );
      await pumpPage(tester, fileSummary: const {});

      expect(find.byIcon(Icons.folder_outlined), findsNothing);
      expect(find.text('没文件的'), findsOneWidget);
    });

    testWidgets('统计在途（null）：不渲染文件条且不崩溃', (tester) async {
      // provider 未加载完时装配层传 groupFileSummary: null。
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '在途的')],
      );
      await pumpPage(tester); // 未注入 fileSummary

      expect(find.byIcon(Icons.folder_outlined), findsNothing);
      expect(find.text('在途的'), findsOneWidget);
    });
  });

  // ==================== 归档结项快照入口 ====================

  group('归档结项快照入口', () {
    /// 带快照的归档 group（Go `groupRowToDict` + `archive_snapshot`）。
    Map<String, dynamic> archivedWithSnapshot({
      String snapshotStatus = 'ready',
      bool downloadAvailable = true,
      String siteStatus = 'ready',
      String? environment = 'staging',
      String? accessUrl = '/_staging/ufs_sites/g-g1/',
      bool withMarkdown = true,
      bool withHtml = true,
    }) => {
      ...groupJson(id: 'g1', title: '写小说', status: 'archived'),
      'archive_snapshot': {
        'id': 'snap_1',
        'version': 2,
        'status': snapshotStatus,
        'archive_reason': 'explicit',
        'summary': '做完了前三章',
        'created_at': '2024-03-05T08:09:00Z',
        'download_available': downloadAvailable,
        'site': {
          'status': siteStatus,
          if (environment != null) 'environment': environment,
          'slug': accessUrl == null ? null : 'g-g1',
          'access_url': accessUrl,
        },
        if (withMarkdown || withHtml)
          'links': {
            if (withMarkdown)
              'markdown': '/chat/groups/g1/archive-snapshots/snap_1/markdown',
            if (withHtml)
              'html': '/chat/groups/g1/archive-snapshots/snap_1/html',
          },
      },
    };

    testWidgets('已归档 + 快照 ready：显示「结项记录」徽标', (tester) async {
      mockPage(offset: 0, items: [archivedWithSnapshot()]);
      await pumpPage(tester);

      expect(find.text('结项记录'), findsOneWidget);
      expect(find.text('已归档'), findsOneWidget);
    });

    testWidgets('快照 pending：显示「生成中」而不是「没有结项记录」', (tester) async {
      mockPage(
        offset: 0,
        items: [
          archivedWithSnapshot(
            snapshotStatus: 'pending',
            downloadAvailable: false,
            siteStatus: 'none',
            accessUrl: null,
            withMarkdown: false,
            withHtml: false,
          ),
        ],
      );
      await pumpPage(tester);

      expect(find.text('结项记录生成中'), findsOneWidget);
      expect(find.text('结项记录'), findsNothing);
    });

    testWidgets('快照 failed：显示「生成失败」', (tester) async {
      mockPage(
        offset: 0,
        items: [
          archivedWithSnapshot(
            snapshotStatus: 'failed',
            downloadAvailable: false,
            siteStatus: 'none',
            accessUrl: null,
            withMarkdown: false,
            withHtml: false,
          ),
        ],
      );
      await pumpPage(tester);

      expect(find.text('结项记录生成失败'), findsOneWidget);
    });

    testWidgets('未归档的 group 即使带快照也不显示徽标', (tester) async {
      // 服务端对非归档 group 不给 archive_snapshot，但客户端不该依赖这一点：
      // 取消归档后快照行还在（历史保留），此时不应显示结项入口。
      mockPage(
        offset: 0,
        items: [
          {...archivedWithSnapshot(), 'status': 'active'},
        ],
      );
      await pumpPage(tester);

      expect(find.text('结项记录'), findsNothing);
      expect(find.text('结项记录生成中'), findsNothing);
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
      testWidgets('$platform 站点可打开时徽标可点（常显，不依赖 hover）', (tester) async {
        ArchiveSnapshot? opened;
        mockPage(offset: 0, items: [archivedWithSnapshot()]);
        await pumpPage(
          tester,
          theme: SpbTheme.lightFor(platform),
          onOpenSnapshotSite: (snapshot) async {
            opened = snapshot;
            return true;
          },
        );

        // 触屏没有 hover：入口必须常显可见。
        expect(find.byIcon(Icons.open_in_new_outlined), findsOneWidget);
        await tester.tap(find.byIcon(Icons.open_in_new_outlined));
        await tester.pump();

        expect(opened?.id, 'snap_1');
        expect(opened?.site.accessUrl, '/_staging/ufs_sites/g-g1/');
      });
    }

    testWidgets('站点不可用时徽标是纯展示（没有 open_in_new_outlined）', (tester) async {
      mockPage(offset: 0, items: [archivedWithSnapshot(siteStatus: 'pending')]);
      await pumpPage(tester, onOpenSnapshotSite: (snapshot) async => true);

      expect(find.text('结项记录'), findsOneWidget);
      expect(find.byIcon(Icons.open_in_new_outlined), findsNothing);
    });

    testWidgets('未注入 onOpenSnapshotSite 时不渲染入口', (tester) async {
      mockPage(offset: 0, items: [archivedWithSnapshot()]);
      await pumpPage(tester);

      expect(find.byIcon(Icons.open_in_new_outlined), findsNothing);
    });

    testWidgets('长按菜单里有下载 / 重部署项', (tester) async {
      mockPage(offset: 0, items: [archivedWithSnapshot()]);
      await pumpPage(
        tester,
        onGroupAction: (group, action) async => const GroupActionApplied(),
      );

      await tester.longPress(find.text('写小说'));
      await tester.pumpAndSettle();

      expect(find.text('下载结项记录（Markdown）'), findsOneWidget);
      expect(find.text('下载结项记录（HTML）'), findsOneWidget);
      expect(find.text('重新部署站点'), findsOneWidget);
    });

    testWidgets('只有 markdown 时菜单里没有 HTML 项', (tester) async {
      mockPage(offset: 0, items: [archivedWithSnapshot(withHtml: false)]);
      await pumpPage(
        tester,
        onGroupAction: (group, action) async => const GroupActionApplied(),
      );

      await tester.longPress(find.text('写小说'));
      await tester.pumpAndSettle();

      expect(find.text('下载结项记录（Markdown）'), findsOneWidget);
      expect(find.text('下载结项记录（HTML）'), findsNothing);
    });

    testWidgets('公开发布先确认，取消不发请求', (tester) async {
      mockPage(offset: 0, items: [archivedWithSnapshot()]);
      final actions = <GroupAction>[];
      await pumpPage(
        tester,
        onGroupAction: (group, action) async {
          actions.add(action);
          return const GroupActionRejected('测试完成');
        },
      );
      Future<void> openPublish() async {
        await tester.longPress(find.text('写小说'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('公开发布站点'));
        await tester.pumpAndSettle();
      }

      await openPublish();
      expect(actions, isEmpty);
      expect(
        find.byKey(const ValueKey('snapshot-publish-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(actions, isEmpty);
      await openPublish();
      await tester.tap(find.byKey(const ValueKey('snapshot-publish-confirm')));
      await tester.pumpAndSettle();
      expect(actions.single, isA<PublishSnapshotSite>());
    });

    testWidgets('staging 站点显示「公开发布」；production 不显示', (tester) async {
      mockPage(offset: 0, items: [archivedWithSnapshot()]);
      await pumpPage(
        tester,
        onGroupAction: (group, action) async => const GroupActionApplied(),
      );
      await tester.longPress(find.text('写小说'));
      await tester.pumpAndSettle();
      expect(find.text('公开发布站点'), findsOneWidget);

      // URL 即使残留 staging 字样，也必须服从明确的 production 环境。
      await tester.pumpWidget(const SizedBox());
      mockPage(
        offset: 0,
        items: [
          archivedWithSnapshot(
            environment: 'production',
            accessUrl: '/_staging/ufs_sites/g-g1/',
          ),
        ],
      );
      await pumpPage(
        tester,
        onGroupAction: (group, action) async => const GroupActionApplied(),
      );
      await tester.longPress(find.text('写小说'));
      await tester.pumpAndSettle();
      expect(find.text('公开发布站点'), findsNothing);
      // 但重部署仍在（改了源想重编译是合法需求）。
      expect(find.text('重新部署站点'), findsOneWidget);
    });

    testWidgets('pending 快照没有下载项（download_available=false）', (tester) async {
      mockPage(
        offset: 0,
        items: [
          archivedWithSnapshot(
            snapshotStatus: 'pending',
            downloadAvailable: false,
            siteStatus: 'none',
            accessUrl: null,
            withMarkdown: false,
            withHtml: false,
          ),
        ],
      );
      await pumpPage(
        tester,
        onGroupAction: (group, action) async => const GroupActionApplied(),
      );
      await tester.longPress(find.text('写小说'));
      await tester.pumpAndSettle();

      expect(find.text('下载结项记录（Markdown）'), findsNothing);
      // 重部署仍可用（pending 卡住时正是它的用武之地）。
      expect(find.text('重新部署站点'), findsOneWidget);
    });
  });

  group('桌面单列与信息层级', () {
    for (final platform in [
      TargetPlatform.linux,
      TargetPlatform.windows,
      TargetPlatform.macOS,
    ]) {
      testWidgets('$platform 缩放窗口保持单列、限宽、自然行高', (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        mockPage(
          offset: 0,
          items: [
            groupWithGoalJson(id: 'g1', title: '发布版本'),
            groupJson(id: 'g2', title: '只有标题'),
            groupJson(id: 'g3', title: '第三条'),
          ],
        );
        await pumpPage(
          tester,
          theme: SpbTheme.lightFor(platform),
          onGroupAction: (_, _) async => const GroupActionApplied(),
        );
        for (final width in [640.0, 1000.0, 1440.0, 1920.0]) {
          tester.view.physicalSize = Size(width, 900);
          await tester.pumpAndSettle();
          final first = tester.getRect(find.byKey(const ValueKey('g1')));
          final second = tester.getRect(find.byKey(const ValueKey('g2')));
          expect(second.left, first.left);
          expect(second.width, first.width);
          expect(second.top, greaterThanOrEqualTo(first.bottom));
          expect(first.width, lessThanOrEqualTo(1120));
          expect(first.center.dx, closeTo(width / 2, 0.1));
          expect(second.height, lessThan(first.height), reason: '纯标题行不应被富内容撑高');
          expect(tester.takeException(), isNull);
        }
      });
    }

    for (final dark in [false, true]) {
      for (final layout in [
        (const Size(320, 900), 2.0),
        (const Size(812, 375), 1.0),
        (const Size(1280, 800), 1.0),
        (const Size(1280, 900), 2.0),
      ]) {
        testWidgets('桌面摘要 ${layout.$1} 字号 ${layout.$2} 深色 $dark', (
          tester,
        ) async {
          tester.view.physicalSize = layout.$1;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final item = groupWithGoalJson(id: 'g1', title: '发布桌面客户端与安装包');
          final goal = item['current_goal'] as Map<String, dynamic>;
          goal['tasks'] = [
            {
              'task_id': 'TASK-005',
              'title': '验证安装包与签名',
              'status': 'in_progress',
            },
            {
              'task_id': 'TASK-003',
              'title': '构建安装包',
              'status': 'error_stopped',
              'error_reason': '构建环境缺少依赖',
            },
          ];
          (goal['progress'] as Map<String, dynamic>).addAll(<String, int>{
            'error_stopped': 1,
            'blocked': 2,
          });
          item['active_session'] = {'agent_id': 'agent1', 'session_id': 's1'};
          mockPage(offset: 0, items: [item]);
          final opened = <ChatGroup>[];
          await tester.pumpWidget(
            MaterialApp(
              theme: dark
                  ? SpbTheme.darkFor(TargetPlatform.linux)
                  : SpbTheme.lightFor(TargetPlatform.linux),
              home: MediaQuery(
                data: MediaQueryData(
                  size: layout.$1,
                  textScaler: TextScaler.linear(layout.$2),
                  disableAnimations: true,
                ),
                child: GroupListPage(
                  api: api,
                  onOpenGroup: opened.add,
                  onGroupAction: (_, _) async => const GroupActionApplied(),
                  agentNameOf: (_) => '交付助手',
                  groupFileSummary: (_) =>
                      const GroupFileSummary(fileCount: 18, totalBytes: 1024),
                  pendingConfirmations: PendingConfirmationSummary.fromItems([
                    ChatConfirmation.fromJson({
                      'id': 'c1',
                      'group_id': 'g1',
                      'status': 'pending',
                    }),
                  ], limit: 1),
                ),
              ),
            ),
          );
          await settleIo(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('当前任务：验证安装包与签名'), findsOneWidget);
          expect(find.text('待确认至少 1'), findsOneWidget);
          expect(find.text('失败 1'), findsOneWidget);
          expect(find.text('阻塞 2'), findsOneWidget);
          expect(find.text('交付助手 · 4/7 步 · 已同步 18 个文件'), findsOneWidget);
          expect(find.text('进行中'), findsNothing);
          expect(find.text('把 500 报错定位并修掉'), findsNothing);
          expect(find.textContaining('构建环境缺少依赖'), findsNothing);
          expect(find.byType(LinearProgressIndicator), findsNothing);
          final button = tester.getRect(find.byTooltip('对话操作'));
          final row = tester.getRect(find.byKey(const ValueKey('g1')));
          expect(row.contains(button.topLeft), isTrue);
          expect(row.contains(button.bottomRight), isTrue);
          expect(
            tester.getSize(find.text('发布桌面客户端与安装包')).width,
            greaterThan(120),
          );
          await tester.tap(find.text('当前任务：验证安装包与签名'));
          expect(opened.single.id, 'g1');
        });
      }
    }

    testWidgets('无任务回退目标，无数据不补占位；归档与未知状态仍可识别', (tester) async {
      mockPage(
        offset: 0,
        items: [
          groupWithGoalJson(id: 'g1', currentTaskId: null, goalText: '完成验收'),
          groupJson(id: 'g2', title: '只读标题', status: 'archived'),
          groupJson(id: 'g3', title: '暂停的', status: 'paused'),
        ],
      );
      await pumpPage(tester, theme: SpbTheme.lightFor(TargetPlatform.linux));
      expect(find.text('完成验收'), findsOneWidget);
      expect(find.textContaining('当前任务：'), findsNothing);
      expect(find.text('已归档'), findsOneWidget);
      expect(find.text('paused'), findsOneWidget);
      expect(find.byTooltip('对话操作'), findsNothing);
      expect(find.textContaining('null'), findsNothing);
    });

    testWidgets('单列分页仍可滚动加载后续对话', (tester) async {
      mockPage(
        offset: 0,
        items: List.generate(30, (i) => groupJson(id: 'g$i', title: '对话 $i')),
      );
      await pumpPage(tester, theme: SpbTheme.lightFor(TargetPlatform.linux));
      mockPage(
        offset: 30,
        items: [groupJson(id: 'next', title: '下一页')],
      );
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await settleIo(tester);
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await settleIo(tester);
      expect(find.text('下一页'), findsOneWidget);
    });
  });

  /// 移动端宽屏保留多列卡片布局。
  ///
  /// ## 为什么要量矩形
  ///
  /// 「列数」不是某个 widget 的属性，而是**布局结果**。用 `find.byKey` 拿
  /// 卡片矩形量横坐标，才看得出「1 列时上下排、2 列时左右排」；只断言
  /// 「能找到 5 张卡片」在单列布局下也成立，没有任何约束力。
  group('移动端多列卡片布局', () {
    /// 固定窗口逻辑尺寸并注册复位。
    Future<void> setWindow(WidgetTester tester, double w, double h) async {
      tester.view.physicalSize = Size(w, h);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      // 入场动画（`SpbEntranceFade`，含 8px 上移）期间 `getRect` 读到的是
      // 变换后的坐标；几何断言必须在动画落定后量。
      await tester.pumpAndSettle();
    }

    List<Map<String, dynamic>> fiveGroups() => [
      groupWithGoalJson(id: 'g1', title: '富卡片对话'),
      groupJson(id: 'g2', title: '第二个'),
      groupJson(id: 'g3', title: '第三个'),
      groupJson(id: 'g4', title: '第四个'),
      groupJson(id: 'g5', title: '第五个'),
    ];

    testWidgets('移动端宽度（360）只有一列：卡片上下排、占满可用宽度', (tester) async {
      mockPage(offset: 0, items: fiveGroups());
      await pumpPage(tester);
      await setWindow(tester, 360, 900);

      final r1 = tester.getRect(find.byKey(const ValueKey('g1')));
      final r2 = tester.getRect(find.byKey(const ValueKey('g2')));

      expect(r2.left, r1.left, reason: '一列时两行左边界必须对齐');
      expect(r2.top, greaterThan(r1.bottom), reason: '一列时第二张必须在第一张下方');
      // 左右各留 12 个内边距（卡片不再贴边）。
      expect(r1.left, 12);
      expect(r1.right, closeTo(360 - 12, 0.01));
    });

    /// 单列时不套 `IntrinsicHeight`（每行只有一张，「等高」没有对象可等）。
    ///
    /// ## 为什么断言「有没有」而不是毫秒
    ///
    /// 本机无 `DISPLAY`、无真机（AGENTS.md §9），毫秒进断言就是 flaky。
    /// 而这里的成本是**结构事实**：`IntrinsicHeight` 对整个子树做一次
    /// `getIntrinsicHeight`，Flutter **不缓存**内在尺寸、逐层递归 ——
    /// 相当于让卡片里每个节点都多走一遍 layout。
    ///
    /// 「等高」只在同一行有 ≥2 张时成立。单列时每行只有它自己，撑出来的
    /// 高度就是它自己的高度，与不套逐像素相同 —— 桌面端单列路径本来就没套
    /// （`group_list_page.dart` `_buildBody` 的 `isDesktopPlatform` 分支）。
    testWidgets('单列不套 IntrinsicHeight，多列仍套', (tester) async {
      mockPage(offset: 0, items: fiveGroups());
      await pumpPage(tester);

      await setWindow(tester, 360, 900);
      // 前置：卡片确实渲染了，否则 findsNothing 会因为「什么都没渲染」而假绿。
      expect(find.byKey(const ValueKey('g1')), findsOneWidget);
      expect(
        find.byType(IntrinsicHeight),
        findsNothing,
        reason: '单列时它只是让整张卡片多走一次内在尺寸测量',
      );

      await setWindow(tester, 800, 900);
      expect(
        find.byType(IntrinsicHeight),
        findsWidgets,
        reason: '多列仍需等高，不能把它一起删掉',
      );
    });

    testWidgets('移动端宽屏（800）并排 2 列，同一视觉行等高', (tester) async {
      mockPage(offset: 0, items: fiveGroups());
      await pumpPage(tester);
      await setWindow(tester, 800, 900);

      final r1 = tester.getRect(find.byKey(const ValueKey('g1')));
      final r2 = tester.getRect(find.byKey(const ValueKey('g2')));
      final r3 = tester.getRect(find.byKey(const ValueKey('g3')));

      expect(r1.top, r2.top, reason: '两张卡片必须在同一视觉行');
      expect(r2.left, greaterThan(r1.right), reason: '第二张在第一张右侧');
      // 等高：富卡片把同一行的高度撑起来，空卡片跟随（`CrossAxisAlignment.stretch`）。
      expect(r2.height, closeTo(r1.height, 0.01), reason: '同一行必须等高');
      expect(r2.width, closeTo(r1.width, 0.01), reason: '同一行必须等宽');
      expect(r3.top, greaterThan(r1.bottom), reason: '第三张换到第二行');
    });

    testWidgets('列数跟随宽度：1000 → 3 列、1440 → 4 列、1920 仍封顶 4 列', (tester) async {
      mockPage(offset: 0, items: fiveGroups());
      await pumpPage(tester);

      for (final (width, expectedColumns) in <(double, int)>[
        (1000, 3),
        (1440, 4),
        (1920, 4),
      ]) {
        await setWindow(tester, width, 900);
        final firstRowTops = <double>[];
        for (var i = 1; i <= expectedColumns; i++) {
          firstRowTops.add(tester.getRect(find.byKey(ValueKey('g$i'))).top);
        }
        expect(
          firstRowTops.toSet().length,
          1,
          reason: '$width 宽窗口下前 $expectedColumns 张必须在同一行',
        );
      }
    });

    testWidgets('最后一行的空位不渲染空卡片（卡片宽度与上一行一致）', (tester) async {
      // 5 张卡片 + 800 宽（2 列）→ 第 3 行只有 g5 一张，右侧应留空。
      mockPage(offset: 0, items: fiveGroups());
      await pumpPage(tester);
      await setWindow(tester, 800, 900);

      final r1 = tester.getRect(find.byKey(const ValueKey('g1')));
      final r5 = tester.getRect(find.byKey(const ValueKey('g5')));
      expect(r5.left, r1.left, reason: '奇数尾项落在左侧第一位');
      expect(r5.width, closeTo(r1.width, 0.01), reason: '尾行卡片不能因占位而变宽');
    });

    testWidgets('系统字号 2.0：卡片随内容长高（不写死高度、不溢出）', (tester) async {
      // 决定**不** clamp 系统字号，所以布局不能用固定高度的网格
      // （`GridView` 的 childAspectRatio / mainAxisExtent 都会在这里溢出）。
      mockPage(offset: 0, items: fiveGroups());
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
            child: GroupListPage(api: api),
          ),
        ),
      );
      await settleIo(tester);

      expect(tester.takeException(), isNull, reason: '倍率 2.0 下不应溢出');
      final big = tester.getSize(find.byKey(const ValueKey('g1')));
      // 正文 14 → 28，行高必须跟着涨；写死 94 就说明有人把高度钉死了。
      expect(big.height, greaterThan(94));
    });
  });

  /// AppBar 入口按**宽度**与**平台**分档。
  ///
  /// 三条断言各钉一个失败模式：
  /// 1. 窄屏不收起低频入口 → 标题被挤到 0 宽（不报溢出、静默）；
  /// 2. 桌面端没有刷新入口 → 鼠标滚轮滚不出 overscroll，列表无法手动刷新；
  /// 3. 移动端反而渲染刷新入口 → 触屏上的下拉手势与按钮重复，且占用标题宽度。
  group('AppBar 分档', () {
    Future<void> setWindow(WidgetTester tester, double w, double h) async {
      tester.view.physicalSize = Size(w, h);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      // 入场动画（`SpbEntranceFade`，含 8px 上移）期间 `getRect` 读到的是
      // 变换后的坐标；几何断言必须在动画落定后量。
      await tester.pumpAndSettle();
    }

    /// 挂页面并注入全部可选入口；`calls` 记录被触发的入口名。
    Future<List<String>> pumpWithEntries(
      WidgetTester tester, {
      ThemeData? theme,
    }) async {
      final calls = <String>[];
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(200, {
          'items': [groupJson(id: 'g1', title: '报错排查')],
        }),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: GroupListPage(
            api: api,
            onOpenGroup: (_) {},
            onCreateGroup: (_) async =>
                ChatGroup.fromJson(groupJson(id: 'g_new')),
            createInFab: true,
            onOpenWorks: () => calls.add('works'),
            onOpenHabits: () => calls.add('habits'),
            onOpenMemories: () => calls.add('memories'),
            onOpenTwin: () => calls.add('twin'),
            onOpenAssistant: () => calls.add('assistant'),
            onOpenSettings: () => calls.add('settings'),
            onSearch: () => calls.add('search'),
            onOpenConfirmations: () => calls.add('confirmations'),
            onGroupAction: (_, _) async => const GroupActionApplied(),
          ),
        ),
      );
      await settleIo(tester);
      return calls;
    }

    testWidgets('窄屏（360）：低频入口收进溢出菜单，标题仍有宽度', (tester) async {
      await setWindow(tester, 360, 900);
      final calls = await pumpWithEntries(tester);

      // 标题没被图标挤没（320dp 下曾实测宽度 0）。
      expect(tester.getSize(find.text('对话')).width, greaterThan(0));
      expect(find.byKey(const ValueKey('group-list-works')), findsNothing);
      expect(find.byKey(const ValueKey('group-list-habits')), findsNothing);
      expect(find.byKey(const ValueKey('group-list-memories')), findsNothing);
      expect(find.byKey(const ValueKey('group-list-twin')), findsNothing);
      expect(find.byKey(const ValueKey('group-list-settings')), findsNothing);
      // 新建在 FAB（窄屏 AppBar 不再放 ＋），其余常驻入口是「针对当前列表」的动作。
      expect(find.byKey(const ValueKey('group-list-create')), findsNothing);
      expect(find.byKey(const ValueKey('group-list-search')), findsOneWidget);

      // 「只多一步」而不是「消失」：打开菜单还能用到。
      await tester.tap(find.byKey(const ValueKey('group-list-overflow')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('menu-group-list-works')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('menu-group-list-settings')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('menu-group-list-memories')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('menu-group-list-twin')),
        findsOneWidget,
      );

      expect(
        find.byKey(const ValueKey('menu-group-list-assistant')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('menu-group-list-habits')));
      await tester.pumpAndSettle();
      expect(calls, ['habits']);
    });

    testWidgets('桌面端（linux 主题）：有刷新入口且点击真的重拉', (tester) async {
      final calls = <String>[];
      adapter.onGet(
        '/chat/groups',
        (server) => server.reply(200, {
          'items': [groupJson(id: 'g1', title: '报错排查')],
        }),
        queryParameters: {'limit': 30, 'offset': 0},
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SpbTheme.lightFor(TargetPlatform.linux),
          home: GroupListPage(
            api: api,
            onOpenGroup: (_) {},
            onOpenWorks: () => calls.add('works'),
            onOpenHabits: () => calls.add('habits'),
            onOpenSettings: () => calls.add('settings'),
          ),
        ),
      );
      await settleIo(tester);
      expect(find.text('报错排查'), findsOneWidget);

      expect(find.byKey(const ValueKey('group-list-refresh')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('group-list-refresh')));
      // 刷新是「清空 + 重拉」（见 `_refresh`）：点下后旧内容先消失，
      // 首屏骨架出现，网络回来后内容重新出现。这三步就是「真的重拉」的
      // 可观测证据（http_mock_adapter 的 handler 只在注册时调用一次，
      // 数调用次数不可靠）。
      await tester.pump();
      expect(find.text('报错排查'), findsNothing);
      expect(find.byType(SpbSkeleton), findsWidgets);

      await settleIo(tester);
      expect(find.text('报错排查'), findsOneWidget);

      // 宽屏下低频入口仍常驻（不进菜单）。
      expect(find.byKey(const ValueKey('group-list-works')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-list-settings')), findsOneWidget);
    });

    testWidgets('移动端主题不渲染刷新入口（下拉手势才是本端入口）', (tester) async {
      await setWindow(tester, 1000, 900);
      await pumpWithEntries(tester);

      expect(find.byKey(const ValueKey('group-list-refresh')), findsNothing);
      expect(find.byKey(const ValueKey('group-list-overflow')), findsNothing);
      expect(find.byKey(const ValueKey('group-list-works')), findsOneWidget);
    });
  });

  /// 首字母头像：列表行需要辨识锚点，且不能挤压标题或在放大字号下溢出。
  group('会话行首字母头像', () {
    testWidgets('移动端与桌面端都渲染头像，name 取 group.title', (tester) async {
      for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
        mockPage(
          offset: 0,
          items: [groupJson(id: 'g1', title: '报错排查')],
        );
        await pumpPage(tester, theme: SpbTheme.lightFor(platform));
        await settleIo(tester);

        final avatar = tester.widget<SpbLetterAvatar>(
          find.byType(SpbLetterAvatar),
        );
        expect(avatar.name, '报错排查', reason: '$platform 行上的头像名称必须取 group.title');
        // 标题仍完整可见（头像不能把它挤掉）。
        expect(find.text('报错排查'), findsOneWidget);
      }
    });

    testWidgets('系统字号 2.0：带头像的行不溢出（头像不撑高也不裁字）', (tester) async {
      mockPage(
        offset: 0,
        items: [groupJson(id: 'g1', title: '报错排查')],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
            child: GroupListPage(api: api),
          ),
        ),
      );
      await settleIo(tester);

      expect(tester.takeException(), isNull, reason: '倍率 2.0 下不应溢出');
      expect(find.byType(SpbLetterAvatar), findsOneWidget);
    });
  });
}

/// 内存版 [GroupCacheStore]。
///
/// ## 为什么不用 `DriftGroupCacheStore` + 内存库
///
/// `spb_features` 不依赖 `spb_data`（分层规则：features → data 是允许的，但
/// 本页只依赖 domain 的接口）。用 fake 还能**记录调用**——「不注入 cache 时不
/// 查缓存」「写的是累积列表」这类断言必须看到调用轨迹，而不只是最终状态。
///
/// ## 语义对齐
///
/// 与 `DriftGroupCacheStore` 对齐到页面依赖的部分：整表替换（`save` 覆盖）、
/// 按 user 隔离。**不做**排序/坏行跳过（那是实现细节，由 `spb_data` 的测试覆盖）。
class FakeGroupCacheStore implements GroupCacheStore {
  final Map<String, List<ChatGroup>> _byUser = {};

  /// 每次 `save` 的入参快照（供断言「写的是累积列表」）。
  final List<List<ChatGroup>> saved = [];

  /// 每次 `load` 的 userId（供断言「无 userId 时不查」）。
  final List<String> loadedUserIds = [];

  /// `lastFetchedAt` 的返回值（默认 null = 不显示时间）。
  DateTime? fetchedAt;

  /// 置 true 模拟读失败（接口约定：返回空列表而非抛）。
  bool failLoad = false;

  @override
  Future<List<ChatGroup>> load(String userId) async {
    loadedUserIds.add(userId);
    if (failLoad) return const [];
    return List.of(_byUser[userId] ?? const []);
  }

  @override
  Future<void> save(String userId, List<ChatGroup> groups) async {
    saved.add(List.of(groups));
    // 整表替换（与 DriftGroupCacheStore 同语义）。
    _byUser[userId] = List.of(groups);
  }

  @override
  Future<void> clear(String userId) async {
    _byUser.remove(userId);
  }

  @override
  Future<DateTime?> lastFetchedAt(String userId) async => fetchedAt;
}
