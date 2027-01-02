import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'music_credential_store.dart';
import 'music_http_client.dart';
import 'music_models.dart';
import 'music_phone_protocol.dart';
import 'music_playlist_protocol.dart';
import 'music_provider.dart';
import 'music_track_vip.dart';
import 'qq_account_profile_parser.dart';
import 'qq_device_session.dart';
import 'qq_playback_protocol.dart';
import 'qq_request_codec.dart';
import 'qq_wechat_login_protocol.dart';

class _QqPhoneContext {
  _QqPhoneContext(this.session, this.http, this.saved, this.codec)
    : device = QqDeviceSession(http, saved, () {});
  final MusicPhoneLoginSession session;
  final MusicHttpClient http;
  final Map<String, dynamic> saved;
  final QqRequestCodec codec;
  final QqDeviceSession device;
}

class _QqWechatContext {
  _QqWechatContext(this.id, this.http);
  final String id;
  final MusicHttpClient http;
  String uuid = '';
}

String _str(Object? value) {
  if (value == null) return '';
  if (value is String) return value;
  return '$value';
}

Map<String, dynamic> _mapOrEmpty(Object? value) =>
    value is Map ? value.cast<String, dynamic>() : <String, dynamic>{};

/// Native QQ provider. Protocol subset: QQMusicApi 0.8.2, GPL-3.0.
/// Normal playback requires a full song. Temporary listening can use a
/// declared RS02 preview.
class QqMusicProvider extends MusicProvider {
  QqMusicProvider({
    MusicCredentialStore? credentials,
    MusicHttpClient Function()? clientFactory,
    QqRequestCodec? codec,
  }) : _credentials = credentials ?? MusicCredentialStore.instance,
       _codec = codec ?? QqRequestCodec(),
       _clientFactory =
           clientFactory ??
           (() => MusicHttpClient(MusicPlatform.qq, _domains)) {
    _http = _clientFactory();
  }

  static const _domains = {'qq.com', 'tencentmusic.com'};
  static const _pageSize = 30;
  static const _authErrors = {1000, 104400, 104401};
  static const _loginUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  final MusicCredentialStore _credentials;
  final QqRequestCodec _codec;
  final MusicHttpClient Function() _clientFactory;
  late final MusicHttpClient _http;
  Future<void> _tail = Future<void>.value();
  Future<void> _writeChain = Future<void>.value();
  Map<String, dynamic>? _saved;
  QqDeviceSession? _deviceSession;
  List<MusicPlaylist>? _created;
  String? _activeLoginId;
  String _activeQrSig = '';
  _QqPhoneContext? _phoneContext;
  _QqWechatContext? _wechatContext;
  final Random _random = Random.secure();

  @override
  MusicPlatform get platform => MusicPlatform.qq;
  @override
  bool get supportsAccountProfile => true;
  @override
  bool get supportsWechatLogin => true;

  MusicHttpClient _newAuthClient() => _clientFactory();

  Future<T> _operation<T>(Future<T> Function() action) async {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    await previous;
    try {
      try {
        return await action();
      } on MusicCancelled {
        rethrow;
      } on MusicProviderException {
        rethrow;
      } catch (_) {
        throw MusicProviderException('QQ 音乐处理失败，请稍后重试');
      }
    } finally {
      release.complete();
    }
  }

  Map<String, dynamic> _root() {
    // Credential load happens in the async entry point before _root is used;
    // synchronous helpers see the cache only after that guard has run.
    return _saved ??= <String, dynamic>{};
  }

  Future<void> _ensureLoaded() async {
    if (_saved != null) return;
    final loaded = await _credentials.read(platform);
    _saved = loaded == null ? <String, dynamic>{} : Map.of(loaded);
    _http.restoreCookies(_saved!['cookies']);
  }

  Future<T> _run<T>(Future<T> Function() action) => _operation(() async {
    await _ensureLoaded();
    return action();
  });

  QqDeviceSession _session() => _deviceSession ??= QqDeviceSession(
    _http,
    _root(),
    _persist,
    codec: _codec,
  );

  Map<String, dynamic> _credential() => _mapOrEmpty(_root()['credential']);

  bool _hasCredential() =>
      MusicJson.intOr(_credential()['musicid'], 0) > 0 &&
      MusicJson.text(_credential()['musickey']).isNotEmpty;

  void _requireLogin() {
    if (!_hasCredential()) throw MusicProviderException('请先登录 QQ 音乐');
  }

  String _encryptedUin() {
    final value = MusicJson.text(_credential()['encryptUin']);
    if (value.isEmpty) {
      throw MusicProviderException('QQ 登录信息不完整，请重新登录');
    }
    return value;
  }

  List<Map<String, Object>> _persistentCookies() {
    if (!_hasCredential()) return const [];
    return [
      for (final cookie in _http.snapshotCookies())
        if (cookie['name'] != 'qrsig') cookie,
    ];
  }

  void _persist() {
    final value = _saved;
    if (value == null) return;
    value['cookies'] = _persistentCookies();
    final encoded = jsonEncode(value);
    _writeChain = _writeChain
        .then((_) => _credentials.writeEncoded(platform, encoded))
        .catchError((_) {});
  }

  Future<void> _save() async {
    _persist();
    await _writeChain;
  }

  Future<void> _deleteStored() async {
    await _credentials.clear(platform);
  }

