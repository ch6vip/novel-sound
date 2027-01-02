import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/user_facing_error.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/audio_play_fixture.dart';

void main() {
  const base = 'http://localhost:9000';
  const special = 'id &mode=changed#+/中文%';

  test(
    'book-backed audio goes directly to playback with default tone zero',
    () async {
      final sent = <Uri>[];
      final transport = MockClient((request) async {
        sent.add(request.url);
        return _json(audioPlayFixture(itemId: special));
      });
      addTearDown(transport.close);
      final api = ApiClient(client: transport, baseUrl: base);
      final source = await api.audioSource(special, bookId: special);
      expect(
        sent.single.path,
        '/api/v1/audio/books/id%20%26mode%3Dchanged%23%2B%2F%E4%B8%AD%E6%96%87%25'
        '/chapters/id%20%26mode%3Dchanged%23%2B%2F%E4%B8%AD%E6%96%87%25',
      );
      expect(sent.single.queryParameters, {'tone_id': '0'});
      expect(source.itemId, special);
      expect(source.toneId, '0');
      expect(source.duration, const Duration(milliseconds: 664741));
      final alternate = await api.audioSource(
        special,
        bookId: special,
        toneId: '2',
      );
      expect(sent.last.queryParameters['tone_id'], '2');
      expect(alternate.toneId, '2');
      expect(sent.map((uri) => uri.path), [
        '/api/v1/audio/books/id%20%26mode%3Dchanged%23%2B%2F%E4%B8%AD%E6%96%87%25'
            '/chapters/id%20%26mode%3Dchanged%23%2B%2F%E4%B8%AD%E6%96%87%25',
        '/api/v1/audio/books/id%20%26mode%3Dchanged%23%2B%2F%E4%B8%AD%E6%96%87%25'
            '/chapters/id%20%26mode%3Dchanged%23%2B%2F%E4%B8%AD%E6%96%87%25',
      ]);
    },
  );

  test(
    'playback business failures are not hidden by outer code zero',
    () async {
      final transport = MockClient(
        (_) async => _json({'code': 403, 'message': 'invalid aid'}),
      );
      addTearDown(transport.close);
      await expectLater(
        ApiClient(
          client: transport,
          baseUrl: base,
        ).audioSource('chapter', bookId: 'book'),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            'invalid aid',
          ),
        ),
      );
    },
  );

  test('audio API requires a book ID instead of the speech bridge', () async {
    final transport = MockClient((request) async {
      fail('audioSource must not issue a request without a book ID');
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: base);
    await expectLater(
      api.audioSource(special),
      throwsA(
        isA<ArgumentError>().having((error) => error.name, 'name', 'bookId'),
      ),
    );
  });

  test(
    'voice API reads ordinary book detail and deduplicates its CSV',
    () async {
      late Uri sent;
      final transport = MockClient((request) async {
        sent = request.url;
        return _json({
          'code': 200,
          'data': {'tones': '2, 3,2, 1'},
        });
      });
      addTearDown(transport.close);

      final voices = await ApiClient(
        client: transport,
        baseUrl: base,
      ).audioVoices(special);
      expect(sent.path, endsWith('/detail'));
      // The v1 route carries the book id in the path, so the query is empty.
      expect(sent.pathSegments.sublist(sent.pathSegments.length - 3), [
        'books',
        special,
        'detail',
      ]);
      expect(sent.queryParameters, isEmpty);
      expect(voices.map((voice) => voice.id), ['0', '2', '3', '1']);
    },
  );

  test('optional voices fall back on HTTP, JSON, and nested errors', () async {
    for (final response in [
      _json({'message': '网络错误'}, status: 500),
      http.Response('not json', 200),
      _json({'code': 200, 'data': null}),
      _json({
        'code': 200,
        'data': {'code': 101000, 'message': '无音色数据', 'tones': '2,3'},
      }),
    ]) {
      final transport = MockClient((_) async => response);
      addTearDown(transport.close);
      final voices = await ApiClient(
        client: transport,
        baseUrl: base,
      ).audioVoices('book');
      expect(voices.single.id, '0');
      expect(voices.single.label, '默认音色');
    }

    final transport = MockClient((_) async => throw http.ClientException('离线'));
    addTearDown(transport.close);
    final voices = await ApiClient(
      client: transport,
      baseUrl: base,
    ).audioVoices('book');
    expect(voices.single.id, '0');
  });

  test(
    'comic API returns ordered absolute URLs from the manga bridge',
    () async {
      late Uri sent;
      final transport = MockClient((request) async {
        sent = request.url;
        return _json({
          'code': 200,
          'data': {
            'images': ['/src/b.jpg', 'https://cdn.example/a.jpg', '/src/b.jpg'],
          },
        });
      });
      addTearDown(transport.close);
      final images = await ApiClient(
        client: transport,
        baseUrl: base,
      ).comicImages(special);
      // Comics are their own v1 route; the id travels in the path, so the
      // encoded id must arrive as the last segment.
      expect(sent.pathSegments.sublist(sent.pathSegments.length - 3), [
        'v1',
        'manga',
        special,
      ]);
      expect(sent.queryParameters, isEmpty);
      expect(images.map((image) => image.url), [
        '$base/src/b.jpg',
        'https://cdn.example/a.jpg',
        '$base/src/b.jpg',
      ]);
    },
  );

  test('漫画 110 拒绝优先于图片和不可信错误文本，保留 HTTP 与业务码', () async {
    for (final reply in [
      _json({'code': 110, 'message': '私密地址'}),
      _json({
        'code': 0,
        'data': {
          'code': '110',
          'images': ['/src/page.jpg'],
        },
      }),
      _json({
        'data': {
          'Code': 110,
          'images': ['/src/page.jpg'],
        },
      }),
      _json({
        'images': ['/src/page.jpg'],
        'data': {
          'BaseResp': {'StatusCode': '110'},
        },
      }),
      _json({
        'success': false,
        'error': 'manga chapter: upstream rejected request (code=110)',
      }, status: 500),
    ]) {
      final transport = MockClient((_) async => reply);
      addTearDown(transport.close);
      final api = ApiClient(client: transport, baseUrl: base);
      await expectLater(
        api.comicImages('chapter'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'HTTP', reply.statusCode)
              .having((e) => e.upstreamCode, '业务码', 110)
              .having((e) => userFacingError(e), '提示', '上游拒绝了漫画章节请求（错误码 110）'),
        ),
      );
    }
  });

  test('漫画区分空响应、格式错误、章节错配和旧核心拒绝', () async {
    for (final (reply, hint) in [
      (http.Response('', 200), '空响应'),
      (http.Response(' \t\n', 200), '空响应'),
      (http.Response('<html>', 200), '格式异常'),
      (_json({'error': 'manga chapter: empty response'}, status: 500), '空响应'),
      (_json({'error': 'manga chapter: book mismatch'}, status: 500), '书籍不匹配'),
      (
        _json({'error': 'manga chapter: invalid response'}, status: 500),
        '格式异常',
      ),
      (
        _json({'error': 'manga chapter: chapter mismatch'}, status: 500),
        '章节不匹配',
      ),
      (
        _json({
          'error': 'manga chapter: upstream rejected request',
        }, status: 500),
        '拒绝',
      ),
    ]) {
      final transport = MockClient((_) async => reply);
      addTearDown(transport.close);
      final api = ApiClient(client: transport, baseUrl: base);
      await expectLater(
        api.comicImages('chapter'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'HTTP', reply.statusCode)
              .having((e) => e.upstreamCode, '无虚构业务码', isNull)
              .having((e) => userFacingError(e), '提示', contains(hint)),
        ),
      );
    }
  });

  test('漫画外层 500 不覆盖权限或限流拒绝，也不展示上游正文', () async {
    for (final code in [401, 403, 429]) {
      for (final body in [
        {
          'code': 500,
          'error':
              'manga chapter: upstream rejected request (code=$code) private',
        },
        {
          'Code': 500,
          'data': {
            'base_resp': {'status_code': '$code'},
            'message': 'private',
          },
        },
      ]) {
        final transport = MockClient((_) async => _json(body, status: 500));
        addTearDown(transport.close);
        await expectLater(
          ApiClient(client: transport, baseUrl: base).comicImages('chapter'),
          throwsA(
            isA<ApiException>()
                .having((e) => e.upstreamCode, '业务码', code)
                .having((e) => e.statusCode, 'HTTP', 500)
                .having(
                  (e) => userFacingError(e),
                  '提示',
                  code == 429 ? '漫画章节请求过于频繁，请稍后重试' : '当前没有本章的阅读权限',
                ),
          ),
        );
      }
    }
  });

  test('非 110 业务拒绝仍保留上游错误码并去除响应正文', () async {
    final client = MockClient(
      (_) async =>
          _json({'code': 429, 'message': '私密地址 https://cdn.invalid?token=1'}),
    );
    addTearDown(client.close);
    await expectLater(
      ApiClient(client: client, baseUrl: base).comicImages('chapter'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.upstreamCode, '原始业务码', 429)
            .having((e) => e.message, '提示', '漫画章节请求过于频繁，请稍后重试'),
      ),
    );
  });

  const partial = {
    'images': ['/src/old1.jpg', '/src/old3.jpg'],
    'failed_pages': [2],
    'page_count': 3,
  };
  test('明确缺页时自动取一次完整清单，不混用旧图片', () async {
    final calls = <Uri>[];
    final client = MockClient((request) async {
      calls.add(request.url);
      return _json({
        'code': 200,
        'data': calls.length == 1
            ? partial
            : {
                'images': ['/src/a.jpg', '/src/b.jpg', '/src/c.jpg'],
              },
      });
    });
    addTearDown(client.close);
    final api = ApiClient(client: client, baseUrl: base);
    final pages = await api.comicImages('chapter', bookId: 'book');
    expect(calls, [calls.first, calls.first]);
    expect(pages.map((e) => e.url), [
      for (final x in ['a', 'b', 'c']) '$base/src/$x.jpg',
    ]);
  });
  test('补取后仍缺页、总页数变化或上游拒绝均停止，不保存残章', () async {
    for (final second in [
      partial,
      {
        'images': ['/src/a.jpg'],
      },
      {'code': 110},
    ]) {
      var calls = 0;
      final client = MockClient(
        (_) async => _json(++calls == 1 ? partial : second),
      );
      addTearDown(client.close);
      final api = ApiClient(client: client, baseUrl: base);
      await expectLater(
        api.comicImages('chapter'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.upstreamCode,
            'code',
            second['code'],
          ),
        ),
      );
      expect(calls, 2);
    }
  });
  test('补取图片只使用本次章节请求剩余的时间', () async {
    final transport = _BudgetTransport()..partialFirst = true;
    final api = ApiClient(
      transport: transport,
      comicTimeout: const Duration(seconds: 2),
    );
    expect((await api.comicImages('chapter')).length, 2);
    expect(transport.lastTimeout!.inMilliseconds, lessThan(1990));
    expect(transport.lastTimeout!, greaterThan(Duration.zero));
  });

  test('漫画缺页不能当作完整章节，重试成功后保留页序', () async {
    final replies = [
      {
        'images': ['/src/1.jpg', null, '/src/3.jpg'],
      },
      {
        'images': ['/src/1.jpg'],
        'page_count': '2',
      },
      {
        'page_count': 3,
        'data': {
          'page_count': 2,
          'images': ['/src/1.jpg', '/src/3.jpg'],
        },
      },

      {
        'images': ['/src/1.jpg', '/src/3.jpg'],
        'failed_pages': [4],
        'page_count': 3,
      },
      {
        'images': ['/src/1.jpg', 'data:text/plain,no'],
        'page_count': 2,
      },
      {
        'images': ['/src/1.jpg', '/src/2.jpg', '/src/3.jpg'],
        'failed_pages': <int>[],
        'page_count': 3,
      },
    ];
    final transport = MockClient(
      (_) async => _json({'code': 200, 'data': replies.removeAt(0)}),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: base);
    final invalidCount = replies.length - 1;
    for (var i = 0; i < invalidCount; i++) {
      await expectLater(
        api.comicImages('chapter'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('未加载完整'),
          ),
        ),
      );
    }
    final pages = await api.comicImages('chapter');
    expect(pages.map((p) => p.url), [
      for (var i = 1; i <= 3; i++) '$base/src/$i.jpg',
    ]);
  });

  test('漫画请求能区分设备、目录内容和图片故障且不回显上游地址', () async {
    for (final entry in {
      'get device: device_register: Network("tls")': '设备注册安全连接失败',
      'get device: registered device has no secret key: register_key: Network("dns")':
          'reading.snssdk.com',
      'register_key: HTTP 403': '设备密钥登记请求被拒绝',
      'manga images: failed': '漫画图片加载失败',
      'manga chapter: invalid': '漫画章节获取失败',
    }.entries) {
      final transport = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'error': '${entry.key} 隐私 https://example.org/?sign=abc',
            }),
          ),
          500,
        ),
      );
      addTearDown(transport.close);
      final api = ApiClient(client: transport, baseUrl: base);
      await expectLater(
        api.comicImages('chapter'),
        throwsA(
          isA<ApiException>().having(
            (e) => userFacingError(e),
            '提示',
            allOf(
              contains(entry.value),
              isNot(contains('隐私')),
              isNot(contains('sign=')),
            ),
          ),
        ),
      );
    }
  });

  test('comic API parses the backend content HTML fallback', () async {
    final transport = MockClient(
      (_) async => _json({
        'code': 200,
        'data': {'content': '<img src="/src/page.webp?x=1&amp;y=2">'},
      }),
    );
    addTearDown(transport.close);
    final pages = await ApiClient(
      client: transport,
      baseUrl: base,
    ).comicImages('chapter');
    expect(pages.single.url, '$base/src/page.webp?x=1&y=2');
  });

  test('typed media APIs surface nested upstream business messages', () async {
    final transport = MockClient(
      (_) async => _json({
        'code': 0,
        'message': 'success',
        'data': [
          {
            'code': 101000,
            'message': '章节暂不可用',
            'audio_url': 'https://cdn.example/audio.mp3',
          },
        ],
      }),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: base);
    await expectLater(
      api.audioSource('chapter', bookId: 'book'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          '章节暂不可用',
        ),
      ),
    );
  });

  test(
    'typed media APIs reject empty content rather than reporting success',
    () async {
      final transport = MockClient(
        (_) async => _json({
          'code': 200,
          'data': {'images': [], 'audio_url': ''},
        }),
      );
      addTearDown(transport.close);
      final api = ApiClient(client: transport, baseUrl: base);
      await expectLater(
        api.comicImages('chapter'),
        throwsA(
          isA<ApiException>().having((e) => e.message, 'message', '未获取到漫画图片'),
        ),
      );
    },
  );

  test(
    'long comics receive a bounded budget without extending ordinary requests',
    () async {
      final transport = _BudgetTransport();
      final api = ApiClient(transport: transport);
      await api.comicImages('chapter', bookId: 'book');
      expect(
        transport.lastTimeout?.inMilliseconds,
        inInclusiveRange(
          const Duration(minutes: 3).inMilliseconds,
          const Duration(minutes: 4).inMilliseconds,
        ),
      );
      await api.directory('book', tab: '漫画');
      expect(
        transport.lastTimeout?.inMilliseconds,
        inInclusiveRange(
          const Duration(seconds: 10).inMilliseconds,
          const Duration(seconds: 20).inMilliseconds,
        ),
      );
    },
  );

  test('comic fetch can outlast the ordinary API timeout', () async {
    final transport = MockClient((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      return _json({
        'code': 200,
        'data': {
          'images': ['/src/page.jpg'],
        },
      });
    });
    addTearDown(transport.close);
    final api = ApiClient(
      client: transport,
      baseUrl: base,
      timeout: const Duration(milliseconds: 20),
      comicTimeout: const Duration(milliseconds: 250),
    );
    expect((await api.comicImages('chapter')).single.url, '$base/src/page.jpg');
  });

  for (final stallsBody in [false, true]) {
    test(
      'comic timeout aborts stalled ${stallsBody ? 'body' : 'headers'} and keeps the client usable',
      () async {
        final transport = _AbortAwareMediaClient(stallsBody: stallsBody);
        addTearDown(transport.close);
        final api = ApiClient(
          client: transport,
          baseUrl: base,
          comicTimeout: const Duration(milliseconds: 20),
        );
        await expectLater(
          api.comicImages('stalled'),
          throwsA(isA<TimeoutException>()),
        );
        await transport.aborted.future.timeout(const Duration(seconds: 1));
        expect(await api.search('healthy'), {'code': 200});
      },
    );
  }
}

