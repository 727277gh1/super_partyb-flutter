import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:spb_core/spb_core.dart';

import 'system_open.dart';

/// 状态提示语音播报（系统 TTS）。
///
/// ## 它负责什么、不负责什么
///
/// 只播报**固定短句**状态提示（已发送 / 回复到达 / 没听清请再说一次），
/// 不朗读回复正文、用户草稿或任何服务端/模型文本：
///
/// - 回复正文仍走群级 TTS 合成的音频产物（音色一致、走媒体租约），见
///   `spb_domain` 的 `TtsStatus` 与 `spb_features` 的回复播放；
/// - 系统 TTS 音色不可控、长文本断句差，且**外放会被自己的麦克风采到**，
///   所以调用方必须成对处理「播报窗口内的采集抑制」（页面侧负责，不在本包）。
///
/// 全部实现都**失败静默**：提示语音是冗余通道，缺引擎、缺语言包或通道不可用
/// 都不能影响免手页的状态文字、触觉与提示音。
abstract interface class SystemTts {
  /// 播报一句提示；新的一句顶掉上一句（不排队）。
  Future<void> speak(String text);

  /// 立即停止当前播报（页面关闭、回复音频开始、用户暂停/跳过时调用）。
  Future<void> stop();
}

/// 测试与未装配平台使用的空实现。
class NoopSystemTts implements SystemTts {
  const NoopSystemTts();

  @override
  Future<void> speak(String text) async {}

  @override
  Future<void> stop() async {}
}

/// 移动端实现：`com.atjog.spb/system_tts` 通道。
///
/// 原生侧：Android `TextToSpeech`、iOS `AVSpeechSynthesizer`（见
/// `apps/spb_mobile` 的 `MainActivity.kt` / `AppDelegate.swift`）。
/// 桌面端没有这条通道，调用会命中 `MissingPluginException` 并静默降级。
class ChannelSystemTts implements SystemTts {
  const ChannelSystemTts();

  static const MethodChannel channel = MethodChannel(
    'com.atjog.spb/system_tts',
  );

  @override
  Future<void> speak(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    try {
      await channel.invokeMethod<void>('speak', {'text': trimmed});
    } on MissingPluginException {
      // 该平台没有注册通道（桌面端或测试环境）：提示语音是冗余通道，静默降级。
    } on PlatformException catch (error) {
      SpbLog.warn('系统提示语音播报失败', {'code': error.code});
    }
  }

  @override
  Future<void> stop() async {
    try {
      await channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // 同 [speak]：没有通道就没有在播报的语音。
    } on PlatformException catch (error) {
      SpbLog.warn('系统提示语音停止失败', {'code': error.code});
    }
  }
}

/// 桌面系统 TTS 的一条命令行。
///
/// [stdin] 非空表示正文经标准输入传入（避免命令行引号与注入问题）。
class TtsCommand {
  const TtsCommand(this.exe, this.args, {this.stdin});

  final String exe;
  final List<String> args;
  final String? stdin;
}

/// Windows 播报脚本：正文走标准输入，脚本本身是常量。
///
/// 不把正文拼进 `-Command`：PowerShell 会把其中的引号、`$`、`;` 当代码执行。
const String _kWindowsSpeakScript =
    'Add-Type -AssemblyName System.Speech; '
    r'$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; '
    r'$s.Speak([Console]::In.ReadToEnd())';

/// 桌面播报命令（纯函数，便于在 Linux 上测三平台分支）。
///
/// | 平台 | 命令 | 说明 |
/// |---|---|---|
/// | Linux | `spd-say --wait` | speech-dispatcher 标准客户端；`--wait` 让进程活到播完，kill 才停得掉 |
/// | macOS | `say` | 系统自带 |
/// | Windows | `powershell` + System.Speech | 系统自带，正文走 stdin |
TtsCommand? ttsCommandFor(HostPlatform platform, String text) =>
    switch (platform) {
      HostPlatform.linux => TtsCommand('spd-say', ['--wait', text]),
      HostPlatform.macos => TtsCommand('say', [text]),
      HostPlatform.windows => TtsCommand('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        _kWindowsSpeakScript,
      ], stdin: text),
      HostPlatform.other => null,
    };

