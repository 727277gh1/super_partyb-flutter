/// 指令去重与**结果未知不重跑**的本机账本。
///
/// 服务端按「至少一次」投递（网络抖动、回执丢失、设备重连都会让同一条指令
/// 再来一次）。设备端必须自己记住哪些指令已经处理过，否则「打开浏览器」会
/// 在用户已经看到一个窗口后再开一个。
///
/// ## 为什么未知结果要单独记账
///
/// 副作用可能已经发生、但本机没能确认（进程被杀、浏览器启动结果不可判定）。
/// 这时重跑有风险，报成功是撒谎。账本因此保留 `unknown`，后续同一指令再投递
/// 时直接返回原来那条 `unknown`，既不重跑也不改写成 done。
///
/// ## 为什么账本是不落盘的（当前）
///
/// 进程内去重挡得住短时间的重投；跨重启的幂等需要持久化，而那属于契约里的
/// 「恢复语义」——服务端真源确定后再接，先把纯逻辑与不变量立起来。
library;

import 'package:spb_models/spb_models.dart';

/// 领取一条指令时账本给出的结论。
enum LocalCapabilityClaim {
  /// 可以执行（已登记为在途）。
  claimed,

  /// 该指令此前已有结论，返回原结果，不重跑副作用。
  settled,

  /// 同一条指令正在执行中（并发重投）。
  inFlight,

  /// 已过期，不执行。
  expired,
}

class LocalCapabilityClaimResult {
  const LocalCapabilityClaimResult(this.claim, [this.previous]);

  final LocalCapabilityClaim claim;

  /// [LocalCapabilityClaim.settled] 时的原结论。
  final LocalCapabilityResult? previous;
}

/// 有界的指令账本（按插入序淘汰最旧记录）。
class LocalCapabilityLedger {
  LocalCapabilityLedger({this.capacity = 500})
    : assert(capacity > 0, '账本容量必须为正数');

  /// 保留多少条已结论记录。超出的按插入序淘汰。
  ///
  /// 有界是刻意的：设备的服务端指令是无限的，账本无限增长就是内存泄漏。
  final int capacity;

  final Map<String, LocalCapabilityResult> _settled =
      <String, LocalCapabilityResult>{};
  final Set<String> _inFlight = <String>{};

  /// 领取 [command]：打印「现在可以执行吗」，可以时同时登记为在途。
  LocalCapabilityClaimResult claim(
    LocalCapabilityCommand command, {
    required DateTime now,
  }) {
    final previous = _settled[command.id];
    if (previous != null) {
      return LocalCapabilityClaimResult(LocalCapabilityClaim.settled, previous);
    }
    if (_inFlight.contains(command.id)) {
      return const LocalCapabilityClaimResult(LocalCapabilityClaim.inFlight);
    }
    final expiresAt = command.expiresAt;
    if (expiresAt != null && now.isAfter(expiresAt)) {
      return const LocalCapabilityClaimResult(LocalCapabilityClaim.expired);
    }
    _inFlight.add(command.id);
    return const LocalCapabilityClaimResult(LocalCapabilityClaim.claimed);
  }

  /// 记录结论并释放「在途」标记。
  void settle(LocalCapabilityResult result) {
    _inFlight.remove(result.commandId);
    _settled[result.commandId] = result;
    while (_settled.length > capacity) {
      _settled.remove(_settled.keys.first);
    }
  }

  /// 该指令已记录的结论（没有则 null）。
  LocalCapabilityResult? resultFor(String commandId) => _settled[commandId];

  /// 当前在途条数（诊断用；正常执行完应回到 0）。
  int get inFlightCount => _inFlight.length;
}
