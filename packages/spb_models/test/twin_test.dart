import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// 用户孪生（`/me/twin/*`）契约测试。
///
/// ## 这个测试防的是什么
///
/// 1. **snake_case 直读**：孪生侧是手写 Go struct（`json:"snake_case"`），没有
///    `sql.NullString` 形态。若误照 `memory.dart` 去读 camelCase，所有字段都会
///    静默变成空值——页面显示「没有问题、没有证据」而实际有数据。
/// 2. **未知枚举不崩**：状态/kind/outcome 都是闭集，但服务端加一个值不该让解析
///    抛异常或让条目消失。故枚举保留原字符串。
/// 3. **零值时间不是数据**：Go `time.Time{}` 序列化成 `0001-01-01T00:00:00Z`，
///    当成有效时间会让界面显示公元 1 年。
/// 4. **`trigger_config` / `conditions` 透传**：缺失/null/非对象都要归一成空 Map，
///    已知子字段（`stop.expires_at` / `cadence.initial_seconds`）能读出来。
void main() {
  group('TwinSettings', () {
    test('读 available/enabled/预算', () {
      final s = TwinSettings.fromJson(const {
        'available': true,
        'enabled': true,
        'profile_available': true,
        'profile_enabled': true,
        'match_user_groups_enabled': true,
        'daily_limit': 3,
        'active_limit': 1,
      });
      expect(s.available, isTrue);
      expect(s.enabled, isTrue);
      expect(s.profileAvailable, isTrue);
      expect(s.profileEnabled, isTrue);
      expect(s.matchUserGroupsEnabled, isTrue);
      expect(s.dailyLimit, 3);
      expect(s.activeLimit, 1);
    });

    test('空对象 = 不可用 + 关闭（缺省方向保守）', () {
      final s = TwinSettings.fromJson(const {});
      expect(s.available, isFalse);
      expect(s.enabled, isFalse);
      expect(s.profileAvailable, isFalse);
      expect(s.profileEnabled, isFalse);
      expect(s.matchUserGroupsEnabled, isFalse);
      expect(s.dailyLimit, 0);
      expect(s.activeLimit, 0);
    });
  });

  group('TwinExploration', () {
    Map<String, dynamic> explorationJson() => {
      'id': 'exp_1',
      'user_id': 'usr_1',
      'topic_key': 'weekly-report',
      'question': '要不要每周自动汇总一次？',
      'reason': '你最近三次都提到周报',
      'deliverable': '一份周报草稿',
      'status': 'trial_ready',
      'source_kind': 'dynamic_candidate',
      'source_id': 'cand_1',
      'agent_id': 'agent_1',
      'agent_name': '助理',
      'exploration_group_id': 'grp_exp',
      'schedule_id': 'sch_1',
      'root_turn_id': 'turn_1',
      'step_count': 4,
      'token_used': 1200,
      'budget_limit': 5000,
      'result_ref': 'ufs://x',
      'result_summary': '已跑通一版',
      'handed_off_group_id': 'grp_main',
      'handed_off_turn_id': 'turn_2',
      'decision_feedback_id': 'fb_1',
      'last_error': '',
      'expires_at': '2026-12-31T00:00:00Z',
      'created_at': '2026-12-01T10:00:00Z',
      'updated_at': '2026-12-02T10:00:00Z',
      'evidence': [
        {
          'id': 'ev_1',
          'kind': 'interest',
          'title': '周报',
          'text': '你提过三次',
          'at': '2026-11-30T10:00:00Z',
        },
        {'id': 'ev_2', 'kind': 'memory', 'unavailable': true},
      ],
      'variants': [
        {
          'id': 'var_1',
          'exploration_id': 'exp_1',
          'agent_name': '助理',
          'status': 'completed',
          'result_summary': '一版草稿',
          'token_used': 900,
          'created_at': '2026-12-01T11:00:00Z',
          'updated_at': '2026-12-01T12:00:00Z',
        },
      ],
    };

    test('完整对象（列表端点不带 evidence/variants 也能解析）', () {
      final e = TwinExploration.fromJson(explorationJson());
      expect(e.id, 'exp_1');
      expect(e.question, '要不要每周自动汇总一次？');
      expect(e.status, TwinStatus.trialReady);
      expect(e.isTrialReady, isTrue);
      expect(e.agentName, '助理');
      expect(e.stepCount, 4);
      expect(e.tokenUsed, 1200);
      expect(e.budgetLimit, 5000);
      expect(e.handedOffGroupId, 'grp_main');
      expect(e.expiresAt, isNotNull);
      expect(e.evidence, hasLength(2));
      expect(e.evidence.first.kind, 'interest');
      expect(e.evidence.first.at, isNotNull);
      expect(e.evidence.last.unavailable, isTrue);
      expect(e.variants, hasLength(1));
      expect(e.variants.single.status, 'completed');
      expect(e.variants.single.tokenUsed, 900);
    });

    test('列表形状（无 evidence/variants）不报错', () {
      final json = explorationJson()
        ..remove('evidence')
        ..remove('variants');
      final e = TwinExploration.fromJson(json);
      expect(e.evidence, isEmpty);
      expect(e.variants, isEmpty);
    });

    test('未知状态保留原字符串（不做穷尽断言）', () {
      final e = TwinExploration.fromJson(
        explorationJson()..['status'] = 'quarantined',
      );
      expect(e.status, 'quarantined');
      expect(e.isTrialReady, isFalse);
    });

    test('缺字段回落默认值，零值时间视为无值', () {
      final e = TwinExploration.fromJson(const {
        'id': 'exp_2',
        'status': 'proposed',
        'created_at': '0001-01-01T00:00:00Z',
      });
      expect(e.question, '');
      expect(e.stepCount, 0);
      expect(e.createdAt, isNull);
      expect(e.evidence, isEmpty);
    });
  });

  group('TwinDecisionResult', () {
    test('交接字段可缺省', () {
      final r = TwinDecisionResult.fromJson(const {
        'id': 'exp_1',
        'status': 'dismissed',
      });
      expect(r.status, 'dismissed');
      expect(r.handedOffGroupId, '');
      expect(r.handedOffTurnId, '');
    });
  });

  group('TwinProfileItem / TwinEpisode', () {
    test('画像项：confidence 接受 int 与 double', () {
      final a = TwinProfileItem.fromJson(const {
        'id': 'p_1',
        'kind': 'style',
        'value': '喜欢先结论后细节',
        'confidence': 1,
        'evidence_quote': '直接说结论',
        'evidence_count': 3,
        'last_reinforced_at': '2026-12-01T10:00:00Z',
        'created_at': '2026-11-01T10:00:00Z',
      });
      expect(a.kind, TwinProfileKind.style);
      expect(a.confidence, 1.0);
      expect(a.evidenceCount, 3);
      expect(a.lastReinforcedAt, isNotNull);

      final b = TwinProfileItem.fromJson(const {
        'id': 'p_2',
        'kind': 'trait',
        'value': 'x',
        'confidence': 0.42,
      });
      expect(b.confidence, 0.42);
      expect(b.kind, TwinProfileKind.trait);
    });

    test('未知 kind 原样保留', () {
      final p = TwinProfileItem.fromJson(const {
        'id': 'p_3',
        'kind': 'aesthetic',
        'value': 'v',
      });
      expect(p.kind, 'aesthetic');
    });

    test('经历：可选 reason/outcome 缺省为空串', () {
      final e = TwinEpisode.fromJson(const {
        'id': 'ep_1',
        'situation': '同事问排期',
        'choice': '先给区间再细化',
        'occurred_at': '2026-12-01T10:00:00Z',
        'evidence_quote': '我给个大概时间',
        'confidence': 0.7,
      });
      expect(e.situation, '同事问排期');
      expect(e.reason, '');
      expect(e.outcome, '');
      expect(e.occurredAt, isNotNull);
      expect(e.confidence, 0.7);
    });
  });

  group('TwinWatch', () {
    test('trigger_config 的已知子字段可读', () {
      final w = TwinWatch.fromJson(const {
        'id': 'w_1',
        'exploration_id': 'exp_1',
        'topic_key': 'weekly-report',
        'group_id': 'grp_1',
        'trigger_type': 'cadence',
        'trigger_config': {
          'trigger_type': 'cadence',
          'cadence': {'initial_seconds': 7200},
          'stop': {'expires_at': '2027-01-01T00:00:00Z'},
        },
        'next_fire_at': '2026-12-03T10:00:00Z',
        'status': 'active',
        'created_at': '2026-12-01T10:00:00Z',
        'existing': true,
      });
      expect(w.cadenceSeconds, 7200);
      expect(w.expiresAt, isNotNull);
      expect(w.nextFireAt, isNotNull);
      expect(w.existing, isTrue);
      expect(w.status, 'active');
    });

    test('trigger_config 为 null 时归一为空 Map', () {
      final w = TwinWatch.fromJson(const {'id': 'w_2', 'trigger_config': null});
      expect(w.triggerConfig, isEmpty);
      expect(w.cadenceSeconds, isNull);
      expect(w.expiresAt, isNull);
      expect(w.existing, isFalse);
    });
  });

  group('TwinDelegation / TwinDelegationPage', () {
    test('conditions 为 null 归一为空 Map，状态可判断', () {
      final d = TwinDelegation.fromJson(const {
        'id': 'del_1',
        'domain': 'email',
        'action': 'send',
        'channel': 'wecom',
        'conditions': null,
        'expires_at': '2027-01-01T00:00:00Z',
        'status': 'active',
        'basis_ref': '用户 2026-12-01 明确要求',
        'version': 1,
        'created_at': '2026-12-01T10:00:00Z',
        'updated_at': '2026-12-01T10:00:00Z',
      });
      expect(d.conditions, isEmpty);
      expect(d.isActive, isTrue);
      expect(d.basisRef, '用户 2026-12-01 明确要求');
      expect(d.expiresAt, isNotNull);
    });

    test('整页响应带三个门控字段与 disclosure', () {
      final page = TwinDelegationPage.fromJson(const {
        'items': [
          {'id': 'del_1', 'status': 'revoked'},
        ],
        'available': true,
        'send_enabled': false,
        'disclosure': {'version': 2, 'text': '本消息由你的孪生代发'},
      });
      expect(page.items, hasLength(1));
      expect(page.items.single.isActive, isFalse);
      expect(page.available, isTrue);
      expect(page.sendEnabled, isFalse);
      expect(page.disclosure?.version, 2);
      expect(page.disclosure?.text, '本消息由你的孪生代发');
    });

    test('缺门控字段时按不可用处理', () {
      final page = TwinDelegationPage.fromJson(const {'items': <dynamic>[]});
      expect(page.available, isFalse);
      expect(page.sendEnabled, isFalse);
      expect(page.disclosure, isNull);
    });
  });

  group('TwinAuditEntry', () {
    test('outcome 与 detail_json 原样保留', () {
      final a = TwinAuditEntry.fromJson(const {
        'id': 'aud_1',
        'delegation_id': 'del_1',
        'disclosure_version': 2,
        'domain': 'email',
        'action': 'send',
        'channel': 'wecom',
        'target_ref': 'thread-9',
        'outcome': 'draft',
        'reason': 'send disabled',
        'detail_json': '{"internal":"x"}',
        'idempotency_key': 'idem_1',
        'created_at': '2026-12-01T10:00:00Z',
      });
      expect(a.outcome, TwinAuditOutcome.draft);
      expect(a.detailJson, '{"internal":"x"}');
      expect(a.idempotencyKey, 'idem_1');
      expect(a.createdAt, isNotNull);
    });

    test('未知 outcome 不崩', () {
      final a = TwinAuditEntry.fromJson(const {
        'id': 'aud_2',
        'outcome': 'rate_limited',
      });
      expect(a.outcome, 'rate_limited');
    });
  });

  group('AutonomyPreference', () {
    test('嵌套 scope/subject 扁平化读取', () {
      final p = AutonomyPreference.fromJson(const {
        'id': 'pref_1',
        'scope': {'type': 'group', 'group_id': 'grp_1'},
        'subject': {'work_kind': 'twin_exploration', 'target_key': 'weekly'},
        'dimension': 'relevance',
        'direction': -1,
        'strength': 0.6,
        'status': 'active',
        'evidence_count': 2,
        'updated_at': '2026-12-01T10:00:00Z',
      });
      expect(p.scopeType, 'group');
      expect(p.scopeGroupId, 'grp_1');
      expect(p.workKind, 'twin_exploration');
      expect(p.targetKey, 'weekly');
      expect(p.dimension, 'relevance');
      expect(p.direction, -1);
      expect(p.strength, 0.6);
      expect(p.updatedAt, isNotNull);
    });

    test('整页响应缺 available 时为 false', () {
      final page = AutonomyPreferencePage.fromJson(const {
        'items': <dynamic>[],
      });
      expect(page.available, isFalse);
      expect(page.dataVersion, 0);
      expect(page.items, isEmpty);
    });
  });

  group('UserPreferences 的孪生推送字段', () {
    test('缺省关 + 可用性缺省 true（避免加载中闪「已停用」）', () {
      final prefs = UserPreferences.fromJson(const {});
      expect(prefs.twinPushEnabled, isFalse);
      expect(prefs.twinPushAvailable, isTrue);
    });

    test('显式下发时按响应解析', () {
      final on = UserPreferences.fromJson(const {
        'twin_push_enabled': true,
        'twin_push_available': true,
      });
      expect(on.twinPushEnabled, isTrue);
      expect(on.twinPushAvailable, isTrue);

      final off = UserPreferences.fromJson(const {
        'twin_push_enabled': true,
        'twin_push_available': false,
      });
      expect(off.twinPushEnabled, isTrue);
      expect(off.twinPushAvailable, isFalse);
    });
  });
}
