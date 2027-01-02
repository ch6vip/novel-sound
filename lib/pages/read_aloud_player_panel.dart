// Adapted from Legado NG 18f1160b ReadAloudPlayerControls.
// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:liquid_glass_easy/liquid_glass_easy.dart'
    show LiquidGlassLight, LiquidGlassStyle;
import 'package:material_ui/material_ui.dart';

import '../widgets/app_motion.dart';
import '../widgets/wenku/src/performance_preferences.dart';
import '../widgets/wenku/wenku_glass.dart' show LiquidGlass;

/// Only the material changes when optics are disabled. Keep the same hit
/// targets and text bounds during theme, motion and accessibility changes.
class ReadAloudPlayerPanel extends StatelessWidget {
  const ReadAloudPlayerPanel({
    super.key,
    required this.child,
    required this.eink,
    required this.liquid,
    this.subtitle = false,
    this.plain = false,
  });

  final Widget child;
  final bool subtitle, plain, eink, liquid;

  @override
  Widget build(BuildContext context) {
    if (plain) return Material(type: MaterialType.transparency, child: child);
    final radius = subtitle ? 15.0 : 19.0;
    final rounded = BorderRadius.circular(radius);
    final contrast = MediaQuery.highContrastOf(context);
    final optics =
        liquid &&
        !contrast &&
        !eink &&
        AppMotion.enabled(context) &&
        PerformanceScope.of(context).glass;
    final content = Material(type: MaterialType.transparency, child: child);
    if (eink || contrast) {
      return Material(
        color: eink ? Colors.white : const Color(0xff0b1726),
        shape: RoundedRectangleBorder(
          borderRadius: rounded,
          side: BorderSide(color: eink ? Colors.black : Colors.white),
        ),
        clipBehavior: Clip.antiAlias,
        child: content,
      );
    }
    final alphaScale = optics ? (subtitle ? .68 : .44) : 1.0;
    Color surfaceColor(int value) {
      final color = Color(value);
      return color.withValues(alpha: color.a * alphaScale);
    }

    final surface = DecoratedBox(
      key: ValueKey(
        subtitle ? 'ng-subtitle-material' : 'ng-transport-material',
      ),
      decoration: BoxDecoration(
        borderRadius: rounded,
        border: optics
            ? null
            : Border.all(color: const Color(0x12bee3ff), width: .5),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: subtitle
              ? [surfaceColor(0x8f183b63), surfaceColor(0x91041739)]
              : [surfaceColor(0x4f4376a6), surfaceColor(0x660a2543)],
        ),
      ),
      child: CustomPaint(
        painter: ReadAloudPanelHighlightPainter(
          radius,
          highlightWidth: optics ? .5 : .65,
          highlightAlphaScale: optics ? (subtitle ? .60 : .65) : 1,
          glossAlphaScale: optics ? .24 : 1,
        ),
        child: content,
      ),
    );
    if (!optics) {
      return ClipRRect(
        borderRadius: rounded,
        child: liquid
            ? ColoredBox(color: const Color(0xff122337), child: surface)
            : surface,
      );
    }
    return ClipRRect(
      borderRadius: rounded,
      child: LiquidGlass(
        key: ValueKey(subtitle ? 'ng-subtitle-glass' : 'ng-transport-glass'),
        radius: radius,
        blur: subtitle ? 15 : 14,
        saturation: subtitle ? 1.15 : 1.30,
        tintColor: Colors.transparent,
        tintOpacity: 0,
        shadowStrength: 0,
        preserveOptics: true,
        // NG uses a signed pixel-displacement shader. The existing Flutter
        // renderer uses a refractive index, so its bending remains an
        // approximation. Keep the role's edge width and a subtle colour split
        // without enabling the package's unrelated rim or interior zoom.
        lensStyle: LiquidGlassStyle(
          specular: const LiquidGlassLight.specular(intensity: 0, thickness: 0),
          glow: const LiquidGlassLight.glow(intensity: 0, thickness: 0),
          refractionIndex: 1.02,
          refractionWidth: subtitle ? 6 : 8,
          dispersion: subtitle ? 8 * .04 : 10 * .05,
          liteGlass: kIsWeb || defaultTargetPlatform != TargetPlatform.android,
        ),
        child: surface,
      ),
    );
  }
}

/// NG panels keep their clear foreground above the refracted material.
class ReadAloudPanelHighlightPainter extends CustomPainter {
  const ReadAloudPanelHighlightPainter(
    this.radius, {
    this.highlightWidth = .65,
    this.highlightAlphaScale = 1,
    this.glossAlphaScale = 1,
  });

  final double radius;
  final double highlightWidth, highlightAlphaScale, glossAlphaScale;

  Color get edgeHighlight => const Color(
    0x50d5f4ff,
  ).withValues(alpha: (0x50 / 255) * highlightAlphaScale);

  Color get surfaceGloss =>
      const Color(0x0ad5f4ff).withValues(alpha: (0x0a / 255) * glossAlphaScale);

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    if (size.isEmpty) return;
    final shape = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    canvas.save();
    canvas.clipRRect(shape);
    canvas.drawRRect(
      shape,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: const Alignment(0, .24),
          colors: [
            surfaceGloss,
            surfaceGloss.withValues(alpha: surfaceGloss.a * .35),
            surfaceGloss.withValues(alpha: 0),
          ],
        ).createShader(bounds),
    );
    // NG paints both a soft band and a thin highlight along the same outline.
    canvas.drawRRect(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = highlightWidth * 3
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            edgeHighlight.withValues(alpha: edgeHighlight.a * .34),
            edgeHighlight.withValues(alpha: edgeHighlight.a * .12),
            edgeHighlight.withValues(alpha: 0),
          ],
        ).createShader(bounds),
    );
    canvas.drawRRect(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = highlightWidth
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            edgeHighlight,
            edgeHighlight.withValues(alpha: edgeHighlight.a * .35),
            edgeHighlight.withValues(alpha: 0),
          ],
        ).createShader(bounds),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(ReadAloudPanelHighlightPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.highlightWidth != highlightWidth ||
      oldDelegate.highlightAlphaScale != highlightAlphaScale ||
      oldDelegate.glossAlphaScale != glossAlphaScale;
}

class ReadAloudPlayButtonSurface extends StatelessWidget {
  const ReadAloudPlayButtonSurface({
    super.key,
    required this.compact,
    required this.eink,
    required this.child,
  });
  final bool compact, eink;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final size = compact ? 43.0 : 48.0;
    final contrast = MediaQuery.highContrastOf(context);
    return Stack(
      alignment: Alignment.center,
      fit: StackFit.expand,
      children: [
        Center(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: eink
                  ? Colors.black
                  : contrast
                  ? Colors.white
                  : null,
              gradient: eink || contrast
                  ? null
                  : const RadialGradient(
                      center: Alignment(-.25, -.9),
                      radius: 1,
                      colors: [
                        Colors.white,
                        Color(0xffdff8ff),
                        Color(0xffafe6ff),
                      ],
                    ),
              boxShadow: eink || contrast || !AppMotion.enabled(context)
                  ? null
                  : const [BoxShadow(color: Color(0x5567d8ff), blurRadius: 18)],
            ),
          ),
        ),
        child,
      ],
    );
  }
}
