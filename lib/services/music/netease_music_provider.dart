import 'dart:async';
import 'dart:convert';

import 'music_credential_store.dart';
import 'music_http_client.dart';
import 'music_models.dart';
import 'music_phone_protocol.dart';
import 'music_provider.dart';
import 'music_playlist_protocol.dart';
import 'music_track_vip.dart';
import 'netease_account_profile.dart';
import 'netease_crypto.dart';

class _QrContext {
  _QrContext(this.key, this.http, this.state);
  final String key;
  final MusicHttpClient http;
  final Map<String, dynamic> state;
}

class _PhoneContext {
  _PhoneContext(this.session, this.http, this.state);
  final MusicPhoneLoginSession session;
  final MusicHttpClient http;
  final Map<String, dynamic> state;
}

class _PlaylistDetail {
  _PlaylistDetail(this.ids, this.loadedAt);
  final List<String> ids;
  final int loadedAt;
}

class NeteaseMusicProvider extends MusicProvider {
  NeteaseMusicProvider({
    MusicCredentialStore? credentials,
    MusicHttpClient Function()? clientFactory,
    NeteaseCrypto? crypto,
  }) : _credentials = credentials ?? MusicCredentialStore.instance,
       _crypto = crypto ?? NeteaseCrypto(),
       _clientFactory =
           clientFactory ??
           (() => MusicHttpClient(MusicPlatform.netease, _domains)) {
    _http = _clientFactory();
  }

  static const _domains = {'163.com', '126.net', '127.net', '163yun.com'};
  static const _pageSize = 100;
  static const _webUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
  static const _apiUa = 'NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)';

  final MusicCredentialStore _credentials;
  final NeteaseCrypto _crypto;
  final MusicHttpClient Function() _clientFactory;
  late final MusicHttpClient _http;
  Future<void> _tail = Future<void>.value();
  bool _loaded = false;
  Map<String, dynamic> _state = <String, dynamic>{};
  String _activeChallenge = '';
  int _lastPollAt = 0;
  MusicLoginResult _lastPoll = const MusicLoginResult(
    MusicLoginState.waitingScan,
  );
  final Map<String, _PlaylistDetail> _details = {};
  _QrContext? _qrContext;
  _PhoneContext? _phoneContext;

  @override
  MusicPlatform get platform => MusicPlatform.netease;
  @override
  bool get supportsAccountProfile => true;
  @override
  bool get supportsPlaylistEditing => true;
  @override
  bool get supportsPlaylistUnsubscribe => true;

  MusicHttpClient _newAuthClient() => _clientFactory();

  Future<T> _locked<T>(Future<T> Function() action) async {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    await previous;
    try {
      await _ensureLoaded();
      try {
        return await action();
      } on MusicCancelled {
        rethrow;
      } on MusicProviderException {
        rethrow;
      } catch (_) {
        throw MusicProviderException('网易云数据暂不可用，请稍后重试');
      }
    } finally {
      release.complete();
    }
  }

  @override
  Future<bool> isLoggedIn() => _locked(() async {
    if (_http.cookie('MUSIC_U').isEmpty) return false;
    return (await _accountId(refresh: true)).isNotEmpty;
  });

  @override
  Future<MusicAccountProfile> accountProfile() => _locked(() async {
    if (_http.cookie('MUSIC_U').isEmpty) {
      throw MusicProviderException('网易云登录已失效，请重新登录');
    }
    final account = NeteaseAccountProfileParser.account(
      await _api('/api/w/nuser/account/get', <String, dynamic>{}, weapi: true),
    );
    try {
      return NeteaseAccountProfileParser.detail(
        await _api(
          '/api/v1/user/detail/${account.userId}',
          <String, dynamic>{},
          weapi: true,
        ),
        account,
      );
    } on MusicCancelled {
      rethrow;
    } catch (_) {
      return account;
    }
  });

  @override
  Future<MusicMembershipInfo?> accountMembership(String userId) =>
      _locked(() async {
        if (_http.cookie('MUSIC_U').isEmpty ||
            userId.isEmpty ||
            await _accountId() != userId) {
          throw MusicProviderException('账号已变化，请重新打开账号资料');
        }
        return NeteaseAccountProfileParser.membership(
          await _api('/api/music-vip-membership/front/vip/info', {
            'userId': userId,
          }, weapi: true),
          userId,
        );
      });

