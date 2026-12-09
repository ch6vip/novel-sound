import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../services/theme_package.dart';

/// One background renderer shared by app surfaces, the reader and the editor.
/// Text is always painted above a palette-coloured veil; the image is decoration
/// and cannot intercept scrolling, selection or navigation gestures.
class ThemeBackdrop extends StatelessWidget {
  const ThemeBackdrop({
    super.key,
    required this.child,
    this.presentation,
    this.colors,
    this.brightness,
  });

  final Widget child;
  final ThemePresentation? presentation;
  final ThemeColors? colors;
  final Brightness? brightness;

  @override
  Widget build(BuildContext context) {
    final palette = colors ?? ThemeColors.of(context);
    final options =
        presentation ?? Theme.of(context).extension<ThemePresentation>();
    final mode = brightness ?? Theme.of(context).brightness;
    final spec = options?.background(mode);
    if (palette == null || spec?.path == null) return child;
    final image = Image.file(
      File(spec!.path!),
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      cacheWidth: 1440,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => ColoredBox(color: palette.background),
    );
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: palette.background),
                  if (spec.blur > 0)
                    ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: spec.blur,
                        sigmaY: spec.blur,
                      ),
                      child: image,
                    )
                  else
                    image,
                  ColoredBox(color: Colors.black.withValues(alpha: spec.dim)),
                  // This veil keeps both light and dark text close to the
                  // checked solid palette, even on a high-contrast photograph.
                  ColoredBox(color: palette.background.withValues(alpha: .78)),
                ],
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}
