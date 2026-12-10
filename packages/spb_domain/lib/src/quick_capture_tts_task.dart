import 'dart:async';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_models/spb_models.dart';

import 'conversation_item.dart';
import 'event_reducer.dart';
import 'tts_audio_path.dart';

/// 等待结果由客户端推导，不扩展服务端 TTS 事件契约。
enum QuickCaptureTtsStatus {
  completed,
  partial,
  disabled,
  failed,
  timedOut,
  cancelled,
  unavailable,
}

class QuickCaptureTtsResult {
  const QuickCaptureTtsResult({
    required this.status,
    this.audio = const [],
    this.expectedParts,
  });

  final QuickCaptureTtsStatus status;
  final List<AgentFileItem> audio;

  /// 仅 stream 终态提供可靠的段数；message 模式的 parts 不是文件总数。
  final int? expectedParts;
}

/// 等待已投递轮次的回复 TTS，不合成、不再次 enqueue。
///
/// 从最新 timeline 向前翻到本轮 user_message 或历史末尾，完整归约文件生命周期，
/// 再筛选本轮 reply。stream 的终态段数须与可见文件一一对应；message 完成事件
/// 即使多文件也可能只报 parts=1，无法证明完整时最多交付标明 partial 的结果。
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
  _TtsWait? _wait;

  bool get running => _wait != null;

  /// 兼容原列表调用；需要区分完整/部分及降级原因的调用方使用 [runResult]。
  Future<List<AgentFileItem>> run() async => (await runResult()).audio;

  /// [onAudio] 在可连续播放的前缀（从第 1 段起无缺口的 stream 分段）变长时调用，
  /// 便于页面先播首段；最终完整性仍以返回值为准。
  Future<QuickCaptureTtsResult> runResult({
    void Function(List<AgentFileItem> prefix)? onAudio,
  }) async {
    if (running) {
      return const QuickCaptureTtsResult(
        status: QuickCaptureTtsStatus.unavailable,
      );
    }
    final wait = _wait = _TtsWait(timeout);
    _TtsSnapshot? snapshot;
    var notified = 0;
    try {
      // 总预算包含群配置、每页读取和轮询等待；取消不必等网络返回。
      final group = await wait.read(() => api.getGroup(groupId));
      if (group.id != groupId || group.userId != userId) {
        return const QuickCaptureTtsResult(
          status: QuickCaptureTtsStatus.unavailable,
        );
      }
      if (!group.ttsEnabled) {
        return const QuickCaptureTtsResult(
          status: QuickCaptureTtsStatus.disabled,
        );
      }
      while (true) {
        // 新一轮读取若中断，不交付上一快照：新页可能已经包含删除/修改。
        snapshot = null;
        final events = await _turnEvents(wait);
        wait.check();
        if (events == null) {
          // 游标循环或页数上限意味着历史不完整，不能交付只看见的尾段。
          return const QuickCaptureTtsResult(
            status: QuickCaptureTtsStatus.unavailable,
          );
        }
        snapshot = _snapshot(events);
        final ready = snapshot.ready;
        if (ready != null) return ready;
        if (onAudio != null) {
          final prefix = _playablePrefix(snapshot.audio);
          if (prefix.length > notified) {
            notified = prefix.length;
            onAudio(List.unmodifiable(prefix));
            wait.check();
          }
        }
        await wait.poll(pollInterval);
      }
    } on _TtsStopped catch (stop) {
      if (stop.status == QuickCaptureTtsStatus.cancelled) {
        return const QuickCaptureTtsResult(
          status: QuickCaptureTtsStatus.cancelled,
        );
      }
      return _unfinished(snapshot, stop.status);
    } on SpbError {
      return _unfinished(snapshot, QuickCaptureTtsStatus.unavailable);
    } on Object {
      // 只交付已核对的快照，不透传服务端或网络异常中的内容。
      return _unfinished(snapshot, QuickCaptureTtsStatus.unavailable);
    } finally {
      wait.dispose();
      if (identical(_wait, wait)) _wait = null;
    }
  }

  QuickCaptureTtsResult _unfinished(
    _TtsSnapshot? snapshot,
    QuickCaptureTtsStatus fallback,
  ) {
    if (snapshot != null && snapshot.hasTerminal) {
      return QuickCaptureTtsResult(
        status: snapshot.audio.isNotEmpty
            ? QuickCaptureTtsStatus.partial
            : snapshot.failed
            ? QuickCaptureTtsStatus.failed
            : fallback,
        audio: snapshot.audio,
        expectedParts: snapshot.expectedParts,
      );
    }
    return QuickCaptureTtsResult(status: fallback);
  }

  void cancel() => _wait?.stop(QuickCaptureTtsStatus.cancelled);

  /// 已按段号排序的本轮 reply 文件中，从第 1 段起连续的 stream 分段。
  List<AgentFileItem> _playablePrefix(List<AgentFileItem> files) {
    final prefix = <AgentFileItem>[];
    for (final file in files) {
      final meta = parseTTSAudioPath(file.relativePath)!;
      final dot = file.fileName.lastIndexOf('.');
      if (dot < 0) break;
      final stem = file.fileName.substring(0, dot);
      if (stem != 'speech_${turnId}_${meta.part}') continue;
      if (meta.part != prefix.length + 1) {
        // 同段重复文件跳过；出现缺口则停止，不越段交付。
        if (meta.part <= prefix.length) continue;
        break;
      }
      prefix.add(file);
    }
    return prefix;
  }

  Future<List<ChatEvent>?> _turnEvents(_TtsWait wait) async {
    final unique = <String, ChatEvent>{};
    final seenCursors = <String>{};
    String? cursor;
    for (var page = 0; page < 50; page++) {
      final response = await wait.read(
        () => api.groupTimeline(groupId, limit: 500, beforeGlobalSeq: cursor),
      );
      wait.check();
      for (final event in response.items) {
        if (event.userId == userId &&
            event.groupId == groupId &&
            (event.turnId == turnId || event.agentFileAction != null) &&
            !event.transient &&
            event.eventId.isNotEmpty) {
          unique.putIfAbsent(event.eventId, () => event);
        }
      }
      if (unique.values.any(
            (e) => e.turnId == turnId && e.eventType == EventTypes.userMessage,
          ) ||
          response.nextCursor == null ||
          response.nextCursor!.isEmpty) {
        return unique.values.toList()..sort((a, b) {
          final order = (a.globalSeq ?? a.seq).compareTo(b.globalSeq ?? b.seq);
          return order != 0 ? order : a.seq.compareTo(b.seq);
        });
      }
      cursor = response.nextCursor;
      if (response.items.isEmpty || !seenCursors.add(cursor!)) return null;
    }
    return null;
  }

  _TtsSnapshot _snapshot(List<ChatEvent> events) {
    // 按事件正序复用既有按路径归约规则，包括不带 UFS id 的删除事件。
    final files =
        EventReducer.reduce(
            events.where((e) => e.agentFileAction != null),
          ).items.whereType<AgentFileItem>().where((item) {
            final meta = parseTTSAudioPath(item.relativePath);
            return !item.isDeleted &&
                item.turnId == turnId &&
                (item.ufsFileId ?? '').isNotEmpty &&
                meta?.turnId == turnId &&
                item.ttsKind == TtsStreamKind.reply &&
                (item.mimeType == null || item.mimeType!.startsWith('audio/'));
          }).toList()
          ..sort((a, b) {
            final byPart = parseTTSAudioPath(a.relativePath)!.part
                .compareTo(parseTTSAudioPath(b.relativePath)!.part);
            return byPart != 0 ? byPart : a.id.compareTo(b.id);
          });
    // message 模式每条正文各有终态，stream 模式则是本轮累计终态。
    final terminals = <Object, ChatEvent>{};
    for (final event in events) {
      if (event.turnId == turnId &&
          (event.eventType == EventTypes.ttsCompleted ||
              event.eventType == EventTypes.ttsFailed)) {
        final seq = event.payload?['seq'];
        terminals[seq is num ? seq : 'stream'] = event;
      }
    }
    final stream = terminals.length == 1 ? terminals['stream'] : null;
    final failed = terminals.values.any(
      (e) => e.eventType == EventTypes.ttsFailed,
    );
    final expected = stream == null
        ? null
        : failed
        ? stream.ttsCompletedParts ?? stream.ttsParts
        : stream.ttsParts;
    QuickCaptureTtsResult? ready;
    if (expected != null && expected >= 0) {
      // parts 是数量而非最大文件排序键。必须从第一段开始且没有缺口，不能拿
      // message_{seq} 的排序键、重复格式或 narration 充数。
      final parts = <int>{};
      for (final file in files) {
        final meta = parseTTSAudioPath(file.relativePath)!;
        final stem = file.fileName.substring(0, file.fileName.lastIndexOf('.'));
        if (stem == 'speech_${turnId}_${meta.part}') parts.add(meta.part);
      }
      if (files.length == expected &&
          parts.length == expected &&
          parts.every((part) => part > 0 && part <= expected)) {
        ready = QuickCaptureTtsResult(
          status: failed
              ? (files.isEmpty
                    ? QuickCaptureTtsStatus.failed
                    : QuickCaptureTtsStatus.partial)
              : QuickCaptureTtsStatus.completed,
          audio: List.unmodifiable(files),
          expectedParts: expected,
        );
      }
    }
    return _TtsSnapshot(
      audio: List.unmodifiable(files),
      hasTerminal: terminals.isNotEmpty,
      failed: failed,
      expectedParts: expected,
      ready: ready,
    );
  }
}

