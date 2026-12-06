/// 本地能力执行器：把一条**已校验**的指令变成一次本机动作，并给出结论。
///
/// 这是 §6.122 阶段 2 的客户端内核。它不含传输层：没有任何代码会自己去服务端
/// 领指令——通道（谁把指令送进来、回执怎么送回去）属于 PartyB 尚未确定的
/// 契约。这样切分的理由很直接：**传输可以换，安全判定不能换**。等契约落地时
/// 接入的应是「一个循环 + 一次 POST」，而不是把校验逻辑重写一遍。
library;

import 'package:spb_core/spb_core.dart';

import 'local_capability_ledger.dart';
import 'local_capability_policy.dart';

import 'package:spb_models/spb_models.dart';

/// 用系统默认浏览器打开链接；返回 false 表示系统拒绝/无法启动。
typedef LocalUrlOpener = Future<bool> Function(Uri url);

/// 打开设置页（宿主负责路由，执行器不认路由字符串）。
typedef LocalSettingsOpener = Future<void> Function();

/// 打开搜索页并带入查询词（空串 = 只打开搜索页）。
typedef LocalSearchOpener = Future<void> Function(String query);

/// 一次指令的执行器。
class LocalCapabilityExecutor {
  LocalCapabilityExecutor({
    required LocalCapabilityPolicy policy,
    required LocalUrlOpener openUrl,
    required LocalSettingsOpener openSettings,
    required LocalSearchOpener openSearch,
    required String currentUserId,
    String? currentDeviceId,
    LocalCapabilityLedger? ledger,
  }) : _policy = policy,
       _openUrl = openUrl,
       _openSettings = openSettings,
       _openSearch = openSearch,
       _currentUserId = currentUserId,
       _currentDeviceId = currentDeviceId,
       _ledger = ledger ?? LocalCapabilityLedger();

  final LocalCapabilityPolicy _policy;
  final LocalUrlOpener _openUrl;
  final LocalSettingsOpener _openSettings;
  final LocalSearchOpener _openSearch;
  final String _currentUserId;
  final String? _currentDeviceId;
  final LocalCapabilityLedger _ledger;

  /// 执行一条指令，返回要回执给服务端的结论。
  ///
  /// 顺序是刻意的：**归属 → 去重/过期 → 授权与参数 → 动作**。把授权放前会
  /// 让「同一条指令的第二次投递」多走一遍校验并可能给出不同的原因（例如用户
  /// 中途撤了授权），而账本里的结论才是这条指令的真实结局。
  Future<LocalCapabilityResult> execute(
    LocalCapabilityCommand command, {
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();

    if (command.userId != _currentUserId) {
      // 服务端应按可信身份填充 user_id；这里是本机的纵深防御。不记入账本：
      // 它不是「这条指令的结局」，而是「这条指令不该到达这台设备」。
      return LocalCapabilityResult(
        commandId: command.id,
        status: LocalCapabilityStatus.rejected,
        detail: '指令不属于当前登录用户，已拒绝执行',
      );
    }
    final target = command.deviceId;
    if (target != null &&
        _currentDeviceId != null &&
        target != _currentDeviceId) {
      return LocalCapabilityResult(
        commandId: command.id,
        status: LocalCapabilityStatus.rejected,
        detail: '指令不属于当前设备，已拒绝执行',
      );
    }

    final claim = _ledger.claim(command, now: at);
    switch (claim.claim) {
      case LocalCapabilityClaim.settled:
        // 含 `unknown`：副作用可能已经发生过，重跑会重复，改写成 done 会撒谎。
        return claim.previous!;
      case LocalCapabilityClaim.inFlight:
        return LocalCapabilityResult(
          commandId: command.id,
          status: LocalCapabilityStatus.unknown,
          detail: '同一条指令正在执行中，结果未确认',
        );
      case LocalCapabilityClaim.expired:
        return _settle(
          LocalCapabilityResult(
            commandId: command.id,
            status: LocalCapabilityStatus.expired,
            detail: '指令已过期，未执行',
          ),
        );
      case LocalCapabilityClaim.claimed:
        break;
    }

    final plan = _policy.plan(command);
    if (plan is LocalCapabilityPlanRejected) {
      return _settle(
        LocalCapabilityResult(
          commandId: command.id,
          status: LocalCapabilityStatus.rejected,
          detail: plan.reason,
        ),
      );
    }
    final action = (plan as LocalCapabilityPlanReady).action;
    return _settle(await _run(command.id, action));
  }

  Future<LocalCapabilityResult> _run(
    String commandId,
    LocalCapabilityAction action,
  ) async {
    switch (action) {
      case OpenExternalUrl(:final url):
        try {
          final opened = await _openUrl(url);
          return LocalCapabilityResult(
            commandId: commandId,
            status: opened
                ? LocalCapabilityStatus.done
                : LocalCapabilityStatus.failed,
            detail: opened ? '已用默认浏览器打开' : '系统未能打开该链接',
          );
        } on Object catch (e) {
          // spawn 抛异常时无法判定浏览器是否真的起来了：副作用**未知**。
          // 记 unknown 而不是 failed，否则服务端会重试并把窗口再开一次。
          SpbLog.warn('打开链接异常，结果未知', {'error': '$e'});
          return LocalCapabilityResult(
            commandId: commandId,
            status: LocalCapabilityStatus.unknown,
            detail: '打开链接时出错，结果未知',
          );
        }
      case OpenSettingsPage():
        return _runNavigation(
          commandId,
          () => _openSettings(),
          doneDetail: '已打开设置页',
          failedDetail: '打开设置页失败',
        );
      case OpenSearchPage(:final query):
        return _runNavigation(
          commandId,
          () => _openSearch(query),
          doneDetail: query.isEmpty ? '已打开搜索页' : '已在搜索页执行查询',
          failedDetail: '打开搜索页失败',
        );
    }
  }

  /// 应用内导航：失败是**可确认**的（没跳转成就是没跳转），故异常归 failed。
  Future<LocalCapabilityResult> _runNavigation(
    String commandId,
    Future<void> Function() navigate, {
    required String doneDetail,
    required String failedDetail,
  }) async {
    try {
      await navigate();
      return LocalCapabilityResult(
        commandId: commandId,
        status: LocalCapabilityStatus.done,
        detail: doneDetail,
      );
    } on Object catch (e) {
      SpbLog.warn('应用内导航失败', {'error': '$e'});
      return LocalCapabilityResult(
        commandId: commandId,
        status: LocalCapabilityStatus.failed,
        detail: failedDetail,
      );
    }
  }

  LocalCapabilityResult _settle(LocalCapabilityResult result) {
    _ledger.settle(result);
    return result;
  }
}
