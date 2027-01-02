import 'chapter_text_formatter.dart';
import 'character_portrait_look.dart';
import 'imported_book_store.dart';
import 'reader_chapter_order.dart';
import 'system_tts.dart';

/// Shared with the storyboard browser. Do not invoke online loaders here.
Future<ChapterContent?> cachedNarrationChapter(
  SystemTtsBook book,
  String physicalId,
) async {
  if (physicalId == book.initialChapterId) return book.initialContent;
  final raw = await book.cache?.read(
    bookId: book.bookId,
    chapterId: physicalId,
  );
  if (raw != null) return ChapterContent.fromCacheText(raw);
  if (ImportedBookStore.isLocalBookId(book.bookId) && book.textLoader != null) {
    final match = book.chapters
        .where((c) => c.itemId == physicalId)
        .firstOrNull;
    if (match != null) {
      return ChapterContent.fromCacheText(await book.textLoader!(match));
    }
  }
  return null;
}

Future<List<PortraitNeighbor>> localPortraitNeighbors(
  SystemTtsBook book,
  String chapterId,
  int index, {
  Future<ChapterContent?> Function(String)? readLocal,
}) async {
  final chapters = book.chapters;
  if (index < 0 || index >= chapters.length) return const [];
  final current = chapters[index];
  final reversed = ReaderChapterOrder.instance.isReversed(book.bookId);
  final outline = book.outline?.ordered(reversed);
  Future<ChapterContent?> read(String id) =>
      readLocal?.call(id) ?? cachedNarrationChapter(book, id);
  final result = <PortraitNeighbor>[];
  if (outline == null || outline.section(index).isEmpty) {
    if (current.itemId != chapterId) return const [];
    for (final step in [-1, 1]) {
      final i = index + (reversed ? -step : step);
      if (i < 0 || i >= chapters.length) continue;
      final item = chapters[i];
      final raw = await read(item.itemId);
      if (raw == null) continue;
      final lines = raw
          .withoutLeadingTitle(item.title)
          .blocks
          .whereType<ChapterParagraph>()
          .map((b) => b.text);
      result.add((relative: step, title: item.title, text: lines.join('\n')));
    }
    return result;
  }
  final active = outline
      .section(index)
      .where(
        (n) =>
            n.sectionIndex == index &&
            chapterId == '${current.itemId}@${n.start}',
      )
      .singleOrNull;
  if (active == null) return const [];
  final ordinal = outline.readableIndex(active);
  if (ordinal < 0) return const [];
  for (final step in [-1, 1]) {
    final i = ordinal + step;
    if (i < 0 || i >= outline.readable.length) continue;
    final node = outline.readable[i];
    final section = node.sectionIndex!;
    final lines = <String>[];
    var complete = true;
    for (final part in [section, ...node.continuations]) {
      if (part < 0 || part >= chapters.length) {
        complete = false;
        break;
      }
      final item = chapters[part];
      final raw = await read(item.itemId);
      if (raw == null) {
        complete = false;
        break;
      }
      final start = part == section ? node.start! : 0;
      final end = part == section ? node.end : null;
      if (start < 0 ||
          end != null && end <= start ||
          part == index &&
              (step < 0
                  ? (end == null || end > active.start!)
                  : (active.end == null || active.end! > start))) {
        complete = false;
        break;
      }
      final omitted = raw.leadingTitleIndex(item.title, exactOnly: true);
      var cursor = item.title.length;
      for (final (j, block) in raw.blocks.indexed) {
        if (j == omitted) continue;
        if (cursor != 0) cursor++;
        final from = cursor;
        cursor += block.readerText.length;
        if (block is! ChapterParagraph ||
            cursor <= start ||
            end != null && from >= end) {
          continue;
        }
        lines.add(
          block.text.substring(
            (start - from).clamp(0, block.text.length),
            ((end ?? cursor) - from).clamp(0, block.text.length),
          ),
        );
      }
      if (end != null && end > cursor) {
        complete = false;
        break;
      }
    }
    if (complete) {
      result.add((relative: step, title: node.label, text: lines.join('\n')));
    }
  }
  return result;
}
