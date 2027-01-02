import 'music_models.dart';

/// Request fields and error mapping from the same upstream versions as the
/// music adapters.
class MusicPhoneProtocol {
  const MusicPhoneProtocol._();

  static Map<String, Object> neteaseSend(MusicPhoneLoginSession session) => {
    'ctcode': session.countryCode.trim().replaceFirst('+', ''),
    'cellphone': session.phone.trim(),
    'secrete': 'music_middleuser_pclogin',
  };

  static Map<String, Object> neteaseLogin(
    MusicPhoneLoginSession session,
    String code,
  ) => {
    'type': '1',
    'https': 'true',
    'phone': session.phone.trim(),
    'countrycode': session.countryCode.trim().replaceFirst('+', ''),
    'captcha': _checkedCode(code),
    'remember': 'true',
    'secureCaptcha': '',
  };

  static Map<String, Object> qqSend(MusicPhoneLoginSession session) => {
    'tmeAppid': 'qqmusic',
    'areaCode': session.countryCode.trim().replaceFirst('+', ''),
    'phoneNo': session.phone.trim(),
  };

  static Map<String, Object> qqLogin(
    MusicPhoneLoginSession session,
    String code,
  ) => {
    'code': _checkedCode(code),
    'loginMode': 1,
    'phoneNo': session.phone.trim(),
  };

  static MusicPhoneCodeResult neteaseSendResult(Map<String, dynamic> response) {
    if (MusicJson.intOr(response['code'], -1) == 200 &&
        response['data'] != false) {
      return const MusicPhoneCodeResult(MusicPhoneCodeState.sent, '验证码已发送');
    }
    final message = _message(response);
    if (message.contains('频繁')) {
      return const MusicPhoneCodeResult(
        MusicPhoneCodeState.rateLimited,
        '操作过于频繁，请稍后重试',
      );
    }
    if (['安全', '实名', '验证', '绑定'].any(message.contains)) {
      return const MusicPhoneCodeResult(
        MusicPhoneCodeState.securityRequired,
        '需要验证账号，请在网易云音乐完成后重试',
      );
    }
    final code = MusicJson.intOr(response['code'], -1);
    throw MusicProviderException('网易云验证码发送失败（$code），请在官方客户端检查账号', code);
  }

  static MusicProviderException neteaseLoginError(
    Map<String, dynamic> response,
  ) {
    final code = MusicJson.intOr(response['code'], -1);
    final message = _message(response);
    final reason = message.contains('频繁')
        ? '操作过于频繁，请稍后重试'
        : message.contains('验证码')
        ? '验证码错误或已失效，请重新获取'
        : '网易云登录失败（$code），请在官方客户端完成账号或安全验证';
    return MusicProviderException(reason, code);
  }

  static MusicPhoneCodeResult qqSendResult(Map<String, dynamic> response) {
    final code = MusicJson.intOr(response['code'], -1);
    switch (code) {
      case 0:
        return const MusicPhoneCodeResult(MusicPhoneCodeState.sent, '验证码已发送');
      case 20276:
        final data = MusicJson.mapOrNull(response['data']);
        return MusicPhoneCodeResult(
          MusicPhoneCodeState.securityRequired,
          '请先完成安全验证',
          securityUrl: safeSecurityUrl(
            MusicJson.text(data?['securityURL']),
            MusicPlatform.qq,
          ),
        );
      case 100001:
        return const MusicPhoneCodeResult(
          MusicPhoneCodeState.rateLimited,
          '操作过于频繁，请稍后重试',
        );
      default:
        throw MusicProviderException('QQ 音乐验证码发送失败（$code），请在官方客户端检查账号', code);
    }
  }

  static MusicProviderException qqLoginError(int code) {
    final message = switch (code) {
      20271 => '验证码错误或已失效，请重新获取',
      20272 || 20274 => '账号绑定未完成，请在 QQ 音乐处理后重试',
      20276 => '需要安全验证，请在 QQ 音乐完成后重试',
      20277 || 20278 || 20450 => '账号受限，请在 QQ 音乐完成身份或安全验证',
      20279 => '登录设备数量已达限制，请在 QQ 音乐管理设备',
      100001 || 104604 => '操作过于频繁，请稍后重试',
      _ => 'QQ 音乐登录失败（$code），请在官方客户端检查账号',
    };
    return MusicProviderException(message, code);
  }

  static int qqLoginType(Map<String, dynamic> credential) {
    if (credential.containsKey('loginType')) {
      return MusicJson.intOr(credential['loginType'], 0);
    }
    final key = MusicJson.text(credential['musickey']);
    return key.startsWith('W_X') ? 1 : 2;
  }

  static Map<String, Object> qqRefreshParameters(
    Map<String, dynamic> credential,
  ) {
    final type = qqLoginType(credential);
    final parameters = <String, Object>{
      'openid': MusicJson.text(credential['openid']),
      'refresh_token': MusicJson.text(credential['refresh_token']),
      'musickey': MusicJson.text(credential['musickey']),
      'refresh_key': MusicJson.text(credential['refresh_key']),
      'loginMode': 2,
    };
    if (type != 1) {
      parameters['access_token'] = MusicJson.text(credential['access_token']);
      parameters['expired_in'] =
          MusicJson.integer(credential['expired_at']) ?? 0;
      parameters['musicid'] = MusicJson.integer(credential['musicid']) ?? 0;
    }
    if (type != 2) {
      final strId = MusicJson.text(credential['str_musicid']);
      parameters['str_musicid'] = strId.isNotEmpty
          ? strId
          : MusicJson.text(credential['musicid']);
      parameters['unionid'] = MusicJson.text(credential['unionid']);
    }
    return parameters;
  }

  static String safeSecurityUrl(String raw, MusicPlatform platform) {
    if (raw.length > 8192 || RegExp(r'[\\\x00-\x20\x7f]').hasMatch(raw)) {
      return '';
    }
    final url = Uri.tryParse(raw);
    if (url == null) return '';
    if (url.scheme != 'https' ||
        url.port != 443 ||
        url.userInfo.isNotEmpty ||
        url.host.isEmpty) {
      return '';
    }
    final roots = platform == MusicPlatform.qq
        ? const ['qq.com', 'tencentmusic.com']
        : const ['163.com', '126.net'];
    if (!roots.any((root) => url.host == root || url.host.endsWith('.$root'))) {
      return '';
    }
    return raw;
  }

  static String _message(Map<String, dynamic> response) {
    final message = MusicJson.text(response['message']);
    return message.isNotEmpty ? message : MusicJson.text(response['msg']);
  }

  static String _checkedCode(String code) {
    final trimmed = code.trim();
    if (!RegExp(r'^[0-9]{4,8}$').hasMatch(trimmed)) {
      throw MusicProviderException('请输入正确的验证码');
    }
    return trimmed;
  }
}
