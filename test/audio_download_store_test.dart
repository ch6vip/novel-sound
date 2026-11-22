import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';

void main() {
  late Directory temp;
  late Directory audioDir;
  late HiveAudioDownloadStore store;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fqapp-audio-store-');
    Hive.init(temp.path);
    audioDir = Directory('${temp.path}${Platform.pathSeparator}offline-audio')
      ..createSync();
    store = HiveAudioDownloadStore(
      keys: SecureKeyProvider(storage: InMemorySecureKeyStorage()),
      directoryResolver: () async => temp,
    );
    await store.warmUp();
  });

  tearDown(() async {
    await Hive.close();
    try {
      await Hive.deleteBoxFromDisk('audio_download_v1_enc');
    } catch (_) {}
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  CachedAudioChapter chapter({
    String bookId = 'book1',
    String itemId = 'ch1',
    String toneId = 'toneA',
    String keyHex = 'aabbccdd00112233445566778899aabb',
    int bytes = 2048,
    String? filePath,
    int? durationMs = 61000,
    int cachedAt = 1700000000000,
  }) {
    final file = File(
      filePath ?? '${audioDir.path}${Platform.pathSeparator}$itemId.m4a',
    );
    if (filePath == null) {
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(List<int>.filled(16, 7));
    }
    return CachedAudioChapter(
      bookId: bookId,
      itemId: itemId,
      toneId: toneId,
      title: '第 $itemId 章',
      index: 0,
      keyHex: keyHex,
      bytes: bytes,
      filePath: file.path,
      cachedAt: cachedAt,
      durationMs: durationMs,
    );
  }

  CachedAudioChapter plainChapter({
    String bookId = 'book1',
    String itemId = 'ch1',
    String toneId = 'toneA',
    int plainBytes = 1000,
    int encryptedBytes = 2000,
    int cachedAt = 1700000000000,
  }) {
    final encrypted = File(
      '${audioDir.path}${Platform.pathSeparator}$itemId-$toneId-enc.m4a',
    )..writeAsBytesSync(List<int>.filled(16, 7));
    return CachedAudioChapter(
      bookId: bookId,
      itemId: itemId,
      toneId: toneId,
      title: '第 $itemId 章',
      index: 0,
      keyHex: 'aabbccdd00112233445566778899aabb',
      bytes: plainBytes,
      filePath:
          'content://com.android.externalstorage.documents/document/'
          'primary%3AMusic%2F$itemId.m4a',
      cachedAt: cachedAt,
      plain: true,
      targetLabel: '书名-音色/001 第$itemId章.m4a',
      encryptedPath: encrypted.path,
      encryptedBytes: encryptedBytes,
    );
  }

  test('records a chapter and reassembles the separated content key', () async {
    await store.saveChapter(chapter());
    final cached = await store.chapter('ch1', toneId: 'toneA');
    expect(cached, isNotNull);
    expect(cached!.keyHex, 'aabbccdd00112233445566778899aabb');
    expect(cached.bytes, 2048);
    expect(cached.durationMs, 61000);
    expect(await store.isDownloaded('ch1', toneId: 'toneA'), isTrue);
  });

  test('the chapter record itself never carries keyHex', () async {
    await store.saveChapter(chapter());
    final box = Hive.box<dynamic>('audio_download_v1_enc');
    final raw = box.get('chapter:ch1|toneA');
    expect(raw, isA<Map>());
    expect((raw as Map).containsKey('keyHex'), isFalse);
    // 密钥在独立条目里。
    expect(box.get('key:ch1|toneA'), 'aabbccdd00112233445566778899aabb');
  });

  test('downloads are scoped by tone', () async {
    await store.saveChapter(chapter(toneId: 'toneA'));
    await store.saveChapter(chapter(toneId: 'toneB', keyHex: 'ff00' * 8));
    expect(await store.downloadedIds('book1', toneId: 'toneA'), {'ch1'});
    expect(await store.downloadedIds('book1', toneId: 'toneB'), {'ch1'});
    // 别的音色下没有这一章。
    expect(await store.downloadedIds('book1', toneId: 'toneC'), isEmpty);
    expect(await store.isDownloaded('ch1', toneId: 'toneC'), isFalse);
    expect(await store.chapter('ch1', toneId: 'toneC'), isNull);
  });

  test('tone B does not read tone A key', () async {
    await store.saveChapter(chapter(toneId: 'toneA', keyHex: 'aa' * 16));
    await store.saveChapter(chapter(toneId: 'toneB', keyHex: 'bb' * 16));
    expect((await store.chapter('ch1', toneId: 'toneA'))!.keyHex, 'aa' * 16);
    expect((await store.chapter('ch1', toneId: 'toneB'))!.keyHex, 'bb' * 16);
  });

  test('removeChapter deletes the file and both records', () async {
    final cached = chapter();
    await store.saveChapter(cached);
    await store.removeChapter('ch1', toneId: 'toneA');
    expect(File(cached.filePath).existsSync(), isFalse);
    expect(await store.chapter('ch1', toneId: 'toneA'), isNull);
    final box = Hive.box<dynamic>('audio_download_v1_enc');
    expect(box.get('key:ch1|toneA'), isNull);
  });

  test('removeBook only touches its own book and tone', () async {
    final mine = chapter(itemId: 'ch1', bookId: 'book1', toneId: 'toneA');
    final otherBook = chapter(itemId: 'ch2', bookId: 'book2', toneId: 'toneA');
    final otherTone = chapter(itemId: 'ch3', bookId: 'book1', toneId: 'toneB');
    for (final entry in [mine, otherBook, otherTone]) {
      await store.saveChapter(entry);
    }
    await store.removeBook('book1', toneId: 'toneA');
    expect(File(mine.filePath).existsSync(), isFalse);
    expect(File(otherBook.filePath).existsSync(), isTrue);
    expect(File(otherTone.filePath).existsSync(), isTrue);
    expect(await store.downloadedIds('book1', toneId: 'toneA'), isEmpty);
    expect(await store.downloadedIds('book2', toneId: 'toneA'), {'ch2'});
  });

  test('a tampered path outside the audio root keeps the file', () async {
    // 记录被改成指向目录外：只删记录，绝不删那个文件（否则就是任意文件
    // 删除）。
    final outside = File('${temp.path}${Platform.pathSeparator}secret.txt')
      ..writeAsStringSync('keep me');
    await store.saveChapter(chapter(filePath: outside.path));
    await store.removeChapter('ch1', toneId: 'toneA');
    expect(outside.existsSync(), isTrue);
    expect(await store.chapter('ch1', toneId: 'toneA'), isNull);
  });

  test('a .. segment inside the audio root cannot escape it', () async {
    final sep = Platform.pathSeparator;
    final outside = File('${temp.path}${sep}secret.txt')
      ..writeAsStringSync('keep me');
    final sneaky = '${audioDir.path}$sep..${sep}secret.txt';
    await store.saveChapter(chapter(filePath: sneaky));
    await store.removeChapter('ch1', toneId: 'toneA');
    expect(outside.existsSync(), isTrue);
    expect(await store.chapter('ch1', toneId: 'toneA'), isNull);
  });

  test('totalBytes sums only valid finite records', () async {
    await store.saveChapter(chapter(itemId: 'ch1', bytes: 1000));
    await store.saveChapter(chapter(itemId: 'ch2', bytes: 2500));
    expect(await store.totalBytes(), 3500);
    await store.removeChapter('ch1', toneId: 'toneA');
    expect(await store.totalBytes(), 2500);
  });

  test(
    'summary keeps plain export and retained encrypted cache separate',
    () async {
      await store.saveChapter(
        plainChapter(itemId: 'ch1', plainBytes: 1000, encryptedBytes: 2000),
      );
      await store.saveChapter(
        plainChapter(
          itemId: 'ch2',
          plainBytes: 3000,
          encryptedBytes: 4000,
          cachedAt: 1700000001000,
        ),
      );
      final scoped = await store.summary(bookId: 'book1', toneId: 'toneA');
      expect(scoped.downloadedChapters, 2);
      expect(scoped.downloadedBytes, 4000);
      expect(scoped.encryptedChapters, 2);
      expect(scoped.encryptedBytes, 6000);
      expect(scoped.latestExportLabel, '书名-音色/001 第ch2章.m4a');

      final other = await store.summary(bookId: 'book2', toneId: 'toneA');
      expect(other.downloadedChapters, 0);
      expect(other.encryptedChapters, 0);
    },
  );

  test('clearEncryptedCache deletes only encrypted copies', () async {
    final plain = plainChapter();
    await store.saveChapter(plain);
    final encrypted = File(plain.encryptedPath);
    expect(encrypted.existsSync(), isTrue);

    await store.clearEncryptedCache();

    expect(encrypted.existsSync(), isFalse);
    final cached = await store.chapter('ch1', toneId: 'toneA');
    expect(cached, isNotNull);
    expect(cached!.plain, isTrue);
    expect(cached.keyHex, isEmpty);
    expect(cached.encryptedPath, isEmpty);
    final summary = await store.summary(bookId: 'book1', toneId: 'toneA');
    expect(summary.downloadedChapters, 1);
    expect(summary.encryptedChapters, 0);
    final box = Hive.box<dynamic>('audio_download_v1_enc');
    expect(box.get('key:ch1|toneA'), isNull);
  });

  test(
    'removing a plain record also removes its retained encrypted file',
    () async {
      final plain = plainChapter();
      await store.saveChapter(plain);
      await store.removeChapter('ch1', toneId: 'toneA');
      expect(File(plain.encryptedPath).existsSync(), isFalse);
      expect(await store.chapter('ch1', toneId: 'toneA'), isNull);
    },
  );

  test(
    'encryptedBooks groups by book and tone and only lists retained copies',
    () async {
      await store.ensureBook(
        CachedAudioBook(
          bookId: 'book1',
          title: '测试书',
          cover: '',
          toneId: 'toneA',
          toneName: '旁白：小明',
          chapters: [
            Chapter(itemId: 'ch1', title: '一', volumeName: ''),
            Chapter(itemId: 'ch2', title: '二', volumeName: ''),
          ],
        ),
      );
      await store.saveChapter(chapter(itemId: 'ch1', bytes: 1000));
      await store.saveChapter(
        plainChapter(itemId: 'ch2', plainBytes: 300, encryptedBytes: 2000),
      );
      await store.saveChapter(
        chapter(itemId: 'ch3', bookId: 'book2', toneId: 'toneB', bytes: 500),
      );

      final books = await store.encryptedBooks();
      expect(books.length, 2);
      final first = books.firstWhere((book) => book.toneId == 'toneA');
      expect(first.title, '测试书');
      expect(first.toneName, '旁白：小明');
      expect(first.chapterCount, 2);
      expect(first.bytes, 3000);
      expect(first.chapters.map((chapter) => chapter.itemId), ['ch1', 'ch2']);
      expect(first.chapters.first.plain, isFalse);
      expect(first.chapters.last.plain, isTrue);
    },
  );

  test('removeEncryptedChapter keeps a plain export record', () async {
    final plain = plainChapter();
    await store.saveChapter(plain);
    await store.removeEncryptedChapter('ch1', toneId: 'toneA');
    expect(File(plain.encryptedPath).existsSync(), isFalse);
    final cached = await store.chapter('ch1', toneId: 'toneA');
    expect(cached, isNotNull);
    expect(cached!.plain, isTrue);
    expect(cached.encryptedPath, isEmpty);
    expect(cached.keyHex, isEmpty);
    final summary = await store.summary(bookId: 'book1', toneId: 'toneA');
    expect(summary.encryptedChapters, 0);
    expect(await store.encryptedBooks(), isEmpty);
  });

  test('removeEncryptedChapter deletes an encrypted-only chapter', () async {
    final cached = chapter();
    await store.saveChapter(cached);
    await store.removeEncryptedChapter('ch1', toneId: 'toneA');
    expect(File(cached.filePath).existsSync(), isFalse);
    expect(await store.chapter('ch1', toneId: 'toneA'), isNull);
    final box = Hive.box<dynamic>('audio_download_v1_enc');
    expect(box.get('key:ch1|toneA'), isNull);
  });

  test('clearEncryptedCache can be scoped to one book and tone', () async {
    await store.saveChapter(
      chapter(itemId: 'ch1', bookId: 'book1', toneId: 'toneA'),
    );
    await store.saveChapter(
      chapter(itemId: 'ch2', bookId: 'book1', toneId: 'toneB'),
    );
    await store.saveChapter(
      chapter(itemId: 'ch3', bookId: 'book2', toneId: 'toneA'),
    );
    await store.clearEncryptedCache(bookId: 'book1', toneId: 'toneA');
    expect(await store.encryptedBooks(), hasLength(2));
    expect(await store.chapter('ch1', toneId: 'toneA'), isNull);
    expect(await store.chapter('ch2', toneId: 'toneB'), isNotNull);
    expect(await store.chapter('ch3', toneId: 'toneA'), isNotNull);
  });

  test('ensureBook stores the catalogue without inventing chapters', () async {
    await store.ensureBook(
      CachedAudioBook(
        bookId: 'book1',
        title: '测试书',
        cover: 'https://example.invalid/c.jpg',
        toneId: 'toneA',
        chapters: [
          Chapter(itemId: 'ch1', title: '一', volumeName: ''),
          Chapter(itemId: 'ch2', title: '二', volumeName: ''),
        ],
      ),
    );
    final box = Hive.box<dynamic>('audio_download_v1_enc');
    final raw = box.get('book:book1|toneA');
    expect(raw, isA<Map>());
    expect((raw as Map)['title'], '测试书');
    expect((raw['chapters'] as List).length, 2);
  });

  test('toSource points the player at the local file with the key', () async {
    await store.saveChapter(chapter());
    final cached = await store.chapter('ch1', toneId: 'toneA');
    final source = cached!.toSource();
    expect(source.url, startsWith('file://'));
    expect(source.url, endsWith('ch1.m4a'));
    expect(source.keyHex, cached.keyHex);
    expect(source.toneId, 'toneA');
    expect(source.duration, const Duration(milliseconds: 61000));
  });
}
