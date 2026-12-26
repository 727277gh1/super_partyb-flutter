import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

class _Recorder implements VoiceRecorder {
  bool fail = false;
  bool active = false;
  int cancellations = 0;
  final started = Completer<void>();
  Completer<void>? startGate;
  @override
  Future<void> start() async {
    if (fail) throw StateError('permission');
    if (!started.isCompleted) started.complete();
    await startGate?.future;
    active = true;
  }

  @override
  Future<VoiceRecording> stop() async => VoiceRecording(
    bytes: Uint8List(1),
    filename: 'a.wav',
    contentType: 'audio/wav',
  );
  @override
  Future<void> cancel() async {
    active = false;
    cancellations++;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  test('只有明确标记的回复传递免手用途，完整释放后下一播放器仍是普通媒体', () async {
    final kinds = <bool>[];
    var releases = 0;
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async => fail('已装配用途回调'),
      suspendWakeForPlayback: (reply) async => kinds.add(reply),
      resumeWake: () async {
        releases++;
      },
    );
    final reply = Object();
    await coordinator.acquire(reply, () async {}, handsFreeReply: true);
    await coordinator.release(reply);
    await coordinator.release(reply);
    expect(releases, 1);
    final ordinary = Object();
    await coordinator.acquire(ordinary, () async {});
    expect(kinds, [true, false]);
    await coordinator.release(reply);
    expect(releases, 1);
    await coordinator.release(ordinary);
    expect(releases, 2);
    await coordinator.close();
  });

