import 'music_models.dart';

/// Only the currently authenticated account may supply profile statistics.
class NeteaseAccountProfileParser {
  const NeteaseAccountProfileParser._();

  static MusicAccountProfile account(Map<String, dynamic> response) {
    final profile = MusicJson.map(response['profile']);
    final account = MusicJson.mapOrNull(response['account']);
    final accountId = MusicJson.positiveIdText(account?['id']);
    final profileId = MusicJson.positiveIdText(profile['userId']);
    final userId = accountId.isNotEmpty ? accountId : profileId;
    if (userId.isEmpty) {
      throw MusicProviderException('网易云登录已失效，请重新登录');
    }
    if (profileId.isNotEmpty && profileId != userId) {
      throw MusicProviderException('账号资料不匹配，请重试');
    }
    return MusicAccountProfile(
      userId: userId,
      nickname: _text(profile['nickname']),
      avatarUrl: _text(profile['avatarUrl']),
      signature: _text(profile['signature']),
    );
  }

  static MusicAccountProfile detail(
    Map<String, dynamic> response,
    MusicAccountProfile account,
  ) {
    final profile = MusicJson.mapOrNull(response['profile']);
    if (profile == null) throw MusicProviderException('账号资料暂不可用');
    if (MusicJson.positiveIdText(profile['userId']) != account.userId) {
      throw MusicProviderException('账号资料不匹配，请重试');
    }
    final nickname = _text(profile['nickname']);
    final avatar = _text(profile['avatarUrl']);
    return account.copyWith(
      nickname: nickname.isNotEmpty ? nickname : account.nickname,
      avatarUrl: avatar.isNotEmpty ? avatar : account.avatarUrl,
      signature: profile.containsKey('signature')
          ? _text(profile['signature'])
          : account.signature,
      level: _count(response['level'])?.clamp(0, 0x7fffffff),
      followingCount: _count(profile['follows']),
      followerCount: _count(profile['followeds']),
      playlistCount: _count(profile['playlistCount']),
      listenSongs: _count(response['listenSongs']),
      detailsLoaded: true,
    );
  }

  static MusicMembershipInfo? membership(
    Map<String, dynamic> response,
    String userId,
  ) {
    final data = MusicJson.mapOrNull(response['data']);
    if (data == null) throw MusicProviderException('会员信息暂不可用');
    if (data.containsKey('userId') &&
        MusicJson.positiveIdText(data['userId']) != userId) {
      throw MusicProviderException('会员账号不匹配，请重试');
    }
    final level = _count(data['redVipLevel'])?.clamp(0, 0x7fffffff);
    if (level == null) throw MusicProviderException('会员等级暂不可用');
    if (level == 0) return null;
    final icon = _imageUrl(_text(data['redVipLevelIcon']));
    return MusicMembershipInfo(level: level, iconUrl: icon);
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static int? _count(Object? value) {
    final parsed = MusicJson.integer(value);
    if (parsed == null || parsed < 0) return null;
    return parsed;
  }

  static String _imageUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null) return '';
    if (uri.userInfo.isNotEmpty) return '';
    if (!((uri.scheme == 'https' && uri.port == 443) ||
        (uri.scheme == 'http' && uri.port == 80))) {
      return '';
    }
    const roots = ['163.com', '126.net', '127.net', '163yun.com'];
    if (!roots.any((root) => uri.host == root || uri.host.endsWith('.$root'))) {
      return '';
    }
    return value;
  }
}
