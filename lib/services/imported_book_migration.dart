part of 'imported_book_store.dart';

Future<String> _readBody(Directory directory, ImportedBook book, int index) =>
    File(
      [directory.path, book._chapterFiles[index]].join(Platform.pathSeparator),
    ).readAsString();

/// A paragraph edit is persisted as an entire chapter. Reapply only the edits
/// that can be proven to refer to the same paragraphs in the updated source.
({String? edit, bool conflict}) _mergeEdit(
  String old,
  String edit,
  String revised,
) {
  if (old == revised) return (edit: edit, conflict: false);
  final original = ChapterContent.fromCacheText(old).blocks;
  final local = ChapterContent.fromCacheText(edit).blocks;
  final source = ChapterContent.fromCacheText(revised);
  if (original.length != local.length) return (edit: null, conflict: true);

  final merged = source.blocks.toList();
  var changed = false;
  var conflict = false;
  final index = _paragraphIndex(source.blocks);
  final before = _paragraphIndex(original);
  for (var i = 0; i < original.length; i++) {
    final base = original[i];
    final patch = local[i];
    if (base.readerText == patch.readerText) continue;
    if (base is! ChapterParagraph || patch is! ChapterParagraph) {
      conflict = true;
      continue;
    }
    final target = index[base.text];
    if (target == null || before[base.text] != i) {
      // The original file may already contain this correction.
      final alreadyApplied =
          !index.containsKey(base.text) &&
          before[base.text] == i &&
          !before.containsKey(patch.text) &&
          index[patch.text] != null;
      if (!alreadyApplied &&
          (original.length != merged.length ||
              merged[i].readerText != patch.text)) {
        conflict = true;
      }
      continue;
    }
    final p = source.blocks[target] as ChapterParagraph;
    merged[target] = ChapterParagraph(
      patch.text,
      paraIndex: p.paraIndex,
      isImageCaption: p.isImageCaption,
    );
    changed = true;
  }
  final snapshot = changed
      ? ChapterContent(
          blocks: merged,
          illustrationsChecked: source.illustrationsChecked,
          paragraphIdsChecked: source.paragraphIdsChecked,
          timelineChecked: source.timelineChecked,
          blockTypesChecked: source.blockTypesChecked,
        ).toCacheText()
      : null;
  return (edit: snapshot, conflict: conflict);
}

Map<String, int?> _paragraphIndex(List<ChapterBlock> blocks) {
  final index = <String, int?>{};
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    if (block is ChapterParagraph) {
      index.update(block.text, (_) => null, ifAbsent: () => i);
    }
  }
  return index;
}

class _BookMigration {
  _BookMigration(this.previous, this.next);

  final ImportedBook previous;
  final ImportedBook next;
  late final positions = {
    for (var i = 0; i < next.chapters.length; i++) next.chapters[i].itemId: i,
  };
  final styles = ReaderStyleStore.instance;
  final bookmarks = ReaderBookmarkStore.instance;
  final underlines = ReaderUnderlineStore.instance;
  final bookmarkMoves = ReaderMarkMoves();
  final underlineMoves = ReaderMarkMoves();
  late final Map<String, dynamic> oldEdits;
  late final Map<String, dynamic> newEdits;

  Map<String, dynamic> _edits() {
    final raw = styles.book(next.id).values['chapterContentEdits'];
    return raw is Map ? Map<String, dynamic>.from(raw) : {};
  }

  static Future<_BookMigration> prepare(
    _Refresh refresh,
    ImportedBook next,
    Directory staging,
  ) async {
    final previous = refresh.previous;
    final plan = _BookMigration(previous, next);
    await plan.styles.load();
    plan.oldEdits = plan._edits();
    plan.newEdits = {...plan.oldEdits};
    if (plan.oldEdits.isEmpty) return plan;
    var conflicts = 0;
    for (var i = 0; i < previous.chapters.length; i++) {
      final id = previous.chapters[i].itemId;
      final edit = plan.oldEdits[id];
      if (edit is! String) continue;
      plan.newEdits.remove(id);
      final target = plan.positions[id];
      if (target == null) {
        conflicts++;
        continue;
      }
      final merged = _mergeEdit(
        await _readBody(Directory(previous.directory), previous, i),
        edit,
        await _readBody(staging, next, target),
      );
      if (merged.conflict) conflicts++;
      if (merged.edit != null) plan.newEdits[id] = merged.edit;
    }
    if (conflicts > 0 &&
        await refresh.confirmEditConflicts?.call(conflicts) != true) {
      throw _UpdateCancelled();
    }
    return plan;
  }

