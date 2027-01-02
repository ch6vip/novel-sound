import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/pages/legado_http_tts_page.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_script.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('试听优先使用音色示例并保留引擎示例，空值回退', () {
    final rule = LegadoHttpTtsRule.fromJson({
      'name': '试听',
      'url': 'https://tts.example.org/?t={{speakText}}',
      'sampleText': '引擎示例',
      'voices': [
        {'id': 'a', 'name': '甲', 'sample_text': '甲的示例'},
        {'id': 'b', 'name': '乙', 'sampleText': '  '},
      ],
    });
    final restored = LegadoHttpTtsRule.fromJson(rule.toJson());
    expect(restored.previewText('默认'), '甲的示例');
    expect(restored.copyWith(selectedToneId: 'b').previewText('默认'), '引擎示例');
    expect(
      LegadoHttpTtsRule.fromJson({
        ...restored.toJson(),
        'sample_text': '',
        'selectedToneId': 'b',
      }).previewText('默认'),
      '默认',
    );
  });
  test('NG 脚本返回的音频和超时别名进入统一的前后台请求', () async {
    final rule = LegadoHttpTtsRule.fromJson({
      'name': '脚本兼容',
      'base_url': 'https://tts.example.org',
      'script': """function synthesize(){return {url:'/speech',
        audio_path:'items[0].data', audio_type:'audio/mpeg',
        audio_encoding:'base64', timeout_seconds:'12', retry:'2'};}""",
    }).copyWith(scriptAllowed: true);
    final request = await LegadoTtsScript.request(rule, '甲', 1);
    expect(request['audioExtract'], 'items[0].data');
    expect(request['audioContentType'], 'audio/mpeg');
    expect(request['audioEncoding'], 'base64');
    expect(request['responseType'], 'json');
    expect(request['timeoutMs'], 12000);
    expect(request['retry'], 2);
  });
  test('解释器就绪后仍限制脚本执行时间，超时后可再次运行', () async {
    LegadoHttpTtsRule engine(String body) => LegadoHttpTtsRule.fromJson({
      'name': '运行时限',
      'url': 'https://tts.example.org/',
      'script': 'function options(){$body}',
    }).copyWith(scriptAllowed: true);
    await expectLater(
      LegadoTtsScript.options(engine('while(true) {}')),
      throwsA(
        isA<FormatException>().having((e) => e.message, 'message', '朗读脚本执行超时'),
      ),
    );
    expect(await LegadoTtsScript.options(engine('return [];')), isEmpty);
  });

  test('运行中的脚本选项可取消并清理两段计时器', () async {
    final cancellation = BackendRequest();
    addTearDown(cancellation.cancel);
    final running = Completer<void>();
    final timers = <Timer>[];
    final engine = LegadoHttpTtsRule.fromJson({
      'id': 'running-options-cancellation',
      'name': '运行中取消',
      'url': 'https://tts.example.org/',
      'script': 'function options(){while(true) {}}',
    }).copyWith(scriptAllowed: true);
    final result = runZoned(
      () => LegadoTtsScript.options(engine, cancellation: cancellation),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createTimer(zone, duration, callback);
          timers.add(timer);
          if (duration == const Duration(seconds: 2) && !running.isCompleted) {
            running.complete();
          }
          return timer;
        },
      ),
    );
    final completed = expectLater(
      result,
      throwsA(isA<BackendRequestAborted>()),
    );
    await running.future.timeout(const Duration(seconds: 6));
    cancellation.cancel();
    await completed.timeout(const Duration(seconds: 1));
    expect(timers, hasLength(2));
    expect(timers.every((timer) => !timer.isActive), isTrue);
    final working = LegadoHttpTtsRule.fromJson({
      ...engine.toJson(),
      'script': 'function options(){return [];}',
    }).copyWith(scriptAllowed: true);
    expect(await LegadoTtsScript.options(working), isEmpty);
  });

  for (final leave in [true, false]) {
    testWidgets('读取脚本选项时${leave ? '关闭页面' : '新建规则'}会取消解释器与计时器', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = LegadoHttpTtsStore.instance..resetForTest();
      final preferences = AudioPreferences.instance..resetForTest();
      addTearDown(store.resetForTest);
      addTearDown(preferences.resetForTest);
      final engine = LegadoHttpTtsRule.fromJson({
        'id': 'page-options-cancel-$leave',
        'name': '选项加载取消',
        'url': 'https://tts.example.org/',
        'script': 'function options(){while(true) {}}',
      }).copyWith(scriptAllowed: true);
      await store.load();
      await store.saveRule(engine, select: true);
      BackendRequest? activeRequest;
      final timers = <Timer>[];
      await tester.pumpWidget(
        MaterialApp(
          home: LegadoHttpTtsPage(
            loadScriptOptions: (rule, {cancellation}) {
              activeRequest = cancellation;
              return runZoned(
                () => LegadoTtsScript.options(rule, cancellation: cancellation),
                zoneSpecification: ZoneSpecification(
                  createTimer: (self, parent, zone, duration, callback) {
                    final timer = parent.createTimer(zone, duration, callback);
                    timers.add(timer);
                    return timer;
                  },
                ),
              );
            },
          ),
        ),
      );
      for (var i = 0; i < 300 && timers.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text('正在读取脚本选项…'), findsOneWidget);
      expect(activeRequest, isNotNull);
      expect(activeRequest!.isCancelled, isFalse);
      expect(timers.any((timer) => timer.isActive), isTrue);
      if (leave) {
        await tester.pumpWidget(const SizedBox());
      } else {
        await tester.tap(find.byKey(const ValueKey('http-tts-new')));
        await tester.pump();
        expect(find.text('正在读取脚本选项…'), findsNothing);
      }
      await tester.pump();
      expect(activeRequest!.isCancelled, isTrue);
      expect(timers.every((timer) => !timer.isActive), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  const source = """
function options(){return [{key:'model',defaultValue:'fallback'}];}
function voices(opts,ctx){return [{id:'abc',name:opts.model+ctx.engine.name}];}
function synthesize(text,voice,params,opts,ctx){
  return {url:'/speak',method:'POST',body:{word:text,id:voice.id,model:opts.model,
    emotion:ctx.synthesis.expressive.emotion,speed:params.speed},audioExtract:'res.items[0].sound'};
}
""";
  final rule = LegadoHttpTtsRule.fromJson({
    'id': 'ng',
    'name': '测试',
    'type': 'script',
    'base_url': 'https://tts.example.org',
    'script': source,
    'option_values': {'model': 'modelA'},
    '_localScriptConsent': true,
  });
  test(
    'ctx.app uses actual package metadata and omits unavailable metadata',
    () async {
      const channel = MethodChannel('dev.fluttercommunity.plus/package_info');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final engine = LegadoHttpTtsRule.fromJson({
        ...rule.toJson(),
        'id': 'app-context',
        'script':
            'function synthesize(text,voice,params,opts,ctx){return {url:"/speak",body:ctx};}',
      }).copyWith(scriptAllowed: true);
      Future<Map> context() async {
        final request = await LegadoTtsScript.request(engine, '文本', 1);
        return jsonDecode(utf8.decode(base64Decode(request['body']))) as Map;
      }

      messenger.setMockMethodCallHandler(channel, (_) async => null);
      expect((await context()).containsKey('app'), isFalse);
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getAll');
        return {'packageName': 'local.installed.package', 'version': '7.8.9'};
      });
      expect((await context())['app'], {
        'packageName': 'local.installed.package',
        'versionName': '7.8.9',
      });
    },
  );
  test(
    'script cannot grant itself consent and changes revoke existing consent',
    () async {
      expect(rule.scriptAllowed, isFalse);
      await expectLater(LegadoTtsScript.voices(rule), throwsFormatException);
      SharedPreferences.setMockInitialValues({});
      final store = LegadoHttpTtsStore.instance..resetForTest();
      addTearDown(store.resetForTest);
      await store.load();
      await store.saveRule(rule.copyWith(scriptAllowed: true), select: true);
      store.resetForTest();
      await store.load();
      expect(store.selectedRule!.scriptAllowed, isTrue);
      expect(
        LegadoHttpTtsRule.importJson(store.exportJson()).single.scriptAllowed,
        isFalse,
      );
      final plan = store.planImport([
        LegadoHttpTtsRule.fromJson({
          ...rule.toJson(),
          'script': '$source //changed',
        }),
      ]);
      expect(plan.clearsSelection, isTrue);
      expect(plan.rules.single.scriptAllowed, isFalse);
    },
  );

  test(
    'JSON-string options preserve defaults, definitions and overrides',
    () async {
      final engine = LegadoHttpTtsRule.fromJson({
        ...rule.toJson(),
        'id': 'string-options',
        'script': """
function options(){return JSON.stringify([
  {key:'model',label:'模型',type:'select',default_value:'fallback',items:[{label:'默认模型',value:'fallback'},'custom']},
  {key:'token',name:'密钥',type:'password',default:'secret'},
  {key:'enabled',type:'switch',defaultValue:true}
]);}
function voices(opts){return [{id:'v',name:opts.model+'|'+opts.token+'|'+opts.enabled}];}
function synthesize(text,voice,params,opts){return {url:'/speak',body:opts};}
""",
        'option_values': {'token': 'override'},
      }).copyWith(scriptAllowed: true);
      final options = await LegadoTtsScript.options(engine);
      await expectLater(
        LegadoTtsScript.options(engine.copyWith(scriptAllowed: false)),
        throwsFormatException,
      );
      final changed = LegadoHttpTtsRule.fromJson({
        ...engine.toJson(),
        'script': engine.script.replaceAll('fallback', 'changed-default'),
      }).copyWith(scriptAllowed: true);
      expect(
        (await LegadoTtsScript.options(changed)).first.defaultValue,
        'changed-default',
      );
      expect(options.map((option) => option.key), [
        'model',
        'token',
        'enabled',
      ]);
      expect(options.first.values, [
        (label: '默认模型', value: 'fallback'),
        (label: 'custom', value: 'custom'),
      ]);
      expect(options[1].type, 'password');
      expect(options[2].type, 'boolean');
      expect(
        (await LegadoTtsScript.voices(engine)).single.name,
        'fallback|override|true',
      );
      final request = await LegadoTtsScript.request(engine, '文本', 1);
      expect(jsonDecode(utf8.decode(base64Decode(request['body']))), {
        'model': 'fallback',
        'token': 'override',
        'enabled': 'true',
      });
      for (final invalid in [
        'null',
        '{}',
        '[null]',
        "[{key:'x'},{key:'x'}]",
        "[{key:''}]",
      ]) {
        final bad = LegadoHttpTtsRule.fromJson({
          ...engine.toJson(),
          'script': 'function options(){return $invalid;}',
        }).copyWith(scriptAllowed: true);
        await expectLater(LegadoTtsScript.voices(bad), throwsFormatException);
      }
    },
  );

  test(
    'random-number options are stable and explicit values take precedence',
    () async {
      final engine = LegadoHttpTtsRule.fromJson({
        ...rule.toJson(),
        'id': 'random-options',
        'script': """
function options(){return [{key:'session',type:'random_number',digits:6}];}
function synthesize(text,voice,params,opts){return {url:'/speak',body:opts};}
""",
        'option_values': {},
      }).copyWith(scriptAllowed: true);
      Future<String> value(LegadoHttpTtsRule rule) async {
        final request = await LegadoTtsScript.request(rule, '文本', 1);
        return jsonDecode(
          utf8.decode(base64Decode(request['body'])),
        )['session'];
      }

      final generated = await value(engine);
      expect(generated, matches(r'^[1-9][0-9]{5}$'));
      expect(await value(engine), generated);
      expect(
        await value(engine.copyWith(scriptOptions: {'session': '123456'})),
        '123456',
      );
      final definition = (await LegadoTtsScript.options(engine)).single;
      expect(definition.generateRandomNumber(), matches(r'^[1-9][0-9]{5}$'));
    },
  );

  test(
    'voice metadata and per-voice style survive persistence and reach synthesis',
    () async {
      final engine = LegadoHttpTtsRule.fromJson({
        ...rule.toJson(),
        'id': 'voice-metadata',
        'script': """
function voices(){return [{id:'voice-a',name:'音色甲',language:'zh-CN',gender:'female',style:'日常',sample_text:'试听甲',tags:['青年'],extra:{speaker:'real-speaker',styles:[{id:'gentle',name:'温柔',value:'provider-gentle',tag:'soft'}]}}];}
function synthesize(text,voice,params,opts,ctx){return {url:'/speak',body:{voice:voice,ctx:ctx}};}
""",
        'emotionsJson': [
          {'name': '开心', 'tag': 'happy'},
        ],
        'selectedEmotionTag': 'happy',
        'selectedVoiceStyles': {'voice-a': 'gentle'},
      }).copyWith(scriptAllowed: true);
      final voices = await LegadoTtsScript.voices(engine);
      final selected = engine.copyWith(
        speakers: voices,
        selectedToneId: 'voice-a',
      );
      expect(selected.activeVoiceStyle?.scriptValue, 'provider-gentle');
      SharedPreferences.setMockInitialValues({});
      final store = LegadoHttpTtsStore.instance..resetForTest();
      addTearDown(store.resetForTest);
      await store.load();
      await store.saveRule(selected, select: true);
      store.resetForTest();
      await store.load();
      final restored = store.selectedRule!;
      expect(
        restored.activeSpeaker!.toJson(speaker: true),
        voices.single.toJson(speaker: true),
      );
      expect(restored.selectedVoiceStyles, {'voice-a': 'gentle'});
      final request = await LegadoTtsScript.request(
        restored.forExpression({'roleName': '小雨', 'roleTag': '青年女声'}),
        '文本',
        1,
      );
      final body =
          jsonDecode(utf8.decode(base64Decode(request['body']))) as Map;
      expect(body['voice'], {
        'id': 'voice-a',
        'name': '音色甲',
        'language': 'zh-CN',
        'gender': 'female',
        'style': '温柔',
        'style_id': 'gentle',
        'style_value': 'provider-gentle',
        'style_tag': 'soft',
        'selected_style': {
          'id': 'gentle',
          'name': '温柔',
          'value': 'provider-gentle',
          'tag': 'soft',
        },
        'tags': ['青年'],
        'sample_text': '试听甲',
        'extra': {
          'speaker': 'real-speaker',
          'styles': [
            {
              'id': 'gentle',
              'name': '温柔',
              'value': 'provider-gentle',
              'tag': 'soft',
            },
          ],
        },
      });
      expect(body['ctx']['synthesis']['role'], {
        'name': '小雨',
        'role_tag': '青年女声',
      });
      expect(body['ctx']['synthesis']['mode'], 'basic');
      expect(body['ctx']['synthesis'].containsKey('scene'), isFalse);
      final sceneRequest = await LegadoTtsScript.request(
        restored.forExpression({'sceneTitle': '门外', 'sceneContext': '雨夜'}),
        '文本',
        1,
      );
      final sceneBody = jsonDecode(
        utf8.decode(base64Decode(sceneRequest['body'])),
      );
      expect(sceneBody['ctx']['synthesis']['mode'], 'performance');
      expect(sceneBody['ctx']['synthesis']['scene'], {
        'title': '门外',
        'text': '雨夜',
        'context_texts': ['雨夜'],
      });
      expect(restored.activeEmotion!.id, 'happy');
    },
  );

  test('NG voice style catalogs accept arrays, maps and delimited labels', () {
    for (final pair in [
      (
        raw: [
          '柔和',
          {'id': 'bright', 'label': '明亮', 'value': 'bright-value'},
        ],
        ids: ['0', 'bright'],
      ),
      (
        raw: {
          'soft': '柔和',
          'bright': {'name': '明亮'},
        },
        // NG uses name before the map key when no id or value is supplied.
        ids: ['soft', '明亮'],
      ),
      (raw: '柔和|明亮，轻快/自然', ids: ['柔和', '明亮', '轻快', '自然']),
    ]) {
      final voice = HttpTtsOption('v', 'V', extra: {'styles': pair.raw});
      expect(voice.styles.map((style) => style.id), pair.ids);
    }
    final voice = HttpTtsOption.parse({
      'voices': [
        {
          'id': 'v',
          'name': 'V',
          'styles': [
            {'id': 'one', 'name': '一', 'value': 'provider'},
          ],
        },
      ],
    }, speaker: true).single;
    expect(voice.styleById('provider')!.id, 'one');
  });

  for (final dark in [false, true]) {
    testWidgets(
      'script options and each voice style save independently $dark',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final store = LegadoHttpTtsStore.instance..resetForTest();
        final prefs = AudioPreferences.instance..resetForTest();
        addTearDown(store.resetForTest);
        addTearDown(prefs.resetForTest);
        final engine = LegadoHttpTtsRule.fromJson({
          'id': 'ui-script-$dark',
          'name': '脚本设置',
          'url': 'https://tts.example.org',
          'script': """
function options(){return JSON.stringify([
  {key:'model',label:'模型选项',type:'select',defaultValue:'base',values:[{value:'base',label:'基础模型'},{value:'custom',label:'自选模型'}]},
  {key:'token',label:'接口密钥',type:'password',defaultValue:'default-token'},
  {key:'enabled',label:'启用增强',type:'boolean',defaultValue:'false'}
]);}
function synthesize(text,voice,params,opts){return {url:'/speak',body:{voice:voice,options:opts}};}
""",
          'voices': [
            {
              'id': 'a',
              'name': '音色甲',
              'extra': {
                'styles': [
                  {'id': 'gentle', 'name': '温柔', 'value': 'provider-soft'},
                ],
              },
            },
            {
              'id': 'b',
              'name': '音色乙',
              'extra': {
                'styles': [
                  {'id': 'clear', 'name': '清晰', 'value': 'provider-clear'},
                ],
              },
            },
          ],
          'active_voice_id': 'a',
          'emotionsJson': [
            {'name': '开心', 'tag': 'happy'},
          ],
          'selectedEmotionTag': 'happy',
        }).copyWith(scriptAllowed: true);
        await store.load();
        await store.saveRule(engine, select: true);
        tester.view.physicalSize = const Size(340, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(dark ? 2 : 1)),
              child: child!,
            ),
            home: const LegadoHttpTtsPage(),
          ),
        );
        final token = find.byKey(
          ValueKey('http-tts-option-${engine.id}-token'),
        );
        for (var i = 0; i < 300 && token.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(token, findsOneWidget);
        Future<void> choose(String key, String choice) async {
          final field = find.byKey(ValueKey(key));
          await tester.ensureVisible(field);
          await tester.tap(field);
          await tester.pumpAndSettle();
          await tester.tap(find.text(choice).last);
          await tester.pumpAndSettle();
        }

        await choose('http-tts-style-${engine.id}-a-', '温柔');
        await choose('http-tts-speaker-${engine.id}-a', '音色乙');
        await choose('http-tts-style-${engine.id}-b-', '清晰');
        await choose('http-tts-speaker-${engine.id}-b', '音色甲');
        expect(
          find.byKey(ValueKey('http-tts-style-${engine.id}-a-gentle')),
          findsOneWidget,
        );
        final model = find.byKey(
          ValueKey((ValueKey('http-tts-option-${engine.id}-model'), 'base')),
        );
        await tester.ensureVisible(model);
        await tester.tap(model);
        await tester.pumpAndSettle();
        await tester.tap(find.text('自选模型').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(token);
        await tester.enterText(token, 'saved-token');
        await tester.pump();
        tester.testTextInput.hide();
        final enhanced = find.byKey(
          ValueKey('http-tts-option-${engine.id}-enabled'),
        );
        await tester.ensureVisible(enhanced);
        await tester.tap(enhanced);
        await tester.pumpAndSettle();
        final save = find.byKey(const ValueKey('http-tts-save'));
        expect(store.selectedRule!.scriptOptions, isEmpty);
        expect(store.selectedRule!.selectedVoiceStyles, isEmpty);
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.text('已保存并设为 HTTP 朗读默认规则。'), findsOneWidget);
        expect(tester.takeException(), isNull);
        final editor = find.byKey(const ValueKey('http-tts-json-editor'));
        final originalJson =
            (tester.widget<TextField>(editor).controller!).text;
        await tester.ensureVisible(editor);
        await tester.enterText(editor, '$originalJson\n');
        await tester.pump();
        tester.testTextInput.hide();
        expect(
          tester
              .widget<CheckboxListTile>(
                find.byKey(const ValueKey('http-tts-script-opt-in')),
              )
              .value,
          isFalse,
        );
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.textContaining('勾选允许执行此脚本'), findsWidgets);
        expect(store.selectedRule!.scriptAllowed, isTrue);
        await tester.pumpWidget(const SizedBox());
        store.resetForTest();
        await store.load();
        final restored = store.selectedRule!;
        expect(restored.scriptOptions, {
          'model': 'custom',
          'token': 'saved-token',
          'enabled': 'true',
        });
        expect(restored.selectedVoiceStyles, {'a': 'gentle', 'b': 'clear'});
        expect(restored.activeEmotion?.id, 'happy');
        expect(restored.activeVoiceStyle?.scriptValue, 'provider-soft');
        expect(
          restored.copyWith(selectedToneId: 'b').activeVoiceStyle?.scriptValue,
          'provider-clear',
        );
      },
    );
  }
  test(
    'NG voices, parameters, literal Unicode body and expression reach the real loopback server',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final engine = rule.copyWith(
        scriptAllowed: true,
        allowLocalTarget: true,
        urlRule: 'http://127.0.0.1:${server.port}',
      );
      final voices = await LegadoTtsScript.voices(engine);
      expect(voices.single.name, 'modelA测试');
      final selected = engine.copyWith(speakers: voices).forExpression({
        'emotion': '警觉',
      });
      const line = '引号 " {{speakText}} 和 emoji 🔊';
      final received = server.first.then((request) async {
        final data = await utf8.decoder.bind(request).join();
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'res': {
              'items': [
                {
                  'sound': base64Encode([
                    73,
                    68,
                    51,
                    1,
                    2,
                    3,
                    4,
                    5,
                    6,
                    7,
                    8,
                    9,
                  ]),
                },
              ],
            },
          }),
        );
        await request.response.close();
        return (request.uri.path, request.method, jsonDecode(data));
      });
      final audio = await LegadoHttpTtsSynthesizer().synthesize(
        rule: selected,
        text: line,
        rate: 1.2,
      );
      final details = await received;
      expect(details.$1, '/speak');
      expect(details.$2, 'POST');
      expect(details.$3, {
        'word': line,
        'id': 'abc',
        'model': 'modelA',
        'emotion': '警觉',
        'speed': 60,
      });
      expect(audio.bytes.take(3), [73, 68, 51]);
    },
  );
  test(
    'refuses cross-origin addresses and reserved headers and handles cancellation',
    () async {
      for (final result in [
        "{url:'https://foreign.example/'}",
        "{url:'/a',headers:{Host:'fake'}}",
      ]) {
        final invalid = LegadoHttpTtsRule.fromJson({
          ...rule.toJson(),
          'script': 'function synthesize(){return $result;}',
        }).copyWith(scriptAllowed: true);
        await expectLater(
          LegadoTtsScript.request(invalid, '正文', 1),
          throwsFormatException,
        );
      }
      await expectLater(
        LegadoTtsScript.request(
          rule.copyWith(scriptAllowed: true),
          '正文',
          1,
          cancellation: BackendRequest()..cancel(),
        ),
        throwsA(isA<BackendRequestAborted>()),
      );
    },
  );
}
