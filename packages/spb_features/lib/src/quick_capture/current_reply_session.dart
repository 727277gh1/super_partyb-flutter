import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';

/// 只通知宿主处理视图、历史和输入会话之间的衔接。
///
/// `steps` 只表示工具步骤集合（动作/状态/计数）真的变了，供免手页做阶段
/// 提示；不含工具名、参数或输出。
enum CurrentReplyEvent { firstText, textChanged, completed, settle, steps }

/// 一次已投递请求的当前回复会话。
///
/// 持有等待任务、正文/音频、超时及取消责任。请求关联仍由 domain 的
/// QuickCaptureVoiceReply 保证；历史查询与页面滚动不属于本对象。
class CurrentReplySession extends ChangeNotifier {
  CurrentReplySession({
    this.waitTimeout = const Duration(seconds: 90),
    this.logEnabled = true,
  });

  final Duration waitTimeout;
  final bool logEnabled;
  final playback = ReplyPlaybackController();
  final _audioUpdates = StreamController<List<AgentFileItem>>.broadcast();
  QuickCaptureVoiceReply? _task;
  Timer? _watchdog;
  int _generation = 0;
  bool _disposed = false;
  String? _accountId;
  String _input = '';
  String _text = '';
  bool _textComplete = false;
  bool _loading = false;
  bool _failed = false;
  bool _autoPlay = false;
  bool _manualPlay = false;
  int _playbackEpoch = 0;
  List<AgentFileItem> _audio = const [];
  List<AgentFileItem> _playbackAudio = const [];
  QuickCaptureTtsStatus? _ttsStatus;
  String? _hint;
  String? _progress;
  List<ReplyStep> _steps = const [];
  final _wait = Stopwatch();
  List<ReplyStep> get steps => _steps;
  Duration get elapsed => _wait.elapsed;
  String _groupId = '';
  String _turnId = '';
  String _agentId = '';
  String _groupTitle = '';

  String? get accountId => _accountId;
  String get input => _input;
  String get text => _text;
  bool get textComplete => _textComplete;
  bool get loading => _loading;

  /// 最近一轮回复等待失败/超时（用户主动停止等待不算失败）。
  bool get failed => _failed;
  bool get autoPlay => _autoPlay;
  bool get manualPlay => _manualPlay;
  int get playbackEpoch => _playbackEpoch;
  List<AgentFileItem> get audio => _audio;
  List<AgentFileItem> get playbackAudio => _playbackAudio;
  Stream<List<AgentFileItem>> get audioUpdates => _audioUpdates.stream;
  QuickCaptureTtsStatus? get ttsStatus => _ttsStatus;
  String? get hint => _hint;
  String? get progress => _progress;
  String get groupId => _groupId;
  String get turnId => _turnId;
  String get agentId => _agentId;
  String get groupTitle => _groupTitle;

  void _log(String event, [Map<String, Object?> fields = const {}]) {
    if (logEnabled) SpbLog.info('免手 $event', fields);
  }

  void setHint(String? value) => _hint = value;

