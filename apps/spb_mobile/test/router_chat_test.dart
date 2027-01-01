import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:spb_api/spb_api.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_features/spb_features.dart';

import 'package:spb_mobile/providers.dart';
import 'package:spb_mobile/router.dart';
import 'package:spb_mobile/shell/mobile_navigation.dart';

import 'support/mobile_harness.dart';

/// 悬浮输入窗 / 小程序工作台 / 任务编辑 / 登录重定向 / 停止生成 / 反馈 / 重连
///
/// ⚠️ 本文件由 `widget_test.dart` 按顶层用例边界拆出（issue #48）——
/// 纯移动，未改动任何断言。共享夹具见 `support/mobile_harness.dart`。
void main() {
  group('带附件的悬浮输入窗（/overlay）', () {
    /// 造一个真实存在的临时文件并 mock 系统文件选择器返回它。
    ///
    /// ## 为什么要用**真实文件**而不是 `DroppedFile.fromBytes`
    ///
    /// 本组要验证的是「文件选择器 → 附件列表 → 提交带 file_id」这条**移动端
    /// 特有**的链路（手机没有拖拽）。文件选择器只能返回磁盘路径，而
    /// `_addFiles` 会读 `length()`——文件不存在会被标记 size=-1 并禁用提交。
    /// 用字节来源就绕过了「路径从哪来」这个正是被测的环节。
    ({Directory dir, File file}) makeTempFile(String name) {
      final dir = Directory.systemTemp.createTempSync('mobile-overlay');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/$name')
        ..writeAsBytesSync(List.filled(32, 7));
      return (dir: dir, file: file);
    }

    /// mock `file_selector` 的通道，让它返回 [paths]。
    ///
    /// 通道名与 method 取自 `file_selector_platform_interface` 的
    /// `MethodChannelFileSelector`（`plugins.flutter.io/file_selector` +
    /// `openFile`）。移动端无原生侧，不 mock 的话会抛
    /// MissingPluginException 并被 `pickFilesForOverlay` 静默吞成空列表——
    /// 用例会以「没添加任何附件」的形式失败，而看不出根因。
    void mockFileSelector(WidgetTester tester, List<String> paths) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/file_selector'),
        (call) async => call.method == 'openFile' ? paths : null,
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/file_selector'),
          null,
        );
      });
    }

    testWidgets('/overlay 渲染带附件的输入窗（附件入口可用，不带标签栏）', (tester) async {
      final h = await pumpApp(tester);

      h.router.go(SpbRoutes.overlay);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('overlay-input')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('overlay-attach')),
        findsOneWidget,
        reason: '移动端无拖拽，但有系统文件选择器——这个入口必须存在',
      );
      // 移动端注入 NoopDragDropCapability（不伪造拖拽），故不展示拖拽区。
      // 但附件功能不受影响：按钮走 pickFilesForOverlay。
      expect(find.textContaining('拖入'), findsNothing);
      expect(find.byType(NavigationBar), findsNothing, reason: '整屏临时页不应占据标签分支');
    });

    testWidgets('点「添加文件」→ 选中的文件进入待发列表', (tester) async {
      final tmp = makeTempFile('报告.pdf');
      mockFileSelector(tester, [tmp.file.path]);
      final h = await pumpApp(tester);

      h.router.go(SpbRoutes.overlay);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('overlay-attach')));
      // ⚠️ 必须 runAsync：`_addFiles` 里的 `f.length()` 是真实文件 I/O，
      // 而 testWidgets 跑在 fake async 里，真实 I/O 的 Future 不会被推进。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('报告.pdf'),
        findsOneWidget,
        reason: '选中的文件必须出现在附件列表（说明文件选择器接线生效）',
      );
    });

    testWidgets('带附件提交 → 上传得 file_id 后入队（wire 契约 file_id 必填）', (tester) async {
      final tmp = makeTempFile('截图.png');
      mockFileSelector(tester, [tmp.file.path]);

      // 捕获入队请求体：断言带的是 **file_id**（服务端生成的句柄），
      // 而不是展示用的文件名——后者是历史上出过的错（见 use case 类文档）。
      Map<String, dynamic>? enqueueBody;

      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onPost(
            '/me/quick-capture/attachments',
            (server) => server.reply(201, {
              'file_id': 'ufs_file_abc',
              'file_name': '截图.png',
              'size': 32,
              'mime_type': 'image/png',
            }),
            data: Matchers.any,
          );
          adapter.onPost(
            '/me/quick-capture/enqueue',
            (server) => server.reply(202, {'accepted': true}),
            data: Matchers.any,
          );
        },
      );
      h.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.path.endsWith('/me/quick-capture/enqueue')) {
              enqueueBody = options.data is Map
                  ? Map<String, dynamic>.from(options.data as Map)
                  : null;
            }
            handler.next(options);
          },
        ),
      );

      h.router.go(SpbRoutes.overlay);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('overlay-attach')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // 只有附件、无文本，也应可提交。
      await tester.tap(find.byKey(const ValueKey('overlay-submit')));
      // ⚠️ 必须 runAsync：提交走 `MultipartFile.fromFile`，从磁盘**真实读**
      // 文件；fake async 不会推进这类 I/O，pumpAndSettle 会一直等到超时。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      expect(enqueueBody, isNotNull, reason: '提交必须真的发出入队请求（否则附件上传了却没投递）');
      expect(enqueueBody!['attachments'], [
        'ufs_file_abc',
      ], reason: '附件必须用服务端返回的 file_id 作句柄，而不是文件名或路径');
    });
  });
  group('小程序工作台路由（/miniapp/*，整屏页在 shell 之外）', () {
    testWidgets('/miniapp/works 渲染工作列表且不带底部标签栏', (tester) async {
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/chat/miniapp/works',
            (server) => server.reply(200, {
              'items': [
                {
                  'id': 'w1',
                  'title': '移动端工作',
                  'status': 'running',
                  'status_label': '运行中',
                  'progress': {'total': 2, 'completed': 1, 'percent': 50},
                  'pending_confirmation_count': 0,
                  'latest_summary': null,
                  'latest_artifact': null,
                  'created_at': '2024-03-05T08:09:10Z',
                  'updated_at': '2024-03-05T08:09:12Z',
                },
              ],
            }),
            queryParameters: {'status': 'active', 'limit': 20},
          );
        },
      );

      h.router.go(SpbRoutes.works);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(find.text('移动端工作'), findsOneWidget);
      expect(find.text('运行中'), findsOneWidget);
      // 整屏页：不应带底部标签栏（沿用 quick-capture 的先例）。
      expect(
        find.byType(NavigationBar),
        findsNothing,
        reason: '工作台是整屏页，不应占据标签分支',
      );
    });

    testWidgets('点工作条目进入 /miniapp/works/:workId 详情', (tester) async {
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/chat/miniapp/works',
            (server) => server.reply(200, {
              'items': [
                {
                  'id': 'grp_w9',
                  'title': '报表工作',
                  'status': 'running',
                  'status_label': '运行中',
                  'progress': {'total': 1, 'completed': 0, 'percent': 0},
                  'pending_confirmation_count': 0,
                  'created_at': '2024-03-05T08:09:10Z',
                  'updated_at': '2024-03-05T08:09:12Z',
                },
              ],
            }),
            queryParameters: {'status': 'active', 'limit': 20},
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_w9',
            (server) => server.reply(200, {
              'work': {
                'id': 'grp_w9',
                'title': '报表工作',
                'status': 'running',
                'status_label': '运行中',
                'progress': {'total': 1, 'completed': 0, 'percent': 0},
                'steps': <Map<String, dynamic>>[],
                'pending_confirmations': <Map<String, dynamic>>[],
                'artifacts': <Map<String, dynamic>>[],
                'recent_events': <Map<String, dynamic>>[],
                'can_send_message': true,
                'can_stop': true,
                'can_complete': true,
              },
            }),
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_w9/events',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'limit': 100},
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_w9/artifacts',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          );
        },
      );

      h.router.go(SpbRoutes.works);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      await tester.tap(find.byKey(const ValueKey('miniapp-work-grp_w9')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(
        h.router.state.matchedLocation,
        SpbRoutes.work('grp_w9'),
        reason: 'work.id 就是 group id，直接用作路径参数',
      );
      expect(
        find.byKey(const ValueKey('miniapp-work-detail-page')),
        findsOneWidget,
      );
    });

    testWidgets('工作台新建：POST /chat/miniapp/works 后进入新工作详情', (tester) async {
      // 端到端验证 router 把「点新建」接到了真实端点，且拿到返回的 workId 导航。
      Map<String, dynamic>? createBody;
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/chat/miniapp/works',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'status': 'active', 'limit': 20},
          );
          adapter.onPost(
            '/chat/miniapp/works',
            (server) => server.reply(201, {
              'work': {
                'id': 'grp_new',
                'title': '新会话',
                'status': 'running',
                'status_label': '运行中',
                'progress': {'total': 0, 'completed': 0, 'percent': 0},
                'steps': <Map<String, dynamic>>[],
                'pending_confirmations': <Map<String, dynamic>>[],
                'artifacts': <Map<String, dynamic>>[],
                'recent_events': <Map<String, dynamic>>[],
                'can_send_message': true,
                'can_stop': true,
                'can_complete': true,
              },
              'dispatch': null,
            }),
            data: Matchers.any,
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_new',
            (server) => server.reply(200, {
              'work': {
                'id': 'grp_new',
                'title': '新会话',
                'status': 'running',
                'status_label': '运行中',
                'progress': {'total': 0, 'completed': 0, 'percent': 0},
                'steps': <Map<String, dynamic>>[],
                'pending_confirmations': <Map<String, dynamic>>[],
                'artifacts': <Map<String, dynamic>>[],
                'recent_events': <Map<String, dynamic>>[],
                'can_send_message': true,
                'can_stop': true,
                'can_complete': true,
              },
            }),
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_new/events',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'limit': 100},
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_new/artifacts',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          );
        },
      );
      h.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.path.endsWith('/chat/miniapp/works') &&
                options.method == 'POST') {
              createBody = options.data is Map
                  ? Map<String, dynamic>.from(options.data as Map)
                  : null;
            }
            handler.next(options);
          },
        ),
      );

      h.router.go(SpbRoutes.works);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      await tester.tap(find.byKey(const ValueKey('miniapp-works-create')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(createBody, isNotNull, reason: '必须真的发出新建请求');
      expect(
        createBody!.containsKey('template_id'),
        isFalse,
        reason: '服务端 template_id 可选；传空会让 metadata 里多一个无意义的空值',
      );
      expect(
        h.router.state.matchedLocation,
        SpbRoutes.work('grp_new'),
        reason: '新建后应进入新工作详情（新工作标题是占位符，列表里分不出来）',
      );
    });

    testWidgets('工作详情上传：multipart 打到 /works/:id/files，字段名为 file', (
      tester,
    ) async {
      // 断言真实请求形状：服务端 `c.FormFile("file")`，字段名不对会 400
      // 「缺少 file」。这是「上传按钮存在」之外的实质验证。
      final tmp = Directory.systemTemp.createTempSync('mobile-work-upload');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final file = File('${tmp.path}/报告.pdf')
        ..writeAsBytesSync(const [1, 2, 3, 4]);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/file_selector'),
        (call) async => call.method == 'openFile' ? [file.path] : null,
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/file_selector'),
          null,
        );
      });

      String? uploadPath;
      Object? uploadBody;
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          // ⚠️ 三个 GET 必须也 mock：详情页并发拉 detail/events/artifacts，
          // 任一失败就进错误分支（那棵树里**没有**上传按钮），
          // 于是 `tap` 找不到目标、上传链路根本不会触发。
          adapter.onGet(
            '/chat/miniapp/works/grp_up',
            (server) => server.reply(200, {
              'work': {
                'id': 'grp_up',
                'title': '上传用工作',
                'status': 'running',
                'status_label': '运行中',
                'progress': {'total': 0, 'completed': 0, 'percent': 0},
                'steps': <Map<String, dynamic>>[],
                'pending_confirmations': <Map<String, dynamic>>[],
                'artifacts': <Map<String, dynamic>>[],
                'recent_events': <Map<String, dynamic>>[],
                'can_send_message': true,
                'can_stop': true,
                'can_complete': true,
              },
            }),
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_up/events',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'limit': 100},
          );
          adapter.onGet(
            '/chat/miniapp/works/grp_up/artifacts',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          );
          adapter.onPost(
            '/chat/miniapp/works/grp_up/files',
            (server) => server.reply(201, {
              'work_id': 'grp_up',
              'artifact': {
                'id': 'a1',
                'work_id': 'grp_up',
                'name': '报告.pdf',
                'type': 'document',
                'mime_type': 'application/pdf',
                'size_bytes': 4,
                'preview_mode': '',
              },
              'upload': {'relative_path': '报告.pdf'},
            }),
            data: Matchers.any,
          );
        },
      );
      h.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.path.contains('/files')) {
              uploadPath = options.path;
              uploadBody = options.data;
            }
            handler.next(options);
          },
        ),
      );

      h.router.go(SpbRoutes.work('grp_up'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      // ⚠️ 整条链路必须在**一个** runAsync 里：平台通道与文件 I/O 只在真实
      // 时区完成；把 tap 留在 FakeAsync 时区会让 await 永远不推进
      // （实测 uploadPath 恒为 null，且页面不报错）。
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('miniapp-work-upload')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(
        uploadPath,
        contains('/chat/miniapp/works/grp_up/files'),
        reason: 'workId 必须来自路由参数（family 键写错会打到别的 work）',
      );
      expect(
        uploadBody,
        isA<FormData>(),
        reason: '必须是 multipart（服务端 c.FormFile 读 multipart 表单）',
      );
      final form = uploadBody! as FormData;
      expect(
        form.files.map((e) => e.key),
        contains('file'),
        reason: '字段名必须叫 file，否则服务端 400「缺少 file」',
      );
    });

    testWidgets('/miniapp/works 与 /miniapp/works/:workId 不互相抢匹配', (
      tester,
    ) async {
      // ## 这个测试防的是什么
      //
      // 两条路径段数不同（2 段 vs 3 段），故当前实现下不会歧义——**实测**
      // 即使把 `:workId` 那条写在前面，`/miniapp/works` 仍匹配到列表页。
      //
      // 这条用例是**回归护栏**：若将来有人把详情页改成 `works` 的嵌套子路由
      // （`path: ':workId'`），或把列表改成通配前缀，就会产生歧义——那时
      // 访问 `/miniapp/works` 可能被详情页抢走，workId 变空串、页面去请求
      // `/works/`，表现为「列表页一打开就是错误」。
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/chat/miniapp/works',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'status': 'active', 'limit': 20},
          );
        },
      );

      h.router.go(SpbRoutes.works);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(h.router.state.matchedLocation, SpbRoutes.works);
      expect(find.byKey(const ValueKey('miniapp-works-page')), findsOneWidget);
    });

    testWidgets('工作台入口在抽屉里（点了能到 /miniapp/works）', (tester) async {
      final h = await pumpApp(
        tester,
        beforePump: (adapter) {
          adapter.onGet(
            '/miniapp/works',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'status': 'active', 'limit': 20},
          );
        },
      );

      await tapDrawerDestination(tester, mobileNavWorks);

      expect(h.router.state.matchedLocation, SpbRoutes.works);
      expect(find.byKey(const ValueKey('miniapp-works-page')), findsOneWidget);
    });
  });
  group('任务编辑接线（updateTask 走真实 router 装配）', () {
    /// 断言移动端的底部弹层真的把 `onUpdateTask` 接上了。
    ///
    /// 与桌面端同名用例同一取向：面板自身测试用手工回调，无法发现「router
    /// 忘了注入」——而那正是本仓库最常见的失败模式（`updateTask` 此前全仓
    /// 零引用）。故这里打 HTTP 断言请求真的发出去了。
    testWidgets('任务清单弹层里点编辑改标题保存 → PATCH 带新标题', (tester) async {
      final patch = <({String path, Object? body})>[];
      await pumpApp(
        tester,
        initialLocation: SpbRoutes.chat('grp_x'),
        mockGroups: false,
        sseClient: FakeSseClient(),
        beforePump: (adapter) {
          adapter.onGet(
            '/api/auth/me',
            (server) => server.reply(200, {
              'id': 'usr_REAL',
              'email': 'a@b.c',
              'name': 'Test',
              'role': 'member',
              'roles': ['member'],
              'permissions': <String>[],
              'status': 'active',
            }),
          );
          adapter.onGet(
            '/chat/groups/grp_x',
            (server) => server.reply(200, {
              'id': 'grp_x',
              'user_id': 'usr_REAL',
              'title': '测试对话',
              'active_session': {
                'agent_id': 'agent_a',
                'session_id': 'up_1',
                'role': 'owner',
              },
              'current_goal': {
                'goal': {
                  'id': 'goal_1',
                  'group_id': 'grp_x',
                  'goal_text': '把 CI 修绿',
                  'status': 'active',
                  'tasks_source': 'manual',
                  'created_at': '2024-03-05T08:00:00Z',
                  'updated_at': '2024-03-05T08:00:00Z',
                },
                'tasks': [
                  {
                    'id': 'row_1',
                    'goal_id': 'goal_1',
                    'task_id': 'TASK-001',
                    'order_index': 0,
                    'title': '旧标题',
                    'description': '',
                    'status': 'pending',
                    'origin': 'llm',
                    'edited_by_user': false,
                    'created_at': '2024-03-05T08:00:00Z',
                    'updated_at': '2024-03-05T08:00:00Z',
                  },
                ],
                'progress': {
                  'total': 1,
                  'completed': 0,
                  'in_progress': 0,
                  'blocked': 0,
                  'error_stopped': 0,
                  'pending': 1,
                  'percent': 0,
                },
              },
            }),
          );
          adapter.onGet(
            '/chat/groups/grp_x/timeline',
            (server) => server.reply(200, {
              'items': <Map<String, dynamic>>[],
              'next_before_global_seq': '',
            }),
            queryParameters: {'limit': 200},
          );
          adapter.onGet(
            '/users/usr_REAL/chat/messages/pending',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'group_id': 'grp_x', 'limit': 20},
          );
          adapter.onPatch(
            '/chat/goals/goal_1/tasks/TASK-001',
            (server) => server.replyCallback(200, (options) {
              patch.add((path: options.path, body: options.data));
              return {
                'task': {
                  'id': 'row_1',
                  'goal_id': 'goal_1',
                  'task_id': 'TASK-001',
                  'order_index': 0,
                  'title': '新标题',
                  'description': '',
                  'status': 'pending',
                  'origin': 'llm',
                  'edited_by_user': true,
                  'created_at': '2024-03-05T08:00:00Z',
                  'updated_at': '2024-03-05T08:00:00Z',
                },
              };
            }),
            data: Matchers.any,
          );
        },
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();

      // 打开任务清单底部弹层。
      await tester.tap(find.byKey(const ValueKey('open-goal-tasks')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('goal-task-edit-TASK-001')),
        findsOneWidget,
        reason: '未注入 onUpdateTask 时该按钮整个不渲染',
      );

      await tester.tap(find.byKey(const ValueKey('goal-task-edit-TASK-001')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('goal-task-edit-title')),
        '新标题',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('goal-task-edit-save')));
      await tester.pumpAndSettle();

      expect(patch, hasLength(1), reason: 'updateTask 必须真的发出请求');
      expect(patch.single.path, '/chat/goals/goal_1/tasks/TASK-001');
      final body = patch.single.body as Map<String, dynamic>;
      expect(body['title'], '新标题');
      expect(body['description'], '');
      expect(tester.takeException(), isNull);
    });
  });
  group('未认证重定向（登录页 + /login 路由）', () {
    testWidgets('未认证访问 / 被重定向到 /login（且不带标签栏）', (tester) async {
      // 回归防线：守卫必须真的生效。若没接上，未登录用户会看到列表页，
      // 然后在里面报一堆 401。
      final h = await pumpApp(
        tester,
        tokenStore: InMemoryTokenStore(),
        mockGroups: false,
      );

      expect(h.router.state.matchedLocation, SpbRoutes.login);
      expect(find.byKey(const ValueKey('login-sso-button')), findsOneWidget);
      expect(find.text('使用 SSO 登录'), findsOneWidget);
      // 登录页在 shell 之外：整屏页面不应带底部标签栏。
      expect(find.byType(NavigationBar), findsNothing);
    });

    testWidgets('未认证深链 /chat/grp_x 也被重定向到 /login', (tester) async {
      final h = await pumpApp(
        tester,
        initialLocation: SpbRoutes.chat('grp_x'),
        tokenStore: InMemoryTokenStore(),
        mockGroups: false,
      );

      expect(h.router.state.matchedLocation, SpbRoutes.login);
      expect(find.byKey(const ValueKey('login-sso-button')), findsOneWidget);
    });

    testWidgets('重定向时带上原目标路径（from 参数）', (tester) async {
      final h = await pumpApp(
        tester,
        initialLocation: SpbRoutes.settings,
        tokenStore: InMemoryTokenStore(),
        mockGroups: false,
      );

      expect(h.router.state.matchedLocation, SpbRoutes.login);
      expect(h.router.state.uri.queryParameters['from'], SpbRoutes.settings);
    });

    testWidgets('已认证时访问 /login 被送回对话列表', (tester) async {
      final h = await pumpApp(tester, initialLocation: SpbRoutes.login);

      expect(h.router.state.matchedLocation, SpbRoutes.conversations);
      expect(find.byKey(const ValueKey('login-sso-button')), findsNothing);
    });

    testWidgets('登录页点击 SSO 按钮把 signInAction 的失败原因显示出来', (tester) async {
      // 验证「点按钮 → 走 signIn → 失败文案展示」这条链路完整。
      //
      // 注意：移动端真实登录会去打开系统浏览器（平台通道，单测环境不可用），
      // 故这里注入一个返回错误的假实现。真实 `mobileSignIn` 的 URL 构造、
      // state/verifier 暂存、回调解析由 `test/auth_deeplink_test.dart` 覆盖。
      await pumpApp(
        tester,
        tokenStore: InMemoryTokenStore(),
        mockGroups: false,
        signInAction: () async =>
            'OIDC client_id 未配置（--dart-define=SPB_OIDC_CLIENT_ID）',
      );

      await tester.tap(find.byKey(const ValueKey('login-sso-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('login-error')), findsOneWidget);
      expect(find.textContaining('client_id'), findsOneWidget);
    });

    testWidgets('点 SSO 完成登录后离开登录页（signIn 不得把已登录状态盖回 unknown）', (tester) async {
      // 与桌面端同一回归防线（详细成因见桌面端同名用例）。
      //
      // 移动端更隐蔽：真实流程是「只发起 → 等深链回调」，`signIn()` 返回时
      // 状态确实应该是 unknown。但 `signInAction` 与回调接收器可能**同轮**
      // 完成（回调先到、`signIn` 后返回），或将来某天把登录改成同步——那时
      // 无条件写 unknown 就会把刚拿到的 authenticated 盖掉。故判据不是
      // 「谁先谁后」，而是「**别把已登录改回未判定**」。
      final store = InMemoryTokenStore();
      late TestHarness h;
      h = await pumpApp(
        tester,
        initialLocation: SpbRoutes.login,
        tokenStore: store,
        mockGroups: false,
        signInAction: () async {
          await store.write(freshTokens());
          h.container.read(authStateProvider.notifier).signedIn();
          return null;
        },
      );

      expect(h.router.state.matchedLocation, SpbRoutes.login);

      await tester.tap(find.byKey(const ValueKey('login-sso-button')));
      await tester.pumpAndSettle();

      expect(
        h.container.read(authStateProvider).isAuthenticated,
        isTrue,
        reason: 'signIn 收尾不得把已登录状态盖回 unknown',
      );
      expect(h.router.state.matchedLocation, SpbRoutes.conversations);
      expect(find.byKey(const ValueKey('login-sso-button')), findsNothing);
    });

    testWidgets('凭证落盘后状态推进到已登录', (tester) async {
      final store = InMemoryTokenStore();
      final h = await pumpApp(tester, tokenStore: store, mockGroups: false);

      expect(h.container.read(authStateProvider).isUnauthenticated, isTrue);

      await store.write(freshTokens());
      h.container.read(authStateProvider.notifier).signedIn();
      await tester.pumpAndSettle();

      expect(h.container.read(authStateProvider).isAuthenticated, isTrue);
    });

    test('深链回调落盘的 Bearer 是 id_token 而不是 ory_at_ 不透明串', () async {
      // 回归防线（真实缺陷：登录成功后客户端立刻报「会话已失效」）。
      //
      // ## 缺陷成因
      //
      // `onCode` 曾写成 `accessToken: tokens.accessToken`，于是把 IdP 的
      // fosite 不透明 access_token（`ory_at_…`，无点号）当 Bearer 发给
      // api-gateway。网关的两个认证器都要求 compact JWS（三段），分别报
      // 「token contains an invalid number of segments」与
      // 「compact JWS format must have three parts」——登录刚完成就 401。
      //
      // ## 为什么直接调 `oidcCallbackHandlerProvider`
      //
      // 它就是 `authDeepLinkReceiverProvider.onCode` 的实体（内联版本曾在
      // provider 的闭包里，测试只能从 `main.dart` 走全链路，而 `main.dart`
      // 不在测试树中）。`StoredTokens.fromOidcTokens` 本身在 `spb_api` 已有单测；
      // 这里钉的是**接线**：这段代码真的用了它，而不是又手写一份映射。
      final store = InMemoryTokenStore();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          tokenStoreProvider.overrideWithValue(store),
          // 不真发 HTTP：直接返回一份「真实形态」的 token 响应。
          oidcClientProvider.overrideWithValue(FakeOidcClient()),
          // 启动判定会读「生物识别解锁」偏好（drift → path_provider）。本用例
          // 只关心回调落盘的是哪个字段，不需要真库——显式关掉门禁。
          biometricLockEnabledProvider.overrideWith((ref) async => false),
        ],
      );
      addTearDown(container.dispose);

      final err = await container.read(oidcCallbackHandlerProvider)(
        'CODE1',
        OidcPkce.generatePair(),
      );
      expect(err, isNull, reason: '换 token 应成功');

      final stored = await store.read();
      expect(stored, isNotNull);
      expect(
        stored!.accessToken,
        startsWith('eyJ'),
        reason: '落盘的必须是 id_token（RS256 JWT）',
      );
      expect(
        stored.accessToken,
        isNot(startsWith('ory_at_')),
        reason: 'ory_at_… 是 fosite 不透明串，网关验不了 → 登录后立刻 401',
      );
      expect(stored.refreshToken, 'ory_rt_1');
      expect(
        container.read(authStateProvider).isAuthenticated,
        isTrue,
        reason: '凭证落盘后应推进到已登录',
      );
    });
  });

  testWidgets('同一 userId 下跨两个 group 只建一次 SSE（切 group 走 switchGroup）', (
    tester,
  ) async {
    // 回归防线：若切对话仍走 `start()`，`SseClient.connect()` 会把续接游标
    // 置 null（丢 cursor 回放能力），且每次切对话都多一次建连往返。
    // 首次聚焦也必须存活：只数 connect 会漏掉已释放的控制器建连、页面却收不到帧。
    final sse = FakeSseClient();
    final h = await pumpApp(
      tester,
      initialLocation: SpbRoutes.chat('grp_1'),
      mockGroups: false,
      sseClient: sse,
      beforePump: (adapter) {
        adapter.onGet(
          '/api/auth/me',
          (server) => server.reply(200, {
            'id': 'usr_REAL',
            'email': 'a@b.c',
            'name': 'Test',
            'role': 'member',
            'roles': ['member'],
            'permissions': <String>[],
            'status': 'active',
          }),
        );
        for (final gid in ['grp_1', 'grp_2']) {
          adapter.onGet(
            '/chat/groups/$gid/timeline',
            (server) => server.reply(200, {
              'items': <Map<String, dynamic>>[],
              'next_before_global_seq': '',
            }),
            queryParameters: {'limit': 200},
          );
          adapter.onGet(
            '/users/usr_REAL/chat/messages/pending',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'group_id': gid, 'limit': 20},
          );
        }
      },
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(sse.connectedPaths, hasLength(1), reason: '首次进入建立连接');

    Future<void> expectLiveMessage(String groupId, String message) async {
      sse.push('user_message', {
        'eventId': 'evt_$groupId',
        'eventType': 'user_message',
        'groupId': groupId,
        'turnId': 'turn_$groupId',
        'userId': 'usr_REAL',
        'seq': 1,
        'createdAt': '2026-01-01T00:00:00Z',
        'payload': {'input': message},
      });
      // 收尾取消本轮看门狗，避免测试结束后留下运行中计时器。
      sse.push('done', {
        'eventId': 'done_$groupId',
        'eventType': 'done',
        'groupId': groupId,
        'turnId': 'turn_$groupId',
        'userId': 'usr_REAL',
        'seq': 2,
        'createdAt': '2026-01-01T00:00:01Z',
        'payload': <String, dynamic>{},
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(message), findsOneWidget);
    }

    await expectLiveMessage('grp_1', '首次进入的实时消息');

    // 切到另一个 group（同一路由模式，不同 path 参数）。
    h.router.go(SpbRoutes.chat('grp_2'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(
      sse.connectedPaths,
      hasLength(1),
      reason: 'SSE 是 user 级订阅，切 group 不得重连',
    );
    expect(find.text('首次进入的实时消息'), findsNothing);
    await expectLiveMessage('grp_2', '切换对话后的实时消息');
  });

  testWidgets('对话页停止生成：router 把 turnId 接到 POST /chat/turns/:id/cancel', (
    tester,
  ) async {
    // 只验证 **router 的接线**：直接取树上 `ConversationPage` 的回调调一下，
    // SSE 实时消息链路由上面的首次进入与切组用例覆盖。
    // 「何时可点、传哪个 turnId」由 spb_features 的测试覆盖。
    final hitPaths = <String>[];
    await pumpApp(
      tester,
      initialLocation: SpbRoutes.chat('grp_x'),
      mockGroups: false,
      sseClient: FakeSseClient(),
      beforePump: (adapter) {
        adapter.onGet(
          '/api/auth/me',
          (server) => server.reply(200, {
            'id': 'usr_REAL',
            'email': 'a@b.c',
            'name': 'Test',
            'role': 'member',
            'roles': ['member'],
            'permissions': <String>[],
            'status': 'active',
          }),
        );
        adapter.onGet(
          '/chat/groups/grp_x/timeline',
          (server) => server.reply(200, {
            'items': <Map<String, dynamic>>[],
            'next_before_global_seq': '',
          }),
          queryParameters: {'limit': 200},
        );
        adapter.onGet(
          '/users/usr_REAL/chat/messages/pending',
          (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          queryParameters: {'group_id': 'grp_x', 'limit': 20},
        );
        // `replyCallback` 只在**请求真的到达**时被调用，因此记录的路径就是
        // 实际发出的请求（`adapter.history` 存的是**已注册的 mock**）。
        adapter.onPost(
          '/chat/turns/turn_9/cancel',
          (server) => server.replyCallback(200, (options) {
            hitPaths.add(options.path);
            return {'status': 'cancelled'};
          }),
          data: Matchers.any,
        );
      },
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    final page = tester.widget<ConversationPage>(find.byType(ConversationPage));
    expect(
      page.onCancelTurn,
      isNotNull,
      reason: 'router 必须注入 onCancelTurn，否则页面上不会出现停止按钮',
    );

    // 必须包在 `runAsync` 里：回调内部 await 一个 dio 请求，在 FakeAsync 时区
    // 直接 await 会死锁（dio 的 mock 响应靠真实事件循环完成）。
    await tester.runAsync(() => page.onCancelTurn!('turn_9'));
    await tester.pump();

    expect(hitPaths, [
      '/chat/turns/turn_9/cancel',
    ], reason: 'turnId 必须原样透传到路径，且只发一次请求');
  });

  testWidgets('对话页归属反馈：router 把 token 接到 POST /chat/feedback/:token/resolve', (
    tester,
  ) async {
    // 只验证 **router 的接线**（理由同上一条「停止生成」用例）。
    // 移动端与桌面端共用同一条回执语义：可视化渠道直接解决，不经消息通道。
    final hit = <(String, Object?)>[];
    await pumpApp(
      tester,
      initialLocation: SpbRoutes.chat('grp_x'),
      mockGroups: false,
      sseClient: FakeSseClient(),
      beforePump: (adapter) {
        adapter.onGet(
          '/api/auth/me',
          (server) => server.reply(200, {
            'id': 'usr_REAL',
            'email': 'a@b.c',
            'name': 'Test',
            'role': 'member',
            'roles': ['member'],
            'permissions': <String>[],
            'status': 'active',
          }),
        );
        adapter.onGet(
          '/chat/groups/grp_x/timeline',
          (server) => server.reply(200, {
            'items': <Map<String, dynamic>>[],
            'next_before_global_seq': '',
          }),
          queryParameters: {'limit': 200},
        );
        adapter.onGet(
          '/users/usr_REAL/chat/messages/pending',
          (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          queryParameters: {'group_id': 'grp_x', 'limit': 20},
        );
        adapter.onPost(
          '/chat/feedback/tok_fb1/resolve',
          (server) => server.replyCallback(200, (options) {
            hit.add((options.path, options.data));
            return <String, dynamic>{};
          }),
          data: Matchers.any,
        );
      },
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    final page = tester.widget<ConversationPage>(find.byType(ConversationPage));
    expect(
      page.onResolveFeedback,
      isNotNull,
      reason: 'router 必须注入 onResolveFeedback，否则反馈卡按钮会被禁用',
    );

    await tester.runAsync(() async {
      await page.onResolveFeedback!('tok_fb1', false);
      // onResolveFeedback 返回 Future，但真实 dio 往返需要真实事件循环跑完。
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();

    expect(hit, hasLength(1), reason: '必须真的发出一次回执请求');
    expect(hit.single.$1, '/chat/feedback/tok_fb1/resolve');
    expect(
      hit.single.$2,
      containsPair('reply', '不准确'),
      reason:
          '服务端入参只有 reply/index/group_id（feedback_resolve.go）；'
          '发 correct 会被 ShouldBindJSON 忽略 → Reply 空 → 400 reply is required',
    );
  });

  testWidgets('对话页重连：router 注入 onReconnect 且打到同一条 SSE 连接', (tester) async {
    // 只验证 **router 的接线**：注入的 onReconnect 必须调用**已连接的那个**
    // 控制器的 reconnect()。
    //
    // ## 这条用例抓不住什么（已实测，勿误信）
    //
    // 它**抓不住**「family 键写错成 groupId」：`sseClientProvider` 是跨对话共享
    // 的单例，`reconnect()` 最终就是 `_sse.resume()`，而共享 client 上确实有
    // `_path`——换哪个 family 条目都能连通。故这里不宣称覆盖该场景；键的正确性
    // 靠「注入点与 `ref.watch` 在同一 build 里取自同一变量」来保证（见 router 注释）。
    final sse = FakeSseClient();
    await pumpApp(
      tester,
      initialLocation: SpbRoutes.chat('grp_x'),
      mockGroups: false,
      sseClient: sse,
      beforePump: (adapter) {
        adapter.onGet(
          '/api/auth/me',
          (server) => server.reply(200, {
            'id': 'usr_REAL',
            'email': 'a@b.c',
            'name': 'Test',
            'role': 'member',
            'roles': ['member'],
            'permissions': <String>[],
            'status': 'active',
          }),
        );
        adapter.onGet(
          '/chat/groups/grp_x/timeline',
          (server) => server.reply(200, {
            'items': <Map<String, dynamic>>[],
            'next_before_global_seq': '',
          }),
          queryParameters: {'limit': 200},
        );
        adapter.onGet(
          '/users/usr_REAL/chat/messages/pending',
          (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          queryParameters: {'group_id': 'grp_x', 'limit': 20},
        );
      },
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    expect(sse.connectedPaths, [
      '/users/usr_REAL/chat/stream',
    ], reason: '前置条件：必须先真的连上，否则 resume 会早退');

    final page = tester.widget<ConversationPage>(find.byType(ConversationPage));
    expect(
      page.onReconnect,
      isNotNull,
      reason: 'router 必须注入 onReconnect，否则指示器永远不可点',
    );

    page.onReconnect!();
    await tester.pump();

    expect(
      sse.resumeCount,
      1,
      reason: '必须打到已连接的那个控制器（family 键应为 userId，不是 groupId）',
    );
  });

  testWidgets('进入对话后 AppBar 标题是 group.title（不是固定的「对话」）', (tester) async {
    // 与桌面端逐字同构（见 `apps/spb_desktop/test/router_chat_test.dart` 的
    // 同名用例）。必须在 router 层断言：`ConversationPage` 自己的测试自己传
    // title，发现不了「router 又写回硬编码」。
    await pumpApp(
      tester,
      initialLocation: SpbRoutes.chat('grp_title'),
      mockGroups: false,
      sseClient: FakeSseClient(),
      beforePump: (adapter) {
        adapter.onGet(
          '/api/auth/me',
          (server) => server.reply(200, {
            'id': 'usr_REAL',
            'email': 'a@b.c',
            'name': 'Test',
            'role': 'member',
            'roles': ['member'],
            'permissions': <String>[],
            'status': 'active',
          }),
        );
        adapter.onGet(
          '/chat/groups/grp_title',
          (server) => server.reply(200, {
            'id': 'grp_title',
            'user_id': 'usr_REAL',
            'title': '季度复盘',
          }),
        );
        adapter.onGet(
          '/chat/groups/grp_title/timeline',
          (server) => server.reply(200, {
            'items': <Map<String, dynamic>>[],
            'next_before_global_seq': '',
          }),
          queryParameters: {'limit': 200},
        );
        adapter.onGet(
          '/users/usr_REAL/chat/messages/pending',
          (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          queryParameters: {'group_id': 'grp_title', 'limit': 20},
        );
      },
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    expect(
      find.widgetWithText(AppBar, '季度复盘'),
      findsOneWidget,
      reason: '进入对话后 AppBar 必须显示对话名',
    );
    expect(
      find.widgetWithText(AppBar, '对话'),
      findsNothing,
      reason: '硬编码的「对话」与列表页同名，用户看不出自己进了哪个对话',
    );
  });

  testWidgets('对话页接上了 group 用量流（router 层接线）', (tester) async {
    // 与桌面端逐字同构（见 `apps/spb_desktop/test/router_chat_test.dart` 的
    // 同名用例）。守的是**调用点**：`ConversationPage` 的 usage 参数在自己的
    // 测试里是自己传的，「router 忘了把 `controller.usageSummary` 传下去」
    // 在那里永远发现不了（§6.17 同一失败模式）。
    //
    // 这里守调用点；读数渲染与增量语义见
    // `packages/spb_features/test/chat/conversation_page_usage_test.dart`。
    await pumpApp(
      tester,
      initialLocation: SpbRoutes.chat('grp_usage'),
      mockGroups: false,
      sseClient: FakeSseClient(),
      beforePump: (adapter) {
        adapter.onGet(
          '/api/auth/me',
          (server) => server.reply(200, {
            'id': 'usr_TEST',
            'email': 'a@b.c',
            'name': 'Test',
            'role': 'member',
            'roles': ['member'],
            'permissions': <String>[],
            'status': 'active',
          }),
        );
        adapter.onGet(
          '/chat/groups/grp_usage',
          (server) => server.reply(200, {
            'id': 'grp_usage',
            'user_id': 'usr_TEST',
            'title': '用量对话',
          }),
        );
        adapter.onGet(
          '/chat/groups/grp_usage/timeline',
          (server) => server.reply(200, {
            'items': <Map<String, dynamic>>[],
            'next_before_global_seq': '',
          }),
          queryParameters: {'limit': 200},
        );
        adapter.onGet(
          '/users/usr_TEST/chat/messages/pending',
          (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
          queryParameters: {'group_id': 'grp_usage', 'limit': 20},
        );
      },
    );

    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final page = tester.widget<ConversationPage>(find.byType(ConversationPage));
    expect(
      page.usageSummary,
      isNotNull,
      reason: 'router 漏传 controller.usageSummary → Token 消耗读数永远不出现',
    );
    expect(page.contextUsage, isNotNull, reason: '同一条读数区的另一半：上下文窗口流也必须接上');
  });

  group('深链锚点（`?turn=`）', () {
    /// 真实形态的 turnId（32 位 hex，对齐 Go `chatid.NewID`）。
    const turnId = '0123456789abcdef0123456789abcdef';

    test('SpbRoutes.chat 带锚点时拼查询参数，非法值退化为不带锚点', () {
      // 新增的锚点参数**不能**把普通跳转也带上 `?turn=`：没有锚点时 URL 必须
      // 与之前逐字相同（登录回跳、通知去重等都以它为键）。
      expect(SpbRoutes.chat('grp_1'), '/chat/grp_1');
      expect(SpbRoutes.chat('grp_1', turn: turnId), '/chat/grp_1?turn=$turnId');
      // 非法值当没传（与页面侧同一归一化），而不是把任意串拼进 URL。
      expect(SpbRoutes.chat('grp_1', turn: '有空格 的'), '/chat/grp_1');
      expect(SpbRoutes.chat('grp_1', turn: ''), '/chat/grp_1');
    });

    testWidgets('深链 /chat/grp_x?turn=<turnId> 把锚点传给对话页', (tester) async {
      // ## 本用例防的是什么
      //
      // 路由读了 `?turn=` 却**没传给 `ConversationPage`** 时，编译、分析、页面
      // 自身测试全部照常通过，而用户点了「跳到那一轮」只得到对话末尾——功能
      // 静默失效。故这里直接断言树上那个 widget 的参数。
      await pumpApp(
        tester,
        initialLocation: SpbRoutes.chat('grp_x', turn: turnId),
        mockGroups: false,
        sseClient: FakeSseClient(),
        beforePump: (adapter) {
          adapter.onGet(
            '/api/auth/me',
            (server) => server.reply(200, {
              'id': 'usr_REAL',
              'email': 'a@b.c',
              'name': 'Test',
              'role': 'member',
              'roles': ['member'],
              'permissions': <String>[],
              'status': 'active',
            }),
          );
          adapter.onGet(
            '/chat/groups/grp_x/timeline',
            (server) => server.reply(200, {
              'items': <Map<String, dynamic>>[],
              'next_before_global_seq': '',
            }),
            queryParameters: {'limit': 200},
          );
          adapter.onGet(
            '/users/usr_REAL/chat/messages/pending',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'group_id': 'grp_x', 'limit': 20},
          );
        },
      );

      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      final page = tester.widget<ConversationPage>(
        find.byType(ConversationPage),
      );
      expect(
        page.anchorTurnId,
        turnId,
        reason: 'router 漏传 anchorTurnId → 深链只切对话，不落位',
      );
    });

    testWidgets('非法锚点值当没传（不把任意串交给页面）', (tester) async {
      // 锚点来自 URL，任何人都能改；它最终会参与行键比较，故必须在入口挡掉。
      await pumpApp(
        tester,
        initialLocation: '/chat/grp_x?turn=turn-bad!',
        mockGroups: false,
        sseClient: FakeSseClient(),
        beforePump: (adapter) {
          adapter.onGet(
            '/api/auth/me',
            (server) => server.reply(200, {
              'id': 'usr_REAL',
              'email': 'a@b.c',
              'name': 'Test',
              'role': 'member',
              'roles': ['member'],
              'permissions': <String>[],
              'status': 'active',
            }),
          );
          adapter.onGet(
            '/chat/groups/grp_x/timeline',
            (server) => server.reply(200, {
              'items': <Map<String, dynamic>>[],
              'next_before_global_seq': '',
            }),
            queryParameters: {'limit': 200},
          );
          adapter.onGet(
            '/users/usr_REAL/chat/messages/pending',
            (server) => server.reply(200, {'items': <Map<String, dynamic>>[]}),
            queryParameters: {'group_id': 'grp_x', 'limit': 20},
          );
        },
      );

      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      final page = tester.widget<ConversationPage>(
        find.byType(ConversationPage),
      );
      expect(page.anchorTurnId, isNull);
    });
  });
}
