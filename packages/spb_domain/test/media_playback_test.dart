import 'package:spb_domain/spb_domain.dart';
import 'package:test/test.dart';

AgentFileItem file(String path, {String action = 'created', String? mime}) =>
    AgentFileItem(
      id: path,
      createdAt: DateTime.utc(2026),
      relativePath: path,
      fileName: path.split('/').last,
      displayName: path,
      action: action,
      ufsFileId: path,
      mimeType: mime,
    );

void main() {
  test('媒体识别兼容通用 MIME，主动内容继续隔离', () {
    expect(
      resolvePlayableMedia(
        mimeType: 'audio/mpeg; charset=binary',
        fileName: 'a',
      ),
      PlayableMediaKind.audio,
    );
    expect(
      resolvePlayableMedia(
        mimeType: 'application/octet-stream',
        fileName: 'clip.MP4',
      ),
      PlayableMediaKind.video,
    );
    expect(
      resolvePlayableMedia(mimeType: 'text/html', fileName: 'clip.mp4'),
      isNull,
    );
    expect(
      resolvePlayableMedia(mimeType: 'video/mp4', fileName: 'page.html'),
      isNull,
    );
    expect(resolvePlayableMedia(fileName: 'readme.pdf'), isNull);
  });

  test('TTS 按数字排序、去重，排除其它 turn、流、已删文件和已播片段', () {
    final selected = file('reports/tts/t1/speech_t1_2.mp3');
    final third = file('reports/tts/t1/speech_t1_3.mp3');
    final tenth = file('reports/tts/t1/speech_t1_10.mp3');
    expect(
      mediaPlaybackQueue(selected, [
        tenth,
        third,
        third,
        selected,
        file('reports/tts/t1/speech_t1_1.mp3'),
        file('reports/tts/t2/speech_t2_3.mp3'),
        file('reports/tts/t1/narration_t1_3.mp3'),
        file('reports/tts/t1/speech_t1_4.mp3', action: 'deleted'),
      ]),
      [selected, third, tenth],
    );
    final ordinary = file('audio.mp3');
    expect(mediaPlaybackQueue(ordinary, [selected, third]), [ordinary]);
  });
}
