import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _captureDirectory = String.fromEnvironment(
  'AUDIO_READ_ALOUD_CAPTURE_DIR',
);

Future<void> loadReadAloudPreviewFonts(WidgetTester tester) async {
  if (_captureDirectory.isEmpty) return;
  await tester.runAsync(() async {
    for (final (family, asset) in [
      ('Roboto', 'assets/fonts/NotoSerifSC-Regular.otf'),
      ('Home Serif', 'assets/fonts/NotoSerifSC-Regular.otf'),
      ('Home Mono', 'assets/fonts/RobotoMono-Medium.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
      (
        'packages/flutter_lucide/lucide',
        'packages/flutter_lucide/lib/fonts/lucide.ttf',
      ),
    ]) {
      await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
    }
  });
}

Future<void> captureReadAloudPreview(
  WidgetTester tester,
  String name,
  Key boundaryKey,
) async {
  expect(tester.takeException(), isNull, reason: name);
  if (_captureDirectory.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(boundaryKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$_captureDirectory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