  @override
  Future<bool> isLoggedIn() => _run(() async {
    if (!_hasCredential()) return false;
    try {
      await _cgi('music.UserInfo.userInfoServer', 'GetLoginUserInfo');
      return true;
    } on MusicProviderException catch (error) {
      if (!_authErrors.contains(error.platformCode)) rethrow;
      try {
        await _refreshCredential();
        return true;
      } on MusicProviderException catch (refresh) {
        if (!_authErrors.contains(refresh.platformCode)) rethrow;
        _root().remove('credential');
        _http.clearCookies();
        await _save();
        return false;
      }
    }
  });

  @override
  Future<MusicAccountProfile> accountProfile() => _run(() async {
    _requireLogin();
    final credential = _credential();
    final userId = _str(credential['musicid']);
    final euin = _encryptedUin();
    final session = _session();
    final common = await session.comm(credential);
    common['tmeLoginType'] = '${MusicPhoneProtocol.qqLoginType(credential)}';
    Map<String, Object?> request(
      String module,
      String method,
      Map<String, dynamic> param,
    ) => {'module': module, 'method': method, 'param': param};
    final payload = <String, dynamic>{
      'comm': common,
      'account': request(
        'music.UserInfo.userInfoServer',
        'GetLoginUserInfo',
        <String, dynamic>{},
      ),
      'home': request(
        'music.UnifiedHomepage.UnifiedHomepageSrv',
        'GetHomepageHeader',
        {'uin': euin, 'IsQueryTabDetail': 1},
      ),
      'gene': request(
        'music.recommend.UserProfileSettingSvr',
        'GetProfileReport',
        {'VisitAccount': euin},
      ),
      'following': request('music.concern.RelationList', 'GetFollowUserList', {
        'HostUin': euin,
        'From': 0,
        'Size': 1,
      }),
      'fans': request('music.concern.RelationList', 'GetFansList', {
        'HostUin': euin,
        'From': 0,
        'Size': 1,
      }),
    };
    final response = await _http.postJson(
      'https://u.y.qq.com/cgi-bin/musicu.fcg',
      payload,
      headers: {'User-Agent': session.userAgent},
    );
    await _save();
    return QqAccountProfileParser.profile(userId, euin, response.json());
  });

  @override
  Future<MusicAccountExtras> accountExtras(String userId) => _run(() async {
    _requireLogin();
    final credential = _credential();
    if (_str(credential['musicid']) != userId) {
      throw MusicProviderException('账号已切换，请重试');
    }
    final session = _session();
    final common = await session.comm(credential);
    common['tmeLoginType'] = '${MusicPhoneProtocol.qqLoginType(credential)}';
    Map<String, Object?> request(String module, String method) => {
      'module': module,
      'method': method,
      'param': <String, dynamic>{},
    };
    final payload = <String, dynamic>{
      'comm': common,
      'membership': request('VipLogin.VipLoginInter', 'vip_login_base'),
      'soundPower': request(
        'music.soundPower.SoundPowerSvr',
        'QueryLevelDetailPage',
      ),
    };
    final response = await _http.postJson(
      'https://u.y.qq.com/cgi-bin/musicu.fcg',
      payload,
      headers: {'User-Agent': session.userAgent},
    );
    await _save();
    return QqAccountProfileParser.extras(response.json());
  });

  @override
  Future<MusicLoginChallenge> beginLogin() => _run(() async {
    final phone = _phoneContext;
    if (phone != null) cancelPhoneLogin(phone.session);
    _clearQrLogin();
    if (!_hasCredential()) _http.clearCookies();
    final url = _url('https://ssl.ptlogin2.qq.com/ptqrshow', {
      'appid': '716027609',
      'e': '2',
      'l': 'M',
      's': '3',
      'd': '72',
      'v': '4',
      't': _random.nextDouble().toString(),
      'daid': '383',
      'pt_3rd_aid': '100497308',
    });
    final response = await _http.get(
      url,
      headers: {
        'Referer': 'https://xui.ptlogin2.qq.com/',
        'User-Agent': _loginUa,
      },
    );
    final sig = _http.cookie('qrsig', host: 'ssl.ptlogin2.qq.com');
    if (sig.isEmpty || response.body.isEmpty) {
      throw MusicProviderException('获取 QQ 登录二维码失败');
    }
    final id = _uuidDash();
    _activeQrSig = sig;
    _activeLoginId = id;
    return MusicLoginChallenge(
      id: id,
      image: response.body,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 180000,
    );
  });

