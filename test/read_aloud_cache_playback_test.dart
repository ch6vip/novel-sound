import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/read_aloud_cache_log.dart';
import 'package:fqapp/services/read_aloud_cache_settings.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart' show MemoryReaderStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LegadoHttpTtsCache cache;
  late ReadAloudCacheSettings settings;
  late ReadAloudTaskLog log;
  late _ControlledSynthesis synth;
  late ControlledNativePlayer player;
  late SystemTtsPlayback playback;

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('read-aloud-flow-');
    cache = LegadoHttpTtsCache(directory: () async => directory);
    addTearDown(() async {
      await cache.trim();
      await directory.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    LegadoHttpTtsStore.instance.resetForTest();
    await AudioPreferences.instance.load();
    await LegadoHttpTtsStore.instance.load();
    settings = ReadAloudCacheSettings();
    log = ReadAloudTaskLog();
    addTearDown(settings.dispose);
    addTearDown(log.dispose);
    await settings.setConcurrency(1);
    synth = _ControlledSynthesis();
    player = ControlledNativePlayer();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['fqapp/system_tts', 'fqapp/native_player']) {
      final channel = MethodChannel(name);
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final rule = LegadoHttpTtsRule.fromJson({
      'id': 'flow',
      'name': 'test',
      'url': 'https://8.8.8.8/tts?t={{speakTextEncoded}}',
    });
    await LegadoHttpTtsStore.instance.saveRule(rule, select: true);
    playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'flow-book',
        title: 'test',
        startIndex: 0,
        chapters: [Chapter(itemId: '1', title: '', volumeName: '')],
        initialContent: ChapterContent.fromPlainText('甲。\n乙。\n丙。\n丁。'),
        historyStore: MemoryReaderStore(),
        localOnly: true,
      ),
      beforePlay: () async {},
      onStop: () {},
      httpRule: rule,
      httpCache: cache,
      httpPrewarmNextChapter: false,
      httpSynthesizer: synth,
      httpPlayerFactory: () => player,
      cacheSettings: settings,
      taskLog: log,
    );
    addTearDown(() async {
      synth.finishAll();
      await playback.close();
    });
    playback.start();
    await _until(() => player.isPlaying && synth.calls.length >= 2);
  });

  test(
    'saved concurrency controls live synthesis and buffer waits for contiguous audio',
    () async {
      expect(synth.calls.map((call) => call.text), ['甲。', '乙。']);
      expect(settings.scheduler.pending, 1);
      expect(playback.bufferedSpeechOffset, 2);
      await settings.setConcurrency(2);
      await _until(() => synth.calls.length == 3);
      expect(synth.calls.last.text, '丙。');
      synth.calls.last.response.complete();
      await _until(() => settings.scheduler.active == 1);
      expect(playback.bufferedSpeechOffset, 2);
      synth.calls[1].response.complete();
      await _until(() => playback.bufferedSpeechOffset == 8);
      expect((await playback.audioCacheUsage()).bookFiles, 3);
      expect(playback.wantPlay, isTrue);
      expect(player.isPlaying, isTrue);
    },
  );

  test(
    'clearing through the live session preserves paused audio and cancels speculative work',
    () async {
      await playback.pause();
      expect(playback.wantPlay, isFalse);
      final clear = await playback.clearBookAudioCache();
      expect(clear.deferredFiles, 1);
      expect((await playback.audioCacheUsage()).bookFiles, 1);
      expect(playback.bufferedSpeechOffset, 2);
      expect(synth.calls[1].request.isCancelled, isTrue);
      expect(
        log.forBook('flow-book').first.stage,
        ReadAloudTaskStage.cacheCleared,
      );
      synth.finishAll();
      await _until(() => settings.scheduler.active == 0);
      await playback.close();
      await cache.trim();
      expect((await cache.usage(bookId: 'flow-book')).bookFiles, 0);
      expect(synth.calls, hasLength(2));
    },
  );
}

Future<void> _until(bool Function() ready) async {
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < const Duration(seconds: 5)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ready(), isTrue);
}

class _ControlledSynthesis extends LegadoHttpTtsSynthesizer {
  final calls =
      <({String text, BackendRequest request, Completer<void> response})>[];

  void finishAll() {
    for (final call in calls) {
      if (!call.response.isCompleted) call.response.complete();
    }
  }

  @override
  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    final response = Completer<void>();
    calls.add((text: text, request: cancellation!, response: response));
    if (text == '甲。') response.complete();
    await response.future;
    return LegadoHttpTtsAudio(bytes: Uint8List(32), contentType: 'audio/wav');
  }
}
