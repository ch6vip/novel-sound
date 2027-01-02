import 'dart:ui' show ImageFilter, TileMode;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/poster_cache.dart';
import '../../services/drama_ambient.dart';
import 'drama_ambient_sides.dart';

/// 推荐卡等待首帧时仅显示静态海报背景。出画后改用当前视频两侧的颜色。
class PlayerBackdrop extends StatelessWidget {
  const PlayerBackdrop({super.key, required this.url}) : frame = null;
  const PlayerBackdrop.live({super.key, required Rect video})
    : frame = video,
      url = '';

  final String url;
  final Rect? frame;

  @override
  Widget build(BuildContext context) {
    if (frame case final video?) return DramaAmbientSides(frame: video);
    return ValueListenableBuilder<DramaAmbient>(
      valueListenable: DramaAmbient.current,
      builder: (_, level, child) => level == DramaAmbient.off
          ? const ColoredBox(color: Colors.black)
          : child!,
      child: _poster(),
    );
  }

  Widget _poster() => IgnorePointer(
    child: ExcludeSemantics(
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xff242735), Color(0xff0e0d12)],
                ),
              ),
            ),
            if (url.isNotEmpty)
              FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: SizedBox(
                  width: 128,
                  height: 88,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: 7,
                      sigmaY: 7,
                      tileMode: TileMode.clamp,
                    ),
                    child: CachedNetworkImage(
                      imageUrl: url,
                      cacheManager: PosterCache.instance,
                      memCacheWidth: 128,
                      fit: BoxFit.cover,
                      fadeInDuration: Duration.zero,
                      errorWidget: (_, _, _) => const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x88000000), Color(0xc9000000)],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The same cover is used during loading and while swiping adjacent pages.
/// A bounded decode avoids keeping a full-resolution poster per page.
class PlayerCover extends StatelessWidget {
  final String url;
  final String? label;
  final bool loading;

  const PlayerCover({
    super.key,
    required this.url,
    this.label,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF27242C), Color(0xFF101014)],
          ),
        ),
      ),
      if (url.isNotEmpty)
        CachedNetworkImage(
          cacheManager: PosterCache.instance,
          imageUrl: url,
          fit: BoxFit.cover,
          memCacheWidth: 720,
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          placeholder: (context, url) => const SizedBox.expand(),
          errorWidget: (context, url, error) => const SizedBox.expand(),
        ),
      const ColoredBox(color: Color(0x88000000)),
      if (loading || label != null)
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loading) ...[
                  const SizedBox.square(
                    dimension: 26,
                    child: CircularProgressIndicator(
                      color: Colors.white70,
                      strokeWidth: 2,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (label != null)
                  Text(
                    label!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 14),
                  ),
              ],
            ),
          ),
        ),
    ],
  );
}
