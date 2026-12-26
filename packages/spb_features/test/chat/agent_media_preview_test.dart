import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/spb_features.dart';
import 'package:spb_platform/spb_platform.dart';

class _Player extends MediaPlayback {
  final opened = <String>[];
  bool closed = false;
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
  Future<void> open(String localPath) async {
    opened.add(localPath);
    playing = true;
    completed = false;
    position = Duration.zero;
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
  Widget buildVideo() =>
      const ColoredBox(key: ValueKey('fake-video'), color: Colors.black);
  @override
  Future<void> close() async {
    closed = true;
  }

  void finish() {
    playing = false;
    completed = true;
    notifyListeners();
  }
}

/// 原生播放列表模式的假播放器（mpv gapless 路径）。
class _PlaylistPlayer extends _Player {
  final playlist = <String>[];
  int index = 0;

  @override
  bool get supportsPlaylist => true;
  @override
  int get playlistIndex => index;

  @override
  Future<void> openPlaylist(List<String> localPaths) async {
    playlist
      ..clear()
      ..addAll(localPaths);
    index = 0;
    opened.addAll(localPaths);
    playing = true;
    completed = false;
    notifyListeners();
  }

  @override
  Future<void> appendToPlaylist(String localPath) async {
    playlist.add(localPath);
  }

  @override
  Future<void> jump(int value) async {
    index = value;
    completed = false;
    notifyListeners();
  }
}

AgentFileItem _file(String path, {TtsStreamKind? tts}) => AgentFileItem(
  id: path,
  createdAt: DateTime.utc(2026),
  relativePath: path,
  fileName: path.split('/').last,
  displayName: path,
  action: 'created',
  ufsFileId: path,
  ttsKind: tts,
);

Future<void> _pump(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
}

void main() {
  testWidgets('明确重播将两段队列从第二段重置到首段零位，重复重播与后台隔离', (tester) async {
    final player = _Player();
    final control = AgentMediaPreviewController();
    addTearDown(control.dispose);
    final first = _file('reports/tts/t/speech_t_1.mp3');
    final second = _file('reports/tts/t/speech_t_2.mp3');
    var active = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [second, first],
            controller: control,
            playbackActive: () => active,
            load: (file, _) async => file.fileName,
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    player.finish();
    await _pump(tester);
    expect(player.opened, ['speech_t_1.mp3', 'speech_t_2.mp3']);
    player.position = const Duration(seconds: 5);
    control.replay();
    await _pump(tester);
    expect(player.opened.last, 'speech_t_1.mp3');
    expect(player.position, Duration.zero);
    player.finish();
    await _pump(tester);
    expect(player.opened.last, 'speech_t_2.mp3');
    control.replay();
    control.replay();
    await _pump(tester);
    expect(player.opened.last, 'speech_t_1.mp3');
    expect(player.position, Duration.zero);
    final count = player.opened.length;
    active = false;
    control.replay();
    await _pump(tester);
    expect(player.opened.length, count);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
    expect(player.closed, isTrue);
    control.replay();
    await _pump(tester);
    expect(player.opened.length, count);
  });

  testWidgets('重播覆盖在途旧分段下载，迟到旧段不能抢回队列', (tester) async {
    final player = _Player();
    final control = AgentMediaPreviewController();
    addTearDown(control.dispose);
    final secondLoad = Completer<String?>();
    final first = _file('reports/tts/t/speech_t_1.mp3');
    final second = _file('reports/tts/t/speech_t_2.mp3');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first, second],
            controller: control,
            load: (file, _) async =>
                file.id == second.id ? secondLoad.future : file.fileName,
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    player.finish();
    await _pump(tester);
    control.replay();
    await _pump(tester);
    secondLoad.complete(second.fileName);
    await _pump(tester);
    expect(player.opened, ['speech_t_1.mp3', 'speech_t_1.mp3']);
    expect(player.position, Duration.zero);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
  });

