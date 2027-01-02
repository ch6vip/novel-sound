import 'dart:convert';
import 'dart:typed_data';

/// Platforms that can provide background music for read-aloud playback.
enum MusicPlatform {
  netease('网易云'),
  qq('QQ 音乐'),
  local('本地');

  const MusicPlatform(this.label);
  final String label;

  static MusicPlatform parse(Object? value) {
    final name = value is String ? value : '';
    return MusicPlatform.values.firstWhere(
      (platform) => platform.name == name,
      orElse: () => MusicPlatform.local,
    );
  }
}

class MusicAccountProfile {
  const MusicAccountProfile({
    required this.userId,
    this.nickname = '',
    this.avatarUrl = '',
    this.signature = '',
    this.level,
    this.followingCount,
    this.followerCount,
    this.playlistCount,
    this.listenSongs,
    this.detailsLoaded = false,
  });
  final String userId, nickname, avatarUrl, signature;
  final int? level;
  final int? followingCount, followerCount, playlistCount, listenSongs;
  final bool detailsLoaded;

  MusicAccountProfile copyWith({
    String? nickname,
    String? avatarUrl,
    String? signature,
    int? level,
    int? followingCount,
    int? followerCount,
    int? playlistCount,
    int? listenSongs,
    bool? detailsLoaded,
  }) => MusicAccountProfile(
    userId: userId,
    nickname: nickname ?? this.nickname,
    avatarUrl: avatarUrl ?? this.avatarUrl,
    signature: signature ?? this.signature,
    level: level ?? this.level,
    followingCount: followingCount ?? this.followingCount,
    followerCount: followerCount ?? this.followerCount,
    playlistCount: playlistCount ?? this.playlistCount,
    listenSongs: listenSongs ?? this.listenSongs,
    detailsLoaded: detailsLoaded ?? this.detailsLoaded,
  );
}

class MusicMembershipInfo {
  const MusicMembershipInfo({
    required this.level,
    this.iconUrl = '',
    this.label = '',
    this.isActive,
  });
  final int level;
  final String iconUrl, label;
  final bool? isActive;
}

class MusicAccountExtras {
  const MusicAccountExtras({
    this.membership,
    this.musicLevel,
    this.musicLevelIconUrl = '',
    this.membershipLoaded = true,
    this.musicLevelLoaded = true,
  });
  final MusicMembershipInfo? membership;
  final int? musicLevel;
  final String musicLevelIconUrl;
  final bool membershipLoaded, musicLevelLoaded;
}

/// Catalogue metadata. A nullable [isVip] means the platform gave no clear
/// VIP marker; it never decides playback permission.
class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.platform,
    required this.title,
    this.artist = '',
    this.album = '',
    this.coverUrl = '',
    this.durationMs = 0,
    this.mediaId = '',
    this.songType = 0,
    this.numericId = 0,
    this.isVip,
  });
  final String id;
  final MusicPlatform platform;
  final String title, artist, album, coverUrl;
  final int durationMs;
  final String mediaId;
  final int songType, numericId;
  final bool? isVip;
  String get key => '${platform.name}:$id';

  MusicTrack copyWith({
    String? title,
    String? artist,
    String? album,
    String? coverUrl,
    int? durationMs,
    String? mediaId,
    int? songType,
    int? numericId,
    bool? isVip,
  }) => MusicTrack(
    id: id,
    platform: platform,
    title: title ?? this.title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    coverUrl: coverUrl ?? this.coverUrl,
    durationMs: durationMs ?? this.durationMs,
    mediaId: mediaId ?? this.mediaId,
    songType: songType ?? this.songType,
    numericId: numericId ?? this.numericId,
    isVip: isVip ?? this.isVip,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'platform': platform.name,
    'title': title,
    if (artist.isNotEmpty) 'artist': artist,
    if (album.isNotEmpty) 'album': album,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    'durationMs': durationMs,
    if (mediaId.isNotEmpty) 'mediaId': mediaId,
    if (songType != 0) 'songType': songType,
    if (numericId != 0) 'numericId': numericId,
    if (isVip != null) 'isVip': isVip,
  };

  factory MusicTrack.fromJson(Map raw) => MusicTrack(
    id: raw['id'] as String,
    platform: MusicPlatform.parse(raw['platform']),
    title: raw['title'] as String? ?? '',
    artist: raw['artist'] as String? ?? '',
    album: raw['album'] as String? ?? '',
    coverUrl: raw['coverUrl'] as String? ?? '',
    durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
    mediaId: raw['mediaId'] as String? ?? '',
    songType: (raw['songType'] as num?)?.toInt() ?? 0,
    numericId: (raw['numericId'] as num?)?.toInt() ?? 0,
    isVip: raw['isVip'] is bool ? raw['isVip'] as bool : null,
  );
}

enum MusicPlaylistKind { unknown, system, owned, collected }

class MusicPlaylist {
  const MusicPlaylist({
    required this.id,
    required this.platform,
    required this.title,
    this.coverUrl = '',
    this.trackCount = 0,
    this.collected = false,
    this.extra = '',
    this.ownerId = '',
    this.description = '',
    this.kind = MusicPlaylistKind.unknown,
    this.shared = false,
  });
  final String id;
  final MusicPlatform platform;
  final String title, coverUrl;
  final int trackCount;
  final bool collected;
  final String extra, ownerId, description;
  final MusicPlaylistKind kind;
  final bool shared;
  String get key => '${platform.name}:$id';
  bool get editable =>
      !shared &&
      kind == MusicPlaylistKind.owned &&
      !collected &&
      ownerId.isNotEmpty;

