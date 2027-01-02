part of '../pages/audio_page.dart';

/// A preparation failure that can be shown without exposing backend details.
class AudioReadAloudUnavailable implements Exception {
  const AudioReadAloudUnavailable(this.message);
  final String message;

  @override
  String toString() => message;
}

class AudioReadAloudPreparation {
  const AudioReadAloudPreparation({
    required this.book,
    required this.mapping,
    this.notice,
  });

  final SystemTtsBook book;
  final AudioReadAloudMapping mapping;
  final String? notice;
}

/// Maps source coordinates, never elapsed-time percentages, between modes.
class AudioReadAloudMapping {
  const AudioReadAloudMapping({
    required this.audioChapterId,
    required this.track,
    required this.checkpoint,
  });

  final String audioChapterId;
  final AudioTimeTrack track;
  final Duration checkpoint;

  ({String chapterId, Duration position})? positionFor(SystemTtsPlayback tts) {
    final anchor = tts.sourceAnchor;
    if (anchor == null) return null;
    final chapter = tts.chapter;
    final position = audioReadAloudPositionForSource(
      content: anchor.content,
      chapterTitle: chapter.title,
      sourceOffset: anchor.offset,
      novelChapterId: chapter.itemId,
      track: track,
    );
    if (position == null) return null;
    final point = track.pointAt(position);
    // A single sync range can cover several paragraphs. Returning its start
    // would rewind even a paused round trip. Keep the more precise timestamp
    // until speech moves to a different range.
    final sameRange =
        point != null &&
        point == track.pointAt(checkpoint) &&
        (point.audioItemId.isEmpty || point.audioItemId == audioChapterId) &&
        (point.endTime == null || checkpoint.inMilliseconds < point.endTime!);
    return (
      chapterId: point?.audioItemId.isNotEmpty == true
          ? point!.audioItemId
          : audioChapterId,
      position: sameRange ? checkpoint : position,
    );
  }
}

/// Resolves an audio paragraph against the transformed TTS text. Marked
/// paragraph ids take precedence. Unmarked text uses the documented zero-based
/// body ordinal, without counting headings or illustrations as speech.
int? audioReadAloudStartOffset({
  required TextReplacementResult display,
  required String chapterTitle,
  required AudioSyncPoint point,
}) {
  if (!point.isBody) return 0;
  final body = display.source.readingBody(chapterTitle);
  final hasIds = body.blocks.whereType<ChapterParagraph>().any(
    (block) => block.paraIndex != null,
  );
  var spokenStart = systemTtsTitlePrefixLength(
    chapterTitle,
    display.bodyBlocks(chapterTitle),
  );
  var ordinal = 0;
  for (final (index, block) in body.blocks.indexed) {
    if (block is! ChapterParagraph) continue;
    final originalIndex = body.sourceIndex(index);
    if (originalIndex >= display.content.blocks.length) return null;
    final shown = display.content.blocks[originalIndex];
    if (shown is! ChapterParagraph) return null;
    final matches = hasIds
        ? block.paraIndex == point.startPara
        : ordinal == point.startPara;
    if (matches) {
      var sourceOffset = point.startParaOff;
      if (point.hasElementCoordinate) {
        for (final span in block.blkSpans) {
          if (span.elementIndex != point.startElementIndex) continue;
          sourceOffset =
              span.start + point.startElementOffset!.clamp(0, span.length);
          break;
        }
      }
      if (sourceOffset < 0 || sourceOffset > block.text.length) return null;
      final mapped = display.paragraphMaps[originalIndex]?.toDisplay(
        sourceOffset,
        bias: TextBoundaryBias.start,
      );
      return spokenStart + (mapped ?? sourceOffset).clamp(0, shown.text.length);
    }
    spokenStart += shown.text.length + 1;
    ordinal++;
  }
  return null;
}

