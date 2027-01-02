import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_music.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/music_provider.dart';
import 'package:fqapp/services/music/music_providers.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/read_aloud_music.dart';
import 'package:fqapp/services/read_aloud_online_music.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _first = LocalNarrationTrack(
  id: '101',
  title: '第一首在线曲目',
  path: '',
  platform: MusicPlatform.netease,
);
const _second = LocalNarrationTrack(
  id: '102',
  title: '第二首在线曲目',
  path: '',
  platform: MusicPlatform.netease,
);
const _audition = LocalNarrationTrack(
  id: 'audition',
  title: '本地试听曲目',
  path: '/private/audition.mp3',
);
const _playKey = ValueKey('read-aloud-music-play-pause');
const _nextKey = ValueKey('read-aloud-music-next');
const _previousKey = ValueKey('read-aloud-music-previous');

class _DelayedProvider implements MusicProvider {
  final requests = <String, Completer<MusicPlaybackSource>>{};

  @override
  MusicPlatform get platform => MusicPlatform.netease;

  @override
  Future<MusicPlaybackSource> resolve(MusicTrack track) =>
      requests.putIfAbsent(track.id, Completer<MusicPlaybackSource>.new).future;

  String url(String id) => 'https://m701.music.126.net/obj/$id.mp3';

  void complete(String id) {
    final pending = requests[id];
    if (pending != null && !pending.isCompleted) {
      pending.complete(MusicPlaybackSource(url: url(id)));
    }
  }

  void fail(String id) =>
      requests[id]!.completeError(MusicProviderException('过期曲目的取址失败'));

