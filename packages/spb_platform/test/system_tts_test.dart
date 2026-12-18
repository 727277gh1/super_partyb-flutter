import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

class _FakeLauncher implements TtsProcessLauncher {
  final launched = <TtsCommand>[];
  final ran = <TtsCommand>[];
  int kills = 0;
  bool failLaunch = false;

  @override
  Future<Future<void> Function()> launch(TtsCommand command) async {
    if (failLaunch) throw StateError('引擎缺失');
    launched.add(command);
    return () async {
      kills++;
    };
  }

  @override
  Future<void> runOnce(TtsCommand command) async {
    ran.add(command);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('桌面播报命令', () {
    test('三平台各自命中系统自带命令，Windows 正文走标准输入', () {
      final linux = ttsCommandFor(HostPlatform.linux, '已发送')!;
      expect(linux.exe, 'spd-say');
      expect(linux.args, ['--wait', '已发送']);
      expect(linux.stdin, isNull);

      final macos = ttsCommandFor(HostPlatform.macos, '回复已到达')!;
      expect(macos.exe, 'say');
      expect(macos.args, ['回复已到达']);

      final windows = ttsCommandFor(HostPlatform.windows, '没听清')!;
      expect(windows.exe, 'powershell');
      expect(windows.stdin, '没听清');
      expect(
        windows.args.join(' '),
        isNot(contains('没听清')),
        reason: '正文不能拼进 -Command：PowerShell 会把它当代码执行',
      );

      expect(ttsCommandFor(HostPlatform.other, '已发送'), isNull);
    });

    test('只有 Linux 需要额外的停止命令', () {
      expect(ttsStopCommandFor(HostPlatform.linux)!.args, ['-S']);
      expect(ttsStopCommandFor(HostPlatform.macos), isNull);
      expect(ttsStopCommandFor(HostPlatform.windows), isNull);
    });
  });

  group('ProcessSystemTts', () {
    test('新一句顶掉上一句并停掉旧进程', () async {
      final launcher = _FakeLauncher();
      final tts = ProcessSystemTts(
        platform: HostPlatform.macos,
        launcher: launcher,
      );
      await tts.speak('已发送，正在等待回复');
      expect(launcher.launched.single.args, ['已发送，正在等待回复']);
      await tts.speak('回复已到达');
      expect(launcher.kills, 1, reason: '新一句必须先停旧一句，不排队');
      expect(launcher.launched.last.args, ['回复已到达']);
    });

    test('stop 结束当前进程，Linux 额外发 spd-say -S', () async {
      final launcher = _FakeLauncher();
      final tts = ProcessSystemTts(
        platform: HostPlatform.linux,
        launcher: launcher,
      );
      await tts.speak('已发送，正在等待回复');
      expect(launcher.ran, isEmpty, reason: '起播前没有在播的语音，不发停止命令');
      await tts.stop();
      expect(launcher.kills, 1);
      expect(launcher.ran.single.exe, 'spd-say');
      expect(launcher.ran.single.args, ['-S']);
      await tts.stop();
      expect(launcher.kills, 1, reason: '重复 stop 不应重复 kill');
      expect(launcher.ran, hasLength(1), reason: '没有在播的语音就不再发停止命令');
    });

    test('引擎缺失只放弃播报，不向页面抛异常', () async {
      final launcher = _FakeLauncher()..failLaunch = true;
      final tts = ProcessSystemTts(
        platform: HostPlatform.linux,
        launcher: launcher,
      );
      await tts.speak('已发送，正在等待回复');
      expect(launcher.launched, isEmpty);
    });

    test('空白文案不发命令', () async {
      final launcher = _FakeLauncher();
      final tts = ProcessSystemTts(
        platform: HostPlatform.macos,
        launcher: launcher,
      );
      await tts.speak('   ');
      expect(launcher.launched, isEmpty);
    });
  });

  group('ChannelSystemTts', () {
    const channel = MethodChannel('com.atjog.spb/system_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('speak 传固定文案，stop 走同一条通道', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      const tts = ChannelSystemTts();
      await tts.speak(' 没听清，请再说一次 ');
      await tts.stop();
      expect(calls.map((c) => c.method), ['speak', 'stop']);
      expect(calls.first.arguments, {'text': '没听清，请再说一次'});
    });

    test('通道不存在（桌面/测试环境）时静默降级', () async {
      const tts = ChannelSystemTts();
      await tts.speak('已发送，正在等待回复');
      await tts.stop();
    });

    test('平台报错不向页面抛出', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'tts_unavailable');
      });
      const tts = ChannelSystemTts();
      await tts.speak('已发送，正在等待回复');
      await tts.stop();
    });
  });

  test('NoopSystemTts 什么都不做', () async {
    const tts = NoopSystemTts();
    await tts.speak('已发送，正在等待回复');
    await tts.stop();
  });
}