  @override
  Future<MusicLoginChallenge> beginWechatLogin() => _run(() async {
    final phone = _phoneContext;
    if (phone != null) cancelPhoneLogin(phone.session);
    _clearQrLogin();
    if (!_hasCredential()) _http.clearCookies();
    final context = _QqWechatContext(_uuidDash(), _newAuthClient());
    _wechatContext = context;
    _activeLoginId = context.id;
    try {
      final page = await context.http
          .get(QqWechatLoginProtocol.authorizationUrl(context.id))
          .then((response) => response.text());
      context.uuid = QqWechatLoginProtocol.identifier(page);
      final image = await context.http.get(
        'https://open.weixin.qq.com/connect/qrcode/${context.uuid}',
        headers: {'Referer': 'https://open.weixin.qq.com/connect/qrconnect'},
      );
      if (image.body.isEmpty || _activeLoginId != context.id) {
        throw MusicProviderException('微信登录已取消');
      }
      return MusicLoginChallenge(
        id: context.id,
        image: image.body,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 180000,
      );
    } catch (_) {
      cancelLogin(
        MusicLoginChallenge(
          id: context.id,
          expiresAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      rethrow;
    }
  });

  @override
  Future<MusicLoginResult> pollLogin(MusicLoginChallenge challenge) =>
      _run(() async {
        if (challenge.id != _activeLoginId ||
            DateTime.now().millisecondsSinceEpoch >= challenge.expiresAt) {
          cancelLogin(challenge);
          return const MusicLoginResult(MusicLoginState.expired, '二维码已过期');
        }
        final wechat = _wechatContext;
        if (wechat != null && wechat.id == challenge.id) {
          return _pollWechatLogin(challenge, wechat);
        }
        final response = await _http.get(
          _url('https://ssl.ptlogin2.qq.com/ptqrlogin', {
            'u1': 'https://graph.qq.com/oauth2.0/login_jump',
            'ptqrtoken': '${_codec.hash33(_activeQrSig)}',
            'ptredirect': '0',
            'h': '1',
            't': '1',
            'g': '1',
            'from_ui': '1',
            'ptlang': '2052',
            'action': '0-0-${DateTime.now().millisecondsSinceEpoch}',
            'js_ver': '20102616',
            'js_type': '1',
            'pt_uistyle': '40',
            'aid': '716027609',
            'daid': '383',
            'pt_3rd_aid': '100497308',
            'has_onekey': '1',
          }),
          headers: {
            'Referer': 'https://xui.ptlogin2.qq.com/',
            'User-Agent': _loginUa,
            'Cookie': ['qrsig', _activeQrSig].join('='),
          },
        );
        final args = parseQrCallback(response.text());
        final code = args.isEmpty ? null : int.tryParse(args.first);
        switch (code) {
          case 66:
            return const MusicLoginResult(MusicLoginState.waitingScan);
          case 67:
            return const MusicLoginResult(MusicLoginState.waitingConfirmation);
          case 65:
            cancelLogin(challenge);
            return const MusicLoginResult(MusicLoginState.expired, '二维码已过期');
          case 68:
            cancelLogin(challenge);
            return const MusicLoginResult(MusicLoginState.failed, '已取消 QQ 登录');
          case 0:
            if (args.length < 3) {
              throw MusicProviderException('QQ 登录响应异常');
            }
            final redirect = Uri.tryParse(args[2]);
            if (redirect == null) {
              throw MusicProviderException('QQ 登录响应异常');
            }
            final uin = redirect.queryParameters['uin'] ?? '';
            final sigx = redirect.queryParameters['ptsigx'] ?? '';
            if (uin.isEmpty || sigx.isEmpty) {
              throw MusicProviderException('QQ 登录响应异常');
            }
            await _authorize(uin, sigx, challenge.id);
            cancelLogin(challenge);
            return const MusicLoginResult(MusicLoginState.authenticated);
          default:
            return const MusicLoginResult(
              MusicLoginState.failed,
              'QQ 登录状态异常，请刷新二维码',
            );
        }
      });

  @override
  void cancelLogin(MusicLoginChallenge challenge) {
    if (_activeLoginId == challenge.id) _clearQrLogin();
  }

  void _clearQrLogin() {
    _activeLoginId = null;
    _activeQrSig = '';
    _wechatContext?.http.close();
    _wechatContext = null;
  }

  Future<MusicLoginResult> _pollWechatLogin(
    MusicLoginChallenge challenge,
    _QqWechatContext context,
  ) async {
    // WeChat uses long polling. A quiet response window is still "waiting".
    MusicHttpResponse response;
    try {
      response = await context.http
          .get(
            _url('https://lp.open.weixin.qq.com/connect/l/qrconnect', {
              'uuid': context.uuid,
              '_': '${DateTime.now().millisecondsSinceEpoch}',
            }),
            headers: {'Referer': 'https://open.weixin.qq.com/'},
          )
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return const MusicLoginResult(MusicLoginState.waitingScan);
    }
    final (state, code) = QqWechatLoginProtocol.result(response.text());
    if (state == MusicLoginState.authenticated) {
      final login = await _cgi(
        'music.login.LoginServer',
        'Login',
        parameters: {'code': code, 'strAppid': QqWechatLoginProtocol.appId},
        overrideComm: const {'tmeLoginType': '1'},
        useCredential: false,
      );
      if (_activeLoginId != challenge.id || _wechatContext != context) {
        throw const MusicCancelled('QQ Music login session changed');
      }
      if (!login.containsKey('loginType')) login['loginType'] = 1;
      _publishCredential(login);
      _created = null;
      await _save();
    }
    if (state == MusicLoginState.authenticated ||
        state == MusicLoginState.expired ||
        state == MusicLoginState.failed) {
      cancelLogin(challenge);
    }
    return MusicLoginResult(
      state,
      state == MusicLoginState.failed ? '已取消微信登录' : '',
    );
  }

  @override
  Future<MusicPhoneCodeResult> sendPhoneCode(MusicPhoneLoginSession session) =>
      _run(() async {
        session.bind(platform);
        _clearQrLogin();
        final existing = _phoneContext;
        if (existing != null && existing.session != session) {
          existing.session.cancel();
          existing.http.close();
          _phoneContext = null;
        }
        _phoneContext ??= _QqPhoneContext(
          session,
          _newAuthClient(),
          Map<String, dynamic>.of(_root())
            ..remove('credential')
            ..remove('cookies'),
          _codec,
        );
        final context = _phoneContext!;
        session.markCodeSent(false);
        final response = await _phoneCgi(
          context,
          'SendPhoneAuthCode',
          MusicPhoneProtocol.qqSend(session),
          const {'tmeLoginMethod': 3},
        );
        session.requireActive();
        final result = MusicPhoneProtocol.qqSendResult(response);
        session.markCodeSent(result.state == MusicPhoneCodeState.sent);
        return result;
      });

  @override
  Future<MusicLoginResult> loginPhoneCode(
    MusicPhoneLoginSession session,
    String code,
  ) => _run(() async {
    session.bind(platform);
    session.requireActive(requireCode: true);
    final context = _phoneContext;
    if (context == null || context.session != session) {
      throw MusicProviderException('登录已失效，请重新获取验证码');
    }
    final response = await _phoneCgi(
      context,
      'Login',
      MusicPhoneProtocol.qqLogin(session, code),
      const {'tmeLoginMethod': 3, 'tmeLoginType': 0},
    );
    session.requireActive();
    final loginCode = MusicJson.intOr(response['code'], -1);
    if (loginCode != 0) throw MusicPhoneProtocol.qqLoginError(loginCode);
    final login = MusicJson.mapOrNull(response['data']);
    if (login == null) throw MusicProviderException('QQ 音乐登录响应异常');
    final nestedCode = MusicJson.integer(login['code']) ?? 0;
    if (nestedCode != 0) throw MusicPhoneProtocol.qqLoginError(nestedCode);
    _validateCredential(login);
    final check = await _phoneCgi(
      context,
      'GetLoginUserInfo',
      <String, dynamic>{},
      const {},
      module: 'music.UserInfo.userInfoServer',
      credential: login,
    );
    session.requireActive();
    if (MusicJson.intOr(check['code'], -1) != 0) {
      throw MusicPhoneProtocol.qqLoginError(MusicJson.intOr(check['code'], -1));
    }
    final candidate = Map<String, dynamic>.of(context.saved)
      ..['credential'] = login
      ..['cookies'] = context.http.snapshotCookies();
    if (_phoneContext != context || !session.commitIfActive(() {})) {
      throw const MusicCancelled('QQ 音乐登录已取消');
    }
    await _credentials.write(platform, candidate);
    if (_phoneContext != context) {
      await _deleteStored();
      throw const MusicCancelled('QQ 音乐登录已取消');
    }
    _saved = candidate;
    _deviceSession = null;
    _http.restoreCookies(candidate['cookies']);
    _created = null;
    cancelPhoneLogin(session);
    return const MusicLoginResult(MusicLoginState.authenticated, '登录成功');
  });

  @override
  void cancelPhoneLogin(MusicPhoneLoginSession session) {
    session.cancel();
    final context = _phoneContext;
    if (context != null && context.session == session) {
      _phoneContext = null;
      context.http.close();
    }
  }

  Future<Map<String, dynamic>> _phoneCgi(
    _QqPhoneContext context,
    String method,
    Map<String, dynamic> parameters,
    Map<String, Object?> overrides, {
    String module = 'music.login.LoginServer',
    Map<String, dynamic> credential = const {},
  }) async {
    context.session.requireActive();
    final common = await context.device.comm(credential);
    if (credential.containsKey('loginType')) {
      common['tmeLoginType'] = '${MusicJson.intOr(credential['loginType'], 0)}';
    }
    overrides.forEach((key, value) {
      common[key] = _str(value);
    });
    final payload = <String, dynamic>{
      'comm': common,
      'req_0': {'module': module, 'method': method, 'param': parameters},
    };
    context.session.requireActive();
    final response = await context.http.postJson(
      'https://u.y.qq.com/cgi-bin/musicu.fcg',
      payload,
      headers: {'User-Agent': context.device.userAgent},
    );
    context.session.requireActive();
    final body = response.json();
    final outerCode = MusicJson.intOr(body['code'], -1);
    if (outerCode != 0) throw MusicPhoneProtocol.qqLoginError(outerCode);
    final data = MusicJson.mapOrNull(body['req_0']);
    if (data == null) throw MusicProviderException('QQ 音乐登录响应异常');
    return data;
  }

  @override
  Future<void> logout() => _run(() async {
    final phone = _phoneContext;
    if (phone != null) cancelPhoneLogin(phone.session);
    _clearQrLogin();
    _created = null;
    _http.clearCookies();
    await _writeChain;
    _saved = <String, dynamic>{};
    _deviceSession = null;
    await _deleteStored();
  });

  @override
  Future<MusicPage<MusicTrack>> search(String query, {int offset = 0}) =>
      _run(() async {
        if (offset < 0) throw MusicProviderException('QQ 音乐分页参数异常');
        if (query.trim().isEmpty) return const MusicPage(items: []);
        final response = await _cgi(
          'music.search.SearchCgiService',
          'DoSearchForQQMusicMobile',
          parameters: {
            'searchid': _searchId(),
            'query': query,
            'search_type': 0,
            'num_per_page': _pageSize,
            'page_num': offset ~/ _pageSize + 1,
            'highlight': 0,
            'grp': 1,
            'selectors': <String, dynamic>{},
            'vec_selectors': <dynamic>[],
          },
        );
        final body = MusicJson.mapOrNull(response['body']);
        final items = _tracks(body?['item_song']);
        final meta = MusicJson.mapOrNull(response['meta']);
        final total = MusicJson.integer(meta?['sum']);
        final next =
            items.isNotEmpty && MusicJson.intOr(meta?['nextpage'], -1) != -1
            ? offset + _pageSize
            : null;
        return MusicPage(items: items, nextOffset: next, total: total);
      });

  @override
  Future<MusicPage<MusicPlaylist>> playlists({
    int offset = 0,
  }) => _run(() async {
    if (offset < 0) throw MusicProviderException('QQ 音乐分页参数异常');
    _requireLogin();
    if (offset == 0 || _created == null) {
      final data = await _cgi(
        'music.musicasset.PlaylistBaseRead',
        'GetPlaylistByUin',
        parameters: {'uin': _str(_credential()['musicid'])},
      );
      final entries = MusicJson.list(data['v_playlist']);
      final finished = data['bFinish'] is bool ? data['bFinish'] as bool : true;
      if (!finished && MusicJson.intOr(data['total'], 0) > entries.length) {
        throw MusicProviderException('QQ 音乐自建歌单尚未返回完整，请稍后重试');
      }
      _created = <MusicPlaylist>[];
      for (final entry in entries) {
        final map = MusicJson.mapOrNull(entry);
        final parsed = map == null ? null : _playlist(map, false);
        if (parsed != null) _created!.add(parsed);
      }
    }
    final own = _created ?? const <MusicPlaylist>[];
    final items = own.skip(offset).take(_pageSize).toList();
    if (items.length == _pageSize) {
      return MusicPage(items: items, nextOffset: offset + items.length);
    }
    final favOffset = offset - own.length;
    final count = _pageSize - items.length;
    final data = await _cgi(
      'music.musicasset.PlaylistFavRead',
      'CgiGetPlaylistFavInfo',
      parameters: {
        'uin': _encryptedUin(),
        'offset': favOffset < 0 ? 0 : favOffset,
        'size': count,
      },
    );
    if (MusicJson.boolean(data['hide'])) {
      throw MusicProviderException('QQ 音乐收藏歌单暂不可读取');
    }
    final entries = MusicJson.list(data['v_list']);
    for (final entry in entries) {
      final map = MusicJson.mapOrNull(entry);
      final parsed = map == null ? null : _playlist(map, true);
      if (parsed != null) items.add(parsed);
    }
    final next = entries.isNotEmpty && MusicJson.intOr(data['hasmore'], 0) != 0
        ? own.length + (favOffset < 0 ? 0 : favOffset) + entries.length
        : null;
    return MusicPage(
      items: items,
      nextOffset: next,
      total: own.length + MusicJson.intOr(data['total'], 0),
    );
  });

  @override
  Future<MusicTrack> sharedSong(String id) => _run(() async {
    if (!RegExp(r'^[A-Za-z0-9]{5,64}$').hasMatch(id)) {
      throw MusicProviderException('歌曲编号无效');
    }
    final data = await _cgi(
      'music.pf_song_detail_svr',
      'get_song_detail_yqq',
      parameters: {'song_mid': id},
    );
    return _tracks([data['track_info']]).firstWhere(
      (t) => t.id == id,
      orElse: () => throw MusicProviderException('歌曲不存在或无法访问'),
    );
  });

  @override
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  }) => _run(() async {
    if (playlist.platform != platform || offset < 0) {
      throw MusicProviderException('QQ 音乐歌单参数异常');
    }
    final metadata = playlist.extra.isEmpty
        ? <String, dynamic>{}
        : _mapOrEmpty(jsonDecode(playlist.extra));
    final dirid = MusicJson.intOr(metadata['dirid'], 0);
    final parameters = <String, dynamic>{
      'disstid':
          int.tryParse(_str(metadata['tid'])) ?? int.tryParse(playlist.id) ?? 0,
      'dirid': dirid,
      'tag': 1,
      'song_begin': offset,
      'song_num': _pageSize,
      'userinfo': 1,
      'orderlist': 1,
      'onlysonglist': 0,
    };
    if (!playlist.collected && !playlist.shared) {
      parameters['enc_host_uin'] = _encryptedUin();
    }
    final response = await _cgi(
      'music.srfDissInfo.DissInfo',
      'CgiGetDiss',
      parameters: parameters,
    );
    final detailCode = MusicJson.integer(response['code']) ?? 0;
    if (detailCode != 0) {
      throw MusicProviderException('QQ 音乐歌单读取失败（$detailCode）', detailCode);
    }
    final songs = MusicJson.list(response['songlist']);
    final items = _tracks(songs);
    final total = MusicJson.intOr(response['total_song_num'], 0);
    final next =
        songs.isNotEmpty &&
            (MusicJson.intOr(response['hasmore'], 0) != 0 ||
                offset + songs.length < total)
        ? offset + songs.length
        : null;
    return MusicPage(items: items, nextOffset: next, total: total);
  });

