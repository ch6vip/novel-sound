import 'music_models.dart';

/// Account catalogue access. Writes only run after an explicit management
/// action from the visible music panel.
abstract class MusicProvider {
  MusicPlatform get platform;
  bool get supportsPlaylistEditing => false;
  bool get supportsPlaylistUnsubscribe => false;
  bool get supportsAccountProfile => false;
  bool get supportsWechatLogin => false;

  Future<bool> isLoggedIn();
  Future<MusicAccountProfile> accountProfile();
  Future<MusicMembershipInfo?> accountMembership(String userId) async => null;
  Future<MusicAccountExtras> accountExtras(String userId) async =>
      MusicAccountExtras(membership: await accountMembership(userId));
  Future<MusicLoginChallenge> beginLogin();
  Future<MusicLoginChallenge> beginWechatLogin() =>
      throw MusicProviderException('当前平台不支持微信扫码');
  Future<MusicLoginResult> pollLogin(MusicLoginChallenge challenge);
  void cancelLogin(MusicLoginChallenge challenge) {}
  Future<MusicPhoneCodeResult> sendPhoneCode(MusicPhoneLoginSession session);
  Future<MusicLoginResult> loginPhoneCode(
    MusicPhoneLoginSession session,
    String code,
  );
  void cancelPhoneLogin(MusicPhoneLoginSession session) => session.cancel();
  Future<void> logout();
  Future<MusicTrack> sharedSong(String id) =>
      throw MusicProviderException('当前平台不支持歌曲链接');
  Future<MusicPage<MusicTrack>> search(String query, {int offset = 0});
  Future<MusicPage<MusicPlaylist>> playlists({int offset = 0});
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  });
  Future<Set<String>> playlistTrackIds(MusicPlaylist playlist) async {
    final ids = <String>{};
    await _collect(playlist, ids);
    return ids;
  }

  Future<void> _collect(
    MusicPlaylist playlist,
    Set<String> ids, {
    int offset = 0,
    int pages = 0,
  }) async {
    if (pages >= 500) {
      throw MusicProviderException('歌单过大，暂时无法核对已有歌曲');
    }
    final page = await playlistTracks(playlist, offset: offset);
    ids.addAll(page.items.map((track) => track.id));
    final next = page.nextOffset;
    if (next == null) {
      if (page.total != null && offset + page.items.length < page.total!) {
        throw MusicProviderException('歌单歌曲未完整返回');
      }
      return;
    }
    if (next <= offset) throw MusicProviderException('歌单分页不可用');
    await _collect(playlist, ids, offset: next, pages: pages + 1);
  }

  Future<MusicPlaylist> createPlaylist(String title);
  Future<MusicPlaylist> editPlaylist(
    MusicPlaylist playlist,
    String title,
    String description,
  ) => Future.error(MusicProviderException('当前平台暂不支持编辑歌单'));
  Future<void> deletePlaylist(MusicPlaylist playlist);
  Future<void> unsubscribePlaylist(MusicPlaylist playlist) =>
      Future.error(MusicProviderException('当前平台暂不支持取消收藏'));
  Future<void> addTracks(MusicPlaylist playlist, List<MusicTrack> tracks);
  Future<void> removeTracks(MusicPlaylist playlist, List<MusicTrack> tracks);
  Future<MusicPlaybackSource> resolve(MusicTrack track);
  Future<MusicPlaybackSource> resolvePreview(MusicTrack track) =>
      resolve(track);
}
