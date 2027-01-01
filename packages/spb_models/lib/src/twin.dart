/// 用户孪生（Twin）契约。
///
/// 真源：`super_partyb/apps/go-api/internal/twin/types.go`（`Exploration` /
/// `Variant` / `Settings` / `DecisionResult`）、`extraction.go`（`ProfileItemView`
/// / `EpisodeView`）、`watch.go`（`TopicWatch`）、`delegation.go`（`Delegation` /
/// `AuditEntry`）、`internal/server/twin_http.go`（16 个 `/me/twin/*` 端点）。
///
/// ## 全部 snake_case，且**不**做 camelCase 兼容
///
/// 与 `memory.dart`（sqlc camelCase + `sql.NullString`）不同：孪生侧是手写 Go
/// struct 配 `json:"snake_case"` 标签，没有 `sql.NullString` 形态，也没有第二份
/// 形状。故这里只读 snake_case——多加一份 camel 兜底只会掩盖契约漂移。
///
/// ## 未知枚举必须可存活
///
/// 状态是服务端闭集（探索 9 态 / 画像 kind 4 值 / 审计 outcome 5 值），但客户端
/// **不得**用 `switch` 穷尽断言：服务端加一个状态就会让页面崩。故枚举统一保留
/// 原始 wire 字符串（`String`），文案与分组映射放 `spb_domain`，未知值走兜底。
///
/// ## `trigger_config` / `conditions` 是透传 JSON
///
/// 服务端以 `json.RawMessage` 存/发，客户端只按**已知子字段**渲染
/// （如 `stop.expires_at`、`cadence.initial_seconds`），不解析内部 ID。
library;

/// 探索状态闭集（`twin.Exploration.status`）。
///
/// 保留为常量而非 enum：见库文档「未知枚举必须可存活」。
abstract final class TwinStatus {
  static const proposed = 'proposed';
  static const admitted = 'admitted';
  static const running = 'running';
  static const trialReady = 'trial_ready';
  static const accepted = 'accepted';
  static const handedOff = 'handed_off';
  static const dismissed = 'dismissed';
  static const expired = 'expired';
  static const failed = 'failed';
}

/// 决策闭集（`POST /me/twin/explorations/:id/decision` 的 `decision`）。
abstract final class TwinDecision {
  static const continueTrial = 'continue';
  static const dismiss = 'dismiss';
}

/// 画像项 `kind` 闭集（`twin.ProfileKind*`）。
abstract final class TwinProfileKind {
  static const style = 'style';
  static const preference = 'preference';
  static const value = 'value';
  static const trait = 'trait';
}

/// 审计 `outcome` 闭集（`twin.AuditOutcome*`）。
abstract final class TwinAuditOutcome {
  static const allowed = 'allowed';
  static const draft = 'draft';
  static const sent = 'sent';
  static const failed = 'failed';
  static const denied = 'denied';
}

/// `GET|PUT /me/twin/settings` 的响应。
class TwinSettings {
  const TwinSettings({
    this.available = false,
    this.enabled = false,
    this.profileAvailable = false,
    this.profileEnabled = false,
    this.matchUserGroupsEnabled = false,
    this.dailyLimit = 0,
    this.activeLimit = 0,
  });

  /// 本部署是否开启孪生探索（`TWIN_EXPLORATION_ENABLED`，默认关）。
  ///
  /// **只能信这个字段**：客户端不得从其它信号推断可用性。
  final bool available;

  /// 用户级探索开关（`user.twin_exploration_enabled`）。
  final bool enabled;

  /// 本部署是否开启孪生画像（`TWIN_MODE=unified`）。
  final bool profileAvailable;

  /// 用户级画像抽取授权（`twin_profile_enabled`）。
  final bool profileEnabled;

  /// 允许孪生探索匹配并推进用户的普通群（`user.twin_match_user_groups`）。
  ///
  /// 关闭时只复用孪生自建的 `twin_exploration` 群。
  final bool matchUserGroupsEnabled;

  /// 自适应日预算（`autonomy.AdaptiveDailyLimit` 可能已调整）。
  final int dailyLimit;

  /// 并发预算。
  final int activeLimit;

