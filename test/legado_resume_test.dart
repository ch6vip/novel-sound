import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_book_pages.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/connectivity_status.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_reader_catalogue.dart';
import 'package:fqapp/services/legado_resume_loader.dart';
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

class _ColdService extends _FakeLegadoService {
  _ColdService(super.chapters);
  int resolutions = 0;
  int refreshes = 0;
  final started = Completer<void>();
  Completer<void>? delayRefresh;
  int? failure;
  final reads = <int>[];

  @override
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async => null;
  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    resolutions++;
    return chapters;
  }

  @override
  Future<List<LegadoChapterItem>> refreshToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    refreshes++;
    if (!started.isCompleted) started.complete();
    final delay = delayRefresh;
    delayRefresh = null;
    if (delay != null) await delay.future;
    return chapters;
  }

  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async {
    reads.add(chapter.index);
    if (failure != null) throw LegadoHttpStatusError(failure!, 'failed');
    return super.content(source, book, chapter);
  }
}

class _DeferredService extends _FakeLegadoService {
  _DeferredService() : super(_chapters);
  final info = Completer<LegadoBookItem>();
  final directory = Completer<List<LegadoChapterItem>>();
  int requests = 0;

  @override
  Future<LegadoBookItem> bookInfo(
    LegadoBookSource source,
    LegadoBookItem book,
  ) => info.future;

  @override
  Future<List<LegadoChapterItem>> toc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    requests++;
    if (!info.isCompleted) return [];
    return directory.future;
  }
}

class _CountingCache extends MemoryChapterCache {
  int catalogueReads = 0;
  @override
  Future<CachedBook?> savedCatalogue(String bookId) {
    catalogueReads++;
    return super.savedCatalogue(bookId);
  }
}

class _DelayedCache extends _FakeLegadoService {
  _DelayedCache() : super(_chapters);
  final pending = Completer<List<LegadoChapterItem>?>();
  bool started = false;
  @override
  Future<List<LegadoChapterItem>?> cachedToc(
    LegadoBookSource source,
    LegadoBookItem book,
  ) {
    started = true;
    return pending.future;
  }
}

class _Refreshing extends _FakeLegadoService {
  _Refreshing() : super(_chapters);
  final ideaLoads = <String>[];
  final ideaChapters = <int>{};
  final calls = <int, int>{};
  @override
  Future<LegadoChapterContent> content(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
  ) async {
    calls.update(chapter.index, (v) => v + 1, ifAbsent: () => 1);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final parts = calls[chapter.index] == 1 ? ['正文甲。'] : ['正文乙。', '正文甲。'];
    return LegadoChapterContent(
      title: chapter.title,
      paragraphs: parts,
      rawText: parts.join('\n\n'),
    );
  }

  @override
  Future<ChapterIdeas> chapterIdeas(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
    String rawText,
  ) async {
    ideaChapters.add(chapter.index);
    ideaLoads.add(rawText);
    return ChapterIdeas(
      paragraphs: [
        if (rawText.contains('\n'))
          const ParagraphIdeas(paraIndex: 0, count: 9),
        ParagraphIdeas(paraIndex: rawText.startsWith('正文乙') ? 1 : 0, count: 17),
      ],
      chapterEndParaIndex: legadoChapterEndParaIndex,
    );
  }

  final commentLoads = <String>[];
  @override
  Future<BookCommentPage> paragraphComments(
    LegadoBookSource source,
    LegadoBookItem book,
    LegadoChapterItem chapter,
    String rawText,
    int paraIndex,
    String? cursor,
  ) async {
    commentLoads.add(rawText);
    final isB = rawText.startsWith('正文乙') && paraIndex == 0;
    return BookCommentPage(
      comments: [
        BookComment(id: isB ? 'b' : 'a', text: isB ? '评论归属乙' : '评论归属甲'),
      ],
      totalCount: 1,
    );
  }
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

