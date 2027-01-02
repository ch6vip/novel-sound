import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import 'music/music_models.dart';

enum Score {
  off('关闭'),
  dawn('晨光'),
  night('静夜'),
  mist('迷雾');

  const Score(this.label);
  final String label;
}

enum Ambience {
  off('关闭'),
  rain('细雨'),
  surf('海浪'),
  grove('林鸟');

  const Ambience(this.label);
  final String label;
}

enum NarrationMusicMode {
  list('列表循环'),
  one('单曲循环'),
  shuffle('随机播放');

  const NarrationMusicMode(this.label);
  final String label;
}

class LocalNarrationReference {
  const LocalNarrationReference({
    required this.uri,
    required this.rootUri,
    required this.name,
    this.size,
    this.modifiedMs,
    this.digest = '',
  });
  final String uri, rootUri, name, digest;
  final int? size, modifiedMs;
  factory LocalNarrationReference.fromJson(Map raw) => LocalNarrationReference(
    uri: raw['uri'] as String,
    rootUri: raw['rootUri'] as String,
    name: raw['name'] as String,
    size: (raw['size'] as num?)?.toInt(),
    modifiedMs: (raw['modifiedMs'] as num?)?.toInt(),
    digest: raw['digest'] as String? ?? '',
  );
  Map<String, Object> toJson() => {
    'uri': uri,
    'rootUri': rootUri,
    'name': name,
    'size': ?size,
    'modifiedMs': ?modifiedMs,
    'digest': digest,
  };
}

class LocalNarrationTrack {
  const LocalNarrationTrack({
    required this.id,
    required this.title,
    required this.path,
    this.bytes = 0,
    this.reference,
    this.artist = '',
    this.album = '',
    this.mime = '',
    this.coverPath = '',
    this.durationMs,
    this.modifiedMs,
    this.platform = MusicPlatform.local,
    this.coverUrl = '',
    this.mediaId = '',
    this.songType = 0,
    this.numericId = 0,
    this.isVip,
  });
  final String id, title, path;
  final int bytes;
  final LocalNarrationReference? reference;
  final String artist, album, mime, coverPath;
  final int? durationMs, modifiedMs;
  final MusicPlatform platform;
  final String coverUrl, mediaId;
  final int songType, numericId;
  final bool? isVip;

  bool get isOnline => platform != MusicPlatform.local;

  /// Stable queue identity. Local tracks keep their historical id.
  String get queueKey => isOnline ? '${platform.name}:$id' : id;

  /// Native player identity: local ids stay unchanged, online tracks use the
  /// platform-prefixed queue key so two platforms never alias each other.
  String get nativeTrackId => isOnline ? queueKey : id;

  String get source => reference?.uri ?? path;

  MusicTrack toMusicTrack() => MusicTrack(
    id: id,
    platform: platform,
    title: title,
    artist: artist,
    album: album,
    coverUrl: coverUrl,
    durationMs: durationMs ?? 0,
    mediaId: mediaId,
    songType: songType,
    numericId: numericId,
    isVip: isVip,
  );

  factory LocalNarrationTrack.fromMusicTrack(MusicTrack track) =>
      LocalNarrationTrack(
        id: track.id,
        title: track.title,
        path: '',
        platform: track.platform,
        artist: track.artist,
        album: track.album,
        coverUrl: track.coverUrl,
        durationMs: track.durationMs > 0 ? track.durationMs : null,
        mediaId: track.mediaId,
        songType: track.songType,
        numericId: track.numericId,
        isVip: track.isVip,
      );

