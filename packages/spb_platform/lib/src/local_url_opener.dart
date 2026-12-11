/// 本地能力 `system.open_url` 的**本机 handler**：交给系统默认浏览器。
///
/// ## 为什么复用 [spawnSystemOpen] 而不是新写一套
///
/// 「用默认程序打开一个 URL」的三平台分派已经有一份经过修复的实现（Windows
/// 走 `rundll32`、macOS 走 `open`、Linux 走 `xdg-open`，见 `system_open.dart`
/// 的踩坑记录）。本地能力若自己再 spawn 一遍，就会重现同一批缺陷：Windows
/// 用 `explorer` 打开带 query 的 URL 会得到文件浏览器窗口、成功也返回 1。
///
/// ## 为什么这里再判一次 `https`
///
/// 校验层（`LocalCapabilityPolicy`）已经只放 `https`，这里再拦一次是**刻意
/// 冗余**：本文件的调用方是「把回调接进执行器」的装配代码，而装配最容易在
/// 将来被换成别的校验实现。handler 自己拒绝非 `https`，等于把「只打开网页」
/// 这条底线绑在真正 spawn 的位置上，而不是绑在某份可替换的策略对象上。
///
/// ## 返回值语义（与执行器的 `unknown` 判定配套）
///
/// `true` 是「已发起」而不是「用户看到了」：Windows 的 `rundll32` 退出码恒为
/// 0，无法据以判定浏览器真的起来。真正的「确定失败」只有 spawn 抛异常/退出
/// 码不成功；执行器据此把抛异常记成 `unknown`（副作用可能已发生），把
/// `false` 记成 `failed`。
library;

import 'system_open.dart';

/// 用系统默认浏览器打开 [url]。
class SystemUrlOpener {
  const SystemUrlOpener({
    this.platform,
    this.runner = const SystemProcessRunner(),
  });

  /// 显式平台（测试用）；null = 当前宿主平台。
  final HostPlatform? platform;

  /// 进程执行器（测试可注入，从而在 Linux CI 上断言 macOS/Windows 分支）。
  final ProcessRunner runner;

  /// 实现 `spb_domain` 的 `LocalUrlOpener` 契约。
  Future<bool> call(Uri url) async {
    if (url.scheme.toLowerCase() != 'https') {
      // 不 spawn、不记原始 URL（含 query 的链接可能带一次性令牌）。
      return false;
    }
    return spawnSystemOpen(
      url.toString(),
      platform: platform ?? HostPlatform.current(),
      runner: runner,
    );
  }
}