  LegadoResumeLoader loaderFor(_ColdService service, {bool warm = false}) =>
      LegadoResumeLoader(
        LegadoSourceStore.instance.findByUrl(_book.sourceUrl)!,
        _book,
        service,
        initial: warm ? LegadoReaderCatalogue(_chapters) : null,
      );

  test('并发续读按章节 ID 共享一次目录解析', () async {
    final service = _ColdService(_chapters.reversed.toList());
    final loader = loaderFor(service);
    final saved = LegadoReaderCatalogue(_chapters).chapters;
    await Future.wait([loader(saved[19]), loader(saved[20])]);
    expect(service.resolutions, 1);
    expect(service.reads, unorderedEquals([19, 20]));
  });

  for (final status in [403, 404, 410]) {
    test('正文 $status 仅失效链接刷新一次且不按序号替换消失的章节', () async {
      final service = _ColdService(
        status == 410 ? [_chapters.first] : _chapters,
      )..failure = status;
      final loader = loaderFor(service, warm: true);
      await expectLater(
        loader(LegadoReaderCatalogue(_chapters).chapters[19]),
        throwsStateError,
      );
      expect(service.refreshes, status == 403 ? 0 : 1);
      expect(service.reads, [19, if (status == 404) 19]);
    });
  }
  test('书源替换后旧阅读器不得继续解析或查更', () async {
    final service = _ColdService(_chapters);
    final loader = loaderFor(service);
    await LegadoSourceStore.instance.upsertAll([
      _source.copyWith(bookSourceName: '替换后的源'),
    ]);
    expect(await loader.checkTail(() => true), isNull);
    await expectLater(loader.directory(), throwsStateError);
    expect(service.refreshes + service.resolutions, 0);
  });

  test('未联网时不解析目录，恢复网络后可继续按原 ID 加载', () async {
    final service = _ColdService(_chapters);
    var online = false;
    final loader = LegadoResumeLoader(
      LegadoSourceStore.instance.findByUrl(_book.sourceUrl)!,
      _book,
      service,
      online: () async => online,
    );
    final chapter = LegadoReaderCatalogue(_chapters).chapters[19];
    await expectLater(loader(chapter), throwsStateError);
    expect(service.resolutions, 0);
    online = true;
    await loader(chapter);
    expect(service.reads, [19]);
  });

  test('测速更新响应时间保留阅读器，替换正文规则后立即失效', () async {
    final store = LegadoSourceStore.instance;
    final service = _ColdService(_chapters);
    final loader = loaderFor(service, warm: true);
    final source = loader.source;
    await store.recordCheckResults({
      source: LegadoSourceCheckResult(
        sourceUrl: source.sourceId,
        ok: true,
        elapsedMs: 123,
      ),
    });
    final live = store.findByUrl(_book.sourceUrl)!;
    expect(live, isNot(same(source)));
    expect(live.respondTime, 123);
    final chapter = LegadoReaderCatalogue(_chapters).chapters[19];
    await loader(chapter);
    expect(service.resolutions, 0);
    await store.upsertAll([
      live.copyWith(ruleContent: const LegadoContentRule(content: 'new-rule')),
    ]);
    await expectLater(loader(chapter), throwsStateError);
    expect(service.reads, [19]);
  });

  for (final outcome in ['取消', '失败', '成功']) {
    test('查更$outcome 后等待中的下一章仅在需要时重试', () async {
      final delay = Completer<void>();
      final service = _ColdService(_chapters)..delayRefresh = delay;
      final loader = loaderFor(service);
      var current = true;
      final first = loader.checkTail(() => current);
      await service.started.future;
      current = outcome != '取消';
      final second = loader.checkTail(() => true);
      expect(service.refreshes, 1);
      if (outcome == '失败') {
        delay.completeError(StateError('目录暂不可用'));
      } else {
        delay.complete();
      }
      expect(await first, outcome == '成功' ? hasLength(30) : isNull);
      expect(await second, hasLength(30));
      await loaderFor(service).checkTail(() => true);
      expect(service.refreshes, outcome == '成功' ? 1 : 2);
    });
  }

