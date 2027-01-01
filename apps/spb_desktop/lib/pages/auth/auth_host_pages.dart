import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';

/// 登录页（接线到认证用例）。
class LoginHostPage extends ConsumerWidget {
  const LoginHostPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LoginPage(
      state: ref.watch(authStateProvider),
      onSignIn: () => ref.read(authControllerProvider).signIn(),
      // 桌面端专属：SSO 在系统浏览器完成，会话 Cookie 落在浏览器里而 Flutter
      // 进程读不到（Linux 无主流 webview 插件）。粘贴导入是登录闭环的入口。
      //
      // 移动端不注入：那边有深链回调（`auth_deeplink.dart`）把授权结果直接
      // 送回进程，不需要用户手工搬运凭证。
      onImportSession: (raw) =>
          ref.read(authControllerProvider).importSession(raw),
      // 微信登录码：PC 显示 6 位码 → 手机打开小程序「我的 → 输入登录码」填入。
      //
      // 桌面端**只**走短码通道（没有可唤起的小程序）：它的价值是「PC 不装
      // 微信也能登录，手机不用对着显示器扫码」。需要手机上有可用的微信小程序。
      onWeChatSignIn: (onShortCode) =>
          ref.read(authControllerProvider).wechatSignIn(onShortCode),
      // 邮箱 magic link：不要求用户在浏览器与本进程之间搬运凭证，是粘贴导入
      // 之外的「无摩擦」路径（邮件可达时优先用它）。
      onEmailSignIn: (email, onSent) =>
          ref.read(authControllerProvider).emailSignIn(email, onSent),
      // 反向登录码（#21）：手机小程序出码 → 本窗口输码。
      //
      // 桌面端最缺的就是这一条：loopback 需要 IdP 注册 public client（#6 未闭环），
      // 邮件通道需要运维配 mailer。而用户手机上通常已经登录着小程序，出一个码
      // 就能把会话搬过来，全程不需要任何服务端配置。
      //
      // 先预览再兑换：码是持有即授权的凭据，必须让用户看到「将登录为 <账号>」
      // 再决定（否则被社工时受害者会无提示地登进别人的账号）。
      onHandoffPreview: (code) => ref.read(handoffPreviewProvider)(code),
      onHandoffSignIn: (code) =>
          ref.read(authControllerProvider).handoffSignIn(code),
      // 「打开微信」按钮**不接**（issue #98）：这条短码的下一跳是「手机上的
      // 微信小程序」，桌面版微信（若有）里没有它；把用户从登录窗口扔进另一个
      // 桌面窗口只会丢掉「本机显示的码」。故桌面端不传，按钮不渲染。
    );
  }
}
