import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spb_data/spb_data.dart';
import 'package:spb_models/spb_models.dart';

/// [LocalCapabilityGrantsStore] 的契约测试。
///
/// ## 这个测试防的是什么
///
/// 授权是「默认拒绝」的落地形态，落盘时有两个方向都错的失败：
///
/// - **丢授权**（读回空）→ 能力全关，用户以为坏了；
/// - **多授权**（脏值被当成某个相近能力）→ 未开启的能力被执行，是安全缺口。
///
/// 所以这里不只测 round-trip，还测「写进去的未知标识必须被**丢弃**而不是被
/// 猜成相近能力」，以及登出时的 `revokeAll` 真的清空。
void main() {
  AppDatabase memoryDb() => AppDatabase(NativeDatabase.memory());

  test('从未设置过 → 空授权（默认全关）', () async {
    final db = memoryDb();
    addTearDown(db.close);

    final store = LocalCapabilityGrantsStore(PreferencesStore(db));

    final grants = await store.read();
    expect(grants.capabilities, isEmpty);
    for (final capability in LocalCapability.values) {
      expect(grants.allows(capability), isFalse);
    }
  });

  test('开启一项 → 读回只有这一项；其余仍关闭', () async {
    final db = memoryDb();
    addTearDown(db.close);

    final store = LocalCapabilityGrantsStore(PreferencesStore(db));

    final written = await store.setEnabled(
      LocalCapability.systemOpenUrl,
      enabled: true,
    );
    expect(written.capabilities, {LocalCapability.systemOpenUrl});

    final read = await store.read();
    expect(read.allows(LocalCapability.systemOpenUrl), isTrue);
    expect(read.allows(LocalCapability.appOpenSettings), isFalse);
    expect(read.allows(LocalCapability.appOpenSearch), isFalse);
  });

  test('关闭一项 → 集合收缩，其余保持不变', () async {
    final db = memoryDb();
    addTearDown(db.close);

    final store = LocalCapabilityGrantsStore(PreferencesStore(db));
    await store.setEnabled(LocalCapability.systemOpenUrl, enabled: true);
    await store.setEnabled(LocalCapability.appOpenSearch, enabled: true);
    await store.setEnabled(LocalCapability.systemOpenUrl, enabled: false);

    final read = await store.read();
    expect(read.capabilities, {LocalCapability.appOpenSearch});
  });

  test('重复开启同一项是幂等的（不会写出重复标识）', () async {
    final db = memoryDb();
    addTearDown(db.close);

    final prefs = PreferencesStore(db);
    final store = LocalCapabilityGrantsStore(prefs);
    await store.setEnabled(LocalCapability.appOpenSettings, enabled: true);
    await store.setEnabled(LocalCapability.appOpenSettings, enabled: true);

    final raw = await prefs.getString(LocalCapabilityGrantsStore.key);
    expect(raw, 'app.open_settings');
  });

  test('脏值里的未知标识被丢弃，不会猜成相近能力', () async {
    final db = memoryDb();
    addTearDown(db.close);

    final prefs = PreferencesStore(db);
    // 模拟「旧版本写过这一项 / 存储被改过」。
    await prefs.setString(
      LocalCapabilityGrantsStore.key,
      'system.open_url,system.open_url.anything,shell.run_command',
    );

    final grants = await LocalCapabilityGrantsStore(prefs).read();
    expect(grants.capabilities, {LocalCapability.systemOpenUrl});
  });

  test('revokeAll 清空所有授权（登出 / 撤权）', () async {
    final db = memoryDb();
    addTearDown(db.close);

    final prefs = PreferencesStore(db);
    final store = LocalCapabilityGrantsStore(prefs);
    for (final capability in LocalCapability.values) {
      await store.setEnabled(capability, enabled: true);
    }

    expect(
      (await store.read()).capabilities.length,
      LocalCapability.values.length,
    );

    await store.revokeAll();
    expect((await store.read()).capabilities, isEmpty);
  });

  test('写入按标识排序：同一集合永远得到同一字符串', () async {
    final db = memoryDb();
    addTearDown(db.close);

    final prefs = PreferencesStore(db);
    final store = LocalCapabilityGrantsStore(prefs);
    // 故意逆序开启。
    await store.setEnabled(LocalCapability.appOpenSettings, enabled: true);
    await store.setEnabled(LocalCapability.appOpenSearch, enabled: true);
    await store.setEnabled(LocalCapability.systemOpenUrl, enabled: true);

    expect(
      await prefs.getString(LocalCapabilityGrantsStore.key),
      'app.open_search,app.open_settings,system.open_url',
    );
  });

  test('跨「重启」保留（新 store 读同一库）', () async {
    final db = memoryDb();
    addTearDown(db.close);

    await LocalCapabilityGrantsStore(PreferencesStore(db))
        .setEnabled(LocalCapability.appOpenSearch, enabled: true);

    final reopened = LocalCapabilityGrantsStore(PreferencesStore(db));
    expect(
      (await reopened.read()).allows(LocalCapability.appOpenSearch),
      isTrue,
    );
  });
}
