import 'dart:io';

import '../models/txt_toc_rule.dart';
import 'ai_reading/ai_book_proofread.dart';
import 'ai_reading/ai_controller.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';
import 'library_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_history.dart';
import 'reader_mark_moves.dart';
import 'reader_style_store.dart';
import 'reader_underline_store.dart';
import 'shelf_store.dart';
import 'txt_toc_rule_store.dart';
import 'txt_toc_splitter.dart';

class TxtResplitResult {
  const TxtResplitResult({
    required this.book,
    required this.newChapterIndex,
    required this.newTextOffset,
    required this.migratedBookmarks,
    required this.migratedUnderlines,
  });

  final ImportedBook book;
  final int newChapterIndex;
  final int newTextOffset;
  final int migratedBookmarks;
  final int migratedUnderlines;
}

/// Re-splits an imported TXT book using a chosen or custom TOC rule while
/// preserving its `bookId`, shelf membership, reading position, bookmarks, and
/// underlines, and clearing stale chapter-content edits that would mismatch.
class LocalTxtResplitter {
  const LocalTxtResplitter._();

  static Future<TxtResplitResult> resplit({
    required String bookId,
    TxtTocRule? rule,
    String? customPattern,
    int? currentChapterIndex,
    int? currentTextOffset,
    ImportedBookStore? bookStore,
    ReaderStore? readerStore,
    ReaderBookmarkStore? bookmarkStore,
    ReaderUnderlineStore? underlineStore,
    ShelfStore? shelfStore,
  }) async {
    final store = bookStore ?? ImportedBookStore.instance;
    final existing = await store.book(bookId);
    if (existing == null || existing.format != 'txt') {
      throw const FormatException('仅支持对本地 TXT 书籍重切目录');
    }

    // Read old chapter texts before mutating files so offsets can be mapped.
    final oldChapterTexts = <String>[];
    for (final fileName in existing.chapterFiles) {
      final f = File('${existing.directory}${Platform.pathSeparator}$fileName');
      oldChapterTexts.add(await f.exists() ? await f.readAsString() : '');
    }

    final normalizedSource = normalizeTxtSource(
      await store.readTxtSource(bookId),
    );
    await TxtTocRuleStore.instance.load();
    final split = await TxtTocSplitter.splitInIsolate(
      normalizedSource,
      explicitRule: rule,
      customPattern: customPattern,
      enabledRules: TxtTocRuleStore.instance.enabledRules,
    );

    // Build global-text offset spans for old and new chapters.
    final oldSpans = _locateChapterSpans(normalizedSource, oldChapterTexts);
    final newTexts = [for (final ch in split.chapters) ch.text];
    final newSpans = _locateChapterSpans(normalizedSource, newTexts);
    final oldStarts = {
      for (var i = 0; i < oldSpans.length; i++)
        if (oldSpans[i].start < oldSpans[i].end) oldSpans[i].start: i,
    };
    final retained = {
      for (var i = 0; i < newSpans.length; i++)
        i: ?oldStarts[newSpans[i].start],
    };
    final styles = ReaderStyleStore.instance;
    await styles.load();
    final removeTitle = styles.book(bookId).flag('removeSameTitle', true);
    final oldLayouts = <int, _TxtLayout>{};
    final newLayouts = <int, _TxtLayout>{};
    _TxtLayout before(int i) => oldLayouts[i] ??= _TxtLayout(
      oldChapterTexts[i],
      existing.chapters[i].title,
      removeTitle,
    );
    _TxtLayout after(int i) => newLayouts[i] ??= _TxtLayout(
      newTexts[i],
      split.chapters[i].title,
      removeTitle,
    );

    ({int index, int offset}) mapPosition(int i, int offset) {
      final local = before(i).toRaw(offset);
      final global = _toGlobalOffset(i, local, oldSpans);
      final next = _fromGlobalOffset(global, newSpans);
      if (retained[next.index] == i && offset == 0) return next;
      return (
        index: next.index,
        offset: after(next.index).fromRaw(next.offset),
      );
    }

    // Resolve reading position to preserve.
    final resolvedReaderStore = readerStore ?? LibraryStore.instance;
    var oldIdx = currentChapterIndex ?? 0;
    var oldOff = currentTextOffset ?? 0;
    Map<String, dynamic>? savedHistory;
    try {
      savedHistory = await ReaderHistory(resolvedReaderStore).load(bookId);
      if (currentChapterIndex == null && savedHistory != null) {
        final savedChapterId = savedHistory['chapterId']?.toString() ?? '';
        final foundIdx = existing.chapters.indexWhere(
          (c) => c.itemId == savedChapterId,
        );
        if (foundIdx >= 0) {
          oldIdx = foundIdx;
        } else if (savedHistory['episode'] is num) {
          oldIdx = (savedHistory['episode'] as num).toInt().clamp(
            0,
            existing.chapters.length - 1,
          );
        }
        if (savedHistory['textOffset'] is num) {
          oldOff = (savedHistory['textOffset'] as num).toInt();
        }
      }
    } catch (_) {}

    final mappedPos = mapPosition(oldIdx.clamp(0, oldSpans.length - 1), oldOff);

    // Keep chapter identity at a surviving cut, even if source refresh
    // previously moved that chapter away from its original ordinal.
    final marks = _ResplitMarks(
      bookmarkStore ?? ReaderBookmarkStore.instance,
      underlineStore ?? ReaderUnderlineStore.instance,
    );
    final updatedBook = await store.replaceTxtChapters(
      bookId: bookId,
      previous: existing,
      retainedChapters: retained,
      normalizedSource: normalizedSource,
      split: split,
      marks: (
        bookmarks: marks.bookmarkMoves,
        underlines: marks.underlineMoves,
        prepare: (updated) =>
            marks.prepare(existing, updated, before, after, mapPosition),
        apply: marks.apply,
      ),
    );

    // Clear stale manual chapter content edits for this book so old chapter
    // indices never overwrite newly split chapters.
    try {
      final bookCfg = styles.book(bookId);
      if (bookCfg.values.containsKey('chapterContentEdits')) {
        await styles.updateBook(bookId, {
          'chapterContentEdits': const <String, String>{},
        });
      }
    } catch (_) {}

    // 重切可能保留章节 ID，旧 AI 校对状态和共享结果必须一起失效，
    // 否则全本校对恢复旧的“已校过（缓存）/失败”后会跳过新正文。
    // Fence old status writes before signalling the old runner to stop.
    final clearStatuses = AiReadingController.instance.clearBookChapterStatuses(
      bookId,
      notify: false,
    );
    try {
      AiBookProofread.resetForBook(bookId);
    } catch (_) {}
    try {
      await clearStatuses;
    } catch (_) {}

    // Update shelf chapter count without touching addedAt.
    try {
      final shelf = shelfStore ?? ShelfStore.instance;
      if (shelf.contains('book', bookId)) {
        await shelf.add(updatedBook.toMediaItem());
      }
    } catch (_) {}

    // Migrate reading progress.
    try {
      final newChapter = updatedBook.chapters[mappedPos.index];
      final chapterLen = after(mappedPos.index).text.length;
      final chapterFraction = chapterLen > 0
          ? (mappedPos.offset / chapterLen).clamp(0.0, 1.0)
          : 0.0;
      final progress = updatedBook.chapters.isEmpty
          ? 0.0
          : ((mappedPos.index + chapterFraction) / updatedBook.chapters.length)
                .clamp(0.0, 1.0);
      await ReaderHistory(resolvedReaderStore).save({
        ...?savedHistory,
        'id': bookId,
        'kind': 'book',
        'title': updatedBook.title,
        'chapterId': newChapter.itemId,
        'chapterTitle': newChapter.title,
        'episode': mappedPos.index,
        'chapterCount': updatedBook.chapters.length,
        'textOffset': mappedPos.offset,
        'sourceTextLength': chapterLen,
        'positionVersion': 2,
        'progress': progress,
        'time': DateTime.now().millisecondsSinceEpoch,
      }, createHistory: savedHistory != null);
    } catch (_) {}

    return TxtResplitResult(
      book: updatedBook,
      newChapterIndex: mappedPos.index,
      newTextOffset: mappedPos.offset,
      migratedBookmarks: marks.migratedBookmarks,
      migratedUnderlines: marks.migratedUnderlines,
    );
  }

