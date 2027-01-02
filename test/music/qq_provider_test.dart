import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_credential_store.dart';
import 'package:fqapp/services/music/music_http_client.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/qq_music_provider.dart';
import 'package:fqapp/services/secure_key_storage.dart';

import '../support/fake_music_http_client.dart';

const _euin = 'euin-value';

const _song1 = {
  'mid': 'mid1',
  'title': '歌曲一',
  'name': '歌曲一',
  'singer': [
    {'name': '歌手A'},
    {'name': '歌手B'},
  ],
  'album': {'name': '专辑', 'mid': 'albummid'},
  'interval': 180,
  'type': 0,
  'id': 1001,
  'file': {'media_mid': 'media1', 'size_try': 100},
  'pay': {'pay_month': 1, 'pay_play': 1},
  'vs': ['vsid'],
};

const _song2 = {
  'mid': 'mid2',
  'title': '歌曲二',
  'singer': [
    {'name': '歌手C'},
  ],
  'album': {'name': '专辑2', 'mid': 'albummid2'},
  'interval': 200,
  'type': 1,
  'id': 1002,
  'file': {'media_mid': 'media2', 'size_try': 100},
  'pay': {'pay_month': 0, 'pay_play': 0},
  'vs': ['vsid2'],
};

const _credential = {
  'musicid': 123456,
  'musickey': 'W_Xkey',
  'loginType': 1,
  'str_musicid': '123456',
  'encryptUin': _euin,
  'openid': 'openid',
  'refresh_token': 'refresh',
  'refresh_key': 'rkey',
  'access_token': 'access',
  'expired_at': 9999999999,
  'unionid': 'union',
};

class _QqRouter {
  bool authenticated = false;
  bool allowFullSong = true;
  final List<String> calls = [];
  final List<Object?> writePayloads = [];

  MusicHttpResponse _data(Object data) => fakeJson({
    'code': 0,
    'req_0': {'code': 0, 'data': data},
  });

