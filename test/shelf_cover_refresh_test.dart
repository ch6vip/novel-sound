import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/poster_cache.dart';
import 'package:fqapp/services/shelf_cover_archive.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';

class _Frames extends ImageStreamCompleter {
  void emit(ui.Image image) => setImage(ImageInfo(image: image));
}

Widget _tile(MediaItem item, {bool offline = false}) => MaterialApp(
  home: ShelfCoverImage(
    item: item,
    width: 100,
    height: 140,
    decodeWidth: 100,
    stableLoading: true,
    cacheOnly: offline,
    useHeifBridge: false,
    fallback: const Text('占位'),
  ),
);

void main() {
  late Directory temp;
  final archive = ShelfCoverArchive.instance;
  final shelf = ShelfStore.instance;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final item = MediaItem(
    id: '411',
    title: '书',
    cover: 'https://example.org/411.png',
    author: '',
    badge: '',
    ep: '',
    kind: 'book',
  );
  final key = ShelfStore.keyOf(item);

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('shelf-cover-refresh-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => temp.path);
    Hive.init(temp.path);
    await shelf.init();
    await shelf.add(item);
    await PosterCache.instance.getFileFromCache(item.cover);
  });
  tearDownAll(() async {
    await Hive.close();
    await PosterCache.instance.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await temp.delete(recursive: true);
  });

  testWidgets('离线首屏先查空，归档扫描完成后原卡片自动显示副本', (tester) async {
    final root = Directory('${temp.path}/archive');
    await tester.runAsync(() async {
      final image = await createTestImage(width: 8, height: 8);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final file = await File(
        '${temp.path}/old.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
      final seed = ShelfCoverArchive();
      await seed.open(root, [key]);
      await seed.save(key, item.cover, () async => file.path, () => true);
    });
    await tester.pumpWidget(_tile(item, offline: true));
    await tester.pumpAndSettle();
    expect(find.text('占位'), findsOneWidget);
    final element = tester.element(find.byType(ShelfCoverImage));
    await tester.runAsync(() => archive.open(root, [key]));
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(ShelfCoverImage)), same(element));
    final provider =
        tester.widget<Image>(find.byType(Image)).image as ResizeImage;
    expect(
      (provider.imageProvider as FileImage).file.path,
      archive.lookup(key)!.path,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('同地址先返回过期海报再返回新图，重新挂载只读取新图', (tester) async {
    final book = item.copyWith(id: '412', cover: 'https://example.org/412.png');
    final id = ShelfStore.keyOf(book);
    final frames = _Frames();
    final cache = PaintingBinding.instance.imageCache;
    final provider = shelfCoverImageProvider(
      book.cover,
      100,
      1,
      decodeWidth: 100,
      useHeifBridge: false,
    );
    final imageKey = await provider.obtainKey(ImageConfiguration.empty);
    cache.putIfAbsent(imageKey, () => frames);
    addTearDown(() => cache.evict(imageKey));
    Future<ui.Image> poster(int width, Duration ttl) async {
      final image = await createTestImage(width: width, height: 8);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await PosterCache.instance.putFile(
        book.cover,
        data!.buffer.asUint8List(),
        maxAge: ttl,
      );
      return image;
    }

    await tester.runAsync(() async {
      await shelf.add(book);
      await archive.open(Directory('${temp.path}/new-archive'), [id]);
    });
    final old = await tester.runAsync(
      () => poster(7, const Duration(days: -1)),
    );
    await tester.pumpWidget(_tile(book));
    frames.emit(old!);
    await tester.pump();
    // Complete a lookup while only the expired response is available.
    await tester.runAsync(() => archive.remember(book, book.cover));
    await tester.pump();
    expect(archive.lookup(id), isNull);
    final fresh = await tester.runAsync(
      () => poster(13, const Duration(days: 1)),
    );
    frames.emit(fresh!);
    await tester.pump();
    await tester.runAsync(() async {
      final limit = Stopwatch()..start();
      while (archive.lookup(id) == null &&
          limit.elapsed < const Duration(seconds: 5)) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    final saved = archive.lookup(id)!;
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(await saved.readAsBytes());
      final decoded = await codec.getNextFrame();
      expect(decoded.image.width, 13);
      decoded.image.dispose();
      codec.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_tile(book));
    final local = tester.widget<Image>(find.byType(Image)).image as ResizeImage;
    expect((local.imageProvider as FileImage).file.path, saved.path);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
