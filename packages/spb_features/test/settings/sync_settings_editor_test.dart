import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_domain/spb_domain.dart';
import 'package:spb_features/src/settings/sync_settings_editor.dart';

void main() {
  SyncSettingsEditor editor({
    Future<void> Function(SyncSettings)? save,
    Future<List<LocalGroupStats>> Function()? scan,
    Future<String?> Function()? pick,
  }) => SyncSettingsEditor(
    loadSettings: () async => const SyncSettings(localRoot: '/old'),
    saveSettings: save ?? (_) async {},
    loadGroups: () async => [],
    scanGroups: scan ?? () async => [],
    pickDirectory: pick ?? () async => '/new',
    onError: (error) {
      if (error != null) fail(error);
    },
    onSaveFailed: () => fail('不应报告保存失败'),
  );

  test('保存期间修改草稿仍须拦截离开，放弃时回到刚提交的快照', () async {
    final pending = Completer<void>();
    final writes = <SyncSettings>[];
    final form = editor(
      save: (settings) {
        writes.add(settings);
        return pending.future;
      },
    );
    addTearDown(form.dispose);
    await form.load();
    form.setMaxSizeFromField('8');
    final saving = form.save();
    form.setMaxSizeFromField('16');
    expect(await form.save(), isFalse);
    pending.complete();
    expect(await saving, isFalse);
    expect(writes.single.filter.maxFileSize, 8 * 1024 * 1024);
    expect(form.dirty, isTrue);
    expect(form.savedHint, isFalse);
    expect(form.draft!.filter.maxFileSize, 16 * 1024 * 1024);
    form.discard();
    expect(form.dirty, isFalse);
    expect(form.maxSizeController.text, '8');
  });

  test('选目录不覆盖其他编辑，旧统计晚到不能覆盖新目录统计', () async {
    final old = Completer<List<LocalGroupStats>>();
    final picked = Completer<String?>();
    var scans = 0;
    final form = editor(
      pick: () => picked.future,
      scan: () async => ++scans == 1
          ? old.future
          : [
              const LocalGroupStats(
                groupId: 'new',
                fileCount: 2,
                totalBytes: 40,
              ),
            ],
    );
    addTearDown(form.dispose);
    await form.load();
    final picking = form.chooseDirectory();
    form.setSinceDays(7);
    picked.complete('/new');
    await picking;
    expect(form.draft!.sinceDays, 7);
    expect(form.draft!.localRoot, '/new');
    expect(form.stats, isNull);
    expect(await form.save(), isTrue);
    old.complete([]);
    await Future<void>.delayed(Duration.zero);
    expect(form.stats!.fileCount, 2);
    expect(form.loadingStats, isFalse);
  });

  test('离开后保存失败不再触发提示或重建', () async {
    final pending = Completer<void>();
    final form = editor(save: (_) => pending.future);
    await form.load();
    form.setSinceDays(7);
    final saving = form.save();
    form.dispose();
    pending.completeError(StateError('磁盘已满'));
    expect(await saving, isFalse);
  });
}
