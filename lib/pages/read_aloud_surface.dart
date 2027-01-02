import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../services/theme_package.dart';
import '../widgets/app_motion.dart';
import '../widgets/home/home_design.dart';
import '../widgets/theme_backdrop.dart';
import '../widgets/wenku/wenku_glass.dart' show LiquidGlass;

/// The player's status bar is normally light on artwork. Full-page tools
/// need to use their own canvas brightness when they cover that artwork.
class ReadAloudPageBackdrop extends StatelessWidget {
  const ReadAloudPageBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = HomePalette.of(context);
    final presentation = theme.extension<ThemePresentation>();
    final hasCustomBackdrop =
        presentation?.background(theme.brightness).path != null ||
        (presentation?.effects.resolvedMode ?? 'none') != 'none';
    final multicolor =
        !palette.eink &&
        !palette.dark &&
        palette.custom == null &&
        !hasCustomBackdrop &&
        !MediaQuery.highContrastOf(context);
    final dark =
        ThemeData.estimateBrightnessForColor(palette.canvas) == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(statusBarColor: Colors.transparent),
      child: multicolor
          ? Stack(
              fit: StackFit.passthrough,
              children: [
                const Positioned.fill(
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        key: ValueKey('read-aloud-ng-multicolor'),
                        painter: _NgMulticolorLightFieldPainter(),
                      ),
                    ),
                  ),
                ),
                Theme(
                  data: theme.copyWith(
                    colorScheme: theme.colorScheme.copyWith(
                      surface: const Color(0x99FFFFFF),
                    ),
                  ),
                  child: child,
                ),
              ],
            )
          : ThemeBackdrop(child: child),
    );
  }
}

/// Ported from Legado NG's NgMulticolorLightFieldDrawable.kt at 18f1160b.
/// Original authors retain copyright. Distributed under GPLv3. See
/// assets/licenses/legado_ng/NOTICE and the accompanying license text.
class _NgMulticolorLightFieldPainter extends CustomPainter {
  const _NgMulticolorLightFieldPainter();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = size.width, h = size.height;
    final bounds = Offset.zero & size;
    Offset point(double x, double y) => Offset(x * w, y * h);
    ui.Shader linear(
      double sx,
      double sy,
      double ex,
      double ey,
      List<Color> colors, [
      List<double>? stops,
    ]) => ui.Gradient.linear(
      point(sx, sy),
      point(ex, ey),
      colors,
      stops ?? List.generate(colors.length, (i) => i / (colors.length - 1)),
    );
    ui.Shader ellipse(
      double cx,
      double cy,
      double rx,
      double ry,
      List<Color> colors,
      List<double> stops,
    ) => ui.Gradient.radial(
      Offset.zero,
      1,
      colors,
      stops,
      TileMode.clamp,
      Float64List.fromList([
        w * rx,
        0,
        0,
        0,
        0,
        h * ry,
        0,
        0,
        0,
        0,
        1,
        0,
        w * cx,
        h * cy,
        0,
        1,
      ]),
    );
    final paint = Paint()..isAntiAlias = true;
    void fill(ui.Shader shader, [Path? path]) {
      paint.shader = shader;
      if (path == null) {
        canvas.drawRect(bounds, paint);
      } else {
        canvas.drawPath(path, paint);
      }
    }

    final colorEdge = Path()
      ..moveTo(w * .72, h * -.08)
      ..cubicTo(w * .52, h * .08, w * .54, h * .19, w * .74, h * .29)
      ..cubicTo(w * .80, h * .32, w * .84, h * .34, w * .82, h * .37)
      ..cubicTo(w * .78, h * .43, w * .65, h * .48, w * .56, h * .54)
      ..cubicTo(
        w * .425,
        h * .63,
        w * .407556,
        h * .693444,
        w * .515556,
        h * .744444,
      )
      ..cubicTo(w * .623556, h * .795444, w * .85, h * .90, w * 1.12, h * .93);
    final color = Path.from(colorEdge)
      ..lineTo(w * 1.12, h * -.08)
      ..close();
    final mint = Path()
      ..moveTo(w * -.12, h * .38)
      ..cubicTo(w * .23, h * .43, w * .47, h * .62, w * .62, h * .76)
      ..lineTo(w * 1.12, h * .76)
      ..lineTo(w * 1.12, h * 1.10)
      ..lineTo(w * -.12, h * 1.10)
      ..close();
    final light = Path.from(colorEdge)
      ..lineTo(w * 1.04, h * .93)
      ..cubicTo(
        w * .77,
        h * .90,
        w * .543556,
        h * .795444,
        w * .435556,
        h * .744444,
      )
      ..cubicTo(w * .327556, h * .693444, w * .345, h * .63, w * .48, h * .54)
      ..cubicTo(w * .57, h * .48, w * .70, h * .43, w * .74, h * .37)
      ..cubicTo(w * .76, h * .34, w * .72, h * .32, w * .66, h * .29)
      ..cubicTo(w * .46, h * .19, w * .44, h * .08, w * .64, h * -.08)
      ..close();
    canvas.save();
    canvas.clipRect(bounds);
    fill(
      linear(.1, 0, .55, 1, const [
        Color(0xFF43CFF1),
        Color(0xFFAAF2E6),
        Color(0xFF96E9CF),
      ]),
    );
    fill(
      linear(0, .38, .4, 1, const [
        Color(0xFFADEED7),
        Color(0xFF81E3B9),
        Color(0xFF77DDC0),
      ]),
      mint,
    );

