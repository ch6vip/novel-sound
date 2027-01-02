import 'music_models.dart';

/// Only documented fields of the authenticated QQ Music account are exposed.
class QqAccountProfileParser {
  const QqAccountProfileParser._();

  static MusicAccountProfile profile(
    String userId,
    String encryptedUin,
    Map<String, dynamic> response,
  ) {
    _checkEnvelope(response);
    if (_data(response, 'account') == null) {
      throw MusicProviderException('登录状态暂不可用，请重试');
    }
    final home = MusicJson.mapOrNull(
      MusicJson.mapOrNull(_data(response, 'home')?['Info'])?['BaseInfo'],
    );
    final gene = MusicJson.mapOrNull(_data(response, 'gene')?['UserInfoCard']);
    if (home == null && gene == null) {
      throw MusicProviderException('账号资料暂不可用');
    }
    final numericId = int.tryParse(userId);
    if (encryptedUin.isEmpty ||
        numericId == null ||
        numericId <= 0 ||
        (home != null && _text(home['EncryptedUin']) != encryptedUin) ||
        (gene != null && _text(gene['EncryptionAccount']) != encryptedUin)) {
      throw MusicProviderException('账号资料不匹配，请重试');
    }
    final following = _relationCount(_data(response, 'following'));
    final fans = _relationCount(_data(response, 'fans'));
    final homeNick = _text(home?['Name']);
    final geneNick = _text(gene?['NickName']);
    final homeAvatar = _imageUrl(_text(home?['Avatar']));
    final geneAvatar = _imageUrl(_text(gene?['HeadUrl']));
    return MusicAccountProfile(
      userId: userId,
      nickname: homeNick.isNotEmpty ? homeNick : geneNick,
      avatarUrl: homeAvatar.isNotEmpty ? homeAvatar : geneAvatar,
      signature: _text(gene?['Signature']),
      followingCount: following,
      followerCount: fans,
      detailsLoaded: gene != null && following != null && fans != null,
    );
  }

  static MusicAccountExtras extras(Map<String, dynamic> response) {
    _checkEnvelope(response);
    final vip = _data(response, 'membership');
    final soundPower = MusicJson.mapOrNull(
      _data(response, 'soundPower')?['powerInfo'],
    );
    final levelValue = _count(soundPower?['level']);
    final musicLevel = levelValue != null && levelValue <= 0x7fffffff
        ? levelValue
        : null;
    var membershipLoaded = true;
    MusicMembershipInfo? membership;
    try {
      membership = _membership(
        vip ?? (throw MusicProviderException('会员信息暂不可用')),
      );
    } on MusicProviderException {
      membershipLoaded = false;
      membership = null;
    }
    return MusicAccountExtras(
      membership: membership,
      musicLevel: musicLevel,
      musicLevelIconUrl: musicLevel != null
          ? _imageUrl(_text(soundPower?['icon']))
          : '',
      membershipLoaded: membershipLoaded,
      musicLevelLoaded: musicLevel != null,
    );
  }

  static MusicMembershipInfo? _membership(Map<String, dynamic> response) {
    final identity = MusicJson.mapOrNull(response['identity']);
    if (identity == null) throw MusicProviderException('会员信息暂不可用');
    final flags = [
      _count(response['svip']),
      _count(response['star']),
      _count(identity['HugeVip']),
      _count(identity['vip']),
    ];
    if (flags.every((flag) => flag == null)) {
      throw MusicProviderException('会员信息暂不可用');
    }
    final isActive = flags.any((flag) => flag != null && flag > 0);
    final levelValue = _count(identity['level']);
    final level = levelValue != null && levelValue <= 0x7fffffff
        ? levelValue
        : 0;
    if (!isActive && level == 0) return null;
    final label = (_count(response['svip']) ?? 0) > 0
        ? '超级会员'
        : (_count(identity['HugeVip']) ?? 0) > 0
        ? '豪华绿钻'
        : (_count(identity['vip']) ?? 0) > 0
        ? '绿钻'
        : (_count(response['star']) ?? 0) > 0
        ? '星级会员'
        : 'VIP';
    return MusicMembershipInfo(
      level: level,
      iconUrl: _imageUrl(_text(identity['icon'])),
      label: level > 0 ? '$label Lv.$level' : label,
      isActive: isActive,
    );
  }

  static void _checkEnvelope(Map<String, dynamic> response) {
    final code = MusicJson.intOr(response['code'], -1);
    if (code != 0) {
      throw MusicProviderException('QQ 音乐资料读取失败（$code）', code);
    }
  }

  static Map<String, dynamic>? _data(
    Map<String, dynamic> response,
    String name,
  ) {
    final item = MusicJson.mapOrNull(response[name]);
    if (item == null) return null;
    final code = MusicJson.intOr(item['code'], -1);
    final value = MusicJson.mapOrNull(item['data']);
    final businessCode = value == null ? 0 : MusicJson.intOr(value['code'], 0);
    const authErrors = {1000, 104400, 104401};
    if (authErrors.contains(code) || authErrors.contains(businessCode)) {
      throw MusicProviderException(
        'QQ 音乐登录已失效，请重新登录',
        authErrors.contains(code) ? code : businessCode,
      );
    }
    return code == 0 && businessCode == 0 ? value : null;
  }

  static int? _relationCount(Map<String, dynamic>? value) {
    if (value == null || MusicJson.intOr(value['LockFlag'], 0) != 0) {
      return null;
    }
    return _count(value['Total']);
  }

  static String _imageUrl(String value) {
    final url = Uri.tryParse(value);
    if (url == null || url.userInfo.isNotEmpty) return '';
    if (!((url.scheme == 'https' && url.port == 443) ||
        (url.scheme == 'http' && url.port == 80))) {
      return '';
    }
    const roots = {'qq.com', 'gtimg.cn', 'qpic.cn', 'qlogo.cn'};
    if (!roots.any((root) => url.host == root || url.host.endsWith('.$root'))) {
      return '';
    }
    return value;
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static int? _count(Object? value) {
    final parsed = MusicJson.integer(value);
    if (parsed == null || parsed < 0) return null;
    return parsed;
  }
}