  static List<({int start, int end})> _locateChapterSpans(
    String fullText,
    List<String> chapterTexts,
  ) {
    final spans = <({int start, int end})>[];
    var cursor = 0;
    for (final text in chapterTexts) {
      if (text.isEmpty) {
        spans.add((start: cursor, end: cursor));
        continue;
      }
      final start = fullText.indexOf(text, cursor);
      if (start < 0) throw const FormatException('章节与原文不一致，请重新打开图书');
      final end = start + text.length;
      spans.add((start: start, end: end));
      cursor = end;
    }
    return spans;
  }

  static int _toGlobalOffset(
    int chapterIndex,
    int localOffset,
    List<({int start, int end})> spans,
  ) {
    if (spans.isEmpty) return 0;
    final clampedIndex = chapterIndex.clamp(0, spans.length - 1);
    final span = spans[clampedIndex];
    final clampedLocal = localOffset.clamp(0, span.end - span.start);
    return span.start + clampedLocal;
  }

  static ({int index, int offset}) _fromGlobalOffset(
    int globalOffset,
    List<({int start, int end})> spans,
  ) {
    if (spans.isEmpty) return (index: 0, offset: 0);
    for (var i = 0; i < spans.length; i++) {
      final span = spans[i];
      if (globalOffset <= span.end || i == spans.length - 1) {
        final local = (globalOffset - span.start).clamp(
          0,
          span.end - span.start,
        );
        return (index: i, offset: local);
      }
    }
    return (index: 0, offset: 0);
  }
}