/// Converts a TTS source range back to an existing recording's exact point.
/// The chapter id is mandatory because one recording can span several chapters
/// whose paragraph ids overlap.
Duration? audioReadAloudPositionForSource({
  required ChapterContent content,
  required String chapterTitle,
  required int sourceOffset,
  required String novelChapterId,
  required AudioTimeTrack track,
}) {
  if (sourceOffset < 0 || novelChapterId.isEmpty || track.isEmpty) return null;
  final body = content.readingBody(chapterTitle);
  var start = chapterTitle.isEmpty ? 0 : chapterTitle.length + 1;
  var ordinal = 0;
  for (final (index, block) in body.blocks.indexed) {
    start += body.sourceGapBefore(index);
    final end = start + block.readerText.length;
    if (block is ChapterParagraph) {
      if (sourceOffset >= start && sourceOffset < end) {
        final ms = startMsForTextAnchor(
          track,
          novelChapterId: novelChapterId,
          paraIndex: block.paraIndex ?? ordinal,
          offset: sourceOffset - start,
        );
        return ms == null ? null : Duration(milliseconds: ms);
      }
      ordinal++;
    }
    start = end + 1;
  }
  return null;
}

extension _AudioReadAloudBookPreparation on _AudioPlaybackController {
  /// Loads the complete initial body before the caller transfers ownership.
  /// Everything captured by the resulting book belongs to data sources, so it
  /// can keep reading after the listening page and its controller are retired.
  Future<AudioReadAloudPreparation> prepareReadAloudBook() async {
    if (_closed || _chapters.isEmpty) {
      throw const AudioReadAloudUnavailable('当前听书已结束，请重新打开');
    }
    if (request.pluginMedia != null) {
      throw const AudioReadAloudUnavailable('该内容源暂不支持正文朗读');
    }
    final audioChapter = _chapters[_index];
    final track = _timeTrack;
    final position = _resumePosition;
    final point = track.pointAt(position);
    final recording = _mode == 'narrator';
    final novel = _extras.tones.relatedNovel;
    final bookId = recording ? _linkedNovelBookId : _bookId;
    if (bookId == null || bookId.isEmpty) {
      throw const AudioReadAloudUnavailable('该听书版本暂无关联原著，无法朗读');
    }
    final chapterId = recording
        ? (point == null
              ? (track.novelItemId.isNotEmpty
                    ? track.novelItemId
                    : track.textItemId)
              : textChapterForPoint(track, point))
        : audioChapter.itemId;
    if (chapterId.isEmpty) {
      throw const AudioReadAloudUnavailable('暂无原著章节映射，请从原著阅读页开启朗读');
    }
    final title = recording && novel?.title.isNotEmpty == true
        ? novel!.title
        : _title;
    final cover = recording && novel?.cover.isNotEmpty == true
        ? novel!.cover
        : _cover;
    final injectedLoader = request.contentLoader;
    final directoryLoader = request.directoryLoader;
    final offline = _offline;
    final cache = request.offlineTextCache;
    final historyStore = request.historyStore;
    final ownChapters = List<Chapter>.unmodifiable(_sourceChapters);
    final sourceBookId = _bookId;
    try {
      final chapters = bookId == sourceBookId
          ? ownChapters
          : directoryLoader != null
          ? await directoryLoader(bookId)
          : offline
          ? throw const AudioReadAloudUnavailable('离线数据中没有关联原著目录')
          : await loadBookDirectory(bookId);
      final index = chapters.indexWhere(
        (chapter) => chapter.itemId == chapterId,
      );
      if (index < 0) {
        throw const AudioReadAloudUnavailable('原著目录中找不到当前章节，请从原著阅读页开启朗读');
      }
      await ReaderStyleStore.instance.load();
      final replacementStore = TextReplacementStore.instance;
      await replacementStore.load();
      final stored = replacementStore.snapshot;
      final snapshot =
          ReaderStyleStore.instance.book(bookId).flag('useReplaceRule', true)
          ? stored
          : TextReplacementSnapshot(
              enabled: false,
              rules: stored.rules,
              revision: stored.revision,
            );
      final context = bookReplacementContext(bookId: bookId, bookTitle: title);
      Future<ChapterContent> load(Chapter chapter) async {
        final edit = ReaderStyleStore.instance.chapterContentEdit(
          bookId,
          chapter.itemId,
        );
        if (edit != null) return ChapterContent.fromCacheText(edit);
        if (injectedLoader != null) return injectedLoader(chapter.itemId);
        final cached = await (cache ?? ChapterCacheStore.instance).read(
          bookId: bookId,
          chapterId: chapter.itemId,
        );
        if (cached != null) {
          final content = ChapterContent.fromCacheText(cached);
          if (!content.withoutLeadingTitle(chapter.title).isEmpty) {
            return content;
          }
        }
        if (offline) {
          throw const AudioReadAloudUnavailable('当前章节没有离线正文，请联网下载后重试');
        }
        return ApiClient.instance.chapterContent(
          chapter.itemId,
          chapterTitle: chapter.title,
        );
      }

      Future<TextReplacementResult> display(
        ChapterContent content,
        Chapter chapter,
      ) async {
        final view = await AiReadingController.instance.viewFor(
          bookId: bookId,
          chapterId: chapter.itemId,
          chapterTitle: chapter.title,
          content: content,
          customSnapshot: snapshot,
          replacementContext: context,
          replacementTarget: TextReplacementTarget.tts,
          recordStatus: false,
        );
        return view.composition.replacement;
      }

      final chapter = chapters[index];
      final initial = await load(chapter);
      final transformed = await display(initial, chapter);
      if (!transformed
          .bodyBlocks(chapter.title)
          .whereType<ChapterParagraph>()
          .any((block) => block.text.trim().isNotEmpty)) {
        throw const AudioReadAloudUnavailable('当前章节暂无可朗读正文');
      }
      final applies =
          point != null && textChapterForPoint(track, point) == chapterId;
      final offset = applies
          ? audioReadAloudStartOffset(
              display: transformed,
              chapterTitle: chapter.title,
              point: point,
            )
          : null;
      final book = SystemTtsBook(
        bookId: bookId,
        title: title,
        coverUrl: cover,
        chapters: chapters,
        startIndex: index,
        initialContent: initial,
        startOffset: offset ?? 0,
        localOnly: offline || injectedLoader != null,
        textLoader: (chapter) async => (await load(chapter)).toCacheText(),
        refreshLoader: (chapter, request) async {
          if (offline || injectedLoader != null) return load(chapter);
          final content = await ApiClient.instance.withCancellation(
            request,
            () => ApiClient.instance.chapterContent(
              chapter.itemId,
              chapterTitle: chapter.title,
            ),
          );
          if (request.isCancelled) throw BackendRequestAborted('已停止朗读');
          final edit = ReaderStyleStore.instance.chapterContentEdit(
            bookId,
            chapter.itemId,
          );
          if (edit != null) return ChapterContent.fromCacheText(edit);
          if (!content.withoutLeadingTitle(chapter.title).isEmpty) {
            await (cache ?? ChapterCacheStore.instance).write(
              bookId: bookId,
              chapterId: chapter.itemId,
              title: chapter.title,
              text: content.toCacheText(),
            );
          }
          return content;
        },
        cache: cache,
        historyStore: historyStore,
        replacementStore: replacementStore,
        replacementSnapshot: snapshot,
        replacementContext: context,
        displayResolver: display,
      );
      return AudioReadAloudPreparation(
        book: book,
        mapping: AudioReadAloudMapping(
          checkpoint: position,
          audioChapterId: audioChapter.itemId,
          track: track,
        ),
        notice: offset == null ? '暂无逐句映射，将从本章开头朗读' : null,
      );
    } on AudioReadAloudUnavailable {
      rethrow;
    } catch (error, stack) {
      AppLog.w('audio', '朗读正文准备失败', error: error, stack: stack);
      throw const AudioReadAloudUnavailable('暂时无法加载朗读正文，请稍后重试');
    }
  }
}
