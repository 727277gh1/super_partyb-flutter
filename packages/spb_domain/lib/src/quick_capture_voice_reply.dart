import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';

import 'conversation_item.dart';
import 'quick_capture_reply_task.dart';
import 'quick_capture_tts_task.dart';
import 'reply_activity.dart';

/// 一次无归属投递的回复语音等待结果。
class QuickCaptureVoiceReplyResult {
  const QuickCaptureVoiceReplyResult({
    required this.text,
    required this.audio,
    this.ttsStatus = QuickCaptureTtsStatus.unavailable,
    this.groupId = '',
    this.groupTitle = '',
    this.agentId = '',
    this.turnId = '',
  });

  /// 回复正文，与 TTS 可用性分别交付。
  final String text;

  /// 本轮回复的 TTS 分段；为空表示该群未开 TTS、合成失败或超时。
  final List<AgentFileItem> audio;

  /// 完整性与等待终止原因；非空音频不代表完整成功。
  final QuickCaptureTtsStatus ttsStatus;

  /// 服务端判定的目标对话；未绑定到轮次时为空。
  ///
  /// 只用于**展示**「这句话进了哪个对话」。提交前客户端不知道归属，也不能
  /// 拿上次落点猜（§6.7）。
  final String groupId;

  /// 目标对话标题（服务端 `group_title`，可能为空）。
  final String groupTitle;

  /// 回答这条消息的 agent id；SSE 事件里才有，纯轮询路径可能为空。
  final String agentId;

  /// 这条消息落到的轮次 id；未绑定到轮次时为空。
  ///
  /// 只用于**排除**助手页历史里的当前轮（见 `handsFreeTurnsOf`）——同一 group
  /// 的 turn 列表里就包含刚发出去的这一轮，不排掉它会与自己重复显示。
  final String turnId;
}

/// 同一请求的正文、思考播报和回复音频并行等待。
///
/// ## 为什么复用 [QuickCaptureReplyTask]
///
/// 无归属投递的群归属、turn 归属与 `request_id` 关联已经在那边校验过；
/// 这里不能再按时间或正文猜一轮，否则会把别的消息语音播给用户。页面只需要
/// 在投递成功后调用 [run]，由同一请求键找到原 turn。
class QuickCaptureVoiceReply {
  QuickCaptureVoiceReply({
    required this.api,
    required this.userId,
    required this.frames,
    required this.ensureConnected,
    this.replyPollInterval = const Duration(seconds: 3),
    this.ttsPollInterval = const Duration(seconds: 2),
    this.replyTimeout = const Duration(minutes: 5),
    this.ttsTimeout = const Duration(seconds: 60),
  });

  final ChatApi api;
  final String userId;
  final Stream<SseFrame> frames;
  final Future<void> Function() ensureConnected;
  final Duration replyPollInterval;
  final Duration ttsPollInterval;
  final Duration replyTimeout;
  final Duration ttsTimeout;

  QuickCaptureReplyTask? _reply;
  QuickCaptureTtsTask? _tts;
  bool _running = false;
  bool _disposed = false;
  bool _cancelled = false;

  bool get running => _running;

  /// 等待已经投递的同一请求；不会再次 enqueue。
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
    void Function(List<ReplyStep>)? onSteps,
    void Function(String)? onReplyText,

    /// 生成过程中的累计正文；最终正文仍由 onReplyText 交付。
    void Function(String)? onReplyDelta,
    void Function(List<AgentFileItem> prefix)? onNarration,

    /// 可连续播放的 TTS 前缀变长时调用（从第 1 段起无缺口）；最终结果仍以返回值为准。
    void Function(List<AgentFileItem> prefix)? onAudio,
  }) async {
    if (_disposed || _running) {
      throw const ValidationError('已有语音回复任务，请等待或关闭页面');
    }
    _running = true;
    _cancelled = false;
    final reply = _reply = QuickCaptureReplyTask(
      api: api,
      userId: userId,
      frames: frames,
      ensureConnected: ensureConnected,
      pollInterval: replyPollInterval,
      timeout: replyTimeout,
    );
    final textCompleted = Completer<void>();
    Future<QuickCaptureTtsResult>? audioResult;
    void startAudio(String groupId, String turnId) {
      if (_disposed || _cancelled || audioResult != null) return;
      final tts = _tts = QuickCaptureTtsTask(
        api: api,
        userId: userId,
        groupId: groupId,
        turnId: turnId,
        frames: frames,
        pollInterval: ttsPollInterval,
        timeout: ttsTimeout,
      );
      audioResult = tts.runResult(
        replyCompleted: textCompleted.future,
        onAudio: (prefix) {
          if (!_disposed && !_cancelled) onAudio?.call(prefix);
        },
        onNarration: (prefix) {
          if (!_disposed && !_cancelled) onNarration?.call(prefix);
        },
      );
    }

    try {
      final text = await reply.watch(
        input: input,
        clientRequestId: clientRequestId,
        onProgress: onProgress,
        onSteps: onSteps,
        onReplyText: (text) {
          if (!_disposed && !_cancelled) onReplyDelta?.call(text);
        },
        onTurn: startAudio,
      );
      // 正文一旦完整落库就交付，不能等 TTS 超时才允许阅读。
      if (!_disposed && !_cancelled) onReplyText?.call(text);
      final groupId = reply.groupId;
      final turnId = reply.turnId;
      if (_disposed || _cancelled || groupId == null || turnId == null) {
        return QuickCaptureVoiceReplyResult(
          text: text,
          audio: const [],
          ttsStatus: QuickCaptureTtsStatus.cancelled,
        );
      }
      textCompleted.complete();
      onProgress?.call('正在等待语音回复…');
      // 进度回调也可能同步取消，不能在取消后才创建新的等待器。
      if (_disposed || _cancelled) {
        return QuickCaptureVoiceReplyResult(
          text: text,
          audio: const [],
          ttsStatus: QuickCaptureTtsStatus.cancelled,
        );
      }
      final result = await audioResult!;
      if (_disposed || _cancelled) {
        return QuickCaptureVoiceReplyResult(
          text: text,
          audio: const [],
          ttsStatus: QuickCaptureTtsStatus.cancelled,
        );
      }
      return QuickCaptureVoiceReplyResult(
        text: text,
        audio: result.audio,
        ttsStatus: result.status,
        groupId: groupId,
        groupTitle: reply.groupTitle ?? '',
        agentId: reply.agentId,
        turnId: turnId,
      );
    } on SpbError {
      rethrow;
    } finally {
      if (!textCompleted.isCompleted) textCompleted.complete();
      _tts?.cancel();
      _running = false;
    }
  }

  void cancel() {
    _cancelled = true;
    _reply?.cancel();
    _tts?.cancel();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancel();
    _reply?.dispose();
    _reply = null;
    _tts = null;
  }
}
