import 'music/music_models.dart';
import 'music/music_providers.dart';
import 'narration_mix.dart';

/// Resolves temporary online playback addresses on demand. Only a short-lived
/// in-memory cache is kept; addresses never enter saved queues or logs.
class ReadAloudOnlineMusic {
  ReadAloudOnlineMusic({this.providersOverride});

  static ReadAloudOnlineMusic instance = ReadAloudOnlineMusic();

  MusicProviders? providersOverride;
  MusicProviders get providers => providersOverride ?? MusicProviders.instance;
  set providers(MusicProviders value) => providersOverride = value;

  final Map<String, MusicPlaybackSource> _cache = {};
  final Map<String, Future<MusicPlaybackSource>> _inflight = {};

  String _key(LocalNarrationTrack track, bool preview) =>
      '${preview ? 'p' : 'f'}:${track.queueKey}';

  MusicPlaybackSource? peek(LocalNarrationTrack track, {bool preview = false}) {
    if (!track.isOnline) return null;
    final cached = _cache[_key(track, preview)];
    return cached != null && !cached.expired ? cached : null;
  }

  Future<MusicPlaybackSource> resolve(
    LocalNarrationTrack track, {
    bool preview = false,
  }) {
    if (!track.isOnline) {
      return Future.error(MusicProviderException('本地曲目不使用在线取址'));
    }
    final cached = peek(track, preview: preview);
    if (cached != null) return Future.value(cached);
    final key = _key(track, preview);
    final running = _inflight[key];
    if (running != null) return running;
    final provider = providers.forPlatform(track.platform);
    if (provider == null) {
      return Future.error(MusicProviderException('暂不支持此音乐平台'));
    }
    final future = () async {
      try {
        final music = track.toMusicTrack();
        final source = preview
            ? await provider.resolvePreview(music)
            : await provider.resolve(music);
        _cache[key] = source;
        return source;
      } finally {
        _inflight.remove(key);
      }
    }();
    _inflight[key] = future;
    return future;
  }

  void invalidate([LocalNarrationTrack? track]) {
    if (track == null) {
      _cache.clear();
      return;
    }
    _cache.remove(_key(track, false));
    _cache.remove(_key(track, true));
  }

  void clear() {
    _cache.clear();
    _inflight.clear();
  }
}
