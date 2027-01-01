/// 用户孪生（Twin）的客户端领域规则。
///
/// 纯 Dart（无 Flutter）：文案映射、筛选分组、门控判定与表单校验都放这里，
/// 才能在无引擎的 `dart test` 里跑。页面（`spb_features`）只做渲染与收集意图。
///
/// ## 与 Go 同口径的校验
///
/// 服务端真源：`internal/twin/delegation.go` 的 `normalizeDelegationField` /
/// `normalizeConditions` / `validConditionValue`、`watch.go` 的
/// `minWatchCadenceSecs` / `maxWatchCadenceSecs`。客户端**先**校验一遍，是为了
/// 在表单上给出可读的病因，而不是让用户拿到一个 400「孪生请求数据无效」。
/// 口径不一致时以服务端为准（客户端只是更早报错，不替代服务端判定）。
///
/// ## 文案是硬编码中文
///
/// i18n 当前不做（§6.12）。文案取自 webapp `messages/zh.json` 的
/// `Settings.twin` / `Settings.twinDelegation`，保持三端同词。
library;

import 'dart:convert';

import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

/// 探索收件箱的筛选分组（对应 webapp 的 `FILTER_STATUSES`）。
///
/// 未知状态只出现在 [all] 下——**不能**因为服务端加了状态就让条目消失。
enum TwinExplorationFilter {
  all('全部'),
  pending('待处理'),
  running('进行中'),
  done('已结束');

  const TwinExplorationFilter(this.label);

  final String label;

  /// 该分组覆盖的状态闭集；[all] 返回 null（不过滤）。
  List<String>? get statuses => switch (this) {
    TwinExplorationFilter.all => null,
    TwinExplorationFilter.pending => const [
      TwinStatus.proposed,
      TwinStatus.trialReady,
    ],
    TwinExplorationFilter.running => const [
      TwinStatus.admitted,
      TwinStatus.running,
    ],
    TwinExplorationFilter.done => const [
      TwinStatus.accepted,
      TwinStatus.handedOff,
      TwinStatus.dismissed,
      TwinStatus.expired,
      TwinStatus.failed,
    ],
  };

  bool matches(String status) {
    final list = statuses;
    return list == null || list.contains(status);
  }
}

/// 按分组过滤探索（[TwinExplorationFilter.all] 原样返回）。
List<TwinExploration> filterTwinExplorations(
  Iterable<TwinExploration> items,
  TwinExplorationFilter filter,
) {
  if (filter == TwinExplorationFilter.all) return items.toList();
  return items.where((e) => filter.matches(e.status)).toList();
}

/// 每个分组下的条数（供筛选 chip 显示计数）。
Map<TwinExplorationFilter, int> twinExplorationCounts(
  Iterable<TwinExploration> items,
) {
  final counts = {for (final f in TwinExplorationFilter.values) f: 0};
  for (final item in items) {
    for (final f in TwinExplorationFilter.values) {
      if (f.matches(item.status)) counts[f] = counts[f]! + 1;
    }
  }
  return counts;
}

// ==================== 文案映射（未知值兜底）====================

/// 探索状态文案。未知状态回落原文（空则「未知状态」），不抛异常。
String twinStatusLabel(String status) => switch (status) {
  TwinStatus.proposed => '待确认',
  TwinStatus.admitted => '已排程',
  TwinStatus.running => '探索中',
  TwinStatus.trialReady => '草稿完成',
  TwinStatus.accepted => '已接受',
  TwinStatus.handedOff => '已交接',
  TwinStatus.dismissed => '已忽略',
  TwinStatus.expired => '已过期',
  TwinStatus.failed => '失败',
  _ => _fallback(status),
};

/// 探索变体状态文案（`admitted/running/completed/failed/cancelled`）。
String twinVariantStatusLabel(String status) => switch (status) {
  'admitted' => '已排程',
  'running' => '进行中',
  'completed' => '已完成',
  'failed' => '失败',
  'cancelled' => '已取消',
  _ => _fallback(status),
};

/// 探索来源文案。
String twinSourceLabel(String sourceKind) => switch (sourceKind) {
  'dynamic_candidate' => '个人发现',
  'twin_discovery' => '兴趣发现',
  _ => _fallback(sourceKind),
};

/// 证据引用类型文案。
String twinEvidenceKindLabel(String kind) => switch (kind) {
  'interest' => '兴趣主题',
  'profile' => '画像项',
  'episode' => '经历',
  'memory' => '记忆',
  'turn' => '近期对话',
  'event' => '公开事件',
  _ => '其他引用',
};

