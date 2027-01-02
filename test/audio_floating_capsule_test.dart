import 'package:fqapp/services/resume_settings.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';
import 'package:fqapp/widgets/home/resume_card.dart';
import 'package:fqapp/widgets/home/resume_overlay.dart';
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/pages/tts_player_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/audio_floating_routes.dart';
import 'package:fqapp/services/audio_history.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/widgets/audio/audio_floating_glyphs.dart';
import 'package:fqapp/widgets/mine/mine_recent_activity.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce/hive.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart' show completeReaderIo;

/// The app-wide capsule, official GlobalPlayerView (`hm.xml`, id `dk5`).
///
/// Each case follows a rule read from the 7.0.9.32 decompilation: which pages
/// show it (`fe3/t.java` deny-list), where it sits (`pn2/t.java`), and what
/// its buttons do (`pn2/b0.java`, `pn2/i.java`).
void main() {
  const open = ValueKey('audio-floating-open');
  const toggle = ValueKey('audio-floating-toggle');
  const close = ValueKey('audio-floating-close');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
  });

  testWidgets('hides on the listening page and returns after leaving it', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    expect(find.byKey(toggle), findsNothing);

    app.navigator.currentState!.pop();
    await _flush(tester);
    expect(find.byKey(toggle), findsOneWidget);
    expect(app.players.single.isPlaying, isTrue);
  });

  testWidgets('a dialog covers the capsule without detaching it', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    final at = tester.getCenter(find.byKey(toggle));

    unawaited(
      showDialog<void>(
        context: app.navigator.currentContext!,
        builder: (_) => const AlertDialog(content: Text('对话框')),
      ),
    );
    await _flush(tester);
    // Official: the ball stays attached under the dialog window.
    expect(find.byKey(toggle), findsOneWidget);

    // The barrier sits above it, so the tap dismisses the dialog instead.
    await tester.tapAt(at);
    await _flush(tester);
    expect(app.players.single.isPlaying, isTrue);
    expect(find.text('对话框'), findsNothing);
  });

  testWidgets('popping a nested dialog keeps the capsule under the other', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    final at = tester.getCenter(find.byKey(toggle));
    for (final text in ['外层', '内层']) {
      unawaited(
        showDialog<void>(
          context: app.navigator.currentContext!,
          builder: (_) => AlertDialog(content: Text(text)),
        ),
      );
      await _flush(tester);
    }
    // Finalizing the inner pop rearranges the Overlay once more.
    app.navigator.currentState!.pop();
    await _flush(tester);
    expect(find.text('外层'), findsOneWidget);

    await tester.tapAt(at);
    await _flush(tester);
    expect(app.players.single.isPlaying, isTrue);
    expect(find.text('外层'), findsNothing);
  });
  testWidgets('a page can opt out, like the reader and the image viewer', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);

    app.push(
      Builder(
        builder: (context) {
          AudioFloatingRouteScope.configure(context, hidden: true);
          return const Scaffold(body: Text('大图'));
        },
      ),
    );
    await _flush(tester);
    expect(find.byKey(toggle), findsNothing);

    app.navigator.currentState!.pop();
    await _flush(tester);
    expect(find.byKey(toggle), findsOneWidget);
  });

  testWidgets('every page clears the default bottom inset', (tester) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    // 932 - 50 high - 18dp margin - 72 default inset.
    expect(tester.getRect(find.byKey(toggle)).bottom, 932 - 18 - 72);

    // Official tabbar + 18dp applies on pages without a tab bar too.
    app.push(const Scaffold(body: Text('详情')));
    await _flush(tester);
    expect(tester.getRect(find.byKey(toggle)).bottom, 932 - 18 - 72);

    app.push(
      Builder(
        builder: (context) {
          AudioFloatingRouteScope.configure(context, bottomInset: 0);
          return const Scaffold(body: Text('无底栏'));
        },
      ),
    );
    await _flush(tester);
    expect(tester.getRect(find.byKey(toggle)).bottom, 932 - 18);
  });

  testWidgets('the cover returns to a live listening page instead of a copy', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.push(const Scaffold(body: Text('详情')));
    await _flush(tester);

    await tester.tap(find.byKey(open));
    await _flush(tester);
    expect(find.text('详情'), findsNothing);
    expect(find.byType(AudioPage), findsOneWidget);
    expect(app.players, hasLength(1));
  });

  testWidgets('the cover reopens the session when no page is alive', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.players.single.emitPosition(const Duration(seconds: 21));
    app.navigator.currentState!.pop();
    await _flush(tester);

    await tester.tap(find.byKey(open));
    await _flush(tester);
    expect(find.byType(AudioPage), findsOneWidget);
    expect(app.players, hasLength(1));
    expect(app.players.single.position, const Duration(seconds: 21));
  });

  testWidgets(
    'iOS edge swipe returns from an expressive capsule without stopping audio',
    (tester) async {
      const events = MethodChannel('fqapp/audio_session/events');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(events, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(events, null));
      final app = await _mount(
        tester,
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.expressive,
        ),
      );
      app.open();
      await _flush(tester);
      app.navigator.currentState!.pop();
      await _flush(tester);
      expect(find.byType(AudioPage, skipOffstage: false), findsNothing);

      await tester.tap(find.byKey(open));
      await _flush(tester);
      expect(find.byType(AudioPage), findsOneWidget);
      final swipe = await tester.startGesture(const Offset(2, 400));
      await swipe.moveBy(const Offset(32, 0));
      await tester.pump();
      expect(app.navigator.currentState!.userGestureInProgress, isTrue);
      await swipe.moveBy(const Offset(320, 0));
      await swipe.up();
      await _flush(tester);
      expect(find.byType(AudioPage), findsNothing);
      expect(find.byKey(open), findsOneWidget);
      expect(app.players.single.isPlaying, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  Future<LibraryStore> openHistoryStore(WidgetTester tester) async {
    final store = LibraryStore.instance;
    late Directory dir;
    await completeReaderIo(tester, () async {
      dir = await Directory.systemTemp.createTemp('audio-capsule-');
      Hive.init(dir.path);
      await store.init();
    });
    addTearDown(() async {
      await completeReaderIo(tester, Hive.close);
      await dir.delete(recursive: true);
    });
    return store;
  }

  testWidgets('recent history undo clears the floating player above the dock', (
    tester,
  ) async {
    final store = await openHistoryStore(tester);
    await completeReaderIo(
      tester,
      () => store.addHistory({
        'id': 'book',
        'kind': 'audio',
        'title': '山海听书',
        'time': 123,
      }),
    );
    final app = await _mount(
      tester,
      theme: AppTheme.createTheme(
        Brightness.light,
        style: AppThemeStyle.classic,
      ),
      home: Scaffold(
        bottomNavigationBar: const SizedBox(height: 64),
        body: MineRecentActivity(history: store.historySnapshot()),
      ),
    );
    await _flush(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    expect(find.byKey(toggle), findsOneWidget);
    await tester.longPress(find.byKey(const Key('mine-recent-featured')));
    await _flush(tester);
    await tester.tap(find.text('删除').last);
    await _flush(tester);
    await completeReaderIo(tester, store.drainWritesForTesting);
    await _flush(tester);
    final notice = tester.getRect(find.text('已删除 1 条历史记录'));
    expect(notice.bottom, lessThan(tester.getTopLeft(find.byKey(toggle)).dy));
    expect(find.byKey(close).hitTestable(), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await _flush(tester);
    await completeReaderIo(tester, store.drainWritesForTesting);
    expect(store.historySnapshot().single['title'], '山海听书');
  });

  for (final action in [
    'close',
    'background',
    'clear',
    'replace',
    'resume',
    'seek',
  ]) {
    testWidgets('deleted paused audio and floating player $action', (
      tester,
    ) async {
      final store = await openHistoryStore(tester);
      // AudioHistory queues saves before they reach Hive. Wait as a new
      // listening page would, including a close queued behind a resume.
      Future<void> waitForCheckpoint() => completeReaderIo(tester, () async {
        await AudioHistory(store).load('book');
        await store.drainWritesForTesting();
      });

      final app = await _mount(tester, historyStore: store);
      app.open();
      await _flush(tester);
      final player = app.players.single;
      player.emitPosition(const Duration(seconds: 55));
      app.navigator.currentState!.pop();
      await _flush(tester);
      await tester.tap(find.byKey(toggle));
      await _flush(tester);
      expect(player.isPlaying, isFalse);
      await waitForCheckpoint();
      final original = store.historySnapshot().single;
      expect(original['position'], 55);
      if (action == 'clear') {
        await completeReaderIo(tester, store.clearHistory);
      } else {
        await completeReaderIo(tester, () async {
          await store.removeHistoryEntry('book', 'audio');
        });
      }
      expect(store.historySnapshot(), isEmpty);
      final times = store.readTimeSnapshot();
      switch (action) {
        case 'replace':
          await completeReaderIo(
            tester,
            () => store.addHistory({...original, 'position': 85}),
          );
        case 'background':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await _flush(tester);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        case 'resume':
          await tester.tap(find.byKey(toggle));
          await _flush(tester);
          expect(player.isPlaying, isTrue);
          player.emitPosition(const Duration(seconds: 62));
        case 'seek':
          expect(
            AudioPlaybackScope.seekActive(
              tester.element(find.text('书架')),
              const Duration(seconds: 31),
            ),
            isTrue,
          );
      }
      await _flush(tester);
      await tester.tap(find.byKey(close));
      await tester.pump(const Duration(milliseconds: 350));
      await _flush(tester);
      await waitForCheckpoint();
      expect(player.disposed, isTrue);
      final position = {'resume': 62, 'seek': 31, 'replace': 85}[action];
      if (position != null) {
        expect(store.historySnapshot().single['position'], position);
      } else {
        expect(store.historySnapshot(), isEmpty);
        expect(store.readTimeSnapshot(), times);
      }
    });
  }

  testWidgets('closing stops playback and drops the stale listening page', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.push(const Scaffold(body: Text('详情')));
    await _flush(tester);

    await tester.tap(find.byKey(close));
    await tester.pump(const Duration(milliseconds: 350));
    await _flush(tester);
    expect(app.players.single.disposed, isTrue);
    expect(find.byKey(toggle), findsNothing);

    // A page below would show a closed session it can never restart.
    app.navigator.currentState!.pop();
    await _flush(tester);
    expect(find.byType(AudioPage), findsNothing);
    expect(find.text('书架'), findsOneWidget);
  });

  testWidgets('buffering keeps pause available, as on the listening page', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    app.players.single.emitBuffering(true);
    await _flush(tester);

    await tester.tap(find.byKey(toggle));
    await _flush(tester);
    expect(app.players.single.isPlaying, isFalse);
  });

  testWidgets('an error toasts once and the play button retries', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    app.players.single.emitPosition(const Duration(seconds: 12));
    app.players.single.errors.add(StateError('decoder'));
    await _flush(tester);
    expect(find.text('播放出错，请稍后重试'), findsOneWidget);
    expect(find.byKey(toggle), findsOneWidget);

    await tester.tap(find.byKey(toggle));
    await _flush(tester);
    expect(app.players, hasLength(2));
    expect(app.players.last.isPlaying, isTrue);
    expect(app.players.last.position, const Duration(seconds: 12));
  });
  testWidgets('HTTP TTS plays its own audio but yields to another player', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const native = MethodChannel('fqapp/native_player');
    const events = MethodChannel('fqapp/native_player/events');
    const tts = MethodChannel('fqapp/system_tts');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final actions = <String>[];
    messenger.setMockMethodCallHandler(
      paths,
      (_) async => Directory.systemTemp.path,
    );
    messenger.setMockMethodCallHandler(events, (_) async => null);
    const speechEvents = MethodChannel('fqapp/system_tts_events');
    messenger.setMockMethodCallHandler(speechEvents, (_) async => null);
    messenger.setMockMethodCallHandler(
      tts,
      (call) async => call.method == 'initialize' ? 4000 : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(speechEvents, null));
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'create') {
        await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'type': 'created',
            'playerId': 850,
            'value': -1,
          }),
          (_) {},
        );
        return {'playerId': 850};
      }
      if (call.method == 'play' || call.method == 'dispose') {
        actions.add(call.method);
      }
      return null;
    });
    addTearDown(() {
      for (final channel in [native, events, paths, tts]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    final app = await _mount(tester);
    // Advance Flutter's fake clock and let real socket/file I/O finish.
    Future<void> pumpUntil(bool Function() done) async {
      final elapsed = Stopwatch()..start();
      while (!done() && elapsed.elapsed < const Duration(seconds: 5)) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(done(), isTrue, reason: 'Native actions: $actions');
    }

    final previous = HttpOverrides.current;
    final server = (await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        request.response.headers.set('content-type', 'audio/mpeg');
        request.response.add([0x49, 0x44, 0x33, 0]);
        unawaited(request.response.close());
      });
      return server;
    }))!;
    try {
      HttpOverrides.global = null;
      final rules = LegadoHttpTtsStore.instance..resetForTest();
      addTearDown(rules.resetForTest);
      await rules.saveRule(
        LegadoHttpTtsRule(
          id: 'local',
          name: 'Local TTS',
          urlRule: 'http://127.0.0.1:${server.port}/tts',
          allowLocalTarget: true,
        ),
      );
      await AudioPlaybackScope.startSystemTts(
        app.navigator.currentContext!,
        SystemTtsBook(
          bookId: 'local:http',
          title: 'Local book',
          chapters: [
            Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
            Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
          ],
          startIndex: 0,
          localOnly: true,
          initialContent: ChapterContent.fromPlainText('起始章节。'),
          textLoader: (_) async => '海风吹来。灯塔亮了。',
          historyStore: app.store,
        ),
      );
      await _flush(tester);
      await _tapReadAloudControl(tester, open);
      await _flush(tester);
      SystemTtsPlayback active() =>
          tester.widget<TtsPlayerPage>(find.byType(TtsPlayerPage)).tts;
      final original = active();
      await original.openChapter(1);
      await _flush(tester);
      final offset = original.spokenText.indexOf('灯塔');
      expect(offset, greaterThan(0));
      original.seekToSentence('c2', offset);
      await _flush(tester);
      await tester.tap(find.text('引擎'));
      await _flush(tester);
      await tester.tap(find.text('切换播放引擎'));
      await _flush(tester);
      await tester.tap(find.byKey(const ValueKey('listen-engine-http')));
      await _flush(tester);
      await pumpUntil(() => actions.isNotEmpty);
      expect(actions, ['play']);
      expect(ListeningSession.instance.playing, isTrue);
      await _tapReadAloudControl(tester, open);
      await _flush(tester);
      expect(active().chapter.itemId, 'c2');
      expect(active().spokenOffset, offset);
      expect(active().spokenText.substring(offset), '灯塔亮了。');
      await tester.tap(find.byTooltip('收起朗读'));
      await _flush(tester);
      final other = NativePlayer(audioOnly: true);
      addTearDown(other.dispose);
      var interrupted = false;
      final pause = NativePlayer.beforePlay!(other).whenComplete(() {
        interrupted = true;
      });
      await pumpUntil(() => interrupted);
      await pause;
      expect(actions, ['play', 'dispose']);
      expect(ListeningSession.instance.playing, isFalse);
      await ReaderAudioBridge.resumeWithEngine(
        app.navigator.currentContext!,
        ListenEngine.system,
      );
      await _flush(tester);
      await _tapReadAloudControl(tester, open);
      await _flush(tester);
      expect(active().isHttpTts, isFalse);
      expect(active().chapter.itemId, 'c2');
      expect(active().spokenOffset, offset);
      await active().openChapter(0);
      await _flush(tester);
      expect(active().spokenText, contains('起始章节。'));
      await AudioPlaybackScope.stopSystemTtsForBook(
        app.navigator.currentContext!,
        'local:http',
      );
      // NativePlayer retains retired IDs for 30 seconds to ignore late events.
      await tester.pump(const Duration(seconds: 31));
    } finally {
      HttpOverrides.global = previous;
      await tester.runAsync(() => server.close(force: true));
    }
  });

  testWidgets('system TTS plays through the same capsule', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const methods = MethodChannel('fqapp/system_tts');
    const events = MethodChannel('fqapp/system_tts_events');
    const nativePlayer = MethodChannel('fqapp/native_player');
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(nativePlayer, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return call.method == 'initialize' ? 4000 : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(events, null);
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMethodCallHandler(nativePlayer, null);
    });

    final app = await _mount(tester);
    await AudioPlaybackScope.startSystemTts(
      app.navigator.currentContext!,
      SystemTtsBook(
        bookId: 'local:book',
        title: 'Local book',
        chapters: [Chapter(itemId: 'c1', title: 'Chapter', volumeName: '')],
        startIndex: 0,
        localOnly: true,
        initialContent: ChapterContent.fromPlainText('A sentence to speak.'),
      ),
    );
    await _flush(tester);
    const edge = ValueKey('audio-floating-edge-handle');
    expect(find.byKey(edge), findsNothing);
    final utterance =
        calls.firstWhere((call) => call.method == 'speak').arguments as Map;
    await messenger.handlePlatformMessage(
      events.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'type': 'start',
        'id': utterance['id'],
      }),
      (_) {},
    );
    await _flush(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(edge), findsOneWidget);
    await _tapReadAloudControl(tester, open);
    await _flush(tester);
    expect(find.byTooltip('收起朗读'), findsOneWidget);
    await tester.tap(find.byTooltip('收起朗读'));
    await _flush(tester);
    // The NG text session shares its controls with the expanded edge player.
    expect(find.byKey(toggle), findsOneWidget);
    expect(find.text('Local book'), findsNothing);

    calls.clear();
    await _tapReadAloudControl(tester, toggle);
    await _flush(tester);
    expect(calls.any((call) => call.method == 'stop'), isTrue);
    expect(ListeningSession.instance.playing, isFalse);

    await tester.tap(find.byKey(close));
    await tester.pump(const Duration(milliseconds: 350));
    await _flush(tester);
    expect(find.byKey(toggle), findsNothing);
  });

  testWidgets('history leaves the normal home resume card available', (
    tester,
  ) async {
    ResumeOverlay.resetForTest();
    await _mount(
      tester,
      recent: (app) => RecentListen(request: () async => app.page()),
      home: ResumeOverlay(
        now: ReadingNow.fromHistory({
          'kind': 'audio',
          'id': 'book',
          'title': 'book',
        }),
        active: true,
        options: const ResumeOptions(seconds: 0),
        bottomInset: 72,
        onOpen: () {},
        child: const Scaffold(),
      ),
    );
    await _flush(tester);
    expect(find.byKey(toggle), findsNothing);
    expect(find.byType(ResumeCard), findsOneWidget);
  });

  testWidgets(
    'historical narration does not create a paused session or start synthesis',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      for (final name in [
        'fqapp/system_tts',
        'fqapp/system_tts_events',
        'fqapp/native_player',
      ]) {
        final channel = MethodChannel(name);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      await _mount(
        tester,
        recent: (_) => RecentListen(
          narration: {
            'bookId': 'book',
            'title': 'book',
            'chapterId': 'c',
            'chapters': [
              {'id': 'c', 'title': '', 'volume': ''},
            ],
            'content': '冷启动恢复。',
            'offset': 0,
            'time': 1,
            'preferences': {'rate': 1.5, 'pitch': 1.0},
          },
        ),
      );
      await _flush(tester);
      expect(find.byKey(toggle), findsNothing);
      expect(ListeningSession.instance.bookId, isNot('book'));
      expect(ListeningSession.instance.playing, isFalse);
      expect(
        calls.where(
          (c) => [
            'speak',
            'synthesizeFile',
            'requestNarrationFocus',
            'startListenForeground',
          ].contains(c.method),
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'explicit resume starts audio, closing and remounting stays silent',
    (tester) async {
      var reads = 0;
      RecentListen load(_Harness app) {
        reads++;
        return RecentListen(request: () async => app.page());
      }

      final app = await _mount(tester, recent: load);
      await _flush(tester);
      expect(reads, 0);
      await AudioPlaybackScope.resumeListening(app.navigator.currentContext!);
      await _flush(tester);
      expect(reads, 1);
      expect(app.players.single.isPlaying, isTrue);
      app.navigator.currentState!.pop();
      await _flush(tester);
      await tester.tap(find.byKey(close));
      await _flush(tester);
      expect(find.byKey(toggle), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      final restarted = await _mount(tester, recent: load);
      await _flush(tester);
      expect(reads, 1);
      expect(restarted.players, isEmpty);
      expect(find.byKey(toggle), findsNothing);
    },
  );

  for (final closeNew in [true, false]) {
    testWidgets(
      'late manual resume cannot replace a newer book (closed=$closeNew)',
      (tester) async {
        final pending = Completer<AudioPage>();
        final app = await _mount(
          tester,
          recent: (_) => RecentListen(request: () => pending.future),
        );
        final resume = AudioPlaybackScope.resumeListening(
          app.navigator.currentContext!,
        );
        await tester.pump();
        app.open();
        await _flush(tester);
        app.navigator.currentState!.pop();
        await _flush(tester);
        if (closeNew) {
          await tester.tap(find.byKey(close));
          await _flush(tester);
        }
        pending.complete(app.page(id: 'old'));
        await resume;
        await _flush(tester);
        expect(app.players, hasLength(1));
        expect(find.byType(AudioPage), findsNothing);
        expect(find.byKey(toggle), closeNew ? findsNothing : findsOneWidget);
      },
    );
  }

  testWidgets('home preference persists and does not stop active playback', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    final prefs = AudioPreferences.instance;
    await prefs.setShowHomeCapsule(false);
    await _flush(tester);
    expect(find.byKey(toggle), findsNothing);
    expect(app.players.single.isPlaying, isTrue);
    prefs.resetForTest();
    await prefs.reload();
    expect(prefs.showHomeCapsule.value, isFalse);
    await prefs.setShowHomeCapsule(true);
    await _flush(tester);
    expect(find.byKey(toggle), findsOneWidget);
    expect(app.players.single.isPlaying, isTrue);
  });

  testWidgets(
    'a late live narration snapshot yields to a newly opened listening page',
    (tester) async {
      const native = MethodChannel('fqapp/native_player');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final snapshot = Completer<Map<String, dynamic>>();
      final commands = <String>[];
      var reads = 0;
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'nativeNarrationSnapshot') {
          reads++;
          return snapshot.future;
        }
        if (call.method == 'nativeNarrationCommand') {
          commands.add((call.arguments as Map)['action'] as String);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final app = await _mount(
        tester,
        live: () async => {
          'nativeActive': true,
          'nativeOwner': 'previous-owner',
          'nativePlan': 'previous-plan',
          'bookId': 'old',
          'chapterId': 'old-1',
          'chapters': [
            {'id': 'old-1', 'title': '上一章'},
          ],
          'content': '上一本书。',
          'offset': 0,
          'time': 1,
        },
      );
      await _flush(tester);
      expect(reads, 1);
      app.open();
      await _flush(tester);
      snapshot.complete({
        'owner': 'previous-owner',
        'plan': 'previous-plan',
        'bookId': 'old',
      });
      await _flush(tester);
      expect(app.players.single.isPlaying, isTrue);
      expect(reads, 1);
      expect(commands, isEmpty);
      app.navigator.currentState!.pop();
      await _flush(tester);
      expect(find.byKey(toggle), findsOneWidget);
      expect(app.players.single.isPlaying, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'native service disappearing during attachment never revives history',
    (tester) async {
      const native = MethodChannel('fqapp/native_player');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var snapshots = 0;
      final commands = <String>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'nativeNarrationSnapshot') {
          snapshots++;
          return null;
        }
        commands.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final app = await _mount(
        tester,
        live: () async => {
          'nativeActive': true,
          'nativeOwner': 'owner',
          'nativePlan': 'plan',
          'bookId': 'book',
          'chapterId': 'c',
          'chapters': [
            {'id': 'c', 'title': 'Chapter'},
          ],
          'content': '内容',
          'offset': 0,
          'time': 1,
        },
      );
      await _flush(tester);
      expect(snapshots, 1);
      expect(find.byKey(toggle), findsNothing);
      expect(app.players, isEmpty);
      expect(commands, isNot(contains('nativeNarrationCommand')));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'settings toggles the home capsule and resumes through the real player route',
    (tester) async {
      final app = await _mount(
        tester,
        theme: AppTheme.createTheme(Brightness.light),
        home: const SettingsPage(),
        recent: (app) => RecentListen(request: () async => app.page()),
      );
      await tester.pumpAndSettle();
      final entry = find.byKey(const ValueKey('settings-entry-听书与短剧'));
      await tester.scrollUntilVisible(
        entry,
        240,
        scrollable: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      for (final label in ['首页听书悬浮条', '继续上次听书']) {
        final row = find.text(label);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await _flush(tester);
      }
      expect(AudioPreferences.instance.showHomeCapsule.value, isFalse);
      expect(find.byType(AudioPage), findsOneWidget);
      expect(app.players.single.isPlaying, isTrue);
      app.navigator.currentState!.popUntil((route) => route.isFirst);
      await _flush(tester);
      expect(find.byKey(toggle), findsNothing);
      expect(app.players.single.isPlaying, isTrue);
    },
  );

  testWidgets('the play/pause glyph is the official 16dp size', (tester) async {
    final app = await _mount(tester);
    app.open();
    await _flush(tester);
    app.navigator.currentState!.pop();
    await _flush(tester);
    final glyph = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .firstWhere(
          (paint) => paint.painter is PlayGlyph || paint.painter is PauseGlyph,
        );
    // 官方 `pn2/b0.java:819-823` 把播放图形覆盖为 16dp。
    expect(glyph.size, const Size.square(16));
  });
}

Future<_Harness> _mount(
  WidgetTester tester, {
  ReaderStore? historyStore,
  RecentListen Function(_Harness app)? recent,
  Future<Map<String, dynamic>?> Function()? live,
  ThemeData? theme,
  Widget? home,
}) async {
  final app = _Harness(historyStore);
  final routes = AudioFloatingRoutes(defaultBottomInset: 72);
  await tester.binding.setSurfaceSize(const Size(430, 932));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    routes.dispose();
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      navigatorKey: app.navigator,
      navigatorObservers: [routes],
      builder: (_, child) => AudioFloatingRouteScope(
        routes: routes,
        child: AudioPlaybackScope(
          navigatorKey: app.navigator,
          recentListen: () async => recent?.call(app),
          liveNarration: live,
          child: child!,
        ),
      ),
      home: home ?? const Scaffold(body: Text('书架')),
    ),
  );
  return app;
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  // Route transitions advance per frame, not per elapsed time.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump();
}

Future<void> _tapReadAloudControl(WidgetTester tester, Key target) async {
  const handle = ValueKey('audio-floating-edge-handle');
  if (find.byKey(target).hitTestable().evaluate().isEmpty) {
    // A dock transition completes before the handle receives input.
    await tester.pump(const Duration(milliseconds: 721));
    if (find.byKey(handle).hitTestable().evaluate().isNotEmpty) {
      await tester.tap(find.byKey(handle));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 221));
    }
  }
  await tester.tap(find.byKey(target));
}

class _Harness {
  _Harness(ReaderStore? historyStore)
    : store = historyStore ?? ControlledReaderStore();
  final navigator = GlobalKey<NavigatorState>();
  final ReaderStore store;
  final players = <ControlledNativePlayer>[];

  void push(Widget page) => unawaited(
    navigator.currentState!.push<void>(MaterialPageRoute(builder: (_) => page)),
  );

  void open() => push(page());

  AudioPage page({String id = 'book'}) => AudioPage(
    bookId: id,
    title: 'book',
    chapters: [
      for (var i = 1; i <= 2; i++)
        Chapter(itemId: 'book-$i', title: '第 $i 章', volumeName: ''),
    ],
    historyStore: store,
    sourceLoader: (id, {toneId}) async => AudioSource(
      itemId: id,
      url: 'https://example.invalid/audio.mp3',
      toneId: toneId ?? '0',
    ),
    voicesLoader: () async => const [],
    playerFactory: () {
      final player = ControlledNativePlayer();
      players.add(player);
      return player;
    },
  );
}
