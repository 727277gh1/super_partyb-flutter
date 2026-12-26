/// 设备本地能力：服务端 → 设备的**指令**与设备 → 服务端的**回执**。
///
/// 状态：Go API 与 Flutter 已有正式、对齐的设备调用契约，服务端真源见姊妹仓
/// `apps/go-api/docs/local-capability-device-call-protocol.md`，客户端字段镜像见
/// `docs/api-contract.md` §5.2.3。该模型用于受信任身份上下文下的 DTO 校验；
/// `user_id` 不会覆盖调用方注入的 `trustedUserId`。
///
/// ## 为什么能力是闭集枚举，而不是自由字符串
///
/// 「对话里的 LLM 决定调用什么能力」这一句听起来像函数调用，但它实际意味着
/// **会话内容可以驱动本机动作**：群聊里别人的消息、Agent 抓回来的网页正文，
/// 都能影响模型的选择。所以可执行集合不能由模型决定，只能由客户端代码决定。
/// 枚举 + 每个枚举值在客户端有一个写死的 handler，模型只能在里面选。
///
/// 未知标识一律拒绝（[LocalCapability.fromWire] 返回 null），不做「按名字模糊
/// 猜一个相近能力」——那种容错会把拼写错误变成执行。
///
/// ## 为什么没有 shell / 任意应用启动 / 读写文件
///
/// 这三类是「输入即任意代码」的形状：参数无法用 schema 收敛，只能靠执行时
/// 审批。首批范围定为「打开网页」与「应用内导航」，动作结果有限且不保证可逆；
/// 持久执行账本与同 lease 回执用于防止不确定重投时再次触发副作用。
library;

/// 首批开放给对话调用的本地能力。
///
/// 顺序不代表优先级。**没有**任意应用启动、shell、文件读写/删除、设置项修改、
/// 登出或权限变更：这些能力要么参数无法收敛，要么无从确认副作用，需要单独
/// 的授权模型（见 §6.122 的阶段 2/3）。
enum LocalCapability {
  /// 用系统默认浏览器打开一个 `https` 链接。
  systemOpenUrl('system.open_url'),

  /// 打开客户端的设置页（只导航，不修改任何设置项）。
  appOpenSettings('app.open_settings'),

  /// 打开客户端搜索页并带入一条查询词。
  appOpenSearch('app.open_search');

  const LocalCapability(this.wire);

  /// 契约里的标识（snake_case，与 REST 一致）。
  final String wire;

  /// 解析服务端标识；未知标识返回 null（调用方据此拒绝，不做模糊匹配）。
  static LocalCapability? fromWire(Object? wire) {
    if (wire is! String) return null;
    for (final capability in values) {
      if (capability.wire == wire) return capability;
    }
    return null;
  }
}

/// 一条「设备请执行某能力」的指令。
///
/// 归属字段（[userId] / [deviceId] / [turnId]）是安全前提：设备不能凭指令
/// 自述就相信它是给自己的。执行器在真正动作前会比对当前登录用户与设备，
/// 不一致即拒绝——服务端校验一次，本机再校验一次（纵深防御）。
class LocalCapabilityCommand {
  const LocalCapabilityCommand({
    required this.id,
    required this.capability,
    required this.userId,
    this.deviceId,
    this.turnId,
    this.args = const <String, Object?>{},
    this.createdAt,
    this.expiresAt,
  });

  /// 指令标识。回执与幂等去重都以它为准。
  final String id;

  final LocalCapability capability;

  /// 指令归属的用户（服务端按可信认证上下文填充，客户端只用来核对）。
  final String userId;

  /// 目标设备。解析和执行时都要求非空，缺失时拒绝，不把它当作「任意设备」。
  final String? deviceId;

  /// 触发这条指令的 turn，用于回执关联与服务端审计；实际执行要求非空。
  final String? turnId;

  /// 能力参数。**内容按 [capability] 而定**，由执行器的校验层逐项检查。
  final Map<String, Object?> args;

  final DateTime? createdAt;