  LocalNarrationTrack copyWith({
    String? title,
    String? artist,
    String? album,
    String? path,
    LocalNarrationReference? reference,
    int? bytes,
    int? durationMs,
    int? modifiedMs,
    String? mime,
    String? coverPath,
    bool? isVip,
  }) => LocalNarrationTrack(
    id: id,
    title: title ?? this.title,
    path: path ?? this.path,
    reference: reference ?? this.reference,
    bytes: bytes ?? this.bytes,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    durationMs: durationMs ?? this.durationMs,
    modifiedMs: modifiedMs ?? this.modifiedMs,
    mime: mime ?? this.mime,
    coverPath: coverPath ?? this.coverPath,
    platform: platform,
    coverUrl: coverUrl,
    mediaId: mediaId,
    songType: songType,
    numericId: numericId,
    isVip: isVip ?? this.isVip,
  );
  factory LocalNarrationTrack.fromJson(Map raw) => LocalNarrationTrack(
    id: raw['id'] as String,
    title: raw['title'] as String,
    path: raw['path'] as String? ?? '',
    bytes: raw['bytes'] as int? ?? 0,
    reference: raw['reference'] is Map
        ? LocalNarrationReference.fromJson(raw['reference'] as Map)
        : null,
    artist: raw['artist'] as String? ?? '',
    album: raw['album'] as String? ?? '',
    mime: raw['mime'] as String? ?? '',
    coverPath: raw['coverPath'] as String? ?? '',
    durationMs: (raw['durationMs'] as num?)?.toInt(),
    modifiedMs: (raw['modifiedMs'] as num?)?.toInt(),
    platform: MusicPlatform.parse(raw['platform']),
    coverUrl: raw['coverUrl'] as String? ?? '',
    mediaId: raw['mediaId'] as String? ?? '',
    songType: (raw['songType'] as num?)?.toInt() ?? 0,
    numericId: (raw['numericId'] as num?)?.toInt() ?? 0,
    isVip: raw['isVip'] is bool ? raw['isVip'] as bool : null,
  );
  Map<String, Object> toJson() => {
    'id': id,
    'title': title,
    'path': path,
    'bytes': bytes,
    'reference': ?reference?.toJson(),
    if (artist.isNotEmpty) 'artist': artist,
    if (album.isNotEmpty) 'album': album,
    if (mime.isNotEmpty) 'mime': mime,
    if (coverPath.isNotEmpty) 'coverPath': coverPath,
    'durationMs': ?durationMs,
    'modifiedMs': ?modifiedMs,
    if (isOnline) 'platform': platform.name,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (mediaId.isNotEmpty) 'mediaId': mediaId,
    if (songType != 0) 'songType': songType,
    if (numericId != 0) 'numericId': numericId,
    'isVip': ?isVip,
  };
}

/// Built-in identifiers and explicitly imported app-owned tracks form the mix.
class NarrationMix {
  const NarrationMix({
    this.score = Score.off,
    this.effect = Ambience.off,
    this.musicVolume = .22,
    this.effectVolume = .16,
    this.localQueue = const [],
    this.localIndex = 0,
    this.localEnabled = false,
    this.musicMode = NarrationMusicMode.list,
  });
  final Score score;
  final Ambience effect;
  final double musicVolume, effectVolume;
  final List<LocalNarrationTrack> localQueue;
  final int localIndex;
  final bool localEnabled;
  final NarrationMusicMode musicMode;
  LocalNarrationTrack? get localTrack => localQueue.isEmpty
      ? null
      : localQueue[localIndex.clamp(0, localQueue.length - 1)];
  bool get enabled =>
      score != Score.off ||
      effect != Ambience.off ||
      (localEnabled && localTrack != null);

  static final _invalidLocalText = RegExp(r'[\x00-\x1f\x7f]');
  static final _networkId = RegExp(r'^https?:', caseSensitive: false);

  static Map<String, String> _nativeEntry(LocalNarrationTrack track) {
    final path = track.source;
    if (track.isOnline ||
        path.length > 8192 ||
        track.id.length > 512 ||
        track.id.trim().isEmpty ||
        _invalidLocalText.hasMatch(path) ||
        _invalidLocalText.hasMatch(track.id) ||
        _networkId.hasMatch(track.id)) {
      return const {};
    }
    if (!path.startsWith('/') || path.startsWith('//')) {
      if (!path.startsWith('content://')) return const {};
      final uri = Uri.tryParse(path);
      if (uri == null ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment) {
        return const {};
      }
    }
    return {'id': track.id, 'path': path};
  }

  /// A stopped service can advance the cursor, but cannot supply new sources.
  NarrationMix restoreNativeIndex(Object? saved) {
    if (!localEnabled || saved is! Map || saved['localEnabled'] != true) {
      return this;
    }
    final queue = saved['localQueue'];
    final index = saved['localIndex'];
    if (queue is! List ||
        queue.length != localQueue.length ||
        queue.length > 1000 ||
        index is! int ||
        index < 0 ||
        index >= queue.length ||
        index == localIndex) {
      return this;
    }
    for (var i = 0; i < queue.length; i++) {
      final entry = queue[i];
      final expected = _nativeEntry(localQueue[i]);
      if (entry is! Map ||
          entry.length != expected.length ||
          (i == index && expected.isEmpty) ||
          entry['id'] != expected['id'] ||
          entry['path'] != expected['path']) {
        return this;
      }
    }
    return copyWith(localIndex: index);
  }

  /// Only stable local references belong in a service intent or a saved plan.
  /// Keep holes in mixed queues so a cloud song never becomes a different song.
  Map<String, Object> nativeSettings() {
    final queue = <Map<String, String>>[];
    var remaining = 256 * 1024 - 2;
    final useQueue = localEnabled;
    if (useQueue) {
      for (final track in localQueue.take(1000)) {
        final entry = _nativeEntry(track);
        final cost = utf8.encode(jsonEncode(entry)).length + 1;
        if (remaining < cost) break;
        remaining -= cost;
        queue.add(entry);
      }
    }
    final complete = queue.length == localQueue.length;
    return {
      'score': useQueue ? 'off' : score.name,
      'effect': effect.name,
      'musicVolume': musicVolume,
      'effectVolume': effectVolume,
      'localEnabled': useQueue,
      'musicMode': musicMode.name,
      'localQueue': complete ? queue : const [],
      'localIndex': useQueue && complete && queue.isNotEmpty ? localIndex : -1,
    };
  }