http.Response _json(Object? body, {int status = 200}) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status);

class _AbortAwareMediaClient extends http.BaseClient {
  _AbortAwareMediaClient({required this.stallsBody});

  final bool stallsBody;
  final aborted = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    // The v1 routes carry the item id in the path, not as a query parameter.
    final segments = request.url.pathSegments;
    if (segments.isEmpty || segments.last != 'stalled') {
      return Future.value(
        http.StreamedResponse(Stream.value(utf8.encode('{"code":200}')), 200),
      );
    }
    final pending = Completer<http.StreamedResponse>();
    final body = StreamController<List<int>>();
    if (stallsBody) pending.complete(http.StreamedResponse(body.stream, 200));
    (request as http.AbortableRequest).abortTrigger!.then((_) {
      aborted.complete();
      final error = http.RequestAbortedException(request.url);
      if (stallsBody) {
        body.addError(error);
        body.close().ignore();
      } else {
        pending.completeError(error);
        body.close().ignore();
      }
    });
    return pending.future;
  }
}

class _BudgetTransport extends BackendTransport {
  Duration? lastTimeout;
  bool partialFirst = false;

  @override
  String get baseUrl => 'http://localhost:9000';

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async {
    if (partialFirst) {
      final first = lastTimeout == null;
      lastTimeout = timeout;
      await Future<void>.delayed(const Duration(milliseconds: 25));
      return BackendResponse(
        200,
        utf8.encode(
          jsonEncode({
            'images': ['/src/a.jpg', if (!first) '/src/b.jpg'],
            'page_count': 2,
            if (first) 'failed_pages': [2],
          }),
        ),
        'application/json',
      );
    }
    lastTimeout = timeout;
    return BackendResponse(
      200,
      utf8.encode('{"code":200,"data":{"images":["/src/page.jpg"]}}'),
      'application/json',
    );
  }
}
