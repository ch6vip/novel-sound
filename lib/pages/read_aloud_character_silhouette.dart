// Asset selection follows Legado NG 18f1160b BookCharacterSilhouettes.kt.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_character_art.dart';
import '../widgets/home/home_archive.dart' show einkCoverFilter;

@immutable
class CharacterSilhouetteAsset {
  const CharacterSilhouetteAsset({
    required this.name,
    required this.background,
    required this.sourceSize,
  });

  final String name;
  final Color background;
  final Size sourceSize;
  String get assetPath =>
      'assets/legado_ng/silhouettes/book_character_silhouette_$name.webp';

  /// Decode for the visible crop. Avatars and album thumbnails share small
  /// cache entries, while a full-screen portrait can use the complete source.
  int decodeWidth(Size viewport, double devicePixelRatio) {
    final physicalWidth =
        math.max(
          viewport.width,
          viewport.height * sourceSize.width / sourceSize.height,
        ) *
        devicePixelRatio;
    return math.min(
      sourceSize.width.toInt(),
      math.max(64, (physicalWidth / 64).ceil() * 64),
    );
  }
}

CharacterSilhouetteAsset characterSilhouetteAsset({
  required CharacterArtGender gender,
  required CharacterArtRole role,
  required CharacterSilhouetteStyle style,
  bool hasPortrait = false,
}) {
  if (gender == CharacterArtGender.unknown ||
      role == CharacterArtRole.neutral) {
    return const CharacterSilhouetteAsset(
      name: 'neutral',
      background: Color(0xffe3e8f1),
      sourceSize: Size(1051, 1497),
    );
  }
  final resolvedStyle = hasPortrait || style == CharacterSilhouetteStyle.auto
      ? CharacterSilhouetteStyle.generic
      : style;
  final female = gender == CharacterArtGender.female;
  return CharacterSilhouetteAsset(
    name: '${resolvedStyle.name}_${gender.name}_${role.name}',
    background: female ? const Color(0xfff7dde0) : const Color(0xffd6e6fa),
    sourceSize: female ? const Size(994, 1582) : const Size(1051, 1497),
  );
}

/// NG's bundled artwork is cropped from the top in both round avatars and
/// portraits. No recolouring is applied outside the e-ink display mode.
class CharacterSilhouetteImage extends StatelessWidget {
  const CharacterSilhouetteImage({
    super.key,
    required this.gender,
    required this.role,
    required this.style,
    required this.eink,
    this.hasPortrait = false,
  });

  final CharacterArtGender gender;
  final CharacterArtRole role;
  final CharacterSilhouetteStyle style;
  final bool eink, hasPortrait;

  @override
  Widget build(BuildContext context) {
    final asset = characterSilhouetteAsset(
      gender: gender,
      role: role,
      style: style,
      hasPortrait: hasPortrait,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : asset.sourceSize.width;
        final height = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : width * asset.sourceSize.height / asset.sourceSize.width;
        Widget image = Image.asset(
          asset.assetPath,
          key: ValueKey('read-aloud-silhouette-${asset.name}'),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          cacheWidth: asset.decodeWidth(
            Size(width, height),
            MediaQuery.devicePixelRatioOf(context),
          ),
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          excludeFromSemantics: true,
        );
        if (eink) {
          image = ColorFiltered(colorFilter: einkCoverFilter, child: image);
        }
        return ColoredBox(
          color: eink ? Colors.white : asset.background,
          child: image,
        );
      },
    );
  }
}
