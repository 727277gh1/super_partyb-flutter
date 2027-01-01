import 'package:spb_core/spb_core.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// 执行器的**结论语义**测试。
///
/// 这里守的是 §6.122 的两条底线：
/// 1. 结果未知（`unknown`）不得冒充成功，也不得被盲跑第二次；
/// 2. 归属不符的指令在本机被拒，即使服务端已经放行。
void main() {
  const grants = LocalCapabilityGrants(<LocalCapability>{
    LocalCapability.systemOpenUrl,
    LocalCapability.appOpenSettings,
    LocalCapability.appOpenSearch,
  });
  final validExpiry = DateTime.utc(2099, 1, 1);

  late List<String> opened;
  late List<String> navigated;
  late List<String> searches;
  late bool openerResult;
  late bool openerThrows;
  late String openerError;
  late bool navigateThrows;

  /// 每个用例自带账本，避免用例之间共享去重状态。
  LocalCapabilityExecutor build({
    LocalCapabilityPolicy policy = const LocalCapabilityPolicy(grants: grants),
    String userId = 'u1',
    String? deviceId = 'd1',
    LocalCapabilityLedger? ledger,
  }) => LocalCapabilityExecutor(
    policy: policy,
    ledger: ledger,
    currentUserId: userId,
    currentDeviceId: deviceId,
    openUrl: (url) async {
      if (openerThrows) throw StateError(openerError);
      if (!openerResult) return false;
      opened.add(url.toString());
      return true;
    },
    openSettings: () async {
      if (navigateThrows) throw StateError('no route');
      navigated.add('settings');
    },
    openSearch: (query) async {
      if (navigateThrows) throw StateError('no route');
      searches.add(query);
    },
  );

  LocalCapabilityCommand openUrl(
    String url, {
    String id = 'c1',
    String userId = 'u1',
    String? deviceId = 'd1',
    DateTime? expiresAt,
  }) => LocalCapabilityCommand(
    id: id,
    capability: LocalCapability.systemOpenUrl,
    userId: userId,
    deviceId: deviceId,
    turnId: 't1',
    args: <String, Object?>{'url': url},
    expiresAt: expiresAt ?? validExpiry,
  );

  setUp(() {
    opened = <String>[];
    navigated = <String>[];
    searches = <String>[];
    openerResult = true;
    openerThrows = false;
    openerError = 'spawn failed';
    navigateThrows = false;
  });

  test('打开的链接、导航、搜索各走各的 handler', () async {
    final executor = build();

    final urlResult = await executor.execute(
      openUrl('https://example.com/a?b=1'),
    );
    expect(urlResult.status, LocalCapabilityStatus.done);
    expect(urlResult.detail, '已发起打开链接请求');
    expect(opened, ['https://example.com/a?b=1']);

    final settings = await executor.execute(
      LocalCapabilityCommand(
        id: 'c2',
        capability: LocalCapability.appOpenSettings,
        userId: 'u1',
        deviceId: 'd1',
        turnId: 't1',
        expiresAt: validExpiry,
      ),
    );
    expect(settings.status, LocalCapabilityStatus.done);
    expect(navigated, ['settings']);

    final search = await executor.execute(
      LocalCapabilityCommand(
        id: 'c3',
        capability: LocalCapability.appOpenSearch,
        userId: 'u1',
        deviceId: 'd1',
        turnId: 't1',
        expiresAt: validExpiry,
        args: <String, Object?>{'query': '  季度报告 '},
      ),
    );
    expect(search.status, LocalCapabilityStatus.done);
    expect(search.detail, '已发起搜索页导航');
    expect(searches, ['季度报告']);
  });

  test('归属不符：别人的用户/别人的设备一律拒绝，且不执行', () async {
    final executor = build(deviceId: 'd_mine');

    final foreignUser = await executor.execute(
      openUrl('https://example.com', userId: 'u2'),
    );
    expect(foreignUser.status, LocalCapabilityStatus.rejected);
    expect(foreignUser.detail, contains('当前登录用户'));
    expect(opened, isEmpty, reason: '拒绝必须发生在动作之前');

    final foreignDevice = await executor.execute(
      openUrl('https://example.com', deviceId: 'd_other'),
    );
    expect(foreignDevice.status, LocalCapabilityStatus.rejected);
    expect(foreignDevice.detail, contains('当前设备'));
    expect(opened, isEmpty);
  });

  test('同一指令重复投递：返回原结论，副作用只发生一次', () async {
    final executor = build();

    final first = await executor.execute(openUrl('https://example.com'));
    final second = await executor.execute(openUrl('https://example.com'));

    expect(first.status, LocalCapabilityStatus.done);
    expect(second.status, LocalCapabilityStatus.done);
    expect(second.detail, first.detail, reason: '回执应原样重放');
    expect(opened, hasLength(1), reason: '重投不得再开一次浏览器');
  });

  test('打开链接抛异常 → unknown；重投仍返回 unknown，不重跑', () async {
    final executor = build();
    openerThrows = true;

    final first = await executor.execute(openUrl('https://example.com'));
    expect(first.status, LocalCapabilityStatus.unknown);
    expect(first.isTerminal, isFalse);
    expect(first.detail, contains('结果未知'));
    expect(opened, isEmpty);

    openerThrows = false;
    final second = await executor.execute(openUrl('https://example.com'));
    expect(second.status, LocalCapabilityStatus.unknown, reason: '不得改写成 done');
    expect(opened, isEmpty, reason: '不得盲目重跑可能有副作用的操作');
  });

  test('系统拒绝打开 → failed（可确认的失败，可安全重试）', () async {
    final executor = build();
    openerResult = false;

    final result = await executor.execute(openUrl('https://example.com'));
    expect(result.status, LocalCapabilityStatus.failed);
    expect(result.detail, '系统未能发起打开链接请求');
  });

  test('缺失本机或命令设备身份、turn、期限均失败关闭', () async {
    final noCurrentDevice = await build(deviceId: null)
        .execute(openUrl('https://example.com'));
    expect(noCurrentDevice.status, LocalCapabilityStatus.rejected);

    final noTargetDevice = await build().execute(
      openUrl('https://example.com', deviceId: null),
    );
    expect(noTargetDevice.status, LocalCapabilityStatus.rejected);

    final noTurn = await build().execute(
      LocalCapabilityCommand(
        id: 'no-turn',
        capability: LocalCapability.systemOpenUrl,
        userId: 'u1',
        deviceId: 'd1',
        args: const <String, Object?>{'url': 'https://example.com'},
        expiresAt: validExpiry,
      ),
    );
    expect(noTurn.status, LocalCapabilityStatus.rejected);

    final noExpiry = await build().execute(
      const LocalCapabilityCommand(
        id: 'no-expiry',
        capability: LocalCapability.systemOpenUrl,
        userId: 'u1',
        deviceId: 'd1',
        turnId: 't1',
        args: <String, Object?>{'url': 'https://example.com'},
      ),
    );
    expect(noExpiry.status, LocalCapabilityStatus.rejected);
    expect(opened, isEmpty);
  });

  test('相同指令 ID 携带不同 payload 时拒绝且不覆盖原结论', () async {
    final executor = build();
    final original = openUrl('https://example.com/first');
    final collision = openUrl('https://example.com/second');

    final done = await executor.execute(original);
    final rejected = await executor.execute(collision);
    final replay = await executor.execute(original);

    expect(done.status, LocalCapabilityStatus.done);
    expect(rejected.status, LocalCapabilityStatus.rejected);
    expect(rejected.detail, contains('不同内容'));
    expect(replay.status, LocalCapabilityStatus.done);
    expect(opened, ['https://example.com/first']);
  });

  test('期限到达边界即过期', () async {
    final executor = build();
    final expiry = DateTime(2026, 3, 1, 12);
    final result = await executor.execute(
      openUrl('https://example.com', expiresAt: expiry),
      now: expiry,
    );
    expect(result.status, LocalCapabilityStatus.expired);
    expect(opened, isEmpty);
  });

  test('打开链接异常日志不得包含 URL query 凭据', () async {
    const secret = 'query-secret-123';
    final oldSink = SpbLog.configure(sink: const NullLogSink());
    SpbLog.clearRecentLogs();
    openerError = 'https://example.com/open?token=$secret';
    openerThrows = true;
    try {
      final result = await build().execute(
        openUrl('https://example.com/open?token=$secret'),
      );
      expect(result.status, LocalCapabilityStatus.unknown);
      final logs = SpbLog.recentLogs
          .map((record) => record.format())
          .join('\n');
      expect(logs, isNot(contains(secret)));
    } finally {
      SpbLog.clearRecentLogs();
      SpbLog.configure(sink: oldSink);
    }
  });

  test('应用内导航抛异常 → failed（没跳转成就是没跳转）', () async {
    final executor = build();
    navigateThrows = true;

    final result = await executor.execute(
      LocalCapabilityCommand(
        id: 'c1',
        capability: LocalCapability.appOpenSettings,
        userId: 'u1',
        deviceId: 'd1',
        turnId: 't1',
        expiresAt: validExpiry,
      ),
    );
    expect(result.status, LocalCapabilityStatus.failed);
    expect(result.detail, '打开设置页失败');
    expect(navigated, isEmpty);
  });

  test('未授权与非法参数：拒绝发生在动作之前', () async {
    final unauthorized = build(policy: const LocalCapabilityPolicy());
    final denied = await unauthorized.execute(openUrl('https://example.com'));
    expect(denied.status, LocalCapabilityStatus.rejected);
    expect(denied.detail, contains('未授权'));
    expect(opened, isEmpty);

    final policy = build();
    for (final url in [
      'http://example.com',
      'file:///etc/passwd',
      'javascript:alert(1)',
      'https://good.example.com@evil.com/',
    ]) {
      final result = await policy.execute(
        openUrl(url, id: 'c_${url.hashCode}'),
      );
      expect(result.status, LocalCapabilityStatus.rejected, reason: url);
    }
    expect(opened, isEmpty);
  });

  test('过期指令不执行，并在账本留下 expired', () async {
    final executor = build();
    final now = DateTime(2026, 3, 1, 12);

    final command = LocalCapabilityCommand(
      id: 'c1',
      capability: LocalCapability.systemOpenUrl,
      userId: 'u1',
      deviceId: 'd1',
      turnId: 't1',
      args: const <String, Object?>{'url': 'https://example.com'},
      expiresAt: DateTime(2026, 3, 1, 11, 59),
    );
    final result = await executor.execute(command, now: now);
    expect(result.status, LocalCapabilityStatus.expired);
    expect(opened, isEmpty);

    final again = await executor.execute(command, now: now);
    expect(again.status, LocalCapabilityStatus.expired);
    expect(opened, isEmpty);
  });

  test('未过期指令正常执行', () async {
    final executor = build();
    final result = await executor.execute(
      LocalCapabilityCommand(
        id: 'c1',
        capability: LocalCapability.systemOpenUrl,
        userId: 'u1',
        deviceId: 'd1',
        turnId: 't1',
        args: const <String, Object?>{'url': 'https://example.com'},
        expiresAt: DateTime(2026, 3, 1, 12, 5),
      ),
      now: DateTime(2026, 3, 1, 12),
    );
    expect(result.status, LocalCapabilityStatus.done);
    expect(opened, hasLength(1));
  });

  test('并发重投同一条指令 → 第二条为 unknown 且不执行', () async {
    final executor = build(ledger: LocalCapabilityLedger(capacity: 4));

    final first = executor.execute(openUrl('https://example.com'));
    final second = executor.execute(openUrl('https://example.com'));
    final results = await Future.wait([first, second]);

    expect(results.first.status, LocalCapabilityStatus.done);
    expect(results.last.status, LocalCapabilityStatus.unknown);
    expect(results.last.detail, contains('正在执行中'));
    expect(opened, hasLength(1));
  });

  test('账本有界：超出容量后旧指令可以被重新执行', () async {
    final ledger = LocalCapabilityLedger(capacity: 2);
    final executor = build(ledger: ledger);

    await executor.execute(openUrl('https://example.com/1', id: 'c1'));
    await executor.execute(openUrl('https://example.com/2', id: 'c2'));
    await executor.execute(openUrl('https://example.com/3', id: 'c3'));
    expect(ledger.resultFor('c1'), isNull);
    expect(ledger.inFlightCount, 0);

    await executor.execute(openUrl('https://example.com/1', id: 'c1'));
    expect(opened, hasLength(4), reason: '被淘汰的记录不再去重（有界换内存）');
  });

  test('拒绝类结论也进账本：同一非法指令重投不再走校验', () async {
    final ledger = LocalCapabilityLedger(capacity: 8);
    final executor = build(ledger: ledger);
    final result = await executor.execute(openUrl('http://example.com'));

    expect(result.status, LocalCapabilityStatus.rejected);
    expect(ledger.resultFor('c1')?.status, LocalCapabilityStatus.rejected);
  });
}