class _ResplitMarks {
  _ResplitMarks(this.bookmarks, this.underlines);

  final ReaderBookmarkStore bookmarks;
  final ReaderUnderlineStore underlines;
  final bookmarkMoves = ReaderMarkMoves();
  final underlineMoves = ReaderMarkMoves();
  int migratedBookmarks = 0;
  int migratedUnderlines = 0;

  Future<void> prepare(
    ImportedBook old,
    ImportedBook updated,
    _TxtLayout Function(int) before,
    _TxtLayout Function(int) after,
    ({int index, int offset}) Function(int, int) mapPosition,
  ) async {
    final indices = {
      for (var i = 0; i < old.chapters.length; i++) old.chapters[i].itemId: i,
    };
    final marks = ReaderBookmarkStore.hiveReady
        ? await bookmarks.loadBook(old.id)
        : const <ReaderBookmark>[];
    for (final mark in marks) {
      final i = indices[mark.chapterId];
      if (i == null) continue;
      final next = mapPosition(i, mark.sourceOffset);
      final chapter = updated.chapters[next.index];
      final moved = ReaderBookmark.fromMap({
        ...mark.toMap(),
        'chapterId': chapter.itemId,
        if (mark.title == old.chapters[i].title) 'title': chapter.title,
        'sourceOffset': next.offset,
      })!;
      bookmarkMoves.add(mark.key, mark.toMap(), moved.key, moved.toMap());
      migratedBookmarks++;
    }

    // Keep notes that no longer fit in a single chapter off unrelated text.
    final revision = DateTime.now().microsecondsSinceEpoch;
    String unresolved(String id) => '$id:unresolved:$revision';
    final ranges = ReaderUnderlineStore.hiveReady
        ? await underlines.loadBookRanges(old.id)
        : const <ReaderRangeUnderline>[];
    for (final range in ranges) {
      final i = indices[range.chapterId];
      if (i == null) continue;
      // Old TXT versions stored raw offsets. Only fall back to a snippet
      // in the original chapter. Searching the new chapter could move a
      // selection that now spans two chapters to an unrelated duplicate.
      final offset = before(i).rangeStart(range.start, range.text);
      final next = offset == null ? null : mapPosition(i, offset);
      final resolved =
          next != null &&
          after(next.index).text.startsWith(range.text, next.offset);
      final moved = ReaderRangeUnderline.fromMap({
        ...range.toMap(),
        if (resolved) ...{
          'chapterId': updated.chapters[next.index].itemId,
          'start': next.offset,
          'end': next.offset + range.text.length,
        } else
          'chapterId': unresolved(range.chapterId),
      })!;
      underlineMoves.add(range.key, range.toMap(), moved.key, moved.toMap());
      if (resolved) migratedUnderlines++;
    }

    final lines = ReaderUnderlineStore.hiveReady
        ? await underlines.loadBook(old.id)
        : const <ReaderUnderline>[];
    for (final line in lines) {
      final i = indices[line.chapterId];
      if (i == null) continue;
      final source = before(i);
      final offset = source.paragraphStart(line.blockIndex, line.text);
      final next = offset == null ? null : mapPosition(i, offset);
      final block = next == null
          ? null
          : after(next.index).paragraphAt(next.offset, line.text);
      final moved = ReaderUnderline.fromMap({
        ...line.toMap(),
        if (block != null) ...{
          'chapterId': updated.chapters[next!.index].itemId,
          'blockIndex': block,
        } else
          'chapterId': unresolved(line.chapterId),
      })!;
      underlineMoves.add(line.key, line.toMap(), moved.key, moved.toMap());
      if (block != null) migratedUnderlines++;
    }
  }

