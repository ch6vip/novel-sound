import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_background.dart';
import 'package:fqapp/pages/audio_read_aloud_music.dart';
import 'package:fqapp/pages/audio_read_aloud_music_online.dart';
import 'package:fqapp/pages/read_aloud_surface.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/music_online_controller.dart';
import 'package:fqapp/services/music/music_provider.dart';
import 'package:fqapp/services/music/music_providers.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/services/read_aloud_music.dart';
import 'package:fqapp/services/read_aloud_online_music.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _song = MusicTrack(
  id: '111',
  platform: MusicPlatform.netease,
  title: '在线歌曲一',
  artist: '歌手A',
  durationMs: 180000,
  isVip: true,
);

const _playlist = MusicPlaylist(
  id: '1001',
  platform: MusicPlatform.netease,
  title: '我的歌单',
  ownerId: '42',
  kind: MusicPlaylistKind.owned,
  trackCount: 1,
);

const _playlistSong = MusicTrack(
  id: '222',
  platform: MusicPlatform.netease,
  title: '歌单歌曲',
);

class _OnlineProvider extends MusicProvider {
  @override
  MusicPlatform get platform => MusicPlatform.netease;
  @override
  bool get supportsAccountProfile => true;

  @override
  Future<bool> isLoggedIn() async => true;

  @override
  Future<MusicAccountProfile> accountProfile() async =>
      const MusicAccountProfile(userId: '42', nickname: '测试用户');

  @override
  Future<MusicAccountExtras> accountExtras(String userId) async =>
      const MusicAccountExtras(
        membership: MusicMembershipInfo(level: 6, label: 'VIP Lv.6'),
      );

  @override
  Future<MusicLoginChallenge> beginLogin() =>
      throw UnimplementedError('not used');

  @override
  Future<MusicLoginResult> pollLogin(MusicLoginChallenge challenge) =>
      throw UnimplementedError('not used');

  @override
  Future<MusicPhoneCodeResult> sendPhoneCode(MusicPhoneLoginSession session) =>
      throw UnimplementedError('not used');

  @override
  Future<MusicLoginResult> loginPhoneCode(
    MusicPhoneLoginSession session,
    String code,
  ) => throw UnimplementedError('not used');

  @override
  Future<void> logout() async {}

  @override
  Future<MusicPage<MusicTrack>> search(String query, {int offset = 0}) async =>
      const MusicPage(items: [_song], total: 1);

  @override
  Future<MusicPage<MusicPlaylist>> playlists({int offset = 0}) async =>
      const MusicPage(items: []);

  @override
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  }) async => const MusicPage(items: []);

  @override
  Future<MusicPlaylist> createPlaylist(String title) =>
      throw UnimplementedError('not used');

  @override
  Future<void> deletePlaylist(MusicPlaylist playlist) async {}

  @override
  Future<void> addTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {}

  @override
  Future<void> removeTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {}

  @override
  Future<MusicPlaybackSource> resolve(MusicTrack track) async =>
      const MusicPlaybackSource(
        url: 'https://m701.music.126.net/obj/song.mp3',
        headers: {
          'Referer': 'https://music.163.com/',
          'User-Agent': 'test-agent',
        },
        expiresAt: 0,
      );

  @override
  Future<MusicPlaybackSource> resolvePreview(MusicTrack track) async =>
      const MusicPlaybackSource(
        url: 'https://m701.music.126.net/obj/preview.mp3',
        headers: {
          'Referer': 'https://music.163.com/',
          'User-Agent': 'test-agent',
        },
        preview: true,
        expiresAt: 0,
      );
}

class _Playback extends ChangeNotifier implements SystemTtsPlayback {
  NarrationMix _mix = const NarrationMix();
  @override
  NarrationMix get mix => _mix;
  @override
  bool get closed => false;
  @override
  bool get supportsMix => true;
  @override
  String? get mixError => null;
  @override
  String get musicOwner => 'online-test-owner';
  @override
  bool get wantPlay => false;

  @override
  Future<void> setMix(NarrationMix value) async {
    _mix = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BrowserProvider extends _OnlineProvider {
  Completer<MusicPage<MusicTrack>>? playlistGate;

  @override
  Future<MusicTrack> sharedSong(String id) async {
    expect(id, _song.id);
    return _song;
  }

  @override
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  }) async {
    final gate = playlistGate;
    if (gate != null) return gate.future;
    return const MusicPage(items: [_playlistSong], total: 1);
  }
}

class _PhoneProvider extends _OnlineProvider {
  _PhoneProvider({this.platform = MusicPlatform.netease});
  @override
  final MusicPlatform platform;
  final sentSessions = <MusicPhoneLoginSession>[];
  final verifiedSessions = <MusicPhoneLoginSession>[];
  Completer<MusicPhoneCodeResult>? sendGate;
  Completer<MusicLoginResult>? loginGate;

