import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/read_aloud_playback_settings.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart' show MemoryReaderStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final events = StreamController<Object?>.broadcast(sync: true);
  final originalInvoke = PlatformChannels.invoke;
  final originalEvents = PlatformChannels.events;
  late List<MethodCall> calls;
  late bool phoneGranted;
  late ReadAloudPlaybackSettings settings;
  late SystemTtsPlayback playback;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = [];
    phoneGranted = true;
    PlatformChannels.events = (_) => events.stream;
    PlatformChannels.invoke = (channel, method, arguments) async {
      calls.add(MethodCall(method, arguments));
      return switch (method) {
        'initialize' => 4000,
        'fileSynthesisSupported' => false,
        'readAloudPhonePermission' => phoneGranted,
        'requestNarrationFocus' => true,
        'engines' => {'engines': [], 'defaultEngine': null},
        'voices' => [],
        _ => null,
      };
    };
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    LegadoHttpTtsStore.instance.resetForTest();
    await AudioPreferences.instance.load();
    await LegadoHttpTtsStore.instance.load();
    settings = ReadAloudPlaybackSettings();
    playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'playback-options',
        title: 'test',
        startIndex: 0,
        chapters: [
          Chapter(itemId: 'one', title: '第一章', volumeName: ''),
          Chapter(itemId: 'two', title: '第二章', volumeName: ''),
        ],
        initialContent: ChapterContent.fromPlainText('第一段文字。第二句。\n下一段文字。'),
        textLoader: (_) async => '新章第一段。\n新章末段。',
        historyStore: MemoryReaderStore(),
        localOnly: true,
      ),
      beforePlay: () async {},
      onStop: () {},
      playbackSettings: settings,
    );
    playback.start(autoplay: false);
    await _until(() => !playback.loading && playback.spokenText.isNotEmpty);
  });

  tearDown(() async {
    await playback.close();
    settings.dispose();
    debugDefaultTargetPlatformOverride = null;
    PlatformChannels.invoke = originalInvoke;
    PlatformChannels.events = originalEvents;
  });
  tearDownAll(events.close);

  List<MethodCall> spoken() =>
      calls.where((call) => call.method == 'speak').toList();

  test('advanced options persist across settings instances', () async {
    for (final option in ReadAloudPlaybackOption.values) {
      expect(settings[option], isFalse);
      await settings.set(option, true);
    }
    final reopened = ReadAloudPlaybackSettings();
    addTearDown(reopened.dispose);
    await reopened.load();
    for (final option in ReadAloudPlaybackOption.values) {
      expect(reopened[option], isTrue);
    }
  });

  test(
    'skip title retains source coordinates and does not resume paused speech',
    () async {
      expect(playback.spokenText, startsWith('第一章\n'));
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.skipChapterTitle,
        true,
      );
      final cue = playback.nextCue(0)!;
      expect(cue.start, 4);
      expect(playback.spokenText.substring(cue.start, cue.end), '第一段文字。');
      expect(playback.spokenText, startsWith('第一章\n'));
      expect(playback.spokenOffset, 4);
      expect(playback.wantPlay, isFalse);
      expect(spoken(), isEmpty);
    },
  );

  test(
    'actual page boundaries split cues and volume navigation preserves silence',
    () async {
      final text = playback.spokenText;
      playback.updateReadAloudPageRanges([
        (start: 0, end: 7),
        (start: 7, end: text.length),
      ]);
      expect(playback.handleReadAloudVolumeKey(true), isFalse);
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.readByPage,
        true,
      );
      expect(playback.nextCue(4)!.end, 7);
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.volumeKeyPage,
        true,
      );
      expect(playback.handleReadAloudVolumeKey(true), isTrue);
      expect(playback.spokenOffset, 7);
      expect(playback.handleReadAloudVolumeKey(false), isTrue);
      expect(playback.spokenOffset, 0);
      expect(playback.wantPlay, isFalse);
      expect(spoken(), isEmpty);
    },
  );

  test(
    'first and last page keys cross chapters without replaying boundary pages',
    () async {
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.volumeKeyPage,
        true,
      );
      playback.updateReadAloudPageRanges([
        (start: 0, end: playback.spokenText.length),
      ]);
      expect(playback.handleReadAloudVolumeKey(false), isTrue);
      expect(playback.spokenOffset, 0);
      expect(playback.handleReadAloudVolumeKey(true), isTrue);
      await _until(() => playback.chapter.itemId == 'two' && !playback.loading);
      playback.updateReadAloudPageRanges([
        (start: 0, end: playback.spokenText.length),
      ]);
      expect(playback.handleReadAloudVolumeKey(true), isTrue);
      expect(playback.chapter.itemId, 'two');
      expect(playback.spokenOffset, 0);
      expect(playback.handleReadAloudVolumeKey(false), isTrue);
      await _until(() => playback.chapter.itemId == 'one' && !playback.loading);
      playback.updateReadAloudPageRanges([
        (start: 0, end: 7),
        (start: 7, end: playback.spokenText.length),
      ]);
      await _until(() => playback.spokenOffset == 7);
      expect(playback.wantPlay, isFalse);
      expect(spoken(), isEmpty);
    },
  );

  test(
    'media keys move paragraphs while the paused session stays silent',
    () async {
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.mediaButtonParagraph,
        true,
      );
      await PlatformChannels.notify(
        'fqapp/native_player',
        'onNotificationAction',
        'next',
      );
      expect(playback.spokenOffset, 4);
      await PlatformChannels.notify(
        'fqapp/native_player',
        'onNotificationAction',
        'next',
      );
      expect(playback.spokenText.substring(playback.spokenOffset), '下一段文字。');
      await PlatformChannels.notify(
        'fqapp/native_player',
        'onNotificationAction',
        'prev',
      );
      expect(playback.spokenOffset, 4);
      expect(playback.wantPlay, isFalse);
      expect(spoken(), isEmpty);
    },
  );

  test('call permission denial leaves the saved option disabled', () async {
    await playback.setReadAloudPlaybackOption(
      ReadAloudPlaybackOption.ignoreAudioFocus,
      true,
    );
    phoneGranted = false;
    await expectLater(
      playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.pauseOnCall,
        true,
      ),
      throwsA(isA<PlatformException>()),
    );
    expect(settings.pauseOnCall, isFalse);
    final reopened = ReadAloudPlaybackSettings();
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.pauseOnCall, isFalse);
    expect(playback.wantPlay, isFalse);
  });

  test(
    'manual pause during a call prevents hangup from resuming speech',
    () async {
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.ignoreAudioFocus,
        true,
      );
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.pauseOnCall,
        true,
      );
      await playback.resume();
      await _until(() => spoken().isNotEmpty);
      events.add({'type': 'read_aloud_phone_pause'});
      await _until(() => !playback.wantPlay);
      await playback.pause();
      final count = spoken().length;
      events.add({'type': 'read_aloud_phone_resume'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playback.wantPlay, isFalse);
      expect(spoken(), hasLength(count));
    },
  );

  test(
    'page pause includes whitespace between the last sentence and page edge',
    () async {
      await playback.setReadAloudPlaybackOption(
        ReadAloudPlaybackOption.readByPage,
        true,
      );
      playback.updateReadAloudPageRanges([
        (start: 0, end: 4),
        (start: 4, end: playback.spokenText.length),
      ]);
      await playback.resume();
      await _until(() => spoken().length == 1);
      final first = spoken().single.arguments as Map;
      expect(first['text'], '第一章\n');
      events.add({'type': 'done', 'id': first['id']});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(spoken(), hasLength(1));
      await _until(() => spoken().length == 2);
      expect((spoken().last.arguments as Map)['text'], '第一段文字。');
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