  void completeAll() {
    for (final id in requests.keys.toList()) {
      complete(id);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected provider method ${invocation.memberName}');
}

class _Playback extends ChangeNotifier implements SystemTtsPlayback {
  NarrationMix _mix = const NarrationMix(
    localQueue: [_first, _second],
    localEnabled: true,
  );
  bool _wantPlay = false;

  @override
  NarrationMix get mix => _mix;
  @override
  bool get closed => false;
  @override
  bool get supportsMix => true;
  @override
  String? get mixError => null;
  @override
  String get musicOwner => 'music-control-race-owner';
  @override
  bool get wantPlay => _wantPlay;

  void speech(bool active) {
    _wantPlay = active;
    notifyListeners();
  }

  @override
  Future<void> setMix(NarrationMix value) async {
    _mix = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Harness {
  final provider = _DelayedProvider();
  final playback = _Playback();
  final calls = <MethodCall>[];
  Map<String, Object?> progress = {};

  Iterable<MethodCall> get plays =>
      calls.where((call) => call.method == 'playNarrationMusic');

  bool playEnabled(WidgetTester tester) =>
      tester.widget<IconButton>(find.byKey(_playKey)).onPressed != null;

  Future<void> mount(WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({
      ReadAloudMusicLibrary.preferenceKey: jsonEncode({
        'version': 1,
        'tracks': [_audition.toJson()],
      }),
    });
    final previousProviders = MusicProviders.instance;
    final previousResolver = ReadAloudOnlineMusic.instance;
    final providers = MusicProviders(netease: provider, qq: provider);
    MusicProviders.instance = providers;
    ReadAloudOnlineMusic.instance = ReadAloudOnlineMusic(
      providersOverride: providers,
    );
    addTearDown(() {
      MusicProviders.instance = previousProviders;
      ReadAloudOnlineMusic.instance = previousResolver;
    });
    final library = ReadAloudMusicLibrary();
    await library.load();
    addTearDown(library.dispose);
    addTearDown(playback.dispose);
    const channel = MethodChannel('fqapp/system_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'narrationMusicState') {
        return {
          'owner': playback.musicOwner,
          'trackId': null,
          'preview': <Object?, Object?>{},
          ...progress,
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ReadAloudMusicPanel(tts: playback, library: library),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(provider.requests.keys, contains(_first.id));
  }

  Future<void> tap(WidgetTester tester, Key key) async {
    final target = find.byKey(key);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    provider.completeAll();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
}

void main() {
  testWidgets(
    'same song id on different platforms selects only the current row',
    (tester) async {
      final harness = _Harness();
      const other = LocalNarrationTrack(
        id: '101',
        title: '另一平台曲目',
        path: '',
        platform: MusicPlatform.qq,
      );
      await harness.playback.setMix(
        const NarrationMix(localQueue: [_first, other], localEnabled: true),
      );
      await harness.mount(tester);
      final queue = find.text('播放队列 2');
      await tester.ensureVisible(queue);
      await tester.tap(queue);
      await tester.pumpAndSettle();
      const firstKey = ValueKey('read-aloud-music-queue-netease:101');
      const otherKey = ValueKey('read-aloud-music-queue-qq:101');
      IconData? leading(Key key) =>
          (tester.widget<ListTile>(find.byKey(key)).leading as Icon).icon;
      expect(leading(firstKey), Icons.music_note);
      expect(leading(otherKey), Icons.queue_music);
      await harness.tap(tester, _nextKey);
      expect(leading(firstKey), Icons.queue_music);
      expect(leading(otherKey), Icons.music_note);
      await harness.finish(tester);
    },
  );

  testWidgets('late old URL cannot play or unlock the new selection', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    expect(harness.playEnabled(tester), isFalse);

    await harness.tap(tester, _nextKey);
    expect(harness.playback.mix.localTrack?.queueKey, _second.queueKey);
    expect(harness.playEnabled(tester), isTrue);
    await harness.tap(tester, _playKey);
    expect(harness.playEnabled(tester), isFalse);

    harness.provider.complete(_first.id);
    await tester.pumpAndSettle();
    expect(harness.plays, isEmpty);
    expect(harness.playEnabled(tester), isFalse);

    harness.provider.complete(_second.id);
    await tester.pumpAndSettle();
    expect(harness.plays, hasLength(1));
    final args = harness.plays.single.arguments as Map;
    expect(args['trackId'], _second.nativeTrackId);
    expect(args['path'], harness.provider.url(_second.id));
    expect(harness.playEnabled(tester), isTrue);
    await harness.finish(tester);
  });

  testWidgets('returning to the old track does not revive its pending play', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    await harness.tap(tester, _nextKey);
    await harness.tap(tester, _previousKey);
    expect(harness.playback.mix.localTrack?.queueKey, _first.queueKey);

    harness.provider.complete(_first.id);
    await tester.pumpAndSettle();
    expect(harness.plays, isEmpty);
    expect(harness.playEnabled(tester), isTrue);
    await harness.finish(tester);
  });

  testWidgets(
    'old playing progress cannot turn the new play action into pause',
    (tester) async {
      final harness = _Harness();
      await harness.mount(tester);
      harness.progress = {'trackId': _first.nativeTrackId, 'playing': true};
      harness.provider.complete(_first.id);
      await tester.pumpAndSettle();
      await harness.tap(tester, _nextKey);
      await harness.tap(tester, _playKey);
      expect(
        harness.calls.where((call) => call.method == 'pauseNarrationMusic'),
        isEmpty,
      );

      harness.progress = {};
      harness.provider.complete(_second.id);
      await tester.pumpAndSettle();
      expect(harness.plays, hasLength(1));
      expect(
        (harness.plays.single.arguments as Map)['trackId'],
        _second.nativeTrackId,
      );
      await harness.finish(tester);
    },
  );

  testWidgets('disabling music cancels pending play and permits a fresh play', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    await harness.tap(tester, const ValueKey('read-aloud-music-enabled'));
    expect(harness.playback.mix.localEnabled, isFalse);

    harness.provider.complete(_first.id);
    await tester.pumpAndSettle();
    expect(harness.plays, isEmpty);
    expect(
      harness.calls.where((call) => call.method == 'prepareNarrationMusic'),
      isEmpty,
    );
    expect(harness.playEnabled(tester), isTrue);

    await harness.tap(tester, _playKey);
    expect(harness.playback.mix.localEnabled, isTrue);
    expect(harness.plays, hasLength(1));
    expect(
      (harness.plays.single.arguments as Map)['trackId'],
      _first.nativeTrackId,
    );
    await harness.finish(tester);
  });

  testWidgets('hidden and resumed page cannot revive an old manual play', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(harness.playEnabled(tester), isTrue);

    harness.provider.complete(_first.id);
    await tester.pumpAndSettle();
    expect(harness.plays, isEmpty);
    await harness.finish(tester);
  });

  testWidgets('narration intent changes cancel a pending manual play', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    harness.playback.speech(true);
    await tester.pumpAndSettle();

    harness.provider.complete(_first.id);
    await tester.pumpAndSettle();
    expect(harness.plays, isEmpty);
    expect(harness.playEnabled(tester), isTrue);
    await harness.finish(tester);
  });

  testWidgets('disposed panel cannot issue delayed playback commands', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    await tester.pumpWidget(const SizedBox.shrink());

    harness.provider.complete(_first.id);
    await tester.pumpAndSettle();
    expect(harness.plays, isEmpty);
    expect(
      harness.calls.where((call) => call.method == 'prepareNarrationMusic'),
      isEmpty,
    );
    await harness.finish(tester);
  });

  testWidgets('a stale failure cannot replace the new selection state', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    await harness.tap(tester, _nextKey);
    await harness.tap(tester, _playKey);

    harness.provider.fail(_first.id);
    await tester.pumpAndSettle();
    expect(find.text('过期曲目的取址失败'), findsNothing);
    expect(harness.playEnabled(tester), isFalse);
    expect(harness.plays, isEmpty);

    harness.provider.complete(_second.id);
    await tester.pumpAndSettle();
    expect(harness.plays, hasLength(1));
    expect(
      (harness.plays.single.arguments as Map)['trackId'],
      _second.nativeTrackId,
    );
    await harness.finish(tester);
  });

  testWidgets('starting a preview cancels a pending manual play', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.mount(tester);
    await harness.tap(tester, _playKey);
    await harness.tap(
      tester,
      const ValueKey('read-aloud-music-preview-audition'),
    );
    expect(
      harness.calls.where((call) => call.method == 'previewNarrationMusic'),
      hasLength(1),
    );

    harness.provider.complete(_first.id);
    await tester.pumpAndSettle();
    expect(harness.plays, isEmpty);
    expect(harness.playEnabled(tester), isTrue);
    await harness.finish(tester);
  });
}
