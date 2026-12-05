import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

class _Recorder implements VoiceRecorder {
  bool fail = false;
  @override
  Future<void> start() async {
    if (fail) throw StateError('permission');
  }

  @override
  Future<VoiceRecording> stop() async => VoiceRecording(
    bytes: Uint8List(1),
    filename: 'a.wav',
    contentType: 'audio/wav',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

void main() {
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
