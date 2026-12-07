/// 连续语音会话的纯 Dart 状态与草稿历史（V1）。
///
/// ## 为什么放在 `spb_domain`
///
/// 连续听写的核心是「哪一句可以追加、哪一句已经过期、撤销撤到哪一版」。
/// 这些判断与 Flutter、麦克风相位、网络都无关，必须能在无引擎的单测里穷举；
/// 采集相位只描述设备，业务资格由本类统一提供。
///
/// ## V1 边界
///
/// 不调用意图决策、不改写、不发送。转写一律追加；模糊/失败只保留为可见提示
/// 并回到监听，不静默丢弃用户刚说的话。发送授权与事务属于后续切片。
library;

import 'voice_capture_quality.dart';

export 'voice_capture_quality.dart';

/// 连续语音的业务相位（**不是**平台采集枚举）。
enum ContinuousVoicePhase {
  /// 未开启连续模式。
  off,

  /// 正在听：说出内容后停顿即自动收句。
  listening,

  /// 已有一句在转写/等待回填，暂停接收下一句。
  processing,

  /// 用户暂停或空闲超时；草稿保留，可一键继续。
  paused,

  /// 设备/网络失败；草稿保留，可重试或停止。
  error,
}

/// 一次语音追加的标识：`baseRevision` 是它开始时草稿的版本。
///
/// 迟到的结果只能作用于同一版本，否则必须丢弃；这避免用户在等待转写时
/// 打字/撤销后被旧识别覆盖。
class VoiceUtteranceToken {
  const VoiceUtteranceToken({
    required this.utteranceId,
    required this.baseRevision,
  });

  final String utteranceId;
  final int baseRevision;

  @override
  String toString() => 'VoiceUtteranceToken($utteranceId@$baseRevision)';
}

/// [ContinuousVoiceSession.applyTranscript] 的结果。
enum VoiceTranscriptOutcome {
  /// 已追加并进入新版本。
  applied,

  /// 基础版本已变化（用户打字/撤销/另一句先完成），结果被丢弃。
  stale,

  /// 没有待处理的话，或同一 token 已被消费过。
  duplicate,
}

/// 一次草稿操作的可读快照（撤销/重录用它定位范围，不改内部栈）。
class VoiceDraftOperation {
  const VoiceDraftOperation({
    required this.utteranceId,
    required this.before,
    required this.after,
  });

  final String utteranceId;
  final String before;
  final String after;
}

class _DraftOperation {
  _DraftOperation({
    required this.utteranceId,
    required this.before,
    required this.after,
  });

  final String utteranceId;
  final String before;
  final String after;

  int get characters => before.runes.length + after.runes.length;
}

/// 连续语音会话：草稿文本 + 版本 + 有界撤销历史。
///
/// 只处理文本与相位，不触碰路由、网络、发送或平台枚举；页面负责把采集相位
/// 适配成 [beginUtterance]/[applyTranscript]，domain 不反向依赖 `spb_platform`。
class ContinuousVoiceSession {
  ContinuousVoiceSession({
    String initialText = '',
    this.maxUndoEntries = 10,
    this.maxHistoryCharacters = 20000,
  }) : _text = initialText;

  /// 撤销栈最多保留的版本数（与字符预算同时生效，先到者为准）。
  final int maxUndoEntries;

  /// 撤销栈里 before+after 的字符总预算。
  final int maxHistoryCharacters;

  String _text;
  int _revision = 0;
  ContinuousVoicePhase _phase = ContinuousVoicePhase.off;
  String? _message;
  VoiceCaptureQuality? _lastQuality;
  int _utteranceSeq = 0;
  VoiceUtteranceToken? _pending;
  final _history = <_DraftOperation>[];

  /// 当前草稿正文（唯一真源，页面用它回写输入框）。
  String get text => _text;

  /// 草稿版本；每次成功追加、撤销或用户改写都递增。
  int get revision => _revision;

