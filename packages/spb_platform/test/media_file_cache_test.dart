import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spb_platform/spb_platform.dart';

void main() {
  test('缓存复用在途下载、原子落盘，并在关闭时清理', () async {
    final cache = MediaFileCache(maxBytes: 10);
    var downloads = 0;
    Future<Stream<List<int>>> download() async {
      downloads++;
      return Stream.fromIterable([
        [1, 2],
        [3],
      ]);
    }

    final a = cache.load(key: 'a', extension: '.mp3', download: download);
    final b = cache.load(key: 'a', extension: '.mp3', download: download);
    expect(identical(a, b), isTrue);
    final path = await a;
    expect(downloads, 1);
    expect(await File(path).readAsBytes(), [1, 2, 3]);
    expect(await File('$path.part').exists(), isFalse);
    await cache.close();
    expect(await File(path).parent.exists(), isFalse);
  });

  test('按实际字节限制缓存，失败后可以重试，旧片段可回收', () async {
    final cache = MediaFileCache(maxBytes: 3);
    addTearDown(cache.close);
    await expectLater(
      cache.load(
        key: 'a',
        extension: '.mp3',
        download: () async => Stream.value([1, 2, 3, 4]),
      ),
      throwsA(isA<MediaCacheLimitException>()),
    );
    final path = await cache.load(
      key: 'a',
      extension: '../../escape',
      download: () async => Stream.value([1, 2, 3]),
    );
    expect(path.endsWith('.bin'), isTrue);
    await cache.retain({});
    expect(await File(path).exists(), isFalse);
    final next = await cache.load(
      key: 'b',
      extension: '.wav',
      download: () async => Stream.value([4, 5, 6]),
    );
    expect(await File(next).readAsBytes(), [4, 5, 6]);
  });

  test('关闭取消停滞的流，未完成文件不能成为播放源', () async {
    final stream = StreamController<List<int>>();
    final cache = MediaFileCache();
    final started = Completer<void>();
    final loading = cache.load(
      key: 'a',
      extension: '.mp4',
      download: () async {
        started.complete();
        return stream.stream;
      },
    );
    final failed = expectLater(loading, throwsStateError);
    await started.future;
    // 让 loader 订阅下载流，再关闭页面。
    await Future<void>.delayed(Duration.zero);
    await cache.close();
    await failed;
    expect(stream.hasListener, isFalse);
    await stream.close();
  });
}