  test('普通媒体直接接替免手播报时重新申请独占租约', () async {
    final events = <String>[];
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async => fail('已装配用途回调'),
      suspendWakeForPlayback: (reply) async => events.add('suspend:$reply'),
      resumeWake: () async => events.add('resume'),
    );
    final reply = Object();
    await coordinator.acquire(
      reply,
      () async => events.add('pause:reply'),
      handsFreeReply: true,
    );
    final ordinary = Object();
    await coordinator.acquire(
      ordinary,
      () async {},
      start: () async => events.add('start:ordinary'),
    );
    expect(events, [
      'suspend:true',
      'pause:reply',
      'resume',
      'suspend:false',
      'start:ordinary',
    ]);
    await coordinator.release(reply);
    expect(events.last, 'start:ordinary', reason: '旧播放器不能归还新租约');
    await coordinator.release(ordinary);
    expect(events.last, 'resume');
    await coordinator.close();
  });

  test('播放器互斥，旧页面关闭不能释放新播放器的唤醒租约', () async {
    var suspended = 0;
    var resumed = 0;
    var paused = 0;
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async {
        suspended++;
      },
      resumeWake: () async {
        resumed++;
      },
    );
    final a = Object();
    final b = Object();
    await coordinator.acquire(a, () async {
      paused++;
    });
    await coordinator.acquire(b, () async {
      paused++;
    });
    expect(paused, 1);
    expect(suspended, 1);
    await coordinator.release(a);
    expect(resumed, 0);
    await coordinator.release(b);
    expect(resumed, 1);
    await coordinator.close();
  });

  test('启动失败先停止原生播放并释放唤醒租约，后续播放仍可用', () async {
    final events = <String>[];
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async => events.add('suspend'),
      resumeWake: () async => events.add('resume'),
    );
    await expectLater(
      coordinator.acquire(
        Object(),
        () async => events.add('pause'),
        start: () async {
          events.add('start');
          throw StateError('invalid media');
        },
      ),
      throwsStateError,
    );
    expect(events, ['suspend', 'start', 'pause', 'resume']);
    await coordinator.acquire(Object(), () async {});
    expect(events.last, 'suspend');
    await coordinator.close();
    expect(events.last, 'resume');
  });

  test('异步播放报错先暂停出声再恢复唤醒，迟到错误不释放新租约', () async {
    final events = <String>[];
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async => events.add('suspend'),
      resumeWake: () async => events.add('resume'),
    );
    final first = Object();
    final second = Object();
    await coordinator.acquire(first, () async => events.add('pause-first'));
    await coordinator.playbackFailed(first);
    expect(events, ['suspend', 'pause-first', 'resume']);
    await coordinator.acquire(second, () async => events.add('pause-second'));
    await coordinator.playbackFailed(first);
    expect(events.last, 'suspend', reason: '旧播放器错误不能恢复新播放器占用的麦克风');
    await coordinator.beginCapture();
    final count = events.length;
    await coordinator.playbackFailed(second);
    expect(events.length, count, reason: '手动录音期间不能因媒体迟到错误恢复唤醒');
    await coordinator.endCapture();
    expect(events.last, 'resume');
    await coordinator.close();
  });

  test('暂停排在启动之后，旧播放器停止不能释放新播放器租约', () async {
    var playing = false;
    var resumed = 0;
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async {},
      resumeWake: () async {
        resumed++;
      },
    );
    final a = Object();
    final b = Object();
    final entered = Completer<void>();
    final finish = Completer<void>();
    final start = coordinator.acquire(
      a,
      () async {
        playing = false;
      },
      start: () async {
        entered.complete();
        await finish.future;
        playing = true;
      },
    );
    await entered.future;
    final pause = coordinator.deactivate(a, () async {
      playing = false;
    });
    finish.complete();
    await Future.wait([start, pause]);
    expect(playing, isFalse);
    expect(resumed, 1);
    await coordinator.acquire(b, () async {});
    await coordinator.deactivate(a, () async {});
    expect(resumed, 1);
    await coordinator.close();
    expect(resumed, 2);
  });

  test('录音抢占失败不能漏计数或释放其他录音的占用', () async {
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async {},
      resumeWake: () async {},
    );
    var failPause = true;
    await coordinator.acquire(Object(), () async {
      if (failPause) throw StateError('pause failed');
    });
    final recorder = PlaybackAwareVoiceRecorder(_Recorder(), coordinator);
    await expectLater(recorder.start(), throwsStateError);
    failPause = false;
    await coordinator.beginCapture();
    await recorder.cancel();
    await expectLater(
      coordinator.acquire(Object(), () async {}),
      throwsStateError,
    );
    await coordinator.endCapture();
    await coordinator.acquire(Object(), () async {});
    await coordinator.close();
    await expectLater(recorder.start(), throwsStateError);
  });

  test('启动期间取消会等待原生启动结束，不遗留录音或播放占用', () async {
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async {},
      resumeWake: () async {},
    );
    final inner = _Recorder()..startGate = Completer<void>();
    final recorder = PlaybackAwareVoiceRecorder(inner, coordinator);
    final start = recorder.start();
    await inner.started.future;
    final cancel = recorder.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(inner.cancellations, 0);
    inner.startGate!.complete();
    await Future.wait([start, cancel]);
    expect(inner.active, isFalse);
    expect(inner.cancellations, 1);
    await coordinator.acquire(Object(), () async {});
    await recorder.dispose();
    await expectLater(recorder.start(), throwsStateError);
    await coordinator.close();
  });

  test('录音在排队的播放开始后暂停它，录音期间拒绝出声，失败释放租约', () async {
    var paused = 0;
    var resumed = 0;
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () async {},
      resumeWake: () async {
        resumed++;
      },
    );
    final starting = Completer<void>();
    final finishStarting = Completer<void>();
    final playback = coordinator.acquire(
      Object(),
      () async {
        paused++;
      },
      start: () async {
        starting.complete();
        await finishStarting.future;
      },
    );
    await starting.future;
    final recording = coordinator.beginCapture();
    finishStarting.complete();
    await playback;
    await recording;
    expect(paused, 1);
    expect(resumed, 0);
    await expectLater(
      coordinator.acquire(Object(), () async {}),
      throwsStateError,
    );
    await coordinator.endCapture();
    expect(resumed, 1);
    final inner = _Recorder()..fail = true;
    final recorder = PlaybackAwareVoiceRecorder(inner, coordinator);
    await expectLater(recorder.start(), throwsStateError);
    await coordinator.acquire(Object(), () async {});
    await coordinator.close();
    await expectLater(
      coordinator.acquire(Object(), () async {}),
      throwsStateError,
    );
  });
}
