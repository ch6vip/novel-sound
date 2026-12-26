import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/fakes.dart';

const _source = LegadoBookSource(
  bookSourceUrl: 'https://legado-resume.example.test',
  bookSourceName: '恢复进度测试源',
);

const _book = LegadoBookItem(
  sourceUrl: 'https://legado-resume.example.test',
  sourceName: '恢复进度测试源',
  bookUrl: 'https://legado-resume.example.test/book/1',
  name: '测试小说',
  author: '测试作者',
);

final _chapters = [
  for (var i = 0; i < 30; i++)
    LegadoChapterItem(
      index: i,
      title: '第 ${i + 1} 章 标题',
      url: 'https://legado-resume.example.test/book/1/chapter/$i',
    ),
];

class _FakeLegadoService extends LegadoBookService {
  _FakeLegadoService(this.chapters);

  final List<LegadoChapterItem> chapters;

  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => book;

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => chapters;

  @override
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => chapters;

  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async => LegadoChapterContent(
    title: chapter.title,
    paragraphs: const ['清晨的风从窗边吹来。'],
    rawText: '<p idx="0">清晨的风从窗边吹来。</p>',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'reader_page_mode': 'paged'});
    directory = await Directory.systemTemp.createTemp('fqapp-legado-resume-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    LegadoSourceStore.instance.resetForTest();
    await LegadoSourceStore.instance.init();
    await LegadoSourceStore.instance.upsertAll([_source]);
    await LegadoReaderBridge.rememberBook(_source, _book);
    await LibraryStore.instance.addHistory({
      'id': _book.scopedBookId,
      'kind': 'book',
      'title': _book.name,
      'bookId': _book.scopedBookId,
      'contentId': _book.scopedBookId,
      'source': _source.sourceKey,
      'chapterId': _chapters[19].chapterId,
      'episode': 19,
      'chapterCount': _chapters.length,
      'position': 0.0,
      'maxScroll': 100.0,
      'progress': 0.2,
      'time': DateTime.now().millisecondsSinceEpoch,
    });
  });

  tearDown(() async {
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets('Legado 书籍从书架/书源详情继续上次阅读的章节', (tester) async {
    final service = _FakeLegadoService(_chapters);
    final item = LegadoReaderBridge.toShelfMediaItem(_source, _book);
    expect(
      await LegadoReaderBridge.savedChapterIndex(_book.scopedBookId, _chapters),
      19,
    );

    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  key: const ValueKey('open-legado-detail'),
                  onPressed: () => unawaited(
                    LegadoReaderBridge.openFromShelfOrHistory(
                      context,
                      item,
                      service: service,
                    ),
                  ),
                  child: const Text('打开详情'),
                ),
                TextButton(
                  key: const ValueKey('open-legado-resume'),
                  onPressed: () => unawaited(
                    LegadoReaderBridge.openFromShelfOrHistory(
                      context,
                      item,
                      resume: true,
                      service: service,
                    ),
                  ),
                  child: const Text('书架直达续读'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open-legado-detail')));
    await pumpReaderAndSettle(tester);

    expect(find.byType(LegadoBookDetailPage), findsOneWidget);
    expect(find.text('继续阅读 · 第20章'), findsOneWidget);

    await tester.tap(find.text('继续阅读 · 第20章'));
    await pumpReaderAndSettle(tester);

    expect(find.byType(ReaderPage), findsOneWidget);
    var reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.startIndex, 19);
    expect(reader.bookId, _book.scopedBookId);

    Navigator.of(tester.element(find.byType(ReaderPage))).pop();
    await pumpReaderAndSettle(tester);
    expect(find.byType(LegadoBookDetailPage), findsOneWidget);
    expect(find.text('继续阅读 · 第20章'), findsOneWidget);

    Navigator.of(tester.element(find.byType(LegadoBookDetailPage))).pop();
    await pumpReaderAndSettle(tester);

    await tester.tap(find.byKey(const ValueKey('open-legado-resume')));
    await pumpReaderAndSettle(tester);

    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.byType(LegadoBookDetailPage), findsNothing);
    reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.startIndex, 19);
    expect(reader.bookId, _book.scopedBookId);
  });
}
