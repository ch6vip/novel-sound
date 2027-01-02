import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_soft_light.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_color_utilities/hct/hct.dart';

Uint8List _pixels(List<(int, int, int, int)> colors) => Uint8List.fromList([
  for (final (r, g, b, a) in colors) ...[r, g, b, a],
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'empty, transparent, grayscale and sparse accents keep the NG neutral palette',
    () {
      for (final rgba in [
        Uint8List(0),
        _pixels(List.filled(1536, (255, 0, 0, 179))),
        _pixels(List.filled(1536, (230, 230, 230, 255))),
        _pixels([
          ...List.filled(1500, (240, 240, 240, 255)),
          ...List.filled(36, (230, 40, 20, 255)),
        ]),
      ]) {
        expect(
          ReadAloudSoftLightPalette.fromRgba(rgba),
          ReadAloudSoftLightPalette.neutral,
        );
      }
    },
  );

  test(
    'warm cover colors mirror the light placement while blue covers retain it',
    () {
      final warm = ReadAloudSoftLightPalette.fromRgba(
        _pixels(List.filled(1536, (230, 50, 20, 255))),
      );
      final cool = ReadAloudSoftLightPalette.fromRgba(
        _pixels(List.filled(1536, (30, 80, 220, 255))),
      );
      expect(warm.mirror, isTrue);
      expect(cool.mirror, isFalse);
      for (final palette in [warm, cool]) {
        expect(Hct.fromInt(palette.primary.toARGB32()).tone, closeTo(77, 1));
        expect(
          palette.body.computeLuminance(),
          greaterThan(palette.bottom.computeLuminance()),
        );
        expect(
          palette.halo.computeLuminance(),
          greaterThan(palette.body.computeLuminance()),
        );
      }
      expect(warm.primary, isNot(cool.primary));
    },
  );

  test('a significant second cover hue changes the secondary glow', () {
    final plain = ReadAloudSoftLightPalette.fromRgba(
      _pixels(List.filled(1536, (30, 80, 220, 255))),
    );
    final paired = ReadAloudSoftLightPalette.fromRgba(
      _pixels([
        ...List.filled(1152, (30, 80, 220, 255)),
        ...List.filled(384, (220, 40, 80, 255)),
      ]),
    );
    expect(paired.primary, plain.primary);
    expect(paired.secondary, isNot(plain.secondary));
  });

  testWidgets(
    'encoded cover sampling uses its real colors and releases invalid images',
    (tester) async {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawColor(const Color(0xffe63214), BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(8, 8);
        picture.dispose();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final palette = await ReadAloudSoftLightPalette.decode(
          bytes!.buffer.asUint8List(),
        );
        expect(palette.mirror, isTrue);
        expect(
          palette.primary,
          isNot(ReadAloudSoftLightPalette.neutral.primary),
        );
        expect(
          await ReadAloudSoftLightPalette.decode(Uint8List.fromList([1, 2, 3])),
          ReadAloudSoftLightPalette.neutral,
        );
      });
    },
  );

  testWidgets(
    'the original glow positions reflect horizontally and OLED retains a black bottom',
    (tester) async {
      await tester.runAsync(() async {
        Future<ByteData> render(bool mirror, {bool oled = false}) async {
          final palette = ReadAloudSoftLightPalette(
            primary: Colors.red,
            secondary: Colors.transparent,
            top: Colors.black,
            halo: Colors.black,
            body: Colors.black,
            base: Colors.black,
            bottom: Colors.blue,
            mirror: mirror,
          );
          final recorder = ui.PictureRecorder();
          ReadAloudSoftLightPainter(
            palette,
            oled: oled,
          ).paint(Canvas(recorder), const Size(400, 600));
          final picture = recorder.endRecording();
          final image = await picture.toImage(400, 600);
          picture.dispose();
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          image.dispose();
          return data!;
        }

        int red(ByteData data, int x, int y) =>
            data.getUint8((y * 400 + x) * 4);
        final ordinary = await render(false);
        final reflected = await render(true);
        expect(red(ordinary, 92, 109), greaterThan(red(ordinary, 308, 109)));
        expect(red(reflected, 308, 109), greaterThan(red(reflected, 92, 109)));
        expect(red(ordinary, 92, 109), closeTo(red(reflected, 307, 109), 2));
        final oled = await render(false, oled: true);
        final bottom = (599 * 400 + 200) * 4;
        expect(oled.getUint8(bottom), lessThanOrEqualTo(1));
        expect(oled.getUint8(bottom + 1), lessThanOrEqualTo(1));
        expect(oled.getUint8(bottom + 2), lessThanOrEqualTo(1));
        expect(ordinary.getUint8(bottom + 2), greaterThan(240));
      });
    },
  );
}
