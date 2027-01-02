import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart' show MemoryReaderStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('fqapp/system_tts');
  const events = MethodChannel('fqapp/system_tts_events');
  const player = MethodChannel('fqapp/native_player');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    calls = [];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(player, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'initialize') return 4000;
      return null;
    });
    await const SystemTtsPreferences(engine: 'engine').save();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(events, null);
    messenger.setMockMethodCallHandler(player, null);
    messenger.setMockMethodCallHandler(methods, null);
  });

  for (final paused in [false, true]) {
    test(
      'selective cache deletion refreshes live stage routing with paused=$paused',
      () async {
        const body = '林雨说：“现在。”';
        NarrationRoles script(int chapter) => NarrationRoles(
          'book',
          'c$chapter',
          '${chapter == 0 ? '第一章' : '第二章'}\n$body',
          'engine',
          position: (chapter: chapter, base: 0),
        )..enabled = true;
        final previous = script(0), current = script(1);
        Map<int, StoryPart> parts(NarrationRoles roles, String? stage) => {
          for (final (i, unit) in roles.source.units.indexed)
            if (unit.suggestion != null)
              i: (kind: SpeechKind.dialogue, speaker: '林雨', stage: stage),
        };
        await previous.storyboardCache.save(
          previous.source,
          parts(previous, '童年'),
        );
        await current.storyboardCache.save(
          current.source,
          parts(current, null),
        );
        current.stageVoices['林雨'] = {'童年': 'child'};
        current.bindVoice('林雨', 'fixed');
        current.correctStoryboardUnit(current.source.units.length - 1, '林雨');
        await current.save();
        final playback = SystemTtsPlayback(
          SystemTtsBook(
            bookId: 'book',
            title: '本地书',
            startIndex: 1,
            chapters: [
              Chapter(itemId: 'c0', title: '第一章', volumeName: ''),
              Chapter(itemId: 'c1', title: '第二章', volumeName: ''),
            ],
            initialContent: ChapterContent.fromPlainText(body),
            textLoader: (_) async =>
                ChapterContent.fromPlainText(body).toCacheText(),
            localOnly: true,
            historyStore: MemoryReaderStore(),
          ),
          beforePlay: () async {},
          onStop: () {},
        );
        addTearDown(playback.close);
        playback.start();
        await _until(
          () =>
              playback.roles != null &&
              calls.any((call) => call.method == 'speak'),
        );
        if (paused) await playback.pause();
        final before = playback.roles!;
        final offset = playback.spokenOffset;
        final speakCount = calls.where((call) => call.method == 'speak').length;
        expect(before.stageAt(0), '童年');
        final cached = await StoryboardCache.chapters('book');
        expect(
          await playback.clearStoryboards(cacheIds: [cached.first.cacheId]),
          1,
        );
        expect(playback.roles, isNot(same(before)));
        expect(playback.roles!.stageAt(0), isNull);
        expect(playback.roles!.voices['林雨'], 'fixed');
        expect(playback.roles!.stageVoices['林雨']?['童年'], 'child');
        expect(playback.roles!.manual.values, contains('林雨'));
        expect(playback.roles!.chapterId, 'c1');
        expect(playback.index, 1);
        expect(playback.spokenOffset, offset);
        expect(playback.wantPlay, !paused);
        if (paused) {
          expect(
            calls.where((call) => call.method == 'speak'),
            hasLength(speakCount),
          );
        }
        await (await SharedPreferences.getInstance()).reload();
        expect((await StoryboardCache.chapters('book')).single.chapterId, 'c1');
        final restored = script(1);
        await restored.load();
        expect(restored.stageAt(0), isNull);
        expect(restored.voices['林雨'], 'fixed');
        final after = playback.roles;
        expect(
          await playback.clearStoryboards(cacheIds: [cached.first.cacheId]),
          0,
        );
        expect(playback.roles, same(after));
      },
    );
  }
}

Future<void> _until(bool Function() ready) async {
  final deadline = Stopwatch()..start();
  while (!ready() && deadline.elapsed < const Duration(seconds: 3)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ready(), isTrue);
}
