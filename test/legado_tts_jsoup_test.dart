import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_script.dart';

LegadoHttpTtsRule rule(String script, String origin) => LegadoHttpTtsRule(
  id: 'jsoup-${script.hashCode}',
  name: '兼容接口',
  urlRule: origin,
  script: script,
  scriptAllowed: true,
  allowLocalTarget: true,
);

Map body(Map request) => jsonDecode(utf8.decode(base64Decode(request['body'])));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
  });

  Future<HttpServer> server(Future<void> Function(HttpRequest) serve) async {
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    host.listen(serve);
    addTearDown(() => host.close(force: true));
    return host;
  }

  test(
    'Jsoup POST and nested synchronous helper use bounded real HTTP',
    () async {
      final got = Completer<(String, String, String?)>();
      final host = await server((r) async {
        got.complete((
          r.method,
          await utf8.decoder.bind(r).join(),
          r.headers.value('x-user-token'),
        ));
        r.response.headers.set('x-reply', 'present');
        r.response.statusCode = 201;
        r.response.write('approved');
        await r.response.close();
      });
      final result = body(
        await LegadoTtsScript.request(
          rule(r'''
function endpoint(text) {
 var connection=Packages.org.jsoup.Jsoup.connect('/auth')
  .method(Packages.org.jsoup.Connection.Method.POST)
  .ignoreContentType(true).ignoreHttpErrors(true).followRedirects(false)
  .timeout(3000).maxBodySize(1024).header('X-User-Token','local-user-token')
  .requestBody(text);
 return connection.execute();
}
function synthesize(text){var response=endpoint(text);return {url:'/audio',body:{
 body:response.body(),status:response.statusCode(),header:response.header('X-Reply'),
 noJvm:typeof Packages.java,noLoader:typeof Packages.org.jsoup.Jsoup.loadClass
}};}
''', 'http://127.0.0.1:${host.port}'),
          '中文正文',
          1,
        ),
      );
      expect(await got.future, ('POST', '中文正文', 'local-user-token'));
      expect(result, {
        'body': 'approved',
        'status': 201,
        'header': 'present',
        'noJvm': 'undefined',
        'noLoader': 'undefined',
      });
    },
  );

  test(
    'original Translator SSML and HTTP helper work with a user-owned local endpoint',
    () async {
      final rows = <(String, String?)>[];
      final audio = [73, 68, 51, 4, 0, 0, 0, 0, 0, 0];
      final host = await server((r) async {
        rows.add((
          await utf8.decoder.bind(r).join(),
          r.headers.value('authorization'),
        ));
        if (r.uri.path == '/auth') {
          r.response.headers.contentType = ContentType.json;
          r.response.write('{"token":"local-response-token"}');
        } else {
          r.response.headers.contentType = ContentType('audio', 'mpeg');
          r.response.add(audio);
        }
        await r.response.close();
      });
      final origin = 'http://127.0.0.1:${host.port}';
      // Reuse the original SSML and Jsoup helper. No vendor client signature or
      // vendor endpoint is called. This adapter uses an explicitly supplied key.
      final original = File(
        'test/fixtures/tts/ng_microsoft_translator.js',
      ).readAsStringSync();
      final script =
          '''$original
TRANSLATOR_AUTH_URL=${jsonEncode('$origin/auth')};
function synthesize(text,voice,params,options,ctx){
 var response=translatorAuthRequest({'Authorization':'Bearer local-user-key'},3);
 var endpoint=JSON.parse(response.body());
 return {url:'/audio',method:'POST',headers:{Authorization:endpoint.token},
  body:buildTranslatorSsml(text,voice,params,ctx),
  requestContentType:'application/ssml+xml',audioContentType:'audio/mpeg'};
}
''';
      final result = await LegadoHttpTtsSynthesizer().synthesize(
        rule: rule(script, origin),
        text: '你好<&',
        rate: 1,
      );
      expect(result.bytes, audio);
      expect(rows, hasLength(2));
      expect(rows.first, ('', 'Bearer local-user-key'));
      expect(rows.last.$2, 'local-response-token');
      expect(rows.last.$1, contains('你好&lt;&amp;'));
      expect(rows.last.$1, contains('zh-CN-YunxiNeural'));
    },
  );

  test('source scratch values are isolated between invocations', () async {
    final source = rule(r'''
function synthesize(){var prior=source.get('token');source.put('token','temporary');return {url:'/audio',body:{prior:prior,stored:source.get('token')}};}
''', 'https://speech.example.test');
    for (var i = 0; i < 2; i++) {
      expect(body(await LegadoTtsScript.request(source, '正文', 1)), {
        'prior': '',
        'stored': 'temporary',
      });
    }
  });

  for (final expression in [
    "Packages.org.jsoup.Jsoup.connect('/auth').header('X-Chain','yes').execute().body()",
    "(Packages.org.jsoup.Jsoup.connect('/auth').header('X-Chain','yes')).execute().body()",
    "connection.header('X-Chain','yes').method(Packages.org.jsoup.Connection.Method.POST).requestBody('local-body').execute().body()",
  ]) {
    test('fluent Jsoup expression awaits its response $expression', () async {
      final requests = <(String, String, String?)>[];
      final host = await server((r) async {
        requests.add((
          r.method,
          await utf8.decoder.bind(r).join(),
          r.headers.value('x-chain'),
        ));
        r.response.write('chain-approved');
        await r.response.close();
      });
      final result = body(
        await LegadoTtsScript.request(
          rule('''
function endpoint(){var connection=Packages.org.jsoup.Jsoup.connect('/auth');return $expression;}
function synthesize(){return {url:'/audio',body:{response:endpoint()}};}
''', 'http://127.0.0.1:${host.port}'),
          '正文',
          1,
        ),
      );
      expect(result, {'response': 'chain-approved'});
      expect(requests, [
        expression.startsWith('connection')
            ? ('POST', 'local-body', 'yes')
            : ('GET', '', 'yes'),
      ]);
    });
  }

  for (final declaration in [
    "function f(c){return [1,2].map(function(n){return c.header().execute(n).body();});}return f({header:function(){return this;},execute:function(n){return {body:function(){return n+1;}};}});",
    "function f(Packages){return [1,2].map(function(n){return Packages.org.jsoup.Jsoup.connect().header().execute(n).body();});}var fake={connect:function(){return {header:function(){return this;},execute:function(n){return {body:function(){return n+1;}};}};}};return f({org:{jsoup:{Jsoup:fake}}});",
  ]) {
    test('fluent local receivers remain synchronous $declaration', () async {
      final result = body(
        await LegadoTtsScript.request(
          rule('''
function values(){var c=Packages.org.jsoup.Jsoup.connect('/');$declaration}
function synthesize(){return {url:'/audio',body:{values:values()}};}
''', 'https://speech.example.test'),
          '正文',
          1,
        ),
      );
      expect(result, {
        'values': [2, 3],
      });
    });
  }

  test('fluent requests retain the cross-origin credential boundary', () async {
    await expectLater(
      LegadoTtsScript.request(
        rule(r'''
function synthesize(){return {url:'/audio',body:Packages.org.jsoup.Jsoup.connect('https://other.example.test/auth').header('Authorization','private').execute().body()};}
''', 'https://speech.example.test'),
        '正文',
        1,
      ),
      throwsA(
        isA<LegadoHttpTtsException>().having(
          (e) => e.message,
          'reason',
          contains('同一服务器'),
        ),
      ),
    );
  });

  test('ordinary synchronous execute callbacks are unchanged', () async {
    final source = rule(r'''
function synthesize(){var own={execute:function(n){return n+1;}};return {url:'/audio',body:{values:[1,2].map(function(n){return own.execute(n);})}};}
''', 'https://speech.example.test');
    expect(body(await LegadoTtsScript.request(source, '正文', 1)), {
      'values': [2, 3],
    });
  });

  for (final declaration in [
    "function f(){var c={execute:function(n){return n+1;}};return [1,2].map(function(n){return c.execute(n);});}return f();",
    "function f(c){return [1,2].map(function(n){return c.execute(n);});}return f({execute:function(n){return n+1;}});",
  ]) {
    test('a local binding shadows a Jsoup receiver $declaration', () async {
      final script =
          '''
function values(){var c=Packages.org.jsoup.Jsoup.connect('/');$declaration}
function synthesize(){return {url:'/audio',body:{values:values()}};}
''';
      expect(
        body(
          await LegadoTtsScript.request(
            rule(script, 'https://speech.example.test'),
            '正文',
            1,
          ),
        ),
        {
          'values': [2, 3],
        },
      );
    });
  }

  for (final unsafe in [
    ".followRedirects(true)",
    ".maxBodySize(0)",
    ".maxBodySize(262145)",
  ]) {
    test('Jsoup rejects unsupported configuration $unsafe', () async {
      await expectLater(
        LegadoTtsScript.request(
          rule(
            "function synthesize(){return Packages.org.jsoup.Jsoup.connect('/auth')$unsafe.execute();}",
            'https://speech.example.test',
          ),
          '正文',
          1,
        ),
        throwsFormatException,
      );
    });
  }

  test('Jsoup response byte limit is enforced before exposing text', () async {
    final host = await server((r) async {
      await r.drain();
      r.response.write('x' * 2048);
      await r.response.close();
    });
    await expectLater(
      LegadoTtsScript.request(
        rule(
          "function synthesize(){var c=Packages.org.jsoup.Jsoup.connect('/').maxBodySize(16);var r=c.execute();return {url:'/audio',body:r.body()};}",
          'http://127.0.0.1:${host.port}',
        ),
        '正文',
        1,
      ),
      throwsA(
        isA<LegadoHttpTtsException>().having(
          (e) => e.message,
          'reason',
          contains('大小限制'),
        ),
      ),
    );
  });

  test('Jsoup cannot forward credentials to a different origin', () async {
    await expectLater(
      LegadoTtsScript.request(
        rule(
          "function synthesize(){var c=Packages.org.jsoup.Jsoup.connect('https://other.example.test/auth').header('Authorization','private');return c.execute();}",
          'https://speech.example.test',
        ),
        '正文',
        1,
      ),
      throwsA(
        isA<LegadoHttpTtsException>().having(
          (e) => e.message,
          'reason',
          contains('同一服务器'),
        ),
      ),
    );
  });
}
