import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/read_aloud_music.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudMusicLibrary library;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('read-aloud-music-test-');
    library = ReadAloudMusicLibrary(
      directory: () async => directory,
      validateCopies: false,
    );
  });
  tearDown(() async {
    library.dispose();
    await directory.delete(recursive: true);
  });

  const first = LocalNarrationTrack(
    id: 'one',
    title: '第一曲',
    path: '/private/one.mp3',
    bytes: 10,
  );
  const second = LocalNarrationTrack(
    id: 'two',
    title: '第二曲',
    path: '/private/two.mp3',
    bytes: 20,
  );
  const third = LocalNarrationTrack(
    id: 'three',
    title: '第三曲',
    path: '/private/three.mp3',
    bytes: 30,
  );

  test(
    'service export keeps local indices without any cloud or cover data',
    () {
      const mix = NarrationMix(
        score: Score.night,
        effect: Ambience.rain,
        localQueue: [
          first,
          LocalNarrationTrack(
            id: 'private-id',
            title: 'private-title',
            platform: MusicPlatform.qq,
            path: 'https://example.invalid/signed?token=secret',
            coverUrl: 'private-art',
            mediaId: 'private-media',
          ),
          second,
          LocalNarrationTrack(
            id: 'bad',
            title: 'bad',
            path: 'https://invalid.test/secret',
          ),
        ],
        localEnabled: true,
        localIndex: 2,
        musicMode: NarrationMusicMode.shuffle,
      );
      final data = mix.nativeSettings();
      expect(data['score'], 'off');
      expect(data['effect'], 'rain');
      expect(data['localQueue'], [
        {'id': 'one', 'path': first.path},
        {},
        {'id': 'two', 'path': second.path},
        {},
      ]);
      expect(data['localIndex'], 2);
      expect(data['musicMode'], 'shuffle');
      final empty = mix.copyWith(localQueue: const []).nativeSettings();
      expect(empty['localEnabled'], true);
      expect(empty['score'], 'off');
      expect(empty['localIndex'], -1);
      expect(
        mix.copyWith(localEnabled: false).nativeSettings()['localQueue'],
        isEmpty,
      );
      expect(
        mix
            .copyWith(localQueue: List.filled(1001, first))
            .nativeSettings()['localIndex'],
        -1,
      );
    },
  );

  test('local queue and playback mode round-trip per book', () async {
    const mix = NarrationMix(
      score: Score.night,
      effect: Ambience.rain,
      localQueue: [first, second],
      localIndex: 1,
      localEnabled: true,
      musicMode: NarrationMusicMode.shuffle,
      musicVolume: .4,
      effectVolume: .2,
    );
    expect(await mix.save('music-book'), isTrue);
    final loaded = await NarrationMix.load('music-book');
    expect(loaded.localQueue.map((t) => t.id), ['one', 'two']);
    expect(loaded.localTrack?.id, 'two');
    expect(loaded.localEnabled, isTrue);
    expect(loaded.musicMode, NarrationMusicMode.shuffle);
    expect(loaded.score, Score.night);
    expect(loaded.levels(.5), {
      'score': 'off',
      'effect': 'rain',
      'musicVolume': .2,
      'effectVolume': .1,
      'musicPath': second.path,
      'musicTrackId': second.id,
      'musicLoop': false,
    });
    expect((await NarrationMix.load('other-book')).localQueue, isEmpty);
    expect(loaded.copyWith(score: Score.dawn).localEnabled, isFalse);
  });

  test(
    'queue next previous shuffle and single-track loop retain valid identity',
    () {
      const mix = NarrationMix(
        localQueue: [first, second, third],
        localEnabled: true,
      );
      expect(mix.nextLocalTrack().localTrack?.id, second.id);
      expect(mix.nextLocalTrack(previous: true).localTrack?.id, third.id);
      final shuffled = mix
          .copyWith(musicMode: NarrationMusicMode.shuffle)
          .nextLocalTrack(random: Random(3));
      expect(shuffled.localTrack?.id, isNot(first.id));
      final one = mix.copyWith(
        localQueue: [first],
        musicMode: NarrationMusicMode.one,
      );
      expect(one.levels(1)['musicLoop'], isTrue);
      expect(one.nextLocalTrack().localTrack?.id, first.id);
      expect(const NarrationMix().nextLocalTrack().localTrack, isNull);
    },
  );

  test(
    'imports owned copy, deduplicates content, reloads library and deletes only owned copy',
    () async {
      final source = File('${directory.path}/原音频.mp3');
      // Store tests use arbitrary bytes. Playback decoding is validated on device.
      await source.writeAsBytes([1, 2, 3, 4, 5]);
      final track = await library.importFile(XFile(source.path));
      expect(track.title, '原音频');
      expect(track.path, contains('read-aloud-music'));
      expect(await File(track.path).readAsBytes(), [1, 2, 3, 4, 5]);
      final duplicate = File('${directory.path}/另一个名字.wav');
      await duplicate.writeAsBytes([1, 2, 3, 4, 5]);
      expect((await library.importFile(XFile(duplicate.path))).id, track.id);
      expect(library.tracks, hasLength(1));
      final reloaded = ReadAloudMusicLibrary(directory: () async => directory);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.tracks.single.path, track.path);
      await reloaded.remove(track.id);
      expect(reloaded.tracks, isEmpty);
      expect(await File(track.path).exists(), isFalse);
      expect(await source.exists(), isTrue);
      expect(await duplicate.exists(), isTrue);
    },
  );

  test('empty or unsupported files never enter the library', () async {
    final empty = File('${directory.path}/empty.mp3');
    await empty.writeAsBytes([]);
    final unsupported = File('${directory.path}/external.txt');
    await unsupported.writeAsString('text');
    await expectLater(
      library.importFile(XFile(empty.path)),
      throwsFormatException,
    );
    await expectLater(
      library.importFile(XFile(unsupported.path)),
      throwsFormatException,
    );
    expect(library.tracks, isEmpty);
  });

  test(
    'invalid stored library reports a warning without inventing tracks',
    () async {
      await (await SharedPreferences.getInstance()).setString(
        ReadAloudMusicLibrary.preferenceKey,
        '{broken',
      );
      await library.load();
      expect(library.tracks, isEmpty);
      expect(library.loadWarning, isNotNull);
    },
  );

  test(
    'native progress and seek preserve track identity and milliseconds',
    () async {
      const channel = MethodChannel('fqapp/system_tts');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'narrationMusicState') {
          return {
            'trackId': 'one',
            'position': 1200,
            'duration': 8500,
            'playing': true,
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final progress = await ReadAloudMusicProgress.read();
      expect(progress.trackId, 'one');
      expect(progress.position, const Duration(milliseconds: 1200));
      expect(progress.duration, const Duration(milliseconds: 8500));
      expect(progress.playing, isTrue);
      await ReadAloudMusicProgress.seek('one', const Duration(seconds: 3));
      expect(calls.last.method, 'seekNarrationMusic');
      expect(calls.last.arguments, {'trackId': 'one', 'position': 3000});
    },
  );

  test(
    'independent play pause preview visibility and seek carry session identity',
    () async {
      const channel = MethodChannel('fqapp/system_tts');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'narrationMusicState') {
          return {
            'owner': 'owner',
            'trackId': 'one',
            'revision': 8,
            'position': 1500,
            'duration': 4500,
            'playing': false,
            'manualPaused': true,
            'seekable': true,
            'preview': {
              'trackId': 'two',
              'playing': true,
              'position': 900,
              'duration': 8000,
            },
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const mix = NarrationMix(localQueue: [first], localEnabled: true);
      await ReadAloudMusicControl.visible('owner', 'page', true);
      await ReadAloudMusicControl.prepare(
        'owner',
        'page',
        mix,
        sessionActive: false,
      );
      expect(calls.map((c) => c.method), [
        'narrationMusicVisible',
        'prepareNarrationMusic',
      ]);
      await ReadAloudMusicControl.play(
        'owner',
        'page',
        mix,
        sessionActive: false,
      );
      expect((calls.last.arguments as Map)['sessionActive'], isFalse);
      expect((calls.last.arguments as Map)['trackId'], 'one');
      await ReadAloudMusicControl.pause('owner');
      expect(calls.last.method, 'pauseNarrationMusic');
      await ReadAloudMusicControl.preview('owner', 'page', second);
      expect((calls.last.arguments as Map)['trackId'], 'two');
      await ReadAloudMusicControl.stopPreview('owner');
      final progress = await ReadAloudMusicProgress.read(owner: 'owner');
      expect(progress.manualPaused, isTrue);
      expect(progress.seekable, isTrue);
      expect(progress.preview?.playing, isTrue);
      expect(progress.preview?.position, const Duration(milliseconds: 900));
      await ReadAloudMusicProgress.seek(
        'one',
        const Duration(seconds: 3),
        owner: 'owner',
        revision: progress.revision,
      );
      expect(calls.last.arguments, {
        'owner': 'owner',
        'trackId': 'one',
        'position': 3000,
        'revision': 8,
      });
      await ReadAloudMusicControl.visible('owner', 'page', false);
      expect(calls.last.arguments, {
        'owner': 'owner',
        'page': 'page',
        'visible': false,
      });
      expect(calls.map((c) => c.method), isNot(contains('narrationMix')));
    },
  );
}
