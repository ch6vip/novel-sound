import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/music_phone_protocol.dart';
import 'package:fqapp/services/music/music_playlist_protocol.dart';
import 'package:fqapp/services/music/music_track_vip.dart';
import 'package:fqapp/services/music/netease_account_profile.dart';
import 'package:fqapp/services/music/netease_music_provider.dart';
import 'package:fqapp/services/music/qq_account_profile_parser.dart';
import 'package:fqapp/services/music/qq_music_provider.dart';
import 'package:fqapp/services/music/qq_playback_protocol.dart';
import 'package:fqapp/services/music/qq_wechat_login_protocol.dart';
import 'package:fqapp/services/narration_mix.dart';

void main() {
  group('VIP catalogue markers', () {
    test('NetEase only marks fee=1 and reads nested/privilege fields', () {
      expect(MusicTrackVipParser.netease({'id': 1, 'fee': 1}, null), isTrue);
      expect(MusicTrackVipParser.netease({'id': 1, 'fee': 0}, null), isFalse);
      expect(MusicTrackVipParser.netease({'id': 1, 'fee': 4}, null), isFalse);
      expect(MusicTrackVipParser.netease({'id': 1, 'fee': 8}, null), isFalse);
      expect(MusicTrackVipParser.netease({'id': 1, 'fee': 3}, null), isNull);
      expect(
        MusicTrackVipParser.netease({'id': 1}, {'id': 1, 'fee': 1}),
        isTrue,
      );
      expect(
        MusicTrackVipParser.netease({'id': 1}, {'id': 2, 'fee': 1}),
        isNull,
      );
      expect(
        MusicTrackVipParser.netease({
          'id': 1,
          'privilege': {'id': 1, 'fee': 0},
        }, null),
        isFalse,
      );
      expect(
        MusicTrackVipParser.netease(
          {'fee': null, 'id': 2},
          {'id': 2, 'fee': 1},
        ),
        isTrue,
      );
    });

    test('QQ only marks pay_month=1 and pay_play=1', () {
      expect(
        MusicTrackVipParser.qq({
          'pay': {'pay_month': 1, 'pay_play': 1},
        }),
        isTrue,
      );
      expect(
        MusicTrackVipParser.qq({
          'pay': {'pay_month': 1, 'pay_play': 0},
        }),
        isFalse,
      );
      expect(
        MusicTrackVipParser.qq({
          'pay': {'pay_month': 0, 'pay_play': 1},
        }),
        isFalse,
      );
      expect(
        MusicTrackVipParser.qq({
          'pay': {'pay_month': 2, 'pay_play': 1},
        }),
        isNull,
      );
      expect(
        MusicTrackVipParser.qq({
          'pay': {'pay_month': 1},
        }),
        isNull,
      );
      expect(MusicTrackVipParser.qq(const {}), isNull);
    });
  });

  group('NetEase parsers', () {
    test('account, detail and membership validate identity', () {
      final account = NeteaseAccountProfileParser.account({
        'account': {'id': 42},
        'profile': {
          'userId': 42,
          'nickname': '用户',
          'avatarUrl': 'https://p1.music.126.net/a.jpg',
          'signature': '简介',
        },
      });
      expect(account.userId, '42');
      expect(account.nickname, '用户');
      expect(account.detailsLoaded, isFalse);
      final detail = NeteaseAccountProfileParser.detail({
        'level': 8,
        'listenSongs': 123,
        'profile': {
          'userId': 42,
          'nickname': '新昵称',
          'avatarUrl': '',
          'signature': '新签名',
          'follows': 5,
          'followeds': 6,
          'playlistCount': 7,
        },
      }, account);
      expect(detail.nickname, '新昵称');
      expect(detail.avatarUrl, account.avatarUrl);
      expect(detail.level, 8);
      expect(detail.listenSongs, 123);
      expect(detail.followingCount, 5);
      expect(detail.followerCount, 6);
      expect(detail.playlistCount, 7);
      expect(detail.detailsLoaded, isTrue);
      expect(
        () => NeteaseAccountProfileParser.detail({
          'profile': {'userId': 43},
        }, account),
        throwsA(isA<MusicProviderException>()),
      );
      final membership = NeteaseAccountProfileParser.membership({
        'data': {
          'userId': 42,
          'redVipLevel': 6,
          'redVipLevelIcon': 'https://p1.music.126.net/vip.png',
        },
      }, '42');
      expect(membership?.level, 6);
      expect(membership?.iconUrl, 'https://p1.music.126.net/vip.png');
      expect(
        NeteaseAccountProfileParser.membership({
          'data': {'userId': 42, 'redVipLevel': 0},
        }, '42'),
        isNull,
      );
      expect(
        () => NeteaseAccountProfileParser.membership({
          'data': {'userId': 43, 'redVipLevel': 6},
        }, '42'),
        throwsA(isA<MusicProviderException>()),
      );
      final badIcon = NeteaseAccountProfileParser.membership({
        'data': {
          'redVipLevel': 6,
          'redVipLevelIcon': 'https://evil.example/vip.png',
        },
      }, '42');
      expect(badIcon?.iconUrl, '');
    });

    test(
      'tracks parse artists, album, duration, privileges and numeric ids',
      () {
        final tracks = NeteaseMusicProvider.parseTracks(
          [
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
              'artists': [
                {'name': '歌手C'},
              ],
              'album': {'name': '专辑2'},
              'duration': 200000,
            },
            {'id': 333, 'name': '无时长'},
            {'name': '无 id'},
          ],
          [
            {'id': 222, 'fee': 0},
          ],
        );
        expect(tracks.map((track) => track.id), ['111', '222', '333']);
        expect(tracks.first.artist, '歌手A / 歌手B');
        expect(tracks.first.coverUrl, 'https://p1.music.126.net/cover.jpg');
        expect(tracks.first.durationMs, 180000);
        expect(tracks.first.isVip, isTrue);
        expect(tracks[1].isVip, isFalse);
        expect(tracks[2].durationMs, 0);
      },
    );
  });

  group('Playlist protocol', () {
    test('NetEase classifies ownership, system and collected playlists', () {
      final owned = MusicPlaylistProtocol.netease({
        'id': 1,
        'name': '我的',
        'creator': {'userId': 42},
        'specialType': 0,
        'trackCount': 3,
      }, '42');
      expect(owned?.kind, MusicPlaylistKind.owned);
      expect(owned?.editable, isTrue);
      final system = MusicPlaylistProtocol.netease({
        'id': 2,
        'name': '我喜欢',
        'creator': {'userId': 42},
        'specialType': 5,
      }, '42');
      expect(system?.kind, MusicPlaylistKind.system);
      expect(system?.editable, isFalse);
      final collected = MusicPlaylistProtocol.netease({
        'id': 3,
        'name': '收藏',
        'creator': {'userId': 99},
      }, '42');
      expect(collected?.kind, MusicPlaylistKind.collected);
      expect(collected?.editable, isFalse);
      expect(MusicPlaylistProtocol.netease({'id': 0}, '42'), isNull);
    });

    test('track id collection rejects incomplete responses', () {
      final ids = MusicPlaylistProtocol.neteasePlaylistTrackIds({
        'trackIds': [
          {'id': 11},
          {'id': 22},
        ],
        'trackCount': 2,
      });
      expect(ids, {'11', '22'});
      expect(
        () => MusicPlaylistProtocol.neteasePlaylistTrackIds({
          'trackIds': [
            {'id': 11},
          ],
          'trackCount': 2,
        }),
        throwsA(isA<MusicProviderException>()),
      );
    });

    test('write guards and payloads', () {
      expect(MusicPlaylistProtocol.title('  名称 '), '名称');
      expect(
        () => MusicPlaylistProtocol.title(' '),
        throwsA(isA<MusicProviderException>()),
      );
      const playlist = MusicPlaylist(
        id: '5',
        platform: MusicPlatform.qq,
        title: '歌单',
        ownerId: '42',
        kind: MusicPlaylistKind.owned,
        extra: '{"tid":"5","dirid":12}',
      );
      final payload = MusicPlaylistProtocol.qqTracks(playlist, [
        const MusicTrack(
          id: 'mid',
          platform: MusicPlatform.qq,
          title: '歌',
          songType: 0,
          numericId: 77,
        ),
      ]);
      expect(payload['dirId'], 12);
      expect(payload['v_songInfo'], [
        {'songId': 77, 'songType': 0},
      ]);
      expect(
        () => MusicPlaylistProtocol.requireNeteaseWrite({'code': 502}),
        throwsA(isA<MusicProviderException>()),
      );
      expect(
        () => MusicPlaylistProtocol.requireQqWrite({'retCode': 1}),
        throwsA(isA<MusicProviderException>()),
      );
      expect(
        () => MusicPlaylistProtocol.requireOwned(
          playlist,
          MusicPlatform.qq,
          '99',
        ),
        throwsA(isA<MusicProviderException>()),
      );
    });
  });

  group('Phone protocols', () {
    test('session validates phone, code and cancellation', () {
      final session = MusicPhoneLoginSession(' 13800138000 ', '+86');
      session.bind(MusicPlatform.netease);
      expect(
        () => MusicPhoneProtocol.neteaseLogin(session, '12'),
        throwsA(isA<MusicProviderException>()),
      );
      final request = MusicPhoneProtocol.neteaseLogin(session, '123456');
      expect(request['phone'], '13800138000');
      expect(request['countrycode'], '86');
      expect(request['captcha'], '123456');
      expect(MusicPhoneProtocol.qqSend(session)['areaCode'], '86');
      expect(session.commitIfActive(() {}), isTrue);
      expect(() => session.requireActive(), throwsA(isA<MusicCancelled>()));
    });

    test('NetEase and QQ error mapping', () {
      expect(
        MusicPhoneProtocol.neteaseSendResult({'code': 200}),
        isA<MusicPhoneCodeResult>().having(
          (result) => result.state,
          'state',
          MusicPhoneCodeState.sent,
        ),
      );
      expect(
        MusicPhoneProtocol.neteaseSendResult({
          'code': 414,
          'message': '操作过于频繁',
        }).state,
        MusicPhoneCodeState.rateLimited,
      );
      expect(
        MusicPhoneProtocol.neteaseSendResult({
          'code': 400,
          'message': '需要安全验证',
        }).state,
        MusicPhoneCodeState.securityRequired,
      );
      expect(
        MusicPhoneProtocol.qqSendResult({
          'code': 20276,
          'data': {
            'securityURL':
                'https://y.qq.com/m/client/safety_captcha/index.html',
          },
        }).securityUrl,
        'https://y.qq.com/m/client/safety_captcha/index.html',
      );
      expect(
        MusicPhoneProtocol.qqSendResult({
          'code': 20276,
          'data': {'securityURL': 'http://y.qq.com/x'},
        }).securityUrl,
        '',
      );
      expect(MusicPhoneProtocol.qqLoginError(20271).message, contains('验证码'));
      final oldCredential = {
        'musicid': 42,
        'musickey': 'W_Xkey',
        'openid': 'openid',
        'refresh_token': 'refresh',
        'refresh_key': 'rkey',
        'str_musicid': '42',
        'unionid': 'union',
      };
      expect(MusicPhoneProtocol.qqLoginType(oldCredential), 1);
      final refresh = MusicPhoneProtocol.qqRefreshParameters(oldCredential);
      expect(refresh['loginMode'], 2);
      expect(refresh['str_musicid'], '42');
      expect(refresh.containsKey('access_token'), isFalse);
    });
  });

  group('QQ parsers and playback protocol', () {
    const euin = 'euin-value';
    test('account profile validates encrypted uin and optional blocks', () {
      final profile = QqAccountProfileParser.profile('42', euin, {
        'code': 0,
        'account': {'code': 0, 'data': {}},
        'home': {
          'code': 0,
          'data': {
            'Info': {
              'BaseInfo': {
                'EncryptedUin': euin,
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
              'EncryptionAccount': euin,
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
          'data': {'LockFlag': 1, 'Total': 34},
        },
      });
      expect(profile.nickname, 'QQ用户');
      expect(profile.avatarUrl, 'https://q.qlogo.cn/avatar.jpg');
      expect(profile.followingCount, 12);
      expect(profile.followerCount, isNull);
      expect(profile.detailsLoaded, isFalse);
      expect(
        () => QqAccountProfileParser.profile('42', 'other', {
          'code': 0,
          'account': {'code': 0, 'data': {}},
          'home': {
            'code': 0,
            'data': {
              'Info': {
                'BaseInfo': {'EncryptedUin': euin, 'Name': 'x'},
              },
            },
          },
        }),
        throwsA(isA<MusicProviderException>()),
      );
    });

    test('membership and extras keep expired and S-level independent', () {
      final extras = QqAccountProfileParser.extras({
        'code': 0,
        'membership': {
          'code': 0,
          'data': {
            'identity': {
              'level': 6,
              'icon': 'https://y.gtimg.cn/vip.png',
              'vip': 0,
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
      expect(extras.membership?.level, 6);
      expect(extras.membership?.isActive, isFalse);
      expect(extras.membership?.label, 'VIP Lv.6');
      expect(extras.musicLevel, 8);
      expect(extras.musicLevelIconUrl, 'https://y.gtimg.cn/s8.png');
      expect(extras.musicLevelLoaded, isTrue);
      final partial = QqAccountProfileParser.extras({
        'code': 0,
        'membership': {'code': 1, 'data': {}},
        'soundPower': {'code': 0, 'data': {}},
      });
      expect(partial.membershipLoaded, isFalse);
      expect(partial.membership, isNull);
      expect(
        () => QqAccountProfileParser.extras({
          'code': 0,
          'membership': {'code': 1000, 'data': {}},
          'soundPower': {'code': 0, 'data': {}},
        }),
        throwsA(isA<MusicProviderException>()),
      );
    });

    test('QQ playback protocol checks media identity and RS02 preview', () {
      final info = QqPlaybackProtocol.trackInfo({
        'tracks': [
          {'mid': 'mid1', 'interval': 200, 'type': 0},
        ],
      }, 'mid1');
      expect(info, isNotNull);
      const original = MusicTrack(
        id: 'mid1',
        platform: MusicPlatform.qq,
        title: '歌',
        mediaId: 'old',
        durationMs: 1000,
      );
      final detailed = QqPlaybackProtocol.playbackTrack(original, {
        'mid': 'mid1',
        'interval': 200,
        'type': 1,
        'file': {'media_mid': 'media1', 'size_try': 100},
        'vs': ['vs1'],
      });
      expect(detailed.mediaId, 'media1');
      expect(detailed.songType, 1);
      expect(detailed.durationMs, 200000);
      expect(QqMusicProvider.fileName('mid1', 'media1'), 'M500media1.mp3');
      expect(QqMusicProvider.fileName('mid1', ''), 'M500mid1mid1.mp3');
      expect(
        QqPlaybackProtocol.previewFileName({
          'file': {'size_try': 100},
          'vs': ['vs1'],
        }),
        'RS02vs1.mp3',
      );
      expect(
        QqPlaybackProtocol.previewFileName({
          'file': {'size_try': 0},
          'vs': ['vs1'],
        }),
        isNull,
      );
      final path = QqPlaybackProtocol.mediaPath(
        {
          'midurlinfo': [
            {
              'result': 0,
              'songmid': 'mid1',
              'filename': 'M500media1.mp3',
              'purl': 'M500media1.mp3?vkey=1',
            },
          ],
        },
        'mid1',
        'M500media1.mp3',
      );
      expect(path, 'M500media1.mp3?vkey=1');
      expect(
        () => QqPlaybackProtocol.mediaPath(
          {
            'midurlinfo': [
              {
                'result': 0,
                'songmid': 'other',
                'filename': 'M500media1.mp3',
                'purl': 'M500media1.mp3',
              },
            ],
          },
          'mid1',
          'M500media1.mp3',
        ),
        throwsA(isA<MusicProviderException>()),
      );
      expect(
        () => QqPlaybackProtocol.mediaPath(
          {
            'midurlinfo': [
              {'result': 104003},
            ],
          },
          'mid1',
          'M500media1.mp3',
        ),
        throwsA(
          isA<MusicProviderException>().having(
            (error) => error.platformCode,
            'code',
            104003,
          ),
        ),
      );
      expect(
        QqPlaybackProtocol.mediaAddress('M500media1.mp3?vkey=1', [
          'https://isure.stream.qqmusic.qq.com/',
        ]),
        'https://isure.stream.qqmusic.qq.com/M500media1.mp3?vkey=1',
      );
      expect(
        QqPlaybackProtocol.validMediaUrl(
          'https://isure.stream.qqmusic.qq.com/a.mp3',
        ),
        isTrue,
      );
      expect(
        QqPlaybackProtocol.validMediaUrl('https://evil.example/a.mp3'),
        isFalse,
      );
    });

    test('WeChat login protocol parses identifiers and states', () {
      final url = QqWechatLoginProtocol.authorizationUrl('state-id');
      expect(url, contains('appid=wx48db31d50e334801'));
      expect(url, contains('state=state-id'));
      expect(
        QqWechatLoginProtocol.identifier('var uuid="abcdefgh12345678";'),
        'abcdefgh12345678',
      );
      expect(
        QqWechatLoginProtocol.result(
          'window.wx_errcode = 405;\nwindow.wx_code = "code123";',
        ),
        (MusicLoginState.authenticated, 'code123'),
      );
      expect(
        QqWechatLoginProtocol.result('window.wx_errcode = 408;').$1,
        MusicLoginState.waitingScan,
      );
      expect(
        () => QqWechatLoginProtocol.result('window.wx_errcode = 999;'),
        throwsA(isA<MusicProviderException>()),
      );
    });

    test('QR callback parser reads quoted arguments', () {
      final args = QqMusicProvider.parseQrCallback(
        "ptuiCB('0','0','https://graph.qq.com/oauth2.0/login_jump?uin=123&ptsigx=abc','0','登录成功','昵称');",
      );
      expect(args.first, '0');
      expect(args[2], contains('ptsigx=abc'));
      expect(
        () => QqMusicProvider.parseQrCallback('not a callback'),
        throwsA(isA<MusicProviderException>()),
      );
    });
  });

  group('Online queue track model', () {
    test(
      'online metadata round-trips and resolves without local path',
      () async {
        const music = MusicTrack(
          id: '123',
          platform: MusicPlatform.netease,
          title: '在线歌曲',
          artist: '歌手',
          album: '专辑',
          coverUrl: 'https://p1.music.126.net/a.jpg',
          durationMs: 180000,
          mediaId: 'media',
          songType: 1,
          numericId: 456,
          isVip: true,
        );
        final track = LocalNarrationTrack.fromMusicTrack(music);
        expect(track.isOnline, isTrue);
        expect(track.queueKey, 'netease:123');
        expect(track.nativeTrackId, 'netease:123');
        final restored = LocalNarrationTrack.fromJson(track.toJson());
        expect(restored.platform, MusicPlatform.netease);
        expect(restored.mediaId, 'media');
        expect(restored.songType, 1);
        expect(restored.numericId, 456);
        expect(restored.isVip, isTrue);
        expect(restored.title, '在线歌曲');
        expect(restored.toMusicTrack().key, music.key);
      },
    );
  });
}
