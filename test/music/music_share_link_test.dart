import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_models.dart';
import 'package:fqapp/services/music/music_share_link.dart';

void main() {
  test(
    'extract official identifiers without following URLs or forwarding sender data',
    () {
      for (final entry in [
        (
          MusicPlatform.netease,
          '分享音乐 https://music.163.com/#/song?id=1234&userid=888。',
          '1234',
          false,
        ),
        (
          MusicPlatform.netease,
          'https://y.music.163.com/m/playlist?id=987',
          '987',
          true,
        ),
        (
          MusicPlatform.qq,
          'https://y.qq.com/n/ryqq/songDetail/00ab23CDe',
          '00ab23CDe',
          false,
        ),
        (
          MusicPlatform.qq,
          'https://i.y.qq.com/n2/m/share/details/taoge.html?id=987',
          '987',
          true,
        ),
        (MusicPlatform.qq, 'https://y.qq.com/n/ryqq/playlist/654', '654', true),
      ]) {
        final result = MusicShareLink.parse(entry.$2, entry.$1)!;
        expect(result.id, entry.$3);
        expect(result.playlist, entry.$4);
      }
      expect(MusicShareLink.parse('普通歌曲', MusicPlatform.qq), isNull);
    },
  );

  test('refuse malformed, cross-platform and untrusted links', () {
    for (final input in [
      'https://evil.qq.com/song/12345',
      'https://y.qq.com.evil.example/playlist/33',
      'https://y.qq.com:8888/playlist/33',
      'https://music.163.com/song?id=33',
      'https://a@y.qq.com/songDetail/abcde',
      'https://y.qq.com/playlist?id=-1',
      'https://y.qq.com/playlist?id=1%262',
      'https://y.qq.com/songDetail/',
    ]) {
      expect(
        () => MusicShareLink.parse(input, MusicPlatform.qq),
        throwsA(isA<MusicProviderException>()),
        reason: input,
      );
    }
  });
}
