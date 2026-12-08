import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

/// 支持原生播放列表的播放器：记录 openPlaylist/append/jump 的调用形态，
/// 用来证明 TTS 分段不再逐段 stop/open。
class _PlaylistPlayer extends MediaPlayback {
  final openedPlaylists = <List<String>>[];
  final appended = <String>[];
  final opened = <String>[];
  int stops = 0;
  int _index = 0;
  @override
  bool playing = false;
  @override
  bool completed = false;
  @override
  bool get buffering => false;
  @override
  Duration position = Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 10);
  @override
  double rate = 1;
  @override
  String? get error => null;

  @override
  bool get supportsPlaylist => true;

  @override
  int get playlistIndex => _index;

  @override
  Future<void> openPlaylist(List<String> localPaths) async {
    openedPlaylists.add(List.of(localPaths));
    playing = true;
    completed = false;
    position = Duration.zero;
    _index = 0;
    notifyListeners();
  }

  @override
  Future<void> appendToPlaylist(String localPath) async {
    appended.add(localPath);
  }

  @override
  Future<void> jump(int index) async {
    _index = index;
    completed = false;
    notifyListeners();
  }

  @override
  Future<void> open(String localPath) async {
    opened.add(localPath);
    playing = true;
    completed = false;
    notifyListeners();
  }

  @override
  Future<void> play() async {
    playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    playing = false;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    stops++;
    playing = false;
    completed = false;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration value) async {
    position = value;
    notifyListeners();
  }

  @override
  Future<void> setRate(double value) async {
    rate = value;
    notifyListeners();
  }

  @override
  Widget buildVideo() => const SizedBox.shrink();

  @override
  Future<void> close() async {}

  /// 模拟解码器自动播完一段、切到下一段。
  void advanceTo(int index) {
    _index = index;
    position = Duration.zero;
    notifyListeners();
  }

  void finish() {
    playing = false;
    completed = true;
    notifyListeners();
  }
}

AgentFileItem _file(String path) => AgentFileItem(
  id: path,
  createdAt: DateTime.utc(2026),
  relativePath: path,
  fileName: path.split('/').last,
  displayName: path,
  action: 'created',
  ufsFileId: path,
  ttsKind: TtsStreamKind.reply,
);

Future<void> _pump(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump();
  }
}

void main() {
  testWidgets('TTS 分段进入单一播放列表：后续段追加而不是重新打开', (tester) async {
    final player = _PlaylistPlayer();
    AgentMediaPlaybackEnd? ended;
    final first = _file('reports/tts/t1/speech_t1_1.mp3');
    final second = _file('reports/tts/t1/speech_t1_2.mp3');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [second, first],
            load: (file, _) async => file.fileName,
            createPlayer: () => player,
            onPlaybackEnded: (end) => ended = end,
          ),
        ),
      ),
    );
    await _pump(tester);
    // 首段独占列表打开，第二段作为同一列表的尾部追加：没有逐段 open，
    // 也就没有段间的 stop → 重新起播延迟。
    expect(player.openedPlaylists, [
      ['speech_t1_1.mp3'],
    ]);
    expect(player.appended, ['speech_t1_2.mp3']);
    expect(player.opened, isEmpty);
    // 起播前清空播放器的那次 stop 与接缝无关；换段期间不能再出现 stop/open。
    final stopsAfterOpen = player.stops;
    player.advanceTo(1);
    await _pump(tester);
    expect(find.text('第 2 / 2 段'), findsOneWidget);
    // 段间自动切换没有 stop/open：接缝处不会重新初始化解码器。
    expect(player.stops, stopsAfterOpen);
    player.finish();
    await _pump(tester);
    expect(ended, AgentMediaPlaybackEnd.completed);
  });

  testWidgets('列表模式跳段不重新下载，晚到分段追加后从末尾继续', (tester) async {
    final player = _PlaylistPlayer();
    final first = _file('reports/tts/t2/speech_t2_1.mp3');
    final second = _file('reports/tts/t2/speech_t2_2.mp3');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first, second],
            load: (file, _) async => file.fileName,
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(player.openedPlaylists.length, 1);
    expect(player.appended, ['speech_t2_2.mp3']);
    player.advanceTo(1);
    await _pump(tester);
    // 列表已覆盖两段：播完即终态，不再按「下一段」重新打开。
    player.finish();
    await _pump(tester);
    expect(player.opened, isEmpty);
    expect(player.openedPlaylists.length, 1);
    // 手动回到上一段：列表内 jump，不重新 open。
    await tester.tap(find.byKey(const ValueKey('media-previous')));
    await _pump(tester);
    expect(player.playlistIndex, 0);
    expect(player.openedPlaylists.length, 1);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
  });
}
