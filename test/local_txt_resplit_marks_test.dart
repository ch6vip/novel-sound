import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/local_txt_resplitter.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_mark_moves.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _FailingUnderlines extends ReaderUnderlineStore {
  @override
  Future<void> moveMarks(ReaderMarkMoves moves, {bool undo = false}) async {
    throw StateError('划线写入失败');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const initial = '第一章 甲\n甲段。\n第二章 乙\n乙段。\n第三章 丙\n丙段。';
  const pattern = r'^第.+章 .+$|^===.+===$';
  late String source;
  late Directory root;
  late ImportedBookStore store;
  late ReaderBookmarkStore bookmarks;
  late ReaderUnderlineStore underlines;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('resplit-marks-');
    Hive.init('${root.path}/hive');
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => root,
    );
    store = ImportedBookStore(rootDirectoryProvider: () async => root);
    bookmarks = ReaderBookmarkStore();
    underlines = ReaderUnderlineStore();
    source = initial;
    PlatformChannels.invoke = (channel, method, arguments) async {
      if (channel != 'fqapp/local_books') return null;
      if (method == 'retainPickedBook' || method == 'confirmPickedBook') {
        return true;
      }
      if (method != 'pickBookFile' && method != 'readBookSource') return null;
      final bytes = utf8.encode(source);
      return {
        'name': '重切.txt',
        'bytes': bytes,
        'byteLength': bytes.length,
        if (method == 'pickBookFile') 'sourceToken': 'grant',
      };
    };
  });

  tearDown(() async {
    PlatformChannels.invoke = null;
    ReaderStyleStore.instance.resetForTesting();
    await Hive.close();
    ReaderBookmarkStore.hiveReady = false;
    ReaderUnderlineStore.hiveReady = false;
    await root.delete(recursive: true);
  });

  Future<TxtResplitResult> resplit(String id) => LocalTxtResplitter.resplit(
    bookId: id,
    customPattern: pattern,
    bookStore: store,
    readerStore: MemoryReaderStore(),
    bookmarkStore: bookmarks,
    underlineStore: underlines,
  );

  Future<void> bookmark(ImportedBook book, int index, {int offset = 0}) {
    final chapter = book.chapters[index];
    return bookmarks.add(
      ReaderBookmark(
        bookId: book.id,
        chapterId: chapter.itemId,
        title: chapter.title,
        text: chapter.title,
        note: '笔记 ${chapter.title}',
        sourceOffset: offset,
        createdAt: 100 - index,
      ),
    );
  }

  test('插入序章后重切目录，保留相邻章首的书签和笔记', () async {
    final book = (await store.pickAndImport())!;
    await bookmark(book, 1);
    await bookmark(book, 0);
    source = '第零章 序\n序段。\n$initial';
    final refreshed = (await store.bookForReading(book.id))!;
    expect(refreshed.chapters, hasLength(4));
    final result = await resplit(book.id);
    expect(result.migratedBookmarks, 2);
    final persisted = (await store.book(book.id))!;
    final marks = await bookmarks.loadBook(book.id);
    expect(marks, hasLength(2));
    for (var i = 0; i < 2; i++) {
      expect(marks[i].chapterId, persisted.chapters[i + 1].itemId);
      expect(marks[i].note, '笔记 ${persisted.chapters[i + 1].title}');
      expect(marks[i].sourceOffset, 0);
    }
  });

  test('外部删除首章后重切，不复用已删除章节的标记 ID', () async {
    final book = (await store.pickAndImport())!;
    await bookmark(book, 0);
    final removed = book.chapters.first.itemId;
    source = initial.substring(initial.indexOf('第二章'));
    final refreshed = (await store.bookForReading(book.id))!;
    expect(refreshed.chapters, hasLength(2));
    final result = await resplit(book.id);
    expect(result.book.chapters.map((c) => c.itemId), isNot(contains(removed)));
    expect((await bookmarks.loadBook(book.id)).single.chapterId, removed);
  });

  test('在同文段中新增切点时保留每条划线的位置、颜色与笔记', () async {
    source = '第一章 甲\n甲段。\n=== 新节 ===\n重复。\n重复。\n第二章 乙\n乙段。';
    final book = (await store.pickAndImport())!;
    expect(book.chapters, hasLength(2));
    for (final start in [source.indexOf('重复'), source.lastIndexOf('重复')]) {
      await underlines.addRange(
        ReaderRangeUnderline(
          bookId: book.id,
          chapterId: book.chapters.first.itemId,
          start: start,
          end: start + 2,
          text: '重复',
          color: 0xff123456,
          note: '第 $start 字',
        ),
      );
    }
    final result = await resplit(book.id);
    final newId = result.book.chapters[1].itemId;
    final ranges = await underlines.loadRanges(book.id, newId);
    expect(ranges, hasLength(2));
    for (final start in [source.indexOf('重复'), source.lastIndexOf('重复')]) {
      final range = ranges.singleWhere((r) => r.note == '第 $start 字');
      expect(range.start, start - source.indexOf('==='));
      expect(range.color, 0xff123456);
    }
  });

  test('含空行和缩进的重复段落重切后，笔记仍在对应段落', () async {
    source = '第一章 甲\n甲段。\n\n  === 新节 ===\n\n  重复。\n\t重复。\n第二章 乙\n乙段。';
    final book = (await store.pickAndImport())!;
    for (final index in [2, 3]) {
      await underlines.add(
        ReaderUnderline(
          bookId: book.id,
          chapterId: book.chapters.first.itemId,
          blockIndex: index,
          text: '重复。',
          color: 0xff123456,
          note: '段落 $index',
        ),
      );
    }
    const display = '第一章 甲\n甲段。\n=== 新节 ===\n重复。\n重复。';
    await bookmark(book, 0, offset: display.lastIndexOf('重复'));
    final result = await resplit(book.id);
    final newId = result.book.chapters[1].itemId;
    final lines = await underlines.load(book.id, newId);
    expect(lines, hasLength(2));
    for (final index in [2, 3]) {
      final line = lines.values.singleWhere((l) => l.note == '段落 $index');
      expect(line.blockIndex, index - 2);
      expect(line.color, 0xff123456);
    }
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, newId);
    expect(mark.sourceOffset, '=== 新节 ===\n重复。\n'.length);
  });

  test('正文首行只以补题开头时，不跳过正文前几个字', () async {
    source = '正文开头的前言。\n=== 新节 ===\n段落一。\n=== 次节 ===\n段落二。';
    final book = (await store.pickAndImport())!;
    expect(book.chapters.single.title, '正文');
    await bookmark(book, 0, offset: '正文\n正文开头的前言。\n=== 新节 ===\n'.length);
    final result = await resplit(book.id);
    expect(result.book.chapters[1].title, '=== 新节 ===');
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, result.book.chapters[1].itemId);
    expect(mark.sourceOffset, '=== 新节 ===\n'.length);
  });

  test('跨越新增切点的划线保留笔记，不误绑到同章同文片段', () async {
    source = '第一章 甲\n重复。\n=== 旧段\n重复。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    const selection = '重复。\n===';
    final start = source.lastIndexOf(selection);
    await underlines.addRange(
      ReaderRangeUnderline(
        bookId: book.id,
        chapterId: book.chapters.first.itemId,
        start: start,
        end: start + selection.length,
        text: selection,
        note: '仅指后一处',
      ),
    );
    final result = await resplit(book.id);
    expect(result.migratedUnderlines, 0);
    final mark = (await underlines.loadBookRanges(book.id)).single;
    expect(
      result.book.chapters.map((c) => c.itemId),
      isNot(contains(mark.chapterId)),
    );
    expect(mark.note, '仅指后一处');
    expect(mark.start, start);
  });

  test('目录重切被打断后，重启补完划线迁移且不重复移动书签', () async {
    source = '第一章 甲\n甲段。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    final start = source.indexOf('乙段');
    await bookmark(book, 0, offset: start);
    final line = ReaderRangeUnderline(
      bookId: book.id,
      chapterId: book.chapters.first.itemId,
      start: start,
      end: start + 2,
      text: '乙段',
      note: '我的划线',
    );
    await underlines.addRange(line);
    final journal = File('${book.directory}/migration.json');
    final backup = Directory('${journal.parent.parent.path}/.${book.id}.bak');
    String? savedJournal;
    void capture() {
      savedJournal ??= journal.readAsStringSync();
    }

    bookmarks.changes.addListener(capture);
    try {
      await resplit(book.id);
    } finally {
      bookmarks.changes.removeListener(capture);
    }
    expect(savedJournal, isNotNull);
    expect(await journal.exists(), isFalse);

    // Replay a kill between writing destination ranges and removing old keys.
    await underlines.addRange(line);
    expect(await underlines.loadBookRanges(book.id), hasLength(2));
    await backup.create();
    await journal.writeAsString(savedJournal!, flush: true);
    final reboot = ImportedBookStore(rootDirectoryProvider: () async => root);
    final persisted = (await reboot.book(book.id))!;
    final target = persisted.chapters[1].itemId;
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, target);
    expect(mark.note, '笔记 第一章 甲');
    final recovered = (await underlines.loadBookRanges(book.id)).single;
    expect(recovered.chapterId, target);
    expect(recovered.note, '我的划线');
    expect(recovered.start, '=== 新节 ===\n'.length);
    expect(await journal.exists(), isFalse);
    expect(await backup.exists(), isFalse);
  });

  test('划线写入失败时，书签和目录都回到重切前', () async {
    source = '第一章 甲\n甲段。\n=== 新节 ===\n乙段。\n第二章 丙\n丙段。';
    final book = (await store.pickAndImport())!;
    final start = source.indexOf('乙段');
    await bookmark(book, 0, offset: start);
    underlines = _FailingUnderlines();
    await underlines.addRange(
      ReaderRangeUnderline(
        bookId: book.id,
        chapterId: book.chapters.first.itemId,
        start: start,
        end: start + 2,
        text: '乙段',
      ),
    );
    await expectLater(resplit(book.id), throwsStateError);
    expect((await store.book(book.id))!.chapters, hasLength(2));
    final mark = (await bookmarks.loadBook(book.id)).single;
    expect(mark.chapterId, book.chapters.first.itemId);
    expect(mark.sourceOffset, start);
    expect(mark.note, '笔记 第一章 甲');
  });
}
