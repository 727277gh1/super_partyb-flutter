import 'conversation_item.dart';
import 'file_preview.dart';
import 'tts_audio_path.dart';

/// 可由应用内媒体引擎播放的文件类型。
enum PlayableMediaKind { audio, video }

PlayableMediaKind? resolvePlayableMedia({
  String? mimeType,
  required String fileName,
}) {
  final mime = normalizeMimeType(mimeType);
  // 主动内容仍交给隔离预览域，即使文件扩展名伪装成媒体。
  if (mime == 'text/html' ||
      mime == 'image/svg+xml' ||
      mime == 'application/xhtml+xml') {
    return null;
  }
  final ext = fileExtensionOf(fileName);
  if ({'.html', '.htm', '.svg', '.svgz', '.xhtml'}.contains(ext)) return null;
  if (mime.startsWith('video/')) return PlayableMediaKind.video;
  if (mime.startsWith('audio/')) return PlayableMediaKind.audio;
  if ({
    '.mp4',
    '.m4v',
    '.mov',
    '.webm',
    '.mkv',
    '.avi',
    '.mpeg',
    '.mpg',
    '.3gp',
  }.contains(ext)) {
    return PlayableMediaKind.video;
  }
  if ({
    '.mp3',
    '.wav',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
    '.flac',
    '.aiff',
    '.wma',
  }.contains(ext)) {
    return PlayableMediaKind.audio;
  }
  return null;
}

/// 默认只串联同 turn、同语音种类，按服务端分段编号排序；普通媒体只播放自身。
/// 免手页可显式传 orderedTts，按给定顺序串联同 turn 的思考播报与回复。
List<AgentFileItem> mediaPlaybackQueue(
  AgentFileItem selected,
  Iterable<AgentFileItem> files, {
  bool orderedTts = false,
}) {
  final meta = parseTTSAudioPath(selected.relativePath);
  if (meta == null) return [selected];
  final byId = <String, AgentFileItem>{selected.id: selected};
  for (final file in files) {
    final candidate = parseTTSAudioPath(file.relativePath);
    if (file.isDeleted ||
        (file.ufsFileId ?? '').isEmpty ||
        candidate == null ||
        candidate.turnId != meta.turnId ||
        (!orderedTts && candidate.kind != meta.kind) ||
        (orderedTts && candidate.kind == TtsStreamKind.filesummary) ||
        (!orderedTts && candidate.part < meta.part)) {
      continue;
    }
    byId[file.id] = file;
  }
  // 免手页按实际到达顺序串联思考播报和回复；各流内部由收集器保证顺序。
  if (orderedTts) return byId.values.toList();
  final queue = byId.values.toList()
    ..sort((a, b) {
      final order = parseTTSAudioPath(a.relativePath)!.part
          .compareTo(parseTTSAudioPath(b.relativePath)!.part);
      return order != 0 ? order : a.id.compareTo(b.id);
    });
  return queue;
}