  ContinuousVoicePhase get phase => _phase;

  /// 最近一次状态说明（低能量、空闲暂停、失败原因）；只展示，不授予发送。
  String? get message => _message;

  /// 最近一句的音频质量；`lowEnergy` 只提示，不判定非本人。
  VoiceCaptureQuality? get lastQuality => _lastQuality;

  /// 等待回填的 token；为 null 表示没有在途转写。
  VoiceUtteranceToken? get pendingToken => _pending;

  /// 是否正在听（可以开始下一句）。
  bool get canListen => _phase == ContinuousVoicePhase.listening;

  /// 是否有在途转写；此时任何发送/继续录音都必须等待。
  bool get isProcessing => _phase == ContinuousVoicePhase.processing;

  bool get hasUndo => _history.isNotEmpty;

  /// 最近一次草稿操作（可能是一次语音追加或一次改写）；null 表示没有历史。
  VoiceDraftOperation? get lastOperation {
    if (_history.isEmpty) return null;
    final last = _history.last;
    return VoiceDraftOperation(
      utteranceId: last.utteranceId,
      before: last.before,
      after: last.after,
    );
  }

  int get undoDepth => _history.length;

  /// 撤销栈占用的字符总量（before+after），用于预算断言。
  int get historyCharacters =>
      _history.fold(0, (sum, entry) => sum + entry.characters);

  /// 显式开启（默认关闭由页面保证）。
  void start() {
    if (_phase == ContinuousVoicePhase.listening ||
        _phase == ContinuousVoicePhase.processing) {
      return;
    }
    _phase = ContinuousVoicePhase.listening;
    _message = null;
  }

  /// 用户暂停：只停采集，草稿与历史不动。
  void pause({String? message}) {
    if (_phase == ContinuousVoicePhase.off ||
        _phase == ContinuousVoicePhase.processing) {
      return;
    }
    _phase = ContinuousVoicePhase.paused;
    _message = message ?? '已暂停，草稿已保留';
  }

  /// 从暂停继续（只在暂停态生效，避免抢走处理中的话）。
  void resume() {
    if (_phase != ContinuousVoicePhase.paused) return;
    _phase = ContinuousVoicePhase.listening;
    _message = null;
  }

  /// 空闲超时：暂停并保留草稿；由页面显示一键恢复入口。
  void pauseForIdle() {
    if (_phase != ContinuousVoicePhase.listening) return;
    _phase = ContinuousVoicePhase.paused;
    _message = '长时间没有说话，已暂停；草稿已保留';
  }

  /// 结束连续模式：草稿保留，撤销历史保留（用户仍可撤最后一句）。
  void stop() {
    _phase = ContinuousVoicePhase.off;
    _pending = null;
    _message = null;
  }

  /// 记录一次失败：草稿不丢，回到可重试的监听态。
  void fail(String message) {
    _pending = null;
    _phase = _phase == ContinuousVoicePhase.off
        ? ContinuousVoicePhase.off
        : ContinuousVoicePhase.listening;
    _message = message;
  }

  /// 开始一句：绑定当前版本。不在监听态时返回 null（页面据此不冒充在录）。
  VoiceUtteranceToken? beginUtterance() {
    if (_phase != ContinuousVoicePhase.listening) return null;
    final token = VoiceUtteranceToken(
      utteranceId: 'u${++_utteranceSeq}',
      baseRevision: _revision,
    );
    _pending = token;
    _phase = ContinuousVoicePhase.processing;
    _message = null;
    return token;
  }

  /// 丢弃一句已回填到 token 但尚未追加的转写（重录替换走不同路径）。
  ///
  /// 与 `applyTranscript` 一样只消费待处理 token；不改草稿、不写历史。
  bool discardUtterance(VoiceUtteranceToken token) {
    final pending = _pending;
    if (pending == null || pending.utteranceId != token.utteranceId) {
      return false;
    }
    _pending = null;
    _phase = _phase == ContinuousVoicePhase.paused
        ? ContinuousVoicePhase.paused
        : ContinuousVoicePhase.listening;
    return true;
  }

