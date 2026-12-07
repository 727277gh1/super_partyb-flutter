import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';

import 'conversation_item.dart';
import 'quick_capture_reply_task.dart';
import 'quick_capture_tts_task.dart';

/// 一次无归属投递的回复语音等待结果。
class QuickCaptureVoiceReplyResult {
  const QuickCaptureVoiceReplyResult({required this.text, required this.audio});

  /// 回复正文；只用于诊断/提示，不应当抢占免手页的视觉焦点。
  final String text;

  /// 本轮回复的 TTS 分段；为空表示该群未开 TTS、合成失败或超时。
  final List<AgentFileItem> audio;
}

/// 先等回复正文落库，再等同一轮的 TTS 语音产物。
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

  bool get running => _running;

  /// 等待已经投递的同一请求；不会再次 enqueue。
  Future<QuickCaptureVoiceReplyResult> run({
    required String input,
    required String clientRequestId,
    void Function(String)? onProgress,
  }) async {
    if (_disposed || _running) {
      throw const ValidationError('已有语音回复任务，请等待或关闭页面');
    }
    _running = true;
    final reply = _reply = QuickCaptureReplyTask(
      api: api,
      userId: userId,
      frames: frames,
      ensureConnected: ensureConnected,
      pollInterval: replyPollInterval,
      timeout: replyTimeout,
    );
    try {
      final text = await reply.watch(
        input: input,
        clientRequestId: clientRequestId,
        onProgress: onProgress,
      );
      final groupId = reply.groupId;
      final turnId = reply.turnId;
      if (_disposed || groupId == null || turnId == null) {
        return QuickCaptureVoiceReplyResult(text: text, audio: const []);
      }
      onProgress?.call('正在等待语音回复…');
      final tts = _tts = QuickCaptureTtsTask(
        api: api,
        userId: userId,
        groupId: groupId,
        turnId: turnId,
        pollInterval: ttsPollInterval,
        timeout: ttsTimeout,
      );
      final audio = await tts.run();
      if (_disposed) {
        return QuickCaptureVoiceReplyResult(text: text, audio: const []);
      }
      return QuickCaptureVoiceReplyResult(text: text, audio: audio);
    } on SpbError {
      rethrow;
    } finally {
      _running = false;
    }
  }

  void cancel() {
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
