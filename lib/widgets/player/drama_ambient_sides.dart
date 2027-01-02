import 'dart:math' as math;
import 'dart:ui' show ImageFilter, TileMode;

import 'package:material_ui/material_ui.dart';

import '../../services/drama_ambient.dart';

/// 放在视频之后、弹幕和控件之前。只在两侧空白区合成，原画不参与变换。
class DramaAmbientSides extends StatelessWidget {
  const DramaAmbientSides({super.key, required this.frame});
  final Rect frame;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<DramaAmbient>(
      valueListenable: DramaAmbient.current,
      builder: (context, level, _) {
        if (level == DramaAmbient.off || frame.isEmpty || frame.left < 24) {
          return const SizedBox.shrink();
        }
        return Stack(
          children: [
            for (final left in [true, false])
              Positioned(
                top: frame.top,
                left: left ? 0 : frame.right,
                width: frame.left,
                height: frame.height,
                child: _side(left, level),
              ),
          ],
        );
      },
    ),
  );

  Widget _side(bool left, DramaAmbient level) {
    final width = frame.left;
    final sigma = math.min(22.0, frame.width * .05);
    final scale = width / (frame.width * .30);
    final origin = left ? width : 0.0;
    final offset = origin * (1 + scale) + (left ? 1 : -1) * sigma * scale * 2;
    final reflection = Matrix4.identity()
      ..setEntry(0, 0, -scale)
      ..setEntry(0, 3, offset);
    return RepaintBoundary(
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.compose(
            inner: ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma * 1.9,
              tileMode: TileMode.clamp,
            ),
            outer: ImageFilter.matrix(
              reflection.storage,
              filterQuality: FilterQuality.low,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: left ? Alignment.centerRight : Alignment.centerLeft,
                end: left ? Alignment.centerLeft : Alignment.centerRight,
                colors: [
                  Colors.black.withValues(alpha: 1 - level.brightness),
                  Colors.black.withValues(alpha: 1 - level.brightness * .38),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
