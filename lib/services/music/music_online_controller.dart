import 'dart:async';

import 'package:flutter/foundation.dart';

import 'music_models.dart';
import 'music_provider.dart';
import 'music_share_link.dart';

/// Shopping-window state for one online platform. Credentials and temporary
/// media addresses stay inside the provider / resolver; this controller keeps
/// only visible catalogue state.
class MusicOnlineController extends ChangeNotifier {
  MusicOnlineController({required this.platform, required this.provider});

  final MusicPlatform platform;
  final MusicProvider provider;

  int _session = 0;
  int _searchToken = 0;
  int _playlistToken = 0;
  int _trackToken = 0;
  bool _disposed = false;

  bool busy = false, accountLoaded = false, loggedIn = false;
  bool extrasLoading = false;
  bool searching = false, searched = false;
  bool loadingPlaylists = false, loadingTracks = false;
  String? error;
  String query = '';
  MusicAccountProfile? profile;
  MusicAccountExtras? extras;
  List<MusicTrack> results = const [];
  int? resultsNext;
  List<MusicPlaylist> playlists = const [];
  int? playlistsNext;
  MusicPlaylist? activePlaylist;
  List<MusicTrack> playlistTracks = const [];
  int? playlistNext;
  bool showPlaylists = false;

  String get errorText {
    final value = error;
    if (value == null || value.isEmpty) return '';
    return value;
  }

  void clearError() {
    if (_disposed || error == null) return;
    error = null;
    notifyListeners();
  }

  void setShowPlaylists(bool value) {
    if (_disposed || showPlaylists == value) return;
    showPlaylists = value;
    notifyListeners();
  }

  String _message(Object failure) =>
      failure is MusicProviderException ? failure.message : '操作未完成，请稍后重试';

