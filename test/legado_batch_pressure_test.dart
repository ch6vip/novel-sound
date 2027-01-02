import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/aggregated_novel_search.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_source_probe.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_rule_engine.dart';
import 'package:fqapp/services/legado_source_store.dart';

const _fixture = LegadoBookSource(
  bookSourceName: '本地测试',
  bookSourceUrl: 'https://fixture.test',
  searchUrl: '/search?q={{key}}',
  ruleSearch: LegadoSearchRule(bookList: 'a', name: 'text', bookUrl: 'href'),
  ruleBookInfo: LegadoBookInfoRule(name: 'h1@text', tocUrl: '.toc@href'),
  ruleToc: LegadoTocRule(
    chapterList: '.chapter a',
    chapterName: 'text',
    chapterUrl: 'href',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
  });
  test('large imports keep diagnostics, last URL and local metadata', () async {
    final script = '书😀' * 360000;
    final input = jsonEncode([
      _fixture.toJson(),
      null,
      {'bookSourceName': 1},
      {
        ..._fixture.toJson(),
        'bookSourceName': '最后一个',
        'jsLib': script,
        'customMetadata': {'title': '保留'},
      },
    ]);
    final preview = await LegadoSourceIo.preview(input);
    expect(preview.skippedReasons, {'书源格式无效': 2, '地址重复，使用最后一条': 1});
    final row = preview.sources.single;
    expect(row.bookSourceName, '最后一个');
    final variant = row.copyWith(variantName: '版本', importedName: '原名');
    final store = LegadoSourceStore.instance;
    await store.init();
    await store.upsertAll([variant]);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('fq_legado_book_sources_v1')!;
    final saved = (jsonDecode(raw) as List).single;
    expect(saved['_fqVariantName'], '版本');
    expect(saved['_fqImportedName'], '原名');
    store.resetForTest();
    await store.init();
    final loaded = store.sources.single;
    expect(loaded.sourceId, variant.sourceId);
    expect(loaded.jsLib, script);
    expect(loaded.extraFields['customMetadata'], {'title': '保留'});
  });

  test(
    'nested subscriptions share an exact UTF-8 budget with local JSON',
    () async {
      const url = 'https://fixture.test/list';
      final payload = utf8.encode(jsonEncode(_fixture.toJson()));
      final wrapper = jsonEncode({
        'sourceUrls': [url],
        'note': '中文é😀',
      });
      final padding =
          LegadoSourceIo.maxImportBytes -
          utf8.encode(wrapper).length -
          payload.length;
      final client = MockClient((_) async => http.Response.bytes(payload, 200));
      addTearDown(client.close);
      // Interior whitespace counts, unlike leading and trailing spaces.
      String input(int extra) =>
          '{${' ' * (padding + extra)}${wrapper.substring(1)}';
      final result = await LegadoSourceIo.preview(input(0), client: client);
      expect(result.sources.single.bookSourceUrl, _fixture.bookSourceUrl);
      await expectLater(
        LegadoSourceIo.preview(input(1), client: client),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            '书源合集超过 32 MB',
          ),
        ),
      );
    },
  );
  test(
    'source lookup tracks snapshot changes and keeps sibling IDs distinct',
    () async {
      final store = LegadoSourceStore.instance;
      expect(store.findByUrl(_fixture.sourceId), isNull);
      await store.upsertAll([_fixture]);
      final original = store.findByUrl(_fixture.sourceId)!;
      expect(original.sourceKey, _fixture.sourceKey);
      expect(identical(original.sourceKey, original.sourceKey), isTrue);
      final sibling = LegadoBookSource(
        bookSourceUrl: original.bookSourceUrl,
        bookSourceName: '另一个版本',
        variantName: '另一个版本',
      );
      expect(sibling.sourceKey, isNot(original.sourceKey));
      await store.setEnabled(original.sourceId, false);
      final disabled = store.findByUrl(original.sourceId)!;
      expect(disabled.enabled, isFalse);
      expect(disabled.sourceKey, original.sourceKey);
      await store.remove(original.sourceId);
      expect(store.findByUrl(original.sourceId), isNull);
      await store.upsertAll([_fixture]);
      expect(store.findByUrl(original.sourceId)!.enabled, isTrue);
      store.resetForTest();
      expect(store.findByUrl(original.sourceId), isNull);
      await store.init();
      expect(store.findByUrl(original.sourceId)!.enabled, isTrue);
    },
  );

  test(
    'streaming ranks preserve ties, new editions, pinning and query changes',
    () {
      final groups = NovelSearchGroups();
      var id = 0;
      String add(String title, [String author = '甲']) => groups.add(
        AggregatedNovelSearchEntry.fromLegado(
          source: _fixture,
          book: LegadoBookItem(
            sourceUrl: _fixture.sourceId,
            sourceName: _fixture.bookSourceName,
            bookUrl: 'https://fixture.test/${id++}',
            name: title,
            author: author,
          ),
        ),
      );
      final a = add('山河');
      final b = add('山海');
      add('远山');
      add('古道', '山');
      add('海边', '小山');
      add('大漠');
      List<String> titles(String query) =>
          groups.ranked(query).map((g) => g.title).toList();
      expect(titles('山'), ['古道', '山河', '山海', '远山', '海边', '大漠']);
      expect(add('山海'), b);
      final exact = add('山');
      expect(titles('山'), ['山', '古道', '山海', '山河', '远山', '海边', '大漠']);
      final pinned = {
        a: 0,
        b: 1,
        for (final (i, g) in groups.values.skip(2).indexed) g.key: i + 2,
      };
      expect(groups.ranked('山', pinned: pinned).last.key, exact);
      expect(
        groups
            .ranked(
              '山',
              compare: (a, b) =>
                  b.candidates.length.compareTo(a.candidates.length),
            )
            .take(2)
            .map((g) => g.key),
        [b, exact],
      );
      expect(titles('大漠').first, '大漠');
      groups.clear();
      for (var i = 0; i < 7513; i++) {
        add('同名', '');
      }
      expect(groups.ranked('同名'), hasLength(7513));
      add('后到');
      expect(groups.ranked('后到').first.title, '后到');
    },
  );

  test('chunked response stops before reading the tail; no retry', () async {
    var attempts = 0;
    var tail = false;
    var closed = false;
    Stream<List<int>> chunks() async* {
      try {
        yield Uint8List(LegadoHttpCancellation.maxBatchBytes);
        yield [1];
        tail = true;
        yield [2];
      } finally {
        closed = true;
      }
    }

    final client = LegadoHttpClient(
      client: MockClient.streaming((request, body) async {
        attempts++;
        return http.StreamedResponse(chunks(), 200);
      }),
    );
    final token = LegadoHttpCancellation(batch: true);
    await expectLater(
      token.run(
        () => client.send(
          const LegadoRequestSpec(url: 'https://fixture.test', retry: 2),
        ),
      ),
      throwsA(isA<LegadoResponseTooLarge>()),
    );
    expect(attempts, 1);
    expect(closed, isTrue);
    expect(tail, isFalse);
  });
  test(
    'sample skips blank rows and respects reverse; large DOM keeps relative URLs',
    () async {
      final body =
          '${' ' * 70000}<a></a><a href="/1">first</a><a href="/2">second</a>';
      final service = LegadoBookService(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      addTearDown(service.close);
      await LegadoHttpCancellation(batch: true).run(() async {
        final sample = await service.probeSearch(_fixture, 'first');
        expect(sample.single.bookUrl, 'https://fixture.test/1');
        final reverse = await service.probeSearch(
          _fixture.copyWith(
            ruleSearch: const LegadoSearchRule(
              bookList: '-a',
              name: 'text',
              bookUrl: 'href',
            ),
          ),
          'first',
        );
        expect(reverse.first.name, 'second');
        expect((await service.search(_fixture, 'first')).length, 2);
      });
    },
  );

  test('oversize response does not mark a search rule as broken', () async {
    final client = MockClient(
      (_) async => http.Response.bytes(
        Uint8List(LegadoHttpCancellation.maxBatchBytes + 1),
        200,
      ),
    );
    final result = await LegadoSourceProbe(
      service: LegadoBookService(client: client),
    ).run(_fixture, LegadoCheckOptions.standard);
    expect(result.issue, LegadoCheckIssue.network);
    expect(result.message, contains('4 MiB'));
  });

  test(
    'cancelling large list parsing releases the gate for the next request',
    () async {
      final transport = LegadoHttpClient();
      addTearDown(transport.close);
      final rules = LegadoRuleEngine(
        jsEngine: LegadoJsEngine(httpClient: transport),
      );
      final html = '<a>first</a>' * 10000;
      Future<List<Object>> parse(LegadoHttpCancellation token) => token.run(
        () => rules.evalElements(
          'a',
          content: html,
          ctx: LegadoJsContext(
            source: _fixture,
            baseUrl: _fixture.bookSourceUrl,
          ),
          retainNodes: true,
        ),
      );
      final tokens = List.generate(
        4,
        (_) => LegadoHttpCancellation(batch: true),
      );
      final checks = [
        for (final token in tokens)
          expectLater(
            parse(token),
            throwsA(
              anyOf(
                isA<BackendRequestAborted>(),
                isA<http.RequestAbortedException>(),
              ),
            ),
          ),
      ];
      await Future<void>.delayed(Duration.zero);
      for (final token in tokens) {
        token.cancel();
      }
      await Future.wait(checks);
      expect(
        await parse(LegadoHttpCancellation(batch: true)),
        hasLength(10000),
      );
    },
  );

  test(
    'large catalogue bounds retained rows but keeps late exact matches and single-source results',
    () async {
      final sources = List.generate(
        32,
        (i) => _fixture.copyWith(bookSourceUrl: 'https://s$i.test'),
      );
      final engine = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [],
        legadoCatalogLoader: () async => sources,
        legadoSearchLoader: (s, q) async => [
          for (var i = 0; i < 260; i++)
            LegadoBookItem(
              sourceUrl: s.sourceId,
              sourceName: s.bookSourceName,
              bookUrl: '${s.sourceId}/$i',
              name: i == 259 ? q : 'book$i',
            ),
        ],
      );
      var published = 0;
      final large = await engine.search(
        'target',
        legadoOnly: true,
        onProgress: (_, _, rows, _) {
          published += rows.length;
        },
      );
      expect(large.entries, hasLength(8192));
      expect(published, 8192);
      expect(large.entries.take(32).every((e) => e.title == 'target'), isTrue);
      final single = await engine.search(
        'target',
        legadoOnly: true,
        includeLegado: (s) => s == sources.first,
      );
      expect(single.entries, hasLength(260));
    },
  );

  // Optional offline replay. Keep downloaded source rules and addresses out
  // of the network and JS engines. Use the real catalogue for scheduling.
  const path = String.fromEnvironment('LEGADO_1372');
  if (path.isNotEmpty) {
    test(
      'original declarative selectors match in the worker and foreground',
      () async {
        final catalog = LegadoBookSource.parseJsonText(
          File(path).readAsStringSync(),
        );
        final client = LegadoHttpClient();
        addTearDown(client.close);
        final rules = LegadoRuleEngine(
          jsEngine: LegadoJsEngine(httpClient: client),
          useLegadoOuterHtml: true,
        );
        final selectors = <String>{};

        for (final s in catalog.where((e) => e.canSearchNovels)) {
          final r = s.ruleSearch?.bookList.trim() ?? '';
          if (!RegExp(r'^[a-zA-Z0-9_ .@#\[\]>,!*\$-]+$').hasMatch(r)) continue;

          selectors.add(r);
        }
        const source = LegadoBookSource(
          bookSourceName: 'test',
          bookSourceUrl: 'https://fixture.test',
        );
        final padding = ' ' * 67000;
        final html =
            '<div class="bookbox"><ul><li><a href="/1">first</a></li></ul></div>$padding';
        final json = '{"body":{"books":[{"name":"first"}]}}$padding';
        expect(selectors, isNotEmpty);
        for (final r in selectors) {
          Future<List<Object>> run() => rules.evalElements(
            r,
            content: r.startsWith(r'$') ? json : html,
            ctx: LegadoJsContext(source: source, baseUrl: source.bookSourceUrl),
          );
          final expected = await run();
          expect(
            await LegadoHttpCancellation(batch: true).run(run),
            expected,
            reason: r,
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }

  test(
    'standard checks and aggregate search finish the entire catalogue',
    () async {
      final all = path.isEmpty
          ? List.generate(
              48,
              (i) => _fixture.copyWith(bookSourceUrl: 'https://s$i.test'),
            )
          : await LegadoSourceIo.importFromTextOrUrl(
              File(path).readAsStringSync(),
            );
      final store = LegadoSourceStore.instance;
      await store.init();
      await store.upsertAll(all);
      store.resetForTest();
      await store.init();
      final targets = store.searchableSources;
      if (path.isNotEmpty) {
        expect(all, hasLength(787));
        expect(targets, hasLength(684));
      }
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        return http.Response(switch (req.url.path) {
          '/search' => '<a href="/1">first</a><a href="/2">second</a>',
          '/1' => '<h1>first</h1><a class="toc" href="/toc">toc</a>',
          '/toc' => '<div class="chapter"><a href="/chapter">chapter</a></div>',
          _ => throw StateError('unexpected request'),
        }, 200);
      });
      addTearDown(client.close);
      final batch = LegadoCheckBatch();
      addTearDown(batch.close);
      final results = <LegadoSourceCheckResult>[];
      await batch.run(
        targets,
        LegadoCheckOptions.standard,
        validator: (source) =>
            LegadoSourceProbe(service: LegadoBookService(client: client)).run(
              _fixture.copyWith(bookSourceName: source.bookSourceName),
              LegadoCheckOptions.standard,
            ),
        onResult: (_, r) => results.add(r),
      );
      expect(results, hasLength(targets.length));
      expect(
        results.where((r) => !r.ok).map((r) => r.message).take(3),
        isEmpty,
      );
      expect(calls, targets.length * 3);
      final saved = await store.recordCheckResults({
        for (final s in targets)
          s: LegadoSourceCheckResult(
            sourceUrl: s.sourceId,
            ok: true,
            elapsedMs: 1,
          ),
      });
      expect(saved, hasLength(targets.length));
      var peak = 0, active = 0;
      final service = LegadoBookService(client: client);
      addTearDown(service.close);
      final engine = AggregatedNovelSearchService(
        pluginCatalogLoader: () async => [],
        legadoCatalogLoader: () async => targets,
        legadoSearchLoader: (source, q) async {
          active++;
          if (active > peak) peak = active;
          try {
            final books = await service.search(_fixture, q);
            return [
              for (final b in books)
                LegadoBookItem(
                  sourceUrl: source.sourceId,
                  sourceName: source.bookSourceName,
                  bookUrl: b.bookUrl,
                  name: b.name,
                ),
            ];
          } finally {
            active--;
          }
        },
      );
      final response = await engine.search('first', legadoOnly: true);
      expect(response.failures, isEmpty);
      expect(peak, 4);
      expect(calls, targets.length * 4);
      expect(response.entries, hasLength(targets.length * 2));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
