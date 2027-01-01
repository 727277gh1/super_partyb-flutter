/// 本地能力执行器：把一条**已校验**的指令变成一次本机动作，并给出结论。
///
/// 这是本地能力的纯 Dart 执行内核。生产协调器负责调用服务端设备协议、持久化
/// 领取/执行门闩并恢复回执；本执行器只负责本机归属、参数、授权和 handler 边界。
/// 这样传输与平台可替换，安全判定仍可独立测试。
library;

import 'package:spb_core/spb_core.dart';

import 'local_capability_ledger.dart';
import 'local_capability_policy.dart';

import 'package:spb_models/spb_models.dart';

/// 用系统默认浏览器发起链接打开请求；返回 false 表示系统拒绝或无法发起。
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

  LocalCapabilityPolicy _policy;
  final LocalUrlOpener _openUrl;
  final LocalSettingsOpener _openSettings;
  final LocalSearchOpener _openSearch;
  final String _currentUserId;
  final String? _currentDeviceId;
  final LocalCapabilityLedger _ledger;

  /// 授权变化时替换即时策略；后续调用使用最新授权集合。
  void updatePolicy(LocalCapabilityPolicy policy) => _policy = policy;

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

    if (command.id.trim().isEmpty) {
      return _rejected(command.id, '指令缺少标识，已拒绝执行');
    }
    if (_currentUserId.trim().isEmpty) {
      return _rejected(command.id, '当前登录用户身份缺失，已拒绝执行');
    }
    if (command.userId.trim().isEmpty) {
      return _rejected(command.id, '指令缺少归属用户，已拒绝执行');
    }
    if (command.userId != _currentUserId) {
      // 服务端应按可信身份填充 user_id；这里是本机的纵深防御。
      return _rejected(command.id, '指令不属于当前登录用户，已拒绝执行');
    }
    final target = command.deviceId;
    final currentDevice = _currentDeviceId;
    if (target == null ||
        target.trim().isEmpty ||
        currentDevice == null ||
        currentDevice.trim().isEmpty) {
      return _rejected(command.id, '指令或当前设备身份缺失，已拒绝执行');
    }
    if (target != currentDevice) {
      return _rejected(command.id, '指令不属于当前设备，已拒绝执行');
    }
    if (command.turnId == null || command.turnId!.trim().isEmpty) {
      return _rejected(command.id, '指令缺少 turn 归属，已拒绝执行');
    }
    if (command.expiresAt == null) {
      return _rejected(command.id, '指令缺少有效期限，已拒绝执行');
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
      case LocalCapabilityClaim.payloadConflict:
        return _rejected(command.id, '同一指令标识对应不同内容，已拒绝执行');
      case LocalCapabilityClaim.expired:
        return _settle(
          command,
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
        command,
        LocalCapabilityResult(
          commandId: command.id,
          status: LocalCapabilityStatus.rejected,
          detail: plan.reason,
        ),
      );
    }
    final action = (plan as LocalCapabilityPlanReady).action;
    return _settle(command, await _run(command.id, action));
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
            detail: opened ? '已发起打开链接请求' : '系统未能发起打开链接请求',
          );
        } on Object catch (_) {
          // 注入的 handler 抛异常时无法判定副作用是否已经发生：标记为 unknown，
          // 不能按明确失败重试；本机账本会对相同 payload 重放该结论。
          SpbLog.warn('打开链接异常，结果未知');
          return LocalCapabilityResult(
            commandId: commandId,
            status: LocalCapabilityStatus.unknown,
            detail: '发起打开链接请求时出错，结果未知',
          );
        }
      case OpenSettingsPage():
        return _runNavigation(
          commandId,
          () => _openSettings(),
          doneDetail: '已发起设置页导航',
          failedDetail: '打开设置页失败',
        );
      case OpenSearchPage(:final query):
        return _runNavigation(
          commandId,
          () => _openSearch(query),
          doneDetail: '已发起搜索页导航',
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
    } on Object catch (_) {
      SpbLog.warn('应用内导航失败');
      return LocalCapabilityResult(
        commandId: commandId,
        status: LocalCapabilityStatus.failed,
        detail: failedDetail,
      );
    }
  }

  LocalCapabilityResult _rejected(String commandId, String detail) =>
      LocalCapabilityResult(
        commandId: commandId,
        status: LocalCapabilityStatus.rejected,
        detail: detail,
      );

  LocalCapabilityResult _settle(
    LocalCapabilityCommand command,
    LocalCapabilityResult result,
  ) {
    _ledger.settle(command, result);
    return result;
  }
}
