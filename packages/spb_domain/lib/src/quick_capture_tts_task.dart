import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'conversation_item.dart';
import 'tts_audio_path.dart';

/// 等待某次无归属投递已生成并落库的回复语音文件。
///
/// 只做两件事：确认该群开启了 TTS，然后轮询本轮 timeline，直到出现
/// `tts_completed` 与 `reports/tts/**` 的 speech 产物（或失败/超时）。
///
/// ## 为什么不自己合成
///
/// 群级 TTS 由服务端在回复落库后异步合成，客户端既有链路已经负责生成事件、
/// 交付物同步与媒体播放。本类只等待产物，不新增合成接口，也不把普通音频或
/// 思考播报（narration）当成本轮回答。
///
/// ## 为什么用轮询而不是只依赖 SSE
///
/// 无归属输入页可能刚投递完、SSE 尚未建连；持久化 timeline 才能保证断线后
/// 仍能拿到同一轮的语音。轮询间隔只影响自动播报的延迟，不改变归属判据。
class QuickCaptureTtsTask {
  QuickCaptureTtsTask({
    required this.api,
    required this.userId,
    required this.groupId,
    required this.turnId,
    this.pollInterval = const Duration(seconds: 2),
    this.timeout = const Duration(seconds: 60),
  }) {
    if (pollInterval <= Duration.zero) {
      throw ArgumentError.value(pollInterval, 'pollInterval');
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout');
    }
  }

  final ChatApi api;
  final String userId;
  final String groupId;
  final String turnId;
  final Duration pollInterval;
  final Duration timeout;

  bool _running = false;
  bool _cancelled = false;

  bool get running => _running;

  /// 等待语音产物；不可用、失败或超时都返回空列表，由页面降级成文字提示。
  ///
  /// 返回的文件按服务端分段编号排序，交给 `AgentMediaPreview` 连续播放。
  Future<List<AgentFileItem>> run() async {
    if (_running) return const [];
    _running = true;
    _cancelled = false;
    try {
      final group = await api.getGroup(groupId);
      if (group.id != groupId || !group.ttsEnabled) return const [];
      final deadline = DateTime.now().add(timeout);
      while (!_cancelled) {
        final events = await _turnEvents();
        if (_cancelled) return const [];
        final failed = events.any((e) => e.eventType == EventTypes.ttsFailed);
        final completed = events.any(
          (e) => e.eventType == EventTypes.ttsCompleted,
        );
        final files = _speechFiles(events);
        // 失败也可能是「已生成的部分仍可播放」；有产物就先交给用户，
        // 只有完全没有可用分段时才降级成文字提示。
        if ((failed || completed) && files.isNotEmpty) return files;
        if (failed) return const [];
        if (!DateTime.now().isBefore(deadline)) return const [];
        await Future<void>.delayed(pollInterval);
      }
      return const [];
    } on SpbError {
      return const [];
    } on Object {
      return const [];
    } finally {
      _running = false;
    }
  }

  void cancel() {
    _cancelled = true;
  }

  Future<List<ChatEvent>> _turnEvents() async {
    final page = await api.groupTimeline(groupId, limit: 500);
    final unique = <String, ChatEvent>{
      for (final event in page.items)
        if (event.userId == userId &&
            event.groupId == groupId &&
            event.turnId == turnId &&
            !event.transient)
          event.eventId: event,
    };
    return unique.values.toList();
  }

  List<AgentFileItem> _speechFiles(Iterable<ChatEvent> events) {
    final files = <AgentFileItem>[];
    for (final event in events) {
      final item = AgentFileItem.fromEvent(event);
      if (item == null ||
          item.isDeleted ||
          item.ttsKind != TtsStreamKind.reply ||
          (item.ufsFileId ?? '').isEmpty) {
        continue;
      }
      files.add(item);
    }
    files.sort((a, b) {
      final partA = parseTTSAudioPath(a.relativePath)?.part ?? 0;
      final partB = parseTTSAudioPath(b.relativePath)?.part ?? 0;
      final byPart = partA.compareTo(partB);
      return byPart != 0 ? byPart : a.id.compareTo(b.id);
    });
    return files;
  }
}
