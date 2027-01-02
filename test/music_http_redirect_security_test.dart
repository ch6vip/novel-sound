import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_http_client.dart';
import 'package:fqapp/services/music/music_models.dart';

void main() {
  final servers = <HttpServer>[];
  final clients = <MusicHttpClient>[];
  Future<HttpServer> server(void Function(HttpRequest) handle) async {
    final value = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    servers.add(value);
    value.listen(handle);
    return value;
  }

  MusicHttpClient client(Set<String> domains) {
    final value = MusicHttpClient(
      MusicPlatform.qq,
      domains,
      allowLoopbackHttp: true,
    );
    clients.add(value);
    return value;
  }

  String url(HttpServer host, String path, {String name = '127.0.0.1'}) =>
      'http://$name:${host.port}$path';
  Map<String, String?> received(HttpRequest request) => {
    'session': request.headers.value(HttpHeaders.cookieHeader),
    'auth': request.headers.value(HttpHeaders.authorizationHeader),
    'custom': request.headers.value('x-test-key'),
    'ua': request.headers.value(HttpHeaders.userAgentHeader),
  };
  tearDown(() async {
    for (final value in clients) {
      value.close();
    }
    for (final value in servers) {
      await value.close(force: true);
    }
    clients.clear();
    servers.clear();
  });

  test('an automatic redirect cannot leave the allowed domains', () async {
    var targetCalls = 0;
    late HttpServer host;
    host = await server((request) async {
      if (request.uri.path == '/start') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          url(host, '/target', name: 'localhost'),
        );
      } else {
        targetCalls++;
      }
      await request.response.close();
    });
    await expectLater(
      client({'127.0.0.1'}).get(url(host, '/start')),
      throwsA(isA<MusicProviderException>()),
    );
    expect(targetCalls, 0);
  });

  test('disabled redirects return the original login response', () async {
    final host = await server((request) async {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(
        HttpHeaders.locationHeader,
        'https://unapproved.example/',
      );
      request.response.headers.add(
        HttpHeaders.setCookieHeader,
        'qrsig=initial; Path=/; HttpOnly',
      );
      await request.response.close();
    });
    final http = client({'127.0.0.1'});
    final result = await http.get(url(host, '/login'), followRedirects: false);
    expect(result.status, HttpStatus.found);
    expect(result.header('location'), 'https://unapproved.example/');
    expect(http.cookie('qrsig', host: '127.0.0.1'), 'initial');
  });

  test('same-origin redirects keep headers and intermediate cookies', () async {
    final host = await server((request) async {
      if (request.uri.path == '/start') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/target');
        request.response.headers.add(
          HttpHeaders.setCookieHeader,
          'session=step-one; Path=/',
        );
      } else {
        request.response.write(jsonEncode(received(request)));
      }
      await request.response.close();
    });
    final result = await client({'127.0.0.1'}).get(
      url(host, '/start'),
      headers: {
        HttpHeaders.cookieHeader: ['explicit', 'one'].join('='),
        HttpHeaders.authorizationHeader: 'test-only-auth',
        'X-Test-Key': 'test-only-key',
      },
    );
    final headers = result.json();
    expect(headers['session'], contains('session=step-one'));
    expect(headers['session'], contains('explicit=one'));
    expect(headers['auth'], 'test-only-auth');
    expect(headers['custom'], 'test-only-key');
  });

  test(
    'cross-origin redirects remove explicit credentials and rebuild cookies',
    () async {
      final target = await server((request) async {
        request.response.write(jsonEncode(received(request)));
        await request.response.close();
      });
      final origin = await server((request) async {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          url(target, '/target'),
        );
        request.response.headers.add(
          HttpHeaders.setCookieHeader,
          'jar=host-scoped; Path=/',
        );
        await request.response.close();
      });
      final result = await client({'127.0.0.1'}).get(
        url(origin, '/start'),
        headers: {
          HttpHeaders.cookieHeader: ['explicit', 'one'].join('='),
          HttpHeaders.authorizationHeader: 'test-only-auth',
          'X-Test-Key': 'test-only-key',
          HttpHeaders.userAgentHeader: 'music-test',
        },
      );
      final headers = result.json();
      expect(headers['session'], 'jar=host-scoped');
      expect(headers['auth'], isNull);
      expect(headers['custom'], isNull);
      expect(headers['ua'], 'music-test');
    },
  );

  test('redirect response cookies belong to the responding host', () async {
    final target = await server((request) async {
      request.response.headers.add(
        HttpHeaders.setCookieHeader,
        'target=localhost-only; Path=/',
      );
      await request.response.close();
    });
    final origin = await server((request) async {
      if (request.uri.path == '/start') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          url(target, '/target', name: 'localhost'),
        );
        request.response.headers.add(
          HttpHeaders.setCookieHeader,
          'source=ip-only; Path=/',
        );
      } else {
        request.response.write(jsonEncode(received(request)));
      }
      await request.response.close();
    });
    final http = client({'127.0.0.1', 'localhost'});
    await http.get(url(origin, '/start'));
    expect(
      http.snapshotCookies().map(
        (cookie) => (cookie['name'], cookie['domain']),
      ),
      containsAll([('source', '127.0.0.1'), ('target', 'localhost')]),
    );
    expect(http.cookie('target', host: '127.0.0.1'), isEmpty);
    expect(
      (await http.get(url(origin, '/probe'))).json()['session'],
      'source=ip-only',
    );
  });

  test('POST 303 switches to GET without sending the body again', () async {
    final host = await server((request) async {
      final body = await utf8.decoder.bind(request).join();
      if (request.uri.path == '/start') {
        expect(request.method, 'POST');
        expect(body, 'key=value');
        request.response.statusCode = HttpStatus.seeOther;
        request.response.headers.set(HttpHeaders.locationHeader, '/target');
      } else {
        request.response.write(
          jsonEncode({
            'method': request.method,
            'body': body,
            'type': request.headers.value(HttpHeaders.contentTypeHeader),
          }),
        );
      }
      await request.response.close();
    });
    final result = await client({
      '127.0.0.1',
    }).postForm(url(host, '/start'), {'key': 'value'});
    expect(result.json(), {'method': 'GET', 'body': '', 'type': null});
  });

  test('POST 302 retains the existing non-following behavior', () async {
    var targetCalls = 0;
    final host = await server((request) async {
      await request.drain<void>();
      if (request.uri.path == '/start') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/target');
      } else {
        targetCalls++;
      }
      await request.response.close();
    });
    final result = await client({
      '127.0.0.1',
    }).postForm(url(host, '/start'), {'key': 'value'});
    expect(result.status, HttpStatus.found);
    expect(targetCalls, 0);
  });

  test('redirect cycles stop after five hops', () async {
    var calls = 0;
    final host = await server((request) async {
      calls++;
      request.response.statusCode = HttpStatus.temporaryRedirect;
      request.response.headers.set(HttpHeaders.locationHeader, '/again');
      await request.response.close();
    });
    await expectLater(
      client({'127.0.0.1'}).get(url(host, '/again')),
      throwsA(isA<MusicProviderException>()),
    );
    expect(calls, 6);
  });

  test('cookies without a Path use the response directory', () async {
    final host = await server((request) async {
      if (request.uri.path == '/login/start') {
        request.response.headers.add(
          HttpHeaders.setCookieHeader,
          'limited=login-only',
        );
      } else {
        request.response.write(jsonEncode(received(request)));
      }
      await request.response.close();
    });
    final http = client({'127.0.0.1'});
    await http.get(url(host, '/login/start'));
    expect(
      (await http.get(url(host, '/login/check'))).json()['session'],
      'limited=login-only',
    );
    expect((await http.get(url(host, '/other'))).json()['session'], isNull);
  });
}
