import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_crypto.dart';
import 'package:fqapp/services/music/music_credential_store.dart';
import 'package:fqapp/services/music/music_http_client.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/netease_crypto.dart';
import 'package:fqapp/services/music/netease_music_provider.dart';
import 'package:fqapp/services/secure_key_storage.dart';

import '../support/fake_music_http_client.dart';

const _secret = 'abcdefghijklmnop';
const _iv = '0102030405060708';

List<int> _hex(String value) => [
  for (var index = 0; index < value.length; index += 2)
    int.parse(value.substring(index, index + 2), radix: 16),
];

class _NeteaseRouter {
  List<int> expectedSongIds = const [111, 222];
  bool authenticated = false;
  String? createdPlaylist;
  final List<String> routes = [];
  final List<String> trackOps = [];

  Future<MusicHttpResponse> handle(FakeMusicRequest request) async {
    final uri = Uri.parse(request.url);
    late final String path;
    late final Map<String, dynamic> data;
    if (uri.path.startsWith('/weapi/')) {
      path = '/api/${uri.path.substring('/weapi/'.length)}';
      final params = request.fields!['params']!;
      final first = MusicCrypto.aesCbcDecrypt(
        base64Decode(params),
        utf8.encode(_secret),
        utf8.encode(_iv),
      );
      final plain = MusicCrypto.aesCbcDecrypt(
        base64Decode(utf8.decode(first)),
        utf8.encode('0CoJUm6Qyw8W8jud'),
        utf8.encode(_iv),
      );
      data = (jsonDecode(utf8.decode(plain)) as Map).cast<String, dynamic>();
    } else if (uri.path.startsWith('/eapi/')) {
      final plain = MusicCrypto.aesEcbDecrypt(
        _hex(request.fields!['params']!.toLowerCase()),
        utf8.encode('e82ckenh8dichen8'),
      );
      final text = utf8.decode(plain);
      final parts = text.split('-36cd479b6b5-');
      expect(parts, hasLength(3));
      path = parts[0];
      data = (jsonDecode(parts[1]) as Map).cast<String, dynamic>();
      final digest = crypto.md5
          .convert(utf8.encode('nobody${path}use${parts[1]}md5forencrypt'))
          .toString();
      expect(parts[2], digest);
    } else {
      fail('unexpected url ${request.url}');
    }
    routes.add(path);
    final cookie = request.headers['Cookie'] ?? '';
    final hasSession = cookie.contains('MUSIC_U=token');
    switch (path) {
      case '/api/login/qrcode/unikey':
        return fakeJson({'code': 200, 'unikey': 'qr-key-123'});
      case '/api/login/qrcode/client/login':
        authenticated = true;
        return fakeJson(
          {'code': 803, 'message': '授权登录成功'},
          headers: {
            'set-cookie': ['MUSIC_U=token; Path=/; Max-Age=3600'],
          },
        );
      case '/api/sms/captcha/sent':
        expect(data['cellphone'], '13800138000');
        expect(data['ctcode'], '86');
        return fakeJson({'code': 200});
      case '/api/w/login/cellphone':
        expect(data['phone'], '13800138000');
        expect(data['captcha'], '123456');
        authenticated = true;
        return fakeJson(
          {'code': 200},
          headers: {
            'set-cookie': ['MUSIC_U=token; Path=/; Max-Age=3600'],
          },
        );
      case '/api/w/nuser/account/get':
        if (!authenticated && !hasSession) {
          return fakeJson({'code': 200, 'account': null, 'profile': null});
        }
        return fakeJson({
          'code': 200,
          'account': {'id': 42},
          'profile': {
            'userId': 42,
            'nickname': '用户',
            'avatarUrl': 'https://p1.music.126.net/avatar.jpg',
            'signature': '签名',
          },
        });
      case '/api/v1/user/detail/42':
        return fakeJson({
          'code': 200,
          'level': 8,
          'listenSongs': 123,
          'profile': {
            'userId': 42,
            'nickname': '用户',
            'avatarUrl': 'https://p1.music.126.net/avatar.jpg',
            'signature': '签名',
            'follows': 5,
            'followeds': 6,
            'playlistCount': 7,
          },
        });
      case '/api/music-vip-membership/front/vip/info':
        expect(data['userId'], '42');
        return fakeJson({
          'code': 200,
          'data': {
            'userId': 42,
            'redVipLevel': 6,
            'redVipLevelIcon': 'https://p1.music.126.net/vip.png',
          },
        });
      case '/api/cloudsearch/pc':
        expect(data['s'], '歌曲');
        return fakeJson({
          'code': 200,
          'result': {
            'songCount': 2,
            'songs': [
              {
                'id': 111,
                'name': '歌曲一',
                'ar': [
                  {'name': '歌手A'},
                  {'name': '歌手B'},
                ],
                'al': {
                  'name': '专辑',
                  'picUrl': 'https://p1.music.126.net/cover.jpg',
                },
                'dt': 180000,
                'fee': 1,
              },
              {
                'id': 222,
                'name': '歌曲二',
                'ar': [
                  {'name': '歌手C'},
                ],
                'al': {'name': '专辑2'},
                'duration': 200000,
              },
            ],
            'privileges': [
              {'id': 222, 'fee': 0},
            ],
          },
        });
      case '/api/user/playlist':
        expect(data['uid'], '42');
        return fakeJson({
          'code': 200,
          'more': false,
          'playlist': [
            {
              'id': 1001,
              'name': '我的歌单',
              'creator': {'userId': 42},
              'specialType': 0,
              'trackCount': 2,
              'coverImgUrl': 'https://p1.music.126.net/p.jpg',
            },
            {
              'id': 1002,
              'name': '我喜欢的音乐',
              'creator': {'userId': 42},
              'specialType': 5,
              'trackCount': 1,
            },
            {
              'id': 1003,
              'name': '收藏歌单',
              'creator': {'userId': 99},
              'trackCount': 3,
            },
          ],
        });
      case '/api/v6/playlist/detail':
        final id = data['id'].toString();
        return fakeJson({
          'code': 200,
          'playlist': {
            'id': int.parse(id),
            'trackCount': 2,
            'trackIds': [
              {'id': 111},
              {'id': 222},
            ],
          },
        });
      case '/api/v3/song/detail':
        final requests = jsonDecode(data['c'] as String) as List;
        final ids = requests.map((row) => (row as Map)['id']).toList();
        expect(ids, expectedSongIds);
        return fakeJson({
          'code': 200,
          'songs': [
            for (final id in ids)
              {
                'id': id,
                'name': '歌曲$id',
                'ar': [
                  {'name': '歌手'},
                ],
                'al': {
                  'name': '专辑',
                  'picUrl': 'https://p1.music.126.net/c.jpg',
                },
                'dt': 180000,
                'fee': id == 111 ? 1 : 0,
              },
          ],
          'privileges': [
            {'id': 111, 'fee': 1},
            {'id': 222, 'fee': 0},
          ],
        });
      case '/api/playlist/create':
        createdPlaylist = data['name'] as String;
        return fakeJson({
          'code': 200,
          'playlist': {'id': 998, 'name': data['name'], 'coverImgUrl': ''},
        });
      case '/api/batch':
        expect(
          jsonDecode(data['/api/playlist/update/name'] as String)['id'],
          '998',
        );
        expect(
          jsonDecode(data['/api/playlist/desc/update'] as String)['desc'],
          '新简介',
        );
        return fakeJson({
          'code': 200,
          '/api/playlist/update/name': {'code': 200},
          '/api/playlist/desc/update': {'code': 200},
        });
      case '/api/playlist/remove':
        expect(jsonDecode(data['ids'] as String), ['998']);
        return fakeJson({'code': 200});
      case '/api/playlist/manipulate/tracks':
        trackOps.add('${data['op']}:${data['pid']}:${data['trackIds']}');
        return fakeJson({'code': 200});
      case '/api/playlist/unsubscribe':
        expect(data['id'], '1003');
        return fakeJson({'code': 200});
      case '/api/song/enhance/player/url':
        final ids = jsonDecode(data['ids'] as String) as List;
        final id = ids.first;
        if ('$id' == '222') {
          return fakeJson({
            'code': 200,
            'data': [
              {'id': 222, 'url': null, 'code': 404},
            ],
          });
        }
        return fakeJson({
          'code': 200,
          'data': [
            {
              'id': id,
              'url': 'https://m701.music.126.net/obj/song.mp3',
              'expi': 1200,
              'freeTrialInfo': null,
              'code': 200,
            },
          ],
        });
      default:
        fail('unhandled route $path');
    }
  }
}

