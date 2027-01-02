import 'music_models.dart';
import 'music_provider.dart';
import 'netease_music_provider.dart';
import 'qq_music_provider.dart';

/// Process-wide provider registry. Tests may replace [instance] with fakes.
class MusicProviders {
  MusicProviders({MusicProvider? netease, MusicProvider? qq})
    : netease = netease ?? NeteaseMusicProvider(),
      qq = qq ?? QqMusicProvider();

  static MusicProviders instance = MusicProviders();

  final MusicProvider netease, qq;

  MusicProvider? forPlatform(MusicPlatform platform) => switch (platform) {
    MusicPlatform.netease => netease,
    MusicPlatform.qq => qq,
    MusicPlatform.local => null,
  };
}