  factory TwinSettings.fromJson(Map<String, dynamic> json) => TwinSettings(
    available: json['available'] == true,
    enabled: json['enabled'] == true,
    profileAvailable: json['profile_available'] == true,
    profileEnabled: json['profile_enabled'] == true,
    matchUserGroupsEnabled: json['match_user_groups_enabled'] == true,
    dailyLimit: _twinInt(json['daily_limit']) ?? 0,
    activeLimit: _twinInt(json['active_limit']) ?? 0,
  );
}

/// 探索动机里引用的一条证据（`twin.EvidenceRef`）。
///
/// 服务端按引用 ID 读取时解析，已归档/删除的正文不下发，而是 `unavailable=true`。
class TwinEvidence {
  const TwinEvidence({
    required this.id,
    this.kind = '',
    this.title = '',
    this.text = '',
    this.url = '',
    this.at,
    this.unavailable = false,
  });

  final String id;

  /// `interest` / `profile` / `episode` / `memory` / `turn` / `event` / `unknown`。
  final String kind;
  final String title;
  final String text;
  final String url;
  final DateTime? at;

  /// 引用指向的内容已不可读（已归档/删除）。
  final bool unavailable;

  factory TwinEvidence.fromJson(Map<String, dynamic> json) => TwinEvidence(
    id: _twinStr(json['id']) ?? '',
    kind: _twinStr(json['kind']) ?? '',
    title: _twinStr(json['title']) ?? '',
    text: _twinStr(json['text']) ?? '',
    url: _twinStr(json['url']) ?? '',
    at: _twinTime(json['at']),
    unavailable: json['unavailable'] == true,
  );
}

