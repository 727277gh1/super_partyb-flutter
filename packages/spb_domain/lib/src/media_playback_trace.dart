import 'dart:collection';

import 'package:meta/meta.dart';
import 'package:spb_core/spb_core.dart';

/// TTS/媒体播放的分段串联快照（诊断用，**不含路径、URL、文件名或音频内容**）。
///
/// ## 它回答什么问题
///
/// 「语音只播了第一段」有三种完全不同的成因，界面上的「第 n / m 段」分不开：
///
/// | 成因 | 判据 |
/// |---|---|
/// | 后续分段没进队列（兄弟列表或更新流没接） | `queue` 一直是 1 |
/// | 进了队列但没下载/追加成功 | `queue` > `appended`，且停在起播段 |
/// | 追加成功但播放器没接续 | `appended == queue`，却 `index` 不动 |
///
/// ## 为什么是静态探针
///
/// 与 `TimelineProbe` 同一取舍：导出诊断时播放页已卸载，
/// `AgentMediaPreview` 的状态随之消失，故由它在关键跃迁写入这里，报告读最近
/// 若干条。报告会被用户贴进公开 issue，所以**只记计数、布尔和固定短名**——
/// 不记 `relativePath`、`ufsFileId`、本地缓存路径或原生错误正文。
class MediaPlaybackTrace {
  MediaPlaybackTrace._();

  /// 环形缓冲容量：够看出「队列涨了没有、追加跟不跟得上」，又不至于刷屏。
  static const capacity = 12;

  static final Queue<String> _lines = Queue<String>();

  /// 最近一次跃迁；从未播放过为 null。
  static String? get latest => _lines.isEmpty ? null : _lines.last;

  /// 记录一次跃迁。
  ///
  /// [stage] 与 [outcome] 只接受本文件调用点写死的短名（中文阶段名 /
  /// `completed` 这类枚举名），不能传原生错误或用户内容。
  static void record({
    required String stage,
    required int queue,
    required int appended,
    required int index,
    required bool playlist,
    String? outcome,
    DateTime? at,
  }) {
    final time = at ?? DateTime.now();
    final line =
        '${_clock(time)} $stage queue=$queue appended=$appended '
        'index=$index playlist=$playlist'
        '${outcome == null ? '' : ' outcome=$outcome'}';
    _lines.addLast(line);
    while (_lines.length > capacity) {
      _lines.removeFirst();
    }
    // 同时写入本地日志：进程被杀或页面卸载后，环形缓冲就没了，
    // 而 app.log / 导出诊断报告仍能保留毫秒级时间线。只记固定短名与计数。
    SpbLog.debug('媒体播放', {'trace': line});
  }

  /// 报告小节的内容（按时间顺序，最新在最后）；从未播放过返回空列表。
  static List<String> reportLines() => List<String>.unmodifiable(_lines);

  /// 清空（测试隔离）。
  @visibleForTesting
  static void reset() => _lines.clear();

  static String _clock(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(at.hour)}:${two(at.minute)}:${two(at.second)}'
        '.${at.millisecond.toString().padLeft(3, '0')}';
  }
}
