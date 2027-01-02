import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_tts_script.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'network-backed options are isolated by configuration and evaluated once per configuration',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final first = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final second = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => first.close(force: true));
      addTearDown(() => second.close(force: true));
      var requests = 0;
      void respond(HttpRequest request) async {
        requests++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode([
            {
              'key': 'model',
              'defaultValue':
                  '${request.uri.queryParameters['tag']}-${request.headers.value('x-config') ?? ''}-${request.connectionInfo!.localPort}',
            },
          ]),
        );
        await request.response.close();
      }

      first.listen(respond);
      second.listen(respond);
      const script = r'''
function options(){return JSON.parse(java.ajax('/options?tag='+java.encodeURI(source.getTag())));}
function voices(){return [{id:'v',name:'动态音色',language:'zh-CN'}];}
function synthesize(text,voice,params,opts){return {url:'/speech',body:{model:opts.model,voice:voice.id,text:text}};}
''';
      final engine = LegadoHttpTtsRule.fromJson({
        'id': 'network-option-cache',
        'name': '配置甲',
        'base_url': 'http://127.0.0.1:${first.port}',
        'allowLocalTarget': true,
        'script': script,
        'active_voice_id': 'v',
      }).copyWith(scriptAllowed: true);
      Future<Map> speak(LegadoHttpTtsRule rule, String text) async {
        final request = await LegadoTtsScript.request(rule, text, 1);
        return jsonDecode(utf8.decode(base64Decode(request['body'] as String)))
            as Map;
      }

      final a = await speak(engine, '第一句');
      expect(a, {'model': '配置甲--${first.port}', 'voice': 'v', 'text': '第一句'});
      expect(
        requests,
        1,
        reason: 'options are reused for dynamic voices and synthesize',
      );
      expect((await speak(engine, '第二句'))['model'], a['model']);
      expect(
        requests,
        1,
        reason: 'each clip reuses the same approved option definitions',
      );
      final header = engine.copyWith(header: {'X-Config': 'B'});
      expect((await speak(header, '更换请求头'))['model'], '配置甲-B-${first.port}');
      expect(requests, 2);
      final renamed = header.copyWith(name: '配置乙');
      expect((await speak(renamed, '更换名称'))['model'], '配置乙-B-${first.port}');
      expect(requests, 3);
      final moved = renamed.copyWith(
        urlRule: 'http://127.0.0.1:${second.port}',
      );
      expect((await speak(moved, '更换地址'))['model'], '配置乙-B-${second.port}');
      expect(requests, 4);
      final overridden = moved.copyWith(scriptOptions: {'model': 'explicit'});
      expect((await speak(overridden, '用户设置'))['model'], 'explicit');
      expect(requests, 5);
      await expectLater(
        LegadoTtsScript.request(
          engine,
          '已取消',
          1,
          cancellation: BackendRequest()..cancel(),
        ),
        throwsA(isA<BackendRequestAborted>()),
      );
      expect(requests, 5);
    },
  );
}
