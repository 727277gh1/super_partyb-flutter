/// 本地能力指令的**授权集合**与**参数校验**。
///
/// 这是「模型能在白名单里选」的最后一道本地闸门：即使服务端已经批准一条
/// 指令，本机仍要按自己的授权表与参数规则再过一遍。分两步是刻意的——
///
/// - 服务端只看「这个用户的 turn 允许发起什么」；
/// - 本机看「这台设备此刻允许执行什么、参数是否落在安全形态里」。
///
/// 任一步缺失都会把「服务端一个 bug / 一次提示注入」变成真实的副作用。
library;

import 'package:spb_models/spb_models.dart';

/// 用户/设备当前**已授权**的能力集合。
///
/// 默认是空的：没有显式授权就没有任何可执行能力。这与「默认开启、需要时
/// 关闭」相反，因为本地能力的作用面是本机资源，误开的代价不对称。
class LocalCapabilityGrants {
  const LocalCapabilityGrants(this.capabilities);

  /// 空授权（默认值）。
  const LocalCapabilityGrants.none() : capabilities = const <LocalCapability>{};

  final Set<LocalCapability> capabilities;

  bool allows(LocalCapability capability) => capabilities.contains(capability);
}

/// 校验通过后的**具体动作**。
///
/// 执行器只认这几个类型，直接对应本机 handler；模型无处传入「动作字符串」，
/// 因此「打开浏览器」不可能被参数化成「打开某个程序」。
sealed class LocalCapabilityAction {
  const LocalCapabilityAction();
}

/// 用系统默认浏览器打开 [url]（已校验为 `https`、无 userinfo）。
class OpenExternalUrl extends LocalCapabilityAction {
  const OpenExternalUrl(this.url);

  final Uri url;

  @override
  String toString() => 'OpenExternalUrl($url)';
}

/// 打开设置页（只导航）。
class OpenSettingsPage extends LocalCapabilityAction {
  const OpenSettingsPage();
}

/// 打开搜索页并带入 [query]（可能为空串 = 只打开搜索页）。
class OpenSearchPage extends LocalCapabilityAction {
  const OpenSearchPage(this.query);

  final String query;
}

/// 校验结果：要么是一个可执行动作，要么是一句给用户看的拒绝原因。
sealed class LocalCapabilityPlan {
  const LocalCapabilityPlan();
}

class LocalCapabilityPlanReady extends LocalCapabilityPlan {
  const LocalCapabilityPlanReady(this.action);

  final LocalCapabilityAction action;
}

class LocalCapabilityPlanRejected extends LocalCapabilityPlan {
  const LocalCapabilityPlanRejected(this.reason);

  final String reason;
}

/// 参数规则与授权检查。
class LocalCapabilityPolicy {
  const LocalCapabilityPolicy({
    this.grants = const LocalCapabilityGrants.none(),
    this.maxUrlLength = 2048,
    this.maxQueryLength = 200,
  });

  final LocalCapabilityGrants grants;

  /// 链接长度上限：过长的 URL 通常是数据外带或钓鱼混淆，不是正常导航。
  final int maxUrlLength;

  /// 查询词长度上限（搜索结果由客户端自己请求，服务端不参与）。
  final int maxQueryLength;

  /// 把一条指令折算成动作，或给出拒绝原因。
  ///
  /// 不做任何 IO，也不读时钟：同样的输入永远得到同样的结论，便于无头穷举。
  LocalCapabilityPlan plan(LocalCapabilityCommand command) {
    if (!grants.allows(command.capability)) {
      return LocalCapabilityPlanRejected(
        '当前设备未授权能力：${command.capability.wire}',
      );
    }
    final allowedArgs = switch (command.capability) {
      LocalCapability.systemOpenUrl => const <String>{'url'},
      LocalCapability.appOpenSettings => const <String>{},
      LocalCapability.appOpenSearch => const <String>{'query'},
    };
    if (command.args.keys.any((key) => !allowedArgs.contains(key))) {
      return const LocalCapabilityPlanRejected('指令包含未知参数，已拒绝执行');
    }
    switch (command.capability) {
      case LocalCapability.systemOpenUrl:
        return _planOpenUrl(command.args['url']);
      case LocalCapability.appOpenSettings:
        return const LocalCapabilityPlanReady(OpenSettingsPage());
      case LocalCapability.appOpenSearch:
        return _planSearch(command.args['query']);
    }
  }

  LocalCapabilityPlan _planOpenUrl(Object? raw) {
    if (raw is! String || raw.isEmpty) {
      return const LocalCapabilityPlanRejected('缺少要打开的链接');
    }
    if (raw.length > maxUrlLength) {
      return const LocalCapabilityPlanRejected('链接过长，已拒绝打开');
    }
    if (_hasControlOrSpace(raw)) {
      // 空白与换行在系统 URL 处理链里是「截断/拼接」的分界，放过去等于让
      // 一段参数变成两段。合法 URL 该用 % 编码，不需要原样空格。
      return const LocalCapabilityPlanRejected('链接含空白或控制字符，已拒绝打开');
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme) {
      return const LocalCapabilityPlanRejected('链接格式不合法，已拒绝打开');
    }
    // 先判 scheme 再判 host：`file:///etc/passwd` 的 host 是空的，若先判 host
    //，用户看到的会是「格式不合法」而不是真正的原因（协议不对）。
    //
    // 只放 `https`：`file:` 读本地、`javascript:`/`data:` 在浏览器里执行、
    // `intent:`/`market:` 拉起应用商店，这些都不是「打开一个网页」。
    if (uri.scheme.toLowerCase() != 'https') {
      return const LocalCapabilityPlanRejected('只允许打开 https 链接');
    }
    if (uri.host.isEmpty) {
      return const LocalCapabilityPlanRejected('链接格式不合法，已拒绝打开');
    }
    if (uri.userInfo.isNotEmpty) {
      // `https://trusted.com:pass@evil.com` 在视觉上冒充可信域名。
      return const LocalCapabilityPlanRejected('链接含账号信息，已拒绝打开');
    }
    return LocalCapabilityPlanReady(OpenExternalUrl(uri));
  }

  LocalCapabilityPlan _planSearch(Object? raw) {
    if (raw == null) return const LocalCapabilityPlanReady(OpenSearchPage(''));
    if (raw is! String) {
      return const LocalCapabilityPlanRejected('搜索词格式不合法');
    }
    final query = raw.trim();
    if (query.length > maxQueryLength) {
      return const LocalCapabilityPlanRejected('搜索词过长，已拒绝执行');
    }
    if (_hasControl(query)) {
      return const LocalCapabilityPlanRejected('搜索词含控制字符，已拒绝执行');
    }
    return LocalCapabilityPlanReady(OpenSearchPage(query));
  }

  static bool _hasControlOrSpace(String value) =>
      _hasControl(value) || value.contains(RegExp(r'[\s]'));

  static bool _hasControl(String value) =>
      value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);
}
