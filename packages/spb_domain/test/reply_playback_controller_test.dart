import 'dart:async';

import 'package:spb_domain/spb_domain.dart';
import 'package:test/test.dart';

void main() {
  late ReplyPlaybackController playback;
  late int round;
  late int stops;
  late int monitoringStops;
  late int resumes;
  late int resuming;
  late bool active;
  late bool available;
  late int lease;
  late Future<void> Function() stop;
  late Future<bool> Function() resume;

  int begin({bool listening = true}) => playback.begin(
    stage: ReplyPlaybackStage.playing,
    resumeListening: listening,
    monitoring: true,
    leaseRevision: 3,
  );

  Future<ReplyPlaybackSettlement> settle(int captured) => playback.settle(
    round: captured,
    isCurrent: () => active,
    stopPlayback: () async {
      stops++;
      await stop();
    },
    onPlaybackStopped: () {},
    stopMonitoring: () async => monitoringStops++,
    canResume: (expected) => available && lease == expected,
    onResuming: () => resuming++,
    resume: () {
      resumes++;
      return resume();
    },
  );

  setUp(() {
    playback = ReplyPlaybackController();
    round = begin();
    stops = 0;
    monitoringStops = 0;
    resumes = 0;
    resuming = 0;
    active = true;
    available = true;
    lease = 3;
    stop = () async {};
    resume = () async => true;
  });

  test('播完先停播放再恢复听写，重复完成没有再次开麦权限', () async {
    final order = <String>[];
    stop = () async => order.add('stop');
    resume = () async {
      order.add('resume');
      return true;
    };
    expect(await settle(round), ReplyPlaybackSettlement.resumed);
    expect(order, ['stop', 'resume']);
    expect(playback.stage, ReplyPlaybackStage.idle);
    expect(await settle(round), ReplyPlaybackSettlement.discarded);
    expect(resumes, 1);
  });

  test('提交时已暂停听写，重播完成只停止口令监听', () async {
    round = begin(listening: false);
    expect(await settle(round), ReplyPlaybackSettlement.keptStopped);
    expect(monitoringStops, 1);
    expect(resuming, 0);
    expect(resumes, 0);
    expect(playback.stage, ReplyPlaybackStage.idle);
  });

  test('监听启动失败后撤销本轮监听意愿，收尾不能开麦', () async {
    playback.disableMonitoring();
    expect(playback.monitoring, isFalse);
    expect(playback.resumeListening, isFalse);
    expect(await settle(round), ReplyPlaybackSettlement.keptStopped);
    expect(resumes, 0);
  });

  test('同轮重复收尾在停止播放期间直接丢弃', () async {
    final held = Completer<void>();
    stop = () => held.future;
    final pending = settle(round);
    expect(await settle(round), ReplyPlaybackSettlement.discarded);
    expect(stops, 1);
    held.complete();
    expect(await pending, ReplyPlaybackSettlement.resumed);
    expect(resumes, 1);
  });

  for (final failure in [false, true]) {
    test('旧停止${failure ? '失败' : '成功'}不能阻塞或释放新轮次收尾锁', () async {
      final oldStop = Completer<void>();
      stop = () => oldStop.future;
      final old = settle(round);
      playback.invalidate();
      final currentRound = begin();
      final currentStop = Completer<void>();
      stop = () => currentStop.future;
      final current = settle(currentRound);
      expect(stops, 2, reason: '新轮次不受旧收尾锁阻塞');
      if (failure) {
        oldStop.completeError(StateError('old stop failed'));
      } else {
        oldStop.complete();
      }
      expect(await old, ReplyPlaybackSettlement.discarded);
      expect(await settle(currentRound), ReplyPlaybackSettlement.discarded);
      expect(stops, 2, reason: '旧 finally 不能释放新轮次的锁');
      currentStop.complete();
      expect(await current, ReplyPlaybackSettlement.resumed);
      expect(resumes, 1);
    });
  }

  for (final boundary in ['stop', 'resume']) {
    test('等待 $boundary 时撤回账号或前台资格，返回后不完成轮次', () async {
      final held = Completer<void>();
      if (boundary == 'stop') {
        stop = () => held.future;
      } else {
        resume = () async {
          await held.future;
          return true;
        };
      }
      final pending = settle(round);
      await Future<void>.delayed(Duration.zero);
      active = false;
      held.complete();
      expect(await pending, ReplyPlaybackSettlement.discarded);
      expect(playback.round, round);
      expect(playback.stage, ReplyPlaybackStage.playing);
      expect(resumes, boundary == 'stop' ? 0 : 1);
    });
  }

  test('等待停止口令监听时开启新轮次，旧结果不能结束新轮次', () async {
    round = begin(listening: false);
    final held = Completer<void>();
    final pending = playback.settle(
      round: round,
      isCurrent: () => true,
      stopPlayback: () async {},
      onPlaybackStopped: () {},
      stopMonitoring: () => held.future,
      canResume: (_) => true,
      onResuming: () => fail('不能恢复监听'),
      resume: () async => true,
    );
    await Future<void>.delayed(Duration.zero);
    final next = begin();
    held.complete();
    expect(await pending, ReplyPlaybackSettlement.discarded);
    expect(playback.round, next);
    expect(playback.stage, ReplyPlaybackStage.playing);
  });

  for (final changed in ['lease', 'availability']) {
    test('$changed 变化后不调用恢复设备', () async {
      if (changed == 'lease') {
        lease++;
      } else {
        available = false;
      }
      expect(await settle(round), ReplyPlaybackSettlement.deviceChanged);
      expect(resumes, 0);
      expect(resuming, 0);
    });
  }

  test('恢复失败明确返回失败，不宣称轮次结束', () async {
    resume = () async => false;
    expect(await settle(round), ReplyPlaybackSettlement.resumeFailed);
    expect(playback.round, round);
    expect(playback.stage, ReplyPlaybackStage.playing);
  });

  test('停止播放异常不恢复设备，撤销轮次后旧通知直接丢弃', () async {
    stop = () async => throw StateError('stop failed');
    expect(await settle(round), ReplyPlaybackSettlement.failed);
    expect(resumes, 0);
    playback.invalidate();
    expect(await settle(round), ReplyPlaybackSettlement.discarded);
    expect(playback.stage, ReplyPlaybackStage.idle);
    expect(playback.monitoring, isFalse);
    expect(playback.resumeListening, isFalse);
  });

  test('资格检查同步撤销轮次，即使返回 true 也不能启动设备动作', () async {
    final result = await playback.settle(
      round: round,
      isCurrent: () {
        playback.invalidate();
        return true;
      },
      stopPlayback: () async => fail('过期轮次不能停新播放'),
      onPlaybackStopped: () {},
      stopMonitoring: () async {},
      canResume: (_) => true,
      onResuming: () {},
      resume: () async => true,
    );
    expect(result, ReplyPlaybackSettlement.discarded);
  });
}