/// 画像项 `kind` 文案。
String twinProfileKindLabel(String kind) => switch (kind) {
  TwinProfileKind.style => '风格',
  TwinProfileKind.preference => '偏好',
  TwinProfileKind.value => '价值观',
  TwinProfileKind.trait => '特质',
  _ => '其他',
};

/// 可信度百分比文案（`0.82` → `82%`；非有限值/越界夹到 0–100）。
String twinConfidenceLabel(double confidence) {
  final clamped = confidence.isFinite ? confidence.clamp(0.0, 1.0) : 0.0;
  return '${(clamped * 100).round()}%';
}

/// 画像项分组：同一 `kind` 聚在一起，固定顺序（未知 kind 排在最后）。
class TwinProfileGroup {
  const TwinProfileGroup({
    required this.kind,
    required this.label,
    required this.items,
  });

  final String kind;
  final String label;
  final List<TwinProfileItem> items;
}

/// 已知 `kind` 的展示顺序（与筛选 chip 一致）。
const List<String> twinProfileKindOrder = [
  TwinProfileKind.style,
  TwinProfileKind.preference,
  TwinProfileKind.value,
  TwinProfileKind.trait,
];

/// 按 `kind` 分组 + 组内排序：最近印证优先，其次可信度；未知 kind 排在最后，
/// 标签保留原值（`其他（aesthetic）`），符合 api-contract §5.2.4 的宽容规则。
List<TwinProfileGroup> groupTwinProfileItems(Iterable<TwinProfileItem> items) {
  final buckets = <String, List<TwinProfileItem>>{};
  for (final item in items) {
    (buckets[item.kind] ??= <TwinProfileItem>[]).add(item);
  }
  final kinds = <String>[
    ...twinProfileKindOrder.where(buckets.containsKey),
    ...buckets.keys.where((k) => !twinProfileKindOrder.contains(k)),
  ];
  int cmp(TwinProfileItem a, TwinProfileItem b) {
    final at = a.lastReinforcedAt;
    final bt = b.lastReinforcedAt;
    if (at != null && bt != null) {
      final c = bt.compareTo(at);
      if (c != 0) return c;
    } else if (at != null) {
      return -1;
    } else if (bt != null) {
      return 1;
    }
    return b.confidence.compareTo(a.confidence);
  }

  return [
    for (final kind in kinds)
      TwinProfileGroup(
        kind: kind,
        label: twinProfileKindOrder.contains(kind) || kind.isEmpty
            ? twinProfileKindLabel(kind)
            : '其他（$kind）',
        items: buckets[kind]!..sort(cmp),
      ),
  ];
}

/// 经历排序：发生时间倒序（无时间排最后），组内稳定保持原顺序。
List<TwinEpisode> sortTwinEpisodes(Iterable<TwinEpisode> episodes) {
  final list = episodes.toList();
  final index = <TwinEpisode, int>{
    for (var i = 0; i < list.length; i++) list[i]: i,
  };
  list.sort((a, b) {
    final at = a.occurredAt;
    final bt = b.occurredAt;
    if (at == null && bt == null) return index[a]!.compareTo(index[b]!);
    if (at == null) return 1;
    if (bt == null) return -1;
    final c = bt.compareTo(at);
    return c != 0 ? c : index[a]!.compareTo(index[b]!);
  });
  return list;
}

/// 审计 `outcome` 文案。
String twinAuditOutcomeLabel(String outcome) => switch (outcome) {
  TwinAuditOutcome.allowed => '允许',
  TwinAuditOutcome.draft => '仅草稿',
  TwinAuditOutcome.sent => '已发送',
  TwinAuditOutcome.failed => '发送失败',
  TwinAuditOutcome.denied => '已拒绝',
  _ => _fallback(outcome),
};

/// 软偏好维度文案。
String twinDimensionLabel(String dimension) => switch (dimension) {
  'usefulness' => '有用性',
  'novelty' => '新颖度',
  'relevance' => '相关性',
  'timing' => '时机',
  'frequency' => '频率',
  _ => _fallback(dimension),
};

/// 软偏好方向文案（`-1` 负向 / `0` 中性 / `1` 正向）。
String twinDirectionLabel(int direction) => switch (direction) {
  1 => '偏正向',
  -1 => '偏负向',
  _ => '中性',
};

String _fallback(String raw) => raw.isEmpty ? '未知' : raw;

// ==================== 决策门控 ====================