void main() {
  late _NeteaseRouter router;
  late MusicCredentialStore credentials;
  late NeteaseMusicProvider provider;

  setUp(() {
    router = _NeteaseRouter();
    credentials = MusicCredentialStore(InMemorySecureKeyStorage());
    provider = NeteaseMusicProvider(
      credentials: credentials,
      crypto: NeteaseCrypto(fixedSecret: _secret),
      clientFactory: () => FakeMusicHttpClient(
        platform: MusicPlatform.netease,
        handler: router.handle,
      ),
    );
  });

  Future<void> login() async {
    final challenge = await provider.beginLogin();
    final result = await provider.pollLogin(challenge);
    expect(result.state, MusicLoginState.authenticated);
  }

  test(
    'shared NetEase song requests exactly one id without account login',
    () async {
      router.expectedSongIds = [222];
      final track = await provider.sharedSong('222');
      expect(track.id, '222');
      expect(track.title, '歌曲222');
      expect(await provider.isLoggedIn(), isFalse);
    },
  );

  test(
    'QR login validates session, reads profile and membership, logout clears',
    () async {
      expect(await provider.isLoggedIn(), isFalse);
      final challenge = await provider.beginLogin();
      expect(challenge.qrContent, contains('codekey=qr-key-123'));
      expect(await provider.isLoggedIn(), isFalse);
      final result = await provider.pollLogin(challenge);
      expect(result.state, MusicLoginState.authenticated);
      expect(await provider.isLoggedIn(), isTrue);
      final profile = await provider.accountProfile();
      expect(profile.userId, '42');
      expect(profile.nickname, '用户');
      expect(profile.level, 8);
      expect(profile.followingCount, 5);
      final membership = await provider.accountMembership('42');
      expect(membership?.level, 6);
      expect(await credentials.read(MusicPlatform.netease), isNotNull);
      await provider.logout();
      expect(await provider.isLoggedIn(), isFalse);
      expect(await credentials.read(MusicPlatform.netease), isNull);
    },
  );

  test(
    'phone code login sends fields, verifies session and persists account',
    () async {
      final session = MusicPhoneLoginSession('13800138000', '86');
      final sent = await provider.sendPhoneCode(session);
      expect(sent.state, MusicPhoneCodeState.sent);
      final result = await provider.loginPhoneCode(session, '123456');
      expect(result.state, MusicLoginState.authenticated);
      expect(await provider.isLoggedIn(), isTrue);
      final stored = await credentials.read(MusicPlatform.netease);
      expect(stored?['uid'], '42');
      expect((stored?['cookies'] as List).isNotEmpty, isTrue);
    },
  );

  test(
    'search, pagination, playlists, writes and playback resolution',
    () async {
      await login();
      final search = await provider.search('歌曲');
      expect(search.items.map((track) => track.id), ['111', '222']);
      expect(search.total, 2);
      expect(search.nextOffset, isNull);
      expect(search.items.first.artist, '歌手A / 歌手B');
      expect(search.items.first.isVip, isTrue);
      expect(search.items[1].isVip, isFalse);
      expect(await provider.search('   '), isA<MusicPage<MusicTrack>>());

      final page = await provider.playlists();
      expect(page.items.map((playlist) => playlist.id), [
        '1001',
        '1002',
        '1003',
      ]);
      expect(page.items[0].kind, MusicPlaylistKind.owned);
      expect(page.items[0].editable, isTrue);
      expect(page.items[1].kind, MusicPlaylistKind.system);
      expect(page.items[2].kind, MusicPlaylistKind.collected);
      expect(page.nextOffset, isNull);

      final owned = page.items.first;
      final tracks = await provider.playlistTracks(owned);
      expect(tracks.items.map((track) => track.id), ['111', '222']);
      expect(tracks.total, 2);
      expect(tracks.nextOffset, isNull);
      expect(await provider.playlistTrackIds(owned), {'111', '222'});

      final created = await provider.createPlaylist(' 新歌单 ');
      expect(created.id, '998');
      expect(created.title, '新歌单');
      expect(created.kind, MusicPlaylistKind.owned);
      final updated = await provider.editPlaylist(created, '更名', '新简介');
      expect(updated.title, '更名');
      expect(updated.description, '新简介');
      await provider.addTracks(updated, search.items.take(1).toList());
      await provider.removeTracks(updated, search.items.take(1).toList());
      expect(router.trackOps, ['add:998:[111]', 'del:998:[111]']);
      await provider.deletePlaylist(updated);
      await provider.unsubscribePlaylist(page.items[2]);

      final source = await provider.resolve(search.items.first);
      expect(source.url, 'https://m701.music.126.net/obj/song.mp3');
      expect(source.headers['Referer'], 'https://music.163.com/');
      expect(source.preview, isFalse);
      final preview = await provider.resolvePreview(search.items.first);
      expect(preview.url, source.url);
      await expectLater(
        provider.resolve(search.items[1]),
        throwsA(
          isA<MusicProviderException>().having(
            (error) => error.platformCode,
            'code',
            404,
          ),
        ),
      );
      expect(router.routes, contains('/api/playlist/create'));
    },
  );

  test('unsupported media URL is rejected', () {
    expect(
      NeteaseMusicProvider.isMediaUrl('https://m701.music.126.net/a.mp3'),
      isTrue,
    );
    expect(
      NeteaseMusicProvider.isMediaUrl('https://evil.example.com/a.mp3'),
      isFalse,
    );
    expect(
      NeteaseMusicProvider.isMediaUrl('http://m701.music.126.net/a.mp3'),
      isTrue,
    );
  });
}