  Future<void> refreshAccount() async {
    if (_disposed) return;
    final session = ++_session;
    busy = true;
    error = null;
    notifyListeners();
    try {
      final ok = await provider.isLoggedIn();
      if (session != _session) return;
      loggedIn = ok;
      accountLoaded = true;
      if (ok) {
        try {
          final loadedProfile = await provider.accountProfile();
          if (session != _session) return;
          profile = loadedProfile;
        } catch (failure) {
          if (session != _session) return;
          profile = null;
          if (failure is MusicProviderException &&
              failure.platformCode != null &&
              failure.platformCode == 301) {
            loggedIn = false;
          }
        }
        if (session != _session) return;
        notifyListeners();
        if (profile != null) {
          extrasLoading = true;
          notifyListeners();
          try {
            final loadedExtras = await provider.accountExtras(profile!.userId);
            if (session != _session) return;
            extras = loadedExtras;
          } catch (_) {
            if (session != _session) return;
            extras = null;
          }
          if (session != _session) return;
          extrasLoading = false;
        }
      } else {
        profile = null;
        extras = null;
      }
    } catch (failure) {
      if (session != _session) return;
      error = _message(failure);
      accountLoaded = true;
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> logout() async {
    if (_disposed) return;
    final session = ++_session;
    _searchToken++;
    _playlistToken++;
    _trackToken++;
    busy = true;
    error = null;
    notifyListeners();
    try {
      await provider.logout();
      if (session != _session) return;
      loggedIn = false;
      accountLoaded = true;
      profile = null;
      extras = null;
      playlists = const [];
      playlistsNext = null;
      activePlaylist = null;
      playlistTracks = const [];
      playlistNext = null;
      results = const [];
      resultsNext = null;
      searched = false;
      query = '';
    } catch (failure) {
      if (session != _session) return;
      error = _message(failure);
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> searchTracks(String raw) async {
    final value = raw.trim();
    if (_disposed || value.isEmpty) return;
    final session = _session;
    final token = ++_searchToken;
    searching = true;
    searched = true;
    // Do not retain transport parameters or sender IDs from shared URLs.
    final link = RegExp(r'https?://', caseSensitive: false).hasMatch(value);
    query = link ? '' : value;
    error = null;
    notifyListeners();
    try {
      final target = MusicShareLink.parse(value, platform);
      if (target != null && target.playlist) {
        results = const [];
        resultsNext = null;
        searched = false;
        showPlaylists = true;
        searching = false;
        await openPlaylist(
          MusicPlaylist(
            id: target.id,
            platform: platform,
            title: '分享歌单 ${target.id}',
            shared: true,
          ),
        );
        return;
      }
      final page = target == null
          ? await provider.search(value)
          : MusicPage(items: [await provider.sharedSong(target.id)], total: 1);
      if (session != _session || token != _searchToken) return;
      results = page.items;
      resultsNext = page.nextOffset;
    } catch (failure) {
      if (session != _session || token != _searchToken) return;
      error = _message(failure);
      results = const [];
      resultsNext = null;
    } finally {
      if (token == _searchToken) {
        searching = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreSearch() async {
    final offset = resultsNext;
    if (_disposed || searching || offset == null) return;
    final session = _session;
    final token = ++_searchToken;
    searching = true;
    error = null;
    notifyListeners();
    try {
      final page = await provider.search(query, offset: offset);
      if (session != _session || token != _searchToken) return;
      results = [...results, ...page.items];
      resultsNext = page.nextOffset;
    } catch (failure) {
      if (session != _session || token != _searchToken) return;
      error = _message(failure);
    } finally {
      if (token == _searchToken) {
        searching = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadPlaylists({bool more = false}) async {
    if (_disposed || loadingPlaylists) return;
    final offset = more ? playlistsNext : 0;
    if (more && offset == null) return;
    final session = _session;
    final token = ++_playlistToken;
    loadingPlaylists = true;
    error = null;
    notifyListeners();
    try {
      final page = await provider.playlists(offset: offset ?? 0);
      if (session != _session || token != _playlistToken) return;
      playlists = more ? [...playlists, ...page.items] : page.items;
      playlistsNext = page.nextOffset;
    } catch (failure) {
      if (session != _session || token != _playlistToken) return;
      error = _message(failure);
    } finally {
      if (token == _playlistToken) {
        loadingPlaylists = false;
        notifyListeners();
      }
    }
  }

  Future<void> openPlaylist(MusicPlaylist playlist) async {
    if (_disposed) return;
    final session = _session;
    final token = ++_trackToken;
    activePlaylist = playlist;
    playlistTracks = const [];
    playlistNext = null;
    loadingTracks = true;
    error = null;
    notifyListeners();
    try {
      final page = await provider.playlistTracks(playlist);
      if (session != _session || token != _trackToken) return;
      playlistTracks = page.items;
      playlistNext = page.nextOffset;
    } catch (failure) {
      if (session != _session || token != _trackToken) return;
      error = _message(failure);
    } finally {
      if (token == _trackToken) {
        loadingTracks = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMorePlaylistTracks() async {
    final playlist = activePlaylist;
    final offset = playlistNext;
    if (_disposed || playlist == null || offset == null || loadingTracks) {
      return;
    }
    final session = _session;
    final token = ++_trackToken;
    loadingTracks = true;
    error = null;
    notifyListeners();
    try {
      final page = await provider.playlistTracks(playlist, offset: offset);
      if (session != _session ||
          token != _trackToken ||
          activePlaylist?.key != playlist.key) {
        return;
      }
      playlistTracks = [...playlistTracks, ...page.items];
      playlistNext = page.nextOffset;
    } catch (failure) {
      if (session != _session || token != _trackToken) return;
      error = _message(failure);
    } finally {
      if (token == _trackToken) {
        loadingTracks = false;
        notifyListeners();
      }
    }
  }

  void closePlaylist() {
    if (_disposed) return;
    _trackToken++;
    activePlaylist = null;
    playlistTracks = const [];
    playlistNext = null;
    loadingTracks = false;
    error = null;
    notifyListeners();
  }

  Future<MusicPlaylist?> createPlaylist(String title) async {
    if (_disposed) return null;
    final session = _session;
    error = null;
    busy = true;
    notifyListeners();
    try {
      final created = await provider.createPlaylist(title);
      if (session != _session) return null;
      playlists = [created, ...playlists];
      return created;
    } catch (failure) {
      if (session == _session) error = _message(failure);
      return null;
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<bool> editPlaylist(
    MusicPlaylist playlist,
    String title,
    String description,
  ) async {
    if (_disposed) return false;
    final session = _session;
    error = null;
    busy = true;
    notifyListeners();
    try {
      final updated = await provider.editPlaylist(playlist, title, description);
      if (session != _session) return false;
      playlists = [
        for (final item in playlists) item.key == updated.key ? updated : item,
      ];
      if (activePlaylist?.key == updated.key) activePlaylist = updated;
      return true;
    } catch (failure) {
      if (session == _session) error = _message(failure);
      return false;
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<bool> deletePlaylist(MusicPlaylist playlist) async {
    if (_disposed) return false;
    final session = _session;
    error = null;
    busy = true;
    notifyListeners();
    try {
      await provider.deletePlaylist(playlist);
      if (session != _session) return false;
      playlists = [
        for (final item in playlists)
          if (item.key != playlist.key) item,
      ];
      if (activePlaylist?.key == playlist.key) closePlaylist();
      return true;
    } catch (failure) {
      if (session == _session) error = _message(failure);
      return false;
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<bool> unsubscribePlaylist(MusicPlaylist playlist) async {
    if (_disposed) return false;
    final session = _session;
    error = null;
    busy = true;
    notifyListeners();
    try {
      await provider.unsubscribePlaylist(playlist);
      if (session != _session) return false;
      playlists = [
        for (final item in playlists)
          if (item.key != playlist.key) item,
      ];
      if (activePlaylist?.key == playlist.key) closePlaylist();
      return true;
    } catch (failure) {
      if (session == _session) error = _message(failure);
      return false;
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<bool> addToPlaylist(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {
    if (_disposed) return false;
    final session = _session;
    error = null;
    busy = true;
    notifyListeners();
    try {
      await provider.addTracks(playlist, tracks);
      if (session != _session) return false;
      final updated = playlist.copyWith();
      if (activePlaylist?.key == playlist.key) {
        await _reloadPlaylist(updated);
      }
      return true;
    } catch (failure) {
      if (session == _session) error = _message(failure);
      return false;
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<bool> removeFromPlaylist(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) async {
    if (_disposed) return false;
    final session = _session;
    error = null;
    busy = true;
    notifyListeners();
    try {
      await provider.removeTracks(playlist, tracks);
      if (session != _session) return false;
      if (activePlaylist?.key == playlist.key) {
        // Deletion shifts server offsets. Restart pagination and keep offset
        // zero available for retry if the refreshed first page fails.
        playlistTracks = const [];
        playlistNext = 0;
        await _reloadPlaylist(playlist);
      }
      return true;
    } catch (failure) {
      if (session == _session) error = _message(failure);
      return false;
    } finally {
      if (session == _session) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> _reloadPlaylist(MusicPlaylist playlist) async {
    if (_disposed || activePlaylist?.key != playlist.key) return;
    final session = _session;
    final token = ++_trackToken;
    loadingTracks = true;
    notifyListeners();
    try {
      final page = await provider.playlistTracks(playlist);
      if (session != _session || token != _trackToken) return;
      playlistTracks = page.items;
      playlistNext = page.nextOffset;
    } catch (failure) {
      if (session == _session && token == _trackToken) {
        error = _message(failure);
      }
    } finally {
      if (token == _trackToken) {
        loadingTracks = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _session++;
    _searchToken++;
    _playlistToken++;
    _trackToken++;
    super.dispose();
  }
}
