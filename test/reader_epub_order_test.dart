import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_chapter_order.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_epub_surface.dart';
import 'package:fqapp/widgets/reader/reader_page_curl.dart';
import 'package:fqapp/widgets/reader/reader_status_bar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

Uint8List _book() {
  final bodies = {
    'titlepage': '<h1>扉页</h1>',
    'empty': '<h1>目录顺序</h1>',
    'middle': '<h1>乙章</h1>${'<p>乙章正文</p>' * 36}',
    'last': '<h1>丙章</h1><p>丙章正文</p>',
  };
  final archive = Archive()
    ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
    ..addFile(
      ArchiveFile.string(
        'META-INF/container.xml',
        '<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
      ),
    )
    ..addFile(
      ArchiveFile.string('OEBPS/content.opf', '''
      <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <metadata><dc:title>目录顺序</dc:title></metadata>
        <manifest>${bodies.keys.map((id) => '<item id="$id" href="$id.xhtml" media-type="application/xhtml+xml"/>').join()}</manifest>
        <spine>${bodies.keys.map((id) => '<itemref idref="$id"/>').join()}</spine>
      </package>'''),
    );
  for (final entry in bodies.entries) {
    archive.addFile(
      ArchiveFile.string(
        'OEBPS/${entry.key}.xhtml',
        '<html><body>${entry.value}</body></html>',
      ),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  tearDownAll(disposeReaderPortTestConfiguration);
  for (final mode in ['scroll', 'paged']) {
    testWidgets(
      'Android EPUB $mode keeps menu viewport and reversed neighbors stable',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_page_mode': mode,
          'reader_scroll_chapter_mode': 'joined',
        });
        await (await ReaderPreferences.load())
            .copyWith(showSystemNavigationBar: false)
            .save();
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        await prepareReaderPortTestConfiguration(tester);
        final commands = <Map>[];
        var resizes = 0;
        late String channelName;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
          call,
        ) async {
          final arguments = call.arguments as Map;
          if (call.method == 'create') {
            channelName = 'fqapp/reader_epub/${arguments["id"]}';
            messenger.setMockMethodCallHandler(MethodChannel(channelName), (
              call,
            ) async {
              if (call.method == 'command') {
                commands.add(call.arguments as Map);
              }
              return null;
            });
            return 1;
          }
          if (call.method == 'resize') {
            resizes++;
            return {'width': arguments['width'], 'height': arguments['height']};
          }
          return null;
        });
        Future<void> event(Map<String, dynamic> data) async {
          await messenger.handlePlatformMessage(
            channelName,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('event', data),
            ),
            (_) {},
          );
        }

        Future<void> fold(List<Object>? edges) async {
          await messenger.handlePlatformMessage(
            channelName,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('curl', edges),
            ),
            (_) {},
          );
          await tester.pump();
        }

        final store = ImportedBookStore.instance;
        final book = (await tester.runAsync(
          () => store.importBytes(fileName: 'order.epub', bytes: _book()),
        ))!;
        final ids = book.chapters.map((c) => c.itemId).toList();
        final history = MemoryReaderStore(
          entry: {
            'kind': 'book',
            'chapterId': ids[1],
            'episode': 1,
            'textOffset': 4,
            'positionVersion': 2,
          },
        );
        final order = ReaderChapterOrder.instance;
        await order.setReversed(book.id, false);
        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: ReaderPage(
              bookId: book.id,
              title: book.title,
              chapters: book.chapters,
              startIndex: 1,
              localOnly: true,
              chapterLoader: (chapter) async =>
                  store.chapterText(book.id, chapter.itemId),
              readerStore: history,
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        final joined = mode == 'scroll';
        String key(int i) => '${book.id}:${ids[i]}';
        Future<Map> waitForPreparation() async {
          // Projecting chapters reads files after the old native page has
          // finished painting. The test binding can be idle in between.
          final name = joined ? 'prepareWindow' : 'prepare';
          final started = Stopwatch()..start();
          while (!commands.any((e) => e['name'] == name)) {
            if (started.elapsed > const Duration(seconds: 5)) {
              fail('Missing $name for the new reading order');
            }
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump();
          }
          return commands.lastWhere((e) => e['name'] == name);
        }

        Future<void> expectOrder(int previous, int next) async {
          final prepared = await waitForPreparation();
          expect(prepared['docKey'], key(2));
          expect(prepared['section'], 2);
          expect(prepared['offset'], 0);
          if (joined) {
            final docs = prepared['documents'] as List;
            expect(docs.map((e) => e['section']), [previous, 2, next]);
            for (final e in docs) {
              expect(e['docKey'], key(e['section'] as int));
              expect(e['chapterId'], ids[e['section'] as int]);
            }
          } else {
            expect(prepared['previousDocKey'], key(previous));
            expect(prepared['nextDocKey'], key(next));
          }
        }

        await expectOrder(0, 3);
        final surface = tester.widget<ReaderEpubSurface>(
          find.byType(ReaderEpubSurface),
        );
        await event({
          'type': 'position',
          'docKey': key(2),
          'contentRevision': surface.contentRevision,
          'offset': 0,
          'endOffset': 5,
          'pageIndex': 0,
          'pageCount': 1,
        });
        await pumpReaderAndSettle(tester);
        // Temporary navigation insets must not trigger a WebView resize
        // or a second preparation of the chapter behind the menu.
        commands.clear();
        final viewport = tester.getRect(find.byType(ReaderEpubSurface));
        final beforeResizes = resizes;
        for (final visible in [true, false]) {
          await event({
            'type': 'tap',
            'docKey': key(2),
            'contentRevision': surface.contentRevision,
            'x': viewport.width / 2,
            'y': viewport.height / 2,
          });
          await pumpReaderAndSettle(tester);
          final inset = FakeViewPadding(
            bottom: visible ? 48 * tester.view.devicePixelRatio : 0,
          );
          tester.view.padding = inset;
          tester.view.viewPadding = inset;
          await pumpReaderAndSettle(tester);
          expect(
            find.byKey(const ValueKey('reader-settings')).hitTestable(),
            visible ? findsOneWidget : findsNothing,
          );
          expect(tester.getRect(find.byType(ReaderEpubSurface)), viewport);
          expect(resizes, beforeResizes);
          expect(
            commands.where(
              (e) => e['name'] == 'prepare' || e['name'] == 'prepareWindow',
            ),
            isEmpty,
          );
        }
        commands.clear();
        await completeReaderIo(tester, () => order.setReversed(book.id, true));
        await pumpReaderAndSettle(tester);
        await expectOrder(3, 0);
        expect(history.entry?['chapterId'], ids[2]);
        expect(history.entry?['chapterCount'], 3);

        final flipped = tester.widget<ReaderEpubSurface>(
          find.byType(ReaderEpubSurface),
        );
        if (!joined) {
          final nativeChannel = channelName;
          expect(flipped.fluxPath, endsWith('source.epub'));
          // A page turn crosses the skipped section on the way to the final
          // readable chapter. Its publisher layout has more pages than Flutter.
          commands.clear();
          await event({
            'type': 'boundary',
            'holdChrome': true,
            'docKey': key(2),
            'contentRevision': flipped.contentRevision,
            'direction': 1,
          });
          final last = await waitForPreparation();
          // Keep the same native book, outstanding bitmap and warmed pages.
          expect(channelName, nativeChannel);
          expect(last['docKey'], key(0));
          expect(last['hasNext'], isFalse);
          expect(last['previousDocKey'], key(2));
          expect(last.containsKey('nextDocKey'), isFalse);
          final lastSurface = tester.widget<ReaderEpubSurface>(
            find.byType(ReaderEpubSurface),
          );
          // A chapter can already be prepared while the native overlay is
          // still drawing. The app bars must curl without resizing the body.
          final body = tester.getRect(find.byType(ReaderEpubSurface));
          await fold([true, .4, .6, .16, 0, 4, 0]);
          final curl = tester
              .widgetList<ReaderPageCurl>(find.byType(ReaderPageCurl))
              .singleWhere((c) => c.incoming is ReaderStatusBar);
          final incoming = curl.incoming as ReaderStatusBar;
          final outgoing = curl.outgoing as ReaderStatusBar;
          expect(incoming.pageIndex, 0);
          expect(incoming.pageCount, 4);
          expect(incoming.chapterIndex, isNot(outgoing.chapterIndex));
          expect(incoming.progress, isNot(outgoing.progress));
          expect(tester.getRect(find.byType(ReaderEpubSurface)), body);
          await fold(null);
          expect(find.byType(ReaderPageCurl), findsNothing);
          expect(tester.getRect(find.byType(ReaderEpubSurface)), body);
          for (final page in [0, 3]) {
            await event({
              'type': 'position',
              'docKey': key(0),
              'contentRevision': lastSurface.contentRevision,
              'offset': 0,
              'endOffset': 2,
              'pageIndex': page,
              'pageCount': 4,
            });
            await tester.pump(const Duration(milliseconds: 600));
            expect(history.entry?['chapterId'], ids[0]);
            expect(history.entry?['completed'] == true, page == 3);
          }
          // The book still links to the old separator. Its fragment must
          // not be applied to the next visible chapter in reversed order.
          commands.clear();
          await event({
            'type': 'link',
            'docKey': key(0),
            'contentRevision': lastSurface.contentRevision,
            'url': 'https://reader.fqapp.invalid/OEBPS/empty.xhtml#part',
          });
          await tester.pump();
          await tester.pump();
          final jump = commands.singleWhere((c) => c['name'] == 'goTo');
          expect(jump['section'], 0);
          expect(jump['offset'], 0);
          expect(jump.containsKey('fragment'), isFalse);
          expect(lastSurface.fluxPath, endsWith('source.epub'));
          expect(last['fluxText'], contains('扉页'));
          commands.clear();
          await event({
            'type': 'error',
            'docKey': lastSurface.docKey,
            'contentRevision': lastSurface.contentRevision,
            'message': '模拟 EpubFlux 失败',
          });
          await tester.pump();
          final backup = await waitForPreparation();
          expect(backup['docKey'], key(0));
          expect(backup.containsKey('fluxText'), isFalse);
          final web = tester.widget<ReaderEpubSurface>(
            find.byType(ReaderEpubSurface),
          );
          expect(web.fluxPath, isNull);
          lastSurface.onError!('迟到的失败');
          await tester.pump();
          expect(find.byType(ReaderEpubSurface), findsOneWidget);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump(const Duration(seconds: 25));
          expect(find.byType(ReaderEpubSurface), findsOneWidget);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump(const Duration(seconds: 21));
          await pumpReaderAndSettle(tester);
          expect(find.byType(ReaderEpubSurface), findsNothing);
          expect(history.entry?['chapterId'], ids[0]);
          return;
        }

        expect(flipped.fluxPath, isNull);
        flipped.onError!('模拟原书排版失败');
        await tester.pump();

        await pumpReaderAndSettle(tester);
        expect(find.byType(ReaderEpubSurface), findsNothing);
        await completeReaderIo(tester, () => order.setReversed(book.id, false));
        await pumpReaderAndSettle(tester);
        expect(history.entry?['chapterCount'], 3);
        expect(history.entry?['chapterId'], ids[2]);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
