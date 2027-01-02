// Adapted from Legado NG 18f1160b ReadAloudSoftLightBackground.
// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:material_color_utilities/hct/hct.dart';

@immutable
class ReadAloudSoftLightPalette {
  const ReadAloudSoftLightPalette({
    required this.primary,
    required this.secondary,
    required this.top,
    required this.halo,
    required this.body,
    required this.base,
    required this.bottom,
    required this.mirror,
  });

  final Color primary, secondary, top, halo, body, base, bottom;
  final bool mirror;

  static const neutral = ReadAloudSoftLightPalette(
    primary: Color(0xff7790ac),
    secondary: Color(0xff696b86),
    top: Color(0xff1c3046),
    halo: Color(0xff475a70),
    body: Color(0xff263449),
    base: Color(0xff1a2739),
    bottom: Color(0xff111b2b),
    mirror: false,
  );

  static ReadAloudSoftLightPalette fromRgba(Uint8List rgba) {
    final pixels = rgba.length ~/ 4;
    if (pixels == 0) return neutral;
    final hues = List.generate(24, (_) => _HueGroup());
    for (var i = 0; i + 3 < rgba.length; i += 4) {
      if (rgba[i + 3] < 180) continue;
      final color = Color.fromARGB(
        rgba[i + 3],
        rgba[i],
        rgba[i + 1],
        rgba[i + 2],
      );
      final hsv = HSVColor.fromColor(color);
      final range = hsv.saturation * hsv.value * 255;
      if (hsv.value < .15 || range < 20) continue;
      final bin = ((hsv.hue + 7.5) / 15).toInt();
      for (var index = bin - 1; index <= bin + 1; index++) {
        hues[index % hues.length].add(color, math.min(range.toInt(), 128));
      }
    }
    var first = 0;
    for (var i = 1; i < hues.length; i++) {
      if (hues[i].weight > hues[first].weight) first = i;
    }
    final main = hues[first];
    if (main.count * 25 < pixels || main.weight == 0) return neutral;
    _HueGroup? accent;
    for (var i = 0; i < hues.length; i++) {
      final distance = (i - first).abs();
      final candidate = hues[i];
      if (distance >= 4 &&
          distance <= 20 &&
          candidate.count * 25 >= pixels &&
          (accent == null || candidate.weight > accent.weight)) {
        accent = candidate;
      }
    }
    if (accent != null && accent.weight * 5 < main.weight) accent = null;
    final seed = main.color();
    final other = accent?.color();
    final warm = seed.hue >= 20 && seed.hue <= 105;
    final strength = (main.weight / (pixels * 24)).clamp(.25, 1.0);
    final hue = seed.hue - (warm ? 12 : (1 - strength) * 22);
    final accentHue = other?.hue ?? hue + (warm ? -20 : 30);
    final chroma = (seed.chroma * 1.3).clamp(18.0, 54.0);
    final bodyHue = warm && other != null ? other.hue : hue;
    final baseChroma = warm && other == null
        ? 9.0
        : (chroma * .64).clamp(14.0, 31.0);
    Color tone(double h, double c, double t) =>
        Color(Hct.from(h % 360, c, t).toInt());
    Color shade(double t) =>
        Color.lerp(const Color(0xff0b172a), tone(bodyHue, baseChroma, t), .78)!;
    final lift = (1 - strength) * 6;
    return ReadAloudSoftLightPalette(
      primary: tone(hue, chroma, 77),
      secondary: Color.lerp(
        tone(hue, chroma * .68, 66),
        tone(accentHue, (other?.chroma ?? chroma) * .8, 63),
        strength,
      )!,
      top: shade(22),
      halo: tone(bodyHue, baseChroma, 46),
      body: shade(24 + lift),
      base: shade(19 + lift),
      bottom: shade(14 + lift),
      mirror: warm,
    );
  }

  static Future<ReadAloudSoftLightPalette> decode(Uint8List bytes) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      codec = await descriptor.instantiateCodec(
        targetWidth: 32,
        targetHeight: 48,
      );
      image = (await codec.getNextFrame()).image;
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      return data == null
          ? neutral
          : fromRgba(
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            );
    } catch (_) {
      return neutral;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}

class _HueGroup {
  int count = 0, weight = 0, red = 0, green = 0, blue = 0;

  void add(Color color, int amount) {
    count++;
    weight += amount;
    final argb = color.toARGB32();
    red += ((argb >> 16) & 255) * amount;
    green += ((argb >> 8) & 255) * amount;
    blue += (argb & 255) * amount;
  }

  Hct color() => Hct.fromInt(
    Color.fromARGB(
      255,
      red ~/ weight,
      green ~/ weight,
      blue ~/ weight,
    ).toARGB32(),
  );
}

class ReadAloudSoftLightPainter extends CustomPainter {
  const ReadAloudSoftLightPainter(this.palette, {this.oled = false});
  final ReadAloudSoftLightPalette palette;
  final bool oled;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, .22, .42, .79, 1],
          colors: [
            palette.top,
            palette.halo,
            palette.body,
            palette.base,
            oled ? Colors.black : palette.bottom,
          ],
        ).createShader(bounds),
    );
    void glow(double x, double y, double radius, Color tint) {
      final u = palette.mirror ? 1 - x : x;
      canvas.drawRect(
        bounds,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(size.width * u, size.height * y),
            math.min(size.width, size.height * .55) * radius,
            [
              tint,
              tint.withValues(alpha: tint.a * .88),
              tint.withValues(alpha: tint.a * .50),
              tint.withValues(alpha: tint.a * .11),
              tint.withValues(alpha: 0),
            ],
            const [0, .25, .50, .78, 1],
          ),
      );
    }

    glow(.23, .182, .54, palette.primary);
    glow(.84, .21, .55, palette.secondary);
    glow(.04, .54, .43, palette.primary.withValues(alpha: .22));
    glow(.86, .68, .50, palette.secondary.withValues(alpha: .25));
  }

  @override
  bool shouldRepaint(ReadAloudSoftLightPainter oldDelegate) =>
      oldDelegate.palette != palette || oldDelegate.oled != oled;
}