  /// 过期时间。解析和执行时都要求有效期限；到达期限的瞬间即视为过期。
  final DateTime? expiresAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'capability': capability.wire,
    'user_id': userId,
    if (deviceId != null) 'device_id': deviceId,
    if (turnId != null) 'turn_id': turnId,
    'args': args,
    if (createdAt != null) 'created_at': createdAt!.toUtc().toIso8601String(),
    if (expiresAt != null) 'expires_at': expiresAt!.toUtc().toIso8601String(),
  };

  /// 严格解析调用载荷。缺失归属/期限或字段类型不合法时返回 null，供 intake
  /// 以原始 command ID 生成拒绝回执，而不是把损坏字段降级成默认值。
  static LocalCapabilityCommand? tryParse(
    Object? json, {
    String? trustedUserId,
  }) {
    if (json is! Map) return null;
    final payloadUserId = _requiredString(json['user_id']);
    final trustedUser = _requiredString(trustedUserId);
    if (payloadUserId != null &&
        trustedUser != null &&
        payloadUserId != trustedUser) {
      return null;
    }
    final id = _requiredString(json['id']);
    final userId = payloadUserId ?? trustedUser;
    final deviceId = _requiredString(json['device_id']);
    final turnId = _requiredString(json['turn_id']);
    if (id == null || userId == null || deviceId == null || turnId == null) {
      return null;
    }
    final capability = LocalCapability.fromWire(json['capability']);
    if (capability == null) return null;

    final expiresAt = _parseDate(json['expires_at']);
    if (expiresAt == null) return null;
    DateTime? createdAt;
    if (json.containsKey('created_at')) {
      createdAt = _parseDate(json['created_at']);
      if (createdAt == null) return null;
    }

    final rawArgs = json['args'];
    if (json.containsKey('args') && rawArgs is! Map) return null;
    if (rawArgs is Map && rawArgs.keys.any((key) => key is! String)) {
      return null;
    }
    return LocalCapabilityCommand(
      id: id,
      capability: capability,
      userId: userId,
      deviceId: deviceId,
      turnId: turnId,
      args: rawArgs is Map
          ? <String, Object?>{
              for (final entry in rawArgs.entries)
                entry.key as String: entry.value,
            }
          : const <String, Object?>{},
      createdAt: createdAt,
      expiresAt: expiresAt,
    );
  }

  static String? _requiredString(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  /// 只取载荷里的指令标识（[tryParse] 失败时仍能回执拒绝）。
  ///
  /// ## 为什么需要它
  ///
  /// [tryParse] 对未知能力返回 null——这是对的（能力闭集由本机决定），但
  /// **静默丢弃**是错的：服务端拿不到回执，只能一直重投，用户侧毫无反应。
  /// 有了标识就能明确回一条 `rejected`，把「这条指令被拒绝」与「设备失联」
  /// 在服务端区分开。标识本身不是凭证，回执也不产生副作用。
  static String? commandIdOf(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    return id is String && id.trim().isNotEmpty ? id : null;
  }

  static DateTime? _parseDate(Object? value) =>
      value is String ? DateTime.tryParse(value)?.toLocal() : null;
}

/// 一条指令的结局。
///
/// [unknown] 表示服务端尚未得到最终结论（[isTerminal] 为 false）；但本机账本会
/// 将它作为「本次执行不可安全重试」的已结算结果保存。同一 payload 重投时必须
/// 重放 unknown，不得再次触发可能已经发生的副作用。
enum LocalCapabilityStatus {
  /// 已执行且确认发出请求。
  done('done'),

  /// 确定失败（能力未授权之外的原因，如系统拒绝打开链接）。
  failed('failed'),

  /// 拒绝执行（未授权、参数非法、归属不符、过期）。
  rejected('rejected'),

  /// 指令已过期，未执行。
  expired('expired'),

  /// 无法确认结果。
  unknown('unknown');

  const LocalCapabilityStatus(this.wire);

  final String wire;
}

/// 设备 API 的可信本机身份。凭据只用于请求头，不提供 JSON 序列化，日志字符串
/// 也会遮蔽凭据。
class LocalCapabilityDeviceIdentity {
  const LocalCapabilityDeviceIdentity({
    required this.userId,
    required this.deviceId,
    required this.credential,
  });

  final String userId;
  final String deviceId;
  final String credential;

