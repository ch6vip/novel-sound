import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_script.dart';

LegadoHttpTtsRule _rule(String script, {String? origin}) =>
    LegadoHttpTtsRule.fromJson({
      'name': '脚本请求元数据',
      'url': origin ?? 'https://tts.example.org',
      'script': script,
      'allowLocalTarget': origin != null,
    }).copyWith(scriptAllowed: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'NG audioType is a default format while explicit JSON contentType stays strict',
    () async {
      const source = '''
// @name Format defaults
// @uuid format-defaults
// @url https://tts.example.org
// @audioType audio/wav
function synthesize(){return {url:'/speech',audioContentType:'audio/mpeg'};}
''';
      final rule = LegadoHttpTtsRule.importJson(
        source,
      ).single.copyWith(scriptAllowed: true);
      final request = await LegadoTtsScript.request(rule, '正文', 1);
      expect(request['audioContentType'], 'audio/mpeg');
      expect(request['responseContentType'], isNull);
      final fallback = LegadoHttpTtsRule.importJson(
        source.replaceFirst(
          "url:'/speech',audioContentType:'audio/mpeg'",
          "url:'/speech'",
        ),
      ).single.copyWith(scriptAllowed: true);
      expect(
        (await LegadoTtsScript.request(fallback, '正文', 1))['audioContentType'],
        'audio/wav',
      );
      final strict = await LegadoTtsScript.request(
        rule.copyWith(contentType: 'audio/wav'),
        '正文',
        1,
      );
      expect(strict['responseContentType'], 'audio/wav');
    },
  );

  test(
    'script URL descriptor contentType applies only to the request body',
    () async {
      final request = await LegadoTtsScript.request(
        _rule('''
function synthesize(text){return {url:'/speech,'+JSON.stringify({
  method:'POST',contentType:'application/json',body:{text:text}
})};}
'''),
        '中文 {{speakText}}',
        1,
      );
      expect((request['headers'] as Map)['content-type'], 'application/json');
      expect(request.containsKey('audioContentType'), isFalse);
      expect(jsonDecode(utf8.decode(base64Decode(request['body'] as String))), {
        'text': '中文 {{speakText}}',
      });
      final legacy = await LegadoTtsScript.request(
        _rule(
          "function synthesize(){return {url:'/speech',contentType:'audio/mpeg'};}",
        ),
        '正文',
        1,
      );
      expect(legacy['audioContentType'], 'audio/mpeg');
    },
  );

  test(
    'script request body bytes and generated Content-Type use the same charset',
    () async {
      final request = await LegadoTtsScript.request(
        _rule(
          "function synthesize(text){return {url:'/speech',charset:'GBK',body:text};}",
        ),
        '中文',
        1,
      );
      expect(base64Decode(request['body'] as String), [0xd6, 0xd0, 0xce, 0xc4]);
      expect(
        (request['headers'] as Map)['content-type'],
        'text/plain; charset=GBK',
      );
      final fromHeader = await LegadoTtsScript.request(
        _rule(
          "function synthesize(text){return {url:'/speech',headers:{'Content-Type':'text/plain; charset=GBK'},body:text};}",
        ),
        '中文',
        1,
      );
      expect(base64Decode(fromHeader['body'] as String), [
        0xd6,
        0xd0,
        0xce,
        0xc4,
      ]);
      await expectLater(
        LegadoTtsScript.request(
          _rule(
            "function synthesize(text){return {url:'/speech',charset:'GBK',headers:{'Content-Type':'text/plain; charset=UTF-8'},body:text};}",
          ),
          '中文',
          1,
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('字符集冲突'),
          ),
        ),
      );
    },
  );

  test(
    'controlled HTTP helpers respect header charset and reject conflicting descriptors before sending',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final received = Completer<List<int>>();
      var calls = 0;
      server.listen((request) async {
        calls++;
        received.complete(
          await request.fold<List<int>>([], (all, bytes) => all..addAll(bytes)),
        );
        request.response.write('ok');
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';
      final rule = _rule('function voices(){return [];}', origin: origin);
      final transport = LegadoHttpTtsSynthesizer();
      final cancellation = BackendRequest();
      addTearDown(cancellation.cancel);
      final response = await transport.scriptTextRequest(
        rule: rule,
        cancellation: cancellation,
        request: {
          'url': '/helper',
          'method': 'POST',
          'headers': {'Content-Type': 'text/plain; charset=GBK'},
          'body': '中文',
        },
        beforeSend: () async {},
      );
      expect(response['body'], 'ok');
      expect(await received.future, [0xd6, 0xd0, 0xce, 0xc4]);
      await expectLater(
        transport.scriptTextRequest(
          rule: rule,
          cancellation: cancellation,
          request: {
            'url':
                '/helper,${jsonEncode({
                  'charset': 'GBK',
                  'headers': {'Content-Type': 'text/plain; charset=UTF-8'},
                })}',
            'method': 'POST',
            'body': '中文',
          },
          beforeSend: () async {},
        ),
        throwsFormatException,
      );
      expect(calls, 1);
    },
  );
}