  test('离开阅读器不查更，同一书籍跨阅读器限频，手动刷新不受影响', () async {
    final service = _ColdService(_chapters);
    final loader = loaderFor(service);
    expect(await loader.checkTail(() => false), isNull);
    expect(service.refreshes, 0);
    expect(await loader.checkTail(() => true), hasLength(30));
    await loaderFor(service).checkTail(() => true);
    expect(service.refreshes, 1);
    await service.refreshToc(_source, _book);
    expect(service.refreshes, 2);
  });

  Future<void> openReader(
    WidgetTester tester,
    _FakeLegadoService service, {
    bool prefetch = false,
  }) async {
    addTearDown(service.close);
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => unawaited(
                LegadoReaderBridge.openInMainReader(
                  context,
                  book: _book,
                  source: const LegadoBookSource(
                    bookSourceUrl: 'https://legado-resume.example.test',
                    bookSourceName: 'Test',
                    ruleComment: LegadoCommentRule(
                      chapterComments:
                          '@js:JSON.stringify({"comments":[{"text":"ok"}],"total":1})',
                    ),
                  ),
                  chapters: prefetch ? _chapters : [_chapters[0]],
                  startIndex: prefetch ? 19 : 0,
                  service: service,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await pumpReaderAndSettle(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
  }

  Future<void> overflow(WidgetTester tester) async {
    await tester.tapAt(
      tester.getRect(find.byKey(const ValueKey('reader-page-surface'))).center,
    );
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('reader-header-more')));
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(const ValueKey('reader-refresh-chapter')),
      findsOneWidget,
    );
  }

  Future<void> waitForReaderState(
    WidgetTester tester,
    bool Function() loaded,
  ) async {
    // Hive or platform I/O may finish after the last scheduled frame.
    // Let the real event loop progress until the requested reader state exists.
    final waiting = Stopwatch()..start();
    while (!loaded() && waiting.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    await pumpReaderAndSettle(tester);
  }

  testWidgets('Adjacent Legado comments share pending chapter loads', (
    tester,
  ) async {
    final service = _Refreshing();
    await openReader(tester, service, prefetch: true);
    const expected = {18, 19, 20};
    await waitForReaderState(
      tester,
      () => service.ideaChapters.containsAll(expected),
    );
    expect(service.ideaChapters, containsAll(expected));
    for (final index in expected) {
      expect(service.calls[index], 1, reason: 'chapter $index');
    }
  });
  testWidgets('Legado chapter-only rules expose the toolbar action', (
    tester,
  ) async {
    await openReader(tester, _FakeLegadoService(_chapters));
    expect(find.textContaining('清晨的风', findRichText: true), findsOneWidget);
    await overflow(tester);
    final entry = find.byKey(const ValueKey('reader-toolbar-chapter-comments'));
    expect(entry, findsOneWidget);
    await tester.tap(entry);
    await pumpReaderAndSettle(tester);
    expect(find.text('ok'), findsOneWidget);
  });
  testWidgets('Refreshing Legado content reindexes bubbles and comment pages', (
    tester,
  ) async {
    final service = _Refreshing();
    await openReader(tester, service);
    final a = find.textContaining('正文甲。', findRichText: true).first;
    final b = find.textContaining('正文乙。', findRichText: true).first;
    await tester.tap(find.text('17'));
    await pumpReaderAndSettle(tester);
    expect(find.text('评论归属甲'), findsOneWidget);
    await tester.tapAt(const Offset(25, 35));
    await pumpReaderAndSettle(tester);
    expect(find.text('评论归属甲'), findsNothing);
    await overflow(tester);
    await tester.tap(find.byKey(const ValueKey('reader-refresh-chapter')));
    const refreshedText = '正文乙。\n\n正文甲。';
    await waitForReaderState(
      tester,
      () => service.ideaLoads.contains(refreshedText),
    );
    expect(service.ideaLoads, contains(refreshedText));
    expect(b, findsOneWidget);
    expect(
      tester.getCenter(find.text('17')).dy,
      closeTo(tester.getCenter(a).dy, 5),
    );
    expect(
      tester.getCenter(find.text('9')).dy,
      closeTo(tester.getCenter(b).dy, 5),
    );
    if (find
        .byKey(const ValueKey('reader-header-more'))
        .hitTestable()
        .evaluate()
        .isNotEmpty) {
      await tester.tapAt(const Offset(200, 400));
    }
    await tester.pump(const Duration(seconds: 5));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.text('9'));
    await pumpReaderAndSettle(tester);

    expect(find.text('评论归属乙'), findsOneWidget);
    expect(find.text('评论归属甲'), findsNothing);
    expect(service.commentLoads, service.ideaLoads);
    expect(service.commentLoads, hasLength(2));
  });