  /// 步骤快照比较：只有动作/状态/计数变了才通知宿主，避免重复的轮询快照
  /// 反复触发提示。
  static bool _sameSteps(List<ReplyStep> a, List<ReplyStep> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void stopPlayback() {
    _autoPlay = false;
    _manualPlay = false;
  }

  int selectHistory() {
    stopPlayback();
    return ++_playbackEpoch;
  }

  void replay({required bool replaceNarration}) {
    if (replaceNarration) {
      _playbackAudio = _audio;
      _playbackEpoch++;
    }
    _manualPlay = true;
  }

  void mute() {
    _autoPlay = false;
    _hint = _audio.isEmpty ? '本次不自动播报；正文会显示在这里' : '本次不自动播报；回复已保留';
  }

  void refreshTtsHint() {
    if (_ttsStatus case final status?) _hint = _ttsHint(status);
  }

  /// 取消本地等待并收回所有已排队回调的写权限，保留已取得内容。
  void stopWaiting() {
    _cancelTask();
    _loading = false;
    _failed = false;
    stopPlayback();
    _hint = '已停止本地等待，消息仍在服务端处理；已取得的回复已保留';
  }

  /// 离页、切账号或新投递：清空当前回复并撤销播放轮次。
  void clear() {
    _cancelTask();
    playback.invalidate();
    _steps = const [];
    _wait.reset();
    _accountId = null;
    _input = '';
    _text = '';
    _textComplete = false;
    _loading = false;
    _failed = false;
    stopPlayback();
    _playbackEpoch++;
    _audio = const [];
    _playbackAudio = const [];
    _ttsStatus = null;
    _hint = null;
    _progress = null;
    _groupId = '';
    _turnId = '';
    _agentId = '';
    _groupTitle = '';
  }

  void _cancelTask() {
    // 先使回调失效，dispose 也可能同步完成底层 Future。
    _generation++;
    _wait.stop();
    _watchdog?.cancel();
    _watchdog = null;
    final task = _task;
    _task = null;
    task?.dispose();
  }

  Future<void> start({
    required QuickCaptureVoiceReply Function() createReply,
    required String input,
    required String requestId,
    required String accountId,
    required bool autoPlay,
    required bool Function() playbackAvailable,
    required bool Function() isCurrent,
    required void Function(CurrentReplyEvent event) onEvent,
  }) async {
    _cancelTask();
    final generation = _generation;
    final task = _task = createReply();
    bool current() =>
        !_disposed &&
        generation == _generation &&
        isCurrent() &&
        generation == _generation;
    _accountId = accountId;
    _input = input;
    _text = '';
    _textComplete = false;
    _loading = true;
    _failed = false;
    _steps = const [];
    _wait
      ..reset()
      ..start();
    _autoPlay = autoPlay;
    _manualPlay = false;
    _playbackEpoch++;
    _audio = const [];
    _playbackAudio = const [];
    _ttsStatus = null;
    _hint = null;
    _progress = null;
    _groupId = '';
    _agentId = '';
    _groupTitle = '';
    _turnId = '';
    notifyListeners();
    if (!current()) return;

    void event(CurrentReplyEvent value) {
      if (current()) onEvent(value);
    }

    void armWatchdog() {
      _watchdog?.cancel();
      _watchdog = Timer(waitTimeout, () {
        if (!current() || !_loading || _audio.isNotEmpty) return;
        final hadText = _text.trim().isNotEmpty;
        _cancelTask();
        _loading = false;
        _failed = true;
        stopPlayback();
        _hint = hadText ? '等不到回复语音；回复正文已保留' : '等待回复超时；消息已发送，可在主窗口查看';
        _log('回复等待超时', {'hadText': hadText});
        final cancelledGeneration = _generation;
        notifyListeners();
        // 本次任务已取消；新会话若在通知中接管，旧超时也不能请求收尾。
        if (!_disposed && cancelledGeneration == _generation && isCurrent()) {
          onEvent(CurrentReplyEvent.settle);
        }
      });
    }

    void updateText(String value, {required bool complete}) {
      if (!current()) return;
      armWatchdog();
      final first = _text.isEmpty;
      _text = value;
      _textComplete = complete;
      if (complete) _wait.stop();
      _progress = null;
      notifyListeners();
      if (value.trim().isEmpty) return;
      event(
        first ? CurrentReplyEvent.firstText : CurrentReplyEvent.textChanged,
      );
      if (complete && !_autoPlay) event(CurrentReplyEvent.settle);
    }

    void appendAudio(List<AgentFileItem> prefix, {bool narration = false}) {
      if (!current() || prefix.isEmpty) return;
      if (narration && _audio.isNotEmpty) return;
      armWatchdog();
      final known = _playbackAudio.map((file) => file.id).toSet();
      final fresh = prefix.where((file) => known.add(file.id));
      if (!narration) _audio = List.unmodifiable(prefix);
      _playbackAudio = List.unmodifiable([..._playbackAudio, ...fresh]);
      // 首次出声延迟观测：本段音频何时进入待播队列。
      if (fresh.isNotEmpty) {
        _log('语音分段到达', {
          'count': _playbackAudio.length,
          'narration': narration,
          'elapsed_ms': _wait.elapsed.inMilliseconds,
        });
      }
      notifyListeners();
      if (current()) _audioUpdates.add(_playbackAudio);
    }

    _log('等待回复', {'audio': _audio.length});
    armWatchdog();
    try {
      final result = await task.run(
        input: input,
        clientRequestId: requestId,
        onReplyDelta: (text) => updateText(text, complete: false),
        onReplyText: (text) => updateText(text, complete: true),
        onNarration: (prefix) => appendAudio(prefix, narration: true),
        onAudio: appendAudio,
        onSteps: (steps) {
          if (!current() || _textComplete) return;
          armWatchdog();
          if (_sameSteps(_steps, steps)) return;
          _steps = steps;
          notifyListeners();
          event(CurrentReplyEvent.steps);
        },
        onProgress: (status) {
          if (!current()) return;
          armWatchdog();
          _progress = status;
          notifyListeners();
        },
      );
      if (!current()) return;
      _watchdog?.cancel();
      final firstText = _text.isEmpty;
      final keepPrefix = result.audio.length < _audio.length;
      if (!keepPrefix && result.audio.isNotEmpty) appendAudio(result.audio);
      if (!current()) return;
      _watchdog?.cancel();
      _watchdog = null;
      _loading = false;
      _textComplete = true;
      _wait.stop();
      _text = result.text;
      if (!keepPrefix) _audio = List.unmodifiable(result.audio);
      _ttsStatus = result.ttsStatus;
      _hint = _ttsHint(result.ttsStatus);
      _agentId = result.agentId;
      _groupTitle = result.groupTitle;
      _groupId = result.groupId;
      _turnId = result.turnId;
      notifyListeners();
      if (!current()) return;
      _audioUpdates.add(_playbackAudio);
      _log('回复完成', {
        'tts': result.ttsStatus.name,
        'audio': result.audio.length,
        'chars': result.text.length,
      });
      event(CurrentReplyEvent.completed);
      if (firstText && _text.trim().isNotEmpty) {
        event(CurrentReplyEvent.firstText);
      }
      if (!_autoPlay || _playbackAudio.isEmpty || !playbackAvailable()) {
        event(CurrentReplyEvent.settle);
      }
    } on Object catch (error) {
      if (!current()) return;
      _watchdog?.cancel();
      _watchdog = null;
      _loading = false;
      _failed = true;
      _wait.stop();
      _hint = _text.isEmpty ? '等待回复失败，可在主窗口查看；消息不会重新发送' : '语音回复暂不可用，已保留回复正文';
      _log('回复失败', {'error': error.runtimeType.toString()});
      notifyListeners();
      event(CurrentReplyEvent.settle);
    }
  }

  String? _ttsHint(QuickCaptureTtsStatus status) => switch (status) {
    QuickCaptureTtsStatus.completed =>
      _audio.isEmpty
          ? '本轮没有生成语音，回复正文已保留'
          : _autoPlay
          ? null
          : '语音回复已保留，本次不会自动播报',
    QuickCaptureTtsStatus.timedOut when _audio.isNotEmpty =>
      '已取得部分语音，后续分段可能缺失；回复正文已保留',
    QuickCaptureTtsStatus.partial => '仅部分语音可用，可能缺少分段；回复正文已保留',
    QuickCaptureTtsStatus.disabled => '该群未开启语音回复，可在此阅读正文',
    QuickCaptureTtsStatus.failed => '语音合成失败，可在此阅读正文',
    QuickCaptureTtsStatus.timedOut => '等待语音超时，可在此阅读正文',
    QuickCaptureTtsStatus.cancelled => '已停止本地等待，消息仍在服务端处理',
    QuickCaptureTtsStatus.unavailable => '没有可播放的语音回复，可在此阅读正文',
  };

  @override
  void dispose() {
    _disposed = true;
    clear();
    unawaited(_audioUpdates.close());
    super.dispose();
  }
}
