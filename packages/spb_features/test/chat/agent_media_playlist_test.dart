import 'dart:async';
import 'dart:io';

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
  bool failAppend = false;
  bool failJump = false;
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
    if (failAppend) throw StateError('simulated append failure');
    appended.add(localPath);
  }

  @override
  Future<void> jump(int index) async {
    if (failJump) throw StateError('simulated jump failure');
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

  testWidgets('列表模式跳段不重新下载，播完后仍能返回上一段', (tester) async {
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

  for (final failure in ['download', 'null', 'empty', 'append']) {
    testWidgets('后续段$failure失败上报失败，不误报整轮完成，恢复后可重试', (tester) async {
      final player = _PlaylistPlayer()..failAppend = failure == 'append';
      final outcomes = <AgentMediaPlaybackEnd>[];
      final first = _file('reports/tts/failure/speech_failure_1.mp3');
      final second = _file('reports/tts/failure/speech_failure_2.mp3');
      var broken = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AgentMediaPreview(
              file: first,
              siblings: [first, second],
              load: (file, _) async {
                if (file.id == second.id && broken) {
                  if (failure == 'download') {
                    throw StateError('simulated download failure');
                  }
                  if (failure == 'null') return null;
                  if (failure == 'empty') return '';
                }
                return file.fileName;
              },
              createPlayer: () => player,
              onPlaybackEnded: outcomes.add,
            ),
          ),
        ),
      );
      await _pump(tester);
      expect(player.playing, isTrue, reason: '预取失败不打断正在播放的第一段');
      player.finish();
      await _pump(tester);
      expect(outcomes, [AgentMediaPlaybackEnd.failed]);
      expect(
        find.byKey(const ValueKey('media-playback-error')),
        findsOneWidget,
      );
      broken = false;
      player.failAppend = false;
      await tester.tap(find.byKey(const ValueKey('media-retry')));
      await _pump(tester);
      expect(player.openedPlaylists, hasLength(2));
      expect(player.appended, [second.fileName]);
      player.advanceTo(1);
      player.finish();
      await _pump(tester);
      expect(outcomes, [
        AgentMediaPlaybackEnd.failed,
        AgentMediaPlaybackEnd.completed,
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pump(tester);
    });
  }

  testWidgets('末段下载迟到后跳转失败，上报失败而非完整播完', (tester) async {
    final player = _PlaylistPlayer()..failJump = true;
    final first = _file('reports/tts/jump/speech_jump_1.mp3');
    final second = _file('reports/tts/jump/speech_jump_2.mp3');
    final download = Completer<String?>();
    final outcomes = <AgentMediaPlaybackEnd>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first, second],
            load: (file, _) async =>
                file.id == second.id ? download.future : file.fileName,
            createPlayer: () => player,
            onPlaybackEnded: outcomes.add,
          ),
        ),
      ),
    );
    await _pump(tester);
    player.finish();
    await _pump(tester);
    expect(outcomes, isEmpty, reason: '追加仍在途时不能提前收尾');
    download.complete(second.fileName);
    await _pump(tester);
    expect(player.appended, [second.fileName]);
    expect(outcomes, [AgentMediaPlaybackEnd.failed], reason: '已追加不代表已成功播放');
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester);
  });

  testWidgets('当前段播放中收到新段立即追加，列表播完后晚到的新段也可续播', (tester) async {
    final player = _PlaylistPlayer();
    final updates = StreamController<List<AgentFileItem>>.broadcast();
    final first = _file('reports/tts/late/speech_late_1.mp3');
    final second = _file('reports/tts/late/speech_late_2.mp3');
    final third = _file('reports/tts/late/speech_late_3.mp3');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first],
            siblingUpdates: updates.stream,
            load: (file, _) async => file.fileName,
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    final stops = player.stops;
    updates.add([first, second]);
    await _pump(tester);
    expect(player.appended, [second.fileName]);
    expect(player.stops, stops);
    player.advanceTo(1);
    player.finish();
    await _pump(tester);
    updates.add([first, second, third]);
    await _pump(tester);
    expect(player.appended, [second.fileName, third.fileName]);
    expect(player.playlistIndex, 2);
    expect(player.playing, isTrue);
    expect(player.openedPlaylists, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester);
    await updates.close();
  });

  testWidgets('重播的新轮独立追加，旧轮下载迟到不能串进新列表', (tester) async {
    final player = _PlaylistPlayer();
    final controller = AgentMediaPreviewController();
    addTearDown(controller.dispose);
    final first = _file('reports/tts/replay/speech_replay_1.mp3');
    final second = _file('reports/tts/replay/speech_replay_2.mp3');
    final oldLoad = Completer<String?>();
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first, second],
            controller: controller,
            load: (file, _) async {
              if (file.id == second.id && loads++ == 0) return oldLoad.future;
              return file.fileName;
            },
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    controller.replay();
    await _pump(tester);
    expect(player.openedPlaylists, hasLength(2));
    expect(player.appended, [second.fileName]);
    oldLoad.complete('stale-second.mp3');
    await _pump(tester);
    expect(player.appended, [second.fileName]);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester);
  });

  testWidgets('播过的缓存仍供上一段与重播使用，关闭预览后删除', (tester) async {
    final player = _PlaylistPlayer();
    final controller = AgentMediaPreviewController();
    addTearDown(controller.dispose);
    final first = _file('reports/tts/cache/speech_cache_1.mp3');
    final second = _file('reports/tts/cache/speech_cache_2.mp3');
    MediaFileCache? activeCache;
    final firstLoad = Completer<String?>();
    final secondLoad = Completer<String?>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first, second],
            controller: controller,
            createPlayer: () => player,
            load: (file, cache) {
              activeCache = cache;
              return file.id == first.id ? firstLoad.future : secondLoad.future;
            },
          ),
        ),
      ),
    );
    await _pump(tester);
    late String firstPath;
    late String secondPath;
    await tester.runAsync(() async {
      firstPath = await activeCache!.load(
        key: '${first.ufsFileId}:${first.contentRevision}',
        extension: '.mp3',
        download: () async => Stream.value([1, 2, 3]),
      );
      secondPath = await activeCache!.load(
        key: '${second.ufsFileId}:${second.contentRevision}',
        extension: '.mp3',
        download: () async => Stream.value([4, 5, 6]),
      );
    });
    firstLoad.complete(firstPath);
    secondLoad.complete(secondPath);
    await _pump(tester);
    expect(player.appended, [secondPath]);
    player.advanceTo(1);
    await _pump(tester);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.tap(find.byKey(const ValueKey('media-previous')));
    await _pump(tester);
    expect(player.playlistIndex, 0);
    expect(await tester.runAsync(() => File(firstPath).exists()), isTrue);
    expect(player.openedPlaylists, hasLength(1));
    controller.replay();
    await _pump(tester);
    expect(player.openedPlaylists, hasLength(2));
    expect(await tester.runAsync(() => File(firstPath).exists()), isTrue);
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _pump(tester);
      // 在真实异步区退出：播放器关闭后，缓存还需完成文件系统清理。
      for (var i = 0; i < 50 && await File(firstPath).exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await File(firstPath).exists(), isFalse);
      expect(await File(secondPath).exists(), isFalse);
    });
  });
}