  Future<void> openDirectory(WidgetTester tester) async {
    // Open Hive outside the simulated frame clock before the first cache read.
    await completeReaderIo(tester, () async {
      await ChapterCacheStore.instance.cachedChapterIds(_book.scopedBookId);
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await completeReaderIo(tester, () async {
        await ChapterCacheStore.instance.closeForTesting();
        await Hive.close();
      });
    });
    await tester.tap(find.text('目录'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('legado-toc-list')), findsOneWidget);
  }

  for (final offline in [false, true]) {
    testWidgets(offline ? '详情先失败时仍可读已知目录' : '目录规则等详情初始化完成后再执行', (tester) async {
      final service = _DeferredService();
      addTearDown(service.close);
      final book = _book.copyWith(
        tocUrl: 'https://legado-resume.example.test/toc',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: LegadoBookDetailPage(
            source: _source,
            book: book,
            service: service,
          ),
        ),
      );
      await tester.pump();
      expect(service.requests, 0);
      if (offline) {
        service.info.completeError(StateError('详情暂不可用'));
      } else {
        service.info.complete(book);
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(service.requests, 1);
      service.directory.complete([_chapters.first]);
      await tester.pumpAndSettle();
      await openDirectory(tester);
      expect(find.text(_chapters.first.title), findsOneWidget);
    });
  }