  bool get isValid =>
      userId.trim().isNotEmpty &&
      deviceId.trim().isNotEmpty &&
      credential.startsWith('spbd1_');

  @override
  String toString() =>
      'LocalCapabilityDeviceIdentity(userId: $userId, deviceId: $deviceId, credential: [REDACTED])';

  @override
  bool operator ==(Object other) =>
      other is LocalCapabilityDeviceIdentity &&
      userId == other.userId &&
      deviceId == other.deviceId &&
      credential == other.credential;

  @override
  int get hashCode => Object.hash(userId, deviceId, credential);
}

/// 已登记或已撤销的设备 DTO。
class LocalCapabilityDevice {
  const LocalCapabilityDevice({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.credentialVersion,
    required this.createdAt,
    this.lastSeenAt,
    this.revokedAt,
  });

  final String deviceId;
  final String name;
  final String platform;
  final int credentialVersion;
  final DateTime createdAt;
  final DateTime? lastSeenAt;
  final DateTime? revokedAt;

  factory LocalCapabilityDevice.fromJson(Map<String, dynamic> json) {
    final deviceId = _requiredDtoString(json['device_id']);
    final name = _requiredDtoString(json['name']);
    final platform = _requiredDtoString(json['platform']);
    final version = json['credential_version'];
    final createdAt = _parseDate(json['created_at']);
    if (deviceId == null ||
        name == null ||
        platform == null ||
        version is! num ||
        createdAt == null) {
      throw const FormatException('设备 DTO 缺少必需字段');
    }
    return LocalCapabilityDevice(
      deviceId: deviceId,
      name: name,
      platform: platform,
      credentialVersion: version.toInt(),
      createdAt: createdAt,
      lastSeenAt: _optionalDate(json['last_seen_at']),
      revokedAt: _optionalDate(json['revoked_at']),
    );
  }
}

/// 注册/轮换响应。注册幂等重放时服务端不会再次返回 credential。
class LocalCapabilityDeviceEnrollment {
  const LocalCapabilityDeviceEnrollment({
    required this.userId,
    required this.device,
    this.credential,
    this.credentialIssued = false,
  });

  final String userId;
  final LocalCapabilityDevice device;
  final String? credential;
  final bool credentialIssued;

  LocalCapabilityDeviceIdentity? get identity {
    final value = credential;
    if (value == null || value.isEmpty) return null;
    return LocalCapabilityDeviceIdentity(
      userId: userId,
      deviceId: device.deviceId,
      credential: value,
    );
  }

  factory LocalCapabilityDeviceEnrollment.fromJson(
    Map<String, dynamic> json, {
    required String userId,
  }) {
    final rawDevice = json['device'];
    if (rawDevice is! Map) {
      throw const FormatException('设备注册响应缺少 device');
    }
    final issued = json['credential_issued'] == true;
    final credential = _optionalString(json['credential']);
    if (issued && (credential == null || !credential.startsWith('spbd1_'))) {
      throw const FormatException('设备注册响应缺少凭据');
    }
    return LocalCapabilityDeviceEnrollment(
      userId: userId,
      device: LocalCapabilityDevice.fromJson(
        Map<String, dynamic>.from(rawDevice),
      ),
      credential: credential,
      credentialIssued: issued,
    );
  }
}

/// 服务端持久调用状态。
enum LocalCapabilityCallState {
  pending('pending'),
  claimed('claimed'),
  confirmed('confirmed'),
  rejected('rejected'),
  done('done'),
  failed('failed'),
  unknown('unknown'),
  expired('expired'),
  canceled('canceled');

  const LocalCapabilityCallState(this.wire);
  final String wire;

  static LocalCapabilityCallState? fromWire(Object? wire) {
    if (wire is! String) return null;
    for (final state in values) {
      if (state.wire == wire) return state;
    }
    return null;
  }
}

/// 设备领取/恢复接口的命令及 lease DTO。服务端不返回 user_id；使用者必须从
/// 当前经过认证的 session 注入可信 userId，绝不从设备响应中推断归属。
class LocalCapabilityDeviceCall {
  const LocalCapabilityDeviceCall({
    required this.id,
    required this.deviceId,
    required this.turnId,
    required this.state,
    required this.expiresAt,
    required this.createdAt,
    this.groupId,
    this.capabilityWire,
    this.args,
    this.decision,
    this.leaseId,
    this.leaseExpiresAt,
    this.claimCount = 0,
    this.result,
  });

