import 'dart:convert';
import 'dart:io';
import 'reader_style_store.dart';
import '../models/text_replacement_rule.dart';
import 'ai_reading/ai_controller.dart';
import 'text_replacement_store.dart';
import '../models/media_item.dart';
import 'api_client.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';
import 'legado_book_service.dart';
import 'legado_reader_bridge.dart';
import 'legado_reader_catalogue.dart';
import 'legado_source_store.dart';
import 'library_store.dart';
import 'media_history_store.dart';
import 'plugin_manager.dart';
import 'shuqi_reader_source.dart';
import 'system_tts.dart';

/// Reconstructs source adapters lazily: displaying the paused session does not
/// contact the book source, acquire focus, or start synthesis.
SystemTtsBook restoreNarrationBook(Map<String, dynamic> saved) {
  final id = saved['bookId'] as String;
  final chapterId = saved['chapterId'] as String;
  final chapters = [
    for (final raw in saved['chapters'] as List)
      if (raw is Map && raw['id'] is String && raw['title'] is String)
        Chapter(
          itemId: raw['id'] as String,
          title: raw['title'] as String,
          volumeName: raw['volume'] as String? ?? '',
        ),
  ];
  final index = chapters.indexWhere((c) => c.itemId == chapterId);
  if (id.isEmpty || index < 0) throw const FormatException('上次朗读章节已不可用');
  final metadata = saved['replacementContext'];
  final context = TextReplacementContext(
    bookId: id,
    bookTitle: saved['title'] as String? ?? '',
    bookSource: metadata is Map ? metadata['bookSource'] as String? ?? '' : '',
    bookSourceName: metadata is Map
        ? metadata['bookSourceName'] as String? ?? ''
        : '',
    bookSourceUrl: metadata is Map
        ? metadata['bookSourceUrl'] as String? ?? ''
        : '',
    bookAuthor: metadata is Map ? metadata['bookAuthor'] as String? ?? '' : '',
  );
  final stored = TextReplacementStore.instance.snapshot;
  final snapshot =
      ReaderStyleStore.instance.book(id).flag('useReplaceRule', true)
      ? stored
      : TextReplacementSnapshot(
          enabled: false,
          rules: stored.rules,
          revision: stored.revision,
        );
  return SystemTtsBook(
    bookId: id,
    title: saved['title'] as String? ?? '',
    coverUrl: saved['cover'] as String? ?? '',
    chapters: chapters,
    startIndex: index,
    startOffset: saved['offset'] as int,
    initialContent: ChapterContent.fromCacheText(saved['content'] as String),
    localOnly: saved['localOnly'] == true,
    replacementContext: context,
    replacementSnapshot: snapshot,
    displayResolver: (content, chapter) async {
      final view = await AiReadingController.instance.viewFor(
        bookId: id,
        chapterId: chapter.itemId,
        chapterTitle: chapter.title,
        content: content,
        customSnapshot: snapshot,
        replacementContext: context,
        replacementTarget: TextReplacementTarget.tts,
        recordStatus: false,
      );
      return view.composition.replacement;
    },
    textLoader: (chapter) async {
      final nativePlan = saved['nativePlan'];
      if (nativePlan is String) {
        final manifest =
            jsonDecode(await File('$nativePlan/manifest.json').readAsString())
                as Map;
        final number = (manifest['chapters'] as List).indexWhere(
          (c) => c['id'] == chapter.itemId,
        );
        if (number < 0) throw StateError('原生朗读计划中没有此章');
        final data =
            jsonDecode(await File('$nativePlan/$number.json').readAsString())
                as Map;
        return data['sourceContent'] as String? ?? data['text'] as String;
      }
      if (ImportedBookStore.isLocalBookId(id)) {
        return ImportedBookStore.instance.chapterText(id, chapter.itemId);
      }
      if (saved['localOnly'] == true) throw StateError('本地章节不可用，请重新下载');
      final shuqi = shuqiBookIdFromReaderId(id);
      if (shuqi != null) return loadShuqiChapter(shuqi, chapter);
      if (LegadoReaderBridge.isLegadoBookId(id)) {
        await LegadoSourceStore.instance.init();
        final book = await LegadoReaderBridge.loadRememberedBook(id);
        final source = book == null
            ? null
            : LegadoSourceStore.instance.findByUrl(book.sourceUrl);
        if (book == null || source == null || !source.enabled) {
          throw StateError('原书源已删除或禁用，请从书架重新打开');
        }
        final service = LegadoBookService.instance;
        return LegadoBookService.withSession(source, () async {
          final catalogue = LegadoReaderCatalogue(
            await service.toc(source, book),
          );
          if (catalogue.chapterFor(chapter.itemId) == null) {
            throw StateError('原章节已移除');
          }
          return catalogue.load(source, book, chapter, service, forCache: true);
        });
      }
      if (id.contains(':')) {
        final entry = await LibraryStore.instance.historyEntry(id);
        if (entry == null) throw StateError('原书源记录不可用');
        final plugin = PluginManager.instance.resolvePluginForItemSource(
          historySource(entry),
        );
        if (plugin == null) throw StateError('原书源插件不可用');
        final content = await PluginManager.instance.content(
          plugin,
          historyContentId(entry),
          chapter.itemId,
        );
        return ChapterContent.fromPlainText(
          content.paragraphs.join('\n'),
        ).toCacheText();
      }
      return (await ApiClient.instance.chapterContent(
        chapter.itemId,
      )).toCacheText();
    },
  );
}
