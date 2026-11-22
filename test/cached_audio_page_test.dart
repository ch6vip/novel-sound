import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/pages/cached_audio_page.dart';
import 'package:fqapp/services/audio_download_store.dart';

class _PageStore implements AudioDownloadStore {
  _PageStore(this.books);

  List<CachedAudioEncryptedBook> books;
  final List<String> removed = [];

  @override
  bool get isReady => true;

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  @override
  Future<void> warmUp() async {}

  @override
  Future<Directory> directory() async => Directory.systemTemp;

  @override
  Future<void> ensureBook(CachedAudioBook book) async {}

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) async {}

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async =>
      false;

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => null;

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async => {};

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) async {}

  @override
  Future<void> removeBook(String bookId, {required String toneId}) async {}

  @override
  Future<AudioDownloadSummary> summary({String? bookId, String? toneId}) async {
    final scoped = [
      for (final book in books)
        if ((bookId == null || book.bookId == bookId) &&
            (toneId == null || book.toneId == toneId))
          ...book.chapters,
    ];
    return AudioDownloadSummary(
      downloadedChapters: scoped.length,
      downloadedBytes: scoped.fold(
        0,
        (sum, chapter) => sum + chapter.retainedEncryptedBytes,
      ),
      encryptedChapters: scoped.length,
      encryptedBytes: scoped.fold(
        0,
        (sum, chapter) => sum + chapter.retainedEncryptedBytes,
      ),
    );
  }

  @override
  Future<List<CachedAudioEncryptedBook>> encryptedBooks() async => books;

  @override
  Future<void> removeEncryptedChapter(
    String itemId, {
    required String toneId,
  }) async {
    removed.add(itemId);
    final updated = <CachedAudioEncryptedBook>[];
    for (final book in books) {
      if (book.toneId != toneId) {
        updated.add(book);
        continue;
      }
      final chapters = [
        for (final chapter in book.chapters)
          if (chapter.itemId != itemId) chapter,
      ];
      if (chapters.isEmpty) continue;
      updated.add(
        CachedAudioEncryptedBook(
          bookId: book.bookId,
          toneId: book.toneId,
          title: book.title,
          toneName: book.toneName,
          cover: book.cover,
          chapters: chapters,
        ),
      );
    }
    books = updated;
    changes.value++;
  }

  @override
  Future<void> clearEncryptedCache({String? bookId, String? toneId}) async {
    books = [
      for (final book in books)
        if ((bookId != null && book.bookId != bookId) ||
            (toneId != null && book.toneId != toneId))
          book,
    ];
    changes.value++;
  }

  @override
  Future<int> totalBytes() async =>
      books.fold<int>(0, (sum, book) => sum + book.bytes);
}

CachedAudioChapter _chapter({
  String itemId = 'ch1',
  int index = 0,
  bool plain = false,
}) => CachedAudioChapter(
  bookId: 'book1',
  itemId: itemId,
  toneId: 'toneA',
  title: '第$itemId章',
  index: index,
  keyHex: plain ? '' : 'aabbccdd00112233445566778899aabb',
  bytes: 2048,
  filePath: plain ? 'content://export/$itemId.m4a' : '/cache/$itemId.m4a',
  cachedAt: 1,
  plain: plain,
  encryptedPath: plain ? '/cache/$itemId-enc.m4a' : '',
  encryptedBytes: plain ? 2048 : 0,
);

void main() {
  testWidgets('lists books, opens chapters and deletes through the trash row', (
    tester,
  ) async {
    final store = _PageStore([
      CachedAudioEncryptedBook(
        bookId: 'book1',
        toneId: 'toneA',
        title: '离线测试书',
        toneName: '旁白：小明',
        cover: '',
        chapters: [
          _chapter(),
          _chapter(itemId: 'ch2', index: 1, plain: true),
        ],
      ),
    ]);

    await tester.pumpWidget(MaterialApp(home: CachedAudioPage(store: store)));
    await tester.pumpAndSettle();

    expect(find.text('已缓存 1 本有声书 · 共 2 集'), findsOneWidget);
    expect(find.text('离线测试书'), findsOneWidget);
    expect(find.textContaining('2 集'), findsWidgets);

    await tester.tap(find.text('离线测试书'));
    await tester.pumpAndSettle();
    expect(find.text('已缓存 2 集'), findsOneWidget);
    expect(find.text('第 1 集 · 第ch1章'), findsOneWidget);
    expect(find.text('第 2 集 · 第ch2章'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('audio_encrypted_delete_ch1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('audio_encrypted_delete_ch2')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('audio_encrypted_delete_ch1')));
    await tester.pumpAndSettle();
    expect(find.text('删除这一集的加密音频'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(store.removed, ['ch1']);
    expect(find.text('已缓存 1 集'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('audio_encrypted_delete_ch2')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(store.removed, ['ch1', 'ch2']);
    expect(find.text('暂无加密音频'), findsWidgets);
  });
}
