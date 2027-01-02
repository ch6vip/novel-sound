import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_script.dart';

LegadoHttpTtsRule _rule(
  String script, {
  String origin = 'https://tts.example.org',
  bool local = false,
  String? voice,
  Map<String, String> options = const {},
}) => LegadoHttpTtsRule.fromJson({
  'id': 'bridge-${script.hashCode}',
  'name': '桥接测试',
  'base_url': origin,
  'script': script,
  'allowLocalTarget': local,
  'active_voice_id': ?voice,
  'option_values': options,
}).copyWith(scriptAllowed: true);

Map _body(Map request) =>
    jsonDecode(utf8.decode(base64Decode(request['body'] as String))) as Map;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
  });
  networkRegressions();

  Future<HttpServer> server(void Function(HttpRequest) handler) async {
    final result = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    result.listen(handler);
    addTearDown(() => result.close(force: true));
    return result;
  }

  test('NG pure java helpers run in the real isolated interpreter', () async {
    final result = _body(
      await LegadoTtsScript.request(
        _rule(r'''
function synthesize(){return {url:'/speech',body:{
  encoded:java.encodeURI('空 格+'),gbk:java.encodeURI('中文','GBK'),
  base64:java.base64Encode('你好'),decoded:java.base64Decode('5L2g5aW9'),
  url64:java.base64Encode('??>',11),bytes:java.base64DecodeToByteArray('/wA='),
  hex:java.hexEncodeToString('你好'),unhex:java.hexDecodeToString('e4bda0e5a5bd'),
  signed:java.strToBytes('中','GBK'),string:java.bytesToStr([-42,-48],'GBK'),
  md5:java.md5Encode('abc'),md516:java.md5Encode16('abc'),
  digest:java.digestHex('abc','SHA-256'),digest64:java.digestBase64Str('abc','SHA-256'),
  hmac:java.HMacHex('abc','HmacSHA256','key'),uuid:java.randomUUID(),
  source:source.getKey(),tag:sourceApi.getTag(),
  nativeAccess:[typeof Packages,typeof Java,typeof require,typeof fetch]
}};}
'''),
        '正文',
        1,
      ),
    );
    expect(result['encoded'], '%E7%A9%BA+%E6%A0%BC%2B');
    expect(result['gbk'], '%D6%D0%CE%C4');
    expect(result['base64'], '5L2g5aW9');
    expect(result['decoded'], '你好');
    expect(result['url64'], 'Pz8-');
    expect(result['bytes'], [-1, 0]);
    expect(result['hex'], 'e4bda0e5a5bd');
    expect(result['unhex'], '你好');
    expect(result['signed'], [-42, -48]);
    expect(result['string'], '中');
    expect(result['md5'], md5.convert(utf8.encode('abc')).toString());
    expect(result['md516'], result['md5'].toString().substring(8, 24));
    expect(result['digest'], sha256.convert(utf8.encode('abc')).toString());
    expect(
      result['digest64'],
      base64Encode(sha256.convert(utf8.encode('abc')).bytes),
    );
    expect(
      result['hmac'],
      Hmac(sha256, utf8.encode('key')).convert(utf8.encode('abc')).toString(),
    );
    expect(
      result['uuid'],
      matches(
        r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
      ),
    );
    expect(result['source'], startsWith('ttsEngineV2:'));
    expect(result['tag'], '桥接测试');
    expect(result['nativeAccess'], [
      'object',
      'undefined',
      'undefined',
      'undefined',
    ]);
  });

  test(
    'unmodified NG MultiTTS dynamically loads a selected voice and synthesizes on loopback',
    () async {
      final paths = <String>[];
      final received = Completer<Map<String, String>>();
      final host = await server((request) async {
        paths.add(request.uri.path);
        if (request.uri.path == '/voices') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'data': {
                'catalog': {
                  'local': [
                    {'id': 'other', 'name': '其他'},
                    {'id': 'selected', 'name': '选定音色', 'language': 'zh-CN'},
                  ],
                },
              },
            }),
          );
        } else {
          received.complete(request.uri.queryParameters);
          request.response.headers.set('content-type', 'audio/mpeg');
          request.response.add([73, 68, 51, 1, 2, 3, 4, 5]);
        }
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${host.port}';
      final script = File(
        'test/fixtures/tts/ng_multitts_forwarder.js',
      ).readAsStringSync();
      final rule = _rule(
        script,
        origin: origin,
        local: true,
        voice: 'selected',
        options: {'baseUrl': origin},
      );
      final audio = await LegadoHttpTtsSynthesizer().synthesize(
        rule: rule,
        text: '正文 {{speakText}} 🔊',
        rate: 1.2,
      );
      final query = await received.future;
      expect(paths, ['/voices', '/forward']);
      expect(query['voice'], 'selected');
      expect(query['text'], '正文 {{speakText}} 🔊');
      expect(query['speed'], '60');
      expect(audio.bytes.take(3), [73, 68, 51]);
    },
  );

  test(
    'dynamic selection preserves metadata and selected style, and rejects missing voice',
    () async {
      const script = r'''
function voices(){return [{id:'v',name:'动态',language:'zh-CN',extra:{styles:[{id:'soft',name:'温柔',value:'provider-soft'}]}}];}
function synthesize(text,voice){return {url:'/speech',body:voice};}
''';
      final rule = _rule(
        script,
        voice: 'v',
      ).copyWith(selectedVoiceStyles: {'v': 'soft'});
      final voice = _body(await LegadoTtsScript.request(rule, '正文', 1));
      expect(voice['id'], 'v');
      expect(voice['language'], 'zh-CN');
      expect(voice['style_value'], 'provider-soft');
      await expectLater(
        LegadoTtsScript.request(
          rule.copyWith(selectedToneId: 'missing'),
          '正文',
          1,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'synchronous ajax/connect/get/post/head and URL descriptors retain literal data',
    () async {
      final rows = <Map<String, Object?>>[];
      final host = await server((request) async {
        final text = await utf8.decoder.bind(request).join();
        rows.add({
          'path': request.uri.path,
          'method': request.method,
          'body': text,
          'authorization': request.headers.value('authorization'),
          'custom': request.headers.value('x-custom'),
        });
        request.response.headers.set('x-answer', 'yes');
        if (request.uri.path == '/empty') {
          request.response.statusCode = 204;
        } else {
          request.response.write(request.uri.path);
        }
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${host.port}';
      final script =
          '''
function synthesize(text){
 var first=java.ajax('$origin/ajax,'+JSON.stringify({method:'POST',body:{text:text},headers:{'X-Custom':'literal'}}));
 var connected=java.connect('$origin/connect');
 var url='$origin/get';
 var get=java.get(url);
 var relative=java.get('/relative').body();
 var post=java.post('$origin/post',text,{'X-Custom':'post'});
 var head=java.head('$origin/head');
 var empty=java.get('/empty');
 return {url:'/speech',body:{first:first,connected:connected.body(),code:get.code(),
   relative:relative,empty:empty.body(),emptyCode:empty.code(),
   header:post.header('X-Answer'),success:head.isSuccessful(),headBody:head.body()}};
}

''';
      final rule = _rule(
        script,
        origin: origin,
        local: true,
      ).copyWith(header: {'Authorization': 'local-secret'});
      const line = '引号 " {{speakText}} 中文';
      final result = _body(await LegadoTtsScript.request(rule, line, 1));
      expect(rows.map((r) => r['method']), [
        'POST',
        'GET',
        'GET',
        'GET',
        'POST',
        'HEAD',
        'GET',
      ]);
      expect(rows.first['body'], jsonEncode({'text': line}));
      expect(rows[4]['body'], line);
      expect(rows.every((r) => r['authorization'] == 'local-secret'), isTrue);
      expect(result, {
        'first': '/ajax',
        'connected': '/connect',
        'code': 200,
        'relative': '/relative',
        'empty': '',
        'emptyCode': 204,
        'headBody': '',
        'header': 'yes',
        'success': true,
      });
    },
  );

  test('synthesize URL plus JSON descriptor reaches the real server', () async {
    final received = Completer<Map>();
    final host = await server((request) async {
      received.complete({
        'method': request.method,
        'body': await utf8.decoder.bind(request).join(),
        'type': request.headers.contentType?.mimeType,
      });
      request.response.headers.set('content-type', 'audio/mpeg');
      request.response.add([73, 68, 51, 1, 2, 3]);
      await request.response.close();
    });
    final script =
        r'''function synthesize(text){return '/speech,'+JSON.stringify({method:'POST',body:{text:text},contentType:'application/json'});}''';
    await LegadoHttpTtsSynthesizer().synthesize(
      rule: _rule(script, origin: 'http://127.0.0.1:${host.port}', local: true),
      text: '正文 {{text}}',
      rate: 1,
    );
    expect(await received.future, {
      'method': 'POST',
      'body': jsonEncode({'text': '正文 {{text}}'}),
      'type': 'application/json',
    });
  });

  test(
    'cross-origin, redirects, reserved headers and local targets are rejected before contact',
    () async {
      var contacts = 0;
      final target = await server((request) async {
        contacts++;
        await request.response.close();
      });
      final redirect = await server((request) async {
        request.response.statusCode = 302;
        request.response.headers.set(
          'location',
          'http://127.0.0.1:${target.port}/private',
        );
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${redirect.port}';
      for (final expression in [
        "java.ajax('http://127.0.0.1:${target.port}/private')",
        "java.ajax('$origin/redirect')",
        "java.connect('$origin/private',{Host:'fake'})",
      ]) {
        await expectLater(
          LegadoTtsScript.request(
            _rule(
              "function synthesize(){ $expression; return '/speech';}",
              origin: origin,
              local: true,
            ),
            '正文',
            1,
          ),
          throwsA(anyOf(isA<FormatException>(), isA<LegadoHttpTtsException>())),
        );
      }
      await expectLater(
        LegadoTtsScript.request(
          _rule(
            "function synthesize(){java.ajax('$origin/private');return '/speech';}",
            origin: origin,
          ),
          '正文',
          1,
        ),
        throwsA(isA<LegadoHttpTtsException>()),
      );
      expect(contacts, 0);
    },
  );

  test(
    'script network cancellation and response limit release the interpreter',
    () async {
      final started = Completer<void>();
      final finish = Completer<void>();
      addTearDown(() {
        if (!finish.isCompleted) finish.complete();
      });
      final host = await server((request) async {
        if (request.uri.path == '/large') {
          request.response.write('x' * (256 * 1024 + 1));
        } else {
          started.complete();
          await finish.future;
        }
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${host.port}';
      LegadoHttpTtsRule rule(String path) => _rule(
        "function synthesize(){java.ajax('$origin/$path');return '/speech';}",
        origin: origin,
        local: true,
      );
      final cancellation = BackendRequest();
      final running = expectLater(
        LegadoTtsScript.request(
          rule('wait'),
          '正文',
          1,
          cancellation: cancellation,
        ),
        throwsA(isA<BackendRequestAborted>()),
      );
      await started.future;
      cancellation.cancel();
      await running.timeout(const Duration(seconds: 2));
      finish.complete();
      await expectLater(
        LegadoTtsScript.request(rule('large'), '正文', 1),
        throwsA(isA<LegadoHttpTtsException>()),
      );
      expect(
        await LegadoTtsScript.options(_rule('function options(){return [];}')),
        isEmpty,
      );
    },
  );

  test(
    'each actual send rechecks approval after DNS and obeys the eight-request budget',
    () async {
      var contacts = 0;
      final host = await server((request) async {
        contacts++;
        request.response.write('ok');
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${host.port}';
      var checks = 0;
      await expectLater(
        LegadoHttpTtsSynthesizer().scriptTextRequest(
          rule: _rule('function synthesize(){}', origin: origin, local: true),
          request: {'url': '$origin/no-send'},
          cancellation: BackendRequest(),
          beforeSend: () async {
            if (++checks == 2) throw const FormatException('revoked');
          },
        ),
        throwsFormatException,
      );
      expect(checks, 2);
      expect(contacts, 0);
      final script =
          "function synthesize(){for(var i=0;i<9;i++){java.ajax('$origin/'+i);}return '/speech';}";
      await expectLater(
        LegadoTtsScript.request(
          _rule(script, origin: origin, local: true),
          '正文',
          1,
        ),
        throwsFormatException,
      );
      expect(contacts, 8);
    },
  );

  test(
    'large NG-sized scripts execute and bounded imports reject oversize UTF8',
    () async {
      final script =
          'var blob="${'x' * (340 * 1024)}";function synthesize(){return {url:"/speech",body:{large:blob.length}};}';
      final rule = _rule(script);
      final imported = LegadoHttpTtsRule.importJson(
        jsonEncode(rule.toJson()),
      ).single.copyWith(scriptAllowed: true);
      expect(_body(await LegadoTtsScript.request(imported, '正文', 1)), {
        'large': 340 * 1024,
      });
      expect(
        () => _rule('x' * (LegadoHttpTtsRule.maxScriptBytes + 1)),
        throwsFormatException,
      );
      expect(
        () => _rule('中' * (LegadoHttpTtsRule.maxScriptBytes ~/ 3 + 1)),
        throwsFormatException,
      );
      expect(
        () => LegadoHttpTtsRule.importJson(
          ' ' * (LegadoHttpTtsRule.maxImportBytes + 1),
        ),
        throwsFormatException,
      );
      expect(
        () => LegadoHttpTtsRule.parseScriptRequestUrl(
          'x' * (LegadoHttpTtsRule.maxScriptRequestBytes + 1),
        ),
        throwsFormatException,
      );
    },
  );
}

void networkRegressions() {
  test(
    'mapped IPv6 and expanded metadata spellings use the same validation without sockets',
    () async {
      for (final address in [
        '::ffff:169.254.169.254',
        '::ffff:a9fe:a9fe',
        '::ffff:100.100.100.200',
        '::ffff:0.0.0.0',
        '::ffff:224.0.0.1',
        '::ffff:192.0.2.1',
        'fd00:0ec2:0000:0000:0000:0000:0000:0254',
        'FD00:EC2:0:0:0:0:0:254',
      ]) {
        await expectLater(
          LegadoHttpTtsSynthesizer.validateNetworkTargetForTest(
            'http://[$address]/',
            allowLocal: true,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
      }
      await expectLater(
        LegadoHttpTtsSynthesizer.validateNetworkTargetForTest(
          'http://[::ffff:127.0.0.1]/',
        ),
        throwsA(isA<LegadoHttpTtsException>()),
      );
      await LegadoHttpTtsSynthesizer.validateNetworkTargetForTest(
        'http://[::ffff:127.0.0.1]/',
        allowLocal: true,
      );
      await LegadoHttpTtsSynthesizer.validateNetworkTargetForTest(
        'http://[::ffff:8.8.8.8]/',
      );
    },
  );

  test(
    'ordinary network failures are catchable while cross-origin failures terminate the script',
    () async {
      final reserved = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = reserved.port;
      await reserved.close(force: true);
      final origin = 'http://127.0.0.1:$port';
      final recovered = _rule(
        r'''function synthesize(){try{java.ajax('/offline');}catch(e){return {url:'/speech',body:{recovered:true}};}throw new Error('expected failure');}''',
        origin: origin,
        local: true,
      );
      expect(_body(await LegadoTtsScript.request(recovered, '正文', 1)), {
        'recovered': true,
      });
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => target.close(force: true));
      var contacts = 0;
      target.listen((request) async {
        contacts++;
        await request.response.close();
      });
      final unsafe = _rule(
        "function synthesize(){try{java.ajax('http://127.0.0.1:${target.port}/secret');}catch(e){}return '/speech';}",
        origin: origin,
        local: true,
      );
      await expectLater(
        LegadoTtsScript.request(unsafe, '正文', 1),
        throwsA(isA<LegadoHttpTtsException>()),
      );
      expect(contacts, 0);
    },
  );

  test(
    'dynamic catalogs cache per configuration, refresh explicitly and preserve cancellation',
    () async {
      var contacts = 0;
      final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => host.close(force: true));
      host.listen((request) async {
        contacts++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode([
            {
              'id': 'v',
              'name':
                  '${request.uri.queryParameters['model']}-${request.headers.value('x-account') ?? ''}-$contacts',
            },
          ]),
        );
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${host.port}';
      const script = r'''
function options(){return [{key:'model',defaultValue:'A'}];}
function voices(opts,ctx){if(ctx.synthesis.role)throw new Error('catalog received clip');return JSON.parse(java.ajax('/voices?model='+opts.model));}
function synthesize(text,voice){return {url:'/speech',body:voice};}
''';
      final rule = _rule(script, origin: origin, local: true, voice: 'v');
      expect(
        _body(
          await LegadoTtsScript.request(
            rule.copyWith(expression: {'roleName': '甲'}),
            '正文一',
            1,
          ),
        )['name'],
        'A--1',
      );
      expect(
        _body(
          await LegadoTtsScript.request(
            rule.copyWith(expression: {'roleName': '乙'}),
            '正文二',
            1,
          ),
        )['name'],
        'A--1',
      );
      expect(contacts, 1);
      expect(
        (await LegadoTtsScript.voices(rule, refresh: true)).single.name,
        'A--2',
      );
      expect(
        _body(await LegadoTtsScript.request(rule, '正文三', 1))['name'],
        'A--2',
      );
      expect(
        (await LegadoTtsScript.voices(
          rule.copyWith(scriptOptions: {'model': 'B'}),
        )).single.name,
        'B--3',
      );
      expect(
        (await LegadoTtsScript.voices(
          rule.copyWith(header: {'X-Account': 'other'}),
        )).single.name,
        'A-other-4',
      );
      await expectLater(
        LegadoTtsScript.voices(rule, cancellation: BackendRequest()..cancel()),
        throwsA(isA<BackendRequestAborted>()),
      );
      await expectLater(
        LegadoTtsScript.voices(rule.copyWith(scriptAllowed: false)),
        throwsFormatException,
      );
      expect(contacts, 4);
    },
  );

  test(
    'dynamic catalog cache evicts the least recently used configuration',
    () async {
      const script =
          "function voices(){return [{id:'v',name:java.randomUUID()}];}";
      final first = _rule(script, options: {'variant': '0'});
      final name = (await LegadoTtsScript.voices(first)).single.name;
      for (var i = 1; i <= 16; i++) {
        await LegadoTtsScript.voices(
          first.copyWith(scriptOptions: {'variant': '$i'}),
        );
      }
      expect((await LegadoTtsScript.voices(first)).single.name, isNot(name));
    },
  );

  test(
    'background settings cancellation reaches uncached options and cached definitions',
    () async {
      final cancellation = BackendRequest();
      final slow = _rule('function options(){while(true){}}');
      final result = expectLater(
        LegadoTtsScript.backgroundSettings(slow, cancellation: cancellation),
        throwsA(isA<BackendRequestAborted>()),
      );
      cancellation.cancel();
      await result;
      final fast = _rule(
        'function options(){return [{key:"model",defaultValue:"A"}];}',
      );
      expect((await LegadoTtsScript.backgroundSettings(fast))['options'], {
        'model': 'A',
      });
      await expectLater(
        LegadoTtsScript.backgroundSettings(
          fast,
          cancellation: BackendRequest()..cancel(),
        ),
        throwsA(isA<BackendRequestAborted>()),
      );
    },
  );
}
