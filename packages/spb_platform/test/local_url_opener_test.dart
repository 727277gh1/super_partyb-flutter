import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:spb_platform/spb_platform.dart';

/// [SystemUrlOpener] 的契约测试。
///
/// ## 这个测试防的是什么
///
/// handler 是「对话里的模型 → 真实浏览器」这条链上**唯一**会产生可见副作用
/// 的一步。它复用 `spawnSystemOpen` 的三平台分派，所以这里要断言的是：
///
/// 1. 真 spawn 了正确命令（Linux `xdg-open` / Windows `rundll32`），而不是
///    某条退化路径；
/// 2. 非 `https` 在 handler 处**再拒一次**（校验层被换掉时底线仍成立）；
/// 3. spawn 异常返回 `false`（执行器据此给出 `failed`/`unknown`），不向上抛。
void main() {
  late List<(String, List<String>)> calls;
  late Object? throwThis;

  ProcessRunner fakeRunner() => _FakeRunner(
    onRun: (exe, args) {
      calls.add((exe, args));
      if (throwThis != null) throw throwThis!;
      return ProcessResult(1, 0, '', '');
    },
  );

  setUp(() {
    calls = [];
    throwThis = null;
  });

  test('linux：交给 xdg-open，URL 作为单个参数', () async {
    final opener = SystemUrlOpener(
      platform: HostPlatform.linux,
      runner: fakeRunner(),
    );

    final ok = await opener.call(Uri.parse('https://example.com/a?b=1&c=2'));

    expect(ok, isTrue);
    expect(calls.single.$1, 'xdg-open');
    expect(calls.single.$2, ['https://example.com/a?b=1&c=2']);
  });

  test('windows：走 rundll32，而不是 explorer', () async {
    final opener = SystemUrlOpener(
      platform: HostPlatform.windows,
      runner: fakeRunner(),
    );

    await opener.call(Uri.parse('https://example.com/a?b=1'));

    expect(calls.single.$1, 'rundll32');
    expect(calls.single.$2, [
      'url.dll,FileProtocolHandler',
      'https://example.com/a?b=1',
    ]);
  });

  test('非 https：不 spawn，直接 false', () async {
    final opener = SystemUrlOpener(
      platform: HostPlatform.linux,
      runner: fakeRunner(),
    );

    // 三类都不是「打开一个网页」：本地文件、浏览器内执行、拉起应用商店。
    for (final target in [
      'file:///etc/passwd',
      'javascript:alert(1)',
      'intent://x#Intent;end',
    ]) {
      expect(await opener.call(Uri.parse(target)), isFalse);
    }
    expect(calls, isEmpty);
  });

  test('spawn 抛异常：返回 false，不向上抛', () async {
    throwThis = const ProcessException('xdg-open', <String>[], '未找到');
    final opener = SystemUrlOpener(
      platform: HostPlatform.linux,
      runner: fakeRunner(),
    );

    expect(await opener.call(Uri.parse('https://example.com')), isFalse);
  });

  test('不支持的平台：返回 false，不 spawn', () async {
    final opener = SystemUrlOpener(
      platform: HostPlatform.other,
      runner: fakeRunner(),
    );

    expect(await opener.call(Uri.parse('https://example.com')), isFalse);
    expect(calls, isEmpty);
  });
}

class _FakeRunner implements ProcessRunner {
  _FakeRunner({required this.onRun});

  final ProcessResult Function(String exe, List<String> args) onRun;

  @override
  Future<ProcessResult> run(String exe, List<String> args) async =>
      onRun(exe, args);
}