/// `continue` 是否需要用户选目标会话。
///
/// 服务端只在 `trial_ready` 时把 `target_group_id` 用于交接（其余状态忽略它），
/// 故表单只在此时要求/展示选择器，避免用户以为「选了群就一定会交接」。
bool twinContinueNeedsTarget(TwinExploration exploration) =>
    exploration.isTrialReady;

/// 组装决策请求里真正要发的 `target_group_id`。
///
/// 规则：只有 `continue` 且探索处于 `trial_ready` 时才带；其余情况返回空串
/// （服务端按空串处理为「不指定目标」）。这条规则在 API 层之外再守一遍，是因为
/// 页面可能持有一份过期的详情快照（状态已从 `trial_ready` 变走）。
String twinDecisionTargetGroupId({
  required TwinExploration exploration,
  required String decision,
  String targetGroupId = '',
}) {
  if (decision != TwinDecision.continueTrial) return '';
  if (!twinContinueNeedsTarget(exploration)) return '';
  return targetGroupId.trim();
}

// ==================== 关注（watch）表单 ====================

/// 服务端夹取下界（`watch.go` 的 `minWatchCadenceSecs`）。
const int kTwinWatchMinCadenceSeconds = 60;

/// 服务端夹取上界（`watch.go` 的 `maxWatchCadenceSecs`）。
const int kTwinWatchMaxCadenceSeconds = 86400;

/// 校验新建关注表单。返回 null 表示可提交。
///
/// [cadenceSeconds] 为 null 表示留空（服务端缺省 3600）；给了就必须在
/// 60–86400 之间——超出范围服务端会**静默夹取**，用户以为设了 10 秒实际是 60 秒。
String? validateTwinWatchForm({
  required String targetGroupId,
  int? cadenceSeconds,
  DateTime? expiresAt,
  DateTime? now,
}) {
  if (targetGroupId.trim().isEmpty) return '请选择探索与会话';
  if (cadenceSeconds != null &&
      (cadenceSeconds < kTwinWatchMinCadenceSeconds ||
          cadenceSeconds > kTwinWatchMaxCadenceSeconds)) {
    return '检查间隔需在 60 到 86400 秒之间';
  }
  if (expiresAt != null && !expiresAt.isAfter(now ?? DateTime.now())) {
    return '到期时间必须晚于当前时间';
  }
  return null;
}

/// 把间隔秒数翻成人话（「每 2 小时」/「每 45 分钟」）。
///
/// 不足 1 分钟按 1 分钟显示（服务端下界就是 60 秒，出现 0 只可能是缺省/脏值）。
String formatTwinCadence(int seconds) {
  if (seconds <= 0) return '—';
  if (seconds % 3600 == 0) return '每 ${seconds ~/ 3600} 小时';
  final minutes = (seconds / 60).round();
  return '每 ${minutes < 1 ? 1 : minutes} 分钟';
}

// ==================== 委托表单 ====================

/// 与服务端 `normalizeDelegationField` 同口径的归一 + 校验。
///
/// 规则：trim + 小写后非空、≤64 字节、不含空白；拒绝通配
/// （`*` / `all` / `any` / `everything` / `任何` / `全部`）。返回 null 表示不合法。
String? normalizeTwinDelegationField(String raw) {
  final v = raw.trim().toLowerCase();
  if (v.isEmpty) return null;
  if (v.length > 64) return null;
  if (v.contains(RegExp(r'\s'))) return null;
  const wildcards = {'*', 'all', 'any', 'everything', '任何', '全部'};
  if (wildcards.contains(v)) return null;
  return v;
}

/// 解析并校验附加条件（JSON 对象文本）。返回 null 表示不合法。
///
/// 与服务端 `normalizeConditions` / `validConditionValue` 同口径：对象最多 20 键，
/// 键非空且 ≤64 字符，值只能是字符串（≤200 字符）、布尔、有限数字或由它们组成的
/// 数组（≤20 项）。留空返回空 Map。
Map<String, dynamic>? parseTwinDelegationConditions(String? raw) {
  final text = (raw ?? '').trim();
  if (text.isEmpty) return const {};
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on Object {
    return null;
  }
  if (decoded is! Map) return null;
  if (decoded.length > 20) return null;
  final out = <String, dynamic>{};
  for (final entry in decoded.entries) {
    final key = entry.key.toString();
    if (key.trim().isEmpty || key.length > 64) return null;
    final value = entry.value;
    if (!_validConditionValue(value)) return null;
    out[key] = value;
  }
  return out;
}

