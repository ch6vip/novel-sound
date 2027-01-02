import 'music_models.dart';

/// Extract identifiers locally. Never navigate to or request a pasted URL.
class MusicShareLink {
  const MusicShareLink(this.id, {required this.playlist});
  final String id;
  final bool playlist;

  static MusicShareLink? parse(String text, MusicPlatform platform) {
    final match = RegExp(
      r'''https?://[^\s<>"'，。；、）】]+''',
      caseSensitive: false,
    ).firstMatch(text);
    if (match == null) {
      if (RegExp(r'https?://', caseSensitive: false).hasMatch(text)) {
        throw MusicProviderException('分享链接地址无效');
      }
      return null;
    }
    if (match[0]!.contains('\\') || match[0]!.length > 8192) {
      throw MusicProviderException('分享链接地址无效');
    }
    final uri = Uri.tryParse(match[0]!);
    if (uri == null ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort && uri.port != (uri.scheme == 'https' ? 443 : 80)) {
      throw MusicProviderException('分享链接地址无效');
    }
    final isNetease = const {
      'music.163.com',
      'y.music.163.com',
      'm.music.163.com',
    }.contains(uri.host);
    final isQq = const {
      'y.qq.com',
      'i.y.qq.com',
      'm.y.qq.com',
      'c.y.qq.com',
    }.contains(uri.host);
    if (!isNetease && !isQq) {
      throw MusicProviderException('请粘贴网易云音乐或 QQ 音乐的完整歌曲、歌单链接');
    }
    final expected = isNetease ? MusicPlatform.netease : MusicPlatform.qq;
    if (expected != platform) {
      throw MusicProviderException('请切换到${expected.label}后再导入');
    }
    final page = uri.fragment.startsWith('/')
        ? Uri.tryParse(uri.fragment) ?? uri
        : uri;
    final path = page.path.toLowerCase();
    final segments = page.pathSegments.where((s) => s.isNotEmpty).toList();
    final last = segments.isEmpty
        ? ''
        : segments.last.replaceFirst(
            RegExp(r'\.html?$', caseSensitive: false),
            '',
          );
    final playlist = RegExp(
      r'/(playlist|taoge|songlist)(/|\.html?|$)',
    ).hasMatch(path);
    final song = RegExp(r'/(song|songdetail)(/|\.html?|$)').hasMatch(path);
    final query = page.queryParameters;
    final id = isNetease
        ? query['id'] ?? last
        : playlist
        ? query['id'] ?? query['disstid'] ?? query['taogeid'] ?? last
        : query['songmid'] ?? query['mid'] ?? last;
    final numeric =
        RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(id) && int.tryParse(id) != null;
    final valid = isNetease || playlist
        ? numeric
        : RegExp(r'^[A-Za-z0-9]{5,64}$').hasMatch(id) &&
              !const {'songdetail', 'song'}.contains(id.toLowerCase());
    if (song == playlist || !valid) {
      throw MusicProviderException('无法识别链接，请复制含歌曲或歌单编号的完整链接');
    }
    return MusicShareLink(id, playlist: playlist);
  }
}