    // Rasterize the silhouette once to preserve coverage at the warm join.
    canvas.saveLayer(bounds, Paint());
    canvas.drawPath(color, Paint()..color = Colors.white);
    paint.blendMode = BlendMode.srcIn;
    fill(
      linear(
        .8,
        0,
        .8,
        1,
        const [
          Color(0xFF559AF5),
          Color(0xFF83B2F3),
          Color(0xFFACB5EF),
          Color(0xFFCEADE8),
          Color(0xFFFFA2AF),
          Color(0xFFF9CAB8),
        ],
        const [0, .23, .34, .42, .65, 1],
      ),
    );
    paint.blendMode = BlendMode.srcOver;

    final warmAxisX = .26 / w, warmAxisY = -.55 / h;
    final warmScale = .25 / (warmAxisX * warmAxisX + warmAxisY * warmAxisY);
    canvas.saveLayer(bounds, Paint()..blendMode = BlendMode.srcATop);
    paint.shader = linear(
      .45,
      .66,
      .45 + warmAxisX * warmScale / w,
      .66 + warmAxisY * warmScale / h,
      const [
        Color(0xFFFFD8A4),
        Color(0xFFFFAD85),
        Color(0xFFFFB3A6),
        Color(0xFFF9CAB8),
      ],
      const [0, .37037037, .74074074, 1],
    );
    canvas.drawRect(Rect.fromLTRB(0, h * .54, w, h), paint);
    paint.blendMode = BlendMode.dstIn;
    fill(
      ellipse(
        .70,
        .37,
        .672,
        .32,
        const [Color(0x00FFFFFF), Color(0x00FFFFFF), Color(0xFFFFFFFF)],
        const [0, .7809524, 1],
      ),
    );
    paint.blendMode = BlendMode.srcOver;
    canvas.restore();
    canvas.restore();

    fill(
      linear(
        0,
        0,
        0,
        1,
        const [
          Color(0x66F0FFFF),
          Color(0x50F4FFFF),
          Color(0x20FFFFFF),
          Color(0x00FFFFFF),
        ],
        const [0, .24, .42, .57],
      ),
      light,
    );
    fill(
      ellipse(
        .18,
        1.12,
        .85,
        .32,
        const [Color(0x30F2F8EB), Color(0x10F2F8EB), Color(0x00F2F8EB)],
        const [0, .55, 1],
      ),
    );
    fill(
      ui.Gradient.radial(
        point(.48, .48),
        math.sqrt(w * w + h * h) * .53,
        const [Color(0x18FFFFFF), Color(0x00FFFFFF)],
      ),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_NgMulticolorLightFieldPainter oldDelegate) => false;
}

/// showDialog captures InheritedTheme, so a popup follows the originating
/// drawer even when opened in the root navigator.
class ReadAloudSurfaceStyle extends InheritedTheme {
  const ReadAloudSurfaceStyle({
    super.key,
    required this.eink,
    required this.liquid,
    required super.child,
  });

  final bool eink, liquid;

  static ReadAloudSurfaceStyle? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReadAloudSurfaceStyle>();

  @override
  bool updateShouldNotify(ReadAloudSurfaceStyle oldWidget) =>
      oldWidget.eink != eink || oldWidget.liquid != liquid;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      ReadAloudSurfaceStyle(eink: eink, liquid: liquid, child: child);
}

/// A single material layer for drawers and nested dialogs. No additional
/// backdrop filters are placed behind the controls or individual rows.
class ReadAloudSurface extends StatelessWidget {
  const ReadAloudSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final style = ReadAloudSurfaceStyle.maybeOf(context);
    final colors = Theme.of(context).colorScheme;
    final eink = style?.eink == true;
    final contrast = MediaQuery.highContrastOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (!eink &&
        !contrast &&
        style?.liquid == true &&
        AppMotion.enabled(context)) {
      return LiquidGlass(
        radius: radius,
        blur: 9,
        thickness: 26,
        tintColor: colors.surface,
        tintOpacity: dark ? .82 : .75,
        padding: padding,
        preserveOptics: true,
        child: child,
      );
    }
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: eink || contrast
            ? BorderSide(color: colors.onSurface)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );
  }
}

