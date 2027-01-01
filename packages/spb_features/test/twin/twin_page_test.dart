import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_core/spb_core.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_models/spb_models.dart';
import 'package:spb_ui/spb_ui.dart';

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
    TwinSetMatchUserGroups? setMatchUserGroups,
    TwinSetProfileEnabled? setProfileEnabled,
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
    bool settle = true,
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
                profileAvailable: true,
                profileEnabled: true,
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
          setMatchUserGroups: setMatchUserGroups,
          setProfileEnabled: setProfileEnabled,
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
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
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

    testWidgets('普通群匹配开关：拨动成功用回读值更新，失败回滚并显示 error', (tester) async {
      var calls = 0;
      await pumpPage(
        tester,
        setMatchUserGroups: (enabled) async {
          calls++;
          return TwinSettings(
            available: true,
            enabled: false,
            profileAvailable: true,
            profileEnabled: true,
            matchUserGroupsEnabled: enabled,
          );
        },
      );

      await tester.tap(
        find.byKey(const ValueKey('twin-match-user-groups-switch')),
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('twin-match-user-groups-switch')),
            )
            .value,
        isTrue,
      );
    });

    testWidgets('普通群匹配开关失败：回滚原状态并显示服务端 error', (tester) async {
      await pumpPage(
        tester,
        setMatchUserGroups: (enabled) async =>
            throw const HttpError(503, 'HTTP 503', body: '{error: 孪生探索未启用}'),
      );

      await tester.tap(
        find.byKey(const ValueKey('twin-match-user-groups-switch')),
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('twin-match-user-groups-switch')),
            )
            .value,
        isFalse,
      );
      expect(find.text('孪生探索未启用'), findsOneWidget);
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

    testWidgets('画像项展示可信度/印证次数/最近印证，按 kind 分组', (tester) async {
      await pumpPage(
        tester,
        loadProfileItems: ({String kind = ''}) async => [
          TwinProfileItem(
            id: 'p_1',
            kind: TwinProfileKind.preference,
            value: '偏好中文回复',
            confidence: 0.82,
            evidenceCount: 5,
            lastReinforcedAt: DateTime.now().subtract(const Duration(days: 3)),
            evidenceQuote: '以后都用中文',
          ),
          const TwinProfileItem(
            id: 'p_2',
            kind: TwinProfileKind.style,
            value: '回答简洁',
            confidence: 0.6,
          ),
        ],
        loadEpisodes: () async => const [],
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-profile')));
      await tester.pumpAndSettle();

      expect(find.textContaining('可信度 82%'), findsOneWidget);
      expect(find.textContaining('5 次印证'), findsOneWidget);
      expect(find.textContaining('最近印证'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('twin-profile-group-style')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('twin-profile-group-preference')),
        findsOneWidget,
      );
    });

    testWidgets('刷新失败保留旧数据并在顶部提示（不静默失败）', (tester) async {
      var calls = 0;
      await pumpPage(
        tester,
        loadProfileItems: ({String kind = ''}) async {
          calls++;
          if (calls > 1) throw StateError('boom');
          return const [
            TwinProfileItem(
              id: 'p_1',
              kind: TwinProfileKind.preference,
              value: '偏好中文回复',
            ),
          ];
        },
        loadEpisodes: () async => const [],
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-profile')));
      await tester.pumpAndSettle();
      expect(find.text('偏好中文回复'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('twin-refresh')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('twin-profile-error')),
        findsOneWidget,
        reason: '刷新失败不能静默，要保留旧数据并提示',
      );
      expect(find.text('偏好中文回复'), findsOneWidget);
    });

    testWidgets('画像授权开关：拨动成功用回读值更新，失败回滚', (tester) async {
      final calls = <bool>[];
      await pumpPage(
        tester,
        loadSettings: () async => const TwinSettings(
          available: true,
          enabled: true,
          profileAvailable: true,
          profileEnabled: false,
          dailyLimit: 3,
          activeLimit: 1,
        ),
        setProfileEnabled: (enabled) async {
          calls.add(enabled);
          return TwinSettings(
            available: true,
            enabled: true,
            profileAvailable: true,
            profileEnabled: enabled,
            dailyLimit: 3,
            activeLimit: 1,
          );
        },
        loadProfileItems: ({String kind = ''}) async => const [],
        loadEpisodes: () async => const [],
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-profile')));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('twin-profile-enabled-switch')),
      );
      await tester.pumpAndSettle();
      expect(calls, [true]);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('twin-profile-enabled-switch')),
            )
            .value,
        isTrue,
      );
    });

    testWidgets('profile_available=false 给出说明并隐藏归档入口', (tester) async {
      await pumpPage(
        tester,
        loadSettings: () async => const TwinSettings(
          available: true,
          enabled: true,
          profileAvailable: false,
          profileEnabled: false,
          dailyLimit: 3,
          activeLimit: 1,
        ),
        loadProfileItems: ({String kind = ''}) async => const [
          TwinProfileItem(
            id: 'p_1',
            kind: TwinProfileKind.preference,
            value: '偏好中文回复',
          ),
        ],
        archiveProfileItem: (_) async {},
        loadEpisodes: () async => const [],
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-profile')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('twin-profile-unavailable')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('twin-profile-archive-p_1')),
        findsNothing,
      );
    });

    testWidgets('长原话折叠可展开，经历按时间倒序展示', (tester) async {
      final longQuote = '这是一段很长的原话摘录' * 10;
      await pumpPage(
        tester,
        loadProfileItems: ({String kind = ''}) async => [
          TwinProfileItem(
            id: 'p_1',
            kind: TwinProfileKind.style,
            value: '回答简洁',
            evidenceQuote: longQuote,
          ),
        ],
        loadEpisodes: () async => [
          TwinEpisode(
            id: 'ep_old',
            situation: '旧经历',
            occurredAt: DateTime(2026, 12, 1),
            confidence: 0.5,
          ),
          TwinEpisode(
            id: 'ep_new',
            situation: '新经历',
            occurredAt: DateTime(2026, 12, 20),
            confidence: 0.9,
          ),
        ],
      );

      await tester.tap(find.byKey(const ValueKey('twin-tab-profile')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('twin-profile-quote-toggle-p_1')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('twin-profile-quote-toggle-p_1')),
      );
      await tester.pumpAndSettle();
      expect(find.text('收起'), findsOneWidget);

      expect(find.textContaining('可信度 90%'), findsOneWidget);
      final newTop = tester.getTopLeft(find.text('新经历')).dy;
      final oldTop = tester.getTopLeft(find.text('旧经历')).dy;
      expect(newTop, lessThan(oldTop), reason: '经历按发生时间倒序');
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

  /// 触感反馈：开关拨动**成功**才给一段 selectionClick。
  group('开关拨动的触感', () {
    testWidgets('拨动成功 → 一次 selectionClick', (tester) async {
      final fired = <SpbHapticKind>[];
      SpbHaptics.debugSink = fired.add;
      addTearDown(() => SpbHaptics.debugSink = null);

      await pumpPage(
        tester,
        setEnabled: (enabled) async =>
            TwinSettings(available: true, enabled: enabled),
      );

      await tester.tap(find.byKey(const ValueKey('twin-enabled-switch')));
      await tester.pumpAndSettle();

      expect(fired, [SpbHapticKind.selectionClick]);
    });

    testWidgets('拨动失败 → 不给触感（不把失败也「确认」了）', (tester) async {
      final fired = <SpbHapticKind>[];
      SpbHaptics.debugSink = fired.add;
      addTearDown(() => SpbHaptics.debugSink = null);

      await pumpPage(
        tester,
        setEnabled: (enabled) async =>
            throw const HttpError(503, 'HTTP 503', body: '{error: 孪生探索未启用}'),
      );

      await tester.tap(find.byKey(const ValueKey('twin-enabled-switch')));
      await tester.pumpAndSettle();

      expect(fired, isEmpty);
    });
  });

  /// 页签辨识度：四个并列入口不能只靠两字文字分辨。
  group('页签语义图标', () {
    const expectedIcons = <String, IconData>{
      'twin-tab-explorations': Icons.auto_awesome_outlined,
      'twin-tab-profile': Icons.person_outline,
      'twin-tab-watch': Icons.visibility_outlined,
      'twin-tab-delegation': Icons.handshake_outlined,
    };

    testWidgets('四个页签各带对应语义图标，尺寸走 SpbIconSize 令牌', (tester) async {
      await pumpPage(tester);

      for (final entry in expectedIcons.entries) {
        final iconFinder = find.descendant(
          of: find.byKey(ValueKey(entry.key)),
          matching: find.byIcon(entry.value),
        );
        expect(
          iconFinder,
          findsOneWidget,
          reason: '${entry.key} 缺少 ${entry.value}',
        );
        expect(
          tester.widget<Icon>(iconFinder).size,
          SpbIconSize.compact,
          reason: '页签图标尺寸必须走令牌（带头像紧凑宿主的口径）',
        );
      }
    });

    testWidgets('360×640 窄屏：四页签带图标不溢出', (tester) async {
      await pumpPage(tester, size: const Size(360, 640));

      expect(tester.takeException(), isNull, reason: '窄屏下页签标签 + 图标不应溢出');
      // 四个标签文本仍完整可见（没被图标挤掉变成省略号）。
      for (final label in ['探索', '画像', '关注', '委托']) {
        expect(find.text(label), findsOneWidget);
      }
    });
  });

  /// 空态主操作：探索空态不只是告知「还没有探索记录」，还能就地重拉。
  group('探索空态 CTA', () {
    testWidgets('探索列表为空时渲染「刷新」按钮，点击重新拉取', (tester) async {
      var loads = 0;
      await pumpPage(
        tester,
        loadExplorations: () async {
          loads++;
          return const TwinExplorationPage(items: [], available: true);
        },
      );

      final cta = find.byKey(const ValueKey('twin-explorations-empty-refresh'));
      expect(cta, findsOneWidget, reason: '空态应当给出下一步动作');
      final before = loads;

      await tester.tap(cta);
      await tester.pumpAndSettle();

      expect(loads, greaterThan(before), reason: 'CTA 必须复用页面既有的重拉路径');
    });
  });

  testWidgets('320dp / 2.0 字号：孪生页不溢出，开关与探索卡仍可达', (tester) async {
    tester.binding.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(
      tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
    );

    await pumpPage(
      tester,
      size: const Size(320, 640),
      loadExplorations: () async =>
          TwinExplorationPage(items: [exploration()], available: true),
    );
    expect(tester.takeException(), isNull, reason: '溢出是硬失败');
    expect(find.text('用户孪生'), findsOneWidget);
    // 2 倍字号下设置卡就把首屏占满，探索卡是懒构建的，必须真的滚下去。
    await tester.dragUntilVisible(
      find.textContaining('要不要每周自动汇总一次'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    expect(tester.takeException(), isNull, reason: '滚到探索卡后仍不得溢出');
    expect(
      find.textContaining('要不要每周自动汇总一次', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('探索页首屏：四个请求并发发出，不串行等 RTT', (tester) async {
    // 串行 await 会把首屏拖成 4 个 RTT（移动网络实测 0.5–0.8s）。这里用
    // Completer 卡住每个请求：只有四个都已经发出，才说明实现是并发的。
    final started = <String>[];
    final settingsC = Completer<TwinSettings>();
    final prefsC = Completer<UserPreferences>();
    final explorationsC = Completer<TwinExplorationPage>();
    final autonomyC = Completer<AutonomyPreferencePage>();

    await pumpPage(
      tester,
      loadSettings: () {
        started.add('settings');
        return settingsC.future;
      },
      loadPreferences: () {
        started.add('preferences');
        return prefsC.future;
      },
      loadExplorations: () {
        started.add('explorations');
        return explorationsC.future;
      },
      loadAutonomyPreferences: () {
        started.add('autonomy');
        return autonomyC.future;
      },
      settle: false,
    );
    await tester.pump();

    expect(
      started,
      containsAll(['settings', 'preferences', 'explorations', 'autonomy']),
      reason: '四个请求互不依赖，必须同时发出（串行实现只会发出第一个）',
    );

    settingsC.complete(
      const TwinSettings(
        available: true,
        enabled: true,
        profileAvailable: true,
        profileEnabled: true,
        dailyLimit: 3,
        activeLimit: 1,
      ),
    );
    prefsC.complete(const UserPreferences(twinPushEnabled: false));
    explorationsC.complete(
      const TwinExplorationPage(items: [], available: true),
    );
    autonomyC.complete(const AutonomyPreferencePage());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
