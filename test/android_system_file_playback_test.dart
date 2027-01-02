import 'dart:convert';

import 'package:fqapp/services/narration_checkpoint.dart';

import 'dart:async';
import 'package:crypto/crypto.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_script.dart';
import 'package:fqapp/services/legado_http_tts_voice.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/narration_delivery.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/narration_mode.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/music/music_models.dart' show MusicPlatform;
import 'package:fqapp/services/playback_clock.dart';
import 'package:fqapp/services/audio_playback_choice.dart';
import 'package:fqapp/services/system_tts_file_synthesizer.dart';
import 'package:fqapp/services/system_tts_voice_binding.dart';
import 'package:fqapp/services/read_aloud_playback_settings.dart';
import 'package:fqapp/services/read_aloud_cache_settings.dart';
import 'package:fqapp/services/read_aloud_page_layout.dart';
import 'package:fqapp/services/read_aloud_voice_parameters.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/read_aloud_casting.dart';

import 'support/controlled_player.dart';
import 'support/tts_wave.dart';
import 'support/fakes.dart' show MemoryReaderStore;
import 'support/temp_dir.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('fqapp/system_tts');
  late Directory directory;
  final scope = 'book-${sha256.convert(utf8.encode("file-book"))}';
  Directory bookCache() => Directory('${directory.path}/cache/$scope');
  late List<Map> synths;
  late List<MethodCall> calls;
  late List<MethodCall> nativeCalls;
  var focusGranted = true;
  late List<ControlledNativePlayer> players;
  late _Http http;
  String? blockText;
  var rejected = 0;
  String rejection = 'speak_failed';
  Completer<int>? reconnect;
  var fileSupported = true;
  var liveBridge = false;
  String? encodedBridge;
  var liveEndSuccess = true;
  var failSynthesis = false;
  Completer<String>? pending;
  String? pendingId;
  Completer<void>? createGate;
  Completer<Map<String, Object>>? engineGate;
  var serial = 0;
  Map<String, dynamic>? nativeState;
  Map<String, dynamic>? nativeOptions;
  Map<String, dynamic> nativeCacheUsage = {};
  Map<String, dynamic> nativeCacheClear = {};
  Completer<bool>? nativeStartGate;
  Completer<void>? snapshotGate;
  var nativeTime = 0;
  int? nativeSleepDeadline;

  Future<void> until(bool Function() check) async {
    for (var i = 0; i < 200 && !check(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(check(), isTrue);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    await AudioPreferences.instance.load();
    final store = LegadoHttpTtsStore.instance..resetForTest();
    await store.load();
    await store.saveRule(
      LegadoHttpTtsRule.fromJson({
        'id': 'web',
        'name': 'HTTP',
        'url': 'https://8.8.8.8/?t={{speakTextEncoded}}',
      }),
      select: true,
    );
    await const SystemTtsPreferences(
      engine: 'native.a',
      voice: 'voice-a',
      rate: 1.5,
    ).save();
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    directory = await Directory.systemTemp.createTemp('system-file-test-');
    synths = [];
    calls = [];
    nativeCalls = [];
    nativeState = null;
    nativeOptions = null;
    nativeCacheUsage = {};
    nativeCacheClear = {};
    snapshotGate = null;
    nativeStartGate = null;
    nativeTime = 0;
    nativeSleepDeadline = null;
    focusGranted = true;
    players = [];
    http = _Http();
    blockText = null;
    rejected = 0;
    rejection = 'speak_failed';
    reconnect = null;
    fileSupported = true;
    liveBridge = false;
    encodedBridge = null;
    liveEndSuccess = true;
    failSynthesis = false;
    pending = null;
    pendingId = null;
    createGate = null;
    engineGate = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'speak' && rejected > 0) {
        rejected--;
        throw PlatformException(code: rejection);
      }
      if (call.method == 'initialize' &&
          calls.any((c) => c.method == 'speak')) {
        return reconnect?.future ?? 4000;
      }
      if (call.method == 'fileSynthesisSupported') return fileSupported;
      if (call.method == 'deliverySupport') return 2;
      if (call.method == 'readAloudPhonePermission') return true;
      if (call.method == 'engines') {
        return engineGate?.future ?? {'defaultEngine': 'native.a'};
      }
      if (call.method == 'synthesizeFile') {
        final args = call.arguments as Map;
        synths.add(args);
        if ((args['text'] as String).length > 4000) {
          throw PlatformException(code: 'invalid_text');
        }
        if (failSynthesis) throw PlatformException(code: "synthesis_failed");
        if (args['text'] == blockText) {
          pendingId = args['id'] as String;
          pending = Completer<String>();
          return pending!.future;
        }
        final file = File('${directory.path}/stage-${++serial}.wav');
        await file.writeAsBytes(ttsWave());
        return file.path;
      }
      if (call.method == 'cancelFileSynthesis' &&
          (call.arguments as Map)['id'] == pendingId &&
          pending?.isCompleted == false) {
        pending!.completeError(PlatformException(code: 'cancelled'));
      }
      return null;
    });
    for (final name in [
      'fqapp/native_player',
      'fqapp/system_tts_events',
      'plugins.flutter.io/path_provider',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
        if (name == 'fqapp/native_player') nativeCalls.add(call);
        if (encodedBridge != null && call.method.endsWith('Encoded')) {
          final args = call.arguments as Map;
          if (call.method == 'readAloudOpenEncoded') {
            return (await File(
              '${directory.path}/encoded-${++serial}.part',
            ).create()).path;
          }
          final file = File(args['path'] as String);
          if (call.method == 'readAloudReleaseEncoded') {
            await file.delete();
            return null;
          }
          if (call.method == 'readAloudAppendEncoded') {
            await file.writeAsBytes(
              args['bytes'] as Uint8List,
              mode: FileMode.append,
            );
            return {
              'accepted': encodedBridge != 'reject',
              'ready': encodedBridge == 'ready' && await file.length() >= 834,
            };
          }
          if (call.method == 'readAloudEndEncoded') return true;
        }
        if (liveBridge && call.method == 'readAloudOpenPcm') {
          final path = File('${directory.path}/stream-${++serial}.part');
          await path.writeAsBytes(ttsWave());
          return path.path;
        }
        if (liveBridge && call.method == 'readAloudReleasePcm') {
          await File((call.arguments as Map)['path'] as String).delete();
          return null;
        }
        if (liveBridge &&
            (call.method == 'readAloudEndPcm' ||
                call.method == 'readAloudAppendPcm')) {
          return call.method != 'readAloudEndPcm' || liveEndSuccess;
        }
        if (call.method == 'nativeNarrationRoot') return directory.path;
        if (call.method == 'nativeNarrationCacheUsage') return nativeCacheUsage;
        if (call.method == 'nativeNarrationCacheClearBook') {
          return nativeCacheClear;
        }
        if (call.method == 'nativeNarrationCacheRoot') {
          return (await Directory(
            '${directory.path}/native-audio',
          ).create()).path;
        }
        if (call.method == 'nativeNarrationSnapshot') {
          if (snapshotGate != null) await snapshotGate!.future;
          if (nativeState != null) {
            final remaining = nativeSleepDeadline == null
                ? 0
                : (nativeSleepDeadline! - nativeTime).clamp(0, 1 << 53);
            nativeState!['sleepRemainingMs'] = remaining;
            if (nativeSleepDeadline != null && remaining == 0) {
              nativeState!['wantPlay'] = false;
              nativeSleepDeadline = null;
            }
          }
          return nativeState == null
              ? null
              : Map<String, dynamic>.of(nativeState!);
        }
        if (call.method == 'nativeNarrationCancelStart') {
          if (nativeStartGate?.isCompleted == false) {
            nativeStartGate!.completeError(
              PlatformException(code: 'cancelled'),
            );
          }
          return null;
        }
        if (call.method == 'nativeNarrationStart') {
          final args = call.arguments as Map;
          nativeOptions = Map<String, dynamic>.from(
            args['options'] as Map? ?? {},
          );
          final requestedDeadline = args['sleepRemainingMs'] == null
              ? null
              : nativeTime + (args['sleepRemainingMs'] as int);
          await nativeStartGate?.future;
          nativeSleepDeadline = requestedDeadline;
          final manifest =
              jsonDecode(
                    await File('${args['plan']}/manifest.json').readAsString(),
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
            'start': 0,
            'end': 2,
            'wantPlay':
                args['autoplay'] != false &&
                (requestedDeadline == null || requestedDeadline > nativeTime),
            'sleepChapter': args['sleepChapter'] ?? -1,
            'chapter': args['chapter'],
            'loading': false,
            'ended': false,
          };
          return true;
        }
        if (call.method == 'nativeNarrationConfigure') {
          final args = call.arguments as Map;
          if (args['owner'] != nativeState?['owner']) return false;
          nativeOptions = Map<String, dynamic>.from(args['options'] as Map);
          return true;
        }
        if (call.method == 'nativeNarrationCommand') {
          final args = call.arguments as Map;
          if (nativeState?['owner'] != args['owner']) return false;
          if (args['action'] == 'pause') nativeState?['wantPlay'] = false;
          if (args['action'] == 'play') nativeState?['wantPlay'] = true;
          if (args['action'] == 'stop') {
            nativeState = null;
            nativeSleepDeadline = null;
          }
          if (args['action'] == 'sleep') {
            final remaining = args['positionMs'] as int;
            nativeSleepDeadline = remaining < 0 ? null : nativeTime + remaining;
            nativeState!['sleepChapter'] = args['chapter'];
          }
          return true;
        }
        if (call.method == 'requestNarrationFocus') return focusGranted;
        return name.endsWith('path_provider') ? directory.path : null;
      });
    }
  });
  tearDown(() async {
    if (pending?.isCompleted == false) {
      pending!.completeError(PlatformException(code: 'cancelled'));
    }
    for (final name in [
      'fqapp/system_tts',
      'fqapp/native_player',
      'fqapp/system_tts_events',
      'plugins.flutter.io/path_provider',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
    await deleteTempDir(directory);
    expect(
      await directory.exists(),
      isFalse,
      reason: 'Temporary playback files survived cleanup',
    );
  });

  Future<SystemTtsPlayback> launch({
    String body = '甲。乙。丙。丁。',
    String title = '',
    String nextTitle = '',
    bool httpDefault = false,
    LegadoHttpTtsSynthesizer? transport,
    String? dialogue,
    String? nextBody,
    Future<String> Function()? firstLoader,
    Duration preparationTimeout = const Duration(seconds: 60),
    Future<void> Function()? handoff,
    PlaybackClock? clock,
    NarrationCheckpointStore? checkpointStore,
    Map<String, dynamic>? restoreCheckpoint,
    ReadAloudCacheSettings? cacheSettings,
    void Function()? onStop,
    bool paused = false,
  }) async {
    final script = NarrationRoles(
      'file-book',
      '1',
      body,
      httpDefault ? 'http:web' : 'native.a',
    )..enabled = dialogue != null;
    if (dialogue != null) script.voices[NarrationRoles.fallback] = dialogue;
    await script.save();
    final cache = _TestCache(
      directory: () async => Directory('${directory.path}/cache'),
    );
    final playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'file-book',
        title: '书',
        startIndex: 0,
        startOffset: restoreCheckpoint?['offset'] as int? ?? 0,
        chapters: [
          Chapter(itemId: '1', title: title, volumeName: ''),
          if (nextBody != null || firstLoader != null)
            Chapter(itemId: '2', title: nextTitle, volumeName: ''),
        ],
        textLoader: firstLoader != null
            ? (_) => firstLoader()
            : nextBody == null
            ? null
            : (_) async => nextBody,
        initialContent: ChapterContent.fromPlainText(body),
        historyStore: MemoryReaderStore(),
      ),
      beforePlay: handoff ?? () async {},
      preparationTimeout: preparationTimeout,
      clock: clock,
      checkpointStore: checkpointStore,
      restoreCheckpoint: restoreCheckpoint,
      cacheSettings: cacheSettings,
      onStop: onStop ?? () {},
      httpRule: httpDefault ? LegadoHttpTtsStore.instance.selectedRule : null,
      httpSynthesizer: transport ?? http,
      httpCache: cache,
      httpPlayerFactory: () {
        final player = ControlledNativePlayer(createGate: createGate);
        players.add(player);
        return player;
      },
    );
    addTearDown(() async {
      await playback.close();
      // Production writes deliberately do not block close. Drain them before
      // deleting this test's temporary directory.
      await until(() => cache.active == 0);
      await cache.trim();
      await checkpointStore?.load();
    });
    playback.start(
      paused: paused,
      resumeAt: firstLoader == null ? null : (index: 1, offset: 0),
    );
    return playback;
  }

  Future<void> saveSecondChapterAutomaticCast(String text) async {
    final roles = NarrationRoles(
      'file-book',
      '2',
      text,
      'native.a',
      position: (chapter: 1, base: 0),
    )..enabled = true;
    final source = roles.generationSource;
    final result = source.decodeResult(
      'R [["R1","林雨"]]\nA\nD1|R1\nL [["R1","小雨","林雨又名小雨"]]',
      performanceFields: const {},
    );
    await roles.storyboardCache.save(
      result.source ?? source,
      result.parts,
      aliasHints: result.aliasHints,
    );
    await roles.reloadStoryboard();
    expect(
      roles.applyCastingChoices({
        roles.castingTargets.single.key: const ReadAloudVoiceChoice(
          'voice-lin',
          .9,
        ),
      }),
      1,
    );
    await roles.save();
  }

  for (final mode in ['ready', 'reject', 'pending']) {
    test(
      'HTTP encoded decoder $mode keeps the complete cache independent',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final more = Completer<void>(), tail = Completer<void>();
        addTearDown(() async {
          if (!more.isCompleted) more.complete();
          if (!tail.isCompleted) tail.complete();
          await server.close(force: true);
        });
        final frame = Uint8List(417)..setAll(0, [0xff, 0xfb, 0x90, 0x64]);
        encodedBridge = mode;
        var requests = 0;
        server.listen((request) async {
          requests++;
          final out = request.response..bufferOutput = false;
          out.headers.contentType = ContentType('audio', 'mpeg');
          out.contentLength = frame.length * 3;
          out.add(frame);
          await out.flush();
          await more.future;
          out.add(frame);
          await out.flush();
          await tail.future;
          out.add(frame);
          await out.close();
        });
        await LegadoHttpTtsStore.instance.saveRule(
          LegadoHttpTtsRule.fromJson({
            'id': 'web',
            'name': '回环音源',
            'allowLocalTarget': true,
            'url':
                'http://127.0.0.1:${server.port}/audio?t={{speakTextEncoded}}',
          }),
          select: true,
        );
        final playback = await HttpOverrides.runWithHttpOverrides(
          () => launch(
            body: '甲。',
            httpDefault: true,
            transport: LegadoHttpTtsSynthesizer(),
          ),
          _LoopbackOverrides(),
        );
        int writes() => nativeCalls
            .where((call) => call.method == 'readAloudAppendEncoded')
            .length;
        await until(() => writes() == 1);
        expect(players, isEmpty);
        more.complete();
        if (mode == 'ready') {
          await until(() => players.isNotEmpty && players.single.playing);
          expect(
            players.single.calls.any((call) => call.endsWith('.part')),
            isTrue,
          );
          expect(playback.bufferedSpeechOffset, 0);
        } else {
          await until(
            () => mode == 'reject'
                ? nativeCalls.any(
                    (call) => call.method == 'readAloudReleaseEncoded',
                  )
                : writes() == 2,
          );
          expect(players, isEmpty);
        }
        expect(
          await bookCache()
              .list()
              .where((file) => file.path.endsWith('.mp3'))
              .isEmpty,
          isTrue,
        );
        tail.complete();
        await until(
          () =>
              players.isNotEmpty &&
              players.single.playing &&
              (mode != 'ready' ||
                  nativeCalls.any(
                    (call) => call.method == 'readAloudEndEncoded',
                  )),
        );
        final cached = await bookCache()
            .list()
            .where((file) => file.path.endsWith('.mp3'))
            .single;
        expect(await File(cached.path).readAsBytes(), [
          ...frame,
          ...frame,
          ...frame,
        ]);
        if (mode != 'ready') {
          expect(
            players.single.calls.any((call) => call.endsWith('.mp3')),
            isTrue,
          );
        }
        expect(requests, 1);
        await playback.close();
        await until(
          () => nativeCalls.any(
            (call) => call.method == 'readAloudReleaseEncoded',
          ),
        );
        expect(
          nativeCalls.where((call) => call.method == 'readAloudReleaseEncoded'),
          hasLength(1),
        );
      },
    );
  }

  test(
    'ordinary JS and SSE start the player before EOF and publish only a complete WAV',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final tail = Completer<void>();
      final requests = <String>[];
      addTearDown(() async {
        if (!tail.isCompleted) tail.complete();
        await server.close(force: true);
      });
      liveBridge = true;
      final data = base64Encode(List.filled(32000, 4));
      server.listen((request) async {
        requests.add(request.uri.path);
        final out = request.response..bufferOutput = false;
        out.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        out.write('data: {"audio":"$data"}\n\n');
        await out.flush();
        await tail.future;
        out.write('data: {"audio":"$data"}\n\ndata: [DONE]\n\n');
        await out.close();
      });
      final rule = LegadoHttpTtsRule.fromJson({
        'id': 'web',
        'name': '本机语音',
        'allowLocalTarget': true,
        'url': 'http://127.0.0.1:${server.port}/',
        'script':
            "function synthesize(text){return {url:'/speech/'+text.length,stream:{pcm:{sampleRate:16000}}};}",
      }).copyWith(scriptAllowed: true);
      await LegadoHttpTtsStore.instance.saveRule(rule, select: true);
      final playback = await HttpOverrides.runWithHttpOverrides(
        () => launch(
          body: '甲。',
          httpDefault: true,
          transport: LegadoHttpTtsSynthesizer(),
        ),
        _LoopbackOverrides(),
      );
      await until(() => players.isNotEmpty && players.first.playing);
      expect(requests, ['/speech/2']);
      expect(
        players.single.calls.any(
          (c) => c.startsWith('create:') && c.endsWith('.part'),
        ),
        true,
      );
      expect(playback.bufferedSpeechOffset, 0);
      expect(
        await bookCache().list().where((f) => f.path.endsWith('.wav')).isEmpty,
        true,
      );
      expect(
        nativeCalls.where((c) => c.method == 'readAloudAppendPcm'),
        hasLength(1),
      );
      tail.complete();
      await until(() => nativeCalls.any((c) => c.method == 'readAloudEndPcm'));
      expect(
        nativeCalls.where((c) => c.method == 'readAloudAppendPcm'),
        hasLength(2),
      );
      final wav = await bookCache()
          .list()
          .where((f) => f.path.endsWith('.wav'))
          .single;
      expect(await File(wav.path).length(), 64044);
      expect(playback.bufferedSpeechOffset, playback.spokenText.length);
      expect(requests, hasLength(1));
    },
  );

  test(
    'foreground system PCM plays before file completion and retains a paused input',
    () async {
      liveBridge = true;
      blockText = '甲。';
      final playback = await launch(body: '甲。');
      await until(() => pending != null);
      final path = synths.single['pcmPath'] as String;
      expect(players, isEmpty);
      await messenger.handlePlatformMessage(
        'fqapp/read_aloud_file_pcm',
        const StandardMethodCodec().encodeMethodCall(MethodCall('ready', path)),
        (_) {},
      );
      await until(() => players.isNotEmpty && players.first.playing);
      expect(players.first.calls, contains('create:${File(path).uri}'));
      expect(pending!.isCompleted, false);
      expect(playback.bufferedSpeechOffset, 0);
      players.first.emitPosition(const Duration(milliseconds: 220));
      await playback.pause();
      expect(await File(path).exists(), true);
      expect(pending!.isCompleted, false);
      final finalFile = File('${directory.path}/finished.wav');
      await finalFile.writeAsBytes(ttsWave());
      pending!.complete(finalFile.path);
      await until(() => nativeCalls.any((c) => c.method == 'readAloudEndPcm'));
      expect(
        await bookCache().list().where((e) => e.path.endsWith('.wav')).length,
        1,
      );
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
      expect(players.last.createdStartMs, [220]);
      expect(synths, hasLength(1));
      await playback.close();
      await until(() => !File(path).existsSync());
      expect(
        nativeCalls.where((c) => c.method == 'readAloudReleasePcm'),
        hasLength(1),
      );
    },
  );

  test(
    'leaving independent playback preserves pause and restores mixing',
    () async {
      final playback = await launch(body: '甲。', paused: true);
      await until(() => playback.roles != null);
      await playback.prepareNativeBackground(autoplay: false);
      expect(playback.nativeBackground, true);
      expect(playback.supportsMix, false);
      await playback.leaveNativeBackground();
      expect(playback.nativeBackground, false);
      expect(playback.supportsMix, true);
      expect(playback.wantPlay, false);
      expect(nativeState, isNull);
      expect(playback.spokenText, '甲。');
      expect(players, isEmpty);
    },
  );

  test(
    'native mix options reach the plan, survive edits and hand back to the foreground',
    () async {
      final playback = await launch(paused: true);
      await until(() => playback.spokenText.isNotEmpty && !playback.loading);
      const mix = NarrationMix(
        effect: Ambience.rain,
        localEnabled: true,
        localQueue: [
          LocalNarrationTrack(id: 'one', title: '甲', path: '/owned/one.mp3'),
          LocalNarrationTrack(id: 'two', title: '乙', path: '/owned/two.mp3'),
        ],
      );
      await playback.setMix(mix);
      await playback.prepareNativeBackground(autoplay: false);
      final plan = nativeState!['plan'] as String;
      final manifest =
          jsonDecode(await File('$plan/manifest.json').readAsString()) as Map;
      expect(manifest['playbackOptions']['mix'], mix.nativeSettings());
      final start = nativeCalls.lastWhere(
        (c) => c.method == 'nativeNarrationStart',
      );
      expect(start.arguments['options']['mix'], mix.nativeSettings());
      expect(playback.supportsNativeMix, isFalse);
      nativeState!.addAll({
        'mixError': false,
        'mixIndex': 1,
        'mixTrackId': 'two',
      });
      await until(() => playback.supportsNativeMix);
      expect(playback.mix.localIndex, 1);
      expect((await NarrationMix.load('file-book')).localIndex, 1);
      expect(playback.supportsMix, isFalse);
      final edited = playback.mix.copyWith(
        effect: Ambience.surf,
        musicVolume: .4,
      );
      await playback.setMix(edited);
      expect(nativeOptions!['mix'], edited.nativeSettings());
      expect((await NarrationMix.load('file-book')).localIndex, 1);
      nativeState!.addAll({
        'mixError': true,
        'mixIndex': 0,
        'mixTrackId': 'different',
      });
      await until(() => playback.mixError != null);
      expect(playback.mix.localIndex, 1);
      expect(playback.wantPlay, isFalse);
      await playback.leaveNativeBackground();
      expect(playback.supportsNativeMix, isFalse);
      expect(playback.supportsMix, isTrue);
      expect(playback.mix.effect, Ambience.surf);
      expect(playback.mixError, isNull);
    },
  );

  test(
    'online slot survives return to ordinary narration without service credentials',
    () async {
      final playback = await launch(paused: true);
      await until(() => playback.spokenText.isNotEmpty && !playback.loading);
      await playback.setMix(
        const NarrationMix(
          localEnabled: true,
          localQueue: [
            LocalNarrationTrack(id: 'one', title: '甲', path: '/owned/one.mp3'),
            LocalNarrationTrack(
              id: 'cloud',
              title: '乙',
              path: '',
              platform: MusicPlatform.qq,
            ),
          ],
        ),
      );
      await playback.prepareNativeBackground(autoplay: false);
      nativeState!.addAll({
        'mixIndex': 1,
        'mixError': true,
        'mixTrackId': null,
      });
      await until(() => playback.mixError != null);
      expect(playback.mix.localIndex, 1);
      await playback.leaveNativeBackground();
      expect(playback.mix.localTrack!.id, 'cloud');
      expect((await NarrationMix.load('file-book')).localIndex, 1);
      expect(playback.wantPlay, isFalse);
    },
  );

  for (final saved in ['same queue', 'changed path', 'damaged file']) {
    test(
      'cold native restore validates saved music cursor for $saved',
      () async {
        final first = await launch(paused: true);
        await until(() => first.spokenText.isNotEmpty && !first.loading);
        const mix = NarrationMix(
          localEnabled: true,
          localQueue: [
            LocalNarrationTrack(id: 'a', title: '甲', path: '/owned/a.mp3'),
            LocalNarrationTrack(id: 'b', title: '乙', path: '/owned/b.mp3'),
          ],
        );
        await first.setMix(mix);
        await first.prepareNativeBackground(autoplay: false);
        final plan = nativeState!['plan'] as String;
        await first.close();
        await File('$plan/position.json').writeAsString(
          jsonEncode({'chapter': 0, 'clip': 0, 'positionMs': 456}),
        );
        final settings = mix.copyWith(localIndex: 1).nativeSettings();
        if (saved == 'changed path') {
          (settings['localQueue'] as List).first['path'] = '/other/a.mp3';
        }
        await File('$plan/playback-options.json').writeAsString(
          saved == 'damaged file' ? '{' : jsonEncode({'mix': settings}),
        );
        final restored = await launch(
          paused: true,
          restoreCheckpoint: {'nativePlan': plan},
        );
        await until(
          () => restored.nativeBackground && restored.spokenText.isNotEmpty,
        );
        await restored.resume();
        final start = nativeCalls.lastWhere(
          (c) => c.method == 'nativeNarrationStart',
        );
        expect(
          start.arguments['options']['mix'],
          mix
              .copyWith(localIndex: saved == 'same queue' ? 1 : 0)
              .nativeSettings(),
        );
      },
    );
  }

  test(
    'an unavailable growing input before decoder creation waits for the complete WAV',
    () async {
      liveBridge = true;
      blockText = '甲。';
      final playback = await launch(body: '甲。');
      await until(() => pending != null);
      final path = synths.single['pcmPath'] as String;
      var evicted = false;
      void evictInput() {
        if (!evicted && File(path).existsSync()) {
          evicted = true;
          File(path).deleteSync();
        }
      }

      playback.addListener(evictInput);
      await messenger.handlePlatformMessage(
        'fqapp/read_aloud_file_pcm',
        const StandardMethodCodec().encodeMethodCall(MethodCall('ready', path)),
        (_) {},
      );
      await until(() => evicted);
      playback.removeListener(evictInput);
      expect(players, isEmpty);
      expect(synths, hasLength(1));
      final file = File('${directory.path}/finished.wav');
      await file.writeAsBytes(ttsWave());
      pending!.complete(file.path);
      await until(() => players.isNotEmpty && players.single.playing);
      expect(players.single.calls.first, endsWith('.wav'));
      expect(synths, hasLength(1));
      expect(playback.error, isNull);
      expect(playback.bufferedSpeechOffset, playback.spokenText.length);
      await playback.close();
      await until(
        () => nativeCalls.any((c) => c.method == 'readAloudReleasePcm'),
      );
      expect(
        (await LegadoHttpTtsCache(
          directory: () async => Directory('${directory.path}/cache'),
        ).usage()).pinnedBytes,
        0,
      );
    },
  );

  test(
    'invalid stream completion leases survive cancellation and release exactly once',
    () async {
      final producer = BackendRequest(), consumer = BackendRequest();
      final settled = Completer<void>();
      HttpTtsCachedClip? completed;
      var releases = 0;
      final stream = HttpTtsCachedClip.streaming(
        file: File('${directory.path}/invalid.part'),
        producer: producer,
        settled: settled.future,
        completed: () => completed,
        valid: () => false,
        close: () {
          releases++;
          if (completed == null) producer.cancel();
          completed?.release();
        },
      );
      final paused = stream.retainForResume();
      expect(paused, isNotNull);
      final waiting = stream.retainCompleted(cancellation: consumer);
      consumer.cancel();
      expect(await waiting, isNull);
      expect(producer.isCancelled, false);
      final cache = LegadoHttpTtsCache(
        directory: () async => Directory('${directory.path}/lease-cache'),
      );
      completed = await cache.obtain(
        key: 'complete',
        bookId: 'leases',
        cancellation: producer,
        synthesize: () async =>
            LegadoHttpTtsAudio(bytes: ttsWave(), contentType: 'audio/wav'),
      );
      settled.complete();
      final recovered = await paused!.retainCompleted();
      expect(recovered, isNotNull);
      expect(recovered!.isStream, false);
      stream.release();
      paused.release();
      expect(releases, 1);
      expect(recovered.isValid, true);
      expect((await cache.usage()).pinnedBytes, greaterThan(0));
      recovered.release();
      expect((await cache.usage()).pinnedBytes, 0);
      expect(stream.retainForResume(), isNull);
      expect(await stream.retainCompleted(), isNull);
      expect(releases, 1);
    },
  );

  test(
    'pause retains the complete WAV after its growing bridge fails',
    () async {
      liveBridge = true;
      liveEndSuccess = false;
      blockText = '甲。';
      final playback = await launch(body: '甲。');
      await until(() => pending != null);
      final path = synths.single['pcmPath'] as String;
      await messenger.handlePlatformMessage(
        'fqapp/read_aloud_file_pcm',
        const StandardMethodCodec().encodeMethodCall(MethodCall('ready', path)),
        (_) {},
      );
      await until(() => players.isNotEmpty && players.single.playing);
      players.single.emitPosition(const Duration(milliseconds: 220));
      final file = File('${directory.path}/finished.wav');
      await file.writeAsBytes(ttsWave());
      pending!.complete(file.path);
      await until(
        () => nativeCalls.any(
          (c) =>
              c.method == 'readAloudEndPcm' &&
              (c.arguments as Map)['success'] == false,
        ),
      );
      await playback.pause();
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
      expect(players.last.calls.first, endsWith('.wav'));
      expect(players.last.createdStartMs, [220]);
      expect(synths, hasLength(1));
      expect(playback.error, isNull);
      await playback.close();
      await until(() => !File(path).existsSync());
      expect(
        nativeCalls.where((c) => c.method == 'readAloudReleasePcm'),
        hasLength(1),
      );
      expect(
        (await LegadoHttpTtsCache(
          directory: () async => Directory('${directory.path}/cache'),
        ).usage()).pinnedBytes,
        0,
      );
    },
  );

  test(
    'pausing a resumed missing stream preserves its producer and timestamp',
    () async {
      liveBridge = true;
      liveEndSuccess = false;
      blockText = '甲。';
      final playback = await launch(body: '甲。');
      await until(() => pending != null);
      final path = synths.single['pcmPath'] as String;
      await messenger.handlePlatformMessage(
        'fqapp/read_aloud_file_pcm',
        const StandardMethodCodec().encodeMethodCall(MethodCall('ready', path)),
        (_) {},
      );
      await until(() => players.isNotEmpty && players.single.playing);
      players.single.emitPosition(const Duration(milliseconds: 220));
      await playback.pause();
      await File(path).delete();
      final resuming = playback.resume();
      await until(() => playback.loading);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await playback.pause();
      await resuming;
      expect(pending!.isCompleted, false);
      final file = File('${directory.path}/finished.wav');
      await file.writeAsBytes(ttsWave());
      pending!.complete(file.path);
      await until(() => nativeCalls.any((c) => c.method == 'readAloudEndPcm'));
      expect(playback.wantPlay, false);
      expect(players, hasLength(1));
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
      expect(players.last.calls.first, endsWith('.wav'));
      expect(players.last.createdStartMs, [220]);
      expect(synths, hasLength(1));
      expect(playback.error, isNull);
    },
  );

  test(
    'closing while a resumed missing stream waits cancels its producer',
    () async {
      liveBridge = true;
      blockText = '甲。';
      final playback = await launch(body: '甲。');
      await until(() => pending != null);
      final path = synths.single['pcmPath'] as String;
      await messenger.handlePlatformMessage(
        'fqapp/read_aloud_file_pcm',
        const StandardMethodCodec().encodeMethodCall(MethodCall('ready', path)),
        (_) {},
      );
      await until(() => players.isNotEmpty && players.single.playing);
      await playback.pause();
      await File(path).delete();
      final resuming = playback.resume();
      await until(() => playback.loading);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await playback.close();
      await resuming;
      await until(() => pending!.isCompleted);
      await until(
        () => nativeCalls.any((c) => c.method == 'readAloudReleasePcm'),
      );
      expect(players, hasLength(1));
      expect(players.single.disposed, true);
      expect(synths, hasLength(1));
      expect(calls.where((c) => c.method == 'cancelFileSynthesis'), isNotEmpty);
      expect(
        nativeCalls.where((c) => c.method == 'readAloudReleasePcm'),
        hasLength(1),
      );
    },
  );

  test(
    'a growing decoder failure reopens the complete WAV once without another synthesis',
    () async {
      liveBridge = true;
      blockText = '甲。';
      final playback = await launch(body: '甲。');
      await until(() => pending != null);
      final path = synths.single['pcmPath'] as String;
      await messenger.handlePlatformMessage(
        'fqapp/read_aloud_file_pcm',
        const StandardMethodCodec().encodeMethodCall(MethodCall('ready', path)),
        (_) {},
      );
      await until(() => players.isNotEmpty && players.first.playing);
      players.single.emitPosition(const Duration(milliseconds: 180));
      players.single.errors.add('growing source failed');
      final file = File('${directory.path}/finished.wav');
      await file.writeAsBytes(ttsWave());
      pending!.complete(file.path);
      await until(() => players.length == 2 && players.last.playing);
      expect(players.first.disposed, true);
      expect(players.last.createdStartMs, [180]);
      expect(
        players.last.calls.firstWhere((c) => c.startsWith('create:')),
        endsWith('.wav'),
      );
      expect(synths, hasLength(1));
      expect(playback.error, isNull);
      expect(await File(path).exists(), false);
    },
  );

  test('delayed focus release cannot stop a resumed decoder', () async {
    final release = Completer<void>();
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/native_player'),
      (call) async {
        if (call.method == 'requestNarrationFocus') return true;
        if (call.method == 'releaseNarrationFocus') await release.future;
        return null;
      },
    );
    final playback = await launch();
    await until(() => players.isNotEmpty && players.first.playing);
    final paused = playback.pause();
    try {
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
    } finally {
      release.complete();
      await paused;
    }
    expect(players.last.calls, isNot(contains('released')));
    expect(players.last.playing, isTrue);
  });

  test('manual pause supersedes a pending engine restart', () async {
    final release = Completer<void>();
    var releasing = false;
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/native_player'),
      (call) async {
        if (call.method == 'requestNarrationFocus') return true;
        if (call.method == 'releaseNarrationFocus' && !releasing) {
          releasing = true;
          await release.future;
        }
        return null;
      },
    );
    final playback = await launch();
    await until(() => players.isNotEmpty && players.first.playing);
    final changing = playback.applyPreferences(
      const SystemTtsPreferences(engine: 'native.b'),
    );
    await until(() => releasing);
    await playback.pause();
    release.complete();
    await changing;
    expect(playback.wantPlay, isFalse);
    expect(players, hasLength(1));
  });

  test(
    'the existing cache panel combines native usage and book clearing results',
    () async {
      final playback = await launch();
      await until(() => players.isNotEmpty && players.first.playing);
      await playback.pause();
      final local = await playback.audioCacheUsage();
      nativeCacheUsage = {
        'totalBytes': 70,
        'bookBytes': 40,
        'files': 3,
        'bookFiles': 2,
        'pinnedBytes': 10,
      };
      final combined = await playback.audioCacheUsage();
      expect(combined.totalBytes, local.totalBytes + 70);
      expect(combined.bookBytes, local.bookBytes + 40);
      expect(combined.files, local.files + 3);
      expect(combined.bookFiles, local.bookFiles + 2);
      expect(combined.pinnedBytes, local.pinnedBytes + 10);
      nativeCacheClear = {
        'removedFiles': 2,
        'removedBytes': 30,
        'deferredFiles': 1,
      };
      final cleared = await playback.clearBookAudioCache();
      expect(cleared.removedFiles, greaterThanOrEqualTo(2));
      expect(cleared.removedBytes, greaterThanOrEqualTo(30));
      expect(cleared.deferredFiles, greaterThanOrEqualTo(1));
      expect(
        nativeCalls
            .lastWhere((c) => c.method == 'nativeNarrationCacheClearBook')
            .arguments,
        {'bookId': 'file-book'},
      );
    },
  );

  test(
    'native settings handoff and live updates keep service-owned policy',
    () async {
      final playback = await launch(paused: true);
      await until(() => playback.spokenText.isNotEmpty && !playback.loading);
      final originalCapacity = playback.cacheSettings.capacityGiB;
      final originalConcurrency = playback.cacheSettings.concurrency;
      final originalOptions = {
        for (final option in ReadAloudPlaybackOption.values)
          option: playback.playbackSettings[option],
      };
      try {
        await playback.prepareNativeBackground();
        expect(
          nativeOptions!['cacheBytes'],
          playback.cacheSettings.capacityBytes,
        );
        expect(nativeOptions!['thoughtEnabled'], true);
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.mediaButtonParagraph,
          true,
        );
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.wakeLock,
          true,
        );
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.ignoreAudioFocus,
          true,
        );
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.pauseOnCall,
          true,
        );
        await playback.setThoughtEnabled(false);
        await playback.cacheSettings.setCapacityGiB(7);
        await playback.cacheSettings.setConcurrency(3);
        await until(
          () =>
              nativeOptions?['cacheBytes'] == 7 * 1024 * 1024 * 1024 &&
              nativeOptions?['concurrency'] == 3,
        );
        expect(nativeOptions!['mediaButtonParagraph'], true);
        expect(nativeOptions!['wakeLock'], true);
        expect(nativeOptions!['pauseOnCall'], true);
        expect(nativeOptions!['ignoreAudioFocus'], true);
        expect(nativeOptions!['thoughtEnabled'], false);
        expect(nativeOptions!['concurrency'], 3);
        final policy =
            calls
                    .lastWhere((c) => c.method == 'readAloudPlaybackPolicy')
                    .arguments
                as Map;
        expect(policy['pauseOnCall'], false);
        expect(
          (await SharedPreferences.getInstance()).getBool(
            'tts_thought_v1_file-book',
          ),
          false,
        );
      } finally {
        await playback.setThoughtEnabled(true);
        await playback.cacheSettings.setCapacityGiB(originalCapacity);
        await playback.cacheSettings.setConcurrency(originalConcurrency);
        for (final entry in originalOptions.entries) {
          await playback.setReadAloudPlaybackOption(entry.key, entry.value);
        }
      }
    },
  );

  test(
    'native export retains automatic voices introduced after the first chapter',
    () async {
      const secondText = '林雨又名小雨。小雨说：“你好。”';
      final playback = await launch(
        body: '前章没有对白。',
        nextBody: secondText,
        paused: true,
      );
      await until(() => playback.spokenText.isNotEmpty && !playback.loading);
      await saveSecondChapterAutomaticCast(secondText);
      await playback.prepareNativeBackground(autoplay: false);
      final plan = nativeState!['plan'] as String;
      final first =
          jsonDecode(await File('$plan/0.json').readAsString()) as Map;
      final second =
          jsonDecode(await File('$plan/1.json').readAsString()) as Map;
      final dialogue = (second['clips'] as List).singleWhere(
        (clip) => (clip['recipe']['text'] as String).contains('你好'),
      );
      expect(dialogue['recipe']['voice'], 'voice-lin');
      expect(
        (first['clips'] as List).any(
          (clip) => clip['recipe']['voice'] == 'voice-lin',
        ),
        isFalse,
      );
      final manifest =
          jsonDecode(await File('$plan/manifest.json').readAsString()) as Map;
      expect((manifest['chapters'] as List)[1]['sourceIndex'], 1);
    },
  );

  test(
    'native snapshot restore keeps cast origin with a partial source directory',
    () async {
      const firstText = '前章没有对白。';
      const secondText = '林雨又名小雨。小雨说：“你好。”';
      final first = await launch(
        body: firstText,
        nextBody: secondText,
        paused: true,
      );
      await until(() => first.spokenText.isNotEmpty && !first.loading);
      await saveSecondChapterAutomaticCast(secondText);
      await first.prepareNativeBackground(autoplay: false);
      final plan = nativeState!['plan'] as String;
      final second =
          jsonDecode(await File('$plan/1.json').readAsString()) as Map;
      final snapshot = Map<String, dynamic>.of(nativeState!)
        ..['chapter'] = 1
        ..['chapterId'] = '2'
        ..['text'] = second['text']
        ..['titleEnd'] = second['titleEnd']
        ..['pageRanges'] = second['pageRanges'];
      await first.close();
      nativeState = snapshot;
      final restored = SystemTtsPlayback(
        SystemTtsBook(
          bookId: 'file-book',
          title: '书',
          startIndex: 0,
          chapters: [Chapter(itemId: '1', title: '', volumeName: '')],
          initialContent: ChapterContent.fromPlainText(firstText),
          historyStore: MemoryReaderStore(),
        ),
        beforePlay: () async {},
        onStop: () {},
      );
      addTearDown(restored.close);
      restored.start(paused: true);
      await until(() => restored.nativeBackground && restored.roles != null);
      expect(restored.roles!.position, (chapter: 1, base: 0));
      expect(restored.roles!.voices['林雨'], 'voice-lin');
      expect(restored.roles!.speakerHints['小雨'], '林雨');
      expect(restored.wantPlay, isFalse);
    },
  );

  test(
    'native plans preserve actual pages and title prefixes across chapters',
    () async {
      final body = List.filled(12, '甲乙丙丁戊己庚辛壬癸，继续阅读这一段正文。').join();
      final playback = await launch(
        body: body,
        nextBody: body,
        title: '第一章',
        nextTitle: '第二章',
        paused: true,
      );
      final settings = playback.playbackSettings;
      final originalPage = settings.readByPage;
      final originalTitle = settings.skipChapterTitle;
      try {
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.readByPage,
          true,
        );
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.skipChapterTitle,
          true,
        );
        playback.updateReadAloudPageLayout(
          const ReadAloudPageLayout(
            viewport: Size(240, 220),
            scaler: TextScaler.noScaling,
            style: TextStyle(fontFamily: 'Ahem'),
            direction: TextDirection.ltr,
          ),
        );
        await playback.prepareNativeBackground(autoplay: false);
        final plan = nativeState!['plan'] as String;
        for (var index = 0; index < 2; index++) {
          final chapter =
              jsonDecode(await File('$plan/$index.json').readAsString()) as Map;
          expect(chapter['titleEnd'], 4);
          final pages = chapter['pageRanges'] as List;
          final clips = chapter['clips'] as List;
          expect(pages.length, greaterThan(1));
          expect(pages.first['start'], 4);
          expect(pages.last['end'], (chapter['text'] as String).length);
          expect(clips.first['start'], 0);
          expect(clips.first['end'], lessThanOrEqualTo(4));
          for (final page in pages) {
            expect(
              clips.any(
                (clip) =>
                    clip['start'] < page['end'] && clip['end'] > page['end'],
              ),
              false,
            );
          }
        }
        expect(nativeOptions!['readByPage'], true);
        expect(nativeOptions!['skipChapterTitle'], true);
        final oldPages = jsonEncode(nativeOptions!['pageRanges']);
        final previousConfigurations = nativeCalls
            .where((call) => call.method == 'nativeNarrationConfigure')
            .length;
        playback.updateReadAloudPageLayout(
          const ReadAloudPageLayout(
            viewport: Size(320, 450),
            scaler: TextScaler.noScaling,
            style: TextStyle(fontFamily: 'Ahem'),
            direction: TextDirection.ltr,
          ),
        );
        playback.updateReadAloudPageLayout(
          const ReadAloudPageLayout(
            viewport: Size(360, 500),
            scaler: TextScaler.noScaling,
            style: TextStyle(fontFamily: 'Ahem'),
            direction: TextDirection.ltr,
          ),
        );
        await until(() => jsonEncode(nativeOptions!['pageRanges']) != oldPages);
        expect(nativeOptions!['pageChapterId'], '1');
        expect(
          nativeCalls
              .where((call) => call.method == 'nativeNarrationConfigure')
              .length,
          previousConfigurations + 1,
        );
        expect(nativeOptions!['pageRanges'], [
          for (final page in playback.readAloudPageRanges)
            {'start': page.start, 'end': page.end},
        ]);
        expect(
          playback.updateReadAloudPageLayout(playback.readAloudPageLayout!),
          false,
        );
      } finally {
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.readByPage,
          originalPage,
        );
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.skipChapterTitle,
          originalTitle,
        );
      }
    },
  );

  test(
    'native listening without a rendered viewport keeps pages absent',
    () async {
      final playback = await launch(paused: true);
      final original = playback.playbackSettings.readByPage;
      try {
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.readByPage,
          true,
        );
        await playback.prepareNativeBackground(autoplay: false);
        final plan = nativeState!['plan'] as String;
        final chapter =
            jsonDecode(await File('$plan/0.json').readAsString()) as Map;
        expect(chapter['pageRanges'], isEmpty);
        expect(nativeOptions!['readByPage'], false);
      } finally {
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.readByPage,
          original,
        );
      }
    },
  );

  for (final httpVoice in [false, true]) {
    test(
      'native export shares advanced voice delivery for ${httpVoice ? 'HTTP' : 'system'} clips',
      () async {
        final voice = httpVoice
            ? const HttpTtsVoiceBinding('web').encode()
            : const SystemTtsVoiceBinding(
                engine: 'native.a',
                voice: 'role-a',
              ).encode();
        await ReadAloudVoiceParameterStore().write(
          jsonEncode([
            httpVoice ? 'http:web' : 'system:native.a',
            httpVoice ? '' : 'role-a',
          ]),
          const ReadAloudVoiceParameters(rate: 1.2, pitch: 1.1, gain: 1.7),
        );
        final playback = await launch(
          paused: true,
          body: '“你好。”',
          dialogue: voice,
        );
        await until(() => playback.roles != null && !playback.loading);
        final script = playback.roles!.draft();
        script.balance = true;
        script.deliveries[NarrationRoles.fallback] = const RoleDelivery(
          speed: .8,
          pitch: 1.2,
          volume: .6,
        );
        await playback.applyRoles(script);
        await playback.prepareNativeBackground(autoplay: false);
        final plan = nativeState!['plan'] as String;
        final chapter =
            jsonDecode(await File('$plan/0.json').readAsString()) as Map;
        final recipe =
            ((chapter['clips'] as List).single as Map)['recipe'] as Map;
        expect(
          recipe[httpVoice ? 'playbackRate' : 'rate'],
          closeTo(1.44, .0001),
        );
        expect(
          recipe[httpVoice ? 'playbackPitch' : 'pitch'],
          closeTo(1.32, .0001),
        );
        expect(recipe['voiceGain'], 1.7);
        expect(recipe['volume'], .6);
        expect(recipe['balance'], true);
        expect(recipe['thoughtRate'], closeTo(1.44, .0001));
      },
    );
  }

  test(
    'native export preserves storyboard thought kind independently of the live toggle',
    () async {
      final playback = await launch(
        paused: true,
        body: '我心想，明天会好吗。',
        dialogue: 'voice-b',
      );
      await until(() => playback.roles != null && !playback.loading);
      final script = playback.roles!.draft();
      await script.storyboardCache.save(script.source, {
        0: (
          kind: SpeechKind.thought,
          speaker: NarrationRoles.fallback,
          stage: null,
        ),
      });
      await script.reloadStoryboard();
      await playback.applyRoles(script);
      await playback.setThoughtEnabled(false);
      await playback.prepareNativeBackground(autoplay: false);
      final plan = nativeState!['plan'] as String;
      final chapter =
          jsonDecode(await File('$plan/0.json').readAsString()) as Map;
      expect((chapter['clips'] as List).first['recipe']['thought'], true);
      expect(nativeOptions!['thoughtEnabled'], false);
    },
  );

  test(
    'native export drops silent lines and preserves original highlight offsets',
    () async {
      final playback = await launch(paused: true, nextBody: '甲。\n……！！\n乙。');
      await until(() => playback.spokenText.isNotEmpty && !playback.loading);
      await playback.prepareNativeBackground();
      final plan = nativeState!['plan'] as String;
      final chapter =
          jsonDecode(await File('$plan/1.json').readAsString()) as Map;
      final clips = chapter['clips'] as List;
      expect(clips, hasLength(2));
      expect(clips.last['start'], (chapter['text'] as String).indexOf('乙'));
      expect(clips.last['recipe']['text'], '乙。');
    },
  );

  test(
    'native handoff inside a silent gap never replays the prior clip',
    () async {
      final playback = await launch(
        paused: true,
        body: '甲。\n……\n乙。',
        restoreCheckpoint: {'offset': 3},
      );
      await until(() => playback.spokenText.isNotEmpty && !playback.loading);
      await playback.prepareNativeBackground();
      final start = nativeCalls.lastWhere(
        (c) => c.method == 'nativeNarrationStart',
      );
      expect((start.arguments as Map)['clip'], 1);
    },
  );

  test(
    'native handoff exports future chapter recipes without pre-rendering audio',
    () async {
      final tts = await launch(paused: true, nextBody: '下一章。');
      await until(() => tts.spokenText.isNotEmpty && !tts.loading);
      await tts.prepareNativeBackground();
      expect(tts.nativeBackground, true);
      expect(tts.wantPlay, true);
      expect(synths, isEmpty);
      expect(players, isEmpty);
      final plan = nativeState!['plan'] as String;
      final next = jsonDecode(await File('$plan/1.json').readAsString()) as Map;
      expect(next['text'], '下一章。');
      expect((next['clips'] as List).first['recipe']['kind'], 'system');
      final stop = nativeCalls.indexWhere(
        (c) => c.method == 'stopListenForeground',
      );
      final start = nativeCalls.indexWhere(
        (c) => c.method == 'nativeNarrationStart',
      );
      expect(stop, greaterThanOrEqualTo(0));
      expect(stop, lessThan(start));
      await tts.pause();
      expect(tts.wantPlay, false);
      await tts.resume();
      expect(tts.wantPlay, true);
      expect(synths, isEmpty);
      await tts.close();
      expect(SystemTtsPlayback.diagnosticReport, contains('独立后台朗读'));
      expect(SystemTtsPlayback.diagnosticReport, isNot(contains(plan)));
    },
  );

  test(
    'background PCM script preserves its approved loopback request',
    () async {
      final source = LegadoHttpTtsRule.fromJson({
        'id': 'fixture',
        'name': 'fixture',
        'allowLocalTarget': true,
        'url': 'http://127.0.0.1:34567/',
        'script': '''
        function options(){return [{key:'voice',defaultValue:'plain'}]}
        function synthesize(text,voice,params,opts) {
          return {url:'/voice/'+opts.voice+'/'+text+'/'+params.speed,
                  stream:{pcm:{sampleRate:16000,channels:1,bitsPerSample:16}}};
        }
      ''',
      }).copyWith(scriptAllowed: true);
      final request = await LegadoTtsScript.backgroundRequest(
        source: source,
        settings: {
          'options': {'voice': 'spoken'},
        },
        clip: {
          'text': 'book',
          'scriptRate': 1.2,
          'scriptSource': 'fixture',
          'expression': {},
        },
        cancellation: BackendRequest(),
      );
      expect(request['url'], 'http://127.0.0.1:34567/voice/spoken/book/60');
      expect(request['allowLocalTarget'], true);
      expect(request['stream']['pcm']['sampleRate'], 16000);
    },
  );

  test(
    'background script resolves future clips at play time with the saved voice',
    () async {
      final rule = LegadoHttpTtsRule.fromJson({
        'id': 'scripted',
        'name': 'test',
        'base_url': 'https://speech.example.org/',
        'voices': [
          {'id': 'a', 'name': '甲'},
          {
            'id': 'b',
            'name': '乙',
            'gender': 'female',
            'language': 'zh-CN',
            'tags': ['清亮'],
            'extra': {'age_stage': 'teen'},
          },
        ],
        'selectedToneId': 'b',
        'script': '''
function options(){return [{key:"model",defaultValue:"standard"}];}
function synthesize(text,voice,params,opts,ctx) {
  if (text.indexOf("下一章") < 0) throw new Error("must not pre-render");
  return {url:"/play",body:{text:text,model:opts.model,voice:voice.id,speed:params.speed}};
}''',
      }).copyWith(scriptAllowed: true);
      await LegadoHttpTtsStore.instance.saveRule(rule, select: true);
      final playback = await launch(
        paused: true,
        nextBody: '下一章。',
        httpDefault: true,
      );
      await until(() => playback.spokenText.isNotEmpty && !playback.loading);
      final tone = const HttpTtsVoiceBinding('scripted', toneId: 'b').encode();
      expect(playback.castingSpeakers[tone]?.tags, ['清亮']);
      expect(
        (await playback.castingOptions(() => true))[tone],
        '乙 female zh-CN 少年 清亮',
      );
      await playback.prepareNativeBackground(autoplay: false);
      final plan = nativeState!['plan'] as String;
      final manifest =
          jsonDecode(await File('$plan/manifest.json').readAsString()) as Map;
      expect((manifest['httpSources'] as Map).keys, ['scripted']);
      final source = LegadoHttpTtsRule.fromJson(
        manifest['httpSources']['scripted'] as Map,
      );
      expect(source.scriptAllowed, false);
      final next = jsonDecode(await File('$plan/1.json').readAsString()) as Map;
      final clip = (next['clips'] as List).first['recipe'] as Map;
      expect(clip['scriptSource'], rule.id);
      expect(clip.containsKey('url'), false);
      expect(clip.containsKey('script'), false);
      Future<Map<String, dynamic>> resolve(LegadoHttpTtsRule current) =>
          LegadoTtsScript.backgroundRequest(
            source: current,
            clip: clip,
            settings: manifest['scriptSettings']['scripted'] as Map,
            cancellation: BackendRequest(),
          );
      await expectLater(resolve(source), throwsFormatException);
      final request = await resolve(source.copyWith(scriptAllowed: true));
      expect(request['url'], 'https://speech.example.org/play');
      final body =
          jsonDecode(utf8.decode(base64Decode(request['body'] as String)))
              as Map;
      expect(body['text'], '下一章。');
      expect(body['voice'], 'b');
      expect(body['model'], 'standard');
      expect(body['speed'], (50 * (clip['scriptRate'] as num)).round());
    },
  );

  test(
    'native chapter changes reload roles even when chapter text is identical',
    () async {
      final playback = await launch(
        paused: true,
        body: '相同正文。',
        nextBody: '相同正文。',
      );
      await playback.prepareNativeBackground(autoplay: false);
      expect(playback.roles?.chapterId, '1');
      nativeState!.addAll({'chapter': 1, 'chapterId': '2'});
      await until(
        () => playback.index == 1 && playback.roles?.chapterId == '2',
      );
      expect(playback.spokenText, '相同正文。');
    },
  );

  test(
    'native handoff copies the current cache file before carrying millisecond position',
    () async {
      final tts = await launch();
      await until(() => players.isNotEmpty && players.first.playWhenReady);
      players.first.emitPosition(const Duration(milliseconds: 2345));
      await tts.prepareNativeBackground();
      final started =
          nativeCalls
                  .lastWhere((c) => c.method == 'nativeNarrationStart')
                  .arguments
              as Map;
      expect(started['positionMs'], 2345);
      final chapter =
          jsonDecode(await File('${started['plan']}/0.json').readAsString())
              as Map;
      final key = (chapter['clips'] as List).first['key'];
      expect(
        await File('${directory.path}/native-audio/$key').readAsBytes(),
        ttsWave(),
      );
    },
  );

  test('native role refresh keeps a pause made during persistence', () async {
    final tts = await launch(paused: true, nextBody: '下一章。');
    await until(() => tts.spokenText.isNotEmpty && !tts.loading);
    await tts.prepareNativeBackground();
    final draft = tts.roles!.draft();
    final prefs = await SharedPreferences.getInstance();
    final original = SharedPreferencesStorePlatform.instance;
    final writes = _RoleWriteGate({
      for (final key in prefs.getKeys()) 'flutter.$key': prefs.get(key)!,
    });
    SharedPreferencesStorePlatform.instance = writes;
    addTearDown(() => SharedPreferencesStorePlatform.instance = original);
    final changing = tts.applyRoles(draft);
    await writes.started.future;
    await tts.pause();
    writes.release.complete();
    await changing;
    expect(tts.roles, same(draft));
    expect(tts.nativeBackground, isTrue);
    expect(tts.wantPlay, isFalse);
    expect(nativeState!['wantPlay'], isFalse);
    final restarted = nativeCalls.lastWhere(
      (call) => call.method == 'nativeNarrationStart',
    );
    expect((restarted.arguments as Map)['autoplay'], isFalse);
  });

  test(
    'native role refresh cannot restore a chapter changed during persistence',
    () async {
      final tts = await launch(paused: true, nextBody: '下一章。');
      await until(() => tts.spokenText.isNotEmpty && !tts.loading);
      await tts.prepareNativeBackground();
      final draft = tts.roles!.draft();
      final owner = nativeState!['owner'];
      final starts = nativeCalls
          .where((call) => call.method == 'nativeNarrationStart')
          .length;
      final prefs = await SharedPreferences.getInstance();
      final original = SharedPreferencesStorePlatform.instance;
      final writes = _RoleWriteGate({
        for (final key in prefs.getKeys()) 'flutter.$key': prefs.get(key)!,
      });
      SharedPreferencesStorePlatform.instance = writes;
      addTearDown(() => SharedPreferencesStorePlatform.instance = original);
      final changing = tts.applyRoles(draft);
      await writes.started.future;
      nativeState!.addAll({
        'chapterId': '2',
        'chapter': 1,
        'text': '下一章。',
        'start': 0,
        'end': 4,
      });
      await tts.pause();
      expect(tts.roles!.chapterId, '2');
      writes.release.complete();
      await changing;
      expect(tts.roles!.chapterId, '2');
      expect(tts.roles, isNot(same(draft)));
      expect(tts.index, 1);
      expect(tts.spokenText, '下一章。');
      expect(tts.nativeBackground, isTrue);
      expect(nativeState!['owner'], owner);
      expect(
        nativeCalls.where((call) => call.method == 'nativeNarrationStart'),
        hasLength(starts),
      );
      expect(
        nativeCalls.where(
          (call) =>
              call.method == 'nativeNarrationCommand' &&
              (call.arguments as Map)['action'] == 'stop',
        ),
        isEmpty,
      );
    },
  );

  test('native handoff discards the time offset of a truncated file', () async {
    final tts = await launch(body: '甲。');
    await until(() => players.isNotEmpty && players.first.playWhenReady);
    players.first.emitPosition(const Duration(milliseconds: 2345));
    await tts.pause();
    final folder = bookCache();
    final clip =
        (await folder.list().where((f) => f.path.endsWith('.wav')).first)
            as File;
    await clip.writeAsBytes([1, 2]);
    await tts.prepareNativeBackground();
    final start = nativeCalls.lastWhere(
      (c) => c.method == 'nativeNarrationStart',
    );
    expect((start.arguments as Map)['positionMs'], 0);
    expect(Directory('${directory.path}/native-audio').listSync(), isEmpty);
  });

  test(
    'cold native restore remains paused and resumes its saved chapter and milliseconds',
    () async {
      final first = await launch(paused: true, nextBody: '第二章。');
      await until(() => first.spokenText.isNotEmpty && !first.loading);
      await first.prepareNativeBackground();
      final plan = nativeState!['plan'] as String;
      await first.close();
      await File(
        '$plan/position.json',
      ).writeAsString(jsonEncode({'chapter': 1, 'clip': 0, 'positionMs': 765}));
      final before = nativeCalls.length;
      final restored = await launch(
        paused: true,
        restoreCheckpoint: {'nativePlan': plan},
      );
      await until(
        () => restored.nativeBackground && restored.spokenText == '第二章。',
      );
      expect(restored.wantPlay, false);
      expect(
        nativeCalls
            .skip(before)
            .where((c) => c.method == 'nativeNarrationStart'),
        isEmpty,
      );
      await restored.resume();
      final started =
          nativeCalls
                  .lastWhere((c) => c.method == 'nativeNarrationStart')
                  .arguments
              as Map;
      expect(started['chapter'], 1);
      expect(started['positionMs'], 765);
    },
  );

  test(
    'manual resume starts a dormant plan exactly once at its saved milliseconds',
    () async {
      final first = await launch(paused: true, nextBody: '第二章。');
      await until(() => first.spokenText.isNotEmpty && !first.loading);
      await first.prepareNativeBackground();
      final plan = nativeState!['plan'] as String;
      await first.close();
      await File(
        '$plan/position.json',
      ).writeAsString(jsonEncode({'chapter': 1, 'clip': 0, 'positionMs': 765}));
      nativeCalls.clear();
      final restored = await launch(restoreCheckpoint: {'nativePlan': plan});
      await until(
        () =>
            restored.nativeBackground &&
            restored.wantPlay &&
            nativeState != null &&
            restored.spokenText == '第二章。',
      );
      final start =
          nativeCalls
                  .where((c) => c.method == 'nativeNarrationStart')
                  .single
                  .arguments
              as Map;
      expect(start['chapter'], 1);
      expect(start['positionMs'], 765);
      expect(nativeState!['wantPlay'], true);
    },
  );

  for (final playing in [false, true]) {
    test(
      'live reconnect preserves playing=$playing and releases stale controls on replacement',
      () async {
        final first = await launch(paused: true);
        await until(() => first.spokenText.isNotEmpty && !first.loading);
        await first.prepareNativeBackground();
        final live = Map<String, dynamic>.of(nativeState!)
          ..['wantPlay'] = playing;
        await first.close();
        nativeState = live;
        nativeCalls.clear();
        var stops = 0;
        final restored = await launch(
          paused: true,
          onStop: () => stops++,
          restoreCheckpoint: {
            'nativePlan': live['plan'],
            'nativeActive': true,
            'nativeOwner': live['owner'],
            'bookId': live['bookId'],
          },
        );
        await until(
          () =>
              restored.nativeBackground &&
              restored.spokenText.isNotEmpty &&
              restored.wantPlay == playing,
        );
        expect(
          nativeCalls.where(
            (c) =>
                c.method == 'nativeNarrationStart' ||
                c.method == 'nativeNarrationCommand',
          ),
          isEmpty,
        );
        nativeState = {...live, 'owner': 'new'};
        await until(() => stops == 1);
        await restored.close();
        expect(nativeState?['owner'], 'new');
        expect(restored.nativeBackground, isFalse);
      },
    );
  }

  test(
    'a failed automatic manifest read leaves live Android playback alone',
    () async {
      final path = '${directory.path}/missing-plan';
      nativeState = {
        'owner': 'live',
        'bookId': 'file-book',
        'plan': path,
        'wantPlay': true,
      };
      var retired = false;
      final playback = await launch(
        paused: true,
        onStop: () => retired = true,
        restoreCheckpoint: {
          'nativePlan': path,
          'nativeActive': true,
          'nativeOwner': 'live',
          'bookId': 'file-book',
        },
      );
      await until(() => retired);
      await playback.close();
      expect(nativeState?['wantPlay'], true);
      expect(
        nativeCalls.where(
          (c) =>
              c.method == 'nativeNarrationCommand' ||
              c.method == 'nativeNarrationStart',
        ),
        isEmpty,
      );
    },
  );

  for (final replaced in [true, false]) {
    test(
      'closing during attachment stops only the requested owner (replaced=$replaced)',
      () async {
        nativeState = {
          'owner': 'old',
          'bookId': 'file-book',
          'plan': 'old-plan',
        };
        snapshotGate = Completer<void>();
        final playback = await launch(
          paused: true,
          restoreCheckpoint: {
            'nativePlan': 'old-plan',
            'nativeActive': true,
            'nativeOwner': 'old',
            'bookId': 'file-book',
          },
        );
        await until(
          () => nativeCalls.any((c) => c.method == 'nativeNarrationSnapshot'),
        );
        if (replaced) nativeState!['owner'] = 'new';
        await playback.close();
        snapshotGate!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(nativeState?['owner'], replaced ? 'new' : null);
        expect(
          nativeCalls
              .where(
                (c) =>
                    c.method == 'nativeNarrationCommand' &&
                    (c.arguments as Map)['action'] == 'stop',
              )
              .single
              .arguments,
          containsPair('owner', 'old'),
        );
        expect(
          nativeCalls.where((c) => c.method == 'nativeNarrationStart'),
          isEmpty,
        );
      },
    );
  }

  test('cancelled chapter export never starts native playback', () async {
    final gate = Completer<String>();
    final tts = await launch(paused: true, nextBody: 'next');
    await until(() => tts.spokenText.isNotEmpty && !tts.loading);
    // Pause already loaded the current chapter; block the future chapter loader.
    final blocked = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'cancel-book',
        title: 'cancel',
        startIndex: 0,
        chapters: [
          Chapter(itemId: '1', title: '', volumeName: ''),
          Chapter(itemId: '2', title: '', volumeName: ''),
        ],
        initialContent: ChapterContent.fromPlainText('第一章。'),
        textLoader: (_) => gate.future,
        historyStore: MemoryReaderStore(),
      ),
      beforePlay: () async {},
      onStop: () {},
    );
    addTearDown(blocked.close);
    blocked.start(paused: true);
    await until(() => blocked.spokenText.isNotEmpty && !blocked.loading);
    final preparing = blocked.prepareNativeBackground();
    final assertion = expectLater(preparing, throwsStateError);
    await until(() => blocked.nativePreparationProgress == '已准备 1 / 2 章');
    blocked.cancelNativePreparation();
    gate.complete('第二章。');
    await assertion;
    expect(
      nativeCalls.where((c) => c.method == 'nativeNarrationStart'),
      isEmpty,
    );
    expect(blocked.nativeBackground, false);
  });

  test(
    'cancel during foreground readiness cancels the native start before audio adoption',
    () async {
      final tts = await launch(paused: true);
      await until(() => tts.spokenText.isNotEmpty && !tts.loading);
      nativeStartGate = Completer<bool>();
      final preparing = tts.prepareNativeBackground();
      final assertion = expectLater(
        preparing,
        throwsA(isA<PlatformException>()),
      );
      await until(
        () => nativeCalls.any((c) => c.method == 'nativeNarrationStart'),
      );
      tts.cancelNativePreparation();
      await assertion;
      expect(nativeState, isNull);
      expect(tts.nativeBackground, false);
      expect(
        nativeCalls.any((c) => c.method == 'nativeNarrationCancelStart'),
        true,
      );
    },
  );

  test(
    'a new Dart controller reconnects to native service without acquiring focus or synthesis',
    () async {
      final first = await launch(paused: true, nextBody: '第二章。');
      await until(() => first.spokenText.isNotEmpty && !first.loading);
      await first.prepareNativeBackground();
      final before = nativeCalls.length;
      final next = await launch(paused: true);
      await until(() => next.nativeBackground);
      expect(next.wantPlay, true);
      expect(next.spokenText, first.spokenText);
      expect(
        nativeCalls
            .skip(before)
            .where(
              (c) =>
                  c.method == 'requestNarrationFocus' ||
                  c.method == 'nativeNarrationStart',
            ),
        isEmpty,
      );
      expect(synths, isEmpty);
    },
  );

  for (final minutes in [true, false]) {
    for (final roles in [true, false]) {
      test(
        'native takeover and ${roles ? "roles" : "voice/rate"} rebuild retain ${minutes ? "remaining minutes" : "chapter target"}',
        () async {
          final tts = await launch(
            paused: true,
            nextBody: '第二章。',
            clock: PlaybackClock(readLocal: () => nativeTime),
          );
          await until(() => tts.spokenText.isNotEmpty && !tts.loading);
          tts.setSleepTimer(
            minutes
                ? const SleepTimerChoice.minutes(15)
                : const SleepTimerChoice.chapters(2),
          );
          nativeTime = 120000;
          await tts.prepareNativeBackground();
          Map startArgs() =>
              nativeCalls
                      .lastWhere((c) => c.method == 'nativeNarrationStart')
                      .arguments
                  as Map;
          expect(startArgs()['sleepRemainingMs'], minutes ? 780000 : null);
          expect(startArgs()['sleepChapter'], minutes ? -1 : 2);
          await tts.pause();
          expect(tts.hasSleepTimer, true);
          nativeTime += 60000;
          if (roles) {
            await tts.applyRoles(tts.roles!.draft()..enabled = true);
          } else {
            await tts.applyPreferences(
              const SystemTtsPreferences(
                engine: 'native.a',
                voice: 'voice-b',
                rate: 1.25,
              ),
            );
          }
          expect(startArgs()['sleepRemainingMs'], minutes ? 720000 : null);
          expect(startArgs()['sleepChapter'], minutes ? -1 : 2);
          await tts.pause();
          expect(tts.hasSleepTimer, true);
          if (minutes) {
            expect(tts.sleepRemaining, const Duration(minutes: 12));
          } else {
            expect(tts.sleepChoice.chapters, 2);
          }
        },
      );
    }

    test(
      'cold native restore applies a newly selected ${minutes ? "minute" : "chapter"} timer before play',
      () async {
        final first = await launch(paused: true, nextBody: '第二章。');
        await until(() => first.spokenText.isNotEmpty && !first.loading);
        await first.prepareNativeBackground();
        final plan = nativeState!['plan'] as String;
        await first.close();
        await File('$plan/position.json').writeAsString(
          jsonEncode({'chapter': 1, 'clip': 0, 'positionMs': 765}),
        );
        final restored = await launch(
          paused: true,
          restoreCheckpoint: {'nativePlan': plan},
          clock: PlaybackClock(readLocal: () => nativeTime),
        );
        await until(
          () => restored.nativeBackground && restored.spokenText == '第二章。',
        );
        final before = nativeCalls.length;
        restored.setSleepTimer(
          minutes
              ? const SleepTimerChoice.minutes(15)
              : const SleepTimerChoice.endOfChapter(),
        );
        nativeTime = 30000;
        expect(
          nativeCalls
              .skip(before)
              .where((c) => c.method == 'nativeNarrationStart'),
          isEmpty,
        );
        await restored.resume();
        final args =
            nativeCalls
                    .lastWhere((c) => c.method == 'nativeNarrationStart')
                    .arguments
                as Map;
        expect(args['sleepRemainingMs'], minutes ? 870000 : null);
        expect(args['sleepChapter'], minutes ? -1 : 2);
        expect(restored.hasSleepTimer, true);
      },
    );

    test(
      'reconnected native UI reads ${minutes ? "remaining time" : "remaining chapters"} without resetting it',
      () async {
        final first = await launch(
          paused: true,
          nextBody: '第二章。',
          clock: PlaybackClock(readLocal: () => nativeTime),
        );
        await until(() => first.spokenText.isNotEmpty && !first.loading);
        await first.prepareNativeBackground();
        first.setSleepTimer(
          minutes
              ? const SleepTimerChoice.minutes(15)
              : const SleepTimerChoice.chapters(2),
        );
        await until(
          () => nativeCalls.any(
            (c) =>
                c.method == 'nativeNarrationCommand' &&
                (c.arguments as Map)['action'] == 'sleep',
          ),
        );
        nativeTime = 180000;
        if (!minutes) {
          nativeState!['chapter'] = 1;
          nativeState!['chapterId'] = '2';
        }
        final before = nativeCalls.length;
        final next = await launch(
          paused: true,
          clock: PlaybackClock(readLocal: () => nativeTime + 10000),
        );
        await until(() => next.nativeBackground && next.hasSleepTimer);
        if (minutes) {
          expect(next.sleepRemaining, const Duration(minutes: 12));
        } else {
          expect(next.sleepChoice.chapters, 1);
        }
        expect(
          nativeCalls
              .skip(before)
              .where(
                (c) =>
                    c.method == 'nativeNarrationStart' ||
                    c.method == 'nativeNarrationCommand' &&
                        (c.arguments as Map)['action'] == 'sleep',
              ),
          isEmpty,
        );
      },
    );
  }

  test(
    'timer changed during native readiness wins over startup snapshot',
    () async {
      final tts = await launch(
        paused: true,
        clock: PlaybackClock(readLocal: () => nativeTime),
      );
      await until(() => tts.spokenText.isNotEmpty && !tts.loading);
      tts.setSleepTimer(const SleepTimerChoice.minutes(15));
      nativeStartGate = Completer<bool>();
      final preparing = tts.prepareNativeBackground();
      await until(
        () => nativeCalls.any((c) => c.method == 'nativeNarrationStart'),
      );
      tts.setSleepTimer(const SleepTimerChoice.endOfChapter());
      nativeStartGate!.complete(true);
      await preparing;
      await tts.pause();
      expect(tts.sleepChoice, const SleepTimerChoice.endOfChapter());
      expect(nativeState!['sleepChapter'], 1);
      expect(nativeSleepDeadline, isNull);
    },
  );

  test('sleep expiring during native readiness prevents autoplay', () async {
    final tts = await launch(
      paused: true,
      clock: PlaybackClock(readLocal: () => nativeTime),
    );
    await until(() => tts.spokenText.isNotEmpty && !tts.loading);
    tts.setSleepTimer(const SleepTimerChoice.minutes(1));
    nativeStartGate = Completer<bool>();
    final preparing = tts.prepareNativeBackground();
    await until(
      () => nativeCalls.any((c) => c.method == 'nativeNarrationStart'),
    );
    nativeTime += 61000;
    nativeStartGate!.complete(true);
    await preparing;
    expect(nativeState!['wantPlay'], false);
    expect(tts.wantPlay, false);
    await tts.pause();
    expect(tts.hasSleepTimer, false);
  });

  test(
    'cold restore stays paused and resumes the same clip at exact milliseconds',
    () async {
      final checkpoints = NarrationCheckpointStore(
        directory: () async => Directory('${directory.path}/checkpoint'),
      );
      final original = await launch(checkpointStore: checkpoints);
      await until(() => players.isNotEmpty && players.first.playing);
      players.first.emitPosition(const Duration(milliseconds: 1379));
      await original.pause();
      final saved = await checkpoints.load();
      expect(saved?['clipPositionMs'], 1379);
      await original.close();
      final count = players.length;
      await const SystemTtsPreferences(
        engine: 'native.b',
        voice: 'voice-b',
        rate: 2,
      ).save();
      nativeCalls.clear();
      final restored = await launch(
        checkpointStore: checkpoints,
        restoreCheckpoint: saved,
        paused: true,
      );
      await until(() => !restored.loading && restored.spokenText.isNotEmpty);
      expect(restored.wantPlay, isFalse);
      expect(players.length, count);
      expect(
        nativeCalls.where(
          (c) =>
              c.method == 'startListenForeground' ||
              c.method == 'requestNarrationFocus',
        ),
        isEmpty,
      );
      expect((await checkpoints.load())?['clipPositionMs'], 1379);
      await restored.resume();
      await until(() => players.length > count && players.last.playing);
      expect(players.last.createdStartMs, [1379]);
      await restored.pause();
      final resumedCount = players.length;
      await restored.resume();
      await until(() => players.length > resumedCount && players.last.playing);
      expect(restored.rate, 1.5);
      expect(synths.where((s) => s['engine'] == 'native.b'), isEmpty);
    },
  );

  test('slow checkpoint storage cannot delay pause or close', () async {
    final disk = Completer<Directory>();
    final checkpoints = NarrationCheckpointStore(directory: () => disk.future);
    final playback = await launch(checkpointStore: checkpoints);
    await until(() => players.isNotEmpty && players.first.playing);
    await playback.pause().timeout(const Duration(seconds: 1));
    await playback.close().timeout(const Duration(seconds: 1));
    expect(playback.closed, isTrue);
    expect(players.first.disposed, isTrue);
    disk.complete(Directory('${directory.path}/slow-checkpoint'));
    expect(await checkpoints.load(), isNotNull);
  });

  test(
    'changed audio identity rejects a checkpoint millisecond offset',
    () async {
      final checkpoints = NarrationCheckpointStore(
        directory: () async => Directory('${directory.path}/checkpoint'),
      );
      final original = await launch(checkpointStore: checkpoints);
      await until(() => players.isNotEmpty && players.first.playing);
      players.first.emitPosition(const Duration(milliseconds: 1234));
      await original.pause();
      final saved = (await checkpoints.load())!..['clipKey'] = 'obsolete.wav';
      await original.close();
      final count = players.length;
      await launch(restoreCheckpoint: saved);
      await until(() => players.length > count && players.last.playing);
      expect(players.last.createdStartMs, isEmpty);
    },
  );

  test(
    'foreground loading precedes synthesis and pause clears play intent',
    () async {
      final notices = <Map>[];
      final gate = Completer<void>();
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'requestNarrationFocus') return true;
          if (call.method == 'startListenForeground') {
            notices.add(call.arguments as Map);
            if (!gate.isCompleted) await gate.future;
          }
          return null;
        },
      );
      final playback = await launch();
      await until(() => notices.isNotEmpty);
      expect(notices.last['playWhenReady'], isTrue);
      expect(notices.last['playing'], isFalse);
      expect(synths, isEmpty);
      gate.complete();
      await until(() => players.isNotEmpty && players.first.playing);
      await playback.pause();
      await until(() => notices.last['playWhenReady'] == false);
      expect(notices.last['playing'], isFalse);
    },
  );

  test('segment and chapter handoff retain foreground play intent', () async {
    final notices = <Map>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/native_player'),
      (call) async {
        if (call.method == 'requestNarrationFocus') return true;
        if (call.method == 'startListenForeground') {
          notices.add(call.arguments as Map);
        }
        return null;
      },
    );
    await launch(body: '甲。乙。', nextBody: '丙。');
    await until(() => players.isNotEmpty && players.last.playing);
    players.last.emitCompleted();
    await until(() => players.length == 2 && players.last.playing);
    players.last.emitCompleted();
    await until(() => players.length == 3 && players.last.playing);
    expect(notices.where((n) => n['playing'] == false), isNotEmpty);
    expect(notices.every((n) => n['playWhenReady'] == true), isTrue);
  });

  test('background playback keeps one owner across a chapter change', () async {
    final playback = await launch(body: '甲。', nextBody: '乙。');
    await until(() => players.isNotEmpty && players.first.playing);
    final binding = TestWidgetsFlutterBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      players.first.emitCompleted();
      await until(() => players.length == 2 && players.last.playing);
      final notices = nativeCalls
          .where((c) => c.method == 'startListenForeground')
          .map((c) => c.arguments as Map)
          .toList();
      expect(notices.map((n) => n['owner']).toSet(), hasLength(1));
      expect(
        notices.map((n) => n['chapterId']).toSet(),
        containsAll(['1', '2']),
      );
      expect(notices.every((n) => n['playWhenReady'] == true), isTrue);
      expect(
        nativeCalls.where((c) => c.method == 'stopListenForeground'),
        isEmpty,
      );
      expect(playback.index, 1);
      expect(playback.wantPlay, isTrue);
    } finally {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  });

  test('disabling background playback retires an opening chapter', () async {
    final playback = await launch(body: '甲。', nextBody: '乙。');
    await until(() => players.isNotEmpty && players.first.playing);
    final gate = createGate = Completer<void>();
    final binding = TestWidgetsFlutterBinding.instance;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    try {
      players.first.emitCompleted();
      await until(() => players.length == 2);
      await AudioPreferences.instance.setBackgroundPlayback(false);
      await until(() => !playback.wantPlay && players[1].disposed);
      await until(
        () => nativeCalls.any((c) => c.method == 'stopListenForeground'),
      );
    } finally {
      createGate = null;
      gate.complete();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await Future<void>.delayed(Duration.zero);
    expect(playback.wantPlay, isFalse);
    expect(players[1].calls, isNot(contains('play')));
    expect(players, hasLength(2));
  });

  test(
    'initial chapter request has foreground ownership before it loads',
    () async {
      final notices = <Map>[];
      final content = Completer<String>();
      var requested = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'requestNarrationFocus') return true;
          if (call.method == 'startListenForeground') {
            notices.add(call.arguments as Map);
          }
          return null;
        },
      );
      final playback = await launch(
        firstLoader: () {
          requested = true;
          expect(notices, isNotEmpty);
          expect(notices.last['playWhenReady'], isTrue);
          expect(notices.last['playing'], isFalse);
          return content.future;
        },
      );
      await until(() => requested);
      await playback.pause();
      await until(() => notices.last['playWhenReady'] == false);
      content.complete('甲。');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(synths, isEmpty);
      expect(players, isEmpty);
    },
  );

  test(
    'synthesis failure clears foreground play intent and close stops service',
    () async {
      final notices = <Map>[];
      var stopped = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'requestNarrationFocus') return true;
          if (call.method == 'startListenForeground') {
            notices.add(call.arguments as Map);
          }
          if (call.method == 'stopListenForeground') stopped = true;
          return null;
        },
      );
      await NarrationMode.file.save();
      failSynthesis = true;
      final playback = await launch();
      await until(() => playback.error != null);
      await until(
        () => notices.isNotEmpty && notices.last['playWhenReady'] == false,
      );
      expect(notices.last['playing'], isFalse);
      await playback.close();
      expect(stopped, isTrue);
    },
  );

  Future<void> focusEvent(String action, {String? owner}) async {
    final current = nativeCalls.lastWhere(
      (c) => c.method == 'requestNarrationFocus',
    );
    final done = Completer<void>();
    messenger.handlePlatformMessage(
      'fqapp/native_player',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('onNotificationAction', {
          'owner': owner ?? (current.arguments as Map)['owner'],
          'action': action,
        }),
      ),
      (_) => done.complete(),
    );
    await done.future;
  }

  test(
    'temporary focus loss cancels prefetch and resumes exact cached position',
    () async {
      blockText = '乙。';
      final playback = await launch();
      await until(
        () => players.isNotEmpty && players.first.playing && pending != null,
      );
      players.first.emitPosition(const Duration(milliseconds: 1379));
      await focusEvent('interruptionPause');
      await until(() => !playback.wantPlay && players.first.disposed);
      expect(pending!.isCompleted, isTrue);
      await until(
        () =>
            nativeCalls
                .where((c) => c.method == 'startListenForeground')
                .last
                .arguments['playWhenReady'] ==
            false,
      );
      expect(
        nativeCalls.where((c) => c.method == 'releaseNarrationFocus'),
        isEmpty,
      );
      blockText = null;
      final firstClipCount = synths.where((s) => s['text'] == '甲。').length;
      await focusEvent('interruptionResume');
      await until(() => players.length == 2 && players.last.playing);
      expect(players.last.createdStartMs, [1379]);
      expect(synths.where((s) => s['text'] == '甲。').length, firstClipCount);
    },
  );

  Future<void> serviceStopped({String? owner, int? revision}) async {
    final args =
        nativeCalls
                .lastWhere((c) => c.method == 'startListenForeground')
                .arguments
            as Map;
    final done = Completer<void>();
    messenger.handlePlatformMessage(
      'fqapp/native_player',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('onNotificationAction', {
          'owner': owner ?? args['owner'],
          'clientRevision': revision ?? args['clientRevision'],
          'action': 'serviceStopped',
        }),
      ),
      (_) => done.complete(),
    );
    await done.future;
  }

  test(
    'service exit closes playback and cancels prefetch with no UI callback',
    () async {
      blockText = '乙。';
      final playback = await launch();
      await until(
        () => players.isNotEmpty && players.first.playing && pending != null,
      );
      await serviceStopped();
      await until(() => playback.closed);
      await playback.close();
      expect(playback.closed, isTrue);
      expect(playback.wantPlay, isFalse);
      expect(players.first.disposed, isTrue);
      expect(pending!.isCompleted, isTrue);
      expect(
        nativeCalls.where((c) => c.method == 'releaseNarrationFocus'),
        isNotEmpty,
      );
      final count = players.length;
      await focusEvent('interruptionResume');
      await serviceStopped();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(players.length, count);
    },
  );

  for (final text in ['甲。', '乙。']) {
    test(
      'service exit cancels HTTP request for $text and rejects late audio',
      () async {
        http.blockText = text;
        final playback = await launch(httpDefault: true);
        await until(() => http.pendingRequest != null);
        await serviceStopped();
        await until(() => playback.closed && http.pendingRequest!.isCancelled);
        http.release.complete();
        await playback.close();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(players.every((p) => p.disposed), isTrue);
        expect(playback.wantPlay, isFalse);
      },
    );
  }

  test(
    'service exit cancels synthesis before a slow focus release completes',
    () async {
      blockText = '甲。';
      final playback = await launch();
      await until(() => pending != null);
      final release = Completer<void>();
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          nativeCalls.add(call);
          if (call.method == 'releaseNarrationFocus') await release.future;
          return null;
        },
      );
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      await serviceStopped();
      await until(() => playback.closed && pending!.isCompleted);
      expect(players, isEmpty);
      release.complete();
      await playback.close();
    },
  );

  test(
    'stale service exit cannot close a newer notification or owner',
    () async {
      final playback = await launch();
      await until(() => players.isNotEmpty && players.first.playing);
      await serviceStopped(owner: 'retired-owner');
      await serviceStopped(revision: -1);
      expect(playback.closed, isFalse);
      expect(players.first.playing, isTrue);
      await serviceStopped();
      await until(() => playback.closed);
    },
  );

  test(
    'service exit during chapter loading rejects the late chapter result',
    () async {
      final chapter = Completer<String>();
      var loading = false;
      final playback = await launch(
        firstLoader: () {
          loading = true;
          return chapter.future;
        },
      );
      await until(
        () =>
            loading &&
            nativeCalls.any((c) => c.method == 'startListenForeground'),
      );
      await serviceStopped();
      await until(() => playback.closed);
      chapter.complete('下一章。');
      await playback.close();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(players, isEmpty);
      expect(synths, isEmpty);
    },
  );

  test('service exit while paused still closes the session', () async {
    final playback = await launch();
    await until(() => players.isNotEmpty && players.first.playing);
    await playback.pause();
    await serviceStopped();
    await until(() => playback.closed);
  });

  test(
    'manual pause during interruption prevents gain from restarting speech',
    () async {
      final playback = await launch();
      await until(() => players.isNotEmpty && players.first.playing);
      await focusEvent('interruptionPause');
      await until(() => !playback.wantPlay && players.first.disposed);
      await playback.pause();
      await focusEvent('interruptionResume');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(playback.wantPlay, isFalse);
      expect(players.length, 1);
      expect(
        nativeCalls.where((c) => c.method == 'releaseNarrationFocus'),
        isNotEmpty,
      );
    },
  );

  test('focus gain waits for interrupted decoder release', () async {
    final playback = await launch();
    await until(() => players.isNotEmpty && players.first.playing);
    final release = players.first.releaseGate = Completer<void>();
    players.first.emitPosition(const Duration(milliseconds: 987));
    await focusEvent('interruptionPause');
    await focusEvent('interruptionResume');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(players.length, 1);
    release.complete();
    await until(() => players.length == 2 && players.last.playing);
    expect(playback.wantPlay, isTrue);
    expect(players.last.createdStartMs, [987]);
  });

  test(
    'earphone removal during synthesis cancels work and never auto resumes',
    () async {
      blockText = '甲。';
      final playback = await launch();
      await until(() => pending != null);
      await focusEvent('interruptionStop');
      await until(() => !playback.wantPlay && pending!.isCompleted);
      await focusEvent('interruptionResume');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(players, isEmpty);
      expect(playback.wantPlay, isFalse);
      expect(
        nativeCalls.where((c) => c.method == 'releaseNarrationFocus'),
        isNotEmpty,
      );
    },
  );

  test(
    'denied focus prevents synthesis and stale owner cannot pause playback',
    () async {
      focusGranted = false;
      final playback = await launch();
      await until(
        () => nativeCalls.any((c) => c.method == 'releaseNarrationFocus'),
      );
      expect(synths, isEmpty);
      expect(playback.wantPlay, isFalse);
      focusGranted = true;
      await playback.resume();
      await until(() => players.isNotEmpty && players.first.playing);
      await focusEvent('interruptionStop', owner: 'retired-owner');
      expect(playback.wantPlay, isTrue);
    },
  );

  test(
    'late gain cannot reacquire focus while another interruption is active',
    () async {
      final playback = await launch();
      await until(() => players.isNotEmpty && players.first.playing);
      await focusEvent('interruptionPause');
      await until(() => players.first.disposed);
      focusGranted = false;
      await focusEvent('interruptionResume');
      await until(
        () => nativeCalls.any(
          (c) =>
              c.method == 'requestNarrationFocus' &&
              c.arguments['resumeOnly'] == true,
        ),
      );
      await until(() => !playback.wantPlay);
      expect(
        nativeCalls.where((c) => c.method == 'releaseNarrationFocus'),
        isEmpty,
      );
      expect(players.length, 1);
      focusGranted = true;
      await focusEvent('interruptionResume');
      await until(() => players.length == 2 && players.last.playing);
    },
  );

  test(
    'noisy callback pauses file playback even without a foreground service',
    () async {
      await AudioPreferences.instance.setBackgroundPlayback(false);
      final playback = await launch();
      await until(() => players.isNotEmpty && players.first.playing);
      final done = Completer<void>();
      messenger.handlePlatformMessage(
        'fqapp/native_player',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onAudioBecomingNoisy'),
        ),
        (_) => done.complete(),
      );
      await done.future;
      await until(() => !playback.wantPlay && players.first.disposed);
      expect(
        nativeCalls.where((c) => c.method == 'releaseNarrationFocus'),
        isNotEmpty,
      );
    },
  );

  test(
    'focus loss during chapter decoder creation cannot start stale audio',
    () async {
      final playback = await launch(body: '甲。', nextBody: '乙。');
      await until(() => players.isNotEmpty && players.first.playing);
      final gate = createGate = Completer<void>();
      players.first.emitCompleted();
      await until(() => players.length == 2);
      await focusEvent('interruptionPause');
      await until(() => !playback.wantPlay && players[1].disposed);
      createGate = null;
      gate.complete();
      await focusEvent('interruptionResume');
      await until(() => players.length == 3 && players.last.playing);
      expect(players[1].calls.where((c) => c == 'play'), isEmpty);
      expect(playback.index, 1);
    },
  );

  test(
    'interruption during completed clip release keeps the next sentence boundary',
    () async {
      final playback = await launch(body: '甲。乙。');
      await until(() => players.isNotEmpty && players.first.playing);
      final release = players.first.releaseGate = Completer<void>();
      players.first.emitCompleted();
      await until(() => players.first.calls.contains('dispose'));
      await focusEvent('interruptionPause');
      expect(playback.spokenOffset, 2);
      release.complete();
      await focusEvent('interruptionResume');
      await until(() => players.length == 2 && players.last.playing);
      expect(playback.spokenOffset, 2);
    },
  );

  test(
    'whole preparation deadline covers handoff and permits a clean retry',
    () async {
      final handoff = Completer<void>();
      final playback = await launch(
        preparationTimeout: const Duration(milliseconds: 500),
        handoff: () => handoff.future,
      );
      await until(() => playback.error != null);
      expect(playback.wantPlay, isFalse);
      expect(synths, isEmpty);
      handoff.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(players, isEmpty);
      await playback.resume();
      await until(() => players.isNotEmpty && players.last.playing);
    },
  );

  test(
    'late foreground receipt cannot restart an expired preparation',
    () async {
      final ready = Completer<void>();
      var stopped = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'startListenForeground') await ready.future;
          if (call.method == 'stopListenForeground') stopped = true;
          if (call.method == 'requestNarrationFocus') return true;
          return null;
        },
      );
      final playback = await launch(
        preparationTimeout: const Duration(milliseconds: 500),
      );
      await until(() => playback.error != null && stopped);
      ready.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(synths, isEmpty);
      expect(playback.wantPlay, isFalse);
      expect(playback.loading, isFalse);
    },
  );

  test('foreground start rejection stops loading before synthesis', () async {
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/native_player'),
      (call) async {
        if (call.method == 'startListenForeground') {
          throw PlatformException(code: 'FOREGROUND_SERVICE_NOT_ALLOWED');
        }
        return null;
      },
    );
    final playback = await launch();
    await until(() => playback.error != null);
    expect(playback.wantPlay, isFalse);
    expect(playback.loading, isFalse);
    expect(synths, isEmpty);
  });

  test(
    'preparation timeout cancels a pending decoder and ignores late creation',
    () async {
      final gate = createGate = Completer<void>();
      final playback = await launch(
        preparationTimeout: const Duration(milliseconds: 500),
      );
      await until(() => players.isNotEmpty);
      await until(() => playback.error != null && players.first.disposed);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(players.first.calls.contains('play'), isFalse);
      expect(playback.wantPlay, isFalse);
    },
  );

  test(
    'close does not wait for a foreground receipt that never arrives',
    () async {
      final ready = Completer<void>();
      var requested = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'startListenForeground') {
            requested = true;
            await ready.future;
          }
          return null;
        },
      );
      final playback = await launch();
      await until(() => requested);
      await playback.close().timeout(const Duration(seconds: 1));
      ready.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(synths, isEmpty);
      expect(playback.closed, isTrue);
    },
  );

  test(
    'sleep deadline follows monotonic elapsed time and expires once',
    () async {
      var elapsed = 0;
      final playback = await launch(
        clock: PlaybackClock(readLocal: () => elapsed),
      );
      await until(() => players.isNotEmpty && players.first.playing);
      playback.setSleepTimer(const SleepTimerChoice.minutes(1));
      elapsed = 20000;
      expect(playback.sleepRemaining, const Duration(seconds: 40));
      elapsed = 61000;
      await until(() => !playback.wantPlay);
      expect(playback.hasSleepTimer, isFalse);
      expect(
        nativeCalls.where((c) => c.method == 'releaseNarrationFocus').length,
        1,
      );
    },
  );

  test('successful playback cancels the preparation deadline', () async {
    final playback = await launch(
      preparationTimeout: const Duration(milliseconds: 500),
    );
    await until(() => players.isNotEmpty && players.last.playing);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(playback.error, isNull);
    expect(playback.wantPlay, isTrue);
  });

  test(
    'pause cancels preparation timeout while the foreground receipt is pending',
    () async {
      final ready = Completer<void>();
      var requested = false;
      var cancelled = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        (call) async {
          if (call.method == 'cancelListenForegroundStart') cancelled = true;
          if (call.method == 'startListenForeground') {
            requested = true;
            await ready.future;
          }
          return null;
        },
      );
      final playback = await launch(
        preparationTimeout: const Duration(milliseconds: 500),
      );
      await until(() => requested);
      await playback.pause();
      await until(() => cancelled);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(playback.error, isNull);
      ready.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(synths, isEmpty);
      expect(playback.wantPlay, isFalse);
    },
  );

  test(
    'transition deadline also covers release of the completed decoder',
    () async {
      // Keep real file I/O and player callbacks. Only advance the preparation
      // clock once we have observed which phase owns the deadline.
      const deadline = Duration(milliseconds: 500);
      final clock = FakeAsync();
      final playback = await runZoned(
        () => launch(body: '甲。乙。', preparationTimeout: deadline),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            if (duration != deadline) {
              return parent.createTimer(zone, duration, callback);
            }
            return clock.run(
              (_) => Timer(duration, zone.bindCallbackGuarded(callback)),
            );
          },
        ),
      );
      await until(() => players.isNotEmpty && players.first.playing);
      expect(playback.outputStarted, isTrue);
      clock.elapse(deadline);
      expect(
        playback.error,
        isNull,
        reason: 'first decoder is already playing',
      );
      final release = players.first.releaseGate = Completer<void>();
      try {
        players.first.emitCompleted();
        await until(() => players.first.calls.contains('dispose'));
        clock.elapse(const Duration(milliseconds: 499));
        expect(playback.error, isNull);
        expect(playback.wantPlay, isTrue);
        clock.elapse(const Duration(milliseconds: 1));
        expect(playback.error, contains('超时'));
        expect(playback.wantPlay, isFalse);
      } finally {
        release.complete();
      }
      await until(() => players.first.calls.contains('released'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(players.length, 1);
    },
  );

  test('overlapping preferences keep the latest default engine', () async {
    final playback = await launch(
      body: '甲。“你好。”乙。',
      httpDefault: true,
      dialogue: const SystemTtsVoiceBinding(voice: 'role-voice').encode(),
    );
    await until(
      () => players.isNotEmpty && players.first.playing && synths.isNotEmpty,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    engineGate = Completer<Map<String, Object>>();
    final older = playback.applyPreferences(
      const SystemTtsPreferences(engine: null, voice: 'voice-a', rate: 1.5),
    );
    await until(() => calls.any((c) => c.method == 'engines'));
    const latest = SystemTtsPreferences(
      engine: 'native.b',
      voice: 'voice-a',
      rate: 1.5,
    );
    await latest.save();
    await playback.applyPreferences(latest);
    engineGate!.complete({'defaultEngine': 'native.a'});
    await older;
    engineGate = null;
    players.first.emitCompleted();
    await until(() => players.length == 2 && players.last.playing);
    expect(
      synths.last['engine'],
      'native.b',
      reason: 'latest explicit engine must own subsequent system-role audio',
    );
  });

  test(
    'repeated default-engine changes only publish the latest query',
    () async {
      final playback = await launch(
        body: '甲。“你好。”乙。',
        httpDefault: true,
        dialogue: const SystemTtsVoiceBinding(voice: 'role-voice').encode(),
      );
      await until(
        () => players.isNotEmpty && players.first.playing && synths.isNotEmpty,
      );
      final oldGate = engineGate = Completer<Map<String, Object>>();
      final count = calls.where((c) => c.method == 'engines').length;
      const defaults = SystemTtsPreferences(voice: 'voice-a', rate: 1.5);
      final older = playback.applyPreferences(defaults);
      await until(
        () => calls.where((c) => c.method == 'engines').length > count,
      );
      final newGate = engineGate = Completer<Map<String, Object>>();
      final newer = playback.applyPreferences(defaults);
      await until(
        () => calls.where((c) => c.method == 'engines').length > count + 1,
      );
      newGate.complete({'defaultEngine': 'native.b'});
      await newer;
      oldGate.completeError(PlatformException(code: 'obsolete_query_failed'));
      await older;
      engineGate = null;
      players.first.emitCompleted();
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.last['engine'], 'native.b');
      expect(playback.error, isNull);
    },
  );

  for (final suffix in ['。', '。”」']) {
    test(
      'system file playback accepts sentence boundary punctuation $suffix',
      () async {
        final text = '${'甲' * 300}$suffix';
        final playback = await launch(body: text);
        await until(
          () =>
              playback.error != null ||
              players.isNotEmpty && players.first.playing,
        );
        expect(playback.error, isNull);
        expect(players.single.playing, isTrue);
        expect(synths.single['text'], text);
      },
    );
  }

  test(
    'Android default system voice synthesizes and prefetches files without speak',
    () async {
      final playback = await launch();
      await until(() => synths.length >= 3 && players.first.playing);
      expect(playback.usesSystemAudioFiles, isTrue);
      expect(synths.first['text'], '甲。');
      // Independent cache lookups can reach the synthesizer in either order.
      expect(
        synths.skip(1).map((a) => a['text']),
        unorderedEquals(['乙。', '丙。']),
      );
      expect(synths.first, containsPair('engine', 'native.a'));
      expect(synths.first, containsPair('voice', 'voice-a'));
      expect(synths.first, containsPair('rate', 1.5));
      expect(players.first.rate, 1);
      expect(
        calls.where((c) => c.method == 'speak' || c.method == 'initialize'),
        isEmpty,
      );
      players.first.emitCompleted();
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.where((a) => a['text'] == '乙。'), hasLength(1));
      expect(http.texts, isEmpty);
      await until(() => synths.length >= 4);
      expect(synths.last['text'], '丁。');
    },
  );

  test(
    'pause restores exact milliseconds and reuses cache through decoder creation',
    () async {
      final playback = await launch(body: '甲。');
      await until(() => players.isNotEmpty && players.first.playing);
      players.first.emitDuration(const Duration(seconds: 5));
      players.first.emitPosition(const Duration(milliseconds: 1739));
      await playback.pause();
      createGate = Completer<void>();
      final resuming = playback.resume();
      await until(() => players.length == 2);
      final pausing = playback.pause();
      createGate!.complete();
      await pausing;
      await resuming;
      createGate = null;
      await playback.resume();
      await until(() => players.length == 3 && players.last.playing);
      expect(players.last.createdStartMs, [1739]);
      expect(synths, hasLength(1));
    },
  );

  test(
    'pause cancels active prefetch and does not synthesize queued work',
    () async {
      blockText = '乙。';
      // Keep the third sentence queued while the second owns the only slot.
      final settings = ReadAloudCacheSettings();
      await settings.setConcurrency(1);
      final playback = await launch(cacheSettings: settings);
      await until(() => pending != null && players.first.playing);
      expect(settings.scheduler.pending, 1);
      await playback.pause();
      expect(settings.scheduler.pending, 0);
      await until(() => pending!.isCompleted);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(synths.map((a) => a['text']), ['甲。', '乙。']);
      expect(players, hasLength(1));
      expect(calls.any((c) => c.method == 'cancelFileSynthesis'), isTrue);
      blockText = null;
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.where((a) => a['text'] == '甲。'), hasLength(1));
    },
  );

  for (final httpDefault in [false, true]) {
    test(
      'mixed file playback keeps providers separate, HTTP default=$httpDefault',
      () async {
        await launch(
          body: '甲。“你好。”乙。',
          httpDefault: httpDefault,
          dialogue: httpDefault
              ? const SystemTtsVoiceBinding(
                  engine: 'native.b',
                  voice: 'voice-b',
                ).encode()
              : const HttpTtsVoiceBinding('web').encode(),
        );
        await until(() => players.isNotEmpty && players.first.playing);
        players.first.emitCompleted();
        await until(() => players.length == 2 && players.last.playing);
        players.last.emitCompleted();
        await until(() => players.length == 3 && players.last.playing);
        expect(http.texts, httpDefault ? ['甲。', '乙。'] : ['“你好。”']);
        expect(
          synths.map((a) => a['text']),
          httpDefault ? ['“你好。”'] : ['甲。', '乙。'],
        );
        if (httpDefault) expect(synths.single['engine'], 'native.b');
        expect(calls.where((c) => c.method == 'speak'), isEmpty);
      },
    );
  }

  for (final paused in [true, false]) {
    test('revalidate leased WAV before replay, paused=$paused', () async {
      final playback = await launch(body: paused ? '甲。' : '甲。乙。');
      await until(() => players.isNotEmpty && players.first.playing);
      if (paused) await playback.pause();
      final text = paused ? '甲。' : '乙。';
      final key = SystemTtsFileSynthesizer.key(
        text: text,
        engine: 'native.a',
        voice: 'voice-a',
        rate: 1.5,
        pitch: 1,
      );
      final file = File('${bookCache().path}/$key.wav');
      await until(file.existsSync);
      if (paused) {
        await file.writeAsBytes([1, 2, 3]);
        await playback.resume();
      } else {
        await file.delete();
        players.first.emitCompleted();
      }
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.where((item) => item['text'] == text), hasLength(2));
      expect(playback.error, isNull);
    });
  }

  test(
    'pitch changes invalidate paused audio; decoder failures regenerate cache',
    () async {
      final playback = await launch(body: '甲。');
      await until(() => players.isNotEmpty && players.first.playing);
      await playback.pause();
      await const SystemTtsPreferences(
        engine: 'native.a',
        voice: 'voice-a',
        rate: 1.5,
        pitch: 1.2,
      ).save();
      await playback.applyPreferences(
        const SystemTtsPreferences(
          engine: 'native.a',
          voice: 'voice-a',
          rate: 1.5,
          pitch: 1.2,
        ),
      );
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
      expect(synths, hasLength(2));
      expect(synths.last['pitch'], 1.2);
      players.last.errors.add(StateError('bad audio'));
      await until(() => !playback.wantPlay && players.last.disposed);
      expect(SystemTtsPlayback.diagnosticReport, contains('本机解码或播放失败'));
      await playback.resume();
      await until(() => players.length == 3 && players.last.playing);
      expect(synths, hasLength(3));
    },
  );

  test(
    'changing default engine while paused cannot reuse the old engine clip',
    () async {
      final playback = await launch(body: '甲。');
      await until(() => players.isNotEmpty && players.first.playing);
      await playback.pause();
      const prefs = SystemTtsPreferences(
        engine: 'native.b',
        voice: 'voice-b',
        rate: 1.5,
      );
      await prefs.save();
      await playback.applyPreferences(prefs);
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.map((a) => a['engine']), ['native.a', 'native.b']);
      expect(synths.last['voice'], 'voice-b');
    },
  );

  test(
    'next chapter system audio is prewarmed and reused on advance',
    () async {
      await launch(body: '甲。', nextBody: '乙。');
      final key = SystemTtsFileSynthesizer.key(
        text: '乙。',
        engine: 'native.a',
        voice: 'voice-a',
        rate: 1.5,
        pitch: 1,
      );
      await until(() => File('${bookCache().path}/$key.wav').existsSync());
      expect(File('${directory.path}/cache/$key.wav').existsSync(), isFalse);
      players.first.emitCompleted();
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.where((a) => a['text'] == '乙。'), hasLength(1));
    },
  );

  test(
    'system sample uses the same file provider and can be cancelled',
    () async {
      final playback = await launch(body: '甲。');
      await until(() => players.isNotEmpty && players.first.playing);
      final sampling = playback
          .sampleRole(
            const SystemTtsVoiceBinding(
              engine: 'native.b',
              voice: 'voice-b',
            ).encode(),
          )
          .catchError((Object _) {});
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.last['text'], '你好，这是我的声音。');
      expect(synths.last['engine'], 'native.b');
      expect(players.last.rate, 1);
      await playback.stopRoleSample();
      await sampling.catchError((Object _) {});
      expect(players.last.disposed, isTrue);
      expect(playback.wantPlay, isFalse);
      expect(calls.where((c) => c.method == 'speak'), isEmpty);
    },
  );

  test(
    'smart mode retries the same sentence directly only for this session',
    () async {
      failSynthesis = true;
      final playback = await launch();
      await until(() => calls.any((c) => c.method == 'speak'));
      expect(playback.error, isNull);
      expect(playback.usesSystemAudioFiles, isFalse);
      expect(playback.fallbackReason, isNotNull);
      final spoken = calls
          .where((c) => c.method == 'speak')
          .map((c) => (c.arguments as Map)['text']);
      expect(spoken.first, synths.first['text']);
      expect(spoken.where((t) => t == spoken.first), hasLength(1));
      expect(
        nativeCalls.any((c) => c.method == 'releaseNarrationFocus'),
        isTrue,
      );
      expect(await NarrationMode.load(), NarrationMode.smart);
      await playback.close();
    },
  );

  test('direct mode bypasses file synthesis and probing', () async {
    await NarrationMode.direct.save();
    final playback = await launch();
    await until(() => calls.any((c) => c.method == 'speak'));
    expect(synths, isEmpty);
    expect(calls.any((c) => c.method == 'fileSynthesisSupported'), isFalse);
    await playback.close();
  });

  test(
    'file-only mode never speaks system roles directly under HTTP',
    () async {
      fileSupported = false;
      await NarrationMode.file.save();
      final playback = await launch(
        body: '“你好。”',
        httpDefault: true,
        dialogue: const SystemTtsVoiceBinding(engine: 'native.b').encode(),
      );
      await until(() => playback.error != null);
      expect(calls.any((c) => c.method == 'speak'), isFalse);
      expect(http.texts, isEmpty);
    },
  );

  test('direct roles keep their delivery under an HTTP narrator', () async {
    await NarrationMode.direct.save();
    final playback = await launch(
      body: '“你好。”',
      httpDefault: true,
      dialogue: const SystemTtsVoiceBinding(engine: 'native.b').encode(),
    );
    await until(() => calls.any((c) => c.method == 'speak'));
    await playback.pause();
    final script = playback.roles!.draft();
    script.deliveries[NarrationRoles.fallback] = const RoleDelivery(
      speed: .8,
      pitch: 1.2,
      volume: .6,
    );
    await playback.applyRoles(script);
    await playback.resume();
    await until(() => calls.where((c) => c.method == 'speak').length == 2);
    final args = calls.lastWhere((c) => c.method == 'speak').arguments as Map;
    expect(args['roleVolume'], .6);
    expect(args['rolePitch'], 1.2);
    expect(http.texts, isEmpty);
  });

  for (final reason in [
    'not_ready',
    'speak_failed',
    'audio_focus',
    'tts_failed',
  ]) {
    test(
      'direct recovery is bounded and only for rejected jobs ($reason)',
      () async {
        await NarrationMode.direct.save();
        rejection = reason;
        rejected = 3;
        final playback = await launch(body: '甲。');
        await until(() => playback.error != null);
        final retries = reason == 'audio_focus' || reason == 'tts_failed'
            ? 0
            : 1;
        expect(playback.reconnections, retries);
        expect(
          calls.where((c) => c.method == 'initialize'),
          hasLength(1 + retries),
        );
        expect(calls.where((c) => c.method == 'speak'), hasLength(1 + retries));
      },
    );
  }

  test(
    'a drained role queue reconnects with flush and the accepted voice',
    () async {
      await NarrationMode.direct.save();
      final playback = await launch(body: '甲。“你好。”', dialogue: 'voice-b');
      final spoken = calls.where((c) => c.method == 'speak');
      await until(() => spoken.isNotEmpty);
      rejected = 1;
      await messenger.handlePlatformMessage(
        'fqapp/system_tts_events',
        const StandardMethodCodec().encodeSuccessEnvelope({
          'type': 'done',
          'id': (spoken.first.arguments as Map)['id'],
        }),
        (_) {},
      );
      await until(() => spoken.length == 3);
      expect((spoken.last.arguments as Map)['queue'], false);
      expect(
        (calls.lastWhere((c) => c.method == 'initialize').arguments
            as Map)['voice'],
        'voice-b',
      );
      expect(playback.reconnections, 1);
    },
  );

  test('reconnect restores the same voice and utterance', () async {
    await NarrationMode.direct.save();
    rejected = 1;
    final playback = await launch(body: '甲。');
    await until(() => calls.where((c) => c.method == 'speak').length == 2);
    for (final method in ['initialize', 'speak']) {
      final args = calls
          .where((c) => c.method == method)
          .map((c) => c.arguments);
      expect(args.last, args.first);
    }
    expect(playback.error, isNull);
  });

  test(
    'pause while MultiTTS reconnects cannot resume a stale utterance',
    () async {
      await NarrationMode.direct.save();
      rejected = 1;
      reconnect = Completer<int>();
      final playback = await launch(body: '甲。');
      await until(
        () => calls.where((c) => c.method == 'initialize').length == 2,
      );
      final paused = playback.pause();
      reconnect!.complete(4000);
      await paused;
      expect(playback.wantPlay, isFalse);
      expect(calls.where((c) => c.method == 'speak'), hasLength(1));
    },
  );

  test('cancelled native export keeps direct speech selected', () async {
    await NarrationMode.direct.save();
    final playback = await launch(body: '甲。');
    await until(() => calls.any((c) => c.method == 'speak'));
    nativeStartGate = Completer<bool>();
    final preparing = playback.prepareNativeBackground();
    await until(
      () => nativeCalls.any((c) => c.method == 'nativeNarrationStart'),
    );
    playback.cancelNativePreparation();
    await expectLater(preparing, throwsA(anything));
    expect(playback.nativeBackground, isFalse);
    expect(playback.usesSystemAudioFiles, isFalse);
    await playback.resume();
    await until(() => calls.where((c) => c.method == 'speak').length >= 2);
    expect(synths, isEmpty);
  });

  test(
    'diagnostics redact content and preserve the newer session after stale close',
    () async {
      final older = await launch(body: '机密原文甲。');
      await until(() => players.isNotEmpty && players.first.playing);
      failSynthesis = true;
      final newer = await launch(body: '机密原文乙。');
      await until(() => calls.any((c) => c.method == 'speak'));
      await older.close();
      final report = SystemTtsPlayback.diagnosticReport;
      expect(report, contains('系统直读'));
      expect(report, contains('系统语音合成失败'));
      for (final private in [
        '机密原文',
        'file-book',
        'voice-a',
        'native.a',
        directory.path,
      ]) {
        expect(report, isNot(contains(private)));
      }
      await newer.close();
      expect(SystemTtsPlayback.diagnosticReport, contains('closed'));
    },
  );

  test(
    'failed system synthesis pauses and never falls back to HTTP or direct speak',
    () async {
      await NarrationMode.file.save();
      failSynthesis = true;
      final playback = await launch(body: '甲。');
      await until(() => playback.error != null);
      expect(playback.wantPlay, isFalse);
      expect(players, isEmpty);
      expect(http.texts, isEmpty);
      expect(calls.where((c) => c.method == 'speak'), isEmpty);
      failSynthesis = false;
      await playback.resume();
      await until(() => players.isNotEmpty && players.first.playing);
    },
  );

  test(
    'role delivery applies rate and pitch once and preserves playback volume',
    () async {
      final playback = await launch(
        body: '“你好。”',
        dialogue: const SystemTtsVoiceBinding(
          engine: 'native.a',
          voice: 'voice-a',
        ).encode(),
      );
      await until(() => players.isNotEmpty && players.first.playing);
      await playback.pause();
      final script = playback.roles!.draft();
      script.deliveries[NarrationRoles.fallback] = const RoleDelivery(
        speed: .8,
        pitch: 1.2,
        volume: .6,
      );
      await playback.applyRoles(script);
      await playback.resume();
      await until(() => players.length == 2 && players.last.playing);
      expect(synths.last['rate'], closeTo(1.2, .0001));
      expect(synths.last['pitch'], 1.2);
      expect(players.last.rate, 1);
      expect(players.last.calls, contains('volume:0.6'));
    },
  );

  test(
    'PCM file balance attenuates loud speech without boosting quiet or unknown data',
    () {
      Uint8List wave(int value) {
        final bytes = Uint8List(44 + 3200);
        final data = ByteData.sublistView(bytes);
        bytes.setRange(0, 4, 'RIFF'.codeUnits);
        bytes.setRange(8, 12, 'WAVE'.codeUnits);
        bytes.setRange(12, 16, 'fmt '.codeUnits);
        data.setUint32(16, 16, Endian.little);
        data.setUint16(20, 1, Endian.little);
        data.setUint16(34, 16, Endian.little);
        bytes.setRange(36, 40, 'data'.codeUnits);
        data.setUint32(40, 3200, Endian.little);
        for (var i = 44; i < bytes.length; i += 2) {
          data.setInt16(i, value, Endian.little);
        }
        return bytes;
      }

      expect(systemTtsWavGain(wave(32767)), .35);
      expect(systemTtsWavGain(wave(1000)), 1);
      expect(systemTtsWavGain(Uint8List(100)), 1);
      expect(systemTtsWavGain(wave(32767).sublist(0, 45)), 1);
    },
  );

  test('file cache keys isolate engine voice rate pitch and text', () {
    String key({
      String engine = 'a',
      String voice = 'v',
      double rate = 1,
      double pitch = 1,
      String text = '甲',
    }) => SystemTtsFileSynthesizer.key(
      text: text,
      engine: engine,
      voice: voice,
      rate: rate,
      pitch: pitch,
    );
    expect({
      key(),
      key(engine: 'b'),
      key(voice: 'w'),
      key(rate: 2),
      key(pitch: 2),
      key(text: '乙'),
    }, hasLength(6));
  });
}