/// Uses bounded width instead of intrinsic sizing so responsive selectors,
/// text fields and scrollable lists can share the same dialog.
class ReadAloudDialog extends StatelessWidget {
  const ReadAloudDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.scrollable = true,
  });

  final Widget title, content;
  final List<Widget> actions;
  // False for dialogs with a separately scrollable body and a fixed header.
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasActions = actions.isNotEmpty;
    final compact = MediaQuery.sizeOf(context).height < 500;
    final header = Padding(
      padding: EdgeInsets.fromLTRB(20, compact ? 8 : 20, 20, 0),
      child: Semantics(
        header: true,
        namesRoute: true,
        child: DefaultTextStyle(
          style: theme.textTheme.titleLarge!.copyWith(
            fontSize: 19,
            fontWeight: FontWeight.w600,
            color: colors.onSurface,
          ),
          child: title,
        ),
      ),
    );
    final body = Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        compact ? 8 : 16,
        20,
        hasActions || compact ? 8 : 22,
      ),
      child: DefaultTextStyle(
        style: theme.textTheme.bodyMedium!.copyWith(color: colors.onSurface),
        child: content,
      ),
    );
    final buttons = Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: actions,
      ),
    );
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.symmetric(
        horizontal: 16,
        vertical: compact ? 8 : 20,
      ),
      constraints: const BoxConstraints(maxWidth: 420),
      child: ReadAloudSurface(
        child: LayoutBuilder(
          builder: (context, bounds) {
            // Keep all actions reachable above the soft keyboard.
            final short =
                bounds.maxHeight < MediaQuery.textScalerOf(context).scale(260);
            if (short || scrollable) {
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [header, body, if (hasActions) buttons],
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                Flexible(child: body),
                if (hasActions) buttons,
              ],
            );
          },
        ),
      ),
    );
  }
}

class ReadAloudSegments<T> extends StatelessWidget {
  const ReadAloudSegments({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.keyFor,
  });

  final T? value;
  final Map<T, String> items;
  final ValueChanged<T>? onChanged;
  final Key? Function(T)? keyFor;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final eink = ReadAloudSurfaceStyle.maybeOf(context)?.eink == true;
    final motion = !eink && AppMotion.enabled(context);
    final label = theme.textTheme.labelLarge!.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
    );
    final entries = items.entries.toList();
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final widths = [
      for (final entry in entries)
        math.max(
          48.0,
          (painter
                    ..text = TextSpan(text: entry.value, style: label)
                    ..layout())
                  .width
                  .ceilToDouble() +
              16,
        ),
    ];
    painter.dispose();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: eink ? colors.surface : colors.onSurface.withValues(alpha: .065),
        border: Border.all(
          color: eink
              ? colors.onSurface
              : colors.onSurface.withValues(alpha: .08),
        ),
        borderRadius: BorderRadius.circular(17),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final total = widths.reduce((a, b) => a + b);
            final available = constraints.hasBoundedWidth
                ? constraints.maxWidth
                : total;
            // Prefer a single row with extra room for longer titles. Use a
            // balanced grid when localized labels or text scaling need more.
            final columns = total <= available
                ? entries.length
                : (entries.length >= 4 &&
                          available >= 2 * widths.reduce(math.max)
                      ? 2
                      : 1);
            final equal = available / columns;
            final even =
                columns != entries.length || widths.every((w) => w <= equal);
            return Wrap(
              children: [
                for (var i = 0; i < entries.length; i++)
                  SizedBox(
                    width: even
                        ? equal
                        : widths[i] + (available - total) / columns,
                    child: ChoiceChip(
                      key: keyFor?.call(entries[i].key),
                      showCheckmark: false,
                      side: BorderSide.none,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                      backgroundColor: Colors.transparent,
                      selectedColor: colors.primary,
                      padding: EdgeInsets.zero,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.standard,
                      chipAnimationStyle: motion
                          ? null
                          : ChipAnimationStyle(
                              selectAnimation: AnimationStyle.noAnimation,
                              enableAnimation: AnimationStyle.noAnimation,
                            ),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Center(
                          heightFactor: 1,
                          child: Text(
                            entries[i].value,
                            textAlign: TextAlign.center,
                            style: label.copyWith(
                              color: onChanged == null
                                  ? theme.disabledColor
                                  : entries[i].key == value
                                  ? colors.onPrimary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      selected: entries[i].key == value,
                      onSelected: onChanged == null
                          ? null
                          : (_) => onChanged!(entries[i].key),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
