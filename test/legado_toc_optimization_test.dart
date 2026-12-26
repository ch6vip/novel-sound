import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_rule_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('simple JSON paths and templates keep row values isolated', () async {
    final httpClient = LegadoHttpClient(
      client: MockClient((_) async => http.Response('', 200)),
    );
    final engine = LegadoRuleEngine(
      jsEngine: LegadoJsEngine(httpClient: httpClient),
    );
    const source = LegadoBookSource(
      bookSourceUrl: 'https://row.example.test',
      bookSourceName: '行解析',
    );
    final ctx = LegadoJsContext(
      source: source,
      baseUrl: 'https://row.example.test',
      variables: {'bid': '9'},
    );

    const rowA =
        '{"id":1001,"title":"第一章","url":"https://row.example.test/c/1001",'
        '"nested":{"name":"甲"},"tags":["a","b"]}';
    const rowB =
        '{"id":1002,"title":"第二章","url":"https://row.example.test/c/1002"}';

    expect(await engine.evalString(r'$.title', content: rowA, ctx: ctx), '第一章');
    expect(
      await engine.evalString(r'$.nested.name', content: rowA, ctx: ctx),
      '甲',
    );
    expect(await engine.evalString(r'$.missing', content: rowA, ctx: ctx), '');
    expect(
      await engine.evalString(
        r'https://row.example.test/read?bid={{@get:bid}}&cid={{$.id}}',
        content: rowA,
        ctx: ctx,
      ),
      'https://row.example.test/read?bid=9&cid=1001',
    );
    expect(await engine.evalString(r'$.title', content: rowB, ctx: ctx), '第二章');
    expect(await engine.evalElements(r'$.tags', content: rowA, ctx: ctx), [
      'a',
      'b',
    ]);
  });

  test(
    'TOC cache avoids refetching large directories until book changes',
    () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'rows': [
                {
                  'id': 1 + requests * 10,
                  'title': '第1章',
                  'url': 'https://toc.example.test/1',
                },
                {
                  'id': 2 + requests * 10,
                  'title': '第2章',
                  'url': 'https://toc.example.test/2',
                },
              ],
            }),
          ),
          200,
        );
      });
      final service = LegadoBookService(client: client);
      addTearDown(service.close);

      const source = LegadoBookSource(
        bookSourceUrl: 'https://toc.example.test',
        bookSourceName: '目录缓存测试',
        ruleToc: LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl: r'$.url',
        ),
      );
      const book = LegadoBookItem(
        sourceUrl: 'https://toc.example.test',
        sourceName: '目录缓存测试',
        bookUrl: 'https://toc.example.test/book/1',
        tocUrl: 'https://toc.example.test/toc/1',
        name: '帝霸',
        lastChapter: '第2章',
      );

      final first = await service.toc(source, book);
      final second = await service.toc(source, book);
      expect(first.map((c) => c.title), ['第1章', '第2章']);
      expect(second.map((c) => c.title), ['第1章', '第2章']);
      expect(requests, 1);

      final changed = await service.toc(
        source,
        LegadoBookItem(
          sourceUrl: book.sourceUrl,
          sourceName: book.sourceName,
          bookUrl: book.bookUrl,
          tocUrl: book.tocUrl,
          name: book.name,
          lastChapter: '第3章',
        ),
      );
      expect(requests, 2);
      expect(changed.first.index, 0);
    },
  );

  test(
    'TOC disk cache survives service restarts and serves cachedToc offline',
    () async {
      final dir = await Directory.systemTemp.createTemp('fqapp-toc-disk-');
      addTearDown(() async {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      });
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'rows': [
                {
                  'id': 1,
                  'title': '第1章',
                  'url': 'https://toc.example.test/disk/1',
                },
                {
                  'id': 2,
                  'title': '第2章',
                  'url': 'https://toc.example.test/disk/2',
                },
              ],
            }),
          ),
          200,
        );
      });
      const source = LegadoBookSource(
        bookSourceUrl: 'https://toc.example.test',
        bookSourceName: '磁盘缓存测试',
        ruleToc: LegadoTocRule(
          chapterList: r'$.rows[*]',
          chapterName: r'$.title',
          chapterUrl: r'$.url',
        ),
      );
      const book = LegadoBookItem(
        sourceUrl: 'https://toc.example.test',
        sourceName: '磁盘缓存测试',
        bookUrl: 'https://toc.example.test/book/2',
        tocUrl: 'https://toc.example.test/toc/2',
        name: '磁盘目录',
        lastChapter: '第2章',
      );

      final first = LegadoBookService(
        client: client,
        tocCacheDirectoryProvider: () async => dir,
      );
      expect((await first.toc(source, book)).length, 2);
      expect(requests, 1);
      first.close();

      var offlineRequests = 0;
      final second = LegadoBookService(
        client: MockClient((_) async {
          offlineRequests++;
          return http.Response('offline', 500);
        }),
        tocCacheDirectoryProvider: () async => dir,
      );
      addTearDown(second.close);

      final cached = await second.cachedToc(source, book);
      expect(cached?.map((c) => c.title).toList(), ['第1章', '第2章']);
      final loaded = await second.toc(source, book);
      expect(loaded.map((c) => c.title).toList(), ['第1章', '第2章']);
      expect(loaded.first.index, 0);
      expect(offlineRequests, 0);

      final changed = await second.cachedToc(
        source,
        LegadoBookItem(
          sourceUrl: book.sourceUrl,
          sourceName: book.sourceName,
          bookUrl: book.bookUrl,
          tocUrl: book.tocUrl,
          name: book.name,
          lastChapter: '第3章',
        ),
      );
      expect(changed, isNull);
    },
  );
}
