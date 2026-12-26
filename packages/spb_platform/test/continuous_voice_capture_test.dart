import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

/// 连续听写的采集端用例。
///
/// 守的是四条：
/// 1. 同一会话内多句只开一次采集流（每句结束不关麦）；
/// 2. 会话空闲预算只累计采集态时间，转写耗时不算；
/// 3. 转写期间丢弃的音频不能成为下一句的 pre-roll；
/// 4. 麦克风租约丢失后结束会话，不自动续录；旧的一次性命令端点保持不变。
class _FakeSource implements PcmAudioSource, PcmAudioEventSource {
  final _events = StreamController<PcmAudioSourceEvent>.broadcast();
  StreamController<Uint8List>? stream;
  int starts = 0;
  int stops = 0;
  bool failStart = false;
  Completer<void>? stopBarrier;

  @override
  Stream<PcmAudioSourceEvent> get events => _events.stream;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    if (failStart) throw StateError('device unavailable');
    stream = StreamController<Uint8List>(sync: true);
    return stream!.stream;
  }

  @override
  Future<void> stop() async {
    stops++;
    await stopBarrier?.future;
    final current = stream;
    stream = null;
    if (current != null && !current.isClosed) await current.close();
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _events.close();
  }

  void feed(Uint8List frame) => stream!.add(frame);
}

Uint8List _speechFrame(int seed) {
  return _encode(
    List.generate(320, (i) {
      final t = (i + seed * 320) / 16000;
      return 0.2 * math.sin(2 * math.pi * 440 * t) +
          0.08 * math.sin(2 * math.pi * 880 * t);
    }),
  );
}

Uint8List _encode(List<double> samples) {
  final bytes = Uint8List(samples.length * 2);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < samples.length; i++) {
    view.setInt16(i * 2, (samples[i] * 32767).round(), Endian.little);
  }
  return bytes;
}

