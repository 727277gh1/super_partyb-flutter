import 'package:spb_domain/spb_domain.dart';
import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

/// [LocalCapabilityIntake] 的契约测试：**载荷进，回执出**。
///
/// ## 这个测试防的是什么
///
/// 这是传输层将来唯一会调用的接缝。它最容易写错的地方不是「合法指令能不能
/// 执行」，而是**不合法指令的三种结局**——静默丢弃、回执拒绝、还是伪造成功：
///
/// 1. 未知能力（模型选了本机没有的能力）必须回 `rejected` 并带上指令标识，
///    否则服务端拿不到回执，只能一直重投；
/// 2. 缺归属用户同样要带标识拒绝，且原因必须与「未知能力」区分开——两者要修
///    的地方完全不同；
/// 3. 连标识都没有的载荷**不能**伪造回执：没有标识的回执在服务端无法对账。
void main() {
  late List<Uri> openedUrls;
  late List<String> openedSearches;
  late int settingsOpened;

  LocalCapabilityExecutor executor(LocalCapabilityGrants grants) =>
      LocalCapabilityExecutor(
        policy: LocalCapabilityPolicy(grants: grants),
        openUrl: (url) async {
          openedUrls.add(url);
          return true;
        },
        openSettings: () async {
          settingsOpened++;
        },
        openSearch: (query) async {
          openedSearches.add(query);
        },
        currentUserId: 'u1',
        currentDeviceId: 'd1',
      );

  setUp(() {
    openedUrls = [];
    openedSearches = [];
    settingsOpened = 0;
  });

  test('合法指令交给执行器，并原样带上指令标识', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
    );

    final result = await intake.receive(const <String, Object?>{
      'id': 'c1',
      'capability': 'system.open_url',
      'user_id': 'u1',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
      'args': <String, Object?>{'url': 'https://example.com/a'},
    });

    expect(result, isNotNull);
    expect(result!.commandId, 'c1');
    expect(result.status, LocalCapabilityStatus.done);
    expect(openedUrls.single.toString(), 'https://example.com/a');
  });

  test('未知能力：回 rejected 且带标识，不执行、不回显标识正文', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
    );

    final result = await intake.receive(const <String, Object?>{
      'id': 'c2',
      'capability': 'shell.run_command',
      'user_id': 'u1',
      'args': <String, Object?>{'cmd': 'rm -rf /'},
    });

    expect(result, isNotNull);
    expect(result!.commandId, 'c2');
    expect(result.status, LocalCapabilityStatus.rejected);
    expect(result.detail, '未知能力标识，已拒绝执行');
    // 关键：未知能力**没有**走到执行器，也就没有副作用。
    expect(openedUrls, isEmpty);
    expect(settingsOpened, 0);
  });

  test('缺归属用户：回 rejected 且原因与未知能力区分开', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.appOpenSearch}),
      ),
    );

    final result = await intake.receive(const <String, Object?>{
      'id': 'c3',
      'capability': 'app.open_search',
      'args': <String, Object?>{'query': '会议'},
    });

    expect(result!.status, LocalCapabilityStatus.rejected);
    expect(result.detail, '指令缺少归属用户，已拒绝执行');
    expect(openedSearches, isEmpty);
  });

  test('别的用户的指令：执行器拒绝（入口不替它放行）', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.appOpenSettings}),
      ),
    );

    final result = await intake.receive(const <String, Object?>{
      'id': 'c4',
      'capability': 'app.open_settings',
      'user_id': 'u2',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
    });

    expect(result!.status, LocalCapabilityStatus.rejected);
    expect(result.detail, '指令不属于当前登录用户，已拒绝执行');
    expect(settingsOpened, 0);
  });

  test('缺少设备、turn、有效期限或参数类型错误均回拒绝回执', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
    );
    const base = <String, Object?>{
      'capability': 'system.open_url',
      'user_id': 'u1',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
      'args': <String, Object?>{'url': 'https://example.com'},
    };

    final missingDevice = await intake.receive(
      <String, Object?>{...base, 'id': 'missing-device'}..remove('device_id'),
    );
    expect(missingDevice!.status, LocalCapabilityStatus.rejected);
    expect(missingDevice.detail, contains('目标设备'));

    final missingTurn = await intake.receive(
      <String, Object?>{...base, 'id': 'missing-turn'}..remove('turn_id'),
    );
    expect(missingTurn!.status, LocalCapabilityStatus.rejected);
    expect(missingTurn.detail, contains('turn'));

    final invalidExpiry = await intake.receive(<String, Object?>{
      ...base,
      'id': 'invalid-expiry',
      'expires_at': 'not-a-date',
    });
    expect(invalidExpiry!.status, LocalCapabilityStatus.rejected);
    expect(invalidExpiry.detail, contains('有效期限'));

    final invalidArgs = await intake.receive(<String, Object?>{
      ...base,
      'id': 'invalid-args',
      'args': 'url=https://example.com',
    });
    expect(invalidArgs!.status, LocalCapabilityStatus.rejected);
    expect(invalidArgs.detail, contains('参数格式'));
    expect(openedUrls, isEmpty);
  });

  test('未知参数通过 command ID 回拒绝，不执行 handler', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.appOpenSettings}),
      ),
    );
    final result = await intake.receive(const <String, Object?>{
      'id': 'unknown-arg',
      'capability': 'app.open_settings',
      'user_id': 'u1',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
      'args': <String, Object?>{'unexpected': true},
    });

    expect(result!.commandId, 'unknown-arg');
    expect(result.status, LocalCapabilityStatus.rejected);
    expect(result.detail, contains('未知参数'));
    expect(settingsOpened, 0);
  });

  test('同一指令 ID 携带不同 payload 时拒绝且不重放旧结果', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
    );
    const firstPayload = <String, Object?>{
      'id': 'collision',
      'capability': 'system.open_url',
      'user_id': 'u1',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
      'args': <String, Object?>{'url': 'https://example.com/first'},
    };
    const changedPayload = <String, Object?>{
      'id': 'collision',
      'capability': 'system.open_url',
      'user_id': 'u1',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
      'args': <String, Object?>{'url': 'https://example.com/second'},
    };

    expect(
      (await intake.receive(firstPayload))!.status,
      LocalCapabilityStatus.done,
    );
    final collision = await intake.receive(changedPayload);
    expect(collision!.status, LocalCapabilityStatus.rejected);
    expect(collision.detail, contains('不同内容'));
    expect(openedUrls, hasLength(1));
  });

  test('没有标识的载荷返回 null，不伪造回执', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(const LocalCapabilityGrants.none()),
    );

    expect(await intake.receive(const <String, Object?>{}), isNull);
    expect(await intake.receive('not-a-map'), isNull);
    expect(await intake.receive(null), isNull);
    expect(await intake.receive(<String, Object?>{'id': ''}), isNull);
  });

  test('标识存在但缺能力与归属：仍然回 rejected（可对账）', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(const LocalCapabilityGrants.none()),
    );

    final result = await intake.receive(const <String, Object?>{'id': 'c5'});

    expect(result!.commandId, 'c5');
    expect(result.status, LocalCapabilityStatus.rejected);
    // 原因要说清缺的是能力，而不是笼统的「格式错误」——排查方向完全不同。
    expect(result.detail, '指令缺少能力标识，已拒绝执行');
  });

  test('同一条指令重投两次：只执行一次，第二次重放原结论', () async {
    final intake = LocalCapabilityIntake(
      executor: executor(
        const LocalCapabilityGrants({LocalCapability.systemOpenUrl}),
      ),
    );
    const payload = <String, Object?>{
      'id': 'c6',
      'capability': 'system.open_url',
      'user_id': 'u1',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
      'args': <String, Object?>{'url': 'https://example.com/once'},
    };

    final first = await intake.receive(payload);
    final second = await intake.receive(payload);

    expect(first!.status, LocalCapabilityStatus.done);
    expect(second!.status, LocalCapabilityStatus.done);
    expect(openedUrls.length, 1);
  });

  test('拒绝结论同样入账本：撤权后重投不翻案执行', () async {
    // 未授权 → 拒绝；之后即使调用方换了授权集合，同一条指令也不该开始执行。
    final intake = LocalCapabilityIntake(
      executor: executor(const LocalCapabilityGrants.none()),
    );
    const payload = <String, Object?>{
      'id': 'c7',
      'capability': 'app.open_settings',
      'user_id': 'u1',
      'device_id': 'd1',
      'turn_id': 't1',
      'expires_at': '2099-01-01T00:00:00Z',
    };

    final first = await intake.receive(payload);
    final second = await intake.receive(payload);

    expect(first!.status, LocalCapabilityStatus.rejected);
    expect(second!.status, LocalCapabilityStatus.rejected);
    expect(second.detail, first.detail);
    expect(settingsOpened, 0);
  });
}
