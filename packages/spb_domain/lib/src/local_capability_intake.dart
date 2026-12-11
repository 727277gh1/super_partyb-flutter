/// 设备指令的**入口**：把服务端下发的一条原始载荷变成「一次执行 + 一条回执」。
///
/// 这是 §6.122 里传输层与判定内核之间唯一的接缝：通道（轮询、SSE、将来的
/// 推送）只需调用 [LocalCapabilityIntake.receive]，再把非 null 的返回值回传
/// 服务端——不必知道能力闭集、授权表或去重账本长什么样。这样契约一变，改的
/// 是通道；校验语义不用重写。
///
/// ## 为什么「解析失败」也要回执
///
/// 三条路径分开处理，因为它们的正确结局不同：
///
/// | 载荷 | 结局 |
/// |---|---|
/// | 解析成功 | 交给执行器（归属/账本/授权/动作各有结论） |
/// | 有 `id` 但解析失败（未知能力、缺 `user_id`…） | **回 `rejected`** |
/// | 连 `id` 都没有 | 丢弃并记日志（无从回执，也无从对账） |
///
/// 中间那行是重点：未知能力被静默丢弃时，服务端只能一直重投，用户毫无反应。
/// 回一条明确的拒绝，才能让「本机没有这个能力」与「设备掉线」在服务端区分开。
library;

import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'local_capability_executor.dart';

/// 指令入口：载荷进，回执出。
class LocalCapabilityIntake {
  LocalCapabilityIntake({required LocalCapabilityExecutor executor})
    : _executor = executor;

  final LocalCapabilityExecutor _executor;

  /// 处理一条服务端下发的原始指令。
  ///
  /// 返回 null 表示这条载荷连指令标识都没有——**不要**伪造一条回执：没有
  /// 标识的回执在服务端无法对账，只会变成垃圾数据。
  Future<LocalCapabilityResult?> receive(
    Object? payload, {
    DateTime? now,
  }) async {
    final command = LocalCapabilityCommand.tryParse(payload);
    if (command != null) {
      return _executor.execute(command, now: now);
    }

    final id = LocalCapabilityCommand.commandIdOf(payload);
    if (id == null) {
      // 只记结构特征，不把整条载荷写进日志：它可能带着模型生成的正文。
      SpbLog.warn('丢弃既无法识别又没有标识的设备指令', {'is_map': payload is Map});
      return null;
    }

    final reason = _rejectReason(payload);
    SpbLog.warn('设备指令未通过解析，回执拒绝', {'command_id': id, 'reason': reason});
    return LocalCapabilityResult(
      commandId: id,
      status: LocalCapabilityStatus.rejected,
      detail: reason,
    );
  }

  /// 给出「为什么没通过解析」的**具体**原因。
  ///
  /// 笼统的「格式错误」会让排查变成猜谜：是模型选了本机没有的能力，还是
  /// 服务端少填了归属？两者要修的地方完全不同。
  static String _rejectReason(Object? payload) {
    if (payload is! Map) return '指令格式不合法，已拒绝执行';
    final capability = payload['capability'];
    if (capability is! String || capability.isEmpty) {
      return '指令缺少能力标识，已拒绝执行';
    }
    if (LocalCapability.fromWire(capability) == null) {
      // 不回显未知标识之外的东西：载荷来自模型，正文可能很长。
      return '未知能力标识，已拒绝执行';
    }
    final userId = payload['user_id'];
    if (userId is! String || userId.trim().isEmpty) {
      return '指令缺少归属用户，已拒绝执行';
    }
    final deviceId = payload['device_id'];
    if (deviceId is! String || deviceId.trim().isEmpty) {
      return '指令缺少目标设备，已拒绝执行';
    }
    final turnId = payload['turn_id'];
    if (turnId is! String || turnId.trim().isEmpty) {
      return '指令缺少 turn 归属，已拒绝执行';
    }
    final expiresAt = payload['expires_at'];
    if (expiresAt is! String || DateTime.tryParse(expiresAt) == null) {
      return '指令缺少有效期限，已拒绝执行';
    }
    if (payload.containsKey('created_at')) {
      final createdAt = payload['created_at'];
      if (createdAt is! String || DateTime.tryParse(createdAt) == null) {
        return '指令时间格式不合法，已拒绝执行';
      }
    }
    final args = payload['args'];
    if (payload.containsKey('args') && args is! Map) {
      return '指令参数格式不合法，已拒绝执行';
    }
    if (args is Map && args.keys.any((key) => key is! String)) {
      return '指令参数格式不合法，已拒绝执行';
    }
    return '指令格式不合法，已拒绝执行';
  }
}