  @override
  Future<MusicPlaylist> createPlaylist(String title) => _run(() async {
    _requireLogin();
    final name = MusicPlaylistProtocol.title(title);
    final response = await _cgi(
      'music.musicasset.PlaylistBaseWrite',
      'AddPlaylist',
      parameters: {'dirName': name},
    );
    MusicPlaylistProtocol.requireQqWrite(response);
    final result = MusicJson.mapOrNull(response['result']);
    if (result == null) throw MusicProviderException('歌单可能已创建，请刷新歌单确认');
    final dirId = MusicJson.intOr(result['dirId'], 0);
    final tid = MusicJson.text(result['tid']);
    if (dirId <= 0 || dirId == 201) {
      throw MusicProviderException('歌单可能已创建，请刷新歌单确认');
    }
    _created = null;
    final id = MusicJson.positiveId(tid) != null ? tid : 'dir:$dirId';
    final createdTitle = MusicJson.text(result['dirName']);
    return MusicPlaylist(
      id: id,
      platform: platform,
      title: createdTitle.isNotEmpty ? createdTitle : name,
      ownerId: _str(_credential()['musicid']),
      kind: MusicPlaylistKind.owned,
      extra: jsonEncode({'tid': tid, 'dirid': dirId}),
    );
  });

  @override
  Future<void> deletePlaylist(MusicPlaylist playlist) => _run(() async {
    _requireLogin();
    MusicPlaylistProtocol.requireOwned(
      playlist,
      platform,
      _str(_credential()['musicid']),
    );
    final metadata = _mapOrEmpty(jsonDecode(playlist.extra));
    final dirId = MusicJson.intOr(metadata['dirid'], 0);
    if (dirId <= 0 || dirId == 201) {
      throw MusicProviderException('这个歌单不能删除');
    }
    final response = await _cgi(
      'music.musicasset.PlaylistBaseWrite',
      'DelPlaylist',
      parameters: {'dirId': dirId},
    );
    MusicPlaylistProtocol.requireQqWrite(response);
    _created = null;
  });