  @override
  Future<MusicLoginChallenge> beginLogin() => _locked(() async {
    final existingPhone = _phoneContext;
    if (existingPhone != null) cancelPhoneLogin(existingPhone.session);
    _clearQrLogin();
    final authHttp = _newAuthClient();
    final candidate = Map<String, dynamic>.of(_state)
      ..remove('uid')
      ..remove('cookies');
    try {
      final response = await _api(
        '/api/login/qrcode/unikey',
        {'type': 3},
        authHttp: authHttp,
        requestState: candidate,
        persistResponse: false,
      );
      var key = MusicJson.string(response['unikey']);
      if (key.isEmpty) {
        key = MusicJson.string(
          MusicJson.mapOrNull(response['data'])?['unikey'],
        );
      }
      if (key.isEmpty) throw MusicProviderException('网易云未返回登录二维码');
      _activeChallenge = key;
      _qrContext = _QrContext(key, authHttp, candidate);
      _lastPollAt = 0;
      _lastPoll = const MusicLoginResult(MusicLoginState.waitingScan);
      return MusicLoginChallenge(
        id: key,
        qrContent:
            'https://music.163.com/login?codekey=${Uri.encodeComponent(key)}',
        expiresAt: DateTime.now().millisecondsSinceEpoch + 180000,
      );
    } catch (_) {
      authHttp.close();
      rethrow;
    }
  });

