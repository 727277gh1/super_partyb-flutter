import 'dart:convert';

import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:spb_core/spb_core.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_models/spb_models.dart';

class _MemorySecureStorage extends FlutterSecureStoragePlatform
    with MockPlatformInterfaceMixin {
  final Map<String, String> data = {};

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async => data[key] = value;

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async => data[key];

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async => data.containsKey(key);

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async => data.remove(key);

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async => Map.of(data);

  @override
  Future<void> deleteAll({required Map<String, String> options}) async =>
      data.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MemorySecureStorage secureStorage;

  setUp(() {
    secureStorage = _MemorySecureStorage();
    FlutterSecureStoragePlatform.instance = secureStorage;
  });

  tearDown(() {
    FlutterSecureStoragePlatform.instance = _MemorySecureStorage();
  });

  test('设备凭据安全存储按用户与设备隔离，登出仅清理目标用户', () async {
    final store = LocalCapabilityDeviceStore();
    const alice = LocalCapabilityDeviceIdentity(
      userId: 'alice',
      deviceId: 'lcd_shared',
      credential: 'spbd1_alice-device-credential',
    );
    const bob = LocalCapabilityDeviceIdentity(
      userId: 'bob',
      deviceId: 'lcd_shared',
      credential: 'spbd1_bob-device-credential',
    );
    await store.save(alice);
    await store.save(bob);

    expect(await store.read('alice', 'lcd_shared'), equals(alice));
    expect(await store.read('bob', 'lcd_shared'), equals(bob));
    expect(await store.read('alice', 'other-device'), isNull);
    expect((await store.listForUser('alice')), [alice]);
    expect(alice.toString(), isNot(contains(alice.credential)));

    await store.clearForUser('alice');
    expect(await store.read('alice', 'lcd_shared'), isNull);
    expect(await store.read('bob', 'lcd_shared'), equals(bob));
    expect(secureStorage.data.values.single, contains('bob-device-credential'));
  });

  test('损坏或身份字段不匹配的安全存储条目 fail closed', () async {
    const identity = LocalCapabilityDeviceIdentity(
      userId: 'alice',
      deviceId: 'lcd_1',
      credential: 'spbd1_test',
    );
    await LocalCapabilityDeviceStore().save(identity);
    final key = secureStorage.data.keys.single;
    final stored = jsonDecode(secureStorage.data[key]!) as Map<String, dynamic>;
    stored['user_id'] = 'bob';
    secureStorage.data[key] = jsonEncode(stored);
    final store = LocalCapabilityDeviceStore();
    expect(await store.read('alice', 'lcd_1'), isNull);
    secureStorage.data[key] = '{invalid-json';
    await expectLater(
      store.read('alice', 'lcd_1'),
      throwsA(isA<StorageError>()),
    );
  });
}