  final String id;
  final String deviceId;
  final String? groupId;
  final String turnId;
  final String? capabilityWire;
  final Map<String, Object?>? args;
  final LocalCapabilityCallState state;
  final String? decision;
  final String? leaseId;
  final DateTime? leaseExpiresAt;
  final DateTime expiresAt;
  final int claimCount;
  final DateTime createdAt;
  final LocalCapabilityResult? result;

  LocalCapabilityCommand? toCommand({required String trustedUserId}) {
    final capability = LocalCapability.fromWire(capabilityWire);
    final payloadArgs = args;
    if (capability == null || payloadArgs == null) return null;
    return LocalCapabilityCommand.tryParse(<String, Object?>{
      'id': id,
      'user_id': trustedUserId,
      'device_id': deviceId,
      'turn_id': turnId,
      'capability': capability.wire,
      'args': payloadArgs,
      'created_at': createdAt.toUtc().toIso8601String(),
      'expires_at': expiresAt.toUtc().toIso8601String(),
    }, trustedUserId: trustedUserId);
  }

  factory LocalCapabilityDeviceCall.fromJson(Map<String, dynamic> json) {
    final id = _requiredDtoString(json['id']);
    final deviceId = _requiredDtoString(json['device_id']);
    final turnId = _requiredDtoString(json['turn_id']);
    final state = LocalCapabilityCallState.fromWire(json['status']);
    final expiresAt = _parseDate(json['expires_at']);
    final createdAt = _parseDate(json['created_at']);
    final rawArgs = json['args'];
    if (id == null ||
        deviceId == null ||
        turnId == null ||
        state == null ||
        expiresAt == null ||
        createdAt == null ||
        (rawArgs != null && rawArgs is! Map)) {
      throw const FormatException('设备调用 DTO 格式无效');
    }
    final rawResult = json['result'];
    LocalCapabilityResult? result;
    if (rawResult is Map) {
      final resultStatus = LocalCapabilityStatus.values.firstWhere(
        (status) => status.wire == rawResult['status'],
        orElse: () => throw const FormatException('未知设备回执状态'),
      );
      result = LocalCapabilityResult(
        commandId: id,
        status: resultStatus,
        detail: _optionalString(rawResult['message']) ?? '',
      );
    }
    final count = json['claim_count'];
    return LocalCapabilityDeviceCall(
      id: id,
      deviceId: deviceId,
      groupId: _optionalString(json['group_id']),
      turnId: turnId,
      capabilityWire: _optionalString(json['capability']),
      args: rawArgs is Map
          ? <String, Object?>{
              for (final entry in rawArgs.entries)
                if (entry.key is String) entry.key as String: entry.value,
            }
          : null,
      state: state,
      decision: _optionalString(json['decision']),
      leaseId: _optionalString(json['lease_id']),
      leaseExpiresAt: _optionalDate(json['lease_expires_at']),
      expiresAt: expiresAt,
      claimCount: count is num ? count.toInt() : 0,
      createdAt: createdAt,
      result: result,
    );
  }
}

String? _requiredDtoString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

DateTime? _optionalDate(Object? value) =>
    value == null ? null : _parseDate(value);

DateTime? _parseDate(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toUtc() : null;

String? _optionalString(Object? value) => value is String ? value : null;

/// 设备 → 服务端回执。
class LocalCapabilityResult {
  const LocalCapabilityResult({
    required this.commandId,
    required this.status,
    this.detail = '',
  });

  final String commandId;
  final LocalCapabilityStatus status;

  /// 给用户看的一句话原因。不写路径、凭据或不必要的正文。
  final String detail;

  bool get isTerminal => status != LocalCapabilityStatus.unknown;

  Map<String, Object?> toJson() => <String, Object?>{
    'command_id': commandId,
    'status': status.wire,
    if (detail.isNotEmpty) 'detail': detail,
  };

  @override
  String toString() =>
      'LocalCapabilityResult($commandId, ${status.wire}, $detail)';
}
