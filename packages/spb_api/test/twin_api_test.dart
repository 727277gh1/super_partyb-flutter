import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// `TwinApi` 的契约测试。
///
/// ## 这个测试防的是什么
///
/// 1. **前缀**：全部走 `/me/twin/*`（不是 `/api/me/twin/*`）。写错前缀服务端 404，
///    而页面会把它降级成空列表——看起来像「还没探索过」。
/// 2. **4xx 不抛 `DioException`**：`createDio` 的 `validateStatus` 放行 4xx，故
///    `Future<void>` 的归档必须显式查状态码，否则「删别人的记录得到的 404」会被
///    当成功。
/// 3. **门控字段随响应返回**：`available` / `send_enabled` 只在服务端，客户端不得
///    从「列表为空」推断可用性。
/// 4. **写请求体只带该带的键**：`target_group_id` 只在 `continue` 时发；
///    `cadence_seconds` / `expires_at` 只在显式传入时发（服务端对省略有缺省语义，
///    传 0 或空串会被判 400）。
void main() {
  late Dio dio;
  late DioAdapter adapter;
  late TwinApi api;

  setUp(() {
    dio = createDio(baseUrl: 'https://api.test/pba');
    adapter = DioAdapter(dio: dio);
    api = TwinApi(dio);
  });

  Map<String, dynamic> settingsJson({
    bool available = true,
    bool enabled = false,
  }) => {
    'available': available,
    'enabled': enabled,
    'daily_limit': 3,
    'active_limit': 1,
  };

  Map<String, dynamic> explorationJson({
    String id = 'exp_1',
    String status = 'trial_ready',
  }) => {
    'id': id,
    'user_id': 'usr_1',
    'topic_key': 'weekly-report',
    'question': '要不要每周自动汇总一次？',
    'reason': '你最近三次都提到周报',
    'deliverable': '一份周报草稿',
    'status': status,
    'step_count': 4,
    'token_used': 1200,
    'budget_limit': 5000,
    'created_at': '2026-12-01T10:00:00Z',
    'updated_at': '2026-12-02T10:00:00Z',
  };

  group('settings', () {
    test('GET /me/twin/settings（前缀是 /me 不是 /api/me）', () async {
      adapter.onGet(
        '/me/twin/settings',
        (server) => server.reply(200, settingsJson()),
      );

      final s = await api.getSettings();
      expect(s.available, isTrue);
      expect(s.enabled, isFalse);
      expect(s.dailyLimit, 3);
      expect(s.activeLimit, 1);
    });

    test('PUT /me/twin/settings 只发 enabled，返回回读值', () async {
      adapter.onPut(
        '/me/twin/settings',
        (server) => server.reply(200, settingsJson(enabled: true)),
        data: {'enabled': true},
      );

      final s = await api.setEnabled(true);
      expect(s.enabled, isTrue);
    });

    test('PUT /me/twin/profile/settings 只发 enabled，返回回读值', () async {
      adapter.onPut(
        '/me/twin/profile/settings',
        (server) => server.reply(200, {
          ...settingsJson(),
          'profile_available': true,
          'profile_enabled': true,
        }),
        data: {'enabled': true},
      );

      final s = await api.setProfileEnabled(true);
      expect(s.profileEnabled, isTrue);
    });

    test('PUT /me/twin/group-matching/settings 只发 enabled，返回回读值', () async {
      adapter.onPut(
        '/me/twin/group-matching/settings',
        (server) => server.reply(200, {
          ...settingsJson(),
          'match_user_groups_enabled': true,
        }),
        data: {'enabled': true},
      );

      final s = await api.setMatchUserGroupsEnabled(true);
      expect(s.matchUserGroupsEnabled, isTrue);
    });

    test('部署未开时开开关 → 503 抛 HttpError 且文案取自 body', () async {
      adapter.onPut(
        '/me/twin/settings',
        (server) => server.reply(503, {'error': '孪生探索未启用'}),
        data: {'enabled': true},
      );

      await expectLater(
        api.setEnabled(true),
        throwsA(
          isA<HttpError>()
              .having((e) => e.statusCode, 'statusCode', 503)
              .having((e) => e.message, 'message', '孪生探索未启用'),
        ),
      );
    });
  });

  group('explorations', () {
    test('listExplorations 默认带 limit，不带空 status', () async {
      adapter.onGet(
        '/me/twin/explorations',
        (server) => server.reply(200, {
          'items': [explorationJson()],
          'available': true,
        }),
        queryParameters: {'limit': 50},
      );

      final page = await api.listExplorations();
      expect(page.available, isTrue);
      expect(page.items, hasLength(1));
      expect(page.items.single.status, TwinStatus.trialReady);
    });

    test('status 过滤按 wire 值发送，limit 只在 > 0 时出现', () async {
      adapter.onGet(
        '/me/twin/explorations',
        (server) =>
            server.reply(200, {'items': <dynamic>[], 'available': false}),
        queryParameters: {'status': 'proposed'},
      );

      final page = await api.listExplorations(status: 'proposed', limit: 0);
      expect(page.available, isFalse);
      expect(page.items, isEmpty);
    });

    test('getExploration 带 evidence/variants', () async {
      adapter.onGet(
        '/me/twin/explorations/exp_1',
        (server) => server.reply(200, {
          ...explorationJson(),
          'evidence': [
            {'id': 'ev_1', 'kind': 'interest', 'text': '提过三次'},
          ],
          'variants': [
            {'id': 'var_1', 'status': 'completed', 'token_used': 900},
          ],
        }),
      );

      final e = await api.getExploration('exp_1');
      expect(e.evidence.single.kind, 'interest');
      expect(e.variants.single.tokenUsed, 900);
    });

    test('id 做 URL 编码（防路径穿越）', () async {
      adapter.onGet(
        '/me/twin/explorations/exp%2F1',
        (server) => server.reply(200, explorationJson(id: 'exp/1')),
      );

      final e = await api.getExploration('exp/1');
      expect(e.id, 'exp/1');
    });
  });

  group('decision', () {
    test('continue 且 trial_ready 时带 target_group_id', () async {
      adapter.onPost(
        '/me/twin/explorations/exp_1/decision',
        (server) => server.reply(200, {
          'id': 'exp_1',
          'status': 'handed_off',
          'handed_off_group_id': 'grp_main',
          'handed_off_turn_id': 'turn_9',
        }),
        data: {'decision': 'continue', 'target_group_id': 'grp_main'},
      );

      final r = await api.decideExploration(
        'exp_1',
        decision: TwinDecision.continueTrial,
        targetGroupId: 'grp_main',
      );
      expect(r.status, 'handed_off');
      expect(r.handedOffGroupId, 'grp_main');
      expect(r.handedOffTurnId, 'turn_9');
    });

    test('dismiss 不带 target_group_id（空串不发送）', () async {
      adapter.onPost(
        '/me/twin/explorations/exp_1/decision',
        (server) => server.reply(200, {'id': 'exp_1', 'status': 'dismissed'}),
        data: {'decision': 'dismiss'},
      );

      final r = await api.decideExploration(
        'exp_1',
        decision: TwinDecision.dismiss,
      );
      expect(r.status, 'dismissed');
    });

    test('400 无效入参抛 HttpError', () async {
      adapter.onPost(
        '/me/twin/explorations/exp_1/decision',
        (server) => server.reply(400, {'error': '决策数据格式无效'}),
        data: {'decision': 'bogus'},
      );

      await expectLater(
        api.decideExploration('exp_1', decision: 'bogus'),
        throwsA(
          isA<HttpError>().having((e) => e.statusCode, 'statusCode', 400),
        ),
      );
    });
  });

  group('watch', () {
    test('createWatch 只发 target_group_id（cadence/expires 省略）', () async {
      adapter.onPost(
        '/me/twin/explorations/exp_1/watch',
        (server) => server.reply(200, {
          'id': 'w_1',
          'exploration_id': 'exp_1',
          'topic_key': 'weekly-report',
          'group_id': 'grp_1',
          'trigger_type': 'cadence',
          'trigger_config': {
            'cadence': {'initial_seconds': 3600},
          },
          'status': 'active',
        }),
        data: {'target_group_id': 'grp_1'},
      );

      final w = await api.createWatch('exp_1', targetGroupId: 'grp_1');
      expect(w.groupId, 'grp_1');
      expect(w.cadenceSeconds, 3600);
      expect(w.existing, isFalse);
    });

    test('createWatch 带 cadence 与 expires_at（UTC ISO8601）', () async {
      final expires = DateTime.utc(2027, 1, 1);
      adapter.onPost(
        '/me/twin/explorations/exp_1/watch',
        (server) => server.reply(200, {'id': 'w_2', 'existing': true}),
        data: {
          'target_group_id': 'grp_1',
          'cadence_seconds': 7200,
          'expires_at': '2027-01-01T00:00:00.000Z',
        },
      );

      final w = await api.createWatch(
        'exp_1',
        targetGroupId: 'grp_1',
        cadenceSeconds: 7200,
        expiresAt: expires,
      );
      expect(w.existing, isTrue);
    });

    test('listWatches 拆 {items: [...]}', () async {
      adapter.onGet(
        '/me/twin/watch',
        (server) => server.reply(200, {
          'items': [
            {'id': 'w_1', 'status': 'active'},
            {'id': 'w_2', 'status': 'archived'},
          ],
        }),
      );

      final items = await api.listWatches();
      expect(items, hasLength(2));
      expect(items.first.status, 'active');
    });

    test('archiveWatch 404 抛 HttpError 而不是静默成功', () async {
      adapter.onDelete(
        '/me/twin/watch/w_other',
        (server) => server.reply(404, {'error': '记录不存在'}),
      );

      await expectLater(
        api.archiveWatch('w_other'),
        throwsA(
          isA<HttpError>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
    });
  });

  group('profile / episodes', () {
    test('listProfileItems 默认 status=active + limit=100', () async {
      adapter.onGet(
        '/me/twin/profile/items',
        (server) => server.reply(200, {
          'items': [
            {
              'id': 'p_1',
              'kind': 'preference',
              'value': '偏好中文回复',
              'confidence': 0.8,
              'evidence_quote': '以后都用中文',
              'evidence_count': 2,
            },
          ],
        }),
        queryParameters: {'status': 'active', 'limit': 100},
      );

      final items = await api.listProfileItems();
      expect(items.single.kind, TwinProfileKind.preference);
      expect(items.single.evidenceCount, 2);
    });

    test('kind 过滤按 wire 值发送', () async {
      adapter.onGet(
        '/me/twin/profile/items',
        (server) => server.reply(200, {'items': <dynamic>[]}),
        queryParameters: {'kind': 'style', 'status': 'active', 'limit': 50},
      );

      final items = await api.listProfileItems(kind: 'style', limit: 50);
      expect(items, isEmpty);
    });

    test('archiveProfileItem / archiveEpisode 打对路径', () async {
      adapter.onDelete(
        '/me/twin/profile/items/p_1',
        (server) => server.reply(200, {'status': 'archived'}),
      );
      adapter.onDelete(
        '/me/twin/profile/episodes/ep_1',
        (server) => server.reply(200, {'status': 'archived'}),
      );

      await api.archiveProfileItem('p_1');
      await api.archiveEpisode('ep_1');
    });

    test('listEpisodes 默认 status=active + limit=50', () async {
      adapter.onGet(
        '/me/twin/profile/episodes',
        (server) => server.reply(200, {
          'items': [
            {
              'id': 'ep_1',
              'situation': '同事问排期',
              'choice': '先给区间',
              'occurred_at': '2026-12-01T10:00:00Z',
              'evidence_quote': '我给个大概时间',
              'confidence': 0.7,
            },
          ],
        }),
        queryParameters: {'status': 'active', 'limit': 50},
      );

      final items = await api.listEpisodes();
      expect(items.single.choice, '先给区间');
    });
  });

  group('delegations / audit', () {
    test('listDelegations 返回整页（含 available/send_enabled/disclosure）', () async {
      adapter.onGet(
        '/me/twin/delegations',
        (server) => server.reply(200, {
          'items': [
            {
              'id': 'del_1',
              'domain': 'email',
              'action': 'send',
              'channel': 'wecom',
              'expires_at': '2027-01-01T00:00:00Z',
              'status': 'active',
              'basis_ref': '用户明确要求',
              'version': 1,
            },
          ],
          'available': true,
          'send_enabled': false,
          'disclosure': {'version': 1, 'text': '本消息由你的孪生代发'},
        }),
        queryParameters: {'status': 'active', 'limit': 50},
      );

      final page = await api.listDelegations();
      expect(page.available, isTrue);
      expect(page.sendEnabled, isFalse);
      expect(page.disclosure?.text, '本消息由你的孪生代发');
      expect(page.items.single.isActive, isTrue);
    });

    test('createDelegation 必填字段 + 可选 conditions/scope_group_id', () async {
      adapter.onPost(
        '/me/twin/delegations',
        (server) => server.reply(200, {
          'id': 'del_2',
          'domain': 'email',
          'action': 'send',
          'channel': 'wecom',
          'conditions': {'max_per_day': '1'},
          'scope_group_id': 'grp_1',
          'expires_at': '2027-01-01T00:00:00Z',
          'status': 'active',
          'basis_ref': '用户明确要求',
          'version': 1,
        }),
        data: {
          'domain': 'email',
          'action': 'send',
          'channel': 'wecom',
          'expires_at': '2027-01-01T00:00:00.000Z',
          'basis_ref': '用户明确要求',
          'conditions': {'max_per_day': '1'},
          'scope_group_id': 'grp_1',
        },
      );

      final d = await api.createDelegation(
        domain: 'email',
        action: 'send',
        channel: 'wecom',
        expiresAt: DateTime.utc(2027, 1, 1),
        basisRef: '用户明确要求',
        conditions: {'max_per_day': '1'},
        scopeGroupId: 'grp_1',
      );
      expect(d.id, 'del_2');
      expect(d.conditions['max_per_day'], '1');
    });

    test('createDelegation 空 conditions 不发该键', () async {
      adapter.onPost(
        '/me/twin/delegations',
        (server) => server.reply(200, {'id': 'del_3', 'status': 'active'}),
        data: {
          'domain': 'email',
          'action': 'send',
          'channel': 'wecom',
          'expires_at': '2027-01-01T00:00:00.000Z',
          'basis_ref': '用户明确要求',
        },
      );

      await api.createDelegation(
        domain: 'email',
        action: 'send',
        channel: 'wecom',
        expiresAt: DateTime.utc(2027, 1, 1),
        basisRef: '用户明确要求',
        conditions: const {},
      );
    });

    test('createDelegation 未启用 → 503', () async {
      adapter.onPost(
        '/me/twin/delegations',
        (server) => server.reply(503, {'error': '孪生委托未启用'}),
        data: Matchers.any,
      );

      await expectLater(
        api.createDelegation(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          expiresAt: DateTime.utc(2027, 1, 1),
          basisRef: 'x',
        ),
        throwsA(
          isA<HttpError>()
              .having((e) => e.statusCode, 'statusCode', 503)
              .having((e) => e.message, 'message', '孪生委托未启用'),
        ),
      );
    });

    test('revokeDelegation 返回撤销后的对象（幂等重放同样 200）', () async {
      adapter.onDelete(
        '/me/twin/delegations/del_1',
        (server) => server.reply(200, {
          'id': 'del_1',
          'status': 'revoked',
          'version': 2,
          'revoked_at': '2026-12-02T10:00:00Z',
        }),
      );

      final d = await api.revokeDelegation('del_1');
      expect(d.isActive, isFalse);
      expect(d.revokedAt, isNotNull);
    });

    test('listAudit 带 limit', () async {
      adapter.onGet(
        '/me/twin/audit',
        (server) => server.reply(200, {
          'items': [
            {
              'id': 'aud_1',
              'outcome': 'denied',
              'reason': 'no active delegation',
              'disclosure_version': 1,
              'domain': 'email',
              'action': 'send',
              'channel': 'wecom',
              'idempotency_key': 'idem_1',
              'created_at': '2026-12-01T10:00:00Z',
            },
          ],
        }),
        queryParameters: {'limit': 20},
      );

      final items = await api.listAudit();
      expect(items.single.outcome, TwinAuditOutcome.denied);
    });
  });

  group('autonomy preferences', () {
    test('只读端点打 /me/autonomy/preferences 并带 limit', () async {
      adapter.onGet(
        '/me/autonomy/preferences',
        (server) => server.reply(200, {
          'items': [
            {
              'id': 'pref_1',
              'scope': {'type': 'user'},
              'subject': {
                'work_kind': 'twin_exploration',
                'target_key': 'weekly-report',
              },
              'dimension': 'relevance',
              'direction': 1,
              'strength': 0.5,
              'status': 'active',
              'evidence_count': 1,
              'updated_at': '2026-12-01T10:00:00Z',
            },
          ],
          'data_version': 7,
          'available': true,
        }),
        queryParameters: {'limit': 50},
      );

      final page = await api.listAutonomyPreferences();
      expect(page.available, isTrue);
      expect(page.dataVersion, 7);
      expect(page.items.single.dimension, 'relevance');
    });
  });
}
