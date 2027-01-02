import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/music_online_controller.dart';
import 'package:fqapp/services/music/music_provider.dart';

const _track1 = MusicTrack(
  id: '111',
  platform: MusicPlatform.netease,
  title: '在线歌曲一',
  artist: '歌手A',
  durationMs: 180000,
  isVip: true,
);

const _track2 = MusicTrack(
  id: '222',
  platform: MusicPlatform.netease,
  title: '在线歌曲二',
  artist: '歌手B',
  durationMs: 200000,
);

const _playlist = MusicPlaylist(
  id: '1001',
  platform: MusicPlatform.netease,
  title: '我的歌单',
  ownerId: '42',
  kind: MusicPlaylistKind.owned,
  trackCount: 1,
);

class _FakeProvider extends MusicProvider {
  @override
  MusicPlatform get platform => MusicPlatform.netease;
  @override
  bool get supportsAccountProfile => true;
  @override
  bool get supportsPlaylistEditing => true;
  @override
  bool get supportsPlaylistUnsubscribe => true;

  bool loggedIn = true;
  int searchCalls = 0;
  int logoutCalls = 0;
  final List<MusicTrack> added = [];
  final List<MusicTrack> removed = [];
  List<MusicPlaylist> playlistRows = [_playlist];
  List<MusicTrack> playlistTrackRows = [_track1];
  int playlistTrackPageSize = 100;
  final List<int> playlistTrackOffsets = [];
  Object? playlistTrackFailure;
  Completer<MusicPage<MusicTrack>>? searchGate;
  Completer<MusicPage<MusicPlaylist>>? playlistGate;
  Completer<MusicPage<MusicTrack>>? playlistTrackGate;
  Completer<MusicAccountProfile>? profileGate;
  Completer<MusicAccountExtras>? extrasGate;
  final profileRequested = Completer<void>();
  final extrasRequested = Completer<void>();

  @override
  Future<bool> isLoggedIn() async => loggedIn;

  @override
  Future<MusicAccountProfile> accountProfile() async {
    if (!profileRequested.isCompleted) profileRequested.complete();
    final gate = profileGate;
    if (gate != null) return gate.future;
    return const MusicAccountProfile(userId: '42', nickname: '测试用户');
  }

  @override
  Future<MusicAccountExtras> accountExtras(String userId) async {
    if (!extrasRequested.isCompleted) extrasRequested.complete();
    final gate = extrasGate;
    if (gate != null) return gate.future;
    return const MusicAccountExtras(
      membership: MusicMembershipInfo(level: 6, label: 'VIP Lv.6'),
    );
  }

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
  Future<void> logout() async {
    logoutCalls++;
    loggedIn = false;
  }

  @override
  Future<MusicPage<MusicTrack>> search(String query, {int offset = 0}) async {
    searchCalls++;
    final gate = searchGate;
    if (gate != null) return gate.future;
    if (offset == 0) {
      return const MusicPage(items: [_track1], nextOffset: 1, total: 2);
    }
    return const MusicPage(items: [_track2], total: 2);
  }

  @override
  Future<MusicPage<MusicPlaylist>> playlists({int offset = 0}) async {
    if (!loggedIn) throw MusicProviderException('请先登录网易云');
    final gate = playlistGate;
    if (gate != null) return gate.future;
    return MusicPage(items: playlistRows, nextOffset: null);
  }

  @override
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  }) async {
    playlistTrackOffsets.add(offset);
    final gate = playlistTrackGate;
    if (gate != null) return gate.future;
    final failure = playlistTrackFailure;
    if (failure != null) throw failure;
    final items = playlistTrackRows
        .skip(offset)
        .take(playlistTrackPageSize)
        .toList();
    final next = offset + items.length;
    return MusicPage(
      items: items,
      nextOffset: next < playlistTrackRows.length ? next : null,
      total: playlistTrackRows.length,
    );
  }

  @override
  Future<MusicPlaylist> createPlaylist(String title) async => MusicPlaylist(
    id: 'new',
    platform: platform,
    title: title.trim(),
    ownerId: '42',
    kind: MusicPlaylistKind.owned,
  );

  @override
  Future<void> deletePlaylist(MusicPlaylist playlist) async {
    playlistRows = [
      for (final row in playlistRows)
        if (row.key != playlist.key) row,
    ];
  }

  @override
  Future<void> addTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {
    added.addAll(tracks);
  }

  @override
  Future<void> removeTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {
    removed.addAll(tracks);
    final keys = tracks.map((track) => track.key).toSet();
    playlistTrackRows = [
      for (final track in playlistTrackRows)
        if (!keys.contains(track.key)) track,
    ];
  }

  @override
  Future<MusicPlaybackSource> resolve(MusicTrack track) async =>
      const MusicPlaybackSource(url: 'https://m701.music.126.net/a.mp3');

  @override
  Future<MusicPlaybackSource> resolvePreview(MusicTrack track) async =>
      const MusicPlaybackSource(
        url: 'https://m701.music.126.net/a.mp3',
        preview: true,
      );
}

