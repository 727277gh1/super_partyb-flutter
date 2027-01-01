import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_features/spb_features.dart';

import '../../providers.dart';

/// 扫码登录确认页（接线到 `QrLoginClient`）。
///
/// 页面本身在 `spb_features`（不依赖 Riverpod / 插件，可独立 widget test），
/// 这里只负责把三个动作接到真实 API 上。
class QrLoginHostPage extends ConsumerWidget {
  const QrLoginHostPage({super.key, required this.scene});

  final String scene;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(qrLoginClientProvider);
    return QrLoginConfirmPage(
      scene: scene,
      // scene 为空说明深链被截断：onLoad 会直接抛出可读文案（不发请求）。
      onLoad: () => client.preview(scene),
      onConfirm: () => client.confirm(scene),
      onDeny: () => client.deny(scene),
      // 完成（确认/拒绝）后离开确认页：它是从外部插入的一次性动作，
      // 留在栈上会让用户按返回又看到「已确认」的空页面。
      onDone: (_) {
        if (context.mounted) Navigator.of(context).maybePop();
      },
    );
  }
}

/// 登录页（接线到认证用例）。
class LoginHostPage extends ConsumerWidget {
  const LoginHostPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LoginPage(
      state: ref.watch(authStateProvider),
      onSignIn: () => ref.read(authControllerProvider).signIn(),
      // 粘贴导入会话**不注入**：那是桌面端的补丁（Linux 读不到浏览器 Cookie）。
      // 移动端已有深链回调把授权结果送回进程，再摆一个「手抄 id_token」的入口
      // 只会多出两类风险：剪贴板（token 会被前台 App 读到）与钓鱼（照客服指示
      // 粘一个 token 就是登进攻击者账号）。另四条登录路径已覆盖各类环境。
      // 微信一键登录：手机上唯一能「一步到位」的路径（同机无法扫码）。
      // 回调把短码回退交回给登录页展示（唤起不可用时的兜底）。
      onWeChatSignIn: (onShortCode) =>
          ref.read(authControllerProvider).wechatSignIn(onShortCode),
      // 邮箱 magic link：不依赖微信、也不要求走完浏览器 SSO 跳转。
      onEmailSignIn: (email, onSent) =>
          ref.read(authControllerProvider).emailSignIn(email, onSent),
      // 反向登录码（#21）：另一台设备上的小程序出码 → 本机输码。
      // 手机端少见（同机时「微信一键」更直接），但换手机/重装/微信不在本机时
      // 它是唯一能把会话搬过来的路径。
      // 先预览再兑换：码是持有即授权的凭据，必须让用户看到「将登录为 <账号>」。
      onHandoffPreview: (code) => ref.read(handoffPreviewProvider)(code),
      onHandoffSignIn: (code) =>
          ref.read(authControllerProvider).handoffSignIn(code),
      // 短码卡片上的「打开微信」：裸 `weixin://` 只把微信**宿主**带到前台，
      // 不涉及小程序深链（那是主体资质，见 idp#17）。未装微信时 `canLaunchUrl`
      // 为 false → 按钮不渲染（死链按钮比缺按钮更费用户）。
      canOpenWeChatHost: () => canLaunchUrl(Uri.parse('weixin://')),
      openWeChatHost: () => launchUrl(
        Uri.parse('weixin://'),
        mode: LaunchMode.externalApplication,
      ),
      // 扫一扫（相机）：浏览器登录页的「App 扫码」码是
      // `https://<host>/idp/qr/<scene>`，扫到之后与**深链**完全同路：投进
      // `qrLoginSceneProvider`，由 `app.dart` 统一跳确认页。
      //
      // 同机场景用户该用上面的「微信一键」（手机扫不了自己的屏幕）；这条是
      // 「另一台设备上的浏览器要登录本机账号」：PC 出码 → 手机扫 → 手机确认。
      onScanQr: ref.read(qrScannerProvider).isSupported
          ? () => ref.read(qrScannerProvider).scan(context)
          : null,
      onQrScanned: (scene) =>
          ref.read(qrLoginSceneProvider.notifier).set(scene),
    );
  }
}

/// 本机门禁锁屏页（issue #94）的接线。
///
/// 页面在 `spb_features`（可无插件测试），这里只把两个动作接到
/// `AuthStateNotifier`：解锁走 [AuthStateNotifier.unlock]（内部会调
/// `BiometricGate.authenticate` 并复用 `restore()` 读回会话），「改用登录」走
/// `signOut()`——清凭证后守卫自动把人送到 `/login`。
class SessionLockHostPage extends ConsumerWidget {
  const SessionLockHostPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(biometricLockPolicyProvider);
    return SessionLockPage(
      allowDeviceCredential: policy.allowDeviceCredential,
      onUnlock: () => ref.read(authControllerProvider).unlock(),
      onUseSignIn: () => ref.read(authControllerProvider).signOut(),
    );
  }
}