  Future<MusicHttpResponse> handle(FakeMusicRequest request) async {
    final url = request.url;
    calls.add(url);
    if (url.startsWith('https://api.tencentmusic.com/tme/trpc/proxy')) {
      return fakeJson({
        'data': {
          'data': {'q16': 'q16-value', 'q36': 'q36-value'},
        },
      });
    }
    if (url.startsWith('https://ssl.ptlogin2.qq.com/ptqrshow')) {
      return fakeBytes(
        [1, 2, 3],
        headers: {
          'set-cookie': ['qrsig=sig123; Path=/'],
        },
      );
    }
    if (url.startsWith('https://ssl.ptlogin2.qq.com/ptqrlogin')) {
      expect(request.headers['Cookie'], contains('qrsig=sig123'));
      return fakeBytes(
        utf8.encode(
          "ptuiCB('0','0','https://graph.qq.com/oauth2.0/login_jump?uin=123456&ptsigx=abc','0','登录成功','昵称');",
        ),
      );
    }
    if (url.startsWith('https://ssl.ptlogin2.graph.qq.com/check_sig')) {
      return fakeBytes(
        const [],
        headers: {
          'set-cookie': ['p_skey=skey123; Domain=graph.qq.com; Path=/'],
        },
      );
    }
    if (url.startsWith('https://graph.qq.com/oauth2.0/authorize')) {
      expect(request.fields!['g_tk'], isNotEmpty);
      return fakeBytes(
        const [],
        status: 302,
        headers: {
          'Location': [
            'https://y.qq.com/portal/wx_redirect.html?code=authcode&state=state',
          ],
        },
      );
    }
    if (url.startsWith('https://open.weixin.qq.com/connect/qrconnect')) {
      final state = Uri.parse(url).queryParameters['state'];
      expect(state, isNotEmpty);
      return fakeBytes(utf8.encode('var uuid = "wxuuid12345678";'));
    }
    if (url.startsWith('https://open.weixin.qq.com/connect/qrcode/')) {
      return fakeBytes([9, 8, 7]);
    }
    if (url.startsWith('https://lp.open.weixin.qq.com/connect/l/qrconnect')) {
      return fakeBytes(
        utf8.encode('window.wx_errcode = 405;\nwindow.wx_code = "wxcode";'),
      );
    }
    if (url.startsWith('https://u.y.qq.com/cgi-bin/musicu.fcg')) {
      final body = request.body;
      if (body is! Map) fail('unexpected body ${request.body}');
      final map = body.cast<String, dynamic>();
      final common = (map['comm'] as Map?)?.cast<String, dynamic>() ?? {};
      if (map.containsKey('account')) {
        return fakeJson({
          'code': 0,
          'account': {'code': 0, 'data': {}},
          'home': {
            'code': 0,
            'data': {
              'Info': {
                'BaseInfo': {
                  'EncryptedUin': _euin,
                  'Name': 'QQ用户',
                  'Avatar': 'https://q.qlogo.cn/avatar.jpg',
                },
              },
            },
          },
          'gene': {
            'code': 0,
            'data': {
              'UserInfoCard': {
                'EncryptionAccount': _euin,
                'NickName': 'QQ用户',
                'HeadUrl': '',
                'Signature': '签名',
              },
            },
          },
          'following': {
            'code': 0,
            'data': {'LockFlag': 0, 'Total': 12},
          },
          'fans': {
            'code': 0,
            'data': {'LockFlag': 0, 'Total': 34},
          },
        });
      }
      if (map.containsKey('membership')) {
        return fakeJson({
          'code': 0,
          'membership': {
            'code': 0,
            'data': {
              'identity': {
                'level': 6,
                'icon': 'https://y.gtimg.cn/vip.png',
                'vip': 1,
                'HugeVip': 0,
              },
              'svip': 0,
              'star': 0,
            },
          },
          'soundPower': {
            'code': 0,
            'data': {
              'powerInfo': {'level': 8, 'icon': 'https://y.gtimg.cn/s8.png'},
            },
          },
        });
      }
      final item = (map['req_0'] as Map).cast<String, dynamic>();
      final module = item['module'] as String;
      final method = item['method'] as String;
      final param = (item['param'] as Map?)?.cast<String, dynamic>() ?? {};
      if (module == 'music.getSession.session' && method == 'GetSession') {
        return _data({
          'session': {'uid': 'uid1', 'sid': 'sid1'},
        });
      }
      if (module == 'music.login.LoginServer' &&
          method == 'SendPhoneAuthCode') {
        return _data({});
      }
      if (method == 'Login' || method == 'QQLogin') {
        final login = Map<String, dynamic>.of(_credential);
        if (module == 'QQConnectLogin.LoginServer') {
          login['loginType'] = 2;
        } else if (param.containsKey('strAppid')) {
          login['loginType'] = 1;
        }
        authenticated = true;
        return _data(login);
      }
      if (module == 'music.UserInfo.userInfoServer' &&
          method == 'GetLoginUserInfo') {
        if (!authenticated && common['authst'] == null) {
          return fakeJson({
            'code': 0,
            'req_0': {'code': 1000, 'data': {}},
          });
        }
        return _data({});
      }
      if (module == 'music.pf_song_detail_svr' &&
          method == 'get_song_detail_yqq') {
        expect(param['song_mid'], '00abc123');
        return _data({
          'track_info': {..._song1, 'mid': '00abc123'},
        });
      }
      if (module == 'music.search.SearchCgiService' &&
          method == 'DoSearchForQQMusicMobile') {
        expect(param['query'], '歌曲');
        return _data({
          'body': {
            'item_song': [_song1, _song2],
          },
          'meta': {'sum': 2, 'nextpage': 0},
        });
      }
      if (module == 'music.musicasset.PlaylistBaseRead' &&
          method == 'GetPlaylistByUin') {
        return _data({
          'bFinish': true,
          'total': 2,
          'v_playlist': [
            {
              'tid': '111',
              'dirid': 1,
              'title': '我的歌单',
              'songnum': 2,
              'picurl': 'https://y.gtimg.cn/pic.jpg',
            },
            {'tid': '201', 'dirid': 201, 'title': '我喜欢的音乐', 'songnum': 1},
          ],
        });
      }
      if (module == 'music.musicasset.PlaylistFavRead' &&
          method == 'CgiGetPlaylistFavInfo') {
        return _data({
          'hide': false,
          'hasmore': 0,
          'total': 1,
          'v_list': [
            {
              'dissid': '900',
              'dissname': '收藏歌单',
              'songnum': 3,
              'logo': 'https://y.gtimg.cn/logo.jpg',
            },
          ],
        });
      }
      if (module == 'music.srfDissInfo.DissInfo' && method == 'CgiGetDiss') {
        if (param['disstid'] == 123456) {
          expect(param.containsKey('enc_host_uin'), isFalse);
        }
        return _data({
          'code': 0,
          'total_song_num': 2,
          'hasmore': 0,
          'songlist': [_song1, _song2],
        });
      }
      if (module == 'music.trackInfo.UniformRuleCtrl' &&
          method == 'CgiGetTrackInfo') {
        return _data({
          'tracks': [
            {
              'mid': param['mids'].first,
              'interval': 200,
              'type': 1,
              'file': {'media_mid': 'media2', 'size_try': 100},
              'vs': ['vsid2'],
            },
          ],
        });
      }
      if (module == 'music.vkey.GetVkey' && method == 'UrlGetVkey') {
        final filename = (param['filename'] as List).first as String;
        if (filename.startsWith('M500')) {
          if (!allowFullSong) {
            return _data({
              'midurlinfo': [
                {'result': 104003},
              ],
              'sip': const [],
            });
          }
          return _data({
            'midurlinfo': [
              {
                'result': 0,
                'songmid': param['songmid'].first,
                'filename': filename,
                'purl': '$filename?vkey=full',
              },
            ],
            'sip': ['https://isure.stream.qqmusic.qq.com/'],
          });
        }
        expect(filename, startsWith('RS02'));
        return _data({
          'midurlinfo': [
            {
              'result': 0,
              'songmid': param['songmid'].first,
              'filename': filename,
              'purl': '$filename?vkey=try',
            },
          ],
          'sip': ['https://isure.stream.qqmusic.qq.com/'],
        });
      }
      if (module == 'music.audioCdnDispatch.cdnDispatch' &&
          method == 'GetCdnDispatch') {
        return _data({
          'retcode': 0,
          'sip': ['https://isure.stream.qqmusic.qq.com/'],
        });
      }
      if (module == 'music.musicasset.PlaylistBaseWrite') {
        if (method == 'AddPlaylist') {
          expect(param['dirName'], '新歌单');
          return _data({
            'retCode': 0,
            'result': {'dirId': 55, 'tid': '555', 'dirName': '新歌单'},
          });
        }
        if (method == 'DelPlaylist') {
          expect(param['dirId'], 55);
          return _data({'retCode': 0});
        }
      }
      if (module == 'music.musicasset.PlaylistDetailWrite') {
        writePayloads.add(param);
        return _data({'retCode': 0});
      }
      fail('unhandled cgi $module $method');
    }
    fail('unhandled url $url');
  }
}