Uint8List _silence() => Uint8List(640);

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  late _FakeSource source;
  late VoiceActivationController controller;
  late List<VoiceRecording> uploads;
  late List<String> transcripts;
  late DateTime now;
  Future<LocalVoiceCommand?> Function(Uint8List)? probe;

  setUp(() {
    probe = null;
    source = _FakeSource();
    uploads = [];
    transcripts = ['第一句', '第二句', '第三句'];
    now = DateTime(2026, 1, 1, 12);
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      recognizeLocalCommand: (pcm) async => probe?.call(pcm),
      transcribe: (recording) async {
        uploads.add(recording);
        return transcripts.isEmpty ? '' : transcripts.removeAt(0);
      },
      onWake: () async {},
      now: () => now,
      continuousConfig: const ContinuousCaptureConfig(
        silenceFrames: 15,
        idleTimeout: Duration(seconds: 30),
        preRollFrames: 10,
      ),
    );
  });

  tearDown(() async {
    controller.dispose();
    await _flush();
  });

  for (final fullStop in [false, true]) {
    for (final closing in [false, true]) {
      test(
        '连续听写在${closing ? '释放旧流' : '初始化'}时停止，迟到结果不开麦（全停=$fullStop）',
        () async {
          final barrier = Completer<void>();
          if (closing) source.stopBarrier = barrier;
          final starting = controller.startContinuousListening();
          if (closing) {
            await _flush();
            expect(source.stops, 1);
          }
          final stopping = fullStop
              ? controller.stop()
              : controller.stopContinuous();
          barrier.complete();
          await Future.wait([starting, stopping]);
          expect(source.starts, 0);
          expect(controller.continuousMode, isFalse);
          await controller.startContinuousListening();
          expect(source.starts, 1);
          expect(controller.continuousMode, isTrue);
        },
      );
    }
  }

  /// 以 20 ms 帧推进假时钟后再投喂，使空闲预算可确定性地累计。
  void feed(List<Uint8List> frames) {
    for (final frame in frames) {
      now = now.add(const Duration(milliseconds: 20));
      source.feed(frame);
    }
  }

  List<Uint8List> speech(int frames) =>
      List.generate(frames, (i) => _speechFrame(i));

  Future<void> completeUtterance() async {
    feed(speech(20));
    expect(controller.phase, VoiceActivationPhase.recording);
    feed(List.generate(15, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.review);
  }

  for (final scenario in ['命中', '未命中', '场景不适用', '模型错误', '超时', '中途停止', '普通听写']) {
    test('本地判断与同段录音回退：$scenario', () async {
      final delayed = Completer<LocalVoiceCommand?>();
      Uint8List? localPcm;
      var actions = 0;
      probe = (pcm) async {
        localPcm = pcm;
        return switch (scenario) {
          '模型错误' => throw StateError('model unavailable'),
          '未命中' => null,
          '超时' || '中途停止' => delayed.future,
          _ => LocalVoiceCommand.replay,
        };
      };
      await controller.startContinuousListening(
        onLocalCommand: scenario == '普通听写'
            ? null
            : (cmd) {
                expect(cmd, LocalVoiceCommand.replay);
                if (scenario == '场景不适用') return false;
                actions++;
                return true;
              },
      );
      feed(speech(20));
      feed(List.generate(15, (_) => _silence()));
      await _flush();
      if (scenario == '中途停止') {
        await controller.stopContinuous();
        delayed.complete(LocalVoiceCommand.replay);
      } else if (scenario == '超时') {
        await Future<void>.delayed(const Duration(milliseconds: 1600));
        delayed.complete(LocalVoiceCommand.replay);
      }
      await _flush();
      expect(actions, scenario == '命中' ? 1 : 0);
      if (scenario == '命中' || scenario == '中途停止') {
        expect(uploads, isEmpty);
        expect(controller.transcript, isNull);
        expect(
          controller.phase,
          scenario == '命中'
              ? VoiceActivationPhase.listening
              : VoiceActivationPhase.off,
        );
      } else {
        expect(uploads, hasLength(1));
        expect(controller.transcript, '第一句');
        if (scenario == '普通听写') {
          expect(localPcm, isNull);
        } else {
          expect(uploads.single.bytes.sublist(44), orderedEquals(localPcm!));
        }
      }
    });
  }

  test('空转写按没听清消费，同一采集流继续接收下一句', () async {
    transcripts = ['', '听清了'];
    await controller.startContinuousListening();
    await completeUtterance();
    expect(controller.transcript, '');
    expect(controller.error, '没有听清这一句，请重说');
    expect(controller.canRetry, isFalse);
    controller.acknowledgeTranscript(controller.transcriptRevision);
    expect(controller.phase, VoiceActivationPhase.listening);
    await completeUtterance();
    expect(controller.transcript, '听清了');
    expect(source.starts, 1);
  });

  test('上传前裁剪 pre-roll 首部静音，保留 200ms 起声上下文', () async {
    controller.dispose();
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (recording) async {
        uploads.add(recording);
        return '一句话';
      },
      onWake: () async {},
      now: () => now,
      continuousConfig: const ContinuousCaptureConfig(
        preRollFrames: 40,
        silenceFrames: 15,
      ),
    );
    await controller.startContinuousListening();
    feed(List.generate(50, (_) => _silence()));
    await completeUtterance();
    // 200ms 头部 + 400ms 语音 + 200ms 尾部，且 WAV data 长度随之重写。
    expect(uploads.single.bytes.length, 44 + 40 * 640);
    expect(
      ByteData.sublistView(uploads.single.bytes).getUint32(40, Endian.little),
      40 * 640,
    );
  });

  for (final totalFrames in [155, 156]) {
    test('整段录音裁掉尾部静音后按长度选择本地口令或完整转写', () async {
      var probes = 0;
      var actions = 0;
      probe = (_) async {
        probes++;
        return LocalVoiceCommand.send;
      };
      await controller.startContinuousListening(
        onLocalCommand: (_) {
          actions++;
          return true;
        },
      );
      const tailFrames = 15;
      final frames = [
        ...speech(totalFrames - tailFrames),
        ...List.generate(tailFrames, (_) => _silence()),
      ];
      feed(frames);
      await _flush();
      if (totalFrames == 155) {
        expect(probes, 1);
        expect(actions, 1);
        expect(uploads, isEmpty);
      } else {
        expect(probes, 0);
        expect(actions, 0);
        expect(
          uploads.single.bytes.sublist(44),
          orderedEquals(frames.take(totalFrames - 5).expand((frame) => frame)),
        );
      }
    });
  }

  test('短句有声帧不足 10 帧也会静音收句，且只保留 200ms 尾部上下文', () async {
    await controller.startContinuousListening();
    final utterance = speech(10);
    feed(utterance);
    expect(controller.phase, VoiceActivationPhase.recording);

    // 首 5 帧在起句检测期间进入 pre-roll，第 6～10 帧在 recording 阶段；
    // recording 阶段只有 5 帧，仍不足旧的 10 帧收句门槛，但不能等到硬上限才结束。
    feed(List.generate(15, (_) => _silence()));
    await _flush();

    expect(controller.phase, VoiceActivationPhase.review);
    expect(uploads, hasLength(1));
    expect(
      uploads.single.bytes.sublist(44),
      orderedEquals([
        ...utterance.expand((frame) => frame),
        ...List.generate(10 * 640, (_) => 0),
      ]),
    );
  });

  test('连续录音以有声周期判停：持续宽带噪声不能续命', () async {
    await controller.startContinuousListening();
    feed(speech(20));
    expect(controller.phase, VoiceActivationPhase.recording);

    // 噪声 RMS 明显高于静态能量门槛；若只看 RMS，每帧都会重置静音计数。
    final random = math.Random(4281);
    feed(
      List.generate(
        15,
        (_) => _encode(
          List.generate(320, (_) => (random.nextDouble() - 0.5) * 0.5),
        ),
      ),
    );
    await _flush();

    expect(controller.phase, VoiceActivationPhase.review);
    expect(uploads, hasLength(1));
    expect(controller.transcript, '第一句');
    // 上传前裁掉末尾非语音帧，只保留 200 ms 上下文。
    expect((uploads.single.bytes.length - 44) ~/ 640, 30);
  });

  test('连续听写忽略宽带噪声和间歇敲击，同一设备随后仍能收句', () async {
    await controller.startContinuousListening();
    final random = math.Random(2026);
    feed(
      List.generate(
        80,
        (_) => _encode(
          List.generate(320, (_) => (random.nextDouble() - 0.5) * 0.25),
        ),
      ),
    );
    for (var tap = 0; tap < 10; tap++) {
      feed(speech(2));
      feed(List.generate(4, (_) => _silence()));
    }
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(uploads, isEmpty);
    await completeUtterance();
    expect(uploads, hasLength(1));
  });

  test('播报监听与播放共享采集：只听离线口令、不转写，结束后原流续听', () async {
    var commands = 0;
    var ignored = 0;
    probe = (_) async {
      commands++;
      return LocalVoiceCommand.send;
    };
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () => controller.pauseForManualRecording(),
      suspendWakeForPlayback: (reply) =>
          controller.pauseForManualRecording(forHandsFreeReply: reply),
      resumeWake: controller.resumeAfterManualRecording,
    );
    await controller.startContinuousListening();
    await controller.suspendForReply();
    // 全程监听（§11.30）：播报期麦克风不关，但只跑口令；`send` 在本相位
    // 不被页面接受，因此走「没命中」分支。
    await controller.monitorDuringReply(
      onLocalCommand: (_) => false,
      onIgnoredUtterance: () => ignored++,
    );
    final stream = source.stream;
    final starts = source.starts;
    final owner = Object();
    for (var part = 0; part < 2; part++) {
      await coordinator.acquire(owner, () async {}, handsFreeReply: true);
      expect(controller.monitoringReply, isTrue);
      expect(source.stream, same(stream));
      feed(speech(30));
      expect(controller.diagnosticSnapshot().speech, isTrue);
      feed(List.generate(60, (_) => _silence()));
      await _flush();
      expect(controller.phase, VoiceActivationPhase.listening);
      expect(controller.transcript, isNull);
      expect(uploads, isEmpty, reason: '外放回采不能进 ASR');
      expect(commands, part + 1, reason: '播报期只跑本地口令');
      expect(ignored, part + 1, reason: '未被消费的口令要交回页面提示');
      expect(
        await controller.resumeAfterReply(),
        isFalse,
        reason: '播放租约尚未释放，不进入正式听写',
      );
      await coordinator.release(owner);
      await controller.monitorDuringReply();
      expect(source.starts, starts, reason: '相邻分段不重开采集设备');
    }
    expect(await controller.resumeAfterReply(), isTrue);
    expect(controller.monitoringReply, isFalse);
    expect(source.stream, same(stream));
    expect(source.starts, starts);
    expect(controller.transcript, isNull);
    await completeUtterance();
    expect(uploads, hasLength(1));
    expect(controller.transcript, '第一句');
    await coordinator.close();
  });

  for (final ending in ['停止', '普通媒体', '设备中断', '音频流错误', '音频流结束']) {
    test('播报监听遇到$ending 释放设备且撤销续听资格', () async {
      await controller.startContinuousListening();
      await controller.suspendForReply();
      await controller.monitorDuringReply();
      final revision = controller.leaseLossRevision;
      if (ending == '普通媒体') {
        await controller.pauseForManualRecording();
        await controller.resumeAfterManualRecording();
      } else if (ending == '设备中断' || ending == '音频流错误' || ending == '音频流结束') {
        if (ending == '设备中断') {
          source._events.add(PcmAudioSourceEvent.interrupted);
        } else if (ending == '音频流错误') {
          source.stream!.addError(StateError('stream failed'));
        } else {
          unawaited(source.stream!.close());
        }
        await _flush();
        await _flush();
      } else {
        await controller.stopReplyMonitoring();
      }
      expect(controller.monitoringReply, isFalse);
      expect(source.stream, isNull);
      expect(controller.canResumeAfterReply, isFalse);
      expect(await controller.resumeAfterReply(), isFalse);
      if (ending != '停止') {
        expect(controller.leaseLossRevision, greaterThan(revision));
      }
      expect(uploads, isEmpty);
    });
  }

  test('播报监听开麦失败不保留监听或续听资格', () async {
    await controller.startContinuousListening();
    await controller.suspendForReply();
    source.failStart = true;
    await expectLater(controller.monitorDuringReply(), throwsStateError);
    expect(controller.monitoringReply, isFalse);
    expect(controller.canResumeAfterReply, isFalse);
    expect(controller.phase, VoiceActivationPhase.error);
  });

  test('免手回复先关麦再获媒体租约，最终释放后仅显式许可续听一次', () async {
    final coordinator = MediaPlaybackCoordinator(
      suspendWake: () => controller.pauseForManualRecording(),
      suspendWakeForPlayback: (reply) =>
          controller.pauseForManualRecording(forHandsFreeReply: reply),
      resumeWake: () => controller.resumeAfterManualRecording(),
    );
    await controller.startContinuousListening();
    final revision = controller.leaseLossRevision;
    await controller.suspendForReply();
    expect(source.stream, isNull);
    final owner = Object();
    for (var part = 0; part < 2; part++) {
      await coordinator.acquire(
        owner,
        () async {},
        handsFreeReply: true,
        start: () async {
          expect(source.stream, isNull);
          expect(controller.phase, isNot(VoiceActivationPhase.listening));
        },
      );
      expect(
        await controller.resumeAfterReply(),
        isFalse,
        reason: '媒体尚未释放不能开麦',
      );
      await coordinator.release(owner);
      expect(source.starts, 1, reason: '释放单段租约不自动续录');
    }
    expect(controller.leaseLossRevision, revision);
    expect(await controller.resumeAfterReply(), isTrue);
    expect(source.starts, 2);
    expect(await controller.resumeAfterReply(), isFalse, reason: '重复完成不能再次开流');
    expect(source.starts, 2);
    await coordinator.close();
  });

  for (final external in ['普通媒体', '手动录音', '停止']) {
    test('回复等待期间$external 撤销恢复许可，归还设备也不自动开麦', () async {
      await controller.startContinuousListening();
      await controller.suspendForReply();
      if (external == '停止') {
        await controller.stop();
      } else {
        await controller.pauseForManualRecording();
        await controller.resumeAfterManualRecording();
      }
      expect(controller.canResumeAfterReply, isFalse);
      expect(await controller.resumeAfterReply(), isFalse);
      expect(source.starts, 1);
    });
  }

  test('暂停恢复开麦失败有明确原因，不假装仍采集；显式重开可恢复', () async {
    await controller.startContinuousListening();
    await controller.pauseContinuous();
    expect(controller.phase, VoiceActivationPhase.paused);
    expect(source.stream, isNull);
    final starts = source.starts;
    source.failStart = true;
    await controller.resumeContinuous();
    expect(controller.phase, VoiceActivationPhase.error);
    expect(controller.continuousMode, isFalse);
    expect(controller.error, contains('麦克风'));
    expect(source.starts, starts + 1);
    await _flush();
    expect(source.starts, starts + 1, reason: '失败不自动重试设备');
    source.failStart = false;
    await controller.startContinuousListening();
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.continuousMode, isTrue);
    await controller.pauseContinuous();
    await controller.resumeContinuous();
    expect(controller.phase, VoiceActivationPhase.listening);
  });

  test('唤醒录音尚未收句时开启连续模式：并入本句，不关麦重开', () async {
    await controller.startVoiceCommand();
    expect(controller.phase, VoiceActivationPhase.recording);
    final startsBeforeSpeech = source.starts;
    final stopsBefore = source.stops;

    feed(speech(20));

    await controller.startContinuousListening();
    expect(controller.continuousMode, isTrue);
    expect(controller.phase, VoiceActivationPhase.recording);
    expect(source.starts, startsBeforeSpeech, reason: '不能关麦重开，否则丢掉唤醒后已说的话');
    expect(source.stops, stopsBefore, reason: '并入已有录音，不得关掉采集流');

    feed(List.generate(15, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.review);
    expect(uploads, hasLength(1));

    controller.acknowledgeTranscript(controller.transcriptRevision);
    await _flush();
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.continuousMode, isTrue);
  });

  test('唤醒录音已收句待处理时开启连续模式：并入结果，不重开采集流', () async {
    await controller.startVoiceCommand();
    final startsBefore = source.starts;
    final stopsBefore = source.stops;

    feed(speech(20));
    feed(List.generate(60, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.review);

    await controller.startContinuousListening();
    expect(controller.continuousMode, isTrue);
    expect(controller.phase, VoiceActivationPhase.review);
    expect(source.starts, startsBefore);
    expect(source.stops, stopsBefore);

    controller.acknowledgeTranscript(controller.transcriptRevision);
    await _flush();
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.continuousMode, isTrue);
  });

  test('同一会话两句话只开一次采集流，顺序回填且需消费后才继续', () async {
    await controller.startContinuousListening();
    expect(source.starts, 1);
    expect(controller.phase, VoiceActivationPhase.listening);

    await completeUtterance();
    expect(uploads, hasLength(1));
    expect(controller.transcript, '第一句');
    expect(controller.lastCaptureQuality?.durationMs, greaterThan(0));
    // 未消费前不得继续录：否则下一句会覆盖尚未显示的草稿。
    expect(controller.transcriptRevision, 1);

    controller.acknowledgeTranscript(controller.transcriptRevision);
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.transcript, isNull);
    expect(source.starts, 1, reason: '继续听不得重开采集流');

    await completeUtterance();
    expect(uploads, hasLength(2));
    expect(source.starts, 1);
    controller.acknowledgeTranscript(controller.transcriptRevision);
    expect(controller.phase, VoiceActivationPhase.listening);
  });

  test('30 秒空闲只累计采集时间：转写期间不计时，空闲后暂停且不关会话', () async {
    await controller.startContinuousListening();

    // 28 秒静音：还没到预算。
    feed(List.generate(1400, (_) => _silence()));
    expect(controller.phase, VoiceActivationPhase.listening);

    // 进入转写并停留 60 秒的帧量：处理时间不计入空闲。
    feed(speech(20));
    expect(controller.phase, VoiceActivationPhase.recording);
    feed(List.generate(15, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.review);
    for (var i = 0; i < 3000; i++) {
      now = now.add(const Duration(milliseconds: 20));
      source.feed(_silence());
    }
    expect(controller.phase, VoiceActivationPhase.review);
    expect(controller.continuousIdle, isFalse);

    controller.acknowledgeTranscript(controller.transcriptRevision);
    // 回到监听后空闲预算从那一刻重新计：再静音 5 秒仍应继续听。
    feed(List.generate(250, (_) => _silence()));
    expect(controller.phase, VoiceActivationPhase.listening);

    // 超过 30 秒：暂停采集并提示，但会话与设备状态可恢复。
    feed(List.generate(1530, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.paused);
    expect(controller.continuousIdle, isTrue);
    expect(controller.error, contains('长时间没有说话'));
    expect(controller.continuousMode, isTrue, reason: '暂停不等于结束会话');

    await controller.resumeContinuous();
    await _flush();
    expect(controller.phase, VoiceActivationPhase.listening);
    expect(controller.continuousIdle, isFalse);
    expect(source.starts, 2, reason: '恢复会重新开流');
  });

  test('转写期间投喂的音频不会成为下一句 pre-roll', () async {
    await controller.startContinuousListening();
    await completeUtterance();
    final firstBytes = uploads.single.bytes.length;
    expect(firstBytes, greaterThan(44));

    // 仍在 review：插件可能积压的音频必须被丢弃。
    for (var i = 0; i < 100; i++) {
      now = now.add(const Duration(milliseconds: 20));
      source.feed(_speechFrame(i));
    }
    controller.acknowledgeTranscript(controller.transcriptRevision);
    expect(controller.phase, VoiceActivationPhase.listening);

    // 第二句只说了 10 帧有声；若 100 帧被残留，WAV 会显著变长。
    await completeUtterance();
    expect(uploads, hasLength(2));
    final secondFrames = (uploads[1].bytes.length - 44) ~/ 640;
    expect(
      secondFrames,
      lessThanOrEqualTo(45),
      reason: '第二句最多 5 帧 pre-roll + 20 帧有声 + 15 帧静音',
    );
  });

  test('麦克风租约丢失：结束连续会话，不自动续录', () async {
    await controller.startContinuousListening();
    expect(controller.continuousMode, isTrue);

    source._events.add(PcmAudioSourceEvent.interrupted);
    await _flush();

    expect(controller.phase, VoiceActivationPhase.error);
    expect(controller.continuousMode, isFalse);
    expect(controller.leaseLossRevision, 1);
    expect(controller.leaseLossReason, contains('麦克风被系统'));

    final starts = source.starts;
    await controller.resumeContinuous();
    await _flush();
    expect(source.starts, starts, reason: '租约丢失后不允许自动恢复采集');
    expect(controller.phase, VoiceActivationPhase.error);
  });

  test('手动录音占用麦克风也按租约丢失结束会话', () async {
    await controller.startContinuousListening();
    await controller.pauseForManualRecording();
    expect(controller.continuousMode, isFalse);
    expect(controller.leaseLossReason, contains('录音或媒体播放占用'));
    expect(controller.phase, VoiceActivationPhase.paused);
    await controller.resumeAfterManualRecording();
    expect(controller.phase, VoiceActivationPhase.off);
    expect(source.starts, 1, reason: '连续会话结束后不再自动开麦');
  });

  test('连续听写短句也会收句并直接交给转写', () async {
    await controller.startContinuousListening();
    feed(speech(5));
    expect(controller.phase, VoiceActivationPhase.recording);
    expect(controller.status, isNot(contains('唤醒')));
    feed(List.generate(15, (_) => _silence()));
    await _flush();

    expect(controller.phase, VoiceActivationPhase.review);
    expect(uploads, hasLength(1));
    expect(controller.transcript, '第一句');
    controller.acknowledgeTranscript(controller.transcriptRevision);
    expect(controller.phase, VoiceActivationPhase.listening);
    await completeUtterance();
    expect(source.starts, 1);
  });

  test('一次性命令端点保持不变：8 秒无语音结束，60 秒硬上限', () async {
    await controller.startVoiceCommand();
    expect(controller.continuousMode, isFalse);
    feed(List.generate(399, (_) => _silence()));
    expect(controller.phase, VoiceActivationPhase.recording);
    feed(List.generate(2, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.off);
    expect(controller.error, contains('未听到完整指令'));
    expect(source.stops, greaterThan(0), reason: '一次性命令结束应释放设备');
  });

  test('停止/后台/租约丢失都取消在途转写，迟到结果不回填', () async {
    controller.dispose();
    await _flush();
    source = _FakeSource();
    final signals = <CancelSignal>[];
    var pending = Completer<String>();
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      transcribeCancellable: (recording, signal) {
        signals.add(signal);
        return pending.future;
      },
      onWake: () async {},
      now: () => now,
      continuousConfig: const ContinuousCaptureConfig(
        silenceFrames: 15,
        idleTimeout: Duration(seconds: 30),
        preRollFrames: 10,
      ),
    );
    await controller.initialize();
    await controller.startContinuousListening();
    feed(speech(20));
    feed(List.generate(15, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.transcribing);
    expect(signals, hasLength(1));

    // 用户停止连续听写：请求被取消，麦克风释放。
    await controller.stopContinuous();
    expect(signals.single.isCancelled, isTrue, reason: '停止必须中止在途请求');
    expect(controller.continuousMode, isFalse);
    expect(controller.phase, VoiceActivationPhase.off);
    pending.complete('迟到的转写');
    await _flush();
    expect(controller.transcript, isNull);
    expect(controller.phase, VoiceActivationPhase.off);

    // 切后台同样结束采集并取消。
    pending = Completer<String>();
    await controller.startContinuousListening();
    feed(speech(20));
    feed(List.generate(15, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.transcribing);
    await controller.setForeground(false);
    expect(signals.last.isCancelled, isTrue);
    expect(controller.continuousMode, isFalse);
    pending.complete('迟到的转写');
    await _flush();
    expect(controller.transcript, isNull);
  });

  test('租约丢失（手动录音）取消在途转写并结束连续会话', () async {
    controller.dispose();
    await _flush();
    source = _FakeSource();
    final signals = <CancelSignal>[];
    final pending = Completer<String>();
    controller = VoiceActivationController(
      source: source,
      loadTemplates: () async => null,
      saveTemplates: (_) async {},
      transcribe: (_) async => '',
      transcribeCancellable: (recording, signal) {
        signals.add(signal);
        return pending.future;
      },
      onWake: () async {},
      now: () => now,
      continuousConfig: const ContinuousCaptureConfig(
        silenceFrames: 15,
        idleTimeout: Duration(seconds: 30),
        preRollFrames: 10,
      ),
    );
    await controller.initialize();
    await controller.startContinuousListening();
    feed(speech(20));
    feed(List.generate(15, (_) => _silence()));
    await _flush();
    expect(controller.phase, VoiceActivationPhase.transcribing);

    await controller.pauseForManualRecording();
    expect(signals.single.isCancelled, isTrue);
    expect(controller.continuousMode, isFalse);
    expect(controller.leaseLossReason, contains('麦克风'));
    pending.complete('迟到的转写');
    await _flush();
    expect(controller.transcript, isNull, reason: '迟到的旧结果不得变成草稿');
  });
}