  @override
  Future<MusicLoginResult> pollLogin(
    MusicLoginChallenge challenge,
  ) => _locked(() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final context = _qrContext;
    if (challenge.id != _activeChallenge ||
        challenge.expiresAt <= now ||
        context == null ||
        context.key != challenge.id) {
      return const MusicLoginResult(MusicLoginState.expired, '二维码已过期');
    }
    if (now - _lastPollAt < 2500) return _lastPoll;
    _lastPollAt = now;
    final result = await _api(
      '/api/login/qrcode/client/login',
      {'key': challenge.id, 'type': 3},
      allowedCodes: const {800, 801, 802, 803},
      authHttp: context.http,
      requestState: context.state,
      persistResponse: false,
    );
    if (_activeChallenge != challenge.id) {
      return const MusicLoginResult(MusicLoginState.expired, '二维码已过期');
    }
    final code = MusicJson.intOr(result['code'], 0);
    switch (code) {
      case 800:
        _lastPoll = const MusicLoginResult(MusicLoginState.expired, '二维码已过期');
      case 801:
        _lastPoll = const MusicLoginResult(MusicLoginState.waitingScan);
      case 802:
        _lastPoll = const MusicLoginResult(
          MusicLoginState.waitingConfirmation,
          '请在网易云音乐确认',
        );
      case 803:
        final account = await _api(
          '/api/w/nuser/account/get',
          <String, dynamic>{},
          weapi: true,
          authHttp: context.http,
          requestState: context.state,
          persistResponse: false,
        );
        final uid = MusicJson.string(
          MusicJson.mapOrNull(account['account'])?['id'],
        );
        final profileUid = MusicJson.string(
          MusicJson.mapOrNull(account['profile'])?['userId'],
        );
        final resolved = uid.isNotEmpty ? uid : profileUid;
        if (resolved.isEmpty ||
            resolved == '0' ||
            context.http.cookie('MUSIC_U').isEmpty) {
          throw MusicProviderException('网易云登录状态校验失败');
        }
        if (_activeChallenge != challenge.id || _qrContext != context) {
          throw const MusicCancelled('网易云登录已取消');
        }
        final candidate = Map<String, dynamic>.of(context.state)
          ..['uid'] = resolved
          ..['cookies'] = context.http.snapshotCookies();
        await _credentials.write(platform, candidate);
        if (_activeChallenge != challenge.id || _qrContext != context) {
          await _credentials.clear(platform);
          throw const MusicCancelled('网易云登录已取消');
        }
        _state = candidate;
        _http.restoreCookies(candidate['cookies']);
        _details.clear();
        _activeChallenge = '';
        _qrContext = null;
        context.http.close();
        _lastPoll = const MusicLoginResult(
          MusicLoginState.authenticated,
          '登录成功',
        );
      default:
        _lastPoll = MusicLoginResult(MusicLoginState.failed, '网易云登录失败（$code）');
    }
    return _lastPoll;
  });

  @override
  void cancelLogin(MusicLoginChallenge challenge) {
    if (_activeChallenge == challenge.id) _clearQrLogin();
  }

  void _clearQrLogin() {
    _activeChallenge = '';
    _qrContext?.http.close();
    _qrContext = null;
  }

  @override
  Future<MusicPhoneCodeResult> sendPhoneCode(MusicPhoneLoginSession session) =>
      _locked(() async {
        session.bind(platform);
        _activeChallenge = '';
        _qrContext?.http.close();
        _qrContext = null;
        final existing = _phoneContext;
        if (existing != null && existing.session != session) {
          existing.session.cancel();
          existing.http.close();
          _phoneContext = null;
        }
        final context = _phoneContext ??= _PhoneContext(
          session,
          _newAuthClient(),
          Map<String, dynamic>.of(_state)
            ..remove('credential')
            ..remove('uid')
            ..remove('cookies'),
        );
        session.markCodeSent(false);
        final response = await _api(
          '/api/sms/captcha/sent',
          MusicPhoneProtocol.neteaseSend(session),
          weapi: true,
          authHttp: context.http,
          requestState: context.state,
          validateCode: false,
          persistResponse: false,
        );
        session.requireActive();
        final result = MusicPhoneProtocol.neteaseSendResult(response);
        session.markCodeSent(result.state == MusicPhoneCodeState.sent);
        return result;
      });

  @override
  Future<MusicLoginResult> loginPhoneCode(
    MusicPhoneLoginSession session,
    String code,
  ) => _locked(() async {
    session.bind(platform);
    session.requireActive(requireCode: true);
    final context = _phoneContext;
    if (context == null || context.session != session) {
      throw MusicProviderException('登录已失效，请重新获取验证码');
    }
    final response = await _api(
      '/api/w/login/cellphone',
      MusicPhoneProtocol.neteaseLogin(session, code),
      weapi: true,
      authHttp: context.http,
      requestState: context.state,
      validateCode: false,
      persistResponse: false,
    );
    session.requireActive();
    if (MusicJson.intOr(response['code'], -1) != 200) {
      throw MusicPhoneProtocol.neteaseLoginError(response);
    }
    final account = await _api(
      '/api/w/nuser/account/get',
      <String, dynamic>{},
      weapi: true,
      authHttp: context.http,
      requestState: context.state,
      persistResponse: false,
    );
    session.requireActive();
    final uid = MusicJson.string(
      MusicJson.mapOrNull(account['account'])?['id'],
    );
    final profileUid = MusicJson.string(
      MusicJson.mapOrNull(account['profile'])?['userId'],
    );
    final resolved = uid.isNotEmpty ? uid : profileUid;
    if (resolved.isEmpty ||
        resolved == '0' ||
        context.http.cookie('MUSIC_U').isEmpty) {
      throw MusicProviderException('账号尚未完成登录，请在网易云音乐完成注册、绑定或安全验证');
    }
    final candidate = Map<String, dynamic>.of(context.state)
      ..['uid'] = resolved
      ..['cookies'] = context.http.snapshotCookies();
    if (_phoneContext != context || !session.commitIfActive(() {})) {
      throw const MusicCancelled('网易云登录已取消');
    }
    await _credentials.write(platform, candidate);
    if (_phoneContext != context) {
      await _credentials.clear(platform);
      throw const MusicCancelled('网易云登录已取消');
    }
    _state = candidate;
    _http.restoreCookies(candidate['cookies']);
    _details.clear();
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

  @override
  Future<void> logout() => _locked(() async {
    final phone = _phoneContext;
    if (phone != null) cancelPhoneLogin(phone.session);
    _clearQrLogin();
    _http.clearCookies();
    _details.clear();
    _state = {
      'deviceId': MusicJson.string(_state['deviceId']),
      'nuid': _randomHex(32),
      'nmtid': '00O${_randomHex(19)}',
    };
    await _credentials.clear(platform);
  });

  @override
  Future<MusicPage<MusicTrack>> search(String query, {int offset = 0}) =>
      _locked(() async {
        if (query.trim().isEmpty) {
          return const MusicPage(items: []);
        }
        final start = offset < 0 ? 0 : offset;
        final result = MusicJson.map(
          (await _api('/api/cloudsearch/pc', {
            's': query.trim(),
            'type': 1,
            'limit': _pageSize,
            'offset': start,
            'total': true,
          }))['result'],
        );
        final songs = MusicJson.list(result['songs']);
        final total = MusicJson.intOr(result['songCount'], songs.length);
        return MusicPage(
          items: parseTracks(songs, result['privileges']),
          nextOffset: _next(start, songs.length, total),
          total: total,
        );
      });

  @override
  Future<MusicPage<MusicPlaylist>> playlists({int offset = 0}) =>
      _locked(() async {
        final uid = await _accountId();
        if (uid.isEmpty) throw MusicProviderException('请先登录网易云');
        final start = offset < 0 ? 0 : offset;
        final result = await _api('/api/user/playlist', {
          'uid': uid,
          'limit': _pageSize,
          'offset': start,
          'includeVideo': true,
        }, weapi: true);
        final rows = MusicJson.list(result['playlist']);
        final items = <MusicPlaylist>[];
        for (final row in rows) {
          final map = MusicJson.mapOrNull(row);
          if (map == null) continue;
          final playlist = MusicPlaylistProtocol.netease(map, uid);
          if (playlist != null) items.add(playlist);
        }
        return MusicPage(
          items: items,
          nextOffset: MusicJson.boolean(result['more']) && rows.isNotEmpty
              ? start + rows.length
              : null,
        );
      });

  @override
  Future<MusicTrack> sharedSong(String id) => _locked(() async {
    final number = int.tryParse(id);
    if (number == null || number <= 0) throw MusicProviderException('歌曲编号无效');
    final result = await _api('/api/v3/song/detail', {
      'c': jsonEncode([
        {'id': number},
      ]),
    }, weapi: true);
    final tracks = parseTracks(
      MusicJson.list(result['songs']),
      result['privileges'],
    );
    return tracks.firstWhere(
      (t) => t.id == id,
      orElse: () => throw MusicProviderException('歌曲不存在或无法访问'),
    );
  });

  @override
  Future<MusicPage<MusicTrack>> playlistTracks(
    MusicPlaylist playlist, {
    int offset = 0,
  }) => _locked(() async {
    if (playlist.platform != platform) {
      throw MusicProviderException('歌单来源不匹配');
    }
    final start = offset < 0 ? 0 : offset;
    final cacheKey = '${MusicJson.string(_state['uid'])}:${playlist.id}';
    final cached = _details[cacheKey];
    final detail =
        cached != null &&
            start > 0 &&
            DateTime.now().millisecondsSinceEpoch - cached.loadedAt < 120000
        ? cached
        : await _loadPlaylistDetail(playlist, cacheKey);
    final ids = detail.ids.skip(start).take(_pageSize).toList();
    if (ids.isEmpty) {
      return MusicPage(items: const [], total: detail.ids.length);
    }
    final requests = [
      for (final id in ids) {'id': int.tryParse(id) ?? id},
    ];
    final result = await _api('/api/v3/song/detail', {
      'c': jsonEncode(requests),
    }, weapi: true);
    final parsed = parseTracks(
      MusicJson.list(result['songs']),
      result['privileges'],
    );
    final byId = {for (final track in parsed) track.id: track};
    return MusicPage(
      items: [
        for (final id in ids)
          if (byId[id] != null) byId[id]!,
      ],
      nextOffset: _next(start, ids.length, detail.ids.length),
      total: detail.ids.length,
    );
  });

  @override
  Future<Set<String>> playlistTrackIds(MusicPlaylist playlist) =>
      _locked(() async {
        if (playlist.platform != platform) {
          throw MusicProviderException('歌单来源不匹配');
        }
        final row = MusicJson.mapOrNull(
          (await _api('/api/v6/playlist/detail', {
            'id': playlist.id,
            'n': 100000,
            's': 0,
          }))['playlist'],
        );
        if (row == null) throw MusicProviderException('网易云歌单详情不可用');
        if (MusicJson.string(row['id']) != playlist.id) {
          throw MusicProviderException('歌单信息不匹配，请重试');
        }
        return MusicPlaylistProtocol.neteasePlaylistTrackIds(row);
      });

  @override
  Future<MusicPlaylist> createPlaylist(String title) => _locked(() async {
    final uid = await _accountId();
    if (uid.isEmpty) throw MusicProviderException('请先登录网易云');
    final name = MusicPlaylistProtocol.title(title);
    final result = await _api('/api/playlist/create', {
      'name': name,
      'privacy': '0',
      'type': 'NORMAL',
    }, weapi: true);
    MusicPlaylistProtocol.requireNeteaseWrite(result);
    final row = MusicJson.mapOrNull(result['playlist']);
    if (row == null) throw MusicProviderException('歌单可能已创建，请刷新歌单确认');
    final id = MusicJson.positiveIdText(row['id']);
    if (id.isEmpty) throw MusicProviderException('歌单可能已创建，请刷新歌单确认');
    final cover = MusicJson.string(row['coverImgUrl']);
    return MusicPlaylist(
      id: id,
      platform: platform,
      title: MusicJson.string(row['name']).isNotEmpty
          ? MusicJson.string(row['name'])
          : name,
      coverUrl: cover == 'null' ? '' : cover,
      ownerId: uid,
      kind: MusicPlaylistKind.owned,
    );
  });

  @override
  Future<MusicPlaylist> editPlaylist(
    MusicPlaylist playlist,
    String title,
    String description,
  ) => _locked(() async {
    final uid = await _accountId();
    MusicPlaylistProtocol.requireOwned(playlist, platform, uid);
    final name = MusicPlaylistProtocol.title(title);
    if (description.length > 1000) {
      throw MusicProviderException('简介最多 1000 个字');
    }
    const namePath = '/api/playlist/update/name';
    const descPath = '/api/playlist/desc/update';
    final result = await _api('/api/batch', {
      namePath: jsonEncode({'id': playlist.id, 'name': name}),
      descPath: jsonEncode({'id': playlist.id, 'desc': description}),
    });
    bool ok(String path) =>
        MusicJson.intOr(MusicJson.mapOrNull(result[path])?['code'], -1) == 200;
    if (!ok(namePath) || !ok(descPath)) {
      throw MusicProviderException('部分信息可能已更新，请刷新歌单核对');
    }
    return playlist.copyWith(title: name, description: description);
  });

  @override
  Future<void> deletePlaylist(MusicPlaylist playlist) => _locked(() async {
    final uid = await _accountId();
    MusicPlaylistProtocol.requireOwned(playlist, platform, uid);
    MusicPlaylistProtocol.requireNeteaseWrite(
      await _api('/api/playlist/remove', {
        'ids': jsonEncode([playlist.id]),
      }, weapi: true),
    );
    _details.clear();
  });

  @override
  Future<void> unsubscribePlaylist(MusicPlaylist playlist) => _locked(() async {
    if ((await _accountId()).isEmpty) {
      throw MusicProviderException('请先登录网易云');
    }
    if (playlist.platform != platform ||
        !playlist.collected ||
        playlist.kind != MusicPlaylistKind.collected) {
      throw MusicProviderException('这个歌单无法取消收藏');
    }
    MusicPlaylistProtocol.requireNeteaseWrite(
      await _api('/api/playlist/unsubscribe', {'id': playlist.id}),
    );
    _details.clear();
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
  }) => _locked(() async {
    final uid = await _accountId();
    MusicPlaylistProtocol.requireOwned(playlist, platform, uid);
    MusicPlaylistProtocol.requireNeteaseWrite(
      await _api(
        '/api/playlist/manipulate/tracks',
        MusicPlaylistProtocol.neteaseTracks(playlist, tracks, add: add),
        allowedCodes: const {502},
      ),
    );
    _details.clear();
  });

  @override
  Future<MusicPlaybackSource> resolve(MusicTrack track) => _locked(() async {
    if (track.platform != platform) {
      throw MusicProviderException('歌曲来源不匹配');
    }
    final result = await _api('/api/song/enhance/player/url', {
      'ids': jsonEncode([track.id]),
      'br': 128000,
    });
    Map<String, dynamic>? row;
    for (final item in MusicJson.list(result['data'])) {
      final candidate = MusicJson.mapOrNull(item);
      if (candidate != null && MusicJson.string(candidate['id']) == track.id) {
        row = candidate;
        break;
      }
    }
    if (row == null) throw MusicProviderException('网易云未返回播放地址');
    var raw = MusicJson.string(row['url']);
    if (raw == 'null') raw = '';
    if (raw.isEmpty) {
      final code = MusicJson.intOr(
        row['code'],
        MusicJson.intOr(result['code'], 0),
      );
      throw MusicProviderException('网易云暂不可播放（$code）', code);
    }
    if (!isMediaUrl(raw)) throw MusicProviderException('网易云播放地址无效');
    final expi = MusicJson.intOr(row['expi'], 1200);
    return MusicPlaybackSource(
      url: raw,
      headers: const {
        'Referer': 'https://music.163.com/',
        'User-Agent': _webUa,
      },
      expiresAt:
          DateTime.now().millisecondsSinceEpoch + (expi < 0 ? 0 : expi) * 1000,
      preview: row.containsKey('freeTrialInfo') && row['freeTrialInfo'] != null,
    );
  });

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    final saved = await _credentials.read(platform);
    _state = saved == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.of(saved);
    if (MusicJson.string(_state['deviceId']).isEmpty) {
      _state['deviceId'] = _randomHex(16);
    }
    if (MusicJson.string(_state['nuid']).isEmpty) {
      _state['nuid'] = _randomHex(32);
    }
    if (MusicJson.string(_state['nmtid']).isEmpty) {
      _state['nmtid'] = '00O${_randomHex(19)}';
    }
    _http.restoreCookies(_state['cookies']);
    _loaded = true;
  }

  Future<void> _persist() async {
    _state['cookies'] = _http.snapshotCookies();
    await _credentials.write(platform, _state);
  }

  Future<String> _accountId({bool refresh = false}) async {
    final cached = MusicJson.string(_state['uid']);
    if (!refresh && cached.isNotEmpty) return cached;
    final result = await _api(
      '/api/w/nuser/account/get',
      <String, dynamic>{},
      weapi: true,
      allowedCodes: const {301},
    );
    final id = MusicJson.string(MusicJson.mapOrNull(result['account'])?['id']);
    final profileId = MusicJson.string(
      MusicJson.mapOrNull(result['profile'])?['userId'],
    );
    final resolved = id.isNotEmpty ? id : profileId;
    if (resolved.isNotEmpty && resolved != '0') {
      _state['uid'] = resolved;
      await _persist();
      return resolved;
    }
    _state.remove('uid');
    return '';
  }

  Future<Map<String, dynamic>> _api(
    String path,
    Map<String, dynamic> data, {
    bool weapi = false,
    Set<int> allowedCodes = const {},
    MusicHttpClient? authHttp,
    Map<String, dynamic>? requestState,
    bool validateCode = true,
    bool persistResponse = true,
  }) async {
    final client = authHttp ?? _http;
    final state = requestState ?? _state;
    final now = DateTime.now().millisecondsSinceEpoch;
    final deviceId = MusicJson.string(state['deviceId']);
    final header = <String, Object>{
      'osver': 'Microsoft-Windows-10-Professional-build-19045-64bit',
      'deviceId': deviceId,
      'os': 'pc',
      'appver': '3.1.17.204416',
      'versioncode': '140',
      'mobilename': '',
      'buildver': '${now ~/ 1000}',
      'resolution': '1920x1080',
      '__csrf': client.cookie('__csrf'),
      'channel': 'netease',
      'requestId':
          '${now}_${(DateTime.now().microsecondsSinceEpoch % 1000).toString().padLeft(3, '0')}',
    };
    for (final name in ['MUSIC_U', 'MUSIC_A', 'NMTID']) {
      final value = client.cookie(name);
      if (value.isNotEmpty) header[name] = value;
    }
    final payload = Map<String, Object?>.of(data)..['e_r'] = false;
    final headers = <String, String>{
      'Referer': 'https://music.163.com/',
      'User-Agent': weapi ? _webUa : _apiUa,
    };
    final Map<String, String> fields;
    final String url;
    if (weapi) {
      final csrf = client.cookie('__csrf');
      payload['csrf_token'] = csrf;
      final cookie = <String, Object>{
        ...header,
        '__remember_me': 'true',
        '_ntes_nuid': MusicJson.string(state['nuid']),
        '_ntes_nnid': '${MusicJson.string(state['nuid'])},$now',
        'ntes_kaola_ad': '1',
        'WEVNSM': '1.0.0',
      };
      headers['Cookie'] = _cookieHeader(cookie);
      fields = _crypto.weapi(payload);
      url = 'https://music.163.com/weapi/${path.replaceFirst('/api/', '')}';
    } else {
      if (!header.containsKey('NMTID')) {
        header['NMTID'] = MusicJson.string(state['nmtid']);
      }
      payload['header'] = header;
      headers['Cookie'] = _cookieHeader(header);
      fields = _crypto.eapi(path, payload);
      url =
          'https://interfacepc.music.163.com/eapi/${path.replaceFirst('/api/', '')}';
    }
    final response = await client.postForm(url, fields, headers: headers);
    Map<String, dynamic> body;
    try {
      body = response.json();
    } catch (_) {
      body = _crypto.decodeResponse(response.body);
    }
    if (persistResponse && MusicJson.string(_state['uid']).isNotEmpty) {
      await _persist();
    }
    final code = MusicJson.intOr(body['code'], 200);
    if (validateCode && code != 200 && !allowedCodes.contains(code)) {
      if (code == 301) {
        throw MusicProviderException('网易云登录已失效，请重新登录', code);
      }
      throw MusicProviderException('网易云请求失败（$code）', code);
    }
    return body;
  }

  Future<_PlaylistDetail> _loadPlaylistDetail(
    MusicPlaylist playlist,
    String cacheKey,
  ) async {
    final row = MusicJson.mapOrNull(
      (await _api('/api/v6/playlist/detail', {
        'id': playlist.id,
        'n': 100000,
        's': 0,
      }))['playlist'],
    );
    if (row == null) throw MusicProviderException('网易云歌单详情不可用');
    final ids = <String>[];
    final trackIds = row['trackIds'];
    if (trackIds is List) {
      for (final item in trackIds) {
        final id = MusicJson.string(MusicJson.mapOrNull(item)?['id']);
        if (id.isNotEmpty) ids.add(id);
      }
    } else {
      for (final item in MusicJson.list(row['tracks'])) {
        final id = MusicJson.string(MusicJson.mapOrNull(item)?['id']);
        if (id.isNotEmpty) ids.add(id);
      }
    }
    final detail = _PlaylistDetail(ids, DateTime.now().millisecondsSinceEpoch);
    _details[cacheKey] = detail;
    if (_details.length > 4) _details.remove(_details.keys.first);
    return detail;
  }

  static List<MusicTrack> parseTracks(
    List<dynamic> values, [
    Object? privileges,
  ]) {
    final privilegesById = MusicTrackVipParser.neteasePrivileges(privileges);
    final tracks = <MusicTrack>[];
    for (final item in values) {
      final song = MusicJson.mapOrNull(item);
      if (song == null) continue;
      final id = MusicJson.string(song['id']);
      if (id.isEmpty) continue;
      final album =
          MusicJson.mapOrNull(song['al']) ?? MusicJson.mapOrNull(song['album']);
      final artists = song['ar'] is List
          ? MusicJson.list(song['ar'])
          : MusicJson.list(song['artists']);
      final names = <String>[];
      for (final artist in artists) {
        final name = MusicJson.string(MusicJson.mapOrNull(artist)?['name']);
        if (name.isNotEmpty) names.add(name);
      }
      tracks.add(
        MusicTrack(
          id: id,
          platform: MusicPlatform.netease,
          title: MusicJson.string(song['name']),
          artist: names.join(' / '),
          album: MusicJson.string(album?['name']),
          coverUrl: MusicJson.string(album?['picUrl']),
          durationMs: MusicJson.intOr(
            song['dt'],
            MusicJson.intOr(song['duration'], 0),
          ),
          isVip: MusicTrackVipParser.netease(song, privilegesById[id]),
        ),
      );
    }
    return tracks;
  }

  static bool isMediaUrl(String raw) {
    final url = Uri.tryParse(raw);
    if (url == null || url.userInfo.isNotEmpty) return false;
    if (!((url.scheme == 'https' && url.port == 443) ||
        (url.scheme == 'http' && url.port == 80))) {
      return false;
    }
    return _domains.any(
      (domain) => url.host == domain || url.host.endsWith('.$domain'),
    );
  }

  String _randomHex(int bytes) {
    final buffer = StringBuffer();
    for (final byte in _crypto.bytes(bytes)) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static int? _next(int start, int count, int total) =>
      count > 0 && start + count < total ? start + count : null;

  static String _cookieHeader(Map<String, Object> cookie) => cookie.entries
      .map(
        (entry) =>
            '${entry.key}=${Uri.encodeQueryComponent(entry.value.toString()).replaceAll('+', '%20')}',
      )
      .join('; ');
}
