import 'dart:convert';

import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// 用户孪生（Twin）领域规则测试。
///
/// 这些规则都是「服务端会拒绝或静默改写、但用户看不懂」的那一类：
/// - 筛选分组错 → 条目消失（未知状态必须仍在 `all` 下可见）；
/// - `target_group_id` 传错时机 → 服务端忽略，用户以为已交接；
/// - cadence 越界 → 服务端**静默夹取**（设 10 秒实际 60 秒）；
/// - 委托通配/过期 → 服务端 400，但错误文案只有「孪生请求数据无效」；
/// - 5xx 文案 → `HTTP 503`，用户看不出是「孪生探索未启用」。
void main() {
  TwinExploration exploration({String status = TwinStatus.proposed}) =>
      TwinExploration(id: 'exp_1', status: status, question: 'q');

  group('筛选分组', () {
    final items = [
      exploration(status: TwinStatus.proposed),
      exploration(status: TwinStatus.trialReady),
      exploration(status: TwinStatus.admitted),
      exploration(status: TwinStatus.running),
      exploration(status: TwinStatus.accepted),
      exploration(status: TwinStatus.handedOff),
      exploration(status: TwinStatus.dismissed),
      exploration(status: TwinStatus.expired),
      exploration(status: TwinStatus.failed),
      exploration(status: 'quarantined'), // 服务端将来新增的状态
    ];

    test('四组计数：all 含未知状态，其余按闭集分组', () {
      final counts = twinExplorationCounts(items);
      expect(counts[TwinExplorationFilter.all], 10);
      expect(counts[TwinExplorationFilter.pending], 2);
      expect(counts[TwinExplorationFilter.running], 2);
      expect(counts[TwinExplorationFilter.done], 5);
    });

    test('未知状态只在 all 下可见（不能因新增状态丢条目）', () {
      final all = filterTwinExplorations(items, TwinExplorationFilter.all);
      expect(all, hasLength(10));
      final pending = filterTwinExplorations(
        items,
        TwinExplorationFilter.pending,
      );
      expect(pending.map((e) => e.status), [
        TwinStatus.proposed,
        TwinStatus.trialReady,
      ]);
    });

    test('分组文案与 webapp 一致', () {
      expect(TwinExplorationFilter.values.map((f) => f.label), [
        '全部',
        '待处理',
        '进行中',
        '已结束',
      ]);
    });
  });

  group('状态文案（未知值兜底）', () {
    test('九态各有中文文案', () {
      expect(twinStatusLabel(TwinStatus.proposed), '待确认');
      expect(twinStatusLabel(TwinStatus.admitted), '已排程');
      expect(twinStatusLabel(TwinStatus.running), '探索中');
      expect(twinStatusLabel(TwinStatus.trialReady), '草稿完成');
      expect(twinStatusLabel(TwinStatus.accepted), '已接受');
      expect(twinStatusLabel(TwinStatus.handedOff), '已交接');
      expect(twinStatusLabel(TwinStatus.dismissed), '已忽略');
      expect(twinStatusLabel(TwinStatus.expired), '已过期');
      expect(twinStatusLabel(TwinStatus.failed), '失败');
    });

    test('未知/空状态回落原文或「未知」，不抛异常', () {
      expect(twinStatusLabel('quarantined'), 'quarantined');
      expect(twinStatusLabel(''), '未知');
      expect(twinVariantStatusLabel('completed'), '已完成');
      expect(twinVariantStatusLabel(''), '未知');
      expect(twinProfileKindLabel(TwinProfileKind.trait), '特质');
      expect(twinProfileKindLabel('aesthetic'), '其他');
      expect(twinAuditOutcomeLabel(TwinAuditOutcome.denied), '已拒绝');
      expect(twinAuditOutcomeLabel('rate_limited'), 'rate_limited');
      expect(twinEvidenceKindLabel('memory'), '记忆');
      expect(twinEvidenceKindLabel('whatever'), '其他引用');
      expect(twinSourceLabel('twin_discovery'), '兴趣发现');
      expect(twinDimensionLabel('timing'), '时机');
      expect(twinDirectionLabel(1), '偏正向');
      expect(twinDirectionLabel(-1), '偏负向');
      expect(twinDirectionLabel(0), '中性');
    });
  });

  group('决策门控', () {
    test('只有 trial_ready 需要目标会话', () {
      expect(
        twinContinueNeedsTarget(exploration(status: 'trial_ready')),
        isTrue,
      );
      expect(twinContinueNeedsTarget(exploration(status: 'proposed')), isFalse);
      expect(twinContinueNeedsTarget(exploration(status: 'accepted')), isFalse);
    });

    test('continue + trial_ready 才带 target_group_id', () {
      final trial = exploration(status: TwinStatus.trialReady);
      expect(
        twinDecisionTargetGroupId(
          exploration: trial,
          decision: TwinDecision.continueTrial,
          targetGroupId: 'grp_1',
        ),
        'grp_1',
      );
      // 同一条 continue 但状态已变（过期快照）→ 不带。
      expect(
        twinDecisionTargetGroupId(
          exploration: exploration(status: TwinStatus.running),
          decision: TwinDecision.continueTrial,
          targetGroupId: 'grp_1',
        ),
        '',
      );
      // dismiss 永远不带（哪怕用户之前选过群）。
      expect(
        twinDecisionTargetGroupId(
          exploration: trial,
          decision: TwinDecision.dismiss,
          targetGroupId: 'grp_1',
        ),
        '',
      );
      // 空白目标群归一为空串（不让 ' ' 这种值发上去）。
      expect(
        twinDecisionTargetGroupId(
          exploration: trial,
          decision: TwinDecision.continueTrial,
          targetGroupId: '   ',
        ),
        '',
      );
    });
  });

  group('watch 表单', () {
    final now = DateTime.utc(2026, 12, 1);

    test('目标会话必填', () {
      expect(validateTwinWatchForm(targetGroupId: ''), '请选择探索与会话');
      expect(
        validateTwinWatchForm(targetGroupId: '  ', cadenceSeconds: 3600),
        '请选择探索与会话',
      );
    });

    test('cadence 边界：59 拒 / 60 过 / 86400 过 / 86401 拒', () {
      expect(
        validateTwinWatchForm(targetGroupId: 'grp_1', cadenceSeconds: 59),
        '检查间隔需在 60 到 86400 秒之间',
      );
      expect(
        validateTwinWatchForm(targetGroupId: 'grp_1', cadenceSeconds: 60),
        isNull,
      );
      expect(
        validateTwinWatchForm(targetGroupId: 'grp_1', cadenceSeconds: 86400),
        isNull,
      );
      expect(
        validateTwinWatchForm(targetGroupId: 'grp_1', cadenceSeconds: 86401),
        '检查间隔需在 60 到 86400 秒之间',
      );
    });

    test('留空 cadence 合法（服务端缺省 3600）', () {
      expect(validateTwinWatchForm(targetGroupId: 'grp_1'), isNull);
    });

    test('expiresAt 必须在未来；留空合法（服务端缺省 30 天）', () {
      expect(
        validateTwinWatchForm(
          targetGroupId: 'grp_1',
          expiresAt: now.subtract(const Duration(seconds: 1)),
          now: now,
        ),
        '到期时间必须晚于当前时间',
      );
      expect(
        validateTwinWatchForm(targetGroupId: 'grp_1', expiresAt: now, now: now),
        '到期时间必须晚于当前时间',
      );
      expect(
        validateTwinWatchForm(
          targetGroupId: 'grp_1',
          expiresAt: now.add(const Duration(days: 1)),
          now: now,
        ),
        isNull,
      );
    });

    test('cadence 文案', () {
      expect(formatTwinCadence(3600), '每 1 小时');
      expect(formatTwinCadence(7200), '每 2 小时');
      expect(formatTwinCadence(2700), '每 45 分钟');
      expect(formatTwinCadence(60), '每 1 分钟');
      expect(formatTwinCadence(0), '—');
    });
  });

  group('委托字段归一（与 Go normalizeDelegationField 同口径）', () {
    test('trim + 小写后通过', () {
      expect(normalizeTwinDelegationField('  Email '), 'email');
      expect(normalizeTwinDelegationField('send-msg'), 'send-msg');
    });

    test('空 / 空白 / 超长 / 含空白 / 通配一律拒', () {
      expect(normalizeTwinDelegationField(''), isNull);
      expect(normalizeTwinDelegationField('   '), isNull);
      expect(normalizeTwinDelegationField('a' * 65), isNull);
      expect(normalizeTwinDelegationField('a' * 64), 'a' * 64);
      expect(normalizeTwinDelegationField('send msg'), isNull);
      for (final w in ['*', 'all', 'any', 'everything', '任何', '全部']) {
        expect(normalizeTwinDelegationField(w), isNull, reason: w);
      }
    });
  });

  group('委托条件解析（与 Go validConditionValue 同口径）', () {
    test('留空 = 空 Map', () {
      expect(parseTwinDelegationConditions(null), isEmpty);
      expect(parseTwinDelegationConditions('   '), isEmpty);
    });

    test('标量与字符串数组通过', () {
      final c = parseTwinDelegationConditions(
        '{"topic":"weekly","max":3,"flag":true,"tags":["a","b",1]}',
      );
      expect(c, isNotNull);
      expect(c!['topic'], 'weekly');
      expect(c['tags'], ['a', 'b', 1]);
    });

    test('非法 JSON / 非对象 / 嵌套对象 / null 值一律拒', () {
      expect(parseTwinDelegationConditions('not json'), isNull);
      expect(parseTwinDelegationConditions('[]'), isNull);
      expect(parseTwinDelegationConditions('"x"'), isNull);
      expect(parseTwinDelegationConditions('{"a":{"b":1}}'), isNull);
      expect(parseTwinDelegationConditions('{"a":null}'), isNull);
    });

    test('键数 > 20、键过长、字符串值 > 200、数组 > 20 一律拒', () {
      final tooManyKeys = {for (var i = 0; i < 21; i++) 'k$i': 1};
      expect(parseTwinDelegationConditions(_encode(tooManyKeys)), isNull);

      final twentyKeys = {for (var i = 0; i < 20; i++) 'k$i': 1};
      expect(parseTwinDelegationConditions(_encode(twentyKeys)), isNotNull);

      expect(parseTwinDelegationConditions(_encode({'k' * 65: 1})), isNull);
      expect(parseTwinDelegationConditions(_encode({'k': 'x' * 201})), isNull);
      expect(
        parseTwinDelegationConditions(_encode({'k': 'x' * 200})),
        isNotNull,
      );
      expect(
        parseTwinDelegationConditions(_encode({'k': List.filled(21, 'a')})),
        isNull,
      );
    });
  });

  group('委托表单', () {
    final now = DateTime.utc(2026, 12, 1);
    final future = now.add(const Duration(days: 7));

    test('必填齐全且合法 → 通过', () {
      expect(
        validateTwinDelegationForm(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          basisRef: '用户 2026-12-01 明确要求',
          expiresAt: future,
          now: now,
        ),
        isNull,
      );
    });

    test('缺任一必填 → 统一提示（与 webapp 同词）', () {
      String? run({
        String domain = 'email',
        String action = 'send',
        String channel = 'wecom',
        String basisRef = '依据',
        DateTime? expiresAt,
      }) => validateTwinDelegationForm(
        domain: domain,
        action: action,
        channel: channel,
        basisRef: basisRef,
        expiresAt: expiresAt ?? future,
        now: now,
      );

      expect(run(domain: ''), '请填写域、动作、渠道、到期日期与依据');
      expect(run(action: '  '), '请填写域、动作、渠道、到期日期与依据');
      expect(run(channel: '*'), '请填写域、动作、渠道、到期日期与依据');
      expect(run(basisRef: ''), '请填写域、动作、渠道、到期日期与依据');
      expect(
        validateTwinDelegationForm(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          basisRef: '依据',
          now: now,
        ),
        '请填写域、动作、渠道、到期日期与依据',
      );
    });

    test('到期时间必须在未来', () {
      expect(
        validateTwinDelegationForm(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          basisRef: '依据',
          expiresAt: now,
          now: now,
        ),
        '到期日期必须晚于当前时间',
      );
    });

    test('依据超过 200 字符被拒', () {
      expect(
        validateTwinDelegationForm(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          basisRef: '字' * 201,
          expiresAt: future,
          now: now,
        ),
        '依据不能超过 200 字',
      );
      expect(
        validateTwinDelegationForm(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          basisRef: '字' * 200,
          expiresAt: future,
          now: now,
        ),
        isNull,
      );
    });

    test('条件非法 JSON → 明确提示', () {
      expect(
        validateTwinDelegationForm(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          basisRef: '依据',
          expiresAt: future,
          conditionsJson: '{"a":',
          now: now,
        ),
        '附加条件必须是合法的 JSON 对象',
      );
      expect(
        validateTwinDelegationForm(
          domain: 'email',
          action: 'send',
          channel: 'wecom',
          basisRef: '依据',
          expiresAt: future,
          conditionsJson: '{"topic":"weekly"}',
          now: now,
        ),
        isNull,
      );
    });
  });

  group('错误文案提取', () {
    test('4xx：message 已是服务端 error → 直接用', () {
      const e = HttpError(400, '孪生请求数据无效');
      expect(twinErrorMessage(e), '孪生请求数据无效');
    });

    test('5xx：message 是通用 HTTP 5xx → 从 body 取 error', () {
      const e = HttpError(503, 'HTTP 503', body: '{error: 孪生探索未启用}');
      expect(twinErrorMessage(e), '孪生探索未启用');
    });

    test('JSON 串形态的 body 同样能取', () {
      const e = HttpError(503, 'HTTP 503', body: '{"error":"孪生委托未启用"}');
      expect(twinErrorMessage(e), '孪生委托未启用');
    });

    test('body 没有可用字段时回落通用文案', () {
      const e = HttpError(502, 'HTTP 502');
      expect(twinErrorMessage(e), '操作失败，请重试');
    });

    test('网络错误取自身 message；未知对象用 fallback', () {
      const n = NetworkError('网络请求失败：connectionError');
      expect(twinErrorMessage(n), '网络请求失败：connectionError');
      expect(twinErrorMessage(StateError('boom')), '操作失败，请重试');
      expect(
        twinErrorMessage(StateError('boom'), fallback: '加载失败，请刷新重试'),
        '加载失败，请刷新重试',
      );
    });
  });

  group('画像展示辅助', () {
    test('可信度百分比：夹取到 0–100，非有限值归 0', () {
      expect(twinConfidenceLabel(0.82), '82%');
      expect(twinConfidenceLabel(1), '100%');
      expect(twinConfidenceLabel(-1), '0%');
      expect(twinConfidenceLabel(double.nan), '0%');
    });

    test('按 kind 分组：固定顺序，未知 kind 在最后且保留原值', () {
      final groups = groupTwinProfileItems(const [
        TwinProfileItem(id: 'a', kind: 'trait', value: '直接'),
        TwinProfileItem(id: 'b', kind: 'aesthetic', value: '极简'),
        TwinProfileItem(id: 'c', kind: 'style', value: '简短'),
      ]);
      expect(groups.map((g) => g.kind), ['style', 'trait', 'aesthetic']);
      expect(groups.last.label, '其他（aesthetic）');
    });

    test('组内排序：最近印证倒序，其次可信度', () {
      final groups = groupTwinProfileItems([
        TwinProfileItem(
          id: 'old',
          kind: 'preference',
          value: '旧',
          confidence: 0.9,
          lastReinforcedAt: DateTime(2026, 12, 1),
        ),
        TwinProfileItem(
          id: 'new',
          kind: 'preference',
          value: '新',
          confidence: 0.5,
          lastReinforcedAt: DateTime(2026, 12, 20),
        ),
        const TwinProfileItem(
          id: 'none-low',
          kind: 'preference',
          value: '无时间低',
          confidence: 0.3,
        ),
        const TwinProfileItem(
          id: 'none-high',
          kind: 'preference',
          value: '无时间高',
          confidence: 0.7,
        ),
      ]);
      expect(groups.single.items.map((i) => i.id), [
        'new',
        'old',
        'none-high',
        'none-low',
      ]);
    });

    test('经历按发生时间倒序，无时间排最后', () {
      final sorted = sortTwinEpisodes([
        const TwinEpisode(id: 'none', situation: '无时间'),
        TwinEpisode(
          id: 'old',
          situation: '旧',
          occurredAt: DateTime(2026, 12, 1),
        ),
        TwinEpisode(
          id: 'new',
          situation: '新',
          occurredAt: DateTime(2026, 12, 20),
        ),
      ]);
      expect(sorted.map((e) => e.id), ['new', 'old', 'none']);
    });

    ChatGroup group(String id, {Map<String, dynamic>? metadata}) => ChatGroup(
      id: id,
      userId: 'usr_1',
      title: id,
      status: 'active',
      createdAt: DateTime(2026, 12, 1),
      updatedAt: DateTime(2026, 12, 1),
      metadata: metadata,
    );

    test('metadata.kind=twin_exploration 识别为探索群（缺失/非字符串宽容）', () {
      expect(
        isTwinExplorationGroup(
          group('g_twin', metadata: const {'kind': 'twin_exploration'}),
        ),
        isTrue,
      );
      expect(isTwinExplorationGroup(group('g_plain')), isFalse);
      expect(
        isTwinExplorationGroup(group('g_bad', metadata: const {'kind': 42})),
        isFalse,
      );
    });

    test('目标群过滤掉探索群（关注/交接/委托作用域不能选它）', () {
      final filtered = twinTargetGroups([
        group('g_plain'),
        group('g_twin', metadata: const {'kind': 'twin_exploration'}),
        group('g_other', metadata: const {'kind': 'normal'}),
      ]);
      expect(filtered.map((g) => g.id), ['g_plain', 'g_other']);
    });
  });
}

String _encode(Object value) => jsonEncode(value);