  testWidgets('TTS 卡片播放进入内置播放器，暂停、拖动、倍速并正确释放', (tester) async {
    final player = _Player();
    final file = _file(
      'reports/tts/t1/speech_t1_1.mp3',
      tts: TtsStreamKind.reply,
    );
    var byteLoads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentFileCard(
            file: file,
            onPreview: AgentFilePreviewCallbacks(
              loadBytes: (_) async {
                byteLoads++;
                return [1];
              },
              loadMedia: (file, cache) async => '/local/${file.fileName}',
              createMediaPlayer: () => player,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('tts-play')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-media-preview')), findsOneWidget);
    expect(byteLoads, 0);
    expect(player.opened, ['/local/speech_t1_1.mp3']);
    await tester.tap(find.byKey(const ValueKey('media-play-pause')));
    await _pump(tester);
    expect(player.playing, isFalse);
    tester.widget<Slider>(find.byKey(const ValueKey('media-seek'))).onChanged!(
      5000,
    );
    await _pump(tester);
    expect(player.position, const Duration(seconds: 5));
    await tester.tap(find.byKey(const ValueKey('media-rate')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.5×'));
    await tester.pumpAndSettle();
    expect(player.rate, 1.5);
    await tester.tap(find.byKey(const ValueKey('agent-file-preview-back')));
    await tester.pumpAndSettle();
    expect(player.closed, isTrue);
  });

  testWidgets('控制器可按队列序号跳到指定语音段', (tester) async {
    final player = _PlaylistPlayer();
    final control = AgentMediaPreviewController();
    addTearDown(control.dispose);
    final first = _file(
      'reports/tts/t2/speech_t2_1.mp3',
      tts: TtsStreamKind.reply,
    );
    final second = _file(
      'reports/tts/t2/speech_t2_2.mp3',
      tts: TtsStreamKind.reply,
    );
    final third = _file(
      'reports/tts/t2/speech_t2_3.mp3',
      tts: TtsStreamKind.reply,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first, second, third],
            orderedTts: true,
            controller: control,
            load: (file, _) async => file.fileName,
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    await control.playIndex(2);
    await _pump(tester);
    expect(player.playlist, [
      'speech_t2_1.mp3',
      'speech_t2_2.mp3',
      'speech_t2_3.mp3',
    ]);
    expect(player.index, 2);
    expect(player.playing, isTrue);

    // 越界不改变当前段。
    await control.playIndex(9);
    await _pump(tester);
    expect(player.index, 2);
  });

  testWidgets('TTS 分段连续播放，支持晚到片段；进入后台后不续播', (tester) async {
    final player = _Player();
    final updates = StreamController<List<AgentFileItem>>.broadcast();
    final first = _file('reports/tts/t1/speech_t1_1.mp3');
    final second = _file('reports/tts/t1/speech_t1_2.mp3');
    final third = _file('reports/tts/t1/speech_t1_3.mp3');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [second, first],
            siblingUpdates: updates.stream,
            load: (file, _) async => file.fileName,
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    player.finish();
    await _pump(tester);
    expect(player.opened, ['speech_t1_1.mp3', 'speech_t1_2.mp3']);
    player.finish();
    await _pump(tester);
    updates.add([third, first, second]);
    await _pump(tester);
    expect(player.opened.last, 'speech_t1_3.mp3');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await _pump(tester);
    expect(player.playing, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _pump(tester);
    expect(player.playing, isFalse);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
    expect(player.closed, isTrue);
    await updates.close();
  });

  testWidgets('视频渲染与下载失败重试共用播放链路，关闭后下载结果不能启动播放', (tester) async {
    final player = _Player();
    final loading = Completer<String?>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: _file('clip.mp4'),
            load: (_, _) => loading.future,
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(find.byKey(const ValueKey('fake-video')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
    loading.complete('/local/clip.mp4');
    await _pump(tester);
    expect(player.opened, isEmpty);
    expect(player.closed, isTrue);
  });

  testWidgets('分段标签显示已加载段数，追加完成后收起', (tester) async {
    MediaPlaybackTrace.reset();
    addTearDown(MediaPlaybackTrace.reset);
    final player = _PlaylistPlayer();
    final second = Completer<String?>();
    final first = _file(
      'reports/tts/t1/speech_t1_1.mp3',
      tts: TtsStreamKind.reply,
    );
    final two = _file(
      'reports/tts/t1/speech_t1_2.mp3',
      tts: TtsStreamKind.reply,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: first,
            siblings: [first, two],
            load: (file, _) => file.fileName == 'speech_t1_2.mp3'
                ? second.future
                : Future.value(file.fileName),
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    // 后续分段还在下载：标签必须露出「已加载 1」，这就是「只播了第一段」的现场。
    expect(find.text('第 1 / 2 段 · 已加载 1'), findsOneWidget);
    expect(
      MediaPlaybackTrace.reportLines().last,
      contains('起播 queue=2 appended=1 index=0 playlist=true'),
    );

    second.complete('speech_t1_2.mp3');
    await _pump(tester);
    expect(find.text('第 1 / 2 段'), findsOneWidget);
    expect(player.playlist, ['speech_t1_1.mp3', 'speech_t1_2.mp3']);
    expect(MediaPlaybackTrace.reportLines().last, contains('追加'));

    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
  });

  testWidgets('失败可重试，窄屏布局不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = _Player();
    var tries = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentMediaPreview(
            file: _file('clip.mp4'),
            load: (_, _) async {
              if (++tries == 1) throw StateError('offline');
              return '/local/clip.mp4';
            },
            createPlayer: () => player,
          ),
        ),
      ),
    );
    await _pump(tester);
    expect(find.byKey(const ValueKey('media-playback-error')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('media-retry')));
    await _pump(tester);
    expect(player.opened, ['/local/clip.mp4']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await _pump(tester);
  });
}