  @override
  Future<void> addTracks(MusicPlaylist playlist, List<MusicTrack> tracks) =>
      _changeTracks(playlist, tracks, add: true);

  @override
  Future<void> removeTracks(MusicPlaylist playlist, List<MusicTrack> tracks) =>
      _changeTracks(playlist, tracks, add: false);

  Future<void> _changeTracks(
    MusicPlaylist playlist,
    List<MusicTrack> tracks, {
    required bool add,
  }) => _run(() async {
    _requireLogin();
    MusicPlaylistProtocol.requireOwned(
      playlist,
      platform,
      _str(_credential()['musicid']),
    );
    final response = await _cgi(
      'music.musicasset.PlaylistDetailWrite',
      add ? 'AddSonglist' : 'DelSonglist',
      parameters: MusicPlaylistProtocol.qqTracks(playlist, tracks),
    );
    MusicPlaylistProtocol.requireQqWrite(response);
    _created = null;
  });

  @override
  Future<MusicPlaybackSource> resolve(MusicTrack track) => _run(() async {
    if (track.platform != platform) {
      throw MusicProviderException('歌曲来源不匹配');
    }
    final file = await _requestFile(track, fileName(track.id, track.mediaId));
    if (file == null) throw MusicProviderException('QQ 音乐暂不可播放');
    return _playbackSource(track, file);
  });