class _TtsSnapshot {
  const _TtsSnapshot({
    required this.audio,
    required this.hasTerminal,
    required this.failed,
    required this.expectedParts,
    required this.ready,
  });
  final List<AgentFileItem> audio;
  final bool hasTerminal;
  final bool failed;
  final int? expectedParts;
  final QuickCaptureTtsResult? ready;
}

/// ChatApi 的读取接口没有取消参数；竞争结束信号，迟到读取不再参与本轮归约。
class _TtsWait {
  _TtsWait(Duration timeout) {
    _deadline = Timer(timeout, () => stop(QuickCaptureTtsStatus.timedOut));
  }
  final _stopped = Completer<void>();
  late final Timer _deadline;
  QuickCaptureTtsStatus? _status;

  void stop(QuickCaptureTtsStatus status) {
    if (_status != null) return;
    _status = status;
    _stopped.complete();
  }

  void check() {
    if (_status != null) throw _TtsStopped(_status!);
  }

  Future<T> read<T>(Future<T> Function() action) async {
    check();
    final value = await Future.any([
      Future<T>.sync(action),
      _stopped.future.then<T>((_) => throw _TtsStopped(_status!)),
    ]);
    check();
    return value;
  }

  Future<void> poll(Duration interval) async {
    final done = Completer<void>();
    final timer = Timer(interval, done.complete);
    try {
      await read(() => done.future);
    } finally {
      timer.cancel();
    }
  }

  void dispose() => _deadline.cancel();
}

class _TtsStopped implements Exception {
  const _TtsStopped(this.status);
  final QuickCaptureTtsStatus status;
}