  NarrationMix copyWith({
    Score? score,
    Ambience? effect,
    double? musicVolume,
    double? effectVolume,
    List<LocalNarrationTrack>? localQueue,
    int? localIndex,
    bool? localEnabled,
    NarrationMusicMode? musicMode,
  }) => NarrationMix(
    score: score ?? this.score,
    effect: effect ?? this.effect,
    musicVolume: musicVolume ?? this.musicVolume,
    effectVolume: effectVolume ?? this.effectVolume,
    localQueue: List.unmodifiable(localQueue ?? this.localQueue),
    localIndex: localIndex ?? this.localIndex,
    localEnabled: localEnabled ?? (score != null ? false : this.localEnabled),
    musicMode: musicMode ?? this.musicMode,
  );

  Map<String, Object> levels(
    double gain, {
    String? onlineUrl,
    Map<String, String>? onlineHeaders,
  }) => {
    'score': localEnabled && localTrack != null ? 'off' : score.name,
    'effect': effect.name,
    'musicVolume': musicVolume * gain,
    'effectVolume': effectVolume * gain,
    if (localEnabled && localTrack != null) ...{
      if (!localTrack!.isOnline)
        'musicPath': localTrack!.source
      else if (onlineUrl != null) ...{
        'musicPath': onlineUrl,
        'musicOnline': true,
        if (onlineHeaders != null && onlineHeaders.isNotEmpty)
          'headers': onlineHeaders,
      },
      'musicTrackId': localTrack!.nativeTrackId,
      'musicLoop': musicMode == NarrationMusicMode.one,
    },
  };

  NarrationMix nextLocalTrack({bool previous = false, math.Random? random}) {
    if (localQueue.isEmpty) return this;
    var next = (localIndex + (previous ? -1 : 1)) % localQueue.length;
    if (musicMode == NarrationMusicMode.shuffle && localQueue.length > 1) {
      final offset =
          1 + (random ?? math.Random()).nextInt(localQueue.length - 1);
      next = (localIndex + offset) % localQueue.length;
    }
    return copyWith(localIndex: next);
  }

  NarrationMix match(String raw) {
    final obj = jsonDecode(
      raw
          .trim()
          .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
          .replaceFirst(RegExp(r'\s*```$'), ''),
    );
    if (obj is! Map) throw const FormatException();
    final music = Score.values.where((s) => s.name == obj['score']).firstOrNull;
    final sound = Ambience.values
        .where((s) => s.name == obj['effect'])
        .firstOrNull;
    if (music == null || sound == null) throw const FormatException();
    return copyWith(score: music, effect: sound);
  }

  static String excerpt(String text, int end) {
    final prefix = text.substring(0, end.clamp(0, text.length));
    final from = (prefix.length - 320).clamp(0, prefix.length);
    final skip = from > 0 && (prefix.codeUnitAt(from) & 0xfc00) == 0xdc00;
    return prefix.substring(from + (skip ? 1 : 0)).trim();
  }

  static Future<NarrationMix> load(String book) async {
    const defaults = NarrationMix();
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('narration_mix_v1_$book');
      if (raw == null) return defaults;
      final data = jsonDecode(raw) as Map;
      double gain(String key, double fallback) {
        final n = data[key];
        return n is num && n.isFinite ? n.clamp(0, .6).toDouble() : fallback;
      }

      return defaults
          .match(raw)
          .copyWith(
            musicVolume: gain('musicVolume', defaults.musicVolume),
            effectVolume: gain('effectVolume', defaults.effectVolume),
            localQueue: [
              for (final item in data['localQueue'] as List? ?? const [])
                if (item is Map) LocalNarrationTrack.fromJson(item),
            ],
            localIndex: data['localIndex'] is int
                ? data['localIndex'] as int
                : 0,
            localEnabled: data['localEnabled'] == true,
            musicMode:
                NarrationMusicMode.values
                    .where((m) => m.name == data['musicMode'])
                    .firstOrNull ??
                NarrationMusicMode.list,
          );
    } catch (_) {
      return defaults;
    }
  }

  Future<bool> save(String book) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.setString(
      'narration_mix_v1_$book',
      jsonEncode({
        ...levels(1),
        'score': score.name,
        if (localQueue.isNotEmpty || localEnabled) ...{
          'localQueue': [for (final track in localQueue) track.toJson()],
          'localIndex': localIndex,
          'localEnabled': localEnabled,
          'musicMode': musicMode.name,
        },
      }),
    );
  }
}
