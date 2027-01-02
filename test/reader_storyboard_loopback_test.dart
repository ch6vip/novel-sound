import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/ai_reading/ai_budget.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/ai_reading/ai_context_budget.dart';
import 'package:fqapp/services/ai_reading/ai_credentials.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/legado_http_tts_voice.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_cast_session.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/system_tts_voice_binding.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/secure_key_storage_mock.dart';
import 'support/self_signed_tls_server.dart';
import 'support/fakes.dart' show MemoryReaderStore;

class _RealLoopbackHttp extends HttpOverrides {}

class _NativeStoryboardPlan {
  _NativeStoryboardPlan._(
    this.root,
    this._previousPlatform,
    this._previousPreferences,
  );

  static const _ttsChannel = MethodChannel('fqapp/system_tts');
  static const _nativeChannel = MethodChannel('fqapp/native_player');

  final Directory root;
  final TargetPlatform? _previousPlatform;
  final SystemTtsPreferences _previousPreferences;
  final ttsCalls = <MethodCall>[];
  final nativeCalls = <MethodCall>[];
  Map<String, dynamic>? _nativeState;
  SystemTtsPlayback? _playback;
  Future<void> Function()? afterStart;

  SystemTtsPlayback get playback => _playback!;

  static Future<_NativeStoryboardPlan> create(
    String bookId,
    List<String> texts,
  ) async {
    final fixture = _NativeStoryboardPlan._(
      await Directory.systemTemp.createTemp('storyboard-native-plan-'),
      debugDefaultTargetPlatformOverride,
      await SystemTtsPreferences.load(),
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(_ttsChannel, (call) async {
      fixture.ttsCalls.add(call);
      if (call.method == 'engines') {
        return {'defaultEngine': 'loopback-engine'};
      }
      if (call.method == 'voices') {
        return [
          {
            'name': 'native-female',
            'locale': 'zh-CN',
            'label': '中文女声',
            'network': false,
            'quality': 300,
          },
        ];
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_nativeChannel, (call) async {
      fixture.nativeCalls.add(call);
      if (call.method == 'nativeNarrationRoot') return fixture.root.path;
      if (call.method == 'nativeNarrationSnapshot') {
        final state = fixture._nativeState;
        return state == null ? null : Map<String, dynamic>.of(state);
      }
      if (call.method == 'nativeNarrationStart') {
        final args = call.arguments as Map;
        final path = args['plan'] as String;
        final manifest =
            jsonDecode(await File('$path/manifest.json').readAsString()) as Map;
        final chapter =
            jsonDecode(
                  await File('$path/${args['chapter']}.json').readAsString(),
                )
                as Map;
        fixture._nativeState = {
          'owner': manifest['owner'],
          'bookId': manifest['bookId'],
          'plan': path,
          'chapterId': chapter['id'],
          'text': chapter['text'],
          'titleEnd': chapter['titleEnd'],
          'pageRanges': chapter['pageRanges'],
          'chapter': args['chapter'],
          'start': 0,
          'end': 0,
          'wantPlay': args['autoplay'] != false,
          'loading': false,
          'ended': false,
        };
        await fixture.afterStart?.call();
        return true;
      }
      if (call.method == 'nativeNarrationCommand') {
        final args = call.arguments as Map;
        if (args['owner'] != fixture._nativeState?['owner']) return false;
        if (args['action'].toString().startsWith('board')) {
          final state = fixture._nativeState!;
          if (args['action'] == 'boardStop') {
            state.remove('boardToken');
            state.remove('boardChapter');
            state['boardComplete'] = true;
            return true;
          }
          final index = args['chapter'];
          final request = args['clip'];
          if (state['boardToken'] != request ||
              state['boardChapter'] != index) {
            return false;
          }
          if (args['action'] == 'boardProgress') return true;
          if (args['action'] == 'boardReady') {
            final path = state['plan'];
            final staged = File('$path/$index.$request.sources');
            if (await staged.exists()) {
              await staged.rename('$path/manifest.json');
            }
            await File(
              '$path/$index.$request.board',
            ).rename('$path/$index.json');
            state['boardRevision'] = request;
          }
          state.remove('boardToken');
          state.remove('boardChapter');
        }
        if (args['action'] == 'pause') {
          fixture._nativeState!['wantPlay'] = false;
        }
        if (args['action'] == 'play') fixture._nativeState!['wantPlay'] = true;
        if (args['action'] == 'stop') fixture._nativeState = null;
        return true;
      }
      if (call.method == 'nativeNarrationConfigure') return true;
      return null;
    });
    try {
      await const SystemTtsPreferences(engine: 'loopback-engine').save();
      fixture._playback = SystemTtsPlayback(
        SystemTtsBook(
          bookId: bookId,
          title: '本机分镜计划',
          startIndex: 0,
          localOnly: true,
          chapters: [
            for (var number = 0; number < texts.length; number++)
              Chapter(
                itemId: 'storyboard-plan-$number',
                title: '',
                volumeName: '',
              ),
          ],
          initialContent: ChapterContent.fromPlainText(texts.first),
          textLoader: (chapter) async {
            final number = int.parse(
              chapter.itemId.substring('storyboard-plan-'.length),
            );
            return texts[number];
          },
          historyStore: MemoryReaderStore(),
        ),
        beforePlay: () async {},
        onStop: () {},
      );
      await fixture.playback.openChapter(0, autoplay: false);
      expect(fixture.playback.error, isNull);
      expect(fixture.playback.roles?.enabled, isTrue);
      return fixture;
    } catch (_) {
      await fixture.close();
      rethrow;
    }
  }

  Future<({List<Map<String, dynamic>> chapters, List<String> contents})>
  plan() async {
    final start = nativeCalls
        .where((call) => call.method == 'nativeNarrationStart')
        .single;
    final path = (start.arguments as Map)['plan'] as String;
    final manifestText = await File('$path/manifest.json').readAsString();
    final manifest = jsonDecode(manifestText) as Map;
    final contents = [manifestText];
    final chapters = <Map<String, dynamic>>[];
    for (var number = 0; number < (manifest['count'] as int); number++) {
      final content = await File('$path/$number.json').readAsString();
      contents.add(content);
      chapters.add(jsonDecode(content) as Map<String, dynamic>);
    }
    return (chapters: chapters, contents: contents);
  }

  Future<void> close() async {
    try {
      await _playback?.close();
    } finally {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_ttsChannel, null);
      messenger.setMockMethodCallHandler(_nativeChannel, null);
      debugDefaultTargetPlatformOverride = _previousPlatform;
      await _previousPreferences.save();
      await root.delete(recursive: true);
    }
  }
}

void _expectNativePlanHasNoAiCredentials(List<String> contents, int port) {
  for (final content in contents) {
    for (final privateValue in [
      'test-loopback-only',
      'loopback-key',
      'https://127.0.0.1:$port',
      'castDestination',
      'storyboardDestination',
      'confirmedPlanDestination',
      'confirmedStoryboardDestination',
      'local_cast_consent_v1',
      'credentialRef',
      'providerId',
      'baseUrl',
      'modelId',
      'Authorization',
    ]) {
      expect(content, isNot(contains(privateValue)));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ReaderAiFeaturesStore features;
  late AiSettingsStore settings;
  late Map<String, String> secureKeys;
  late HttpServer server;
  late IOClient client;
  late ReaderAiRequestCancellation token;
  final received = <Map>[];
  final catalogue = <HttpRequest>[];
  var redirectCatalogue = false;
  late Future<void> Function(HttpRequest request, Map body) reply;
  const route = ReaderAiFeatureRoute(
    providerId: 'local',
    modelId: 'loopback',
    contextWindow: 8192,
    outputTokenLimit: 1024,
  );

  Future<void> respond(HttpRequest request, String content) async {
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'choices': [
          {
            'message': {'role': 'assistant', 'content': content},
            'finish_reason': 'stop',
          },
        ],
        'usage': {
          'prompt_tokens': 40,
          'completion_tokens': 20,
          'total_tokens': 60,
        },
      }),
    );
    await request.response.close();
  }

  // Keep a partial response on the wire until the client cancels. Own the
  // socket directly so cleanup never writes a final HTTP chunk to a closed TLS
  // stream. Complete teardown before the next test reuses the server.
  Future<void> partialReply(
    HttpRequest request,
    Completer<void> started,
    Future<void> release,
  ) async {
    final body = utf8.encode('{"choices":[');
    request.response.headers.contentType = ContentType.json;
    request.response.contentLength = body.length + 100;
    final socket = await request.response.detachSocket(writeHeaders: true);
    try {
      socket.add(body);
      await socket.flush();
      started.complete();
      await release;
    } finally {
      socket.destroy();
    }
  }

  String compactReply(Map body) {
    final data =
        jsonDecode((body['messages'] as List).last['content'] as String) as Map;
    final prompt = data['紧凑分镜正文'] as String;
    return 'R [["R1","林雨"]]\nA\n${RegExp(r'⟦D([0-9]+)⟧').allMatches(prompt).map((m) => 'D${m[1]}|R1').join('\n')}';
  }

  Future<NarrationRoles> loadRoles(String bookId) async {
    final roles = NarrationRoles(
      bookId,
      'cast-session',
      '林雨说：“你好。”',
      'loopback-engine',
    );
    await roles.load();
    return roles;
  }

  Future<NarrationRoles> createRoles(String bookId) async {
    final roles = await loadRoles(bookId);
    roles.enabled = true;
    roles.manual[0] = '林雨';
    await roles.save();
    await settings.setBookOverride(bookId, 'enabled', true);
    return loadRoles(bookId);
  }

  Future<NarrationRoles> loadPlanChapter(String bookId, int chapter) async {
    final name = chapter == 0 ? '林雨' : '苏雨';
    final roles = NarrationRoles(
      bookId,
      'plan-cast-$chapter',
      '手动人物说：“请先入座。”\n已存人物说：“大家好。”\n$name说：“你好。”',
      'loopback-engine',
      position: (chapter: chapter, base: 0),
    );
    await roles.load();
    return roles;
  }

  Future<NarrationRoles> createPlanChapter(String bookId, int chapter) async {
    final roles = await loadPlanChapter(bookId, chapter);
    roles.enabled = true;
    roles.manual.addAll({0: '手动人物', 1: '已存人物', 2: chapter == 0 ? '林雨' : '苏雨'});
    if (chapter == 0) {
      roles.bindVoice('手动人物', 'manual');
      expect(
        roles.applyCastingChoices({
          (name: '已存人物', stage: null): const ReadAloudVoiceChoice('saved', .95),
        }),
        1,
      );
    }
    await roles.save();
    await settings.setBookOverride(bookId, 'enabled', true);
    return loadPlanChapter(bookId, chapter);
  }

  const planVoices = {
    'manual': '手动中文女声',
    'saved': '已存中文女声',
    'auto-first': '甲中文女声',
    'auto-second': '乙中文女声',
  };

  Object budgetUsage(AiBudgetProjection projection) => (
    projection.requestCount,
    projection.taskCount,
    projection.tokenSum,
    projection.reservedRequestCount,
    projection.reservedTaskCount,
    projection.reservedTokenSum,
    projection.unknownUsageCount,
  );

  Future<Set<String>> requestIds() async {
    await AiStore.instance.init();
    return {
      for (final record in await AiStore.instance.requests()) record.requestId,
    };
  }

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('storyboard-loopback-');
    Hive.init(root.path);
    SharedPreferences.setMockInitialValues({});
    secureKeys = mockSecureKeyStorage();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => root.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/ai_request'),
      (call) async => call.method == 'acquire' ? 'local-lease' : null,
    );
    server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      await createSelfSignedSecurityContext(),
    );
    server.listen((request) async {
      if (request.uri.path == '/v1/models') {
        catalogue.add(request);
        expect(request.method, 'GET');
        expect(request.uri.query, isEmpty);
        expect(
          request.headers.value('authorization'),
          'Bearer test-loopback-only',
        );
        expect(await request.isEmpty, true);
        if (redirectCatalogue) {
          request.response.statusCode = 302;
          request.response.headers.set('Location', '/v1/chat/completions');
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'data': [
                {'id': 'other', 'context_length': 4096},
                {
                  'id': 'loopback',
                  'context_length': 128000,
                  'top_provider': {
                    'context_length': 65536,
                    'max_completion_tokens': 4096,
                  },
                },
              ],
            }),
          );
        }
        await request.response.close();
        return;
      }
      expect(request.method, 'POST');
      expect(request.uri.path, '/v1/chat/completions');
      expect(request.headers.contentType?.mimeType, 'application/json');
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      received.add(body);
      await reply(request, body);
    });
    final transport =
        HttpOverrides.runWithHttpOverrides(
            () => HttpClient(),
            _RealLoopbackHttp(),
          )
          ..badCertificateCallback = (certificate, host, port) =>
              host == '127.0.0.1' && port == server.port;
    client = IOClient(transport);
    features = http.runWithClient(
      () => ReaderAiFeaturesStore.instance,
      () => client,
    );
    settings = AiSettingsStore.instance;
    await features.load();
    await settings.upsertProvider(
      AiProviderProfile(
        id: 'local',
        label: 'local',
        baseUrl: 'https://127.0.0.1:${server.port}/v1',
        credentialRef: 'loopback-key',
        outputMode: AiOutputMode.jsonObject,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await AiCredentialStore.instance.write(
      'loopback-key',
      'test-loopback-only',
    );
    addTearDown(() async {
      client.close();
      await server.close(force: true);
      await Hive.close();
      await root.delete(recursive: true);
    });
  });
  setUp(() async {
    received.clear();
    catalogue.clear();
    redirectCatalogue = false;
    token = ReaderAiRequestCancellation();
    await features.saveRoute(ReaderAiFeature.characters, route);
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
    reply = (request, body) => respond(request, compactReply(body));
  });

  test(
    'model directory uses the confirmed origin and the selected route limits',
    () async {
      const feature = ReaderAiFeature.characters;
      final target = features.portraitDestination(feature)!;
      final limits = await features.readCharacterModelLimits(target, token);
      expect(limits, (context: 65536, output: 4096));
      expect(catalogue, hasLength(1));
      expect(received, isEmpty);
      expect(features.route(feature).contextWindow, 8192);
      await features.saveRoute(
        feature,
        route.copyWith(
          contextWindow: limits.context,
          outputTokenLimit: limits.output,
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('reader_ai_features_v1')!);
      expect(saved['characters']['contextWindow'], 65536);
      expect(saved['characters']['outputTokenLimit'], 4096);
    },
  );

  test(
    'a model directory cannot redirect credentials or query a stale destination',
    () async {
      const feature = ReaderAiFeature.characters;
      final target = features.portraitDestination(feature)!;
      redirectCatalogue = true;
      await expectLater(
        features.readCharacterModelLimits(target, token),
        throwsA(isA<AiNetworkException>()),
      );
      await features.saveRoute(feature, route.copyWith(modelId: 'other'));
      await expectLater(
        features.readCharacterModelLimits(target, token),
        throwsA(isA<AiNetworkException>()),
      );
      expect(catalogue, hasLength(1));
      expect(received, isEmpty);
      expect(
        AiChatCompletionsClient.catalogueUri(
          'https://example.org/api/v1/chat/completions',
        ).path,
        '/api/v1/models',
      );
      expect(
        () => AiChatCompletionsClient.catalogueUri(
          'https://example.org/v1?token=x',
        ),
        throwsA(isA<AiNetworkException>()),
      );
    },
  );

  test(
    'persisted model budgets reach a real HTTPS loopback request and ledger',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final stored =
          jsonDecode(prefs.getString('reader_ai_features_v1')!) as Map;
      final reopened = ReaderAiFeatureRoute.fromJson(stored['characters']);
      expect(reopened.contextWindow, 8192);
      expect(reopened.outputTokenLimit, 1024);
      final result = await features.generateStoryboardResult(
        bookId: 'loopback',
        chapterId: 'small',
        chapter: StoryboardSource('林雨说：“你好。”', const []).forGeneration,
        hints: const {},
        canSend: () => true,
        cancellation: token,
        performanceFields: const {},
      );
      expect(result.parts.values.single.speaker, '林雨');
      final body = received.single;
      expect(body['model'], 'loopback');
      expect(body['max_tokens'], 1024);
      expect(
        estimateAiMessagesTokens([
          for (final m in body['messages'] as List)
            {'role': m['role'] as String, 'content': m['content'] as String},
        ]),
        lessThanOrEqualTo(reopened.contextBudget.input(1024)),
      );
      final records = await AiStore.instance.requests();
      expect(
        records.where((record) => record.usage.totalTokens == 60),
        hasLength(1),
      );
    },
  );

  test(
    'casting output budget and disabled reasoning are received on the socket',
    () async {
      reply = (request, body) => respond(request, '{"a":[[1,1,0.9]]}');
      const speaker = HttpTtsOption(
        'female',
        '柔和女声',
        gender: 'female',
        language: 'zh-CN',
        extra: {
          'age_stage': 'young_adult',
          'profile': {
            'tone': '柔和',
            'headers': {'Authorization': 'private-socket-credential'},
          },
          'role_hints': [
            '旁白',
            {'token': 'private-socket-token'},
          ],
        },
      );
      final result = await features.assignCastVoices(
        bookId: 'loopback',
        chapterId: 'cast',
        request: ReadAloudCastingRequest.build(
          targets: const [
            ReadAloudCastTarget(
              key: (name: '林雨', stage: null),
              gender: 'f',
              samples: ['你好。'],
            ),
          ],
          voices: {'female': castingVoiceLabel(speaker)},
          speakers: const {'female': speaker},
        ),
        confirmedDestination: features.portraitDestination(
          ReaderAiFeature.characters,
        )!,
        canSend: () => true,
        cancellation: token,
      );
      expect(result.values.single.voice, 'female');
      expect(received.single['max_tokens'], 280);
      expect(received.single['reasoning_effort'], 'none');
      final messages = received.single['messages'] as List;
      final sent = (messages.last as Map)['content'] as String;
      final group = (jsonDecode(sent)['v'] as List).single as Map;
      expect(group['age_stage'], 'young_adult');
      expect(group['fields'], ['profile', 'role_hints']);
      expect(group['voices'], [
        [
          1,
          '柔和女声',
          {'tone': '柔和'},
          ['旁白'],
        ],
      ]);
      expect(sent, isNot(contains('private-socket-')));
      expect(sent, isNot(contains('Authorization')));
      expect(sent, isNot(contains('headers')));
    },
  );

  test(
    'a timed out casting catalogue cannot continue probing engines',
    () async {
      const bookId = 'cast-session-slow-catalogue';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      final before = await requestIds();
      final started = Completer<void>();
      final probe = Completer<void>();
      final done = Completer<void>();
      var laterProbes = 0;
      bool Function()? stillValid;

      final pending = session.prepare(
        roles: roles,
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: (valid) async {
          stillValid = valid;
          started.complete();
          await probe.future;
          if (valid()) laterProbes++;
          done.complete();
          return {'female': '中文 女青年'};
        },
      );
      try {
        await started.future;
        expect(stillValid!(), isTrue);
        expect(await pending, isNull);
        expect(stillValid!(), isFalse);
        probe.complete();
        await done.future;
        expect(laterProbes, 0);
        expect(received, isEmpty);
        expect(await requestIds(), before);
        final reopened = await loadRoles(bookId);
        expect(reopened.castingTargets, isNotEmpty);
      } finally {
        if (!probe.isCompleted) probe.complete();
        await pending;
      }
    },
  );

  test(
    'a persisted casting grant sends through the session and saves its binding',
    () async {
      const bookId = 'cast-session-authorized';
      final roles = await createRoles(bookId);
      final before = await requestIds();
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      var catalogues = 0;
      Future<Map<String, String>> catalogue(bool Function() valid) async {
        catalogues++;
        expect(valid(), isTrue);
        return {'female': '中文 女青年'};
      }

      expect(await session.enabled(), isFalse);
      expect(
        await session.prepare(
          roles: roles,
          current: () => true,
          reload: () => loadRoles(bookId),
          catalogue: catalogue,
        ),
        isNull,
      );
      expect(catalogues, 0);
      expect(received, isEmpty);
      expect(await requestIds(), before);

      await session.authorize(session.destination);
      final reopened = ReadAloudCastSession(bookId);
      addTearDown(reopened.cancel);
      expect(await reopened.enabled(), isTrue);
      reply = (request, body) async {
        final snapshot = await AiBudgetService.instance.snapshot(bookId);
        final estimate =
            estimateAiMessagesTokens([
              for (final message in body['messages'] as List)
                {
                  'role': message['role'] as String,
                  'content': message['content'] as String,
                },
            ]) +
            (body['max_tokens'] as int) +
            512;
        expect(snapshot.book.reservedTokenSum, estimate);
        expect(snapshot.book.reservedTokenEstimates.values, [estimate]);
        expect(snapshot.daily.reservedTokenSum, greaterThanOrEqualTo(estimate));
        await respond(request, '{"a":[[1,1,0.9]]}');
      };
      final result = await reopened.prepare(
        roles: await loadRoles(bookId),
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: catalogue,
      );
      expect(result?.voices['林雨'], 'female');
      expect(received, hasLength(1));
      expect(received.single['model'], 'loopback');
      expect(received.single['max_tokens'], 280);
      expect(received.single['reasoning_effort'], 'none');
      expect(catalogues, 2);
      final records = (await AiStore.instance.requests())
          .where((record) => !before.contains(record.requestId))
          .toList();
      expect(records, hasLength(1));
      expect(records.single.usage.totalTokens, 60);
      expect(records.single.errorCode, isNull);
      final persisted = await loadRoles(bookId);
      expect(persisted.voices['林雨'], 'female');
      expect(persisted.castingTargets, isEmpty);
      final settled = await AiBudgetService.instance.snapshot(bookId);
      expect(settled.book.reservedTokenSum, 0);
      expect(settled.book.tokenSum, 60);
    },
  );

  for (final scenario in [
    'disabled',
    'confirmed',
    'same-target-reauthorized',
  ]) {
    final selected = scenario != 'disabled';
    final reauthorize = scenario == 'same-target-reauthorized';
    test(
      'native background export with casting $selected${reauthorize ? ' reauthorized between chapters' : ''} persists recipes through HTTPS',
      () async {
        final bookId =
            'cast-native-export-$selected${reauthorize ? '-reauthorized' : ''}';
        final chapters = [
          await createPlanChapter(bookId, 0),
          await createPlanChapter(bookId, 1),
        ];
        final root = await Directory.systemTemp.createTemp('cast-native-plan-');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const ttsChannel = MethodChannel('fqapp/system_tts');
        const nativeChannel = MethodChannel('fqapp/native_player');
        final previousPlatform = debugDefaultTargetPlatformOverride;
        final nativeCalls = <MethodCall>[];
        final ttsCalls = <MethodCall>[];
        final previousPreferences = await SystemTtsPreferences.load();
        Map<String, dynamic>? nativeState;
        SystemTtsPlayback? playback;
        var reauthorized = false;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        messenger.setMockMethodCallHandler(ttsChannel, (call) async {
          ttsCalls.add(call);
          if (call.method == 'engines') {
            return {'defaultEngine': 'loopback-engine'};
          }
          if (call.method == 'voices') {
            return [
              {
                'name': 'native-female',
                'locale': 'zh-CN',
                'label': '中文女声',
                'network': false,
                'quality': 300,
              },
            ];
          }
          return null;
        });
        messenger.setMockMethodCallHandler(nativeChannel, (call) async {
          nativeCalls.add(call);
          if (call.method == 'nativeNarrationRoot') return root.path;
          if (call.method == 'nativeNarrationSnapshot') {
            return nativeState == null
                ? null
                : Map<String, dynamic>.of(nativeState!);
          }
          if (call.method == 'nativeNarrationStart') {
            final args = call.arguments as Map;
            final manifest =
                jsonDecode(
                      await File(
                        '${args['plan']}/manifest.json',
                      ).readAsString(),
                    )
                    as Map;
            final chapter =
                jsonDecode(
                      await File(
                        '${args['plan']}/${args['chapter']}.json',
                      ).readAsString(),
                    )
                    as Map;
            nativeState = {
              'owner': manifest['owner'],
              'bookId': manifest['bookId'],
              'plan': args['plan'],
              'chapterId': chapter['id'],
              'text': chapter['text'],
              'titleEnd': chapter['titleEnd'],
              'pageRanges': chapter['pageRanges'],
              'chapter': args['chapter'],
              'start': 0,
              'end': 0,
              'wantPlay': args['autoplay'] != false,
              'loading': false,
              'ended': false,
            };
            return true;
          }
          if (call.method == 'nativeNarrationCommand') {
            final args = call.arguments as Map;
            if (args['owner'] != nativeState?['owner']) return false;
            if (args['action'] == 'pause') nativeState!['wantPlay'] = false;
            if (args['action'] == 'play') nativeState!['wantPlay'] = true;
            if (args['action'] == 'stop') nativeState = null;
            return true;
          }
          if (call.method == 'nativeNarrationConfigure') return true;
          return null;
        });
        try {
          await const SystemTtsPreferences(engine: 'loopback-engine').save();
          playback = SystemTtsPlayback(
            SystemTtsBook(
              bookId: bookId,
              title: '本机选音计划',
              startIndex: 0,
              localOnly: true,
              chapters: [
                for (final chapter in chapters)
                  Chapter(itemId: chapter.chapterId, title: '', volumeName: ''),
              ],
              initialContent: ChapterContent.fromPlainText(chapters[0].text),
              textLoader: (chapter) async {
                expect(chapter.itemId, chapters[1].chapterId);
                if (reauthorize && !reauthorized) {
                  expect(received, hasLength(1));
                  final first = await loadPlanChapter(bookId, 0);
                  expect(first.voices['林雨'], isNotNull);
                  // The settings UI may own another session for the same book.
                  // Restoring the identical destination must retire the plan's
                  // earlier one-time confirmation, while keeping the grant on.
                  final other = ReadAloudCastSession(bookId);
                  addTearDown(other.cancel);
                  final destination = other.destination;
                  final revision = other.grantRevision;
                  await other.authorize(null);
                  expect(other.grantRevision, isNot(same(revision)));
                  final revokedRevision = other.grantRevision;
                  await other.authorize(destination);
                  expect(other.grantRevision, isNot(same(revokedRevision)));
                  expect(await other.planDestination(), destination);
                  expect(
                    playback!.castSession.grantRevision,
                    same(other.grantRevision),
                  );
                  reauthorized = true;
                }
                return chapters[1].text;
              },
              historyStore: MemoryReaderStore(),
            ),
            beforePlay: () async {},
            onStop: () {},
          );
          final session = playback.castSession;
          await session.authorize(session.destination);
          expect(await session.planDestination(), isNotNull);
          final before = await requestIds();
          final budgetBefore = await AiBudgetService.instance.snapshot(bookId);
          final names = <String>[];
          reply = (request, body) async {
            final data =
                jsonDecode((body['messages'] as List).last['content'] as String)
                    as Map;
            names.add((data['r'] as List).single['name'] as String);
            expect(body['model'], 'loopback');
            expect(body['reasoning_effort'], 'none');
            await respond(request, '{"a":[[1,1,0.9]]}');
          };

          await playback.prepareNativeBackground(
            autoplay: false,
            castDestination: selected ? await session.planDestination() : null,
          );

          expect(playback.nativeBackground, isTrue);
          expect(playback.wantPlay, isFalse);
          expect(playback.error, isNull);
          final start = nativeCalls
              .where((call) => call.method == 'nativeNarrationStart')
              .single;
          final args = start.arguments as Map;
          expect(args['autoplay'], isFalse);
          final path = args['plan'] as String;
          final manifestText = await File('$path/manifest.json').readAsString();
          final manifest = jsonDecode(manifestText) as Map;
          expect(manifest['bookId'], bookId);
          expect(manifest['count'], 2);
          expect(manifest['httpSources'], isEmpty);
          final encodedBinding = const SystemTtsVoiceBinding(
            engine: 'loopback-engine',
            voice: 'native-female',
          ).encode();
          final planContents = [manifestText];
          for (var number = 0; number < chapters.length; number++) {
            final castHere = selected && (!reauthorize || number == 0);
            final content = await File('$path/$number.json').readAsString();
            planContents.add(content);
            final chapter = jsonDecode(content) as Map;
            expect(chapter['id'], chapters[number].chapterId);
            expect(chapter['text'], chapters[number].text);
            final recipes = [
              for (final clip in chapter['clips'] as List)
                clip['recipe'] as Map,
            ];
            expect(recipes, isNotEmpty);
            expect(
              recipes.every((recipe) => recipe['kind'] == 'system'),
              isTrue,
            );
            Map recipeContaining(String text) => recipes
                .where((recipe) => (recipe['text'] as String).contains(text))
                .single;
            expect(recipeContaining('请先入座')['voice'], 'manual');
            expect(recipeContaining('大家好')['voice'], 'saved');
            final assigned = recipeContaining('你好');
            expect(assigned['engine'], 'loopback-engine');
            expect(assigned['voice'], castHere ? 'native-female' : null);
            final persisted = await loadPlanChapter(bookId, number);
            expect(persisted.voices['手动人物'], 'manual');
            expect(persisted.automatic('手动人物'), isFalse);
            expect(persisted.voices['已存人物'], 'saved');
            expect(persisted.automatic('已存人物'), isTrue);
            final name = number == 0 ? '林雨' : '苏雨';
            expect(persisted.voices[name], castHere ? encodedBinding : null);
            expect(persisted.automatic(name), castHere);
          }
          // The socket uses AI credentials. The standalone service receives
          // only resolved TTS recipes, without AI grants or provider secrets.
          for (final content in planContents) {
            for (final privateValue in [
              'test-loopback-only',
              'loopback-key',
              'https://127.0.0.1:${server.port}',
              'castDestination',
              'confirmedPlanDestination',
              'local_cast_consent_v1',
              'credentialRef',
              'providerId',
              'baseUrl',
              'modelId',
              'Authorization',
            ]) {
              expect(content, isNot(contains(privateValue)));
            }
          }
          final requests = selected ? (reauthorize ? 1 : 2) : 0;
          expect(reauthorized, reauthorize);
          expect(
            names,
            selected ? (reauthorize ? ['林雨'] : ['林雨', '苏雨']) : isEmpty,
          );
          expect(received, hasLength(requests));
          expect(catalogue, isEmpty);
          expect(
            ttsCalls.where((call) => call.method == 'voices'),
            hasLength(requests * 2),
          );
          expect(
            ttsCalls.where(
              (call) =>
                  call.method == 'speak' || call.method == 'synthesizeFile',
            ),
            isEmpty,
          );
          final records = (await AiStore.instance.requests())
              .where((record) => !before.contains(record.requestId))
              .toList();
          expect(records, hasLength(requests));
          expect(
            records.every(
              (record) =>
                  record.usage.totalTokens == 60 && record.errorCode == null,
            ),
            isTrue,
          );
          final budgetAfter = await AiBudgetService.instance.snapshot(bookId);
          if (selected) {
            expect(budgetAfter.book.requestCount, requests);
            expect(budgetAfter.book.tokenSum, requests * 60);
            expect(budgetAfter.book.reservedRequestCount, 0);
            expect(budgetAfter.book.reservedTokenSum, 0);
          } else {
            expect(
              budgetUsage(budgetAfter.book),
              budgetUsage(budgetBefore.book),
            );
            expect(
              budgetUsage(budgetAfter.daily),
              budgetUsage(budgetBefore.daily),
            );
          }
        } finally {
          try {
            await playback?.close();
          } finally {
            messenger.setMockMethodCallHandler(ttsChannel, null);
            messenger.setMockMethodCallHandler(nativeChannel, null);
            debugDefaultTargetPlatformOverride = previousPlatform;
            await previousPreferences.save();
            await root.delete(recursive: true);
          }
        }
      },
    );
  }

  Future<String> finishLiveRequest(
    _NativeStoryboardPlan fixture,
    int index,
    int ticket,
  ) async {
    final state = fixture._nativeState!;
    state.addAll({'boardChapter': index, 'boardToken': ticket});
    for (var i = 0; i < 180 && state['boardToken'] != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(state['boardToken'], isNull);
    return fixture.nativeCalls
            .lastWhere(
              (call) =>
                  call.method == 'nativeNarrationCommand' &&
                  call.arguments['clip'] == ticket,
            )
            .arguments['action']
        as String;
  }

  for (final accept in [true, false]) {
    test(
      'live long chapter confirms during export and sends only at playback $accept',
      () async {
        final bookId = 'live-long-$accept';
        await createRoles(bookId);
        await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
        );
        final text = [
          for (var i = 0; i < 80; i++) '林雨说：“第$i次${'台词' * 30}。”',
        ].join('\n');
        final fixture = await _NativeStoryboardPlan.create(bookId, [text]);
        addTearDown(fixture.close);
        final playback = fixture.playback;
        var windows = 0;
        final prepare = playback.prepareNativeBackground(
          autoplay: false,
          storyboardOnDemand: true,
          storyboardDestination: await playback.planStoryboardDestination(),
          confirmStoryboardWindows: (title, count, max) async {
            expect(received, isEmpty);
            expect(title, '第 1 章');
            expect(count, greaterThan(1));
            expect(max, 2 * count);
            expect(windows, 0);
            windows = count;
            return accept;
          },
        );
        if (!accept) {
          await expectLater(prepare, throwsA(isA<AiNetworkException>()));
          expect(windows, greaterThan(1));
          expect(received, isEmpty);
          expect(playback.nativeBackground, isFalse);
          return;
        }
        await prepare;
        expect(windows, greaterThan(1));
        expect(received, isEmpty);
        await playback.resume();
        expect(await finishLiveRequest(fixture, 0, 1), 'boardReady');
        expect(received, hasLength(windows));
        expect(
          fixture.nativeCalls.where(
            (e) =>
                e.method == 'nativeNarrationCommand' &&
                e.arguments['action'] == 'boardProgress',
          ),
          hasLength(windows),
        );
        expect(await StoryboardCache.chapters(bookId), hasLength(1));
        _expectNativePlanHasNoAiCredentials(
          (await fixture.plan()).contents,
          server.port,
        );
      },
    );
  }

  for (final script in [false, true]) {
    test(
      'live casting registers a newly selected source only when used $script',
      () async {
        final bookId = 'live-new-source-$script';
        final store = LegadoHttpTtsStore.instance;
        await store.load();
        final rule = LegadoHttpTtsRule(
          id: 'live-provider',
          name: '角色音源',
          urlRule: script
              ? 'https://speech.example.org/'
              : 'https://speech.example.org/say?text={{speakTextEncoded}}',
          script: script ? "function synthesize(){return '/speak'}" : '',
          scriptAllowed: script,
          speakers: const [HttpTtsOption('v1', '备用女声')],
        );
        await store.saveRule(rule);
        addTearDown(() => store.delete(rule.id));
        await createRoles(bookId);
        await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
        final fixture = await _NativeStoryboardPlan.create(bookId, ['“一场夜雨。”']);
        addTearDown(fixture.close);
        final playback = fixture.playback;
        final session = playback.castSession;
        await session.authorize(session.destination);
        reply = (request, body) async {
          final data =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          if (data['v'] == null) return respond(request, compactReply(body));
          final rows = (data['v'] as List).expand((g) => g['voices'] as List);
          final selected = rows.singleWhere((v) => v[1] == '备用女声');
          await respond(request, '{"a":[[1,${selected[0]},0.95]]}');
        };
        await playback.prepareNativeBackground(
          autoplay: false,
          storyboardOnDemand: true,
          castDestination: await session.planDestination(),
          storyboardDestination: await playback.planStoryboardDestination(),
        );
        expect(received, isEmpty);
        expect(
          jsonDecode((await fixture.plan()).contents.first)['httpSourceIds'],
          isEmpty,
        );
        await playback.resume();
        expect(await finishLiveRequest(fixture, 0, 1), 'boardReady');
        expect(received, hasLength(2));
        final plan = await fixture.plan();
        final metadata = jsonDecode(plan.contents.first);
        expect(metadata['httpSourceIds'], [rule.id]);
        expect(metadata['httpSources'][rule.id], rule.toJson());
        expect(metadata['scriptSettings'].containsKey(rule.id), script);
        expect(
          jsonEncode(plan.chapters.first['clips']),
          contains(script ? 'scriptSource' : 'speech.example.org'),
        );
        expect(plan.contents.join(), isNot(contains('_localScriptConsent')));
        _expectNativePlanHasNoAiCredentials(plan.contents, server.port);
      },
    );
  }

  test(
    'a resumed chapter can introduce a script with actor instructions within the original request limit',
    () async {
      const bookId = 'resume-performer';
      final store = LegadoHttpTtsStore.instance;
      await store.load();
      const id = 'actor-script';
      final rule = LegadoHttpTtsRule(
        id: id,
        name: '角色表演',
        urlRule: 'https://speech.example.org/',
        script: "function synthesize(){return '/speak'}",
        scriptAllowed: true,
      );
      await store.saveRule(rule);
      addTearDown(() => store.delete(id));
      final roles = await createRoles(bookId);
      roles.bindVoice('林雨', const HttpTtsVoiceBinding(id).encode());
      await roles.save();
      await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
      final fixture = await _NativeStoryboardPlan.create(bookId, ['“首章验证。”']);
      addTearDown(fixture.close);
      final playback = fixture.playback;
      await playback.prepareNativeBackground(
        autoplay: false,
        storyboardOnDemand: true,
        storyboardDestination: await playback.planStoryboardDestination(),
      );
      expect((await fixture.plan()).contents.join(), isNot(contains(id)));
      final started = Completer<void>(), release = Completer<void>();
      Future<void>? responding;
      reply = (request, _) =>
          responding = partialReply(request, started, release.future);
      final state = fixture._nativeState!;
      await playback.resume();
      state.addAll({'boardChapter': 0, 'boardToken': 1});
      try {
        await started.future.timeout(const Duration(seconds: 8));
        await playback.pause();
        state.remove('boardToken');
        state.remove('boardChapter');
      } finally {
        release.complete();
        await responding;
      }
      reply = (request, body) => respond(
        request,
        '${compactReply(body).replaceAll('|R1', '|R1|平静地说')}\nS [["P1","正文"]]',
      );
      await playback.resume();
      expect(await finishLiveRequest(fixture, 0, 2), 'boardReady');
      expect(received, hasLength(2));
      final plan = await fixture.plan();
      final manifest = jsonDecode(plan.contents.first);
      expect(manifest['httpSourceIds'], [id]);
      expect(manifest['scriptSettings'][id], isNotNull);
      final clips = plan.chapters.single['clips'] as List;
      final recipe = clips.single['recipe'];
      expect(recipe['scriptSource'], id);
      expect(recipe['expression']['performanceInstruction'], '平静地说');
      _expectNativePlanHasNoAiCredentials(plan.contents, server.port);
    },
  );

  for (final mode in [
    'opted-in',
    'double-play',
    'late-start',
    'default',
    'revoked',
    'changed-route',
    'old-counter',
  ]) {
    test('cold storyboard resume after process loss: $mode', () async {
      final bookId = 'cold-boards-$mode';
      await createRoles(bookId);
      await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
      final fixture = await _NativeStoryboardPlan.create(bookId, [
        '“第一句。”',
        '“第二句。”',
      ]);
      addTearDown(fixture.close);
      final first = fixture.playback;
      await first.prepareNativeBackground(
        autoplay: false,
        storyboardOnDemand: true,
        resumeStoryboard: mode != 'default',
        storyboardDestination: await first.planStoryboardDestination(),
      );
      expect(received, isEmpty);
      final state = fixture._nativeState!;
      final path = state['plan'] as String;
      final plan = await fixture.plan();
      _expectNativePlanHasNoAiCredentials(plan.contents, server.port);
      expect(
        plan.contents.join(),
        isNot(contains('fqapp_narration_resume_v1')),
      );
      if (mode == 'old-counter') {
        for (var i = 1; i <= 2; ++i) {
          final started = Completer<void>(), release = Completer<void>();
          Future<void>? responding;
          reply = (request, _) =>
              responding = partialReply(request, started, release.future);
          await first.resume();
          state.addAll({'boardChapter': 0, 'boardToken': i});
          try {
            await started.future.timeout(const Duration(seconds: 8));
            await first.pause();
            state.remove('boardToken');
            state.remove('boardChapter');
          } finally {
            release.complete();
            await responding;
          }
        }
        expect(received, hasLength(2));
      }
      // Snapshot the mock device store at process loss. Explicit close is
      // only fixture cleanup and must itself remove the local grant.
      const key = 'fqapp_narration_resume_v1';
      final grant = secureKeys[key];
      expect(grant != null, mode != 'default');
      if (grant != null) {
        expect(grant, isNot(contains('第一句')));
        expect(grant, isNot(contains(bookId)));
        expect(grant, isNot(contains('loopback')));
      }
      await first.close();
      for (var i = 0; i < 40 && secureKeys.containsKey(key); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(secureKeys, isNot(contains(key)));
      if (grant != null) secureKeys[key] = grant;
      if (mode == 'revoked') {
        await settings.setBookOverride(bookId, 'enabled', false);
      }
      if (mode == 'changed-route') {
        await features.saveRoute(
          ReaderAiFeature.characters,
          const ReaderAiFeatureRoute(
            providerId: 'local',
            modelId: 'loopback',
            contextWindow: 4096,
            outputTokenLimit: 1024,
          ),
        );
      }
      await File(
        '$path/position.json',
      ).writeAsString(jsonEncode({'chapter': 0, 'clip': 0, 'positionMs': 127}));
      final restored = SystemTtsPlayback(
        first.book,
        beforePlay: () async {},
        onStop: () {},
        restoreCheckpoint: {'nativePlan': path},
      );
      fixture._playback = restored;
      restored.start(paused: true);
      for (
        var i = 0;
        i < 150 && (!restored.nativeBackground || restored.spokenText.isEmpty);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      expect(restored.nativeBackground, isTrue, reason: restored.error);
      expect(restored.wantPlay, isFalse);
      expect(received, hasLength(mode == 'old-counter' ? 2 : 0));
      reply = (request, body) => respond(request, compactReply(body));
      if (mode == 'double-play') {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('fqapp/ai_request');
        final entered = Completer<void>(), release = Completer<void>();
        var leases = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'acquire') return null;
          leases++;
          if (!entered.isCompleted) entered.complete();
          await release.future;
          return 'local-lease';
        });
        final firstTap = restored.resume();
        try {
          await entered.future.timeout(const Duration(seconds: 5));
          final secondTap = restored.resume();
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(
            fixture.nativeCalls.where(
              (c) => c.method == 'nativeNarrationStart',
            ),
            hasLength(1),
          );
          release.complete();
          await Future.wait([firstTap, secondTap]);
          expect(leases, 1);
          expect(
            fixture.nativeCalls.where(
              (c) => c.method == 'nativeNarrationStart',
            ),
            hasLength(2),
          );
        } finally {
          if (!release.isCompleted) release.complete();
          messenger.setMockMethodCallHandler(
            channel,
            (call) async => call.method == 'acquire' ? 'local-lease' : null,
          );
        }
      } else if (mode == 'late-start') {
        final entered = Completer<void>(), release = Completer<void>();
        fixture.afterStart = () async {
          fixture.afterStart = null;
          entered.complete();
          await release.future;
        };
        final old = restored.resume();
        try {
          await entered.future.timeout(const Duration(seconds: 5));
          await restored.pause();
          await restored.resume();
        } finally {
          release.complete();
          await old;
        }
        expect(fixture._nativeState?['wantPlay'], true);
      } else {
        await restored.resume();
      }
      final start =
          fixture.nativeCalls
                  .lastWhere((c) => c.method == 'nativeNarrationStart')
                  .arguments
              as Map;
      expect(start['positionMs'], 127);
      final eligible = const {
        'opted-in',
        'double-play',
        'late-start',
        'old-counter',
      }.contains(mode);
      expect(
        start['options']['boardSession'],
        eligible ? state['owner'] : isNull,
      );
      if (eligible) {
        expect(
          await finishLiveRequest(fixture, 0, 1),
          mode == 'old-counter' ? 'boardLimit' : 'boardReady',
        );
        expect(received, hasLength(mode == 'old-counter' ? 2 : 1));
        expect(
          await StoryboardCache.chapters(bookId),
          hasLength(mode == 'old-counter' ? 0 : 1),
        );
      } else {
        expect(received, isEmpty);
      }
    });
  }

  for (final attempts in [1, 2]) {
    test(
      'paused live storyboard retries within its confirmation after $attempts interrupted sends',
      () async {
        final bookId = 'paused-live-board-$attempts';
        await createRoles(bookId);
        await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
        final fixture = await _NativeStoryboardPlan.create(bookId, ['“第一句。”']);
        addTearDown(fixture.close);
        final playback = fixture.playback;
        await playback.prepareNativeBackground(
          autoplay: false,
          storyboardOnDemand: true,
          storyboardDestination: await playback.planStoryboardDestination(),
        );
        final state = fixture._nativeState!;
        for (var n = 1; n <= attempts; n++) {
          final started = Completer<void>(), release = Completer<void>();
          Future<void>? responding;
          reply = (request, _) =>
              responding = partialReply(request, started, release.future);
          await playback.resume();
          state.addAll({'boardChapter': 0, 'boardToken': n});
          try {
            await started.future.timeout(const Duration(seconds: 8));
            await playback.pause();
            state.remove('boardToken');
            state.remove('boardChapter');
          } finally {
            release.complete();
            await responding;
          }
          expect(received, hasLength(n));
          expect(
            (await fixture.plan()).chapters.single['needsStoryboard'],
            true,
          );
        }
        reply = (request, body) => respond(request, compactReply(body));
        await playback.resume();
        expect(
          await finishLiveRequest(fixture, 0, attempts + 1),
          attempts == 1 ? 'boardReady' : 'boardLimit',
        );
        expect(received, hasLength(2));
        expect(
          await StoryboardCache.chapters(bookId),
          hasLength(attempts == 1 ? 1 : 0),
        );
      },
    );
  }

  for (final revoke in [false, true]) {
    test(
      'live boards defer until play, limit lookahead and guard revocation $revoke',
      () async {
        final bookId = 'live-boards-$revoke';
        final texts = ['林雨说：“首章。”', '“接着说。”', '“第三章。”'];
        final roles = await createRoles(bookId);
        roles.bindVoice('林雨', 'live-voice');
        await roles.save();
        await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
        final fixture = await _NativeStoryboardPlan.create(bookId, texts);
        addTearDown(fixture.close);
        final playback = fixture.playback;
        reply = (request, body) async => respond(request, compactReply(body));
        final destination = await playback.planStoryboardDestination();
        expect(destination, isNotNull);
        await playback.prepareNativeBackground(
          autoplay: false,
          storyboardDestination: destination,
          storyboardOnDemand: true,
        );
        final plan = await fixture.plan();
        _expectNativePlanHasNoAiCredentials(plan.contents, server.port);
        expect(
          plan.chapters.every((chapter) => chapter['needsStoryboard'] == true),
          isTrue,
        );
        expect(received, isEmpty);
        final state = fixture._nativeState!;
        final options = fixture.nativeCalls
            .singleWhere((c) => c.method == 'nativeNarrationStart')
            .arguments['options'];
        expect(options['boardSession'], state['owner']);
        expect(plan.contents.join(), isNot(contains('boardSession')));
        Future<void> request(int index, int token, String action) async {
          state.addAll({'boardChapter': index, 'boardToken': token});
          for (var n = 0; n < 120 && state['boardToken'] != null; n++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          expect(state['boardToken'], isNull);
          final done = fixture.nativeCalls.lastWhere(
            (c) => c.method == 'nativeNarrationCommand',
          );
          expect(done.arguments['action'], action);
          expect(done.arguments['chapter'], index);
        }

        await playback.resume();
        await request(0, 1, 'boardReady');
        expect(received, hasLength(1));
        final first = await fixture.plan();
        expect(first.chapters.first['needsStoryboard'], isNull);
        expect(
          jsonEncode(first.chapters.first['clips']),
          contains('live-voice'),
        );
        if (revoke) {
          await settings.setBookOverride(bookId, 'enabled', false);
          await settings.setBookOverride(bookId, 'enabled', true);
        }
        if (revoke) {
          for (var n = 0; n < 60 && state['boardComplete'] != true; n++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          expect(state['boardComplete'], isTrue);
          expect(
            fixture.nativeCalls.where(
              (call) =>
                  call.method == 'nativeNarrationCommand' &&
                  call.arguments['action'] == 'boardStop',
            ),
            hasLength(1),
          );
        } else {
          await request(1, 2, 'boardReady');
        }
        expect(received, hasLength(revoke ? 1 : 2));
        if (!revoke) {
          final prompt =
              jsonDecode(
                    (received.last['messages'] as List).last['content']
                        as String,
                  )
                  as Map;
          expect(prompt['前章末尾（仅供衔接）'], contains('首章'));
        }
        state.addAll({'boardChapter': 2, 'boardToken': 3});
        await Future<void>.delayed(const Duration(milliseconds: 650));
        expect(received, hasLength(revoke ? 1 : 2));
        expect((await fixture.plan()).chapters.last['needsStoryboard'], isTrue);
        expect(
          await StoryboardCache.chapters(bookId),
          hasLength(revoke ? 1 : 2),
        );
      },
    );
  }

  for (final confirmed in [false, true]) {
    test(
      'native background storyboard confirmation $confirmed fills only the missing chapter over HTTPS',
      () async {
        final bookId = 'storyboard-native-export-$confirmed';
        const texts = [
          '已存人物说：“旧章对白。”\n手改人物说：“旧章手改。”',
          '新人物说：“缺失章第一句。”\n手改人物说：“缺失章手改。”',
        ];
        await settings.setBookOverride(bookId, 'enabled', true);
        await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
        final first = NarrationRoles(
          bookId,
          'storyboard-plan-0',
          texts[0],
          'loopback-engine',
          position: (chapter: 0, base: 0),
        );
        await first.load();
        first.enabled = true;
        final existing = first.generationSource.decodeResult(
          'R [["R1","已存人物"]]\nA\nD1|R1\nD2|R1',
          performanceFields: const {},
        );
        await first.storyboardCache.save(
          existing.source ?? first.generationSource,
          existing.parts,
        );
        await first.reloadStoryboard();
        first.manual[1] = '手工修正';
        first.bindVoice('已存人物', 'saved-story-voice');
        first.bindVoice('手工修正', 'manual-correction-voice');
        first.bindVoice('生成角色', 'generated-story-voice');
        await first.save();
        final second = NarrationRoles(
          bookId,
          'storyboard-plan-1',
          texts[1],
          'loopback-engine',
          position: (chapter: 1, base: 0),
        );
        await second.load();
        second.manual[1] = '手工修正';
        await second.save();
        final prefs = await SharedPreferences.getInstance();
        final oldCache = (await StoryboardCache.chapters(bookId)).single;
        final oldBytes = prefs.getString(oldCache.cacheId);
        final fixture = await _NativeStoryboardPlan.create(bookId, texts);
        addTearDown(fixture.close);
        final playback = fixture.playback;
        expect(await playback.castSession.planDestination(), isNull);
        final destination = await playback.planStoryboardDestination();
        expect(
          destination,
          features.portraitDestination(ReaderAiFeature.characters),
        );
        expect(destination, isNotNull);
        final before = await requestIds();
        reply = (request, body) async {
          expect(
            request.headers.value('authorization'),
            'Bearer test-loopback-only',
          );
          final data =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          expect(data['紧凑分镜正文'], contains('缺失章第一句'));
          expect(data['紧凑分镜正文'], isNot(contains('旧章对白')));
          expect(data.containsKey('r'), isFalse);
          await respond(request, compactReply(body).replaceAll('林雨', '生成角色'));
        };

        await playback.prepareNativeBackground(
          autoplay: false,
          storyboardDestination: confirmed ? destination : null,
        );

        expect(playback.nativeBackground, isTrue);
        expect(playback.wantPlay, isFalse);
        expect(received, hasLength(confirmed ? 1 : 0));
        expect(catalogue, isEmpty);
        final caches = await StoryboardCache.chapters(bookId);
        expect(caches, hasLength(confirmed ? 2 : 1));
        expect(prefs.getString(oldCache.cacheId), oldBytes);
        final restored = NarrationRoles(
          bookId,
          second.chapterId,
          texts[1],
          'loopback-engine',
          position: (chapter: 1, base: 0),
        );
        await restored.load();
        expect(restored.manual[1], '手工修正');
        expect(restored.speaker(1), '手工修正');
        expect(restored.storyboard != null, confirmed);
        if (confirmed) {
          expect(restored.storyboard!.values.first.speaker, '生成角色');
        }
        final plan = await fixture.plan();
        final recipes = [
          for (final chapter in plan.chapters)
            [
              for (final clip in chapter['clips'] as List)
                clip['recipe'] as Map,
            ],
        ];
        Map recipe(int chapter, String text) => recipes[chapter]
            .where((value) => (value['text'] as String).contains(text))
            .single;
        expect(recipe(0, '旧章对白')['voice'], 'saved-story-voice');
        expect(recipe(0, '旧章手改')['voice'], 'manual-correction-voice');
        expect(recipe(1, '缺失章手改')['voice'], 'manual-correction-voice');
        expect(
          recipe(1, '缺失章第一句')['voice'],
          confirmed ? 'generated-story-voice' : null,
        );
        _expectNativePlanHasNoAiCredentials(plan.contents, server.port);
        expect(
          fixture.ttsCalls.where(
            (call) => call.method == 'speak' || call.method == 'synthesizeFile',
          ),
          isEmpty,
        );
        final records = (await AiStore.instance.requests())
            .where((record) => !before.contains(record.requestId))
            .toList();
        expect(records, hasLength(confirmed ? 1 : 0));
        expect(
          records.every(
            (record) =>
                record.errorCode == null && record.usage.totalTokens == 60,
          ),
          isTrue,
        );
      },
    );
  }

  for (final approveWindows in [false, true]) {
    test(
      'native background storyboard long chapter windows require explicit approval $approveWindows',
      () async {
        final bookId = 'storyboard-native-windows-$approveWindows';
        final texts = [
          '林雨说：“首章新分镜应当保存。”',
          [for (var i = 0; i < 80; i++) '林雨说：“第$i次${'台词' * 30}。”'].join('\n'),
        ];
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
        );
        await settings.setBookOverride(bookId, 'enabled', true);
        await settings.setBookOverride(bookId, 'bookTokenLimit', 1000000);
        final roles = NarrationRoles(
          bookId,
          'storyboard-plan-0',
          texts[0],
          'loopback-engine',
        );
        await roles.load();
        roles.enabled = true;
        await roles.save();
        final fixture = await _NativeStoryboardPlan.create(bookId, texts);
        addTearDown(fixture.close);
        final destination = await fixture.playback.planStoryboardDestination();
        expect(destination, isNotNull);
        expect(await fixture.playback.castSession.planDestination(), isNull);
        var confirmations = 0, windows = 0;
        reply = (request, body) async {
          expect(
            request.headers.value('authorization'),
            'Bearer test-loopback-only',
          );
          await respond(request, compactReply(body));
        };
        final preparation = fixture.playback.prepareNativeBackground(
          autoplay: false,
          storyboardDestination: destination,
          confirmStoryboardWindows: (title, requests, maximumRequests) async {
            confirmations++;
            expect(title, '');
            expect(requests, greaterThan(1));
            expect(maximumRequests, greaterThanOrEqualTo(requests));
            expect(received, hasLength(1));
            expect(await StoryboardCache.chapters(bookId), hasLength(1));
            windows = requests;
            return approveWindows;
          },
        );
        if (approveWindows) {
          await preparation;
          expect(fixture.playback.nativeBackground, isTrue);
          expect(received, hasLength(1 + windows));
          final plan = await fixture.plan();
          _expectNativePlanHasNoAiCredentials(plan.contents, server.port);
        } else {
          await expectLater(
            preparation,
            throwsA(
              isA<AiNetworkException>().having(
                (error) => error.code,
                'code',
                'WINDOW_CONSENT_REQUIRED',
              ),
            ),
          );
          expect(fixture.playback.nativeBackground, isFalse);
          expect(received, hasLength(1));
          expect(
            fixture.nativeCalls.where(
              (call) => call.method == 'nativeNarrationStart',
            ),
            isEmpty,
          );
          final committed = await fixture.root
              .list(recursive: true)
              .where(
                (entry) =>
                    entry is File && entry.path.endsWith('manifest.json'),
              )
              .toList();
          expect(committed, isEmpty);
        }
        expect(confirmations, 1);
        final caches = await StoryboardCache.chapters(bookId);
        expect(caches, hasLength(approveWindows ? 2 : 1));
        expect(caches.first.chapterId, 'storyboard-plan-0');
        expect(caches.first.parts.values.first.speaker, '林雨');
        final budget = await AiBudgetService.instance.snapshot(bookId);
        expect(budget.book.reservedRequestCount, 0);
        expect(budget.book.reservedTokenSum, 0);
      },
    );
  }

  test(
    'one confirmed plan destination casts two chapters over HTTPS and preserves bindings',
    () async {
      const bookId = 'cast-plan-two-chapters';
      await createPlanChapter(bookId, 0);
      await createPlanChapter(bookId, 1);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      final before = await requestIds();
      expect(await session.planDestination(), isNull);
      expect(received, isEmpty);
      expect(await requestIds(), before);
      await session.authorize(session.destination);
      final confirmed = await session.planDestination();
      expect(confirmed, session.destination);
      expect(confirmed, isNotNull);
      var catalogues = 0;
      final names = <String>[];
      reply = (request, body) async {
        final data =
            jsonDecode((body['messages'] as List).last['content'] as String)
                as Map;
        final target = (data['r'] as List).single as Map;
        names.add(target['name'] as String);
        expect(data['o'], containsAll([1, 2]));
        expect(body['model'], confirmed!.modelId);
        expect(body['max_tokens'], 280);
        expect(body['reasoning_effort'], 'none');
        final snapshot = await AiBudgetService.instance.snapshot(bookId);
        expect(snapshot.book.reservedTokenSum, greaterThan(0));
        expect(snapshot.book.reservedRequestCount, 1);
        final voice = target['name'] == '林雨' ? 3 : 4;
        await respond(request, '{"a":[[1,$voice,0.9]]}');
      };
      for (var chapter = 0; chapter < 2; chapter++) {
        final chapterSession = ReadAloudCastSession(bookId);
        addTearDown(chapterSession.cancel);
        expect(await chapterSession.planDestination(), confirmed);
        final result = await chapterSession.prepare(
          roles: await loadPlanChapter(bookId, chapter),
          confirmedPlanDestination: confirmed,
          current: () => true,
          reload: () => loadPlanChapter(bookId, chapter),
          catalogue: (valid) async {
            catalogues++;
            expect(valid(), isTrue);
            return planVoices;
          },
        );
        final name = chapter == 0 ? '林雨' : '苏雨';
        expect(
          result?.voices[name],
          chapter == 0 ? 'auto-first' : 'auto-second',
        );
        final persisted = await loadPlanChapter(bookId, chapter);
        expect(persisted.voices['手动人物'], 'manual');
        expect(persisted.automatic('手动人物'), isFalse);
        expect(persisted.voices['已存人物'], 'saved');
        expect(persisted.automatic('已存人物'), isTrue);
        expect(
          persisted.voices[name],
          chapter == 0 ? 'auto-first' : 'auto-second',
        );
        expect(persisted.castingTargets, isEmpty);
      }
      expect(names, ['林雨', '苏雨']);
      expect(received, hasLength(2));
      expect(catalogues, 4);
      final records = (await AiStore.instance.requests())
          .where((record) => !before.contains(record.requestId))
          .toList();
      expect(records, hasLength(2));
      expect(
        records.every(
          (record) =>
              record.usage.totalTokens == 60 && record.errorCode == null,
        ),
        isTrue,
      );
      final settled = await AiBudgetService.instance.snapshot(bookId);
      expect(settled.book.requestCount, 2);
      expect(settled.book.tokenSum, 120);
      expect(settled.book.reservedRequestCount, 0);
      expect(settled.book.reservedTokenSum, 0);
    },
  );

  for (final gate in ['revoked', 'model-changed', 'model-reauthorized']) {
    test(
      'a confirmed plan stops before its next chapter after $gate',
      () async {
        final bookId = 'cast-plan-gate-$gate';
        await createPlanChapter(bookId, 0);
        await createPlanChapter(bookId, 1);
        final session = ReadAloudCastSession(bookId);
        addTearDown(session.cancel);
        await session.authorize(session.destination);
        final confirmed = await session.planDestination();
        expect(confirmed, isNotNull);
        var catalogues = 0;
        Future<Map<String, String>> catalogue(bool Function() valid) async {
          catalogues++;
          expect(valid(), isTrue);
          return planVoices;
        }

        reply = (request, body) async {
          final data =
              jsonDecode((body['messages'] as List).last['content'] as String)
                  as Map;
          expect((data['r'] as List).single['name'], '林雨');
          await respond(request, '{"a":[[1,3,0.9]]}');
        };
        final first = await session.prepare(
          roles: await loadPlanChapter(bookId, 0),
          confirmedPlanDestination: confirmed,
          current: () => true,
          reload: () => loadPlanChapter(bookId, 0),
          catalogue: catalogue,
        );
        expect(first?.voices['林雨'], 'auto-first');
        expect(received, hasLength(1));
        expect(catalogues, 2);
        final requestsBefore = await requestIds();
        final budgetBefore = await AiBudgetService.instance.snapshot(bookId);
        if (gate == 'revoked') {
          await session.authorize(null);
        } else {
          await features.saveRoute(
            ReaderAiFeature.characters,
            route.copyWith(modelId: 'changed-after-plan-confirmation'),
          );
          if (gate == 'model-reauthorized') {
            await session.authorize(session.destination);
          }
        }
        final currentDestination = await session.planDestination();
        if (gate == 'model-reauthorized') {
          expect(currentDestination, session.destination);
          expect(currentDestination, isNot(confirmed));
        } else {
          expect(currentDestination, isNull);
        }
        final next = await session.prepare(
          roles: await loadPlanChapter(bookId, 1),
          confirmedPlanDestination: confirmed,
          current: () => true,
          reload: () => loadPlanChapter(bookId, 1),
          catalogue: catalogue,
        );
        expect(next, isNull);
        expect(received, hasLength(1));
        expect(catalogues, 2);
        expect(await requestIds(), requestsBefore);
        final budgetAfter = await AiBudgetService.instance.snapshot(bookId);
        expect(budgetUsage(budgetAfter.book), budgetUsage(budgetBefore.book));
        expect(budgetUsage(budgetAfter.daily), budgetUsage(budgetBefore.daily));
        final saved = await loadPlanChapter(bookId, 1);
        expect(saved.voices['手动人物'], 'manual');
        expect(saved.voices['已存人物'], 'saved');
        expect(saved.voices['林雨'], 'auto-first');
        expect(saved.voices.containsKey('苏雨'), isFalse);
        expect(saved.castingTargets.single.key.name, '苏雨');
      },
    );
  }

  for (final gate in [
    'revoked',
    'book-disabled',
    'device-disabled',
    'consent-revoked',
    'model-changed',
    'revoked-during-catalogue',
    'same-target-reauthorized-during-catalogue',
    'model-changed-during-catalogue',
  ]) {
    test('a session rejects $gate without HTTP or ledger usage', () async {
      final bookId = 'cast-session-$gate';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      expect(await session.enabled(), isTrue);
      final before = await requestIds();
      var catalogues = 0;
      if (gate == 'revoked') await session.authorize(null);
      if (gate == 'book-disabled') {
        await settings.setBookOverride(bookId, 'enabled', false);
      }
      if (gate == 'device-disabled') {
        await settings.saveDevice(
          const AiDeviceSettings(cloudConsent: true, deviceDisabled: true),
        );
      }
      if (gate == 'consent-revoked') {
        await settings.saveDevice(const AiDeviceSettings(cloudConsent: false));
      }
      if (gate == 'model-changed') {
        await features.saveRoute(
          ReaderAiFeature.characters,
          route.copyWith(modelId: 'changed-after-authorization'),
        );
      }
      final result = await session.prepare(
        roles: roles,
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: (valid) async {
          catalogues++;
          expect(valid(), isTrue);
          if (gate == 'revoked-during-catalogue') {
            await session.authorize(null);
          }
          if (gate == 'same-target-reauthorized-during-catalogue') {
            final other = ReadAloudCastSession(bookId);
            addTearDown(other.cancel);
            final destination = other.destination;
            await other.authorize(null);
            await other.authorize(destination);
            expect(valid(), isFalse);
          }
          if (gate == 'model-changed-during-catalogue') {
            await features.saveRoute(
              ReaderAiFeature.characters,
              route.copyWith(modelId: 'changed-during-catalogue'),
            );
          }
          return {'female': '中文 女青年'};
        },
      );
      expect(result, isNull);
      expect(catalogues, gate.contains('during-catalogue') ? 1 : 0);
      expect(
        await session.planDestination(),
        gate == 'same-target-reauthorized-during-catalogue'
            ? session.destination
            : isNull,
      );
      expect(received, isEmpty);
      expect(await requestIds(), before);
      expect((await loadRoles(bookId)).voices, isEmpty);
      expect(
        (await AiBudgetService.instance.snapshot(bookId)).book.reservedTokenSum,
        0,
      );
      if (gate.startsWith('revoked') || gate.startsWith('model-changed')) {
        expect(await session.enabled(), isFalse);
      }
    });
  }

  for (final gate in ['revoked', 'book-disabled', 'model-changed']) {
    test('a session rechecks $gate after foreground acquisition', () async {
      final bookId = 'cast-session-acquire-$gate';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      final before = await requestIds();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fqapp/ai_request');
      var acquisitions = 0;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'acquire') return null;
        acquisitions++;
        if (gate == 'revoked') await session.authorize(null);
        if (gate == 'book-disabled') {
          await settings.setBookOverride(bookId, 'enabled', false);
        }
        if (gate == 'model-changed') {
          await features.saveRoute(
            ReaderAiFeature.characters,
            route.copyWith(modelId: 'changed-during-acquire'),
          );
        }
        return 'local-lease';
      });
      try {
        final result = await session.prepare(
          roles: roles,
          current: () => true,
          reload: () => loadRoles(bookId),
          catalogue: (valid) async {
            expect(valid(), isTrue);
            return {'female': '中文 女青年'};
          },
        );
        expect(result, isNull);
        expect(acquisitions, 1);
        expect(received, isEmpty);
        expect(await requestIds(), before);
        expect((await loadRoles(bookId)).voices, isEmpty);
        expect(
          (await AiBudgetService.instance.snapshot(
            bookId,
          )).book.reservedTokenSum,
          0,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'acquire' ? 'local-lease' : null,
        );
      }
    });
  }

  test(
    'native background storyboard reserves the full prompt before sending',
    () async {
      const bookId = 'native-boards-no-budget';
      final roles = await createRoles(bookId);
      await settings.setBookOverride(bookId, 'bookTokenLimit', 1);
      final before = await requestIds();
      await expectLater(
        features.generateStoryboardResult(
          bookId: bookId,
          chapterId: roles.chapterId,
          chapter: roles.generationSource,
          automatic: true,
          hints: const {},
          canSend: () => true,
          cancellation: token,
          confirmedDestination: features.portraitDestination(
            ReaderAiFeature.characters,
          ),
        ),
        throwsA(
          isA<AiNetworkException>().having(
            (e) => e.code,
            'reason',
            contains('BUDGET'),
          ),
        ),
      );
      expect(received, isEmpty);
      expect(await requestIds(), before);
      expect(
        (await AiBudgetService.instance.snapshot(bookId)).book.reservedTokenSum,
        0,
      );
    },
  );

  test('automatic casting rejects its token estimate before sending', () async {
    const bookId = 'cast-session-over-budget';
    final roles = await createRoles(bookId);
    final session = ReadAloudCastSession(bookId);
    addTearDown(session.cancel);
    await session.authorize(session.destination);
    await settings.setBookOverride(bookId, 'bookTokenLimit', 1);
    final before = await requestIds();
    final result = await session.prepare(
      roles: roles,
      current: () => true,
      reload: () => loadRoles(bookId),
      catalogue: (_) async => {'female': '中文 女青年'},
    );
    expect(result, isNull);
    expect(received, isEmpty);
    expect(await requestIds(), before);
    expect(
      (await AiBudgetService.instance.snapshot(bookId)).book.reservedTokenSum,
      0,
    );
    expect((await loadRoles(bookId)).voices, isEmpty);
  });

  test(
    'a cancelled session settles its persisted estimate after socket send',
    () async {
      const bookId = 'cast-session-cancelled-sent';
      final roles = await createRoles(bookId);
      final session = ReadAloudCastSession(bookId);
      addTearDown(session.cancel);
      await session.authorize(session.destination);
      final before = await requestIds();
      final started = Completer<void>(), release = Completer<void>();
      var estimate = 0;
      Future<void>? responding;
      reply = (request, _) async {
        estimate = (await AiBudgetService.instance.snapshot(
          bookId,
        )).book.reservedTokenSum;
        await (responding = partialReply(request, started, release.future));
      };
      final result = session.prepare(
        roles: roles,
        current: () => true,
        reload: () => loadRoles(bookId),
        catalogue: (_) async => {'female': '中文 女青年'},
      );
      try {
        await started.future.timeout(const Duration(seconds: 10));
        session.cancel();
        expect(await result.timeout(const Duration(seconds: 10)), isNull);
        expect(received, hasLength(1));
        final records = (await AiStore.instance.requests())
            .where((record) => !before.contains(record.requestId))
            .toList();
        expect(records, hasLength(1));
        expect(records.single.errorCode, 'REQUEST_ABORTED');
        final settled = await AiBudgetService.instance.snapshot(bookId);
        expect(estimate, greaterThan(0));
        expect(settled.book.reservedTokenSum, 0);
        expect(settled.book.tokenSum, estimate);
        expect(settled.book.unknownUsageCount, 1);
        expect((await loadRoles(bookId)).voices, isEmpty);
      } finally {
        if (!release.isCompleted) release.complete();
        await responding;
      }
    },
  );

  test(
    'a real transport cancellation prevents the next approved window',
    () async {
      await features.saveRoute(
        ReaderAiFeature.characters,
        route.copyWith(contextWindow: 4096, outputTokenLimit: 512),
      );
      final started = Completer<void>(), release = Completer<void>();
      Future<void>? responding;
      reply = (request, _) =>
          responding = partialReply(request, started, release.future);
      final text = [
        for (var i = 0; i < 80; i++) '林雨说：“第$i次${'台词' * 30}。”',
      ].join('\n');
      final completion = expectLater(
        features.generateStoryboardResult(
          bookId: 'loopback',
          chapterId: 'cancel',
          chapter: StoryboardSource(text, const []).forGeneration,
          hints: const {},
          canSend: () => true,
          cancellation: token,
          performanceFields: const {},
          confirmWindowedRequests: (requests, maximum) async {
            expect(requests, greaterThan(1));
            return true;
          },
        ),
        throwsA(
          isA<AiNetworkException>().having(
            (e) => e.code,
            'code',
            'REQUEST_ABORTED',
          ),
        ),
      );
      try {
        await started.future.timeout(const Duration(seconds: 10));
        token.cancel();
        await completion;
        expect(received, hasLength(1));
      } finally {
        if (!release.isCompleted) release.complete();
        await responding;
      }
    },
  );
}
