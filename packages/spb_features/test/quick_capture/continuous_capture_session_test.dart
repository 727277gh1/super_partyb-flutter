import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/src/quick_capture/continuous_capture_session.dart';
import 'package:spb_platform/spb_platform.dart';

class _Device extends Fake implements VoiceActivationController {
  @override
  bool continuousMode = false;
  @override
  bool continuousIdle = false;
  @override
  VoiceActivationPhase phase = VoiceActivationPhase.off;
  @override
  String? transcript;
  @override
  String? error;

  @override
  Future<void> stop() => stopContinuous();

  int starts = 0;
  int stops = 0;
  Completer<void>? opening;

  @override
  Future<void> startContinuousListening({
    bool Function(LocalVoiceCommand)? onLocalCommand,
  }) async {
    starts++;
    final pending = opening;
    if (pending != null) await pending.future;
    continuousMode = true;
    phase = VoiceActivationPhase.listening;
  }

  @override
  Future<void> stopContinuous() async {
    stops++;
    continuousMode = false;
    phase = VoiceActivationPhase.off;
  }
}

void main() {
  late _Device voice;
  late ContinuousCaptureSession capture;
  late List<String> warnings;
  late bool active;
  setUp(() {
    voice = _Device();
    warnings = [];
    active = true;
    capture = ContinuousCaptureSession(
      initialText: '原稿',
      isActive: (device) => active && identical(voice, device),
      onChanged: () {},
      onWarning: warnings.add,
    );
  });

  Future<void> start({Future<void> Function()? stopPlayback}) => capture.start(
    voice,
    stopPlayback: stopPlayback,
    onPlaybackFailure: () => warnings.add('停播失败'),
  );

  test('开麦期间宿主失去输入资格，迟到成功立即关麦', () async {
    final opening = voice.opening = Completer<void>();
    final current = start();
    active = false;
    opening.complete();
    await current;
    expect(voice.stops, 1);
    expect(voice.continuousMode, isFalse);
    expect(capture.active, isFalse);
    expect(capture.starting, isFalse);
    expect(warnings, isEmpty);
  });

  test('不能确认播放器停止时不开麦，允许手动重试', () async {
    await start(stopPlayback: () async => throw StateError('播放器忙'));
    expect(warnings, ['停播失败']);
    expect(voice.starts, 0);
    expect(capture.active, isFalse);
    await start();
    expect(voice.starts, 1);
  });

  test('旧开麦迟到失败不能清掉新一轮的启动状态', () async {
    final first = voice.opening = Completer<void>();
    final old = start();
    final oldId = capture.sessionId;
    await capture.stop(voice, handsFree: false);
    expect(capture.listeningPaused, isTrue);
    final next = voice.opening = Completer<void>();
    final current = start();
    first.completeError(StateError('过期'));
    await old;
    expect(warnings, isEmpty);
    expect(capture.starting, isTrue);
    expect(capture.sessionId, isNot(oldId));
    expect(capture.listeningPaused, isFalse);
    next.complete();
    await current;
    expect(capture.starting, isFalse);
    expect(capture.draft.canListen, isTrue);
  });

  for (final failed in [false, true]) {
    test('停止后旧播放器返回不能开麦或干扰新一轮，失败=$failed', () async {
      final playback = Completer<void>();
      final old = start(stopPlayback: () => playback.future);
      await capture.stop(voice, handsFree: false);
      await start();
      if (failed) {
        playback.completeError(StateError('过期'));
      } else {
        playback.complete();
      }
      await old;
      expect(warnings, isEmpty);
      expect(voice.starts, 1);
      expect(voice.stops, 1);
      expect(capture.active, isTrue);
    });
  }

  test('开麦之前暂停会撤销启动，继续后保留草稿和会话', () async {
    final playback = Completer<void>();
    final old = start(stopPlayback: () => playback.future);
    final id = capture.sessionId;
    await capture.togglePause(voice);
    playback.complete();
    await old;
    expect(voice.starts, 0);
    expect(voice.stops, 1);
    expect(capture.draft.phase, ContinuousVoicePhase.paused);
    expect(capture.listeningPaused, isTrue);
    await capture.togglePause(voice);
    expect(voice.starts, 1);
    expect(capture.sessionId, id);
    expect(capture.draft.text, '原稿');
    expect(capture.draft.canListen, isTrue);
  });
}