// close() requests cancellation without blocking playback on file cleanup.
// Track the full operation, including synthesis and its staging file.
class _TestCache extends LegadoHttpTtsCache {
  _TestCache({required super.directory});
  int active = 0;

  @override
  Future<HttpTtsCachedClip> obtain({
    required String key,
    required BackendRequest cancellation,
    required Future<LegadoHttpTtsAudio> Function() synthesize,
    String? bookId,
    void Function()? onHit,
    Future<bool> Function(File file)? validateFile,
    bool Function(Object error)? shouldRetry,
  }) {
    active++;
    return super
        .obtain(
          key: key,
          cancellation: cancellation,
          synthesize: synthesize,
          bookId: bookId,
          onHit: onHit,
          validateFile: validateFile,
          shouldRetry: shouldRetry,
        )
        .whenComplete(() {
          active--;
        });
  }
}

class _LoopbackOverrides extends HttpOverrides {}

class _Http extends LegadoHttpTtsSynthesizer {
  final texts = <String>[];
  String? blockText;
  BackendRequest? pendingRequest;
  final release = Completer<void>();
  @override
  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    texts.add(text);
    if (text == blockText) {
      pendingRequest = cancellation;
      await release.future;
    }
    return LegadoHttpTtsAudio(
      bytes: Uint8List.fromList([1, 2, 3]),
      contentType: 'audio/wav',
    );
  }
}

class _RoleWriteGate extends InMemorySharedPreferencesStore {
  _RoleWriteGate(super.values) : super.withData();
  final started = Completer<void>(), release = Completer<void>();
  bool _blocked = false;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (!_blocked && key.endsWith('tts_profiles_v1_file-book')) {
      _blocked = true;
      started.complete();
      await release.future;
    }
    return super.setValue(type, key, value);
  }
}