/// 一次探索执行版本（`twin.Variant`）。
class TwinVariant {
  const TwinVariant({
    required this.id,
    this.explorationId = '',
    this.agentId = '',
    this.agentName = '',
    this.status = '',
    this.explorationGroupId = '',
    this.scheduleId = '',
    this.rootTurnId = '',
    this.resultRef = '',
    this.resultSummary = '',
    this.tokenUsed = 0,
    this.error = '',
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String explorationId;
  final String agentId;
  final String agentName;

  /// `admitted` / `running` / `completed` / `failed` / `cancelled`。
  final String status;
  final String explorationGroupId;
  final String scheduleId;
  final String rootTurnId;
  final String resultRef;
  final String resultSummary;
  final int tokenUsed;
  final String error;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory TwinVariant.fromJson(Map<String, dynamic> json) => TwinVariant(
    id: _twinStr(json['id']) ?? '',
    explorationId: _twinStr(json['exploration_id']) ?? '',
    agentId: _twinStr(json['agent_id']) ?? '',
    agentName: _twinStr(json['agent_name']) ?? '',
    status: _twinStr(json['status']) ?? '',
    explorationGroupId: _twinStr(json['exploration_group_id']) ?? '',
    scheduleId: _twinStr(json['schedule_id']) ?? '',
    rootTurnId: _twinStr(json['root_turn_id']) ?? '',
    resultRef: _twinStr(json['result_ref']) ?? '',
    resultSummary: _twinStr(json['result_summary']) ?? '',
    tokenUsed: _twinInt(json['token_used']) ?? 0,
    error: _twinStr(json['error']) ?? '',
    createdAt: _twinTime(json['created_at']),
    updatedAt: _twinTime(json['updated_at']),
  );
}

/// 探索对象（`twin.Exploration`）：收件箱的一条。
///
/// 列表端点（`GET /me/twin/explorations`）**不**带 `evidence` / `variants`，
/// 详情端点（`GET /me/twin/explorations/:id`）才带——故两者都可空。
class TwinExploration {
  const TwinExploration({
    required this.id,
    this.userId = '',
    this.topicKey = '',
    this.question = '',
    this.reason = '',
    this.deliverable = '',
    this.status = '',
    this.sourceKind = '',
    this.sourceId = '',
    this.agentId = '',
    this.agentName = '',
    this.explorationGroupId = '',
    this.scheduleId = '',
    this.rootTurnId = '',
    this.stepCount = 0,
    this.tokenUsed = 0,
    this.budgetLimit = 0,
    this.resultRef = '',
    this.resultSummary = '',
    this.handedOffGroupId = '',
    this.handedOffTurnId = '',
    this.decisionFeedbackId = '',
    this.lastError = '',
    this.expiresAt,
    this.createdAt,
    this.updatedAt,
    this.evidence = const [],
    this.variants = const [],
  });

  final String id;
  final String userId;
  final String topicKey;
  final String question;
  final String reason;
  final String deliverable;

  /// 见 [TwinStatus]（未知值保留原样）。
  final String status;
  final String sourceKind;
  final String sourceId;
  final String agentId;
  final String agentName;
  final String explorationGroupId;
  final String scheduleId;
  final String rootTurnId;
  final int stepCount;
  final int tokenUsed;
  final int budgetLimit;
  final String resultRef;
  final String resultSummary;
  final String handedOffGroupId;
  final String handedOffTurnId;
  final String decisionFeedbackId;
  final String lastError;
  final DateTime? expiresAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final List<TwinEvidence> evidence;
  final List<TwinVariant> variants;

  /// 是否已到「可决定是否继续」的试用态。
  bool get isTrialReady => status == TwinStatus.trialReady;

  factory TwinExploration.fromJson(Map<String, dynamic> json) =>
      TwinExploration(
        id: _twinStr(json['id']) ?? '',
        userId: _twinStr(json['user_id']) ?? '',
        topicKey: _twinStr(json['topic_key']) ?? '',
        question: _twinStr(json['question']) ?? '',
        reason: _twinStr(json['reason']) ?? '',
        deliverable: _twinStr(json['deliverable']) ?? '',
        status: _twinStr(json['status']) ?? '',
        sourceKind: _twinStr(json['source_kind']) ?? '',
        sourceId: _twinStr(json['source_id']) ?? '',
        agentId: _twinStr(json['agent_id']) ?? '',
        agentName: _twinStr(json['agent_name']) ?? '',
        explorationGroupId: _twinStr(json['exploration_group_id']) ?? '',
        scheduleId: _twinStr(json['schedule_id']) ?? '',
        rootTurnId: _twinStr(json['root_turn_id']) ?? '',
        stepCount: _twinInt(json['step_count']) ?? 0,
        tokenUsed: _twinInt(json['token_used']) ?? 0,
        budgetLimit: _twinInt(json['budget_limit']) ?? 0,
        resultRef: _twinStr(json['result_ref']) ?? '',
        resultSummary: _twinStr(json['result_summary']) ?? '',
        handedOffGroupId: _twinStr(json['handed_off_group_id']) ?? '',
        handedOffTurnId: _twinStr(json['handed_off_turn_id']) ?? '',
        decisionFeedbackId: _twinStr(json['decision_feedback_id']) ?? '',
        lastError: _twinStr(json['last_error']) ?? '',
        expiresAt: _twinTime(json['expires_at']),
        createdAt: _twinTime(json['created_at']),
        updatedAt: _twinTime(json['updated_at']),
        evidence: _twinList(json['evidence'], TwinEvidence.fromJson),
        variants: _twinList(json['variants'], TwinVariant.fromJson),
      );
}

/// `GET /me/twin/explorations` 的整页响应。
///
/// `available` 与 `items` 同属一个响应体且必须一起返回：只回列表会让调用方无从
/// 判断「空列表 = 还没探索」还是「部署没开」。
class TwinExplorationPage {
  const TwinExplorationPage({this.items = const [], this.available = false});

  final List<TwinExploration> items;
  final bool available;
}

/// 一次决策的结果（`twin.DecisionResult`）。
class TwinDecisionResult {
  const TwinDecisionResult({
    required this.id,
    this.status = '',
    this.handedOffGroupId = '',
    this.handedOffTurnId = '',
    this.decisionFeedbackId = '',
  });

  final String id;
  final String status;
  final String handedOffGroupId;
  final String handedOffTurnId;
  final String decisionFeedbackId;

  factory TwinDecisionResult.fromJson(Map<String, dynamic> json) =>
      TwinDecisionResult(
        id: _twinStr(json['id']) ?? '',
        status: _twinStr(json['status']) ?? '',
        handedOffGroupId: _twinStr(json['handed_off_group_id']) ?? '',
        handedOffTurnId: _twinStr(json['handed_off_turn_id']) ?? '',
        decisionFeedbackId: _twinStr(json['decision_feedback_id']) ?? '',
      );
}

/// 画像项（`twin.ProfileItemView`）。
class TwinProfileItem {
  const TwinProfileItem({
    required this.id,
    this.kind = '',
    this.topicKey = '',
    this.value = '',
    this.confidence = 0,
    this.evidenceQuote = '',
    this.sourceTurnId = '',
    this.evidenceCount = 0,
    this.lastReinforcedAt,
    this.createdAt,
  });

  final String id;

  /// 见 [TwinProfileKind]（未知值保留原样）。
  final String kind;
  final String topicKey;
  final String value;
  final double confidence;

  /// 支撑这条画像的原话摘录（服务端已截取）。
  final String evidenceQuote;
  final String sourceTurnId;
  final int evidenceCount;
  final DateTime? lastReinforcedAt;
  final DateTime? createdAt;

  factory TwinProfileItem.fromJson(Map<String, dynamic> json) =>
      TwinProfileItem(
        id: _twinStr(json['id']) ?? '',
        kind: _twinStr(json['kind']) ?? '',
        topicKey: _twinStr(json['topic_key']) ?? '',
        value: _twinStr(json['value']) ?? '',
        confidence: _twinDouble(json['confidence']) ?? 0,
        evidenceQuote: _twinStr(json['evidence_quote']) ?? '',
        sourceTurnId: _twinStr(json['source_turn_id']) ?? '',
        evidenceCount: _twinInt(json['evidence_count']) ?? 0,
        lastReinforcedAt: _twinTime(json['last_reinforced_at']),
        createdAt: _twinTime(json['created_at']),
      );
}

/// 一段经历（`twin.EpisodeView`）：情境 / 选择 / 理由 / 结果。
class TwinEpisode {
  const TwinEpisode({
    required this.id,
    this.situation = '',
    this.choice = '',
    this.reason = '',
    this.outcome = '',
    this.occurredAt,
    this.evidenceQuote = '',
    this.sourceTurnId = '',
    this.confidence = 0,
  });

  final String id;
  final String situation;
  final String choice;
  final String reason;
  final String outcome;
  final DateTime? occurredAt;
  final String evidenceQuote;
  final String sourceTurnId;
  final double confidence;

  factory TwinEpisode.fromJson(Map<String, dynamic> json) => TwinEpisode(
    id: _twinStr(json['id']) ?? '',
    situation: _twinStr(json['situation']) ?? '',
    choice: _twinStr(json['choice']) ?? '',
    reason: _twinStr(json['reason']) ?? '',
    outcome: _twinStr(json['outcome']) ?? '',
    occurredAt: _twinTime(json['occurred_at']),
    evidenceQuote: _twinStr(json['evidence_quote']) ?? '',
    sourceTurnId: _twinStr(json['source_turn_id']) ?? '',
    confidence: _twinDouble(json['confidence']) ?? 0,
  );
}

/// 持续关注（`twin.TopicWatch`）：同 topic 的周期跟进。
class TwinWatch {
  const TwinWatch({
    required this.id,
    this.explorationId = '',
    this.topicKey = '',
    this.groupId = '',
    this.agentId = '',
    this.triggerType = '',
    this.triggerConfig = const {},
    this.nextFireAt,
    this.status = '',
    this.createdAt,
    this.existing = false,
  });

  final String id;
  final String explorationId;
  final String topicKey;
  final String groupId;
  final String agentId;
  final String triggerType;

  /// 服务端透传的触发配置（只读已知子字段，见库文档）。
  final Map<String, dynamic> triggerConfig;
  final DateTime? nextFireAt;
  final String status;
  final DateTime? createdAt;

  /// `POST .../watch` 时服务端发现同 topic 已有活跃 watch，回的是**既有项**。
  ///
  /// 只在创建响应里出现（`omitempty`）；为 true 时 UI 要提示「已存在」而不是
  /// 假装新建成功。
  final bool existing;

  /// 到期时间（`trigger_config.stop.expires_at`），缺失返回 null。
  DateTime? get expiresAt {
    final stop = triggerConfig['stop'];
    if (stop is! Map) return null;
    return _twinTime(stop['expires_at']);
  }

  /// 初始间隔秒数（`trigger_config.cadence.initial_seconds`）。
  int? get cadenceSeconds {
    final cadence = triggerConfig['cadence'];
    if (cadence is! Map) return null;
    return _twinInt(cadence['initial_seconds']);
  }

  factory TwinWatch.fromJson(Map<String, dynamic> json) => TwinWatch(
    id: _twinStr(json['id']) ?? '',
    explorationId: _twinStr(json['exploration_id']) ?? '',
    topicKey: _twinStr(json['topic_key']) ?? '',
    groupId: _twinStr(json['group_id']) ?? '',
    agentId: _twinStr(json['agent_id']) ?? '',
    triggerType: _twinStr(json['trigger_type']) ?? '',
    triggerConfig: _twinMap(json['trigger_config']),
    nextFireAt: _twinTime(json['next_fire_at']),
    status: _twinStr(json['status']) ?? '',
    createdAt: _twinTime(json['created_at']),
    existing: json['existing'] == true,
  );
}

/// 对外委托（`twin.Delegation`）：代表用户对外发送的独立授权域。
class TwinDelegation {
  const TwinDelegation({
    required this.id,
    this.domain = '',
    this.action = '',
    this.channel = '',
    this.conditions = const {},
    this.scopeGroupId = '',
    this.expiresAt,
    this.status = '',
    this.basisRef = '',
    this.version = 0,
    this.createdAt,
    this.updatedAt,
    this.revokedAt,
  });

  final String id;
  final String domain;
  final String action;
  final String channel;

  /// 服务端透传的条件对象（最多 20 键）；缺失/`null` 归一为空 Map。
  final Map<String, dynamic> conditions;
  final String scopeGroupId;
  final DateTime? expiresAt;

  /// `active` / `revoked`（未知值保留原样）。
  final String status;
  final String basisRef;
  final int version;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? revokedAt;

  bool get isActive => status == 'active';

  factory TwinDelegation.fromJson(Map<String, dynamic> json) => TwinDelegation(
    id: _twinStr(json['id']) ?? '',
    domain: _twinStr(json['domain']) ?? '',
    action: _twinStr(json['action']) ?? '',
    channel: _twinStr(json['channel']) ?? '',
    conditions: _twinMap(json['conditions']),
    scopeGroupId: _twinStr(json['scope_group_id']) ?? '',
    expiresAt: _twinTime(json['expires_at']),
    status: _twinStr(json['status']) ?? '',
    basisRef: _twinStr(json['basis_ref']) ?? '',
    version: _twinInt(json['version']) ?? 0,
    createdAt: _twinTime(json['created_at']),
    updatedAt: _twinTime(json['updated_at']),
    revokedAt: _twinTime(json['revoked_at']),
  );
}

/// 对外发送时向对方披露的说明（`twin.Disclosure`）。
class TwinDisclosure {
  const TwinDisclosure({this.version = 0, this.text = ''});

  final int version;
  final String text;

  factory TwinDisclosure.fromJson(Map<String, dynamic> json) => TwinDisclosure(
    version: _twinInt(json['version']) ?? 0,
    text: _twinStr(json['text']) ?? '',
  );
}

/// `GET /me/twin/delegations` 的整页响应。
///
/// 三个门控字段随响应下发：`available`（`TWIN_DELEGATION_ENABLED`）、
/// `send_enabled`（`TWIN_DELEGATION_SEND_ENABLED`）、`disclosure`。
class TwinDelegationPage {
  const TwinDelegationPage({
    this.items = const [],
    this.available = false,
    this.sendEnabled = false,
    this.disclosure,
  });

  final List<TwinDelegation> items;
  final bool available;
  final bool sendEnabled;
  final TwinDisclosure? disclosure;

  factory TwinDelegationPage.fromJson(Map<String, dynamic> json) {
    final disclosure = json['disclosure'];
    return TwinDelegationPage(
      items: _twinList(json['items'], TwinDelegation.fromJson),
      available: json['available'] == true,
      sendEnabled: json['send_enabled'] == true,
      disclosure: disclosure is Map
          ? TwinDisclosure.fromJson(Map<String, dynamic>.from(disclosure))
          : null,
    );
  }
}

/// 对外发送的审计记录（`twin.AuditEntry`）。
class TwinAuditEntry {
  const TwinAuditEntry({
    required this.id,
    this.delegationId = '',
    this.disclosureVersion = 0,
    this.domain = '',
    this.action = '',
    this.channel = '',
    this.targetRef = '',
    this.outcome = '',
    this.reason = '',
    this.detailJson = '',
    this.idempotencyKey = '',
    this.createdAt,
  });

  final String id;
  final String delegationId;
  final int disclosureVersion;
  final String domain;
  final String action;
  final String channel;
  final String targetRef;

  /// 见 [TwinAuditOutcome]（未知值保留原样）。
  final String outcome;
  final String reason;

  /// 服务端透传的明细 JSON 字符串——**只保留不展示**（可能含内部 ID）。
  final String detailJson;
  final String idempotencyKey;
  final DateTime? createdAt;

  factory TwinAuditEntry.fromJson(Map<String, dynamic> json) => TwinAuditEntry(
    id: _twinStr(json['id']) ?? '',
    delegationId: _twinStr(json['delegation_id']) ?? '',
    disclosureVersion: _twinInt(json['disclosure_version']) ?? 0,
    domain: _twinStr(json['domain']) ?? '',
    action: _twinStr(json['action']) ?? '',
    channel: _twinStr(json['channel']) ?? '',
    targetRef: _twinStr(json['target_ref']) ?? '',
    outcome: _twinStr(json['outcome']) ?? '',
    reason: _twinStr(json['reason']) ?? '',
    detailJson: _twinStr(json['detail_json']) ?? '',
    idempotencyKey: _twinStr(json['idempotency_key']) ?? '',
    createdAt: _twinTime(json['created_at']),
  );
}

/// 自主工作软偏好（`GET /me/autonomy/preferences` 的一项）。
///
/// 只读投影：来源是对话反馈与使用信号，客户端不提供编辑入口。
class AutonomyPreference {
  const AutonomyPreference({
    required this.id,
    this.scopeType = '',
    this.scopeGroupId = '',
    this.workKind = '',
    this.targetKey = '',
    this.dimension = '',
    this.direction = 0,
    this.strength = 0,
    this.status = '',
    this.evidenceCount = 0,
    this.updatedAt,
  });

  final String id;

  /// `user` / `group`。
  final String scopeType;
  final String scopeGroupId;
  final String workKind;
  final String targetKey;

  /// `usefulness` / `novelty` / `relevance` / `timing` / `frequency`。
  final String dimension;

  /// `-1` / `0` / `1`（负向 / 中性 / 正向）。
  final int direction;
  final double strength;
  final String status;
  final int evidenceCount;
  final DateTime? updatedAt;

  factory AutonomyPreference.fromJson(Map<String, dynamic> json) {
    final scope = _twinMap(json['scope']);
    final subject = _twinMap(json['subject']);
    return AutonomyPreference(
      id: _twinStr(json['id']) ?? '',
      scopeType: _twinStr(scope['type']) ?? '',
      scopeGroupId: _twinStr(scope['group_id']) ?? '',
      workKind: _twinStr(subject['work_kind']) ?? '',
      targetKey: _twinStr(subject['target_key']) ?? '',
      dimension: _twinStr(json['dimension']) ?? '',
      direction: _twinInt(json['direction']) ?? 0,
      strength: _twinDouble(json['strength']) ?? 0,
      status: _twinStr(json['status']) ?? '',
      evidenceCount: _twinInt(json['evidence_count']) ?? 0,
      updatedAt: _twinTime(json['updated_at']),
    );
  }
}

/// `GET /me/autonomy/preferences` 的整页响应。
class AutonomyPreferencePage {
  const AutonomyPreferencePage({
    this.items = const [],
    this.dataVersion = 0,
    this.available = false,
  });

  final List<AutonomyPreference> items;
  final int dataVersion;
  final bool available;

  factory AutonomyPreferencePage.fromJson(Map<String, dynamic> json) =>
      AutonomyPreferencePage(
        items: _twinList(json['items'], AutonomyPreference.fromJson),
        dataVersion: _twinInt(json['data_version']) ?? 0,
        available: json['available'] == true,
      );
}

// ==================== JSON 归一 helper ====================

String? _twinStr(Object? v) {
  if (v == null) return null;
  final s = v is String ? v : v.toString();
  return s.isEmpty ? null : s;
}

int? _twinInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

double? _twinDouble(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

DateTime? _twinTime(Object? v) {
  if (v is! String || v.isEmpty) return null;
  final parsed = DateTime.tryParse(v);
  if (parsed == null) return null;
  // Go 零值时间（`0001-01-01T00:00:00Z`）视为无值，否则界面会显示公元 1 年。
  if (parsed.year <= 1) return null;
  return parsed.toLocal();
}

Map<String, dynamic> _twinMap(Object? v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return Map<String, dynamic>.from(v);
  return const {};
}

List<T> _twinList<T>(Object? v, T Function(Map<String, dynamic>) fromJson) {
  if (v is! List) return const [];
  final out = <T>[];
  for (final e in v) {
    if (e is Map) out.add(fromJson(Map<String, dynamic>.from(e)));
  }
  return out;
}
