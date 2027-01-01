import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:spb_design/spb_design.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart' show ExternalQuickCapture;
import 'package:spb_ui/spb_ui.dart';

import '../../providers.dart';
import '../../routing/route_paths.dart';

/// 带附件的无归属输入窗。
///
/// ## 移动端为何也接入它
///
/// 移动端**没有**拖拽，但有系统文件选择器（`pickFilesForOverlay()` 走
/// `file_selector`，Android/iOS 均已实现），故「带附件提交」在手机上同样
/// 成立——而且手机上「拍照/选图再问」比桌面端更常见。
///
/// ## 为什么注入 `NoopDragDropCapability`
///
/// 不伪造拖拽能力：`desktop_drop` 在 Android/iOS 上不支持拖入，假装支持会
/// 让用户看到一个永远不触发的拖拽提示。空实现下页面**只少一个拖拽区**，
/// 「添加文件」按钮与附件列表完全照常（见 `OverlayQuickCapturePage` 的
/// `_pickFiles`）。
///
/// ## 为什么提交成功后不导航
///
/// enqueue 是异步投递（worker 消费后才建 turn），本页拿不到 groupId。
/// 与桌面端一致：结果由对话列表订阅 SSE 呈现。导航到「对话」列表让用户
/// 能立刻看到新对话出现。
class QuickCaptureHostPage extends ConsumerWidget {
  const QuickCaptureHostPage({super.key, this.handsFree = false});

  /// 免手模式只换布局与默认开麦；提交、语音会话与发送门控完全复用。
  final bool handsFree;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final useCase = ref.watch(quickCaptureEnqueueUseCaseProvider);
    final external = ref.watch(externalQuickCaptureProvider);
    final userId = ref.watch(currentUserIdProvider).value;
    // 助手页标题用的 agent 名称表；未加载完成时传 null（页面显示「助手」）。
    final agentNames = ref.watch(agentNamesProvider).value;
    if (external != null && !ref.watch(authStateProvider).isAuthenticated) {
      return const Scaffold(
        body: Center(child: SpbSpinner(size: SpbSpacing.xxl)),
      );
    }

    void close() {
      if (external != null) {
        unawaited(ref.read(externalQuickCaptureBridgeProvider).finish());
      } else if (context.mounted) {
        if (context.canPop()) {
          context.pop();
        } else {
          context.go(SpbRoutes.conversations);
        }
      }
    }

    var capture = external;
    if (external?.readClipboard == true) {
      final clipboard = ref.watch(quickCaptureClipboardProvider);
      if (clipboard.isLoading) {
        // 先绘制首帧，让 Android 获得焦点；不能在 main 的 load 中等待剪贴板。
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) close();
          },
          child: Scaffold(
            appBar: AppBar(
              title: const Text('快速对话'),
              leading: IconButton(
                tooltip: '关闭',
                onPressed: close,
                icon: const Icon(Icons.close),
              ),
            ),
            body: const Center(child: SpbSpinner(size: SpbSpacing.xxl)),
          ),
        );
      }
      capture =
          clipboard.value ??
          const ExternalQuickCapture(
            text: '',
            files: [],
            error: '无法读取剪贴板，请长按输入框粘贴，或直接输入。',
          );
    }

    final foreground = ref.watch(appForegroundProvider);
    if (handsFree) {
      return AssistantPage(
        voiceActivation: ref.watch(voiceActivationProvider),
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
        // 移动端用 `push` 压一层设置页，本页（连同草稿）仍在栈上，
        // 故声明「打开设置不会弄丢草稿」，不弹无意义的丢弃确认框。
        settingsDiscardsDraft: false,
        // 快捷入口（长按图标 / 桌面小组件）投来的「录一条语音命令」意图：
        // 由本页开麦并负责整个命令模式，见 `VoiceCommandIntent` 的说明。
        commandIntent: ref.watch(voiceCommandIntentProvider),
        handsFreeWakeIntent: handsFree
            ? ref.watch(handsFreeWakeIntentProvider)
            : null,
        onOpenSettings: () async {
          if (!context.mounted) return;
          // `push` 的 Future 在设置页 pop 时才完成，等它会把命令模式挂到用户返回为止。
          unawaited(context.push(SpbRoutes.settings));
        },
        onOpenHandsFree: handsFree || external != null
            ? null
            : () {
                if (context.canPop()) {
                  context.pushReplacement(SpbRoutes.handsFree);
                } else {
                  context.go(SpbRoutes.handsFree);
                }
              },
        initialText: capture?.text ?? '',
        initialFiles: capture?.files ?? const [],
        initialError: capture?.error,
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
              requireAllAttachments: external != null,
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
        autoStartVoice: handsFree,
        dragDrop: ref.watch(dragDropCapabilityProvider),
        onClose: close,
      );
    }
    return OverlayQuickCapturePage(
      voiceActivation: ref.watch(voiceActivationProvider),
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
      // 移动端用 `push` 压一层设置页，本页（连同草稿）仍在栈上，
      // 故声明「打开设置不会弄丢草稿」，不弹无意义的丢弃确认框。
      settingsDiscardsDraft: false,
      // 快捷入口（长按图标 / 桌面小组件）投来的「录一条语音命令」意图：
      // 由本页开麦并负责整个命令模式，见 `VoiceCommandIntent` 的说明。
      commandIntent: ref.watch(voiceCommandIntentProvider),
      handsFreeWakeIntent: handsFree
          ? ref.watch(handsFreeWakeIntentProvider)
          : null,
      onOpenSettings: () async {
        if (!context.mounted) return;
        // `push` 的 Future 在设置页 pop 时才完成，等它会把命令模式挂到用户返回为止。
        unawaited(context.push(SpbRoutes.settings));
      },
      onOpenHandsFree: handsFree || external != null
          ? null
          : () {
              if (context.canPop()) {
                context.pushReplacement(SpbRoutes.handsFree);
              } else {
                context.go(SpbRoutes.handsFree);
              }
            },
      initialText: capture?.text ?? '',
      initialFiles: capture?.files ?? const [],
      initialError: capture?.error,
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
            requireAllAttachments: external != null,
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
      onClose: close,
    );
  }
}