  @override
  Future<MusicPlaybackSource> resolvePreview(MusicTrack track) =>
      _run(() async {
        if (track.platform != platform) {
          throw MusicProviderException('歌曲来源不匹配');
        }
        Map<String, dynamic>? info;
        try {
          final response = await _cgi(
            'music.trackInfo.UniformRuleCtrl',
            'CgiGetTrackInfo',
            parameters: {
              'ctx': 0,
              'client': 1,
              'types': [track.songType],
              'modify_stamp': [0],
              'mids': [track.id],
            },
          );
          info = QqPlaybackProtocol.trackInfo(response, track.id);
        } on MusicCancelled {
          rethrow;
        } catch (_) {
          // Missing metadata may still allow the original full song, but
          // never declares a preview.
          info = null;
        }
        final detailedTrack = QqPlaybackProtocol.playbackTrack(track, info);
        MusicProviderException? fullSongError;
        ({Map<String, dynamic> result, String path})? fullSongFile;
        try {
          fullSongFile = await _requestFile(
            detailedTrack,
            fileName(detailedTrack.id, detailedTrack.mediaId),
          );
        } on MusicProviderException catch (error) {
          if (error.platformCode != 104003) rethrow;
          fullSongError = error;
          fullSongFile = null;
        }
        if (fullSongFile != null) {
          return _playbackSource(
            detailedTrack,
            fullSongFile,
            allowDispatch: true,
          );
        }
        final previewFilename = QqPlaybackProtocol.previewFileName(info);
        if (previewFilename == null) {
          throw fullSongError ?? MusicProviderException('QQ 音乐暂不可播放');
        }
        final previewFile = await _requestFile(detailedTrack, previewFilename);
        if (previewFile == null) {
          throw MusicProviderException('QQ 音乐暂未提供可用试听');
        }
        return _playbackSource(
          detailedTrack,
          previewFile,
          preview: true,
          allowDispatch: true,
        );
      });

