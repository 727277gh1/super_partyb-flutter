import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 退出悬浮窗形态（若当前处于该形态）。
///
/// 见 `QuickCaptureHostPage` 的说明：能力接口自己持有唯一真相
/// （`isOverlayModeActive`），故这里无需在 UI 侧另存状态。
void _exitOverlayWindow(WidgetRef ref, {bool showMainWindow = false}) {
  final caps = ref.read(desktopCapabilitiesProvider);
  if (caps is OverlayWindowController) {
    final overlay = caps as OverlayWindowController;
    if (overlay.isOverlayModeActive) {
      // 不 await：调用方正在关窗导航，等待会让界面卡住一帧；
      // 还原失败已在能力层内部记日志。
      unawaited(overlay.exitOverlayMode(showMainWindow: showMainWindow));
    }
  }
}

/// 把悬浮窗高度贴合到内容高度。
///
/// ## 为什么 fire-and-forget
///
/// 这是布局回调（每次内容尺寸变化都会来一次），等待平台通道会让输入卡顿；
/// 失败已在能力层记日志（且只影响观感）。与 [_exitOverlayWindow] 同一取向。
///
/// 能力接口未实现该契约时（移动端/测试桩）静默跳过。
void _fitOverlayWindow(WidgetRef ref, double contentHeight) {
  final caps = ref.read(desktopCapabilitiesProvider);
  if (caps is OverlayWindowController) {
    unawaited(
      (caps as OverlayWindowController).fitOverlayContentHeight(contentHeight),
    );
  }
}

/// 全局悬浮输入窗（带附件）。
///
/// 桌面端没有多窗口（见 `bootstrap.dart` 的类文档）：按 `Alt+Space` 时主窗口
/// 临时切换为置顶窗，退出时还原。普通快速输入按内容贴合高度，免手助手
/// 使用竖向窗口，长对话在页面内滚动。
///
/// ## 为什么用 enqueue 而非 quick-capture
///
/// 只有 enqueue 支持附件（附件的「落用户级暂存区 → 建 turn 时搬进 workspace」
/// 这条链路只存在于 MQ 渠道）。纯文本场景两者等价，但同一入口不应因有无附件
/// 而改变返回语义，故统一走 enqueue。
///
/// ## 为什么提交成功后不导航
///
/// enqueue 是异步投递（worker 消费后才建 turn），本页拿不到 groupId。
/// 结果由主窗口订阅 SSE 呈现——用户可以在主窗口看到新对话出现。
class QuickCaptureHostPage extends ConsumerWidget {
  const QuickCaptureHostPage({super.key, this.handsFree = false});

  /// 免手模式只换布局与默认开麦；提交、语音会话与发送门控完全复用。
  final bool handsFree;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final useCase = ref.watch(quickCaptureEnqueueUseCaseProvider);
    final fill = ref.watch(quickCaptureFillProvider);
    final userId = ref.watch(currentUserIdProvider).value;
    // 助手页标题用的 agent 名称表；未加载完成时传 null（页面显示「助手」）。
    final agentNames = ref.watch(agentNamesProvider).value;
    final caps = ref.watch(desktopCapabilitiesProvider);
    final host = caps is ExternalTextInputHost
        ? caps as ExternalTextInputHost
        : null;

