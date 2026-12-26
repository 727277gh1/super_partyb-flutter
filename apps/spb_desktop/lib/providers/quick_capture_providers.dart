import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_platform/spb_platform.dart';

import 'api_providers.dart';
import 'chat_providers.dart';
import 'identity_providers.dart';
import 'network_providers.dart';
import 'platform_providers.dart';

/// 桌面生成填入任务随登录身份重建，不能把旧账号的回复交给新账号的输入框。
final quickCaptureFillProvider = Provider<QuickCaptureFillController?>((ref) {
  final caps = ref.watch(desktopCapabilitiesProvider);
  final userId = ref.watch(currentUserIdProvider).value;
  if (caps is! ExternalTextInputHost || userId == null || userId.isEmpty) {
    return null;
  }
  final host = caps as ExternalTextInputHost;
  final stream = ref.watch(chatStreamControllerProvider(userId));
  final task = QuickCaptureReplyTask(
    api: ref.watch(chatApiProvider),
    userId: userId,
    frames: ref.watch(sseClientProvider).frames,
    ensureConnected: stream.ensureConnected,
  );
  final controller = QuickCaptureFillController(
    task: task,
    input: host.externalTextInput,
    target: () => host.quickCaptureTarget,
    hideOverlay: host.hideForTextInsertion,
    restoreOverlay: host.restoreAfterTextInsertionFailure,
  );
  ref.onDispose(controller.dispose);
  return controller;
});

/// 投递事务表：跨页面重建保留固定请求键与受理状态（应用生命周期内）。
final submissionAttemptStoreProvider = Provider<SubmissionAttemptStore>(
  (ref) => SubmissionAttemptStore(),
);

final quickCaptureEnqueueUseCaseProvider = Provider<QuickCaptureEnqueueUseCase>(
  (ref) {
    return QuickCaptureEnqueueUseCase(ref.watch(chatApiProvider));
  },
);

/// 文件拖入能力（桌面端为真实实现，移动端注入空实现）。
///
/// 由 `main.dart` 的 bootstrap 覆盖：这里给默认值让测试与「忘记覆盖」的
/// 场景退化为「不支持拖拽」而不是崩溃。
final dragDropCapabilityProvider = Provider<DragDropCapability>((ref) {
  return const NoopDragDropCapability();
});