/// 停止命令：只有 Linux 需要额外发一条（`spd-say` 的播报在 speech-dispatcher
/// 里，kill 客户端进程不一定止声）；macOS/Windows kill 进程即可。
TtsCommand? ttsStopCommandFor(HostPlatform platform) => switch (platform) {
  HostPlatform.linux => const TtsCommand('spd-say', ['-S']),
  _ => null,
};

/// 播报进程的启动与一次性命令（可注入，便于无头测试）。
abstract interface class TtsProcessLauncher {
  /// 启动播报进程，返回「停止」动作（kill）。
  Future<Future<void> Function()> launch(TtsCommand command);

  /// 运行一条立即结束的命令（停止命令）。
  Future<void> runOnce(TtsCommand command);
}

/// 真实实现：直接 spawn 系统进程。
class SystemTtsProcessLauncher implements TtsProcessLauncher {
  const SystemTtsProcessLauncher();

  @override
  Future<Future<void> Function()> launch(TtsCommand command) async {
    final process = await Process.start(
      command.exe,
      command.args,
      runInShell: false,
    );
    final stdin = command.stdin;
    if (stdin != null) {
      process.stdin.write(stdin);
      await process.stdin.close();
    }
    // 不等待退出：播报是异步的，进程结束时退出码无意义（用户停止也是非 0）。
    unawaited(process.exitCode.then<void>((_) {}, onError: (Object _) {}));
    return () async {
      process.kill();
    };
  }

  @override
  Future<void> runOnce(TtsCommand command) async {
    await Process.run(command.exe, command.args);
  }
}

/// 桌面实现：spawn 系统自带命令行工具播报。
///
/// 引擎缺失（Linux 没装 speech-dispatcher）只影响提示语音，`spd-say` 不存在
/// 时 `launch` 抛 `ProcessException`，这里记一条日志后静默放弃。
class ProcessSystemTts implements SystemTts {
  ProcessSystemTts({
    HostPlatform? platform,
    this.launcher = const SystemTtsProcessLauncher(),
  }) : _platform = platform ?? HostPlatform.current();

  final HostPlatform _platform;
  final TtsProcessLauncher launcher;

  /// 当前播报进程的停止动作；新一句或 [stop] 会先结束它。
  Future<void> Function()? _kill;

  /// 每次 [stop] 递增；`launch` 期间到达的 stop/新一句用旧 epoch 丢弃结果，
  /// 避免「上一句刚起播、下一句已经要求停止」时留下孤儿进程。
  int _epoch = 0;

  /// 是否真的起播过：没播过就不必发停止命令（避免每次 speak 前白跑一条进程）。
  bool _active = false;

  @override
  Future<void> speak(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final command = ttsCommandFor(_platform, trimmed);
    if (command == null) return;
    await stop();
    final epoch = _epoch;
    try {
      final kill = await launcher.launch(command);
      if (epoch != _epoch) {
        await kill();
        return;
      }
      _kill = kill;
      _active = true;
    } on Object catch (error) {
      SpbLog.warn('系统提示语音不可用', {'platform': _platform.name, 'error': '$error'});
    }
  }

  @override
  Future<void> stop() async {
    _epoch++;
    final kill = _kill;
    _kill = null;
    final wasActive = _active;
    _active = false;
    if (kill != null) {
      try {
        await kill();
      } on Object catch (_) {
        // 进程已经自己退出（播报完成）：kill 失败是正常路径。
      }
    }
    if (!wasActive) return;
    final stopCommand = ttsStopCommandFor(_platform);
    if (stopCommand == null) return;
    try {
      await launcher.runOnce(stopCommand);
    } on Object catch (error) {
      // 停止命令不可用（如没装 spd-say）：没有播报就没有需要停的声音。
      SpbLog.debug('系统提示语音停止命令不可用', {'error': '$error'});
    }
  }
}
