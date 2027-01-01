/// 回复播放与监听恢复的轮次状态，不依赖播放器或麦克风实现。
enum ReplyPlaybackStage { idle, sending, waiting, playing }

enum ReplyPlaybackSettlement {
  discarded,
  keptStopped,
  resumed,
  deviceChanged,
  resumeFailed,
  failed,
}

/// 管理回复轮次、监听意愿与收尾所有权。
///
/// 宿主提供设备动作及账号/前台资格检查；每次异步动作后重新核对轮次。
/// 旧收尾的 finally 只能释放自身的锁，不能阻塞或释放后来轮次的收尾。
class ReplyPlaybackController {
  int _round = 0;
  int? _settlingRound;
  ReplyPlaybackStage _stage = ReplyPlaybackStage.idle;
  bool _resumeListening = false;
  bool _monitoring = false;
  int _leaseRevision = 0;

  int get round => _round;
  ReplyPlaybackStage get stage => _stage;
  bool get resumeListening => _resumeListening;
  bool get monitoring => _monitoring;
  int get leaseRevision => _leaseRevision;

  int begin({
    required ReplyPlaybackStage stage,
    required bool resumeListening,
    required bool monitoring,
    required int leaseRevision,
  }) {
    _round++;
    _stage = stage;
    _resumeListening = resumeListening;
    _monitoring = monitoring;
    _leaseRevision = leaseRevision;
    return _round;
  }

  void invalidate() {
    _round++;
    _stage = ReplyPlaybackStage.idle;
    disableMonitoring();
  }

  void disableMonitoring() {
    _resumeListening = false;
    _monitoring = false;
  }

  void wait() => _stage = ReplyPlaybackStage.waiting;
  void play() => _stage = ReplyPlaybackStage.playing;

  /// busy 锁属于轮次；允许新轮次在旧设备调用仍未返回时独立收尾。
  Future<ReplyPlaybackSettlement> settle({
    required int round,
    required bool Function() isCurrent,
    required Future<void> Function() stopPlayback,
    required void Function() onPlaybackStopped,
    required Future<void> Function() stopMonitoring,
    required bool Function(int leaseRevision) canResume,
    required void Function() onResuming,
    required Future<bool> Function() resume,
  }) async {
    bool current() => round == _round && isCurrent() && round == _round;
    if (!current() || _settlingRound == round) {
      return ReplyPlaybackSettlement.discarded;
    }
    _settlingRound = round;
    try {
      await stopPlayback();
      if (!current()) return ReplyPlaybackSettlement.discarded;
      onPlaybackStopped();
      if (!current()) return ReplyPlaybackSettlement.discarded;
      if (!_resumeListening) {
        await stopMonitoring();
        if (!current()) return ReplyPlaybackSettlement.discarded;
        _complete();
        return ReplyPlaybackSettlement.keptStopped;
      }
      if (!canResume(_leaseRevision)) {
        return current()
            ? ReplyPlaybackSettlement.deviceChanged
            : ReplyPlaybackSettlement.discarded;
      }
      if (!current()) return ReplyPlaybackSettlement.discarded;
      onResuming();
      if (!current()) return ReplyPlaybackSettlement.discarded;
      final resumed = await resume();
      if (!current()) return ReplyPlaybackSettlement.discarded;
      if (!resumed) return ReplyPlaybackSettlement.resumeFailed;
      _complete();
      return ReplyPlaybackSettlement.resumed;
    } on Object {
      return current()
          ? ReplyPlaybackSettlement.failed
          : ReplyPlaybackSettlement.discarded;
    } finally {
      if (_settlingRound == round) _settlingRound = null;
    }
  }

  void _complete() {
    _round++;
    _stage = ReplyPlaybackStage.idle;
  }
}