  Future<({Map<String, dynamic> result, String path})?> _requestFile(
    MusicTrack track,
    String filename,
  ) async {
    final credential = _credential();
    final strId = MusicJson.text(credential['str_musicid']);
    final uin = strId.isNotEmpty
        ? strId
        : MusicJson.text(credential['musicid']).isNotEmpty
        ? MusicJson.text(credential['musicid'])
        : '0';
    final result = await _cgi(
      'music.vkey.GetVkey',
      'UrlGetVkey',
      parameters: {
        'uin': uin,
        'filename': [filename],
        'guid': _codec.randomHex(32),
        'songmid': [track.id],
        'songtype': [track.songType],
        'ctx': 0,
      },
    );
    final path = QqPlaybackProtocol.mediaPath(result, track.id, filename);
    if (path == null) return null;
    return (result: result, path: path);
  }

  Future<MusicPlaybackSource> _playbackSource(
    MusicTrack track,
    ({Map<String, dynamic> result, String path}) file, {
    bool preview = false,
    bool allowDispatch = false,
  }) async {
    final result = file.result;
    final path = file.path;
    var address = QqPlaybackProtocol.mediaAddress(path, result['sip']);
    if (address == null && allowDispatch) {
      final dispatch = await _cgi(
        'music.audioCdnDispatch.cdnDispatch',
        'GetCdnDispatch',
        parameters: {
          'guid': _codec.randomHex(32),
          'uid': '0',
          'use_new_domain': 1,
          'use_ipv6': 1,
        },
      );
      final code = MusicJson.intOr(dispatch['retcode'], -1);
      if (code != 0) {
        throw MusicProviderException('QQ 音乐音频地址异常（$code）', code);
      }
      address = QqPlaybackProtocol.mediaAddress(path, dispatch['sip']);
    }
    if (address == null) throw MusicProviderException('QQ 音乐音频地址异常');
    return MusicPlaybackSource(
      url: address,
      headers: const {'Referer': 'https://y.qq.com/'},
      expiresAt: DateTime.now().millisecondsSinceEpoch + 15 * 60 * 1000,
      preview: preview,
      fullDurationMs: track.durationMs,
      standalonePreview: preview,
    );
  }

  Future<void> _authorize(String uin, String sigx, String loginId) async {
    await _http.get(
      _url('https://ssl.ptlogin2.graph.qq.com/check_sig', {
        'uin': uin,
        'pttype': '1',
        'service': 'ptqrlogin',
        'nodirect': '0',
        'ptsigx': sigx,
        's_url': 'https://graph.qq.com/oauth2.0/login_jump',
        'ptlang': '2052',
        'ptredirect': '100',
        'aid': '716027609',
        'daid': '383',
        'j_later': '0',
        'low_login_hour': '0',
        'regmaster': '0',
        'pt_login_type': '3',
        'pt_aid': '0',
        'pt_aaid': '16',
        'pt_light': '0',
        'pt_3rd_aid': '100497308',
      }),
      headers: {
        'Referer': 'https://xui.ptlogin2.qq.com/',
        'User-Agent': _loginUa,
      },
      followRedirects: false,
    );
    final skey = _http.cookie('p_skey', host: 'graph.qq.com');
    if (skey.isEmpty) {
      throw MusicProviderException('QQ 登录授权未完成，请刷新二维码');
    }
    final response = await _http.postForm(
      'https://graph.qq.com/oauth2.0/authorize',
      {
        'response_type': 'code',
        'client_id': '100497308',
        'redirect_uri':
            'https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/',
        'scope': 'get_user_info,get_app_friends',
        'state': 'state',
        'switch': '',
        'from_ptlogin': '1',
        'src': '1',
        'update_auth': '1',
        'openapi': '1010_1030',
        'g_tk': '${_codec.hash33(skey, 5381)}',
        'auth_time': '${DateTime.now().millisecondsSinceEpoch}',
        'ui': _uuidDash(),
      },
      headers: {'User-Agent': _loginUa},
      followRedirects: false,
    );
    final location = Uri.tryParse(response.header('Location') ?? '');
    final code = location?.queryParameters['code'] ?? '';
    if (code.isEmpty) {
      throw MusicProviderException('QQ 登录授权未完成，请刷新二维码');
    }
    final login = await _cgi(
      'QQConnectLogin.LoginServer',
      'QQLogin',
      parameters: {'code': code},
      overrideComm: const {'tmeLoginType': '2'},
      useCredential: false,
    );
    if (_activeLoginId != loginId) {
      throw MusicProviderException('QQ 登录已取消');
    }
    _publishCredential(login);
    _created = null;
    await _save();
  }

  Future<void> _refreshCredential() async {
    final old = _credential();
    final parameters = MusicPhoneProtocol.qqRefreshParameters(old);
    final login = await _cgi(
      'music.login.LoginServer',
      'Login',
      parameters: parameters,
      overrideComm: {'tmeLoginType': '${MusicPhoneProtocol.qqLoginType(old)}'},
    );
    _publishCredential(login);
    await _save();
  }

  void _publishCredential(Map<String, dynamic> value) {
    _validateCredential(value);
    _root()['credential'] = value;
  }

  void _validateCredential(Map<String, dynamic> value) {
    final key = value['musickey'];
    if (MusicJson.intOr(value['musicid'], 0) <= 0 ||
        key is! String ||
        key.isEmpty ||
        key == 'null') {
      throw MusicProviderException('QQ 登录凭据异常，请重新登录');
    }
    if (!value.containsKey('loginType')) {
      value['loginType'] = MusicPhoneProtocol.qqLoginType(value);
    }
  }