  Future<void> apply() async {
    // Validate and write each box as a batch: one mark's destination may
    // still be another mark's source. The caller rolls back the files.
    if (!bookmarkMoves.isEmpty) await bookmarks.moveMarks(bookmarkMoves);
    try {
      if (!underlineMoves.isEmpty) await underlines.moveMarks(underlineMoves);
    } catch (_) {
      if (!bookmarkMoves.isEmpty) {
        await bookmarks.moveMarks(bookmarkMoves, undo: true);
      }
      rethrow;
    }
  }
}

/// The reader prepends a title and trims paragraphs, so its offsets are not
/// file offsets. Index only chapters containing a mark or the reading position.
class _TxtLayout {
  _TxtLayout(String raw, String title, bool removeTitle) {
    paragraphs = splitChapterParagraphs(
      raw,
      chapterTitle: removeTitle ? title : '',
    );
    text = [title, ...paragraphs].join('\n');
    final source = raw.replaceAll('\u00a0', ' ');
    final firstBreak = raw.indexOf('\n');
    var cursor =
        removeTitle &&
            firstBreak >= 0 &&
            raw.substring(0, firstBreak).trim() == title
        ? firstBreak + 1
        : 0;
    var offset = title.length + 1;
    for (final p in paragraphs) {
      final start = source.indexOf(p, cursor);
      if (start < 0) throw const FormatException('无法定位原文段落');
      _raw.add(start);
      _reader.add(offset);
      cursor = start + p.length;
      offset += p.length + 1;
    }
  }

  late final List<String> paragraphs;
  late final String text;
  final _raw = <int>[0];
  final _reader = <int>[0];

  int? rangeStart(int offset, String body) {
    if (body.isEmpty) return null;
    if (offset >= 0 && offset <= text.length && text.startsWith(body, offset)) {
      return offset;
    }
    final start = text.indexOf(body);
    return start < 0 || text.indexOf(body, start + 1) >= 0 ? null : start;
  }

  int? paragraphStart(int i, String body) =>
      i >= 0 && i < paragraphs.length && paragraphs[i] == body
      ? _reader[i + 1]
      : null;

  int? paragraphAt(int offset, String body) {
    final i = _reader.indexOf(offset) - 1;
    return i >= 0 && paragraphs[i] == body ? i : null;
  }

  int toRaw(int offset) => _translate(offset, _reader, _raw);
  int fromRaw(int offset) =>
      _translate(offset, _raw, _reader).clamp(0, text.length);

  int _translate(int offset, List<int> from, List<int> to) {
    var low = 0;
    var high = from.length;
    while (low + 1 < high) {
      final mid = (low + high) ~/ 2;
      if (from[mid] > offset) {
        high = mid;
      } else {
        low = mid;
      }
    }
    return to[low] + offset - from[low];
  }
}
