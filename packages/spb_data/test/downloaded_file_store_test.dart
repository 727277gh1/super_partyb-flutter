import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_data/spb_data.dart';
import 'package:spb_models/spb_models.dart';

UfsFileEntry entry(String id, {String group = 'grp_a', String? path}) =>
    UfsFileEntry(
      id: id,
      path: path ?? '/workspace/groups/$group/reports/$id.txt/',
      name: '$id.txt',
      mimeType: 'text/plain',
      size: 5,
    );

void main() {
  late Directory root;
  late DownloadedFileStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('spb_download_test_');
    store = DownloadedFileStore(() async => root);
  });
  tearDown(() async => root.delete(recursive: true));

  test('下载记录重启后仍可列出并读取，同路径远端条目不重复', () async {
    final file = entry('file_a');
    final path = await store.save('grp_a', file, utf8.encode('hello'));
    expect(path, endsWith('deliverables/grp_a/reports/file_a.txt'));

    final restored = DownloadedFileStore(() async => root);
    expect((await restored.merge('grp_a', [])).single.id, file.id);
    expect(await restored.read('grp_a', file), utf8.encode('hello'));
    expect(await restored.merge('grp_b', []), isEmpty);

    final remote = entry('remote_id', path: file.path);
    expect(await restored.merge('grp_a', [remote]), [remote]);
    final deleted = UfsFileEntry(
      id: file.id,
      path: file.path,
      size: 0,
      deletedAt: DateTime.utc(2026),
    );
    expect(await restored.merge('grp_a', [deleted]), [deleted]);
    expect(await restored.read('grp_a', deleted), isNull);
  });

  test('本地被删除时不再列出，读取返回 null 允许调用方回退远端', () async {
    final file = entry('file_a');
    final path = await store.save('grp_a', file, [1, 2, 3]);
    await File(path).delete();
    expect(await store.merge('grp_a', []), isEmpty);
    expect(await store.read('grp_a', file), isNull);
  });

  test('并发下载与失败后的下载都保留完整记录', () async {
    await Future.wait([
      store.save('grp_a', entry('one'), [1]),
      store.save('grp_a', entry('two'), [2]),
    ]);
    await expectLater(
      store.save(
        'grp_a',
        entry('bad', path: '/workspace/groups/grp_a/../bad/'),
        [0],
      ),
      throwsArgumentError,
    );
    await store.save('grp_a', entry('three'), [3]);
    final restored = DownloadedFileStore(() async => root);
    expect(
      (await restored.merge('grp_a', [])).map((file) => file.id),
      unorderedEquals(['one', 'two', 'three']),
    );
  });

  test('同路径更换 UFS id 后旧身份不能读到新文件', () async {
    final old = entry('old');
    final replacement = entry('new', path: old.path);
    await store.save('grp_a', old, [1]);
    await store.save('grp_a', replacement, [2]);
    expect(await store.read('grp_a', old), isNull);
    expect(await store.read('grp_a', replacement), [2]);
    expect((await store.merge('grp_a', [])).single.id, replacement.id);
  });

  test('升级前时间线与面板下载目录都可直接读取', () async {
    final legacy = Directory.fromUri(root.uri.resolve('legacy/'));
    final current = Directory.fromUri(root.uri.resolve('account/'));
    final file = entry('old');
    final target = File.fromUri(
      legacy.uri.resolve('agent/grp_a/reports/old.txt'),
    );
    await target.parent.create(recursive: true);
    await target.writeAsBytes([1, 2]);
    final migrated = DownloadedFileStore(
      () async => current,
      legacyDownloadsDirectory: () async => legacy,
    );
    expect(await migrated.read('grp_a', file), [1, 2]);
  });

  test('索引损坏不阻断后续下载，非法路径不能写出下载目录', () async {
    final index = File.fromUri(root.uri.resolve('.index/grp_a.json'));
    await index.parent.create(recursive: true);
    await index.writeAsString('{broken');
    await store.save('grp_a', entry('good'), [1]);
    expect((await store.merge('grp_a', [])).single.id, 'good');
    await expectLater(
      store.save('../escape', entry('bad', group: '../escape'), [1]),
      throwsArgumentError,
    );
  });
}
