import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';

/// 用户孪生（Twin）页的交互契约。
///
/// 页面只收回调（HTTP 归装配层），故这里不需要 HTTP mock——验证的是：
///
/// 1. **可用性只信服务端**：`available=false` 时保留卡片、置灰开关并说明原因，
///    不隐藏整块、不假装保存成功；
/// 2. **写失败回滚**：拨动开关失败后开关回到原值，错误文案取服务端 `error`
///    （`HTTP 503` 这种通用串不直接给用户看）；
/// 3. **决策门控**：`continue` 只在 `trial_ready` 时带 `target_group_id`，
///    非 `trial_ready` 的详情不展示目标会话选择器；
/// 4. **表单校验在领域层**：间隔越界/缺必填/条件非法时不发请求，错误就地显示；
/// 5. **写后重取**：归档/撤销/决策成功后重新加载，不做本地假删。
void main() {
  TwinExploration exploration({
    String id = 'exp_1',
    String status = TwinStatus.trialReady,
    String question = '要不要每周自动汇总一次？',
  }) => TwinExploration(
    id: id,
    status: status,
    question: question,
    reason: '你最近三次都提到周报',
    topicKey: 'weekly-report',
    createdAt: DateTime(2026, 12, 1),
  );

  Future<void> pumpPage(
    WidgetTester tester, {
    TwinLoadSettings? loadSettings,
    TwinLoadPreferences? loadPreferences,
    TwinLoadExplorations? loadExplorations,
    TwinLoadExploration? loadExploration,
    TwinDecide? decide,
    TwinSetEnabled? setEnabled,
    TwinSetPushEnabled? setPushEnabled,
    TwinLoadProfileItems? loadProfileItems,
    TwinArchive? archiveProfileItem,
    TwinLoadEpisodes? loadEpisodes,
    TwinArchive? archiveEpisode,
    TwinLoadWatches? loadWatches,
    TwinCreateWatch? createWatch,
    TwinArchive? archiveWatch,
    TwinLoadDelegations? loadDelegations,
    TwinCreateDelegation? createDelegation,
    TwinRevokeDelegation? revokeDelegation,
    TwinLoadAudit? loadAudit,
    TwinLoadAutonomyPreferences? loadAutonomyPreferences,
    TwinLoadGroups? loadGroups,
    Size size = const Size(1000, 1600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: SpbTheme.light(),
        home: TwinPage(
          loadSettings:
              loadSettings ??
              () async => const TwinSettings(
                available: true,
                enabled: false,
                dailyLimit: 3,
                activeLimit: 1,
              ),
          loadPreferences:
              loadPreferences ??
              () async => const UserPreferences(twinPushEnabled: false),
          loadExplorations:
              loadExplorations ??
              () async => const TwinExplorationPage(items: [], available: true),
          loadGroups: loadGroups ?? () async => const [],
          loadExploration: loadExploration,
          decide: decide,
          setEnabled: setEnabled,
          setPushEnabled: setPushEnabled,
          loadProfileItems: loadProfileItems,
          archiveProfileItem: archiveProfileItem,
          loadEpisodes: loadEpisodes,
          archiveEpisode: archiveEpisode,
          loadWatches: loadWatches,
          createWatch: createWatch,
          archiveWatch: archiveWatch,
          loadDelegations: loadDelegations,
          createDelegation: createDelegation,
          revokeDelegation: revokeDelegation,
          loadAudit: loadAudit,
          loadAutonomyPreferences: loadAutonomyPreferences,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('开关与可用性（P2）', () {
    testWidgets('首屏按服务端值渲染开关与预算', (tester) async {
      await pumpPage(tester);
      expect(find.text('用户孪生'), findsOneWidget);
      expect(find.byKey(const ValueKey('twin-settings-card')), findsOneWidget);
      expect(find.text('允许孪生探索'), findsOneWidget);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('twin-enabled-switch')),
            )
            .value,
        isFalse,
        reason: '开关值必须来自服务端回读的 enabled，不做本地乐观写',
      );
      expect(find.textContaining('每日最多 3 次探索'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('twin-unavailable')),
        findsNothing,
        reason: 'available=true 时不该显示「本部署尚未启用」',
      );
    });

    testWidgets('available=false：保留卡片、开关置灰并说明原因', (tester) async {
      await pumpPage(
        tester,
        loadSettings: () async =>
            const TwinSettings(available: false, enabled: false),
      );

      expect(find.byKey(const ValueKey('twin-unavailable')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('twin-settings-card')),
        findsOneWidget,
        reason: '不可用时不隐藏整块设置（用户设置要保留）',
      );
      final sw = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('twin-enabled-switch')),
      );
      expect(sw.onChanged, isNull, reason: '部署未开时开关必须置灰');
    });

    testWidgets('拨动探索开关成功 → 用回读值更新', (tester) async {
      var calls = 0;
      await pumpPage(
        tester,
        setEnabled: (enabled) async {
          calls++;
          return TwinSettings(available: true, enabled: enabled);
        },
      );

      await tester.tap(find.byKey(const ValueKey('twin-enabled-switch')));
      await tester.pumpAndSettle();

      expect(calls, 1);
      expect(find.text('已开启'), findsOneWidget);
    });

    testWidgets('拨动失败 → 回滚原状态并显示服务端 error（不是 HTTP 503）', (tester) async {
      await pumpPage(
        tester,
        setEnabled: (enabled) async =>
            throw const HttpError(503, 'HTTP 503', body: '{error: 孪生探索未启用}'),
      );

      await tester.tap(find.byKey(const ValueKey('twin-enabled-switch')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('twin-enabled-switch')),
            )
            .value,
        isFalse,
        reason: '拨动失败必须回滚，不能把开关留在用户以为成功的位置',
      );
      expect(find.text('孪生探索未启用'), findsOneWidget);
      expect(
        find.text('HTTP 503'),
        findsNothing,
        reason: '通用 HTTP 5xx 不该直接展示给用户',
      );
    });

    testWidgets('推送开关：不可用时置灰，可用时写 /me/preferences', (tester) async {
      await pumpPage(
        tester,
        loadPreferences: () async => const UserPreferences(
          twinPushEnabled: false,
          twinPushAvailable: false,
        ),
        setPushEnabled: (enabled) async =>
            UserPreferences(twinPushEnabled: enabled),
      );
      final sw = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('twin-push-switch')),
      );
      expect(sw.onChanged, isNull);
      expect(find.textContaining('推送开关暂不可用'), findsOneWidget);
    });

    testWidgets('推送开关可用时拨动会调用 setPushEnabled', (tester) async {
      final calls = <bool>[];
      await pumpPage(
        tester,
        setPushEnabled: (enabled) async {
          calls.add(enabled);
          return UserPreferences(twinPushEnabled: enabled);
        },
      );

      await tester.tap(find.byKey(const ValueKey('twin-push-switch')));
      await tester.pumpAndSettle();

      expect(calls, [true]);
    });
  });

  group('探索收件箱与决策（P3）', () {
    testWidgets('筛选 chip 带计数，切换只改可见集合', (tester) async {
      await pumpPage(
        tester,
        loadExplorations: () async => TwinExplorationPage(
          available: true,
          items: [
            exploration(id: 'exp_1', status: TwinStatus.trialReady),
            exploration(
              id: 'exp_2',
              status: TwinStatus.running,
              question: '另一个探索',
            ),
            exploration(
              id: 'exp_3',
              status: TwinStatus.dismissed,
              question: '已忽略的探索',
            ),
          ],
        ),
      );

      expect(find.text('全部 3'), findsOneWidget);
      expect(find.text('待处理 1'), findsOneWidget);
      expect(find.text('进行中 1'), findsOneWidget);
      expect(find.text('已结束 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('twin-filter-running')));
      await tester.pumpAndSettle();

      expect(find.text('另一个探索'), findsOneWidget);
      expect(find.text('要不要每周自动汇总一次？'), findsNothing);
    });

    testWidgets('点条目打开详情，展示证据与变体；dismiss 不带目标群', (tester) async {
      final decisions = <Map<String, String>>[];
      await pumpPage(
        tester,
        loadExplorations: () async => TwinExplorationPage(
          available: true,
          items: [exploration(status: TwinStatus.proposed)],
        ),
        loadExploration: (id) async => TwinExploration(
          id: id,
          status: TwinStatus.proposed,
          question: '要不要每周自动汇总一次？',
          reason: '你最近三次都提到周报',
          deliverable: '一份周报草稿',
          evidence: const [
            TwinEvidence(id: 'ev_1', kind: 'interest', text: '你提过三次'),
            TwinEvidence(id: 'ev_2', kind: 'memory', unavailable: true),
          ],
          variants: const [
            TwinVariant(
              id: 'var_1',
              agentName: '助理',
              status: 'completed',
              resultSummary: '一版草稿',
              tokenUsed: 900,
            ),
          ],
        ),
        decide: (id, {required decision, String targetGroupId = ''}) async {
          decisions.add({
            'id': id,
            'decision': decision,
            'target': targetGroupId,
          });
          return TwinDecisionResult(id: id, status: 'dismissed');
        },
      );

      await tester.tap(find.byKey(const ValueKey('twin-exploration-exp_1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('twin-detail-dialog')), findsOneWidget);
      expect(find.text('你提过三次'), findsOneWidget);
      expect(find.text('该引用已归档、删除或不可用。'), findsOneWidget);
      expect(find.text('一版草稿'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('twin-target-group')),
        findsNothing,
        reason: '非 trial_ready 不展示交接目标选择器',
      );

      await tester.tap(find.byKey(const ValueKey('twin-dismiss')));
      await tester.pumpAndSettle();

      expect(decisions.single['decision'], TwinDecision.dismiss);
      expect(decisions.single['target'], '');
    });

    testWidgets('trial_ready 的「继续跟进」会带所选目标群', (tester) async {
      final decisions = <Map<String, String>>[];
      await pumpPage(
        tester,
        loadExplorations: () async =>
            TwinExplorationPage(available: true, items: [exploration()]),
        loadExploration: (id) async => TwinExploration(
          id: id,
          status: TwinStatus.trialReady,
          question: '要不要每周自动汇总一次？',
          resultSummary: '一版周报草稿',
        ),
        loadGroups: () async => const [
          TwinGroupOption(id: 'grp_1', title: '周报'),
        ],
        decide: (id, {required decision, String targetGroupId = ''}) async {
          decisions.add({'decision': decision, 'target': targetGroupId});
          return TwinDecisionResult(id: id, status: 'handed_off');
        },
      );

      await tester.tap(find.byKey(const ValueKey('twin-exploration-exp_1')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('twin-target-group')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('周报').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('twin-continue')));
      await tester.pumpAndSettle();

      expect(decisions.single['decision'], TwinDecision.continueTrial);
      expect(decisions.single['target'], 'grp_1');
    });

    testWidgets('软偏好只读展示；拉不到时不影响整页', (tester) async {
      await pumpPage(
        tester,
        loadAutonomyPreferences: () async => throw StateError('boom'),
      );
      expect(
        find.byKey(const ValueKey('twin-settings-card')),
        findsOneWidget,
        reason: '软偏好是旁注，失败不该把整页拉进错误态',
      );
      expect(find.text('软偏好'), findsNothing);
    });

    testWidgets('软偏好可用时按维度与方向展示', (tester) async {
      await pumpPage(
        tester,
        loadAutonomyPreferences: () async => const AutonomyPreferencePage(
          available: true,
          items: [
            AutonomyPreference(
              id: 'pref_1',
              scopeType: 'user',
              workKind: 'twin_exploration',
              dimension: 'relevance',
              direction: 1,
              strength: 0.6,
              evidenceCount: 2,
            ),
          ],
        ),
      );
      expect(find.text('相关性 · 偏正向 60%'), findsOneWidget);
      expect(find.textContaining('全部会话 · 2 条依据'), findsOneWidget);
    });
  });

  group('画像与经历（P4）', () {
    testWidgets('kind 筛选触发重取，归档后重取列表', (tester) async {
      final kinds = <String>[];
      var loads = 0;
      final archived = <String>[];
      await pumpPage(
        tester,
        loadProfileItems: ({String kind = ''}) async {
          kinds.add(kind);
          loads++;
          return const [
            TwinProfileItem(
              id: 'p_1',
              kind: TwinProfileKind.preference,
              value: '偏好中文回复',
              evidenceQuote: '以后都用中文',
              evidenceCount: 2,
            ),
          ];
        },
        archiveProfileItem: (id) async => archived.add(id),
        loadEpisodes: () async => [
          TwinEpisode(
            id: 'ep_1',
            situation: '同事问排期',
            choice: '先给区间',
            occurredAt: DateTime(2026, 12, 1),
          ),
        ],
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-profile')));
      await tester.pumpAndSettle();

      expect(find.text('偏好中文回复'), findsOneWidget);
      expect(find.text('同事问排期'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('twin-profile-kind-style')));
      await tester.pumpAndSettle();
      expect(kinds.last, TwinProfileKind.style);

      final before = loads;
      await tester.tap(find.byKey(const ValueKey('twin-profile-archive-p_1')));
      await tester.pumpAndSettle();
      expect(archived, ['p_1']);
      expect(loads, greaterThan(before), reason: '归档成功后要重取列表，不做本地假删');
    });
  });

  group('关注（P4）', () {
    testWidgets('间隔越界就地报错且不发请求；合法时带参数创建', (tester) async {
      final created = <Map<String, Object?>>[];
      await pumpPage(
        tester,
        loadWatches: () async => const [],
        loadExplorations: () async => TwinExplorationPage(
          available: true,
          items: [exploration(id: 'exp_1', status: TwinStatus.accepted)],
        ),
        loadGroups: () async => const [
          TwinGroupOption(id: 'grp_1', title: '周报'),
        ],
        createWatch:
            (
              explorationId, {
              required String targetGroupId,
              int? cadenceSeconds,
              DateTime? expiresAt,
            }) async {
              created.add({
                'exploration': explorationId,
                'group': targetGroupId,
                'cadence': cadenceSeconds,
              });
              return const TwinWatch(id: 'w_1', status: 'active');
            },
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-watch')));
      await tester.pumpAndSettle();

      // 未选探索与会话 → 领域层校验拦截。
      await tester.tap(find.byKey(const ValueKey('twin-watch-create')));
      await tester.pumpAndSettle();
      expect(find.text('请选择探索与会话'), findsOneWidget);
      expect(created, isEmpty);

      // 选好探索与会话，但间隔越界 → 仍不发请求。
      await tester.tap(find.byKey(const ValueKey('twin-watch-exploration')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('要不要每周自动汇总一次？').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('twin-watch-group')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('周报').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('twin-watch-cadence')),
        '59',
      );
      await tester.tap(find.byKey(const ValueKey('twin-watch-create')));
      await tester.pumpAndSettle();
      expect(find.text('检查间隔需在 60 到 86400 秒之间'), findsOneWidget);
      expect(created, isEmpty);

      // 改成合法值 → 发请求并带参数。
      await tester.enterText(
        find.byKey(const ValueKey('twin-watch-cadence')),
        '3600',
      );
      await tester.tap(find.byKey(const ValueKey('twin-watch-create')));
      await tester.pumpAndSettle();
      expect(created.single['exploration'], 'exp_1');
      expect(created.single['group'], 'grp_1');
      expect(created.single['cadence'], 3600);
    });

    testWidgets('existing=true 时提示已复用原有关注', (tester) async {
      await pumpPage(
        tester,
        loadWatches: () async => const [],
        loadExplorations: () async => TwinExplorationPage(
          available: true,
          items: [exploration(id: 'exp_1', status: TwinStatus.accepted)],
        ),
        loadGroups: () async => const [
          TwinGroupOption(id: 'grp_1', title: '周报'),
        ],
        createWatch:
            (
              explorationId, {
              required String targetGroupId,
              int? cadenceSeconds,
              DateTime? expiresAt,
            }) async =>
                const TwinWatch(id: 'w_1', status: 'active', existing: true),
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-watch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('twin-watch-exploration')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('要不要每周自动汇总一次？').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('twin-watch-group')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('周报').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('twin-watch-create')));
      await tester.pumpAndSettle();

      expect(find.text('该话题已有活跃关注，已复用原有关注项'), findsOneWidget);
    });
  });

  group('委托与审计（P4）', () {
    testWidgets('available=false：提示并置灰表单', (tester) async {
      await pumpPage(
        tester,
        loadDelegations: () async =>
            const TwinDelegationPage(available: false, sendEnabled: false),
        createDelegation: ({
          required String domain,
          required String action,
          required String channel,
          required DateTime expiresAt,
          required String basisRef,
          Map<String, dynamic>? conditions,
          String scopeGroupId = '',
        }) async => const TwinDelegation(id: 'del_1'),
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-delegation')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('twin-delegation-unavailable')),
        findsOneWidget,
      );
      expect(find.textContaining('仅记录草稿'), findsOneWidget);
      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('twin-delegation-create')),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('缺必填 → 领域层报错且不发请求；合法时归一化字段后创建', (tester) async {
      final created = <Map<String, Object?>>[];
      await pumpPage(
        tester,
        loadDelegations: () async => const TwinDelegationPage(
          available: true,
          sendEnabled: true,
          disclosure: TwinDisclosure(version: 1, text: '本消息由你的孪生代发'),
        ),
        createDelegation:
            ({
              required String domain,
              required String action,
              required String channel,
              required DateTime expiresAt,
              required String basisRef,
              Map<String, dynamic>? conditions,
              String scopeGroupId = '',
            }) async {
              created.add({
                'domain': domain,
                'action': action,
                'channel': channel,
                'basis': basisRef,
                'conditions': conditions,
              });
              return const TwinDelegation(id: 'del_1', status: 'active');
            },
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-delegation')));
      await tester.pumpAndSettle();
      expect(find.text('本消息由你的孪生代发'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('twin-delegation-create')));
      await tester.pumpAndSettle();
      expect(find.text('请填写域、动作、渠道、到期日期与依据'), findsOneWidget);
      expect(created, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('twin-delegation-domain')),
        ' Email ',
      );
      await tester.enterText(
        find.byKey(const ValueKey('twin-delegation-action')),
        'send',
      );
      await tester.enterText(
        find.byKey(const ValueKey('twin-delegation-channel')),
        'wecom',
      );
      await tester.enterText(
        find.byKey(const ValueKey('twin-delegation-basis')),
        '用户明确要求',
      );
      await tester.enterText(
        find.byKey(const ValueKey('twin-delegation-conditions')),
        '{"a":',
      );
      // 选到期日（日期选择器 → 确认）。
      await tester.tap(find.byKey(const ValueKey('twin-delegation-expiry')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(const DefaultMaterialLocalizations().okButtonLabel),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('twin-delegation-create')));
      await tester.pumpAndSettle();
      expect(find.text('附加条件必须是合法的 JSON 对象'), findsOneWidget);
      expect(created, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('twin-delegation-conditions')),
        '{"topic":"weekly"}',
      );
      await tester.tap(find.byKey(const ValueKey('twin-delegation-create')));
      await tester.pumpAndSettle();

      expect(created.single['domain'], 'email', reason: '域要按服务端口径归一成小写');
      expect(created.single['action'], 'send');
      expect(created.single['channel'], 'wecom');
      expect(created.single['basis'], '用户明确要求');
      expect(created.single['conditions'], {'topic': 'weekly'});
    });

    testWidgets('撤销后重取列表；审计条目按文案展示', (tester) async {
      final revoked = <String>[];
      var loads = 0;
      await pumpPage(
        tester,
        loadDelegations: () async {
          loads++;
          return const TwinDelegationPage(
            available: true,
            sendEnabled: false,
            items: [
              TwinDelegation(
                id: 'del_1',
                domain: 'email',
                action: 'send',
                channel: 'wecom',
                status: 'active',
                basisRef: '用户明确要求',
              ),
            ],
          );
        },
        revokeDelegation: (id) async {
          revoked.add(id);
          return const TwinDelegation(id: 'del_1', status: 'revoked');
        },
        loadAudit: () async => [
          TwinAuditEntry(
            id: 'aud_1',
            domain: 'email',
            action: 'send',
            channel: 'wecom',
            outcome: TwinAuditOutcome.denied,
            reason: '未命中委托',
            createdAt: DateTime(2026, 12, 1),
          ),
        ],
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-delegation')));
      await tester.pumpAndSettle();

      expect(find.textContaining('已拒绝 · email/send · wecom'), findsOneWidget);

      final before = loads;
      await tester.tap(
        find.byKey(const ValueKey('twin-delegation-revoke-del_1')),
      );
      await tester.pumpAndSettle();

      expect(revoked, ['del_1']);
      expect(loads, greaterThan(before));
    });
  });
}
