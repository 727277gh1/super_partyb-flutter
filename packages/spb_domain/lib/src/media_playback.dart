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

/// TTS 只串联同 turn、同语音种类，按服务端分段编号排序；普通媒体只播放自身。
/// 从用户点击的那一段开始，不把历史轮次或思考填充语混入回复。
List<AgentFileItem> mediaPlaybackQueue(
  AgentFileItem selected,
  Iterable<AgentFileItem> files,
) {
  final meta = parseTTSAudioPath(selected.relativePath);
  if (meta == null) return [selected];
  final byId = <String, AgentFileItem>{selected.id: selected};
  for (final file in files) {
    final candidate = parseTTSAudioPath(file.relativePath);
    if (file.isDeleted ||
        (file.ufsFileId ?? '').isEmpty ||
        candidate == null ||
        candidate.turnId != meta.turnId ||
        candidate.kind != meta.kind ||
        candidate.part < meta.part) {
      continue;
    }
    byId[file.id] = file;
  }
  final queue = byId.values.toList()
    ..sort((a, b) {
      final order = parseTTSAudioPath(a.relativePath)!.part
          .compareTo(parseTTSAudioPath(b.relativePath)!.part);
      return order != 0 ? order : a.id.compareTo(b.id);
    });
  return queue;
}
