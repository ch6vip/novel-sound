import 'music_models.dart';

/// QQMusicApi 0.8.2 song metadata and ordinary/standalone-preview resource
/// checks.
class QqPlaybackProtocol {
  const QqPlaybackProtocol._();

  static Map<String, dynamic>? trackInfo(
    Map<String, dynamic> response,
    String mid,
  ) {
    for (final item in MusicJson.list(response['tracks'])) {
      final track = MusicJson.mapOrNull(item);
      if (track != null && _text(track['mid']) == mid) return track;
    }
    return null;
  }

  static MusicTrack playbackTrack(
    MusicTrack original,
    Map<String, dynamic>? info,
  ) {
    if (info == null) return original;
    final seconds = MusicJson.intOr(info['interval'], 0);
    final file = MusicJson.mapOrNull(info['file']);
    final mediaMid = _text(file?['media_mid']);
    return original.copyWith(
      mediaId: _validMediaId(mediaMid) ? mediaMid : original.mediaId,
      songType: MusicJson.intOr(info['type'], original.songType),
      durationMs: seconds > 0 && seconds <= 0x7fffffffffffffff ~/ 1000
          ? seconds * 1000
          : original.durationMs,
    );
  }

  static String? previewFileName(Map<String, dynamic>? info) {
    final file = MusicJson.mapOrNull(info?['file']);
    if (file == null) return null;
    if (MusicJson.intOr(file['size_try'], 0) <= 0) return null;
    final vs = info?['vs'];
    final mid = vs is List && vs.isNotEmpty ? vs.first : null;
    if (mid is! String || !_validMediaId(mid)) return null;
    // try_begin/try_end do not describe the separately encoded RS02 timeline.
    return 'RS02$mid.mp3';
  }

  /// Null means the successful reply contains no usable URL, not a guessed
  /// resource.
  static String? mediaPath(
    Map<String, dynamic> response,
    String mid,
    String filename,
  ) {
    final rows = MusicJson.list(response['midurlinfo']);
    final info = rows.isEmpty ? null : MusicJson.mapOrNull(rows.first);
    if (info == null) return null;
    final code = MusicJson.intOr(info['result'], -1);
    if (code != 0) {
      throw MusicProviderException('QQ 音乐暂不可播放（$code）', code);
    }
    if ((info.containsKey('songmid') && _text(info['songmid']) != mid) ||
        (info.containsKey('filename') && _text(info['filename']) != filename)) {
      throw MusicProviderException('QQ 音乐音频资源不匹配');
    }
    final path = _text(info['purl']);
    if (path.isEmpty) return null;
    final base = path.split('?').first.split('#').first;
    final name = base.split('/').last;
    if (name != filename) {
      throw MusicProviderException('QQ 音乐音频资源不匹配');
    }
    return path;
  }

  static String? mediaAddress(String path, Object? servers) {
    if (servers is List) {
      final httpCandidates = <String>[];
      for (final item in servers) {
        if (item is! String) continue;
        final base = Uri.tryParse(item);
        if (base == null || !validMediaUrl(base.toString())) continue;
        final resolved = base.resolve(path);
        if (!validMediaUrl(resolved.toString())) continue;
        if (resolved.scheme == 'https') return resolved.toString();
        // Android's network security policy blocks cleartext upstream media;
        // prefer an HTTPS CDN entry and otherwise upgrade the same host.
        httpCandidates.add(
          resolved.replace(scheme: 'https', port: 443).toString(),
        );
      }
      if (httpCandidates.isNotEmpty) return httpCandidates.first;
    }
    if (!validMediaUrl(path)) return null;
    final parsed = Uri.parse(path);
    return parsed.scheme == 'https'
        ? path
        : parsed.replace(scheme: 'https', port: 443).toString();
  }

  static bool validMediaUrl(String value) {
    final url = Uri.tryParse(value);
    if (url == null || url.userInfo.isNotEmpty) return false;
    if (!((url.scheme == 'https' && url.port == 443) ||
        (url.scheme == 'http' && url.port == 80))) {
      return false;
    }
    return url.host == 'qq.com' || url.host.endsWith('.qq.com');
  }

  static bool _validMediaId(String value) =>
      value.isNotEmpty &&
      value.length <= 128 &&
      RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value);

  static String _text(Object? value) => value is String ? value : '';
}