    final foreground = ref.watch(appForegroundProvider);
    if (handsFree) {
      // 展开只切换窗口形态。尺寸变化时重新判断是否显示展开菜单。
      final canExpand =
          MediaQuery.sizeOf(context).width < WindowSpec.main.minWidth &&
          caps is OverlayWindowController &&
          (caps as OverlayWindowController).isOverlayModeActive;
      return AssistantPage(
        onExpand: canExpand
            ? () => _exitOverlayWindow(ref, showMainWindow: true)
            : null,
        fillController: fill,
        fillMode: host?.quickCaptureFillMode,
        voiceActivation: ref.watch(voiceActivationProvider),
        handsFreeWakeIntent: ref.watch(handsFreeWakeIntentProvider),
        // 决策只产出候选：是否发送仍由页面/领域资格决定（V2 不自动发送）。
        voiceDecide: ref.watch(voiceDecisionApiProvider).decide,
        voiceEdit: ref.watch(voiceDraftEditApiProvider).edit,
        // 可取消注入：离页/停止/切账号/手改草稿时真正中止在途请求。
        voiceDecideCancellable: cancellableVoiceDecide(
          ref.watch(voiceDecisionApiProvider),
        ),
        voiceEditCancellable: cancellableVoiceDraftEdit(
          ref.watch(voiceDraftEditApiProvider),
        ),
        // 桌面端是**单窗口**：`showWindow(settings)` 会把当前路由换成 `/settings`
        // 并还原窗口形态，悬浮窗里的草稿随之消失（即 `settingsDiscardsDraft`
        // 保持默认的 true，页面会先弹确认框）。
        onOpenSettings: () async {
          await ref
              .read(desktopCapabilitiesProvider)
              .showWindow(WindowRole.settings);
        },
        submit:
            ({
              required input,
              required attachments,
              onUploadProgress,
              attempt,
              canEnqueue,
            }) => useCase.submit(
              input: input,
              attachments: attachments,
              onUploadProgress: onUploadProgress,
              attempt: attempt,
              canEnqueue: canEnqueue,
            ),
        submissionStore: ref.watch(submissionAttemptStoreProvider),
        submissionAccountId: () => ref.read(currentUserIdProvider).value ?? '',
        submissionActive: () => foreground.isForeground,
        voiceSendSettings: ref.watch(voiceSendSettingsProvider),
        handsFreeTtsEnabled:
            ref
                .watch(voiceSendPreferencesProvider)
                .value
                ?.handsFreeTtsEnabled ??
            false,
        onHandsFreeTtsChanged: (enabled) => ref
            .read(voiceSendPreferencesProvider.notifier)
            .setHandsFreeTtsEnabled(enabled),
        handsFreeStatusTtsEnabled:
            ref
                .watch(voiceSendPreferencesProvider)
                .value
                ?.handsFreeStatusTtsEnabled ??
            false,
        onHandsFreeStatusTtsChanged: (enabled) => ref
            .read(voiceSendPreferencesProvider.notifier)
            .setHandsFreeStatusTtsEnabled(enabled),
        handsFreeDeliveryMode: ref
            .watch(voiceSendPreferencesProvider)
            .value
            ?.handsFreeDeliveryMode,
        onHandsFreeDeliveryModeChanged: (mode) => ref
            .read(voiceSendPreferencesProvider.notifier)
            .setHandsFreeDeliveryMode(mode),
        systemTts: ref.watch(systemTtsProvider),
        // 免手页始终观察已受理请求的正文；开启播报时随提交请求启用目标群 TTS。
        loadTurns: HandsFreeTurnLoader(api: ref.read(chatApiProvider)).call,
        createVoiceReply: !handsFree || userId == null || userId.isEmpty
            ? null
            : () {
                final stream = ref.read(chatStreamControllerProvider(userId));
                return QuickCaptureVoiceReply(
                  api: ref.read(chatApiProvider),
                  userId: userId,
                  frames: ref.read(sseClientProvider).frames,
                  ensureConnected: stream.ensureConnected,
                );
              },
        loadVoiceReplyMedia: (file, cache) => loadAgentMediaFromUfs(
          ufs: ref.read(ufsApiProvider),
          file: file,
          cache: cache,
        ),
        createVoiceReplyPlayer: ref.watch(mediaPlaybackFactoryProvider),
        screenAwake: ref.watch(screenAwakeProvider),
        // 助手页标题里的 agent 名：服务端 group 列表不带名字，名称表在装配层。
        // 只在轮次绑定后才有 agent_id，未知名时页面显示中性的「助手」。
        agentNameOf: agentNames == null ? null : (id) => agentNames[id],
        loadAgent: (agentId) => ref.read(agentsApiProvider).getAgent(agentId),
        autoStartVoice: true,
        dragDrop: ref.watch(dragDropCapabilityProvider),
        // 固定视口内滚动，不按回复长度调整窗口高度。
        onClose: () {
          // ## 为什么这里直接调能力接口，而不是经 DesktopIntegration
          //
          // 悬浮模式暂时改变了主窗口的尺寸和置顶状态。
          // 这条路径（Esc 清空后关窗 / 提交成功）**不经过** `showWindow`，故不会
          // 被 DesktopIntegration 自动还原——不还原的话窗口会一直保持悬浮尺寸
          // 置顶，用户回到主界面后窗口再也放不大。
          //
          // 走能力接口而非 DesktopIntegration 的原因：后者由 `app.dart` 创建，
          // 而本文件被 `app.dart` import——互相引用会形成 import 环。能力接口
          // 本就通过 Provider 可达，且 `isOverlayModeActive` 是唯一真相，
          // 重复调用安全（未进入时是空操作）。
          _exitOverlayWindow(ref);
          if (context.mounted) {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go(SpbRoutes.workOverview);
            }
          }
        },
      );
    }
    return OverlayQuickCapturePage(
      fillController: fill,
      fillMode: host?.quickCaptureFillMode,
      onOpenHandsFree: handsFree
          ? null
          : () {
              _exitOverlayWindow(ref, showMainWindow: true);
              if (context.canPop()) {
                context.pushReplacement(SpbRoutes.handsFree);
              } else {
                context.go(SpbRoutes.handsFree);
              }
            },
      voiceActivation: ref.watch(voiceActivationProvider),
      handsFreeWakeIntent: handsFree
          ? ref.watch(handsFreeWakeIntentProvider)
          : null,
      // 决策只产出候选：是否发送仍由页面/领域资格决定（V2 不自动发送）。
      voiceDecide: ref.watch(voiceDecisionApiProvider).decide,
      voiceEdit: ref.watch(voiceDraftEditApiProvider).edit,
      // 可取消注入：离页/停止/切账号/手改草稿时真正中止在途请求。
      voiceDecideCancellable: cancellableVoiceDecide(
        ref.watch(voiceDecisionApiProvider),
      ),
      voiceEditCancellable: cancellableVoiceDraftEdit(
        ref.watch(voiceDraftEditApiProvider),
      ),
      // 桌面端是**单窗口**：`showWindow(settings)` 会把当前路由换成 `/settings`
      // 并还原窗口形态，悬浮窗里的草稿随之消失（即 `settingsDiscardsDraft`
      // 保持默认的 true，页面会先弹确认框）。
      onOpenSettings: () async {
        await ref
            .read(desktopCapabilitiesProvider)
            .showWindow(WindowRole.settings);
      },
      submit:
          ({
            required input,
            required attachments,
            onUploadProgress,
            attempt,
            canEnqueue,
          }) => useCase.submit(
            input: input,
            attachments: attachments,
            onUploadProgress: onUploadProgress,
            attempt: attempt,
            canEnqueue: canEnqueue,
          ),
      submissionStore: ref.watch(submissionAttemptStoreProvider),
      submissionAccountId: () => ref.read(currentUserIdProvider).value ?? '',
      submissionActive: () => foreground.isForeground,
      voiceSendSettings: ref.watch(voiceSendSettingsProvider),
      handsFreeTtsEnabled:
          ref.watch(voiceSendPreferencesProvider).value?.handsFreeTtsEnabled ??
          false,
      onHandsFreeTtsChanged: (enabled) => ref
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeTtsEnabled(enabled),
      handsFreeStatusTtsEnabled:
          ref
              .watch(voiceSendPreferencesProvider)
              .value
              ?.handsFreeStatusTtsEnabled ??
          false,
      onHandsFreeStatusTtsChanged: (enabled) => ref
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeStatusTtsEnabled(enabled),
      handsFreeDeliveryMode: ref
          .watch(voiceSendPreferencesProvider)
          .value
          ?.handsFreeDeliveryMode,
      onHandsFreeDeliveryModeChanged: (mode) => ref
          .read(voiceSendPreferencesProvider.notifier)
          .setHandsFreeDeliveryMode(mode),
      systemTts: ref.watch(systemTtsProvider),
      // 免手页始终观察已受理请求的正文；开启播报时随提交请求启用目标群 TTS。
      loadTurns: HandsFreeTurnLoader(api: ref.read(chatApiProvider)).call,
      createVoiceReply: !handsFree || userId == null || userId.isEmpty
          ? null
          : () {
              final stream = ref.read(chatStreamControllerProvider(userId));
              return QuickCaptureVoiceReply(
                api: ref.read(chatApiProvider),
                userId: userId,
                frames: ref.read(sseClientProvider).frames,
                ensureConnected: stream.ensureConnected,
              );
            },
      loadVoiceReplyMedia: (file, cache) => loadAgentMediaFromUfs(
        ufs: ref.read(ufsApiProvider),
        file: file,
        cache: cache,
      ),
      createVoiceReplyPlayer: ref.watch(mediaPlaybackFactoryProvider),
      screenAwake: ref.watch(screenAwakeProvider),
      // 助手页标题里的 agent 名：服务端 group 列表不带名字，名称表在装配层。
      // 只在轮次绑定后才有 agent_id，未知名时页面显示中性的「助手」。
      agentNameOf: agentNames == null ? null : (id) => agentNames[id],
      autoStartVoice: handsFree,
      dragDrop: ref.watch(dragDropCapabilityProvider),
      // 内容高度上报 → 把窗口高度贴合内容（否则固定高度会留一大片空白，
      // 见 `OverlayQuickCapturePage.onContentHeight` 的说明）。
      onContentHeight: (height) => _fitOverlayWindow(ref, height),
      // 桌面端有真键盘（`Alt+Space` 唤起就是为了「打字即发」），故显示
      // 「Enter 提交 · Shift+Enter 换行 · Esc 清空」；移动端不传，见该参数的说明。
      showKeyboardHints: !handsFree,
      onClose: () {
        // ## 为什么这里直接调能力接口，而不是经 DesktopIntegration
        //
        // 悬浮模式把窗口改成了 720 宽的小置顶窗（见 `OverlayWindowController`）。
        // 这条路径（Esc 清空后关窗 / 提交成功）**不经过** `showWindow`，故不会
        // 被 DesktopIntegration 自动还原——不还原的话窗口会一直保持悬浮尺寸
        // 置顶，用户回到主界面后窗口再也放不大。
        //
        // 走能力接口而非 DesktopIntegration 的原因：后者由 `app.dart` 创建，
        // 而本文件被 `app.dart` import——互相引用会形成 import 环。能力接口
        // 本就通过 Provider 可达，且 `isOverlayModeActive` 是唯一真相，
        // 重复调用安全（未进入时是空操作）。
        _exitOverlayWindow(ref);
        if (context.mounted) {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go(SpbRoutes.workOverview);
          }
        }
      },
    );
  }
}