/// 校验新建委托表单。返回 null 表示可提交。
///
/// [expiresAt] 必填（服务端 `parseDelegationExpiry` 空值即 400）且必须晚于当前时间；
/// [basisRef] 1–200 字符；`domain`/`action`/`channel` 走
/// [normalizeTwinDelegationField]；[conditionsJson] 走
/// [parseTwinDelegationConditions]。
String? validateTwinDelegationForm({
  required String domain,
  required String action,
  required String channel,
  required String basisRef,
  DateTime? expiresAt,
  String? conditionsJson,
  DateTime? now,
}) {
  if (normalizeTwinDelegationField(domain) == null ||
      normalizeTwinDelegationField(action) == null ||
      normalizeTwinDelegationField(channel) == null ||
      expiresAt == null ||
      basisRef.trim().isEmpty) {
    return '请填写域、动作、渠道、到期日期与依据';
  }
  if (basisRef.trim().runes.length > 200) return '依据不能超过 200 字';
  if (!expiresAt.isAfter(now ?? DateTime.now())) {
    return '到期日期必须晚于当前时间';
  }
  if (parseTwinDelegationConditions(conditionsJson) == null) {
    return '附加条件必须是合法的 JSON 对象';
  }
  return null;
}

bool _validConditionValue(Object? v) {
  if (v == null) return false;
  if (v is String) return v.length <= 200;
  if (v is bool) return true;
  if (v is num) return !v.isNaN && !v.isInfinite;
  if (v is List) {
    if (v.length > 20) return false;
    for (final item in v) {
      if (item is String || item is bool || item is num) continue;
      return false;
    }
    return true;
  }
  return false;
}

// ==================== 错误文案 ====================

/// 从 [SpbError] 里取可展示给用户的文案。
///
/// 优先服务端文案（`HttpError.body` 里的 `error` / `message`，见 api-contract
/// §5.2.4 的 `{"error":"…"}`），其次 `HttpError.message`（仅在不是通用的
/// `HTTP 4xx/5xx` 时），最后回落 [fallback]。
///
/// ## 为什么不能直接用 `error.message`
///
/// 4xx 走 `_unwrap` 时 `message` 已被替换成服务端 `error`，但 5xx 走
/// `mapDioError`，`message` 恒为 `HTTP 5xx`——直接把 `HTTP 503` 显示给用户，
/// 等于没告诉他「孪生探索未启用」。
String twinErrorMessage(Object error, {String fallback = '操作失败，请重试'}) {
  if (error is HttpError) {
    final fromBody =
        _bodyField(error.body, 'error') ?? _bodyField(error.body, 'message');
    if (fromBody != null) return fromBody;
    final msg = error.message;
    if (msg.isNotEmpty && !RegExp(r'^HTTP \d{3}$').hasMatch(msg)) return msg;
    return fallback;
  }
  if (error is SpbError && error.message.isNotEmpty) return error.message;
  return fallback;
}

String? _bodyField(String? body, String field) {
  if (body == null || body.isEmpty) return null;
  final json = RegExp('"$field"\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"')
      .firstMatch(body);
  if (json != null) {
    final v = json.group(1);
    return (v == null || v.isEmpty) ? null : v;
  }
  // Map.toString() 形态：值到下一个 `, <键>:` 或结尾 `}` 为止。
  final bare = RegExp(
    r'(?:^|[{,\s])' + field + r':\s*(.+?)(?:,\s*[a-zA-Z_]+:|}\s*$)',
  ).firstMatch(body);
  final v = bare?.group(1)?.trim();
  return (v == null || v.isEmpty) ? null : v;
}

// ==================== 孪生探索群（metadata.kind）====================

/// 群 `metadata.kind` 的孪生探索标识（服务端 `twin_exploration`）。
const String twinExplorationGroupKind = 'twin_exploration';

/// 读取群的 `metadata.kind`；非字符串或缺失时返回空串（宽容未知结构）。
String twinGroupKindOf(ChatGroup group) {
  final kind = group.metadata?['kind'];
  return kind is String ? kind : '';
}

/// 是否为孪生隔离探索群（在会话列表统一展示，但不作为授权/交接/委托目标）。
bool isTwinExplorationGroup(ChatGroup group) =>
    twinGroupKindOf(group) == twinExplorationGroupKind;

/// 可作为孪生目标群（关注 / 交接 / 委托作用域）的群：排除孪生探索群。
///
/// 与 webapp 的 `GroupScopePicker` 同口径：探索群只在会话列表展示，
/// 不能让用户把它设成委托作用域或交接目标（否则授权与审计语义会绕回孪生自身）。
List<ChatGroup> twinTargetGroups(Iterable<ChatGroup> groups) =>
    groups.where((g) => !isTwinExplorationGroup(g)).toList();
