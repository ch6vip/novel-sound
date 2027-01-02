import 'music_models.dart';

/// QQ Music's web WeChat grant. QR identifiers and authorization codes stay
/// in memory only.
class QqWechatLoginProtocol {
  const QqWechatLoginProtocol._();
  static const appId = 'wx48db31d50e334801';

  static String authorizationUrl(
    String state,
  ) => Uri.https('open.weixin.qq.com', '/connect/qrconnect', {
    'appid': appId,
    'redirect_uri':
        'https://y.qq.com/portal/wx_redirect.html?login_type=2&surl=https://y.qq.com/',
    'response_type': 'code',
    'scope': 'snsapi_login',
    'state': state,
  }).toString();

  static String identifier(String html) {
    final match = RegExp(
      r'''(?:uuid\s*=\s*["']?|/connect/qrcode/)([A-Za-z0-9_=-]{8,128})(?=["'&<>\s])''',
    ).firstMatch(html);
    final value = match?.group(1);
    if (value == null) throw MusicProviderException('获取微信登录二维码失败');
    return value;
  }

  static (MusicLoginState, String) result(String text) {
    final status = int.tryParse(
      RegExp(
            r'window\.wx_errcode\s*=\s*(\d+)\s*;',
          ).firstMatch(text)?.group(1) ??
          '',
    );
    final MusicLoginState state;
    switch (status) {
      case 408:
        state = MusicLoginState.waitingScan;
      case 404:
        state = MusicLoginState.waitingConfirmation;
      case 402:
        state = MusicLoginState.expired;
      case 403:
        state = MusicLoginState.failed;
      case 405:
        state = MusicLoginState.authenticated;
      default:
        throw MusicProviderException('微信登录状态异常，请刷新二维码');
    }
    if (state != MusicLoginState.authenticated) {
      return (state, '');
    }
    final code = RegExp(
      r'''window\.wx_code\s*=\s*['"]([A-Za-z0-9_-]{1,512})['"]''',
    ).firstMatch(text)?.group(1);
    if (code == null) {
      throw MusicProviderException('微信授权未完成，请刷新二维码');
    }
    return (state, code);
  }
}