void main() {
  late _QqRouter router;
  late MusicCredentialStore credentials;
  late QqMusicProvider provider;

  setUp(() {
    router = _QqRouter();
    credentials = MusicCredentialStore(InMemorySecureKeyStorage());
    provider = QqMusicProvider(
      credentials: credentials,
      clientFactory: () => FakeMusicHttpClient(
        platform: MusicPlatform.qq,
        handler: router.handle,
      ),
    );
  });

  Future<void> phoneLogin() async {
    final session = MusicPhoneLoginSession('13800138000', '86');
    final sent = await provider.sendPhoneCode(session);
    expect(sent.state, MusicPhoneCodeState.sent);
    final result = await provider.loginPhoneCode(session, '123456');
    expect(result.state, MusicLoginState.authenticated);
  }

  test('QQ QR login authorizes and persists credential', () async {
    expect(await provider.isLoggedIn(), isFalse);
    final challenge = await provider.beginLogin();
    expect(challenge.image, [1, 2, 3]);
    final result = await provider.pollLogin(challenge);
    expect(result.state, MusicLoginState.authenticated);
    expect(await provider.isLoggedIn(), isTrue);
    final stored = await credentials.read(MusicPlatform.qq);
    expect(stored?['credential'], isA<Map>());
    expect((stored?['credential'] as Map)['loginType'], 2);
    await provider.logout();
    expect(await provider.isLoggedIn(), isFalse);
    expect(await credentials.read(MusicPlatform.qq), isNull);
  });

  test('WeChat QR login exchanges code for music credential', () async {
    final challenge = await provider.beginWechatLogin();
    expect(challenge.image, [9, 8, 7]);
    final result = await provider.pollLogin(challenge);
    expect(result.state, MusicLoginState.authenticated);
    expect(await provider.isLoggedIn(), isTrue);
    final stored = await credentials.read(MusicPlatform.qq);
    expect((stored?['credential'] as Map)['loginType'], 1);
  });

  test('phone login sends code, verifies and reads profile/extras', () async {
    await phoneLogin();
    final profile = await provider.accountProfile();
    expect(profile.userId, '123456');
    expect(profile.nickname, 'QQ用户');
    expect(profile.avatarUrl, 'https://q.qlogo.cn/avatar.jpg');
    expect(profile.followingCount, 12);
    expect(profile.followerCount, 34);
    final extras = await provider.accountExtras('123456');
    expect(extras.membership?.level, 6);
    expect(extras.membership?.isActive, isTrue);
    expect(extras.musicLevel, 8);
    expect(extras.musicLevelIconUrl, 'https://y.gtimg.cn/s8.png');
  });

  test(
    'shared QQ song and playlist resolve without account identifiers',
    () async {
      final track = await provider.sharedSong('00abc123');
      expect(track.id, '00abc123');
      final page = await provider.playlistTracks(
        const MusicPlaylist(
          id: '123456',
          title: '分享',
          platform: MusicPlatform.qq,
          shared: true,
        ),
      );
      expect(page.items.map((track) => track.id), ['mid1', 'mid2']);
      expect(await provider.isLoggedIn(), isFalse);
    },
  );

  test('search, playlists, playlist tracks and writes', () async {
    await phoneLogin();
    final search = await provider.search('歌曲');
    expect(search.items.map((track) => track.id), ['mid1', 'mid2']);
    expect(search.items.first.artist, '歌手A / 歌手B');
    expect(search.items.first.coverUrl, contains('albummid'));
    expect(search.items.first.durationMs, 180000);
    expect(search.items.first.mediaId, 'media1');
    expect(search.items.first.numericId, 1001);
    expect(search.items.first.isVip, isTrue);
    expect(search.items[1].isVip, isFalse);
    expect(search.total, 2);
    expect(search.nextOffset, 30);

    final playlists = await provider.playlists();
    expect(playlists.items.map((playlist) => playlist.id), [
      '111',
      '201',
      '900',
    ]);
    expect(playlists.items[0].kind, MusicPlaylistKind.owned);
    expect(playlists.items[0].editable, isTrue);
    expect(playlists.items[1].kind, MusicPlaylistKind.system);
    expect(playlists.items[2].kind, MusicPlaylistKind.collected);
    expect(playlists.total, 3);
    expect(playlists.nextOffset, isNull);

    final owned = playlists.items.first;
    final tracks = await provider.playlistTracks(owned);
    expect(tracks.items.map((track) => track.id), ['mid1', 'mid2']);
    expect(tracks.total, 2);
    expect(tracks.nextOffset, isNull);

    final created = await provider.createPlaylist(' 新歌单 ');
    expect(created.id, '555');
    expect(created.kind, MusicPlaylistKind.owned);
    expect(created.extra, contains('"dirid":55'));
    await provider.addTracks(created, [search.items.first]);
    await provider.removeTracks(created, [search.items.first]);
    expect(router.writePayloads, hasLength(2));
    expect((router.writePayloads.first as Map)['v_songInfo'], [
      {'songId': 1001, 'songType': 0},
    ]);
    await provider.deletePlaylist(created);

    final source = await provider.resolve(search.items.first);
    expect(
      source.url,
      'https://isure.stream.qqmusic.qq.com/M500media1.mp3?vkey=full',
    );
    expect(source.headers['Referer'], 'https://y.qq.com/');
    expect(source.preview, isFalse);
    expect(source.standalonePreview, isFalse);
  });

  test('QQ preview requests RS02 standalone file after 104003', () async {
    await phoneLogin();
    final search = await provider.search('歌曲');
    router.allowFullSong = false;
    final source = await provider.resolvePreview(search.items[1]);
    expect(
      source.url,
      'https://isure.stream.qqmusic.qq.com/RS02vsid2.mp3?vkey=try',
    );
    expect(source.preview, isTrue);
    expect(source.standalonePreview, isTrue);
    expect(source.fullDurationMs, 200000);
    await expectLater(
      provider.resolve(search.items[1]),
      throwsA(
        isA<MusicProviderException>().having(
          (error) => error.platformCode,
          'code',
          104003,
        ),
      ),
    );
  });
}
