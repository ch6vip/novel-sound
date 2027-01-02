import 'dart:convert';

import 'music_models.dart';

/// Shared parsing and write guards; missing ownership never grants permission.
class MusicPlaylistProtocol {
  const MusicPlaylistProtocol._();

  static MusicPlaylist? netease(Map<String, dynamic> row, String accountId) {
    final id = MusicJson.positiveIdText(row['id']);
    if (id.isEmpty) return null;
    final creator = MusicJson.mapOrNull(row['creator']);
    final owner = MusicJson.string(creator?['userId']);
    final own = accountId.isNotEmpty && owner == accountId;
    final collected = owner.isNotEmpty && !own;
    final cover = MusicJson.string(row['coverImgUrl']);
    final description = MusicJson.string(row['description']);
    final specialType = MusicJson.intOr(row['specialType'], -1);
    return MusicPlaylist(
      id: id,
      platform: MusicPlatform.netease,
      title: MusicJson.string(row['name']),
      coverUrl: cover == 'null' ? '' : cover,
      trackCount: MusicJson.intOr(row['trackCount'], 0),
      collected: collected,
      ownerId: owner,
      description: description == 'null' ? '' : description,
      kind: !own
          ? (collected
                ? MusicPlaylistKind.collected
                : MusicPlaylistKind.unknown)
          : specialType == 5
          ? MusicPlaylistKind.system
          : specialType == 0
          ? MusicPlaylistKind.owned
          : MusicPlaylistKind.unknown,
    );
  }

  static void requireOwned(
    MusicPlaylist playlist,
    MusicPlatform platform,
    String accountId,
  ) {
    if (playlist.platform != platform ||
        !playlist.editable ||
        accountId.isEmpty ||
        playlist.ownerId != accountId) {
      throw MusicProviderException('这个歌单无法编辑，请刷新后重试');
    }
  }

  static Set<String> neteasePlaylistTrackIds(Map<String, dynamic> row) {
    final entriesValue = row['trackIds'];
    if (entriesValue is! List) {
      throw MusicProviderException('歌单歌曲列表不可用');
    }
    final entries = entriesValue;
    final ids = <String>{};
    for (final item in entries) {
      final entry = MusicJson.mapOrNull(item);
      final id = MusicJson.positiveId(entry?['id']);
      if (id == null) {
        throw MusicProviderException('歌单歌曲信息不完整');
      }
      ids.add('$id');
    }
    if (MusicJson.intOr(row['trackCount'], entries.length) > entries.length) {
      throw MusicProviderException('歌单歌曲未完整返回');
    }
    return ids;
  }

  static String title(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > 40) {
      throw MusicProviderException('歌单名称请填写 1～40 个字');
    }
    return trimmed;
  }

  static Map<String, Object> neteaseTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks, {
    required bool add,
  }) {
    final ids = <int>[];
    for (final track in checkedTracks(playlist, tracks)) {
      final id = MusicJson.positiveId(track.id);
      if (id == null) {
        throw MusicProviderException('歌曲信息不完整，请重新搜索');
      }
      ids.add(id);
    }
    return {
      'op': add ? 'add' : 'del',
      'pid': playlist.id,
      'trackIds': MusicJson.encode(ids),
      'imme': 'true',
    };
  }

  static Map<String, Object> qqTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) {
    final metadata = _decodeMap(playlist.extra);
    final dirId = MusicJson.intOr(metadata['dirid'], 0);
    if (dirId <= 0 || dirId == 201) {
      throw MusicProviderException('这个歌单无法编辑');
    }
    final songs = <Map<String, Object>>[];
    for (final track in checkedTracks(playlist, tracks)) {
      if (track.numericId <= 0) {
        throw MusicProviderException('歌曲信息不完整，请重新搜索');
      }
      songs.add({'songId': track.numericId, 'songType': track.songType});
    }
    return {
      'dirId': dirId,
      'tid': MusicJson.integer(metadata['tid']) ?? 0,
      'bFmtUtf8': true,
      'v_songInfo': songs,
    };
  }

  static List<MusicTrack> checkedTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks,
  ) {
    if (tracks.isEmpty ||
        tracks.length > 100 ||
        tracks.any((track) => track.platform != playlist.platform)) {
      throw MusicProviderException('请从当前平台选择 1～100 首歌曲');
    }
    final seen = <String>{};
    return [
      for (final track in tracks)
        if (seen.add(track.key)) track,
    ];
  }

  static void requireQqWrite(Map<String, dynamic> data) {
    final code = MusicJson.intOr(data['retCode'], -1);
    if (code != 0) {
      throw MusicProviderException('QQ 音乐未完成修改（$code）', code);
    }
  }

  static void requireNeteaseWrite(Map<String, dynamic> data) {
    final code = MusicJson.intOr(data['code'], -1);
    if (code == 502) {
      throw MusicProviderException('歌曲已在歌单中', code);
    }
    if (code != 200) {
      throw MusicProviderException('网易云未完成修改（$code）', code);
    }
  }

  static Map<String, dynamic> _decodeMap(String raw) {
    if (raw.isEmpty) return const <String, dynamic>{};
    try {
      final value = jsonDecode(raw);
      return value is Map
          ? value.cast<String, dynamic>()
          : const <String, dynamic>{};
    } catch (_) {
      return const <String, dynamic>{};
    }
  }
}