  for (final (label, login, configured, signOut) in const [
    ('退出后不向旧会员目录发起请求', true, true, true),
    ('同一账号仍能读取已缓存目录', true, true, false),
    ('无登录规则的普通源仍可请求已知目录', false, true, false),
    ('未配置目录地址规则时保留独立入口', true, false, true),
  ]) {
    testWidgets('书架重开遇到详情 503，$label', (tester) async {
      final source = _source.copyWith(
        loginUrl: login ? '/login' : '',
        ruleBookInfo: LegadoBookInfoRule(
          name: r'$.name',
          tocUrl: configured ? r'$.toc' : '',
        ),
        ruleToc: const LegadoTocRule(
          chapterList: r'$.rows',
          chapterName: r'$.title',
          chapterUrl: r'$.url',
        ),
      );
      final store = LegadoSourceStore.instance;
      await store.upsertAll([source]);
      if (login) {
        await store.putLoginHeader(source.sourceKey, '{"X-Edition":"member"}');
      }
      final address = login && configured ? '/toc/member' : '/toc/public';
      final saved = _book.copyWith(tocUrl: source.bookSourceUrl + address);
      expect(await LegadoReaderBridge.rememberBook(source, saved), isTrue);
      final requests = <String>[];
      final service = LegadoBookService(
        tocCacheDirectoryProvider: () async => null,
        client: MockClient((request) async {
          final path = request.url.path;
          requests.add(path);
          if (path == '/book/1') return http.Response('unavailable', 503);
          if (path != address) throw StateError('unexpected $path');
          return http.Response(
            '{"rows":[{"title":"Saved chapter","url":"/read"}]}',
            200,
          );
        }),
      );
      addTearDown(service.close);
      if (login && configured) {
        expect(
          (await service.toc(source, saved)).single.title,
          'Saved chapter',
        );
        requests.clear();
      }
      if (signOut) await store.clearSourceSession(source.sourceKey);
      store.resetForTest();
      await (await SharedPreferences.getInstance()).reload();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => unawaited(
                  LegadoReaderBridge.openFromShelfOrHistory(
                    context,
                    LegadoReaderBridge.toShelfMediaItem(source, saved),
                    detailsOnly: true,
                    connectivity: () async => (online: true, metered: false),
                    service: service,
                  ),
                ),
                child: const Text('打开书架详情'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开书架详情'));
      await pumpReaderAndSettle(tester);
      expect(find.byType(LegadoBookDetailPage), findsOneWidget);
      expect(requests, ['/book/1', if (!login || !configured) address]);
      if (signOut && configured) {
        expect(find.text('加载目录失败'), findsOneWidget);
        expect(find.text('Saved chapter'), findsNothing);
      } else {
        expect(find.text('目录 · 共 1 章'), findsOneWidget);
      }
    });
  }

  testWidgets('书籍地址兼作目录时，详情请求失败可显示上次保存的目录', (tester) async {
    final service = _DeferredService();
    addTearDown(service.close);
    await tester.pumpWidget(
      MaterialApp(
        home: LegadoBookDetailPage(
          source: _source,
          book: _book,
          service: service,
        ),
      ),
    );
    service.info.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(service.requests, 0);
    await openDirectory(tester);
    expect(find.text(_chapters[19].title).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('搜索章节'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('legado-toc-query')), '1');
    await tester.pumpAndSettle();
    expect(find.text(_chapters.first.title), findsOneWidget);
    expect(service.requests, 0);
  });

  for (final switched in [false, true]) {
    testWidgets(switched ? '同源切书后续读，命中目录也应先恢复详情脚本状态' : '同书续读复用初始化状态，只请求正文', (
      tester,
    ) async {
      final source = _source.copyWith(
        ruleBookInfo: const LegadoBookInfoRule(
          init:
              '@js:(function(){cache.put("selected", book.name);return result;})()',
        ),
        ruleToc: const LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl: r'$.url',
        ),
        ruleContent: const LegadoContentRule(
          content: '@js:cache.get("selected") + " body"',
        ),
      );
      final a = _book.copyWith(
        name: 'Book A',
        tocUrl: 'https://legado-resume.example.test/toc',
      );
      const b = LegadoBookItem(
        sourceUrl: 'https://legado-resume.example.test',
        sourceName: '恢复进度测试源',
        bookUrl: 'https://legado-resume.example.test/book/2',
        name: 'Book B',
      );
      final requests = <String>[];
      final service = LegadoBookService(
        client: MockClient((r) async {
          requests.add(r.url.path);
          return http.Response(
            r.url.path == '/toc'
                ? '{"rows":[{"title":"Chapter","url":"/book/1/chapter/19"}]}'
                : '{}',
            200,
          );
        }),
        tocCacheDirectoryProvider: () async => null,
      );
      addTearDown(service.close);
      await LegadoSourceStore.instance.upsertAll([source]);
      await LegadoReaderBridge.rememberBook(source, a);
      await service.bookInfo(source, a);
      final chapters = await service.toc(source, a);
      expect(chapters.single.chapterId, _chapters[19].chapterId);
      final edited = source.copyWith(
        ruleBookInfo: const LegadoBookInfoRule(init: '@js:result'),
      );
      expect(await service.cachedToc(edited, a), isNull);
      if (switched) await service.bookInfo(source, b);
      requests.clear();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => unawaited(
                  LegadoReaderBridge.openFromShelfOrHistory(
                    ctx,
                    LegadoReaderBridge.toShelfMediaItem(source, a),
                    resume: true,
                    connectivity: () async => (online: true, metered: false),
                    service: service,
                  ),
                ),
                child: const Text('续读'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('续读'));
      await pumpReaderAndSettle(tester);
      expect(requests, [if (switched) '/book/1', '/book/1/chapter/19']);
      expect(
        find.byType(LegadoBookDetailPage, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.textContaining('Book A body', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Book B body', findRichText: true),
        findsNothing,
      );
    });
  }
  testWidgets('续读等待缓存期间进入其他页面，应保留新页面', (tester) async {
    final service = _DelayedCache();
    final cache = _CountingCache();
    addTearDown(service.close);
    final item = LegadoReaderBridge.toShelfMediaItem(_source, _book);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => unawaited(
                LegadoReaderBridge.openFromShelfOrHistory(
                  ctx,
                  item,
                  resume: true,
                  service: service,
                  cache: cache,
                ),
              ),
              child: const Text('续读'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('续读'));
    await tester.pumpAndSettle();
    expect(service.started, isTrue);
    unawaited(
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('新页面')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('新页面'), findsOneWidget);
    service.pending.complete(null);
    await tester.pumpAndSettle();
    expect(cache.catalogueReads, 0);
    expect(find.text('新页面'), findsOneWidget);
    expect(find.byType(LegadoBookDetailPage), findsNothing);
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
    // A quiet frame alone does not mean the saved chapter has been loaded.
    await waitForReaderState(
      tester,
      () => find.byType(ReaderPage).evaluate().isNotEmpty,
    );

    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.byType(LegadoBookDetailPage), findsNothing);
    reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.startIndex, 19);
    expect(reader.bookId, _book.scopedBookId);
  });
  for (final (offline, append) in [
    (true, false),
    (false, true),
    (false, false),
  ]) {
    testWidgets(
      offline
          ? '强制离线从指定缓存读取目录和正文'
          : '持久化正文先于联网检测显示，后台目录${append ? "追加" : "重排"}',
      (tester) async {
        final connection = Completer<ConnectivityView>();
        final cache = MemoryChapterCache();
        final service = _ColdService(
          append
              ? [_chapters[19], _chapters[20]]
              : [_chapters[20], _chapters[19]],
        );
        final saved = LegadoReaderCatalogue([_chapters[19]]).cachedBook(_book);
        await cache.saveBook(saved);
        await cache.write(
          bookId: saved.id,
          chapterId: saved.chapters.single.itemId,
          title: saved.chapters.single.title,
          text: '磁盘续读正文。',
        );
        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () => unawaited(
                    LegadoReaderBridge.openFromShelfOrHistory(
                      ctx,
                      LegadoReaderBridge.toShelfMediaItem(_source, _book),
                      resume: true,
                      cache: cache,
                      service: service,
                      offlineOnly: offline,
                      connectivity: () {
                        expect(offline, isFalse);
                        return connection.future;
                      },
                    ),
                  ),
                  child: const Text('续读'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('续读'));
        await pumpReaderAndSettle(tester);
        expect(
          find.byType(LegadoBookDetailPage, skipOffstage: false),
          findsNothing,
        );
        expect(
          find.textContaining('磁盘续读正文', findRichText: true),
          findsOneWidget,
        );
        expect(service.reads, isEmpty);
        expect(service.resolutions + service.refreshes, 0);
        if (offline) {
          final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
          expect(reader.chapterCache, same(cache));
          expect(reader.canRefreshChapter, isFalse);
          return;
        }
        connection.complete((online: true, metered: false));
        await pumpReaderAndSettle(tester);
        expect(service.refreshes, 1);
        expect(cache.catalogs[saved.id]!.chapters.map((c) => c.itemId), [
          _chapters[19].chapterId,
          if (append) _chapters[20].chapterId,
        ]);
        expect(
          find.textContaining('磁盘续读正文', findRichText: true),
          findsOneWidget,
        );
      },
    );
  }
}