  Future<Map<String, dynamic>> _cgi(
    String module,
    String method, {
    Map<String, dynamic> parameters = const {},
    Map<String, Object?> overrideComm = const {},
    bool useCredential = true,
  }) async {
    final credential = _credential();
    final session = _session();
    final common = await session.comm(useCredential ? credential : const {});
    if (useCredential && credential.containsKey('loginType')) {
      common['tmeLoginType'] = '${MusicPhoneProtocol.qqLoginType(credential)}';
    }
    overrideComm.forEach((key, value) {
      common[key] = _str(value);
    });
    final payload = <String, dynamic>{
      'comm': common,
      'req_0': {'module': module, 'method': method, 'param': parameters},
    };
    final response = await _http.postJson(
      'https://u.y.qq.com/cgi-bin/musicu.fcg',
      payload,
      headers: {'User-Agent': session.userAgent},
    );
    await _save();
    return qqCgiData(response.json());
  }

  MusicPlaylist? _playlist(Map<String, dynamic> value, bool collected) {
    final tid = _firstString(value, const ['id', 'tid', 'dissid']);
    final dirid =
        int.tryParse(_firstString(value, const ['dirid', 'dirId'])) ?? 0;
    if (tid.isEmpty && dirid == 0) return null;
    var title = _firstString(value, const [
      'title',
      'dissname',
      'name',
      'dirName',
    ]);
    if (title.isEmpty) {
      title = dirid == 201 ? '我喜欢的音乐' : '未命名歌单';
    }
    return MusicPlaylist(
      id: tid.isNotEmpty ? tid : 'dir:$dirid',
      platform: platform,
      title: title,
      coverUrl: _firstString(value, const [
        'picurl',
        'cover',
        'logo',
        'picUrl',
      ]),
      trackCount:
          int.tryParse(
            _firstString(value, const ['songnum', 'songNum', 'song_cnt']),
          ) ??
          0,
      collected: collected,
      extra: jsonEncode({'tid': tid, 'dirid': dirid}),
      ownerId: collected ? '' : _str(_credential()['musicid']),
      kind: collected
          ? MusicPlaylistKind.collected
          : dirid == 201
          ? MusicPlaylistKind.system
          : dirid > 0
          ? MusicPlaylistKind.owned
          : MusicPlaylistKind.unknown,
    );
  }

  List<MusicTrack> _tracks(Object? values) {
    final tracks = <MusicTrack>[];
    for (final item in MusicJson.list(values)) {
      final track = MusicJson.mapOrNull(item);
      if (track == null) continue;
      final mid = MusicJson.text(track['mid']);
      if (mid.isEmpty) continue;
      final singers = MusicJson.list(track['singer']);
      final names = <String>[];
      for (final singer in singers) {
        final name = MusicJson.text(MusicJson.mapOrNull(singer)?['name']);
        if (name.isNotEmpty) names.add(name);
      }
      final album = MusicJson.mapOrNull(track['album']);
      final albumMid = MusicJson.text(album?['mid']);
      final title = MusicJson.text(track['title']);
      final name = MusicJson.text(track['name']);
      final file = MusicJson.mapOrNull(track['file']);
      tracks.add(
        MusicTrack(
          id: mid,
          platform: platform,
          title: title.isNotEmpty ? title : name,
          artist: names.join(' / '),
          album: MusicJson.text(album?['name']),
          coverUrl: albumMid.isEmpty
              ? ''
              : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg',
          durationMs: MusicJson.intOr(track['interval'], 0) * 1000,
          mediaId: MusicJson.text(file?['media_mid']),
          songType: MusicJson.intOr(track['type'], 0),
          numericId: MusicJson.intOr(track['id'], 0),
          isVip: MusicTrackVipParser.qq(track),
        ),
      );
    }
    return tracks;
  }

  static String _firstString(Map<String, dynamic> value, List<String> keys) {
    for (final key in keys) {
      final raw = value[key];
      if (raw == null) continue;
      final text = raw is String ? raw : '$raw';
      if (text.isNotEmpty && text != 'null') return text;
    }
    return '';
  }

  String _searchId() =>
      '${(1 + _codec.randomInt(20)) * 18014398509481984 + _codec.randomInt(4194305) * 4294967296 + DateTime.now().millisecondsSinceEpoch % 86400000}';

  String _uuidDash() {
    final hex = _codec.randomHex(32);
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  static String _url(String base, Map<String, String> query) {
    final uri = Uri.parse(base);
    return uri
        .replace(queryParameters: {...uri.queryParameters, ...query})
        .toString();
  }

  static List<String> parseQrCallback(String text) {
    final content = RegExp(r'ptuiCB\((.*?)\)').firstMatch(text)?.group(1);
    if (content == null) throw MusicProviderException('QQ 登录响应异常');
    return [
      for (final match in RegExp(r"'((?:\\.|[^'])*)'").allMatches(content))
        match.group(1)!,
    ];
  }

  static String fileName(String mid, String mediaMid) =>
      'M500${mediaMid.isEmpty ? '$mid$mid' : mediaMid}.mp3';

  static bool validMediaUrl(String value) =>
      QqPlaybackProtocol.validMediaUrl(value);
}