  /// 回填转写并追加到草稿。
  ///
  /// 同一 token 只消费一次；基础版本不一致或文本为空都视为过期，不修改草稿。
  /// 无论结果如何都会结束 `processing`（回到监听或用户暂停态），否则界面会
  /// 永远停在「正在转写」。
  VoiceTranscriptOutcome applyTranscript(
    VoiceUtteranceToken token,
    String transcript, {
    VoiceCaptureQuality? quality,
  }) {
    final pending = _pending;
    if (pending == null || pending.utteranceId != token.utteranceId) {
      _lastQuality = quality ?? _lastQuality;
      return VoiceTranscriptOutcome.duplicate;
    }
    _pending = null;
    final wasPaused = _phase == ContinuousVoicePhase.paused;
    _phase = wasPaused
        ? ContinuousVoicePhase.paused
        : ContinuousVoicePhase.listening;
    final text = transcript.trim();
    if (text.isEmpty || token.baseRevision != _revision) {
      _lastQuality = quality ?? _lastQuality;
      _message = text.isEmpty ? '没有听清这一句，请重说' : '这句转写回来时草稿已被修改，已丢弃';
      return VoiceTranscriptOutcome.stale;
    }
    final previous = _text;
    final separator = previous.isEmpty || previous.endsWith('\n') ? '' : '\n';
    _text = '$previous$separator$text';
    _revision++;
    _lastQuality = quality ?? _lastQuality;
    _history.add(
      _DraftOperation(
        utteranceId: token.utteranceId,
        before: previous,
        after: _text,
      ),
    );
    _trimHistory();
    if (_lastQuality?.lowEnergy ?? false) {
      _message = '声音偏小，已追加；如不是你说的内容请撤销';
    } else if (_lastQuality?.mostlySilent ?? false) {
      _message = '这段录音几乎静音，已追加；请确认内容';
    } else {
      _message = null;
    }
    return VoiceTranscriptOutcome.applied;
  }

  /// 撤销最近一次仍可撤销的追加；返回 true 表示草稿已回退。
  ///
  /// 处理中不允许撤销：那会让回填的 baseRevision 立刻失效并掩盖用户意图，
  /// 应先等这一句落地或失败。
  bool undo() {
    if (_phase == ContinuousVoicePhase.processing || _history.isEmpty) {
      return false;
    }
    final last = _history.removeLast();
    _text = last.before;
    _revision++;
    _message = '已撤销上一句语音追加';
    return true;
  }

  /// 应用一次外部改写（草稿改写/重录）：保留原文供撤销，并递增版本。
  ///
  /// `before` 必须等于当前草稿：调用方据此拒绝晚到的旧结果，避免把新内容
  /// 覆盖回旧快照。
  void applyReplacement({
    required String utteranceId,
    required String before,
    required String after,
  }) {
    if (_text != before) return;
    if (after == before) return;
    _text = after;
    _revision++;
    _history.add(
      _DraftOperation(utteranceId: utteranceId, before: before, after: after),
    );
    _trimHistory();
    _message = null;
  }

  /// 用户手动改写草稿（输入框、附件无关的正文变化）。
  ///
  /// 递增版本让在途识别的 baseRevision 失效，但不新增撤销项——撤销只回退
  /// 语音追加，避免把用户自己的编辑也算成「语音修改」。
  void setText(String value) {
    if (_text == value) return;
    _text = value;
    _revision++;
    if (_phase == ContinuousVoicePhase.error) {
      _phase = ContinuousVoicePhase.listening;
    }
    _message = null;
  }

  void _trimHistory() {
    while (_history.length > maxUndoEntries) {
      _history.removeAt(0);
    }
    while (_history.isNotEmpty && historyCharacters > maxHistoryCharacters) {
      _history.removeAt(0);
    }
  }
}
