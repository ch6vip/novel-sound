import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_content_config.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/widgets/reader/reader_controls.dart';
import 'package:fqapp/widgets/reader/reader_classic_chrome.dart';
import 'package:fqapp/widgets/reader/reader_directory_sheet.dart';
import 'package:fqapp/widgets/reader/reader_epub_surface.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';

import 'support/fakes.dart';

void main() {
  tearDownAll(disposeReaderPortTestConfiguration);
  for (final mode in ['paged', 'replace', 'joined']) {
    final paged = mode == 'paged';
    final joined = mode == 'joined';
    testWidgets(
      paged ? 'EPUB 三引擎双向切换、重进与自动回退保留原文位置' : 'EPUB $mode 滚动切换保留页内位置，移动后按新进度恢复',
      (tester) async {
        setSingleChapterPrefs({
          'reader_page_mode': paged ? 'paged' : 'scroll',
          if (!paged) 'reader_scroll_chapter_mode': mode,
          'reader_column_mode': 'single',
        });
        await prepareReaderPortTestConfiguration(tester);
        final messenger = tester.binding.defaultBinaryMessenger;
        final prepared = <Map>[];
        late MethodChannel channel;
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
          call,
        ) async {
          if (call.method == 'create') {
            final args = call.arguments as Map;
            final current = channel = MethodChannel(
              'fqapp/reader_epub/${args['id']}',
            );
            messenger.setMockMethodCallHandler(current, (call) async {
              if (call.method == 'command' &&
                  call.arguments['name'] ==
                      (joined ? 'prepareWindow' : 'prepare')) {
                prepared.add(call.arguments as Map);
              }
              return null;
            });
            addTearDown(
              () => messenger.setMockMethodCallHandler(current, null),
            );
            return 1;
          }
          if (call.method == 'resize') return call.arguments;
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(
            SystemChannels.platform_views,
            null,
          ),
        );
        final store = ImportedBookStore.instance;
        final book = (await tester.runAsync(() async {
          final bytes = await buildEpubArchive(
            title: '三种排版',
            author: '测试',
            chapters: [
              if (paged)
                EpubExportChapter(id: 'intro', title: '序言', body: '翻到下一章。'),
              EpubExportChapter(
                id: 'one',
                title: '第一章',
                body: List.generate(180, (i) => '第$i段，窗外有雨，窗前有书。').join('\n'),
              ),
            ],
          );
          final result = await store.importBytes(
            fileName: 'position.epub',
            bytes: bytes,
          );
          if (paged) {
            // A valid publication may have no logical table of contents.
            final marker = File(
              '${result.directory}/epub-document-v2/publication.json',
            );
            final data = jsonDecode(await marker.readAsString()) as Map;
            data.remove('outline');
            await marker.writeAsString(jsonEncode(data));
          }
          return result;
        }))!;
        final chapterIndex = paged ? 1 : 0;
        final id = book.chapters[chapterIndex].itemId;
        final history = MemoryReaderStore(
          entry: {
            'id': book.id,
            'kind': 'book',
            'episode': chapterIndex,
            'chapterId': id,
            'positionVersion': 2,
            'textOffset': 487,
          },
        );
        Future<void> waitFor(bool Function() ready) async {
          for (var i = 0; i < 250 && !ready(); i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(ready(), isTrue);
          await pumpReaderAndSettle(tester);
        }

        Future<void> open() async {
          prepared.clear();
          await pumpReaderWidget(
            tester,
            MaterialApp(
              home: ReaderPage(
                bookId: book.id,
                title: book.title,
                chapters: book.chapters,
                startIndex: chapterIndex,
                localOnly: true,
                readerStore: history,
                chapterLoader: (chapter) =>
                    store.chapterText(book.id, chapter.itemId),
              ),
            ),
          );
          await waitFor(() => prepared.isNotEmpty);
        }

        ReaderEpubSurface surface() =>
            tester.widget<ReaderEpubSurface>(find.byType(ReaderEpubSurface));
        Future<void> event(String type, Map<String, dynamic> args) async {
          final current = surface();
          await messenger.handlePlatformMessage(
            channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('event', {
                'type': type,
                'docKey': current.docKey,
                'contentRevision': current.contentRevision,
                'section': current.sectionIndex,
                ...args,
              }),
            ),
            (_) {},
          );
          await tester.pump();
        }

        Future<void> page(int index, int start, int end) async {
          await event('position', {
            'offset': start,
            'endOffset': end,
            'pageIndex': index,
            'pageCount': 24,
            if (!paged) ...{
              'scroll': index * 300.0,
              'maxScroll': 7000.0,
              'viewportHeight': 600.0,
            },
          });
        }

        Future<void> checkHistory(int target) async {
          await tester.pump(const Duration(milliseconds: 650));
          await pumpReaderAndSettle(tester);
          expect(history.entry!['chapterId'], id);
          expect(history.entry!['episode'], chapterIndex);
          expect(history.entry!['textOffset'], target);
          expect(history.entry!['sourceTextLength'], greaterThan(target));
        }

        Future<void> openTool([
          ReaderBottomTool tool = ReaderBottomTool.content,
        ]) async {
          final rect = tester.getRect(find.byType(ReaderEpubSurface));
          await event('tap', {'x': rect.width / 2, 'y': rect.height / 2});
          await pumpReaderAndSettle(tester);
          final classic = find.byType(ReaderClassicControls);
          final select = classic.evaluate().isNotEmpty
              ? tester.widget<ReaderClassicControls>(classic).onToolSelected
              : tester
                    .widget<ReaderControls>(find.byType(ReaderControls))
                    .onToolSelected;
          select!(tool);
          await pumpReaderAndSettle(tester);
        }

        Future<void> choose(ReaderEpubEngine engine, int target) async {
          prepared.clear();
          final menu = find.byTooltip('切换阅读引擎');
          await tester.ensureVisible(menu);
          await tester.tap(menu);
          await pumpReaderAndSettle(tester);
          await tester.tap(find.text(engine.label).last);
          await pumpReaderAndSettle(tester);
          if (engine == ReaderEpubEngine.text) {
            if (!paged) {
              await waitFor(
                () => find.byType(ReaderEpubSurface).evaluate().isEmpty,
              );
              await checkHistory(target);
              return;
            }
            final pager = find.byType(ReaderPagedView);
            await waitFor(() => pager.evaluate().isNotEmpty);
            final view = tester.widget<ReaderPagedView>(pager);
            expect(
              view.pageIndex,
              view.layout.pageForOffset(
                view.layout.displayOffsetForSource(target),
              ),
            );
            await checkHistory(target);
          } else {
            await waitFor(() => prepared.isNotEmpty);
            expect(prepared.last['offset'], target);
            expect(surface().fluxPath != null, engine == ReaderEpubEngine.flux);
          }
        }

        await open();
        expect(prepared.last['offset'], 487);
        await page(2, 400, 600);
        await checkHistory(487);
        if (!paged) {
          final fraction = history.entry!['progress'];
          await openTool();
          await choose(ReaderEpubEngine.text, 487);
          expect(history.entry!['progress'], fraction);
          final scroller = joined
              ? tester
                    .widget<ReaderJoinedScroll>(find.byType(ReaderJoinedScroll))
                    .controller
              : tester
                    .widget<ListView>(
                      find.byKey(const ValueKey('reader-paragraph-list')),
                    )
                    .controller!;
          expect(scroller.offset, greaterThan(0));
          scroller.jumpTo(scroller.offset + 450);
          await tester.pump(const Duration(milliseconds: 650));
          await pumpReaderAndSettle(tester);
          final next = history.entry!['textOffset'] as int;
          expect(next, greaterThan(487));
          await choose(ReaderEpubEngine.web, next);
          if (joined) expect(prepared.last['anchor']['offset'], next);
          await page(4, next - 10, next + 200);
          await checkHistory(next);
          await tester.pumpWidget(const SizedBox.shrink());
          return;
        }
        await page(3, 600, 800);
        await openTool();
        final oldSurface = surface();
        await choose(ReaderEpubEngine.web, 600);
        await page(5, 560, 680);
        await page(5, 560, 680);
        oldSurface.onEvent!({
          'type': 'position',
          'docKey': oldSurface.docKey,
          'contentRevision': oldSurface.contentRevision,
          'section': oldSurface.sectionIndex,
          'offset': 800,
          'endOffset': 950,
          'pageIndex': 4,
          'pageCount': 24,
        });
        await checkHistory(600);
        await choose(ReaderEpubEngine.text, 600);
        await choose(ReaderEpubEngine.flux, 600);
        await page(3, 550, 750);
        await checkHistory(600);
        await choose(ReaderEpubEngine.text, 600);
        await choose(ReaderEpubEngine.web, 600);
        await page(4, 515, 640);
        await choose(ReaderEpubEngine.flux, 600);
        await page(6, 580, 710);
        await page(7, 710, 830);
        // Switch before the debounced history write, then close before first paint.
        await choose(ReaderEpubEngine.web, 710);
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpReaderAndSettle(tester);
        await open();
        expect(surface().fluxPath, isNull);
        expect(prepared.last['offset'], 710);
        await page(3, 600, 800);
        await checkHistory(710);
        // The bookmark is on the restored page. Its exact character must
        // replace the old pin even when the renderer reports no page turn.
        await openTool(ReaderBottomTool.catalog);
        await waitFor(
          () => find.byType(ReaderDirectorySheet).evaluate().isNotEmpty,
        );
        final directory = tester.widget<ReaderDirectorySheet>(
          find.byType(ReaderDirectorySheet),
        );
        expect(directory.epubOutline, isNull);
        directory.onBookmarkSelected!(
          ReaderBookmark(
            bookId: book.id,
            chapterId: id,
            title: '第一章',
            text: '窗前有书',
            sourceOffset: 655,
            createdAt: 1,
          ),
        );
        await pumpReaderAndSettle(tester);
        await page(3, 655, 800);
        await checkHistory(655);
        await openTool();
        await choose(ReaderEpubEngine.flux, 655);
        prepared.clear();
        await event('error', {'message': '主引擎失败'});
        await waitFor(() => prepared.isNotEmpty);
        expect(surface().fluxPath, isNull);
        expect(prepared.last['offset'], 655);
        await page(2, 580, 815);
        await event('error', {'message': '备用引擎失败'});
        await waitFor(() => find.byType(ReaderPagedView).evaluate().isNotEmpty);
        await checkHistory(655);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