  Future<void> apply(Directory backup) async {
    final id = next.id;
    final history = ReaderHistory(LibraryStore.instance);
    final saved = LibraryStore.instance.isInitialized && next.format != 'pdf'
        ? await history.bookResume(id, previous.chapters)
        : null;
    final marks = ReaderBookmarkStore.hiveReady
        ? await bookmarks.loadBook(id)
        : const <ReaderBookmark>[];
    final lines = ReaderUnderlineStore.hiveReady
        ? await underlines.loadBook(id)
        : const <ReaderUnderline>[];
    final ranges = ReaderUnderlineStore.hiveReady
        ? await underlines.loadBookRanges(id)
        : const <ReaderRangeUnderline>[];
    final interested = {
      for (final mark in marks) mark.chapterId,
      for (final line in lines) line.chapterId,
      for (final range in ranges) range.chapterId,
      if (saved != null) previous.chapters[saved.index].itemId,
    };
    Map<String, dynamic>? resume;
    final removeTitle = styles.book(id).flag('removeSameTitle', true);
    for (
      var i = 0;
      i < previous.chapters.length && interested.isNotEmpty;
      i++
    ) {
      final chapter = previous.chapters[i];
      final key = chapter.itemId;
      if (!interested.remove(key)) continue;
      final target = positions[key];
      // Old marks stay attached to the missing ID.
      if (target == null) continue;
      final oldText =
          oldEdits[key] as String? ?? await _readBody(backup, previous, i);
      final newText =
          newEdits[key] as String? ??
          await _readBody(Directory(next.directory), next, target);
      final old = _ReadingText(chapter.title, oldText, removeTitle);
      final revised = _ReadingText(
        next.chapters[target].title,
        newText,
        removeTitle,
      );
      final change = _ChapterChange(old, revised);
      if (old.text != revised.text) {
        for (final mark in marks.where((m) => m.chapterId == key)) {
          change.bookmark(mark, bookmarkMoves);
        }
        for (final line in lines.where((m) => m.chapterId == key)) {
          change.paragraph(line, underlineMoves);
        }
        for (final range in ranges.where((m) => m.chapterId == key)) {
          change.range(range, underlineMoves);
        }
      }
      if (saved != null && saved.index == i) {
        final record = saved.history;
        final offset = record['textOffset'];
        final mapped = offset is int ? change.offset(offset) ?? 0 : 0;
        final order = ReaderChapterOrder.instance;
        await order.load();
        final index = order.isReversed(id)
            ? next.chapters.length - 1 - target
            : target;
        resume = {
          ...record,
          'chapterId': key,
          'episode': index,
          'chapterCount': next.chapters.length,
          if (record.containsKey('chapterTitle')) 'chapterTitle': chapter.title,
          if (offset is int) ...{
            'textOffset': mapped,
            'sourceTextLength': revised.text.length,
            'positionVersion': 2,
          },
          'progress':
              (index + mapped / max(1, revised.text.length)) /
              next.chapters.length,
        };
      }
    }
    if (!mapEquals(oldEdits, _edits())) throw StateError('本机正文已变更，请重试');
    final editsChanged = !mapEquals(oldEdits, newEdits);
    var movedMarks = false;
    var movedLines = false;
    var savingEdits = false;
    try {
      if (!bookmarkMoves.isEmpty) {
        await bookmarks.moveMarks(bookmarkMoves);
        movedMarks = true;
      }
      if (!underlineMoves.isEmpty) {
        await underlines.moveMarks(underlineMoves);
        movedLines = true;
      }
      if (editsChanged) {
        savingEdits = true;
        await styles.updateBook(id, {'chapterContentEdits': newEdits});
      }
      if (resume != null && saved != null) {
        await LibraryStore.instance.migrateBookHistory(
          id,
          saved.history,
          resume,
        );
      }
    } catch (_) {
      await Future.wait([
        if (movedMarks) bookmarks.moveMarks(bookmarkMoves, undo: true),
        if (movedLines) underlines.moveMarks(underlineMoves, undo: true),
        if (savingEdits)
          styles.updateBook(id, {'chapterContentEdits': oldEdits}),
      ]);
      rethrow;
    }
  }
}

