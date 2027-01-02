import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_context_budget.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/secure_key_storage_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReaderAiFeaturesStore features;
  late AiSettingsStore settings;
  const route = ReaderAiFeatureRoute(providerId: 'text', modelId: 'reader');
  final chapter = StoryboardSource('她心想：我该怎么办？', []).forGeneration;
  final requests = <List>[];
  final bodies = <Map>[];
  late Future<String> Function(int) respond;
  late ReaderAiRequestCancellation token;
  const valid =
      '{"parts":[[2,"thought","林雨",null]],"scenes":[{"title":"重逢","start":1,"end":2}]}';
  const invalid = '{"parts":[[3,"thought","禁止回送",null]],"scenes":[]}';

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('storyboard-route-');
    Hive.init(root.path);
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    mockSecureKeyStorage();
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => root.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/ai_request'),
      (call) async => call.method == 'acquire' ? 'test-lease' : null,
    );
    final client = MockClient((request) async {
      expect(
        request.url.toString(),
        'https://text.invalid/v1/chat/completions',
      );
      final body = jsonDecode(utf8.decode(request.bodyBytes)) as Map;
      bodies.add(body);
      requests.add(body['messages'] as List);
      final content = await respond(requests.length);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {'role': 'assistant', 'content': content},
                'finish_reason': 'stop',
              },
            ],
            'usage': {
              'prompt_tokens': 12,
              'completion_tokens': 5,
              'total_tokens': 17,
            },
          }),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    features = http.runWithClient(
      () => ReaderAiFeaturesStore.instance,
      () => client,
    );
    settings = AiSettingsStore.instance;
    await features.load();
    await settings.upsertProvider(
      AiProviderProfile(
        id: 'text',
        label: 'text',
        baseUrl: 'https://text.invalid/v1',
        credentialRef: 'text-key',
        outputMode: AiOutputMode.jsonObject,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await AiCredentialStore.instance.write('text-key', 'mock-text');
  });
  setUp(() async {
    requests.clear();
    bodies.clear();
    token = ReaderAiRequestCancellation();
    await features.saveRoute(ReaderAiFeature.characters, route);
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    respond = (i) async => i == 1 ? invalid : valid;
  });

  Future<StoryboardResult> generate({
    bool repair = true,
    bool Function()? canSend,
    Set<String>? fields,
  }) {
    return features.generateStoryboardResult(
      bookId: 'book',
      chapterId: 'chapter',
      chapter: chapter,
      hints: const {'小雨': '林雨'},
      canSend: canSend ?? () => true,
      cancellation: token,
      previousTail: '丢弃\n一\n二\n三\n四\n五\n六\n前章末句',
      allowStructuralRepair: repair,
      performanceFields: fields,
    );
  }

  test(
    'configured context and output budgets reach the HTTP request',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 1024),
      );
      respond = (_) async => valid;
      await generate();
      expect(bodies.single['max_tokens'], 1024);
      final messages = (bodies.single['messages'] as List).cast<Map>();
      expect(
        estimateAiMessagesTokens([
          for (final m in messages)
            {'role': m['role'] as String, 'content': m['content'] as String},
        ]),
        lessThanOrEqualTo(4096 - 1024 - 512),
      );
    },
  );
  test(
    'a chapter that cannot fit is rejected without truncating or sending',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 1024),
      );
      await expectLater(
        features.generateStoryboardResult(
          bookId: 'book',
          chapterId: 'long',
          chapter: StoryboardSource(
            '“${'你好。' * 2000}”',
            const [],
          ).forGeneration,
          hints: const {},
          canSend: () => true,
          cancellation: token,
        ),
        throwsFormatException,
      );
      expect(requests, isEmpty);
    },
  );
  test(
    'optional role context shrinks without changing the chapter coordinates',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 1024),
      );
      respond = (_) async => valid;
      await features.generateStoryboardResult(
        bookId: 'book',
        chapterId: 'chapter',
        chapter: chapter,
        hints: {for (var i = 0; i < 40; i++) '人物$i': '画像' * 300},
        canSend: () => true,
        cancellation: token,
      );
      final data = jsonDecode(requests.single.last['content'] as String) as Map;
      expect(data['紧凑分镜正文'], contains('她心想：⟦D1⟧我该怎么办？⟦/D1⟧'));
      expect('画像'.allMatches(data['紧凑分镜正文'] as String).length, lessThan(12000));
      expect(bodies.single['max_tokens'], 1024);
    },
  );
  test(
    'routing omits unavailable directions in the prompt and response',
    () async {
      respond = (_) async => jsonEncode({
        ...jsonDecode(valid) as Map,
        'performances': [
          {
            'unit': 2,
            'emotion': '紧张',
            'emotionIntensity': 0.6,
            'performanceInstruction': '低声',
          },
        ],
      });
      final basic = await generate(fields: const {});
      expect(requests.first.first['content'], isNot(contains('performances')));
      expect(basic.performances, isEmpty);
      final emotional = await generate(fields: const {'emotion'});
      final prompt = requests.last.first['content'] as String;
      expect(prompt, contains('情绪仅happy/sad/angry/fear/surprise/disgust'));
      expect(prompt, isNot(contains('emotionIntensity')));
      expect(prompt, isNot(contains('performanceInstruction')));
      expect(emotional.performances[1]?.emotion, '紧张');
      expect(emotional.performances[1]?.intensity, isNull);
      expect(emotional.performances[1]?.instruction, isEmpty);
    },
  );

  test(
    'oversized prose uses one visible-context request and rejects hidden evidence',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 1024),
      );
      final text = '${'景色' * 800}她今年二十岁。林雨又名小雨。秘密造型细节${'景色' * 800}\n林雨说：“你好。”';
      final original = StoryboardSource(text, const []).forGeneration;
      respond = (_) async =>
          'R [["R1","林雨"]]\nA\nD1|R1\nP [["R1","f","y","她今年","二十岁"]]\nL [["R1","小雨","林雨又名小雨"]]\nT [["R1","秘密造型细节"]]\nW [["a","R1",[20,20],"P1","二十岁"]]';
      final result = await features.generateStoryboardResult(
        bookId: 'book',
        chapterId: 'visible',
        chapter: original,
        hints: const {},
        canSend: () => true,
        cancellation: token,
        performanceFields: const {},
      );
      expect(requests, hasLength(1));
      final source =
          jsonDecode(requests.single.last['content'] as String)['紧凑分镜正文']
              as String;
      expect(source, contains('〔省略〕'));
      expect(source, isNot(contains('她今年二十岁')));
      expect(result.speakerProfiles, isEmpty);
      expect(result.aliasHints, isEmpty);
      expect(result.stageEvidence?.facts ?? [], isEmpty);
      expect(result.source?.signature, original.signature);
      expect(result.parts.values.map((p) => p.kind), [SpeechKind.dialogue]);
    },
  );
  test(
    'portrait extraction rejects a changed context route before using its reply',
    () async {
      respond = (_) async {
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
        );
        return '{"scene":"clicked","title":"白衣","description":"白衣","quotes":["林雨身着白衣"]}';
      };
      await expectLater(
        features.extractCharacterLook(
          bookId: 'book',
          chapterId: 'portrait-context-change',
          name: '林雨',
          text: '林雨身着白衣。',
          offset: 0,
          cancellation: token,
        ),
        throwsA(
          isA<AiNetworkException>().having(
            (error) => error.code,
            'code',
            'PROVIDER_CHANGED',
          ),
        ),
      );
      expect(requests, hasLength(1));
    },
  );

  test(
    'long intact dialogue uses per-window NG compression and reloads original coordinates',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
      );
      final quote = '“${'🌙完整对白' * 1400}”';
      final text = [
        for (var i = 0; i < 90; i++) '林雨说：“第$i次${'台词' * 30}。”',
        '林雨说：$quote',
        for (var i = 90; i < 180; i++) '林雨说：“第$i次${'台词' * 30}。”',
      ].join('\n');
      final chapter = StoryboardSource(text, const []).forGeneration;
      final windows = features.storyboardWindows(chapter, const {});
      expect(windows.length, greaterThan(1));
      expect(windows.map((window) => window.source.text).join(), text);
      final begin = text.indexOf(quote), end = begin + quote.length;
      expect(
        windows.where((window) => window.start <= begin && window.end >= end),
        hasLength(1),
      );
      expect(
        windows.any(
          (window) => window.source.compactPrompt(const {}).contains('〔省略〕'),
        ),
        isTrue,
      );
      respond = (_) async {
        final data = jsonDecode(requests.last.last['content'] as String) as Map;
        final prompt = data['紧凑分镜正文'] as String;
        return 'R [["R1","林雨"]]\nA\n${RegExp(r'⟦D([0-9]+)⟧').allMatches(prompt).map((m) => 'D${m[1]}|R1').join('\n')}';
      };
      var confirmed = 0;
      final result = await features.generateStoryboardResult(
        bookId: 'book',
        chapterId: 'atomic-compressed',
        chapter: chapter,
        hints: const {},
        performanceFields: const {},
        canSend: () => true,
        cancellation: token,
        confirmWindowedRequests: (count, maximum) async {
          confirmed = count;
          expect(count, windows.length);
          expect(maximum, count);
          expect(requests, isEmpty);
          return true;
        },
      );
      expect(confirmed, requests.length);
      expect(result.source!.text, text);
      expect(result.source!.units, chapter.units);
      final dialogueUnits = result.source!.units
          .where((unit) => unit.start >= begin && unit.end <= end)
          .toList();
      expect(dialogueUnits.first.start, begin);
      expect(dialogueUnits.last.end, end);
      expect(
        dialogueUnits
            .map((unit) => text.substring(unit.start, unit.end))
            .join(),
        quote,
      );
      final cache = StoryboardCache('book', 'atomic-compressed', (
        chapter: 0,
        base: 0,
      ));
      await cache.save(result.source!, result.parts, scenes: result.scenes);
      final restored = await cache.load(chapter);
      expect(restored.source.text, text);
      expect(restored.parts, result.parts);
      expect(restored.source.units, result.source!.units);
    },
  );

  for (final revoked in [false, true]) {
    test(
      'awaited dispatch guard prevents sending after ${revoked ? 'revocation' : 'cancellation'}',
      () async {
        var current = true;
        await expectLater(
          features.generateStoryboardResult(
            bookId: 'book',
            chapterId: 'dispatch-guard-$revoked',
            chapter: chapter,
            hints: const {},
            canSend: () => current,
            cancellation: token,
            performanceFields: const {},
            beforeStoryboardRequest: () async {
              await Future<void>.value();
              if (revoked) {
                current = false;
              } else {
                token.cancel();
              }
            },
          ),
          throwsA(
            isA<AiNetworkException>().having(
              (error) => error.code,
              'code',
              revoked ? 'STALE_POSITION' : 'REQUEST_ABORTED',
            ),
          ),
        );
        expect(requests, isEmpty);
      },
    );
  }

  for (final automatic in [false, true]) {
    for (final gate in [
      'context',
      'output',
      'provider',
      'credential',
      'rotation',
      'consent',
      'device',
    ]) {
      test(
        '${automatic ? 'automatic' : 'manual'} dispatch rechecks $gate after awaiting registration',
        () async {
          final profile = settings.provider('text')!;
          addTearDown(() => settings.upsertProvider(profile));
          if (automatic) {
            await settings.setBookOverride('dispatch-guard', 'enabled', true);
            addTearDown(() => settings.clearBookOverrides('dispatch-guard'));
          }
          var registered = false;
          await expectLater(
            features.generateStoryboardResult(
              automatic: automatic,
              bookId: 'dispatch-guard',
              chapterId: 'dispatch-$automatic-$gate',
              chapter: chapter,
              hints: const {},
              canSend: () => true,
              cancellation: token,
              performanceFields: const {},
              beforeStoryboardRequest: () async {
                registered = true;
                switch (gate) {
                  case 'context':
                    await features.saveRoute(
                      ReaderAiFeature.characters,
                      route.copyWith(contextWindow: 4096),
                    );
                  case 'output':
                    await features.saveRoute(
                      ReaderAiFeature.characters,
                      route.copyWith(outputTokenLimit: 512),
                    );
                  case 'provider':
                    await settings.upsertProvider(
                      profile.copyWith(baseUrl: 'https://changed.invalid/v1'),
                    );
                  case 'rotation':
                    await AiCredentialStore.instance.write(
                      'text-key',
                      'rotated-fixture',
                    );
                    addTearDown(
                      () => AiCredentialStore.instance.write(
                        'text-key',
                        'mock-text',
                      ),
                    );
                  case 'credential':
                    await settings.upsertProvider(
                      profile.copyWith(credentialRef: 'changed-key'),
                    );
                  case 'consent':
                    await settings.saveDevice(
                      const AiDeviceSettings(cloudConsent: false),
                    );
                  case 'device':
                    await settings.saveDevice(
                      const AiDeviceSettings(
                        cloudConsent: true,
                        deviceDisabled: true,
                      ),
                    );
                }
              },
            ),
            throwsA(
              isA<AiNetworkException>().having(
                (error) => error.code,
                'code',
                switch (gate) {
                  'consent' => 'NO_CONSENT',
                  'device' => 'DEVICE_DISABLED',
                  _ => 'PROVIDER_CHANGED',
                },
              ),
            ),
          );
          expect(registered, isTrue);
          expect(requests, isEmpty);
        },
      );
    }
  }

  test(
    'multi-window requests need explicit additional consent and lift original offsets',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
      );
      final text = [
        for (var i = 0; i < 80; i++) '林雨说：“第$i次${'台词' * 30}。”',
      ].join('\n');
      final original = StoryboardSource(text, const []).forGeneration;
      Future<StoryboardResult> run({
        Future<bool> Function(int, int)? confirm,
      }) => features.generateStoryboardResult(
        bookId: 'book',
        chapterId: 'windows',
        chapter: original,
        hints: const {},
        canSend: () => true,
        cancellation: token,
        performanceFields: const {},
        confirmWindowedRequests: confirm,
      );
      await expectLater(
        run(),
        throwsA(
          isA<AiNetworkException>().having(
            (e) => e.code,
            'code',
            'WINDOW_CONSENT_REQUIRED',
          ),
        ),
      );
      expect(requests, isEmpty);
      var count = 0;
      respond = (_) async {
        final source =
            jsonDecode(requests.last.last['content'] as String)['紧凑分镜正文']
                as String;
        final ids = RegExp(r'⟦D([0-9]+)⟧').allMatches(source).map((m) => m[1]);
        return 'R [["R1","林雨"]]\nA\n${ids.map((id) => 'D$id|R1').join('\n')}';
      };
      final result = await run(
        confirm: (requests, maximum) async {
          count = requests;
          expect(maximum, requests);
          return true;
        },
      );
      expect(count, greaterThan(1));
      expect(requests, hasLength(count));
      expect(result.source?.text, text);
      expect(result.parts, hasLength(original.compactCandidateIndices.length));
      final merged = result.source!;
      expect(
        [
          for (final index in result.parts.keys)
            text.substring(merged.units[index].start, merged.units[index].end),
        ],
        [
          for (final index in original.compactCandidateIndices)
            text.substring(
              original.units[index].start,
              original.units[index].end,
            ),
        ],
      );
    },
  );
  test(
    'one oversized paragraph requires consent before any window is sent',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
      );
      final text = [
        for (var i = 0; i < 80; i++) '🌙林雨说：“第$i次${'台词' * 30}。”',
      ].join();
      final original = StoryboardSource(text, const []).forGeneration;
      Future<StoryboardResult> run(Future<bool> Function(int, int)? confirm) =>
          features.generateStoryboardResult(
            bookId: 'book',
            chapterId: 'single-paragraph-windows',
            chapter: original,
            hints: const {},
            canSend: () => true,
            cancellation: token,
            performanceFields: const {},
            confirmWindowedRequests: confirm,
          );
      for (final confirm in <Future<bool> Function(int, int)?>[
        null,
        (_, _) async => false,
      ]) {
        await expectLater(
          run(confirm),
          throwsA(
            isA<AiNetworkException>().having(
              (error) => error.code,
              'code',
              'WINDOW_CONSENT_REQUIRED',
            ),
          ),
        );
        expect(requests, isEmpty);
      }
      respond = (_) async {
        final prompt =
            jsonDecode(requests.last.last['content'] as String)['紧凑分镜正文']
                as String;
        return 'R [["R1","林雨"]]\nA\n${RegExp(r'⟦D([0-9]+)⟧').allMatches(prompt).map((match) => 'D${match[1]}|R1').join('\n')}';
      };
      var confirmedWindows = 0;
      final result = await run((count, maximum) async {
        expect(requests, isEmpty);
        expect(count, greaterThan(1));
        expect(maximum, count);
        confirmedWindows = count;
        return true;
      });
      expect(requests, hasLength(confirmedWindows));
      final merged = result.source!;
      expect(merged.text, text);
      expect(result.parts, hasLength(original.compactCandidateIndices.length));
      expect(
        [
          for (final index in result.parts.keys)
            text.substring(merged.units[index].start, merged.units[index].end),
        ],
        [
          for (final index in original.compactCandidateIndices)
            text.substring(
              original.units[index].start,
              original.units[index].end,
            ),
        ],
      );
      for (final body in bodies) {
        expect(
          estimateAiMessagesTokens([
            for (final message in body['messages'] as List)
              {
                'role': message['role'] as String,
                'content': message['content'] as String,
              },
          ]),
          lessThanOrEqualTo(4096 - 512 - 512),
        );
      }
    },
  );

  test(
    'a cancelled window batch stops before later calls and keeps the prior cache',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
      );
      final text = [
        for (var i = 0; i < 80; i++) '林雨说：“第$i次${'台词' * 30}。”',
      ].join('\n');
      final original = StoryboardSource(text, const []).forGeneration;
      final cache = StoryboardCache('book', 'cancel-windows', (
        chapter: 0,
        base: 0,
      ));
      await cache.save(original, {
        original.compactCandidateIndices.first: (
          kind: SpeechKind.dialogue,
          speaker: '手动保留',
          stage: null,
        ),
      });
      final before = (await StoryboardCache.chapters(
        'book',
      )).singleWhere((c) => c.chapterId == 'cancel-windows').revision;
      respond = (_) async {
        token.cancel();
        final source =
            jsonDecode(requests.last.last['content'] as String)['紧凑分镜正文']
                as String;
        return 'R [["R1","林雨"]]\nA\n${RegExp(r'⟦D([0-9]+)⟧').allMatches(source).map((m) => 'D${m[1]}|R1').join('\n')}';
      };
      await expectLater(
        features.generateStoryboardResult(
          bookId: 'book',
          chapterId: 'cancel-windows',
          chapter: original,
          hints: const {},
          canSend: () => true,
          cancellation: token,
          performanceFields: const {},
          confirmWindowedRequests: (_, _) async => true,
        ),
        throwsA(isA<AiNetworkException>()),
      );
      expect(requests, hasLength(1));
      expect(
        (await StoryboardCache.chapters(
          'book',
        )).singleWhere((c) => c.chapterId == 'cancel-windows').revision,
        before,
      );
    },
  );

  test(
    'new requests use compact partitions while accepting the legacy JSON replies',
    () async {
      respond = (_) async =>
          'R [["R1","林雨"]]\nA\n${[for (var i = 0; i < chapter.compactCandidateIndices.length; i++) 'D${i + 1}|H:R1'].join('\n')}';
      final result = await generate(fields: const {});
      expect(result.parts.values.single.kind, SpeechKind.thought);
      expect(result.parts.values.single.speaker, '林雨');
      final prompt = requests.single.first['content'] as String;
      expect(prompt, contains('R [["R1"'));
      expect(prompt, contains('M/F表示未具名男/女声'));
      final data = jsonDecode(requests.single.last['content'] as String) as Map;
      expect(data['紧凑分镜正文'], contains('⟦D1⟧'));
      expect(data['紧凑分镜正文'], contains('⟦/D1⟧'));
      requests.clear();
      respond = (_) async => valid;
      final legacy = await generate(fields: const {});
      expect(legacy.parts[1]?.kind, SpeechKind.thought);
    },
  );

  test(
    'repair preserves context, never numbers previous lines, and accounts for both requests',
    () async {
      await AiStore.instance.init();
      final before = {
        for (final request in await AiStore.instance.requests())
          request.requestId,
      };
      final result = await generate();
      expect(result.parts[1]?.kind, SpeechKind.thought);
      expect(requests, hasLength(2));
      expect(requests.last.last, requests.first.last);
      final data = jsonDecode(requests.last.last['content'] as String) as Map;
      expect(data['前章末尾（仅供衔接）'], '一\n二\n三\n四\n五\n六\n前章末句');
      expect(data.containsKey('本章资料'), isFalse);
      expect(data['紧凑分镜正文'], contains('她心想：⟦D1⟧我该怎么办？⟦/D1⟧'));
      expect(
        '我该怎么办？'.allMatches(requests.last.last['content'] as String),
        hasLength(1),
      );
      expect(requests.last.toString(), contains('未通过结构校验'));
      expect(requests.last.toString(), isNot(contains('禁止回送')));
      final records = (await AiStore.instance.requests())
          .where((record) => !before.contains(record.requestId))
          .toList();
      expect(records, hasLength(2));
      expect(records.where((e) => e.errorCode != null), hasLength(1));
      expect(records.every((e) => e.usage.totalTokens == 17), isTrue);
    },
  );

  test(
    'a second invalid reply ends repair and an unapproved retry is never sent',
    () async {
      respond = (_) async => '{"parts":[]}';
      await expectLater(generate(), throwsFormatException);
      expect(requests, hasLength(2));
      requests.clear();
      await expectLater(generate(repair: false), throwsFormatException);
      expect(requests, hasLength(1));
    },
  );

  test(
    'a route change during foreground acquisition prevents any send',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fqapp/ai_request');
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'acquire') return null;
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(modelId: 'new-model'),
        );
        return 'changed';
      });
      try {
        await expectLater(
          generate(),
          throwsA(
            isA<AiNetworkException>().having(
              (e) => e.code,
              'code',
              'PROVIDER_CHANGED',
            ),
          ),
        );
        expect(requests, isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'acquire' ? 'test-lease' : null,
        );
      }
    },
  );

  for (final operation in ['storyboard', 'portrait']) {
    test(
      'a stale $operation destination neither sends nor adds usage',
      () async {
        await AiStore.instance.init();
        final before = {
          for (final request in await AiStore.instance.requests())
            request.requestId,
        };
        final confirmed = features.portraitDestination(
          ReaderAiFeature.characters,
        )!;
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(modelId: 'changed-after-confirmation'),
        );
        await expectLater(
          operation == 'storyboard'
              ? features.generateStoryboardResult(
                  bookId: 'book',
                  chapterId: 'stale-storyboard',
                  chapter: chapter,
                  hints: const {},
                  confirmedDestination: confirmed,
                  canSend: () => true,
                  cancellation: token,
                )
              : features.extractCharacterLook(
                  bookId: 'book',
                  chapterId: 'stale-portrait',
                  name: '林雨',
                  text: '林雨穿着白衣。',
                  offset: 0,
                  confirmedDestination: confirmed,
                  cancellation: token,
                ),
          throwsA(
            isA<AiNetworkException>().having(
              (e) => e.code,
              'code',
              'PROVIDER_CHANGED',
            ),
          ),
        );
        expect(requests, isEmpty);
        expect({
          for (final request in await AiStore.instance.requests())
            request.requestId,
        }, before);
      },
    );
  }

  for (final gate in ['cancel', 'route', 'chapter', 'consent']) {
    test('no follow-up after $gate changes', () async {
      respond = (_) async {
        if (gate == 'cancel') token.cancel();
        if (gate == 'route') {
          await features.saveRoute(
            ReaderAiFeature.characters,
            route.copyWith(modelId: 'another-model'),
          );
        }
        if (gate == 'consent') {
          await settings.saveDevice(
            const AiDeviceSettings(cloudConsent: false),
          );
        }
        return invalid;
      };
      await expectLater(
        generate(canSend: () => gate != 'chapter' || requests.isEmpty),
        throwsA(isA<AiNetworkException>()),
      );
      expect(requests, hasLength(1));
    });
  }

  test(
    'AI casting uses a numbered snapshot and obeys cancellation and consent',
    () async {
      const speaker = HttpTtsOption(
        'female',
        '柔和女声',
        gender: 'female',
        language: 'zh-CN',
        extra: {
          'profile': {
            'tone': '柔和',
            'headers': {'Authorization': 'private-casting-credential'},
          },
        },
      );
      final snapshot = ReadAloudCastingRequest.build(
        targets: const [
          ReadAloudCastTarget(
            key: (name: '林雨', stage: null),
            gender: 'f',
            samples: ['你好。'],
          ),
        ],
        voices: {'female': castingVoiceLabel(speaker), 'male': 'male 中文'},
        speakers: const {'female': speaker},
      );
      respond = (_) async => '{"a":[[1,1,0.9]]}';
      final destination = features.portraitDestination(
        ReaderAiFeature.characters,
      )!;
      final choices = await features.assignCastVoices(
        bookId: 'book',
        chapterId: 'chapter',
        request: snapshot,
        confirmedDestination: destination,
        canSend: () => true,
        cancellation: token,
      );
      expect(choices.values.single.voice, 'female');
      expect(bodies.single['max_tokens'], 280);
      expect(bodies.single['reasoning_effort'], 'none');
      expect(
        jsonDecode(requests.single.last['content'] as String)['r'][0]['name'],
        '林雨',
      );
      final sent = requests.single.last['content'] as String;
      final group = (jsonDecode(sent)['v'] as List).single as Map;
      expect(group['language'], 'zh-CN');
      expect(group['gender'], 'female');
      expect(group['fields'], ['profile']);
      expect(group['voices'], [
        [
          1,
          '柔和女声',
          {'tone': '柔和'},
        ],
      ]);
      expect(sent, isNot(contains('private-casting-credential')));
      requests.clear();
      token.cancel();
      await expectLater(
        features.assignCastVoices(
          bookId: 'book',
          chapterId: 'chapter',
          request: snapshot,
          confirmedDestination: destination,
          canSend: () => true,
          cancellation: token,
        ),
        throwsA(isA<AiNetworkException>()),
      );
      expect(requests, isEmpty);
      token = ReaderAiRequestCancellation();
      await settings.saveDevice(const AiDeviceSettings(cloudConsent: false));
      await expectLater(
        features.assignCastVoices(
          bookId: 'book',
          chapterId: 'chapter',
          request: snapshot,
          confirmedDestination: destination,
          canSend: () => true,
          cancellation: token,
        ),
        throwsA(isA<AiNetworkException>()),
      );
      expect(requests, isEmpty);
    },
  );
  test(
    'speaker identification accepts NG length names and rejects controls',
    () {
      const name = 'Alexandria Montgomery-Wellington';
      expect(
        ReaderAiFeaturesStore.parseSpeakers(
          jsonEncode({
            'speakers': {'1': name, '2': 'a' * 129, '3': 'invalid\tname'},
          }),
          {1, 2, 3},
        ),
        {1: name},
      );
    },
  );
}
