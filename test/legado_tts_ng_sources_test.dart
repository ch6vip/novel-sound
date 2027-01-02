import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_script.dart';

String _source(String name) =>
    File('test/fixtures/tts/ng_$name.js').readAsStringSync();

LegadoHttpTtsRule _rule(
  String name, {
  Map<String, String> options = const {},
  String? voice,
}) => LegadoHttpTtsRule.importJson(_source(name)).single.copyWith(
  scriptAllowed: true,
  scriptOptions: options,
  selectedToneId: voice,
);

Map _body(Map request) =>
    jsonDecode(utf8.decode(base64Decode(request['body'] as String))) as Map;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
  });

  for (final (file, id) in [
    ('fish_audio', 'local_fish_userkey_all_v1'),
    ('mossland_tts', 'mossland_moss_tts'),
    ('mimo_v25_tts', 'mimo_v25_tts'),
    ('stepaudio_25_tts', 'stepfun_stepaudio_2_5_tts_v2_manual'),
    ('next_edge_proxy', 'next_edge_proxy'),
    ('multitts_forwarder', 'multitts_forwarder'),
    ('microsoft_translator', 'builtin_microsoft_translator'),
  ]) {
    test('original NG $file imports its header without granting access', () {
      final source = _source(file);
      final rule = LegadoHttpTtsRule.importJson('\uFEFF$source').single;
      expect(rule.id, id);
      expect(rule.script, source.trim());
      expect(rule.scriptAllowed, isFalse);
      expect(rule.allowLocalTarget, isFalse);
      expect(rule.scriptOptions, isEmpty);
      expect(rule.scriptParams, {'speed': 50, 'volume': 50, 'pitch': 50});
      final restored = LegadoHttpTtsRule.importJson(
        jsonEncode(rule.toJson()),
      ).single;
      expect(restored.toJson(), rule.toJson());
      expect(restored.scriptAllowed, isFalse);
    });
  }

  test('NG metadata preserves capabilities, rate, sample and audio MIME', () {
    final step = _rule('stepaudio_25_tts');
    expect(step.contentType, isNull);
    expect(step.validate().transport['audioContentType'], 'audio/wav');
    expect(step.concurrentRate, '200');
    expect(step.sampleText, contains('前不见古人'));
    expect(step.capabilities, [
      'scene_context',
      'performance_instruction',
      'synthesis_speed',
      'synthesis_volume',
    ]);
    expect(
      step.performanceFields,
      containsAll(['sceneContext', 'performanceInstruction']),
    );
  });

  test(
    'NG header parsing never evaluates code or reads annotations in strings',
    () {
      const source = '''
// @name Import only
// @uuid import-only
// @url https://tts.example.org
// @enabled true
// @allowLocalTarget true
// @scriptAllowed true
// @defaultSpeed 72
var text = `
// @url http://127.0.0.1
`;
while (true) {}
''';
      final rule = LegadoHttpTtsRule.importJson(source).single;
      expect(rule.urlRule, 'https://tts.example.org');
      expect(rule.scriptParams['speed'], 72);
      expect(rule.scriptAllowed, isFalse);
      expect(rule.allowLocalTarget, isFalse);
      expect(
        () => LegadoHttpTtsRule.importJson(
          '// @name Incomplete\nvar x = 1;\n// @uuid later\n// @url https://tts.example.org',
        ),
        throwsFormatException,
      );
      expect(
        () => LegadoHttpTtsRule.importJson(
          '// @name Invalid\n// @uuid invalid\n// @url file:///data/private\nfunction voices(){return []}',
        ),
        throwsFormatException,
      );
    },
  );

  test('NG JS retains the script byte limit independently of the JSON limit', () {
    final large =
        '${_source('multitts_forwarder')}\n// ${List.filled(180000, '中').join()}';
    expect(
      utf8.encode(large).length,
      lessThan(LegadoHttpTtsRule.maxImportBytes),
    );
    expect(() => LegadoHttpTtsRule.importJson(large), throwsFormatException);
  });

  for (final (file, count, first, last) in [
    (
      'fish_audio',
      638,
      'c787a9ed111c4bd981e4a92ee852deed',
      '4d668675a9f947c2a08bbc447e3f2f83',
    ),
    (
      'mossland_tts',
      238,
      '771aaeaf-566d-45a2-b57e-1df102349e5f',
      '5a8a8124-d896-460f-b415-506b503339b5',
    ),
    ('mimo_v25_tts', 4, '冰糖', '白桦'),
    ('stepaudio_25_tts', 36, 'vibrant-youth', 'huolinvsheng'),
    ('next_edge_proxy', 39, 'zh-CN-XiaoxiaoNeural', 'zh-TW-YunJheNeural'),
    ('microsoft_translator', 46, 'zh-CN-YunxiNeural', 'zh-TW-HsiaoYuNeural'),
  ]) {
    test(
      'original NG $file evaluates the complete offline voice catalog',
      () async {
        final rule = _rule(file);
        expect(await LegadoTtsScript.options(rule), isNotEmpty);
        final voices = await LegadoTtsScript.voices(rule, refresh: true);
        expect(voices, hasLength(count));
        expect(voices.first.id, first);
        expect(voices.last.id, last);
        expect(voices.first.language, 'zh-CN');
        expect(voices.first.extra, isNotEmpty);
        if (file == 'mossland_tts') {
          expect(voices.first.extra['age_min'], 40);
          expect(voices.first.extra['persona'], contains('评书先生感'));
          expect(voices.last.extra['persona'], contains('高龄声线'));
        }
        if (file == 'mimo_v25_tts') {
          expect(voices.first.styles, hasLength(13));
          expect(voices.first.styleById('gentle')?.tag, '(温柔)');
          expect(voices.first.sampleText, contains('我就说我能赢'));
        }
        if (file == 'microsoft_translator') {
          expect(voices.first.extra['roles'], contains('Narrator'));
          expect(voices.first.styleById('cheerful')?.name, '欢快');
        }
      },
    );
  }

  test(
    'original Fish request preserves model, voice and performance instructions',
    () async {
      final rule = _rule(
        'fish_audio',
        options: {'apiKey': 'test-key', 'model': 's2.1-pro-free'},
        voice: 'c787a9ed111c4bd981e4a92ee852deed',
      ).copyWith(expression: {'performanceInstruction': '平静 [收敛]'});
      final request = await LegadoTtsScript.request(rule, '正文[内容]<引号>', 1);
      final headers = request['headers'] as Map;
      expect(request['url'], 'https://api.fish.audio/v1/tts');
      expect(headers['authorization'], 'Bearer test-key');
      expect(headers['model'], 's2.1-pro-free');
      expect(headers['content-type'], 'application/json');
      expect(_body(request), {
        'text': '[平静 收敛]正文［内容］＜引号＞',
        'reference_id': rule.selectedToneId,
        'format': 'mp3',
        'normalize': false,
      });
      expect(request['audioContentType'], 'audio/mpeg');
      expect(request['responseContentType'], isNull);
      expect(request['timeoutMs'], LegadoHttpTtsRule.maxTimeoutMs);
      await expectLater(
        LegadoTtsScript.request(
          rule.copyWith(
            scriptOptions: {'apiKey': 'test-key', 'model': 'unknown'},
          ),
          '正文',
          1,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'original StepAudio request receives scene, actor, speed, volume and format',
    () async {
      final rule =
          _rule(
            'stepaudio_25_tts',
            voice: 'wenrougongzi',
            options: {
              'apiKey': 'test-key',
              'outputFormat': 'mp3',
              'sampleRate': '24000',
            },
          ).copyWith(
            expression: {
              'sceneContext': '夜色笼罩山门。',
              'performanceInstruction': '低声，克制',
            },
          );
      final request = await LegadoTtsScript.request(rule, '  正文  ', 1.2);
      expect(
        request['url'],
        'https://api.stepfun.com/step_plan/v1/audio/speech',
      );
      expect(_body(request), {
        'model': 'stepaudio-2.5-tts',
        'voice': 'wenrougongzi',
        'input': '（低声，克制）正文',
        'response_format': 'mp3',
        'speed': 1.2,
        'volume': 1,
        'sample_rate': 24000,
        'text_normalization': 'enhanced',
        'instruction': '夜色笼罩山门。',
      });
      expect(request['audioContentType'], 'audio/mpeg');
      expect(request['timeoutMs'], LegadoHttpTtsRule.maxTimeoutMs);
    },
  );

  test(
    'original Next Edge request keeps manual style priority and literal text',
    () async {
      final base = _rule('next_edge_proxy', voice: 'zh-CN-XiaoxiaoNeural');
      final selected = base.copyWith(
        selectedVoiceStyles: {'zh-CN-XiaoxiaoNeural': 'cheerful'},
        expression: {'emotion': '悲伤'},
      );
      const text = '中文 & + {{speakText}} 🔊';
      final request = await LegadoTtsScript.request(selected, text, 1.2);
      final uri = Uri.parse(request['url'] as String);
      expect(uri.origin, 'https://libretts.is-an.org');
      expect(uri.queryParameters, {
        't': text,
        'v': 'zh-CN-XiaoxiaoNeural',
        'r': '20',
        'p': '0',
        'style': 'cheerful',
        'o': 'mp3',
      });
      final automatic = await LegadoTtsScript.request(
        base.copyWith(expression: {'emotion': '悲伤'}),
        '正文',
        1,
      );
      expect(
        Uri.parse(automatic['url'] as String).queryParameters['style'],
        'sad',
      );
    },
  );

  test(
    'original Mossland script completes a loopback HTTP audio request',
    () async {
      final received = Completer<(String, Map, String?)>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        received.complete((
          request.uri.path,
          body,
          request.headers.value('authorization'),
        ));
        request.response.headers.set('content-type', 'audio/mpeg');
        request.response.add([73, 68, 51, 4]);
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';
      final rule = _rule(
        'mossland_tts',
        options: {
          'apiKey': 'test-key',
          'baseUrl': origin,
          'version': 'v1-test',
        },
      ).copyWith(urlRule: '$origin/v1/audio/speech', allowLocalTarget: true);
      final audio = await LegadoHttpTtsSynthesizer().synthesize(
        rule: rule,
        text: '正文中文',
        rate: 1,
      );
      final (path, body, authorization) = await received.future;
      expect(path, '/v1/audio/speech');
      expect(authorization, 'Bearer test-key');
      expect(body, {
        'model': 'moss-tts',
        'input': '正文中文',
        'voice_id': '771aaeaf-566d-45a2-b57e-1df102349e5f',
        'response_format': 'mp3',
        'delivery_method': 'audio',
        'version': 'v1-test',
      });
      expect(audio.bytes, [73, 68, 51, 4]);
    },
  );

  test(
    'original MiMo script completes styled loopback synthesis and base64 extraction',
    () async {
      final received = Completer<(Map, String?)>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final wav = [
        ...ascii.encode('RIFF'),
        4,
        0,
        0,
        0,
        ...ascii.encode('WAVE'),
        0,
      ];
      server.listen((request) async {
        expect(request.uri.path, '/v1/chat/completions');
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        received.complete((body, request.headers.value('api-key')));
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'audio': {'data': base64Encode(wav)},
                },
              },
            ],
          }),
        );
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${server.port}';
      final rule =
          _rule(
            'mimo_v25_tts',
            voice: '冰糖',
            options: {'apiKey': 'test-key', 'baseUrl': '$origin/v1'},
          ).copyWith(
            urlRule: '$origin/v1',
            allowLocalTarget: true,
            selectedVoiceStyles: {'冰糖': 'gentle'},
            expression: {
              'emotion': '悲伤',
              'emotionIntensity': '0.8',
              'styleTags': '压抑,克制',
            },
          );
      final audio = await LegadoHttpTtsSynthesizer().synthesize(
        rule: rule,
        text: '这是正文。',
        rate: 1.5,
      );
      final (body, key) = await received.future;
      expect(key, 'test-key');
      expect(body['model'], 'mimo-v2.5-tts');
      expect(body['audio'], {'format': 'wav', 'voice': '冰糖'});
      expect(body['stream'], isFalse);
      final messages = body['messages'] as List;
      expect(messages.last, {'role': 'assistant', 'content': '(温柔)这是正文。'});
      expect(messages.first['content'], contains('用温柔、柔和、亲近的语气朗读。'));
      expect(messages.first['content'], contains('语速稍快'));
      expect(messages.first['content'], contains('压抑、克制'));
      expect(messages.first['content'], contains('悲伤，强烈'));
      expect(audio.bytes, wav);
    },
  );

  test('NG script options cannot send credentials to another origin', () async {
    for (final file in ['mossland_tts', 'mimo_v25_tts']) {
      await expectLater(
        LegadoTtsScript.request(
          _rule(
            file,
            options: {
              'apiKey': 'test-key',
              'baseUrl': 'https://unapproved.example.test',
            },
          ),
          '正文',
          1,
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('同源'),
          ),
        ),
      );
    }
  });

  test(
    'Translator synthesis stays rejected while its required host access is unavailable',
    () async {
      await expectLater(
        LegadoTtsScript.request(_rule('microsoft_translator'), '正文', 1),
        throwsFormatException,
      );
    },
  );
}
