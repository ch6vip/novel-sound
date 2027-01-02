import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_character_art.dart';
import 'package:fqapp/pages/read_aloud_character_silhouette.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/read_aloud_preview.dart';

const _sheet = ValueKey('silhouette-sheet');
typedef _Case = ({
  CharacterSilhouetteStyle style,
  CharacterArtGender gender,
  CharacterArtRole role,
});
final _cases = <_Case>[
  for (final style in CharacterSilhouetteStyle.values.skip(1))
    for (final role in CharacterArtRole.values.skip(1))
      for (final gender in CharacterArtGender.values.skip(1))
        (style: style, gender: gender, role: role),
  (
    style: CharacterSilhouetteStyle.generic,
    gender: CharacterArtGender.unknown,
    role: CharacterArtRole.neutral,
  ),
];

CharacterSilhouetteAsset _asset(_Case item) => characterSilhouetteAsset(
  gender: item.gender,
  role: item.role,
  style: item.style,
);

bool _isAsset(ImageProvider provider) =>
    provider is AssetImage ||
    provider is ResizeImage && _isAsset(provider.imageProvider);

Future<void> _waitForImages(
  WidgetTester tester, {
  bool assetsOnly = false,
}) async {
  var pending = 0;
  final errors = <Object>[];
  final subscriptions = <(ImageStream, ImageStreamListener)>[];
  final context = tester.element(find.byKey(_sheet));
  final providers = tester
      .widgetList<Image>(find.byType(Image))
      .map((widget) => widget.image)
      .toSet();
  try {
    for (final provider in providers) {
      if (assetsOnly && !_isAsset(provider)) continue;
      pending++;
      final stream = provider.resolve(createLocalImageConfiguration(context));
      var completed = false;
      final listener = ImageStreamListener(
        (image, synchronouslyLoaded) {
          image.dispose();
          if (!completed) {
            completed = true;
            pending--;
          }
        },
        onError: (Object error, StackTrace? stack) {
          if (!completed) {
            completed = true;
            pending--;
          }
          errors.add(error);
        },
      );
      subscriptions.add((stream, listener));
      stream.addListener(listener);
    }
    for (var attempt = 0; attempt < 300 && pending > 0; attempt++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(errors, isEmpty);
    expect(
      pending,
      0,
      reason: 'Every visible source image must deliver its first frame',
    );
    await tester.pumpAndSettle();
  } finally {
    for (final (stream, listener) in subscriptions) {
      stream.removeListener(listener);
    }
  }
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 300 && !ready(); attempt++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(ready(), isTrue);
  await tester.pumpAndSettle();
}

Future<({Uint8List bytes, int width, int height})> _pixels(
  WidgetTester tester,
  Key key,
) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return (
        bytes: bytes.buffer.asUint8List(),
        width: image.width,
        height: image.height,
      );
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  test(
    'NG selects exactly 17 original assets with source dimensions and colours',
    () {
      final paths = <String>{};
      for (final item in _cases) {
        final asset = _asset(item);
        paths.add(asset.assetPath);
        expect(
          asset.assetPath,
          startsWith('assets/legado_ng/silhouettes/book_character_silhouette_'),
        );
        final neutral = item.role == CharacterArtRole.neutral;
        expect(
          asset.background,
          neutral
              ? const Color(0xffe3e8f1)
              : item.gender == CharacterArtGender.female
              ? const Color(0xfff7dde0)
              : const Color(0xffd6e6fa),
        );
        expect(
          asset.sourceSize,
          item.gender == CharacterArtGender.female
              ? const Size(994, 1582)
              : const Size(1051, 1497),
        );
        expect(asset.decodeWidth(const Size(46, 46), 1), 64);
        expect(
          asset.decodeWidth(const Size(320, 740), 4),
          asset.sourceSize.width.toInt(),
        );
      }
      expect(paths, hasLength(17));
      for (final style in CharacterSilhouetteStyle.values) {
        expect(
          characterSilhouetteAsset(
            gender: CharacterArtGender.unknown,
            role: CharacterArtRole.lead,
            style: style,
          ).name,
          'neutral',
        );
        expect(
          characterSilhouetteAsset(
            gender: CharacterArtGender.female,
            role: CharacterArtRole.neutral,
            style: style,
          ).name,
          'neutral',
        );
        expect(
          characterSilhouetteAsset(
            gender: CharacterArtGender.female,
            role: CharacterArtRole.support,
            style: style,
            hasPortrait: true,
          ).name,
          'generic_female_support',
        );
      }
      expect(
        characterSilhouetteAsset(
          gender: CharacterArtGender.male,
          role: CharacterArtRole.lead,
          style: CharacterSilhouetteStyle.auto,
        ).name,
        'generic_male_lead',
      );
    },
  );

  testWidgets(
    'all 17 bundled artworks render distinct pixels in colour and e-ink',
    (tester) async {
      tester.view.physicalSize = const Size(640, 1350);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await loadReadAloudPreviewFonts(tester);
      for (final eink in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RepaintBoundary(
                key: _sheet,
                child: ColoredBox(
                  color: Colors.white,
                  child: Wrap(
                    children: [
                      for (final item in _cases)
                        SizedBox(
                          width: 160,
                          height: 270,
                          child: Column(
                            children: [
                              RepaintBoundary(
                                key: ValueKey(_asset(item).name),
                                child: SizedBox(
                                  width: 160,
                                  height: 240,
                                  child: CharacterSilhouetteImage(
                                    gender: item.gender,
                                    role: item.role,
                                    style: item.style,
                                    eink: eink,
                                  ),
                                ),
                              ),
                              SizedBox(
                                height: 30,
                                child: FittedBox(
                                  child: Text(
                                    item.role == CharacterArtRole.neutral
                                        ? '中性'
                                        : '${item.style.label} · ${item.gender.label}${item.role.label}',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await _waitForImages(tester);
        final hashes = <Digest>{};
        for (final item in _cases) {
          final asset = _asset(item);
          final pixels = await _pixels(tester, ValueKey(asset.name));
          hashes.add(sha256.convert(pixels.bytes));
          var red = 0, blue = 0, min = 255, max = 0;
          var opaque = true;
          for (var i = 0; i < pixels.bytes.length; i += 4) {
            final r = pixels.bytes[i],
                g = pixels.bytes[i + 1],
                b = pixels.bytes[i + 2];
            red += r;
            blue += b;
            if (r < min) min = r;
            if (r > max) max = r;
            if (pixels.bytes[i + 3] != 255) opaque = false;
            if (eink && ((r - g).abs() > 1 || (r - b).abs() > 1)) {
              fail('Colour pixel in e-ink artwork ${asset.name}');
            }
          }
          expect(opaque, isTrue, reason: asset.name);
          expect(
            max - min,
            greaterThan(15),
            reason: 'The decoded artwork must be visible',
          );
          if (!eink && item.gender != CharacterArtGender.unknown) {
            final count = pixels.bytes.length ~/ 4;
            if (item.gender == CharacterArtGender.female) {
              expect((red - blue) / count, greaterThan(12), reason: asset.name);
            } else {
              expect((blue - red) / count, greaterThan(20), reason: asset.name);
            }
          }
          final image = tester.widget<Image>(
            find.byKey(ValueKey('read-aloud-silhouette-${asset.name}')),
          );
          expect(image.fit, BoxFit.cover);
          expect(image.alignment, Alignment.topCenter);
          expect(image.image, isA<ResizeImage>());
          expect(
            (image.image as ResizeImage).width,
            asset.decodeWidth(const Size(160, 240), 1),
          );
        }
        expect(hashes, hasLength(17));
        await captureReadAloudPreview(
          tester,
          eink ? 'silhouettes-eink' : 'silhouettes',
          _sheet,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a missing local portrait falls back to one grayscale source image',
    (tester) async {
      const fallback = ValueKey('missing-portrait-fallback');
      const original = ValueKey('original-generic');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RepaintBoundary(
              key: _sheet,
              child: Row(
                children: [
                  RepaintBoundary(
                    key: fallback,
                    child: const SizedBox(
                      width: 120,
                      height: 180,
                      child: ReadAloudCharacterPortrait(
                        art: ReadAloudCharacterArt(
                          gender: CharacterArtGender.female,
                          role: CharacterArtRole.lead,
                          portraitPath: 'missing-character-portrait.png',
                        ),
                        style: CharacterSilhouetteStyle.fantasy,
                        eink: true,
                        fill: true,
                      ),
                    ),
                  ),
                  RepaintBoundary(
                    key: original,
                    child: const SizedBox(
                      width: 120,
                      height: 180,
                      child: CharacterSilhouetteImage(
                        gender: CharacterArtGender.female,
                        role: CharacterArtRole.lead,
                        style: CharacterSilhouetteStyle.generic,
                        eink: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await _waitFor(
        tester,
        () => find.byType(CharacterSilhouetteImage).evaluate().length == 2,
      );
      await _waitForImages(tester, assetsOnly: true);
      expect(
        sha256.convert((await _pixels(tester, fallback)).bytes),
        sha256.convert((await _pixels(tester, original)).bytes),
      );
      expect(
        find.byKey(const ValueKey('read-aloud-silhouette-generic_female_lead')),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'the real avatar crop previews e-ink and preserves the original colours',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('silhouette-crop-'),
      ))!;
      final store = ReadAloudCharacterArtStore(
        'silhouette-crop',
        directory: () async => directory,
      );
      await tester.runAsync(store.load);
      final draft = store.draft();
      try {
        await tester.runAsync(() async {
          final source = await rootBundle.load(
            'assets/legado_ng/silhouettes/book_character_silhouette_ancient_male_lead.webp',
          );
          draft.set(
            '角色',
            const ReadAloudCharacterArt(
              gender: CharacterArtGender.male,
              role: CharacterArtRole.lead,
            ),
          );
          await draft.setImage(
            '角色',
            source.buffer.asUint8List(
              source.offsetInBytes,
              source.lengthInBytes,
            ),
            avatar: false,
          );
        });
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await loadReadAloudPreviewFonts(tester);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) =>
                RepaintBoundary(key: _sheet, child: child!),
            theme: ThemeData(
              colorScheme: const ColorScheme.light(
                primary: Colors.black,
                onPrimary: Colors.white,
                secondary: Colors.black,
                onSecondary: Colors.white,
                surface: Colors.white,
                onSurface: Colors.black,
              ),
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: ReadAloudCharacterArtEditor(
                  draft: draft,
                  name: '角色',
                  description: '',
                  eink: true,
                  isCurrent: () => true,
                ),
              ),
            ),
          ),
        );
        await _waitForImages(tester);
        final crop = find.byKey(const ValueKey('read-aloud-role-crop-角色'));
        await tester.ensureVisible(crop);
        await tester.tap(crop);
        final preview = find.byKey(
          const ValueKey('read-aloud-avatar-crop-preview'),
        );
        await _waitFor(tester, () => preview.evaluate().isNotEmpty);
        // Inspect the real custom painter in its local image layer.
        final render = tester.renderObject<RenderCustomPaint>(preview);
        final recorder = ui.PictureRecorder();
        render.painter!.paint(Canvas(recorder), render.size);
        final picture = recorder.endRecording();
        final bytes = (await tester.runAsync(() async {
          final image = await picture.toImage(
            render.size.width.ceil(),
            render.size.height.ceil(),
          );
          try {
            return (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!.buffer.asUint8List();
          } finally {
            image.dispose();
          }
        }))!;
        picture.dispose();
        for (var i = 0; i < bytes.length; i += 4) {
          if ((bytes[i] - bytes[i + 1]).abs() > 1 ||
              (bytes[i] - bytes[i + 2]).abs() > 1) {
            fail('Colour pixel in the live e-ink avatar crop preview');
          }
        }
        await captureReadAloudPreview(
          tester,
          'character-avatar-crop-eink',
          _sheet,
        );
        await tester.tap(
          find.byKey(const ValueKey('read-aloud-avatar-crop-save')),
        );
        await _waitFor(tester, () => draft['角色'].avatarPath != null);
        await _waitForImages(tester);
        final saved = (await tester.runAsync(
          () async =>
              img.decodePng(await File(draft['角色'].avatarPath!).readAsBytes())!,
        ))!;
        expect((saved.width, saved.height), (512, 512));
        var colourful = false;
        for (final pixel in saved) {
          if ((pixel.r - pixel.b).abs() > 20) {
            colourful = true;
            break;
          }
        }
        expect(colourful, isTrue);
        expect(store['角色'].avatarPath, isNull);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.pump();
        await tester.runAsync(draft.discard);
        draft.dispose();
        store.dispose();
        await tester.runAsync(() => directory.delete(recursive: true));
      }
    },
  );
}