  @override
  Future<MusicLoginChallenge> beginLogin() async =>
      throw MusicProviderException('测试仅使用手机登录');

  @override
  Future<MusicPhoneCodeResult> sendPhoneCode(
    MusicPhoneLoginSession session,
  ) async {
    session.bind(platform);
    sentSessions.add(session);
    final result = sendGate == null
        ? const MusicPhoneCodeResult(MusicPhoneCodeState.sent, '验证码已发送')
        : await sendGate!.future;
    session.markCodeSent(result.state == MusicPhoneCodeState.sent);
    return result;
  }

  @override
  Future<MusicLoginResult> loginPhoneCode(
    MusicPhoneLoginSession session,
    String code,
  ) async {
    session.requireActive(requireCode: true);
    verifiedSessions.add(session);
    final gate = loginGate;
    if (gate != null) return gate.future;
    return const MusicLoginResult(MusicLoginState.failed, '测试验证码已提交');
  }
}

Future<void> _pumpBrowser(
  WidgetTester tester,
  MusicOnlineController controller, {
  Future<bool> Function(List<MusicTrack>)? batch,
}) async {
  final progress = ValueNotifier(const ReadAloudMusicProgress());
  addTearDown(progress.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ReadAloudOnlinePanel(
            controller: controller,
            progress: progress,
            enabled: true,
            onPreview: (_) async {},
            onQueue: (_, _) async {},
            onQueueBatch: batch,
            onAddToPlaylist: (_) async {},
            onLogin: () async {},
            onAccount: () async {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpPhoneDialog(
  WidgetTester tester,
  MusicOnlineController controller, {
  bool eink = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReadAloudGlassSurface(
          eink: eink,
          liquid: false,
          child: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                await showReadAloudMusicLoginDialog(context, controller);
              },
              child: const Text('打开登录'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开登录'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('手机登录'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('sharing, inverse selection and retry keep the correct queue', (
    tester,
  ) async {
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: _BrowserProvider(),
    );
    addTearDown(controller.dispose);
    final batches = <List<MusicTrack>>[];
    await _pumpBrowser(
      tester,
      controller,
      batch: (tracks) async {
        batches.add(tracks);
        return batches.length > 1;
      },
    );
    await controller.searchTracks(
      '歌曲 https://music.163.com/#/song?id=111&uid=42',
    );
    await tester.pumpAndSettle();
    expect(controller.query, isEmpty);
    expect(controller.results, [_song]);
    await controller.searchTracks('https://music.163.com/playlist?id=1001');
    await tester.pumpAndSettle();
    expect(controller.activePlaylist!.shared, isTrue);
    expect(controller.activePlaylist!.editable, isFalse);
    expect(find.text('已加载 1 首 · 只读'), findsOneWidget);
    Future<void> press(String label) async {
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await press('批量选择');
    await press('全选已加载');
    await press('反选');
    expect(find.text('加入队列（0）'), findsOneWidget);
    await press('反选');
    await press('加入队列（1）');
    await press('加入队列（1）');
    expect(batches, [
      [_playlistSong],
      [_playlistSong],
    ]);
    expect(find.text('批量选择'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'security challenge is scoped to one phone and cannot submit a login',
    (tester) async {
      final provider = _PhoneProvider(platform: MusicPlatform.qq)
        ..sendGate = Completer<MusicPhoneCodeResult>();
      final controller = MusicOnlineController(
        platform: MusicPlatform.qq,
        provider: provider,
      );
      addTearDown(controller.dispose);
      await _pumpPhoneDialog(tester, controller);
      final phone = find.byKey(const ValueKey('music-login-phone'));
      await tester.enterText(phone, '13800000000');
      await tester.tap(find.byKey(const ValueKey('music-login-send-code')));
      provider.sendGate!.complete(
        const MusicPhoneCodeResult(
          MusicPhoneCodeState.securityRequired,
          '请先完成安全验证',
          securityUrl: 'https://y.qq.com/check',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('打开安全验证'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('music-login-phone-submit')),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(phone, '13800000001');
      await tester.pumpAndSettle();
      expect(find.text('打开安全验证'), findsNothing);
      expect(provider.verifiedSessions, isEmpty);
    },
  );
  testWidgets('online panel searches, previews and queues platform tracks', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    final fake = _OnlineProvider();
    final providers = MusicProviders(netease: fake, qq: fake);
    MusicProviders.instance = providers;
    ReadAloudOnlineMusic.instance = ReadAloudOnlineMusic(
      providersOverride: providers,
    );
    addTearDown(() {
      MusicProviders.instance = MusicProviders();
      ReadAloudOnlineMusic.instance = ReadAloudOnlineMusic();
    });
    final library = ReadAloudMusicLibrary();
    await library.load();
    final playback = _Playback();
    addTearDown(library.dispose);
    addTearDown(playback.dispose);

    final calls = <MethodCall>[];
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
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ReadAloudMusicPanel(tts: playback, library: library),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('网易云'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已登录：测试用户'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-online-search-netease')),
      '歌曲',
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-online-search-submit')),
    );
    await tester.pumpAndSettle();
    expect(find.text('在线歌曲一'), findsOneWidget);
    expect(find.textContaining('歌手A'), findsOneWidget);
    expect(find.text('VIP'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-online-preview-netease:111')),
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-online-preview-netease:111')),
    );
    await tester.pumpAndSettle();
    final preview = calls.lastWhere(
      (call) => call.method == 'previewNarrationMusic',
    );
    final previewArgs = (preview.arguments as Map).cast<Object?, Object?>();
    expect(previewArgs['trackId'], 'netease:111');
    expect(previewArgs['online'], isTrue);
    expect(previewArgs['path'], 'https://m701.music.126.net/obj/preview.mp3');
    expect(previewArgs['headers'], contains('Referer'));
    expect(playback.mix.localQueue, isEmpty);

    await tester.tap(
      find.byKey(const ValueKey('read-aloud-online-menu-netease:111')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('选为配乐').last);
    await tester.pumpAndSettle();
    expect(playback.mix.localQueue, hasLength(1));
    expect(playback.mix.localQueue.single.queueKey, 'netease:111');
    expect(playback.mix.localEnabled, isTrue);
    final prepared = calls.lastWhere(
      (call) => call.method == 'prepareNarrationMusic',
    );
    final preparedArgs = (prepared.arguments as Map).cast<Object?, Object?>();
    expect(preparedArgs['online'], isTrue);
    expect(preparedArgs['trackId'], 'netease:111');
    expect(preparedArgs['path'], 'https://m701.music.126.net/obj/song.mp3');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('library chip leaves playlist detail and discards late tracks', (
    tester,
  ) async {
    final provider = _BrowserProvider()
      ..playlistGate = Completer<MusicPage<MusicTrack>>();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    addTearDown(controller.dispose);
    await controller.refreshAccount();
    controller.setShowPlaylists(true);
    final pending = controller.openPlaylist(_playlist);
    await _pumpBrowser(tester, controller);
    expect(
      find.byKey(const ValueKey('read-aloud-playlist-back')),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(ChoiceChip, '曲库'));
    await tester.pumpAndSettle();
    expect(controller.activePlaylist, isNull);
    expect(controller.showPlaylists, isFalse);
    expect(
      find.byKey(const ValueKey('read-aloud-playlist-back')),
      findsNothing,
    );
    expect(find.text('搜索歌曲并试听、加入队列或添加到歌单。'), findsOneWidget);

    provider.playlistGate!.complete(
      const MusicPage(items: [_playlistSong], total: 1),
    );
    await pending;
    await tester.pumpAndSettle();
    expect(controller.playlistTracks, isEmpty);
    expect(find.text('歌单歌曲'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final keyboardSubmit in [false, true]) {
    testWidgets(
      'search ${keyboardSubmit ? 'keyboard' : 'button'} leaves playlist detail',
      (tester) async {
        final controller = MusicOnlineController(
          platform: MusicPlatform.netease,
          provider: _BrowserProvider(),
        );
        addTearDown(controller.dispose);
        await controller.refreshAccount();
        controller.setShowPlaylists(true);
        await controller.openPlaylist(_playlist);
        await _pumpBrowser(tester, controller);
        expect(find.text('歌单歌曲'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('read-aloud-online-search-netease')),
          ' 新搜索 ',
        );
        if (keyboardSubmit) {
          await tester.testTextInput.receiveAction(TextInputAction.search);
        } else {
          await tester.tap(
            find.byKey(const ValueKey('read-aloud-online-search-submit')),
          );
        }
        await tester.pumpAndSettle();
        expect(controller.activePlaylist, isNull);
        expect(controller.showPlaylists, isFalse);
        expect(controller.query, '新搜索');
        expect(find.text('歌单歌曲'), findsNothing);
        expect(find.text('在线歌曲一'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('landscape login fits the submit button before scrolling', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(710, 400);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: _PhoneProvider(),
    );
    addTearDown(controller.dispose);
    await _pumpPhoneDialog(tester, controller);
    final surface = tester.getRect(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(ReadAloudSurface),
      ),
    );
    final submit = find.byKey(const ValueKey('music-login-phone-submit'));
    expect(tester.getRect(submit).bottom, lessThan(surface.bottom));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final eink in [false, true]) {
    testWidgets(
      'phone login keeps drawer colors and focus above keyboard (eink=$eink)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        tester.platformDispatcher.textScaleFactorTestValue = 2.1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final provider = _PhoneProvider();
        final controller = MusicOnlineController(
          platform: MusicPlatform.netease,
          provider: provider,
        );
        addTearDown(controller.dispose);
        await _pumpPhoneDialog(tester, controller, eink: eink);
        final phone = find.byKey(const ValueKey('music-login-phone'));
        final send = find.byKey(const ValueKey('music-login-send-code'));
        final field = tester.element(phone);
        expect(ReadAloudSurfaceStyle.maybeOf(field)?.eink, eink);
        expect(ReadAloudSurfaceStyle.maybeOf(field)?.liquid, isFalse);
        expect(
          Theme.of(field).brightness,
          eink ? Brightness.light : Brightness.dark,
        );
        final chip = tester.widget<ChoiceChip>(
          find.widgetWithText(ChoiceChip, '手机登录'),
        );
        expect(chip.selected, isTrue);
        if (eink) expect(chip.selectedColor, Colors.black);
        await tester.ensureVisible(phone);
        await tester.enterText(phone, '13800000000');
        tester.view.viewInsets = const FakeViewPadding(bottom: 310);
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isTrue);
        await tester.ensureVisible(send);
        await tester.pumpAndSettle();
        expect(tester.getRect(send).bottom, lessThanOrEqualTo(330));
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(provider.sentSessions.single.phone, '13800000000');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final changeCountry in [false, true]) {
    testWidgets(
      'changing ${changeCountry ? 'country' : 'phone'} invalidates the sent code',
      (tester) async {
        final provider = _PhoneProvider();
        final controller = MusicOnlineController(
          platform: MusicPlatform.netease,
          provider: provider,
        );
        addTearDown(controller.dispose);
        await _pumpPhoneDialog(tester, controller);
        final phone = find.byKey(const ValueKey('music-login-phone'));
        final country = find.byKey(const ValueKey('music-login-country'));
        final code = find.byKey(const ValueKey('music-login-code'));
        final send = find.byKey(const ValueKey('music-login-send-code'));
        final submit = find.byKey(const ValueKey('music-login-phone-submit'));
        await tester.enterText(phone, '13800000000');
        await tester.tap(send);
        await tester.pumpAndSettle();
        await tester.enterText(code, '123456');
        final oldSession = provider.sentSessions.single;
        expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);

        await tester.enterText(
          changeCountry ? country : phone,
          changeCountry ? '1' : '13900000000',
        );
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(submit).onPressed, isNull);
        expect(tester.widget<TextField>(code).controller!.text, isEmpty);
        expect(oldSession.requireActive, throwsA(isA<MusicCancelled>()));
        expect(provider.verifiedSessions, isEmpty);

        await tester.tap(send);
        await tester.pumpAndSettle();
        final newSession = provider.sentSessions.last;
        expect(newSession, isNot(same(oldSession)));
        expect(newSession.phone, changeCountry ? '13800000000' : '13900000000');
        expect(newSession.countryCode, changeCountry ? '1' : '86');
        await tester.enterText(code, '654321');
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(provider.verifiedSessions, [newSession]);
        expect(find.text('测试验证码已提交'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('phone inputs are locked while sending or verifying a code', (
    tester,
  ) async {
    final provider = _PhoneProvider()
      ..sendGate = Completer<MusicPhoneCodeResult>()
      ..loginGate = Completer<MusicLoginResult>();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    addTearDown(controller.dispose);
    await _pumpPhoneDialog(tester, controller);
    final phone = find.byKey(const ValueKey('music-login-phone'));
    final country = find.byKey(const ValueKey('music-login-country'));
    final code = find.byKey(const ValueKey('music-login-code'));
    final submit = find.byKey(const ValueKey('music-login-phone-submit'));
    await tester.enterText(phone, '13800000000');
    await tester.tap(find.byKey(const ValueKey('music-login-send-code')));
    await tester.pump();
    for (final input in [phone, country, code]) {
      expect(tester.widget<TextField>(input).enabled, isFalse);
    }

    provider.sendGate!.complete(
      const MusicPhoneCodeResult(MusicPhoneCodeState.sent, '验证码已发送'),
    );
    await tester.pumpAndSettle();
    for (final input in [phone, country, code]) {
      expect(tester.widget<TextField>(input).enabled, isTrue);
    }
    await tester.enterText(code, '123456');
    await tester.tap(submit);
    await tester.pump();
    for (final input in [phone, country, code]) {
      expect(tester.widget<TextField>(input).enabled, isFalse);
    }

    provider.loginGate!.complete(
      const MusicLoginResult(MusicLoginState.failed, '验证码不正确'),
    );
    await tester.pumpAndSettle();
    for (final input in [phone, country, code]) {
      expect(tester.widget<TextField>(input).enabled, isTrue);
    }
    expect(find.text('验证码不正确'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