  MusicPlaylist copyWith({String? title, String? description}) => MusicPlaylist(
    id: id,
    platform: platform,
    title: title ?? this.title,
    coverUrl: coverUrl,
    trackCount: trackCount,
    collected: collected,
    extra: extra,
    ownerId: ownerId,
    description: description ?? this.description,
    kind: kind,
    shared: shared,
  );
}

class MusicPage<T> {
  const MusicPage({required this.items, this.nextOffset, this.total});
  final List<T> items;
  final int? nextOffset, total;
}

/// A temporary media address. It is never persisted with a queue or logged.
class MusicPlaybackSource {
  const MusicPlaybackSource({
    required this.url,
    this.headers = const {},
    this.expiresAt = 0,
    this.preview,
    this.fullDurationMs = 0,
    this.standalonePreview = false,
  });
  final String url;
  final Map<String, String> headers;
  final int expiresAt;
  final bool? preview;
  final int fullDurationMs;
  final bool standalonePreview;

  bool get expired =>
      expiresAt > 0 &&
      DateTime.now().millisecondsSinceEpoch >= expiresAt - 15000;
}

class MusicLoginChallenge {
  const MusicLoginChallenge({
    required this.id,
    this.qrContent = '',
    this.image,
    required this.expiresAt,
  });
  final String id, qrContent;
  final Uint8List? image;
  final int expiresAt;
  bool get expired => DateTime.now().millisecondsSinceEpoch >= expiresAt;
}

enum MusicLoginState {
  waitingScan,
  waitingConfirmation,
  authenticated,
  expired,
  failed,
}

class MusicLoginResult {
  const MusicLoginResult(this.state, [this.message = '']);
  final MusicLoginState state;
  final String message;
}

enum MusicPhoneCodeState { sent, securityRequired, rateLimited }

class MusicPhoneCodeResult {
  const MusicPhoneCodeResult(this.state, this.message, {this.securityUrl = ''});
  final MusicPhoneCodeState state;
  final String message;
  final String securityUrl;
}

class MusicProviderException implements Exception {
  MusicProviderException(this.message, [this.platformCode]);
  final String message;
  final int? platformCode;

  @override
  String toString() => message;
}

/// Raised when a visible login flow was cancelled or replaced by a new one.
class MusicCancelled implements Exception {
  const MusicCancelled([this.message = '音乐登录已取消']);
  final String message;

  @override
  String toString() => message;
}

class MusicPhoneLoginSession {
  MusicPhoneLoginSession(String phone, String countryCode)
    : phone = phone.trim(),
      countryCode = countryCode.trim().replaceFirst('+', '');
  final String phone;
  final String countryCode;
  MusicPlatform? _platform;
  bool _cancelled = false, _committed = false, _codeSent = false;

  void bind(MusicPlatform platform) {
    requireActive();
    if (!RegExp(r'^[0-9]{5,15}$').hasMatch(phone.trim()) ||
        !RegExp(r'^[0-9]{1,4}$').hasMatch(countryCode.trim())) {
      throw MusicProviderException('请输入正确的手机号和区号');
    }
    if (_platform != null && _platform != platform) {
      throw MusicProviderException('登录方式已变化，请重新获取验证码');
    }
    _platform = platform;
  }

  void requireActive({bool requireCode = false}) {
    if (_cancelled || _committed) {
      throw const MusicCancelled('音乐登录已结束');
    }
    if (requireCode && !_codeSent) {
      throw MusicProviderException('请先获取验证码');
    }
  }

  void markCodeSent(bool sent) {
    requireActive();
    _codeSent = sent;
  }

  bool commitIfActive(void Function() commit) {
    if (_cancelled || _committed) return false;
    commit();
    _committed = true;
    return true;
  }

  void cancel() {
    if (!_committed) _cancelled = true;
  }
}

/// JSON helpers shared by provider ports. Values are kept strictly checked so
/// malformed responses never turn into invented catalogue metadata.
class MusicJson {
  const MusicJson._();
  static Map<String, dynamic> map(Object? value) =>
      value is Map ? value.cast<String, dynamic>() : const <String, dynamic>{};
  static Map<String, dynamic>? mapOrNull(Object? value) =>
      value is Map ? value.cast<String, dynamic>() : null;
  static List<dynamic> list(Object? value) =>
      value is List ? value : const <dynamic>[];
  static String text(Object? value) => value is String ? value : '';

  /// Mimics JSONObject.optString for scalar values (numbers become text).
  static String string(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is num || value is bool) return '$value';
    return '';
  }

  static String? textOrNull(Object? value) => value is String ? value : null;
  static bool isNullOrMissing(Object? value) => value == null;
  static int? integer(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static int intOr(Object? value, int fallback) => integer(value) ?? fallback;
  static int? positiveId(Object? value) {
    final n = integer(value);
    return n != null && n > 0 ? n : null;
  }

  static String positiveIdText(Object? value) {
    final n = positiveId(value);
    return n == null ? '' : '$n';
  }

  static bool boolean(Object? value) => value == true;
  static String encode(Object? value) => jsonEncode(value);
}
