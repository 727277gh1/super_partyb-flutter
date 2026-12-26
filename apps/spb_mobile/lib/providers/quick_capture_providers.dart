import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';

/// 带附件的无归属入口用例（悬浮输入窗用）。
///
/// ## 为什么**只**保留这一条链路
///
/// 服务端有两条无归属入口：
///
/// | 端点 | 返回 | 附件 |
/// |---|---|---|
/// | `/me/quick-capture` | 同步返回归属 group_id | ❌ |
/// | `/me/quick-capture/enqueue` | 异步投递，拿不到 groupId | ✅ |
///
/// 本端曾把两条都接上（各自一个页面、一个 provider、一个路由）。现在只留
/// enqueue：同步那条的**唯一入口早已指向本链路**（对话列表的 FAB），而纯文本
/// 场景下两者行为等价（都落到服务端分类链判定的同一个 group，差别只是
/// 「本页能否立刻导航过去」）。保留功能更弱的那个反而误导用户。
///
/// 桌面端已先做过同一取舍（commit 1866b14），本端此前只删了页面与路由、
/// 遗留了 provider，故一并清掉。共享库里的 `QuickCapturePage` 也在 2026-12
/// 一并删除（同样无生产调用点）；`QuickCaptureUseCase` 保留，它是同步端点
/// 的客户端封装，与服务端仍存在的该端点对应。
///
/// ## 为什么不需要 userId
///
/// 与桌面端一致：`/me/*` 是用户级端点，服务端从网关注入的会话里解析身份，
/// 不接受路径参数。故这里不读 `currentUserIdProvider`——那会平白引入一个
/// 异步依赖（userId 未就绪时本 provider 就无法构造，而它本不依赖 userId）。
final externalQuickCaptureProvider = Provider<ExternalQuickCapture?>(
  (ref) => null,
);

final externalQuickCaptureBridgeProvider = Provider<ExternalQuickCaptureBridge>(
  (ref) => const ExternalQuickCaptureBridge(),
);

// 临时 engine 内保留读取结果；页面重建及前后台切换不重新读取剪贴板。
final quickCaptureClipboardProvider = FutureProvider<ExternalQuickCapture>(
  (ref) => ref.watch(externalQuickCaptureBridgeProvider).readClipboard(),
);

/// 投递事务表：跨页面重建保留固定请求键与受理状态（应用生命周期内）。
final submissionAttemptStoreProvider = Provider<SubmissionAttemptStore>(
  (ref) => SubmissionAttemptStore(),
);

final quickCaptureEnqueueUseCaseProvider = Provider<QuickCaptureEnqueueUseCase>(
  (ref) {
    return QuickCaptureEnqueueUseCase(ref.watch(chatApiProvider));
  },
);

/// 文件拖入能力（移动端恒为空实现：触屏没有「拖入」这个交互）。
///
/// ## 为什么移动端也保留这个 provider（而不是在路由里直接传常量）
///
/// [OverlayQuickCapturePage] 要求一个非空的能力对象。移动端注入空实现后，
/// 页面上的「添加文件」按钮**仍然可用**——它走 `pickFilesForOverlay()`
/// （系统文件选择器），与拖拽是两条独立路径（见 `overlay_files.dart`）。
/// 空实现只影响「拖拽区」的存在，不影响附件功能。
///
/// 移动端不覆盖成真实实现：`desktop_drop` 在 Android/iOS 上不支持拖入。
final dragDropCapabilityProvider = Provider<DragDropCapability>((ref) {
  return const NoopDragDropCapability();
});
