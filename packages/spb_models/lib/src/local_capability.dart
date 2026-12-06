/// 设备本地能力：服务端 → 设备的**指令**与设备 → 服务端的**回执**。
///
/// 状态：**契约候选**。PartyB 尚未提供设备指令与回执的真实接口（见
/// `docs/design-decisions/local-capabilities.md` §6.122），故本文件的字段名
/// 是客户端侧的镜像草稿，不是服务端真源。真源一旦确定，改这里而不是到处
/// 拼字符串。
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
/// 审批。首批范围定为「打开网页」与「应用内导航」，副作用可见、可撤销、
/// 幂等（同一指令重复执行与执行一次的效果相同）。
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

  /// 目标设备。null 表示「服务端未指定」（契约未定前的兼容形态）。
  final String? deviceId;

  /// 触发这条指令的 turn，用于回执关联与服务端审计。
  final String? turnId;

  /// 能力参数。**内容按 [capability] 而定**，由执行器的校验层逐项检查。
  final Map<String, Object?> args;

  final DateTime? createdAt;

  /// 过期时间。设备离线太久时，一条陈旧指令不该在几天后被突然执行。
  final DateTime? expiresAt;

  /// 宽松解析：字段缺失返回 null 而不是抛异常。
  ///
  /// 指令来自服务端，而契约尚未冻结；解析失败的正确结果是**拒绝这条指令**
  /// （记录后回执拒绝），不是让整个下拉循环崩掉。
  static LocalCapabilityCommand? tryParse(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final userId = json['user_id'];
    if (id is! String || id.isEmpty) return null;
    if (userId is! String || userId.isEmpty) return null;
    final capability = LocalCapability.fromWire(json['capability']);
    if (capability == null) return null;
    final rawArgs = json['args'];
    return LocalCapabilityCommand(
      id: id,
      capability: capability,
      userId: userId,
      deviceId: _asString(json['device_id']),
      turnId: _asString(json['turn_id']),
      args: rawArgs is Map
          ? <String, Object?>{
              for (final entry in rawArgs.entries) '${entry.key}': entry.value,
            }
          : const <String, Object?>{},
      createdAt: _asDate(json['created_at']),
      expiresAt: _asDate(json['expires_at']),
    );
  }

  static String? _asString(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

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
    return id is String && id.isNotEmpty ? id : null;
  }

  static DateTime? _asDate(Object? value) =>
      value is String ? DateTime.tryParse(value)?.toLocal() : null;
}

/// 一条指令的结局。
///
/// [unknown] 是**独立的一态**，不是 [failed] 的变体：设备执行到一半断了、
/// 回执丢了、或者本机压根没能确认浏览器是否真的打开过——此时「做过没做过」
/// 不可知。把它当失败会让服务端重试，把用户已经看到的窗口再打开一遍；把它
/// 当成功会在审计里留下一条假的完成记录。
enum LocalCapabilityStatus {
  /// 已执行且确认发出。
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

/// 设备 → 服务端的回执。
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