class _ReadingText {
  _ReadingText(String title, String raw, bool removeTitle) {
    final content = ChapterContent.fromCacheText(raw);
    blocks =
        (removeTitle ? content.withoutLeadingTitle(title) : content).blocks;
    text = [
      if (title.isNotEmpty) title,
      for (final block in blocks) block.readerText,
    ].join('\n');
  }

  late final List<ChapterBlock> blocks;
  late final String text;
  late final paragraphs = _paragraphIndex(blocks);
}

class _ChapterChange {
  _ChapterChange(this.old, this.revised);

  final _ReadingText old;
  final _ReadingText revised;

  // Source offsets include the heading and block separators. A bookmark's
  // displayed excerpt can be shortened or formatted and is not an anchor.
  int? offset(int start, [int? end]) {
    final stop = end ?? start;
    if (start < 0 || stop < start || stop > old.text.length) return null;
    if (old.text == revised.text) return start;
    if (start == 0 && end == null) return 0;
    int? locate(int left, int right) {
      final part = old.text.substring(left, right);
      if (part.isEmpty) return null;
      final found = revised.text.indexOf(part);
      if (found < 0 ||
          revised.text.indexOf(part, found + 1) >= 0 ||
          old.text.indexOf(part) != left ||
          old.text.indexOf(part, left + 1) >= 0) {
        return null;
      }
      return found + start - left;
    }

    if (end != null) {
      final exact = locate(start, stop);
      if (exact != null) return exact;
    }
    for (final width in [64, 24, 8, 4]) {
      final left = max(0, start - width);
      final right = min(old.text.length, stop + width);
      final found = locate(left, right);
      if (found != null) return found;
      final following = locate(start, right);
      if (following != null) return following;
      final preceding = locate(left, stop);
      if (preceding != null) return preceding;
    }
    return null;
  }

  // Keep notes on an unresolvable mark without showing it on unrelated text.
  String _unresolved(String key) =>
      '$key:unresolved:${DateTime.now().microsecondsSinceEpoch}';

  void bookmark(ReaderBookmark mark, ReaderMarkMoves moves) {
    final mapped = offset(mark.sourceOffset);
    final moved = ReaderBookmark.fromMap({
      ...mark.toMap(),
      'sourceOffset': ?mapped,
      if (mapped == null) 'chapterId': _unresolved(mark.chapterId),
    })!;
    moves.add(mark.key, mark.toMap(), moved.key, moved.toMap());
  }

  void paragraph(ReaderUnderline line, ReaderMarkMoves moves) {
    // Removing one of two identical paragraphs does not tell us which
    // instance survived. Keep its note detached if either side is ambiguous.
    final target = old.paragraphs[line.text] == null
        ? null
        : revised.paragraphs[line.text];
    final block = target == null
        ? null
        : revised.blocks[target] as ChapterParagraph;
    final moved = ReaderUnderline.fromMap({
      ...line.toMap(),
      if (block != null) ...{
        'blockIndex': target,
        'paraIndex': block.paraIndex,
      } else
        'chapterId': _unresolved(line.chapterId),
    })!;
    moves.add(line.key, line.toMap(), moved.key, moved.toMap());
  }

  void range(ReaderRangeUnderline range, ReaderMarkMoves moves) {
    final mapped = offset(range.start, range.end);
    final moved = ReaderRangeUnderline.fromMap({
      ...range.toMap(),
      if (mapped != null) ...{
        'start': mapped,
        'end': mapped + range.end - range.start,
      } else
        'chapterId': _unresolved(range.chapterId),
    })!;
    moves.add(range.key, range.toMap(), moved.key, moved.toMap());
  }
}