void main() {
  test(
    'controller loads account, paginates search and playlists, writes',
    () async {
      final provider = _FakeProvider();
      final controller = MusicOnlineController(
        platform: MusicPlatform.netease,
        provider: provider,
      );
      addTearDown(controller.dispose);

      await controller.refreshAccount();
      expect(controller.loggedIn, isTrue);
      expect(controller.profile?.nickname, '测试用户');
      expect(controller.extras?.membership?.level, 6);

      await controller.searchTracks(' 歌曲 ');
      expect(controller.query, '歌曲');
      expect(controller.results.map((track) => track.id), ['111']);
      expect(controller.resultsNext, 1);
      await controller.loadMoreSearch();
      expect(controller.results.map((track) => track.id), ['111', '222']);
      expect(controller.resultsNext, isNull);

      await controller.loadPlaylists();
      expect(controller.playlists, hasLength(1));
      await controller.openPlaylist(_playlist);
      expect(controller.activePlaylist?.id, '1001');
      expect(controller.playlistTracks.map((track) => track.id), ['111']);

      expect(
        await controller.addToPlaylist(_playlist, const [_track1]),
        isTrue,
      );
      expect(provider.added, [_track1]);
      expect(
        await controller.removeFromPlaylist(_playlist, const [_track1]),
        isTrue,
      );
      expect(provider.removed, [_track1]);

      final created = await controller.createPlaylist(' 新歌单 ');
      expect(created?.title, '新歌单');
      expect(controller.playlists.first.id, 'new');

      expect(await controller.deletePlaylist(created!), isTrue);
      expect(controller.playlists.any((row) => row.id == 'new'), isFalse);

      await controller.logout();
      expect(controller.loggedIn, isFalse);
      expect(controller.profile, isNull);
      expect(controller.results, isEmpty);
      expect(controller.playlists, isEmpty);
      expect(controller.activePlaylist, isNull);
      expect(provider.logoutCalls, 1);
    },
  );

  test('superseded search and logout discard late responses', () async {
    final provider = _FakeProvider();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    addTearDown(controller.dispose);
    await controller.refreshAccount();
    provider.searchGate = Completer<MusicPage<MusicTrack>>();
    final pending = controller.searchTracks('旧搜索');
    await controller.logout();
    provider.searchGate!.complete(const MusicPage(items: [_track1], total: 1));
    await pending;
    expect(controller.results, isEmpty);
    expect(controller.query, '');
    expect(controller.error, isNull);
  });

  test(
    'deleting a loaded track restarts pagination without skipping',
    () async {
      final tracks = List.generate(
        5,
        (index) => MusicTrack(
          id: '$index',
          platform: MusicPlatform.netease,
          title: '歌曲 $index',
        ),
      );
      final provider = _FakeProvider()
        ..playlistTrackRows = tracks
        ..playlistTrackPageSize = 2;
      final controller = MusicOnlineController(
        platform: MusicPlatform.netease,
        provider: provider,
      );
      addTearDown(controller.dispose);
      await controller.openPlaylist(_playlist);
      expect(controller.playlistNext, 2);

      expect(
        await controller.removeFromPlaylist(_playlist, [tracks.first]),
        isTrue,
      );
      await controller.loadMorePlaylistTracks();

      expect(controller.playlistTracks, tracks.skip(1).toList());
      expect(controller.playlistNext, isNull);
      expect(provider.playlistTrackOffsets, [0, 0, 2]);
    },
  );

  test('deletion discards an older in-flight page', () async {
    final tracks = List.generate(
      5,
      (index) => MusicTrack(
        id: '$index',
        platform: MusicPlatform.netease,
        title: '歌曲 $index',
      ),
    );
    final provider = _FakeProvider()
      ..playlistTrackRows = tracks
      ..playlistTrackPageSize = 2;
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    addTearDown(controller.dispose);
    await controller.openPlaylist(_playlist);
    final olderPage = Completer<MusicPage<MusicTrack>>();
    provider.playlistTrackGate = olderPage;
    final pending = controller.loadMorePlaylistTracks();
    provider.playlistTrackGate = null;

    expect(
      await controller.removeFromPlaylist(_playlist, [tracks.first]),
      isTrue,
    );
    olderPage.complete(
      MusicPage(items: tracks.sublist(2, 4), nextOffset: 4, total: 5),
    );
    await pending;
    expect(controller.playlistTracks, tracks.sublist(1, 3));
    expect(controller.playlistNext, 2);
    expect(controller.loadingTracks, isFalse);
    await controller.loadMorePlaylistTracks();
    expect(controller.playlistTracks, tracks.skip(1).toList());
    expect(provider.playlistTrackOffsets, [0, 2, 0, 2]);
  });

  test('a failed deletion refresh can retry from the first page', () async {
    final provider = _FakeProvider()
      ..playlistTrackRows = [_track1, _track2]
      ..playlistTrackPageSize = 1;
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    addTearDown(controller.dispose);
    await controller.openPlaylist(_playlist);
    provider.playlistTrackFailure = MusicProviderException('刷新失败');

    expect(await controller.removeFromPlaylist(_playlist, [_track1]), isTrue);
    expect(controller.errorText, '刷新失败');
    expect(controller.playlistTracks, isEmpty);
    expect(controller.playlistNext, 0);
    expect(controller.loadingTracks, isFalse);
    provider.playlistTrackFailure = null;
    await controller.loadMorePlaylistTracks();

    expect(controller.playlistTracks, [_track2]);
    expect(controller.playlistNext, isNull);
    expect(controller.errorText, isEmpty);
    expect(provider.playlistTrackOffsets, [0, 0, 0]);
  });

  test('dispose ignores pending catalogue results and notifications', () async {
    final provider = _FakeProvider()
      ..searchGate = Completer<MusicPage<MusicTrack>>()
      ..playlistGate = Completer<MusicPage<MusicPlaylist>>()
      ..playlistTrackGate = Completer<MusicPage<MusicTrack>>();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    var notifications = 0;
    controller.addListener(() => notifications++);
    final pending = [
      controller.searchTracks('旧搜索'),
      controller.loadPlaylists(),
      controller.openPlaylist(_playlist),
    ];
    final beforeDispose = notifications;
    controller.dispose();
    provider.searchGate!.complete(const MusicPage(items: [_track1]));
    provider.playlistGate!.complete(const MusicPage(items: [_playlist]));
    provider.playlistTrackGate!.complete(const MusicPage(items: [_track1]));
    await Future.wait(pending);

    expect(notifications, beforeDispose);
    expect(controller.results, isEmpty);
    expect(controller.playlists, isEmpty);
    expect(controller.playlistTracks, isEmpty);
  });

  test('dispose ignores a pending account profile', () async {
    final provider = _FakeProvider()
      ..profileGate = Completer<MusicAccountProfile>();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    var notifications = 0;
    controller.addListener(() => notifications++);
    final pending = controller.refreshAccount();
    await provider.profileRequested.future;
    final beforeDispose = notifications;
    controller.dispose();
    provider.profileGate!.complete(
      const MusicAccountProfile(userId: '42', nickname: '过期账号'),
    );
    await pending;

    expect(notifications, beforeDispose);
    expect(controller.profile, isNull);
    expect(provider.extrasRequested.isCompleted, isFalse);
  });

  test('dispose ignores pending account extras', () async {
    final provider = _FakeProvider()
      ..extrasGate = Completer<MusicAccountExtras>();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    var notifications = 0;
    controller.addListener(() => notifications++);
    final pending = controller.refreshAccount();
    await provider.extrasRequested.future;
    final beforeDispose = notifications;
    controller.dispose();
    provider.extrasGate!.complete(const MusicAccountExtras(musicLevel: 10));
    await pending;

    expect(notifications, beforeDispose);
    expect(controller.extras, isNull);
  });

  test('calls after dispose do not start new provider work', () async {
    final provider = _FakeProvider();
    final controller = MusicOnlineController(
      platform: MusicPlatform.netease,
      provider: provider,
    );
    controller.dispose();

    await controller.refreshAccount();
    await controller.logout();
    await controller.searchTracks('搜索');
    await controller.openPlaylist(_playlist);
    expect(await controller.createPlaylist('新歌单'), isNull);
    expect(await controller.removeFromPlaylist(_playlist, [_track1]), isFalse);
    controller.setShowPlaylists(true);
    controller.closePlaylist();

    expect(provider.searchCalls, 0);
    expect(provider.logoutCalls, 0);
    expect(provider.playlistTrackOffsets, isEmpty);
    expect(provider.removed, isEmpty);
    expect(provider.profileRequested.isCompleted, isFalse);
    expect(controller.showPlaylists, isFalse);
  });

  test(
    'errors keep visible catalogue state and report provider text',
    () async {
      final provider = _FakeProvider();
      provider.loggedIn = false;
      final controller = MusicOnlineController(
        platform: MusicPlatform.netease,
        provider: provider,
      );
      addTearDown(controller.dispose);
      await controller.refreshAccount();
      expect(controller.loggedIn, isFalse);
      await controller.loadPlaylists();
      expect(controller.errorText, contains('请先登录'));
      expect(controller.playlists, isEmpty);
    },
  );
}
