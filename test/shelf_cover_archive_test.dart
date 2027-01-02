import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/shelf_cover_archive.dart';

void main() {
  late Directory temp, root;
  late File source;
  late ShelfCoverArchive archive;
  const key = 'shelf_v1:video:123';
  const url = 'https://example.org/a?x-signature=private';
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('covers-');
    root = Directory('${temp.path}/index');
    source = await File('${temp.path}/picture').writeAsString('initial');
    archive = ShelfCoverArchive();
    await archive.open(root, [key]);
  });
  tearDown(() => temp.delete(recursive: true));

  test('跨启动读取，按书源和作品类型隔离，移出书架后回收', () async {
    await archive.save(key, url, () async => source.path, () => true);
    await source.delete();
    final fresh = ShelfCoverArchive();
    await fresh.open(root, [key]);
    final file = fresh.lookup(key)!;
    expect(file.path, isNot(contains('private')));
    expect(await file.readAsString(), 'initial');
    expect(fresh.matches(file, url), isTrue);
    expect(fresh.matches(file, '$url.changed'), isFalse);
    expect(fresh.lookup('shelf_v1:manju:123'), isNull);
    expect(fresh.lookup('other/$key'), isNull);
    await ShelfCoverArchive().open(root, []);
    expect(await root.list().isEmpty, isTrue);
  });

  test('过期副本仍可占位，同一地址刷新成功才换图', () async {
    await archive.save(key, url, () async => source.path, () => true);
    await archive
        .lookup(key)!
        .setLastModified(DateTime.now().subtract(const Duration(days: 35)));
    final fresh = ShelfCoverArchive();
    await fresh.open(root, [key]);
    expect(fresh.matches(fresh.lookup(key)!, url), isFalse);
    final previous = fresh.lookup(key)!;
    expect(await fresh.lookup(key)!.readAsString(), 'initial');
    await source.writeAsString('new');
    await fresh.save(key, url, () async => source.path, () => true);
    expect(fresh.matches(fresh.lookup(key)!, url), isTrue);
    expect(fresh.lookup(key)!.path, isNot(previous.path));
    expect(await previous.exists(), isFalse);
    expect(await fresh.lookup(key)!.readAsString(), 'new');
  });

  test('读取失败、请求过时、封面已手改时都保留最后一张可用图片', () async {
    Future<void> save(String link, Future<String?> Function() read) =>
        archive.save(key, link, read, () => true);
    await save(url, () async => source.path);
    final first = archive.lookup(key)!;
    await save('missing', () async => 'missing');
    await archive.save(key, 'edited', () async => source.path, () => false);
    expect(archive.lookup(key), same(first));
    final latePath = Completer<String?>();
    final pending = save('superseded', () => latePath.future);
    await save('superseded', () async => fail('重复读取'));
    await source.writeAsString('new');
    await save('latest', () async => source.path);
    latePath.complete(source.path);
    await pending;
    expect(await first.exists(), isFalse);
    expect(archive.matches(archive.lookup(key)!, 'latest'), isTrue);
    expect(await archive.lookup(key)!.readAsString(), 'new');
    expect(await root.list().length, 1);
  });
}
