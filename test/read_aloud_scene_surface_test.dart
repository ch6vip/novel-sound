import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_art.dart';
import 'package:fqapp/pages/read_aloud_cats_scene.dart';
import 'package:fqapp/pages/read_aloud_original_scene.dart';
import 'package:fqapp/pages/read_aloud_scene_surface.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/services/read_aloud_scene_assets.dart';
import 'package:fqapp/widgets/wenku/src/performance_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _renderKey = ValueKey('scene-render');
const _animatedKey = ValueKey('read-aloud-background-animated');
const _stillKey = ValueKey('read-aloud-background-still');

ReadAloudScenePainter _painter(WidgetTester tester, {bool animated = true}) =>
    tester
            .widget<CustomPaint>(
              find.byKey(animated ? _animatedKey : _stillKey),
            )
            .painter!
        as ReadAloudScenePainter;

Future<List<int>> _pixels(WidgetTester tester, {String? artifact}) async {
  final result = await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_renderKey),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (artifact != null) {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'build/test_artifacts/read_aloud_scenes/$artifact.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(png!.buffer.asUint8List());
      }
      return pixels!.buffer.asUint8List().toList();
    } finally {
      image.dispose();
    }
  });
  return result!;
}

Widget _scene(ReadAloudBackgroundSettings settings, {bool animated = true}) =>
    MaterialApp(
      home: Scaffold(
        body: RepaintBoundary(
          key: _renderKey,
          child: ReadAloudSceneSurface(
            key: const ValueKey('scene'),
            settings: settings,
            color: const Color(0xff73976b),
            animated: animated,
          ),
        ),
      ),
    );

Uint8List _catsFixture() {
  final bytes = BytesBuilder(copy: false)..add('CATV0001'.codeUnits);
  void short(int value) => bytes.add(
    (ByteData(2)..setUint16(0, value, Endian.little)).buffer.asUint8List(),
  );
  void integer(int value) => bytes.add(
    (ByteData(4)..setInt32(0, value, Endian.little)).buffer.asUint8List(),
  );
  void number(double value) => bytes.add(
    (ByteData(4)..setFloat32(0, value, Endian.little)).buffer.asUint8List(),
  );
  for (final value in [720, 1280, 30, 300, 7, 7]) {
    short(value);
  }
  const kinds = [0, 0, 1, 1, 0, 1, 1], bones = [0, 0, 3, 3, 0, 3, 8];
  const vertices = [4, 4, 328, 351, 4, 167, 666],
      indices = [6, 6, 1575, 1722, 6, 852, 3210];
  for (var layer = 0; layer < 7; layer++) {
    bytes.add([kinds[layer], layer, bones[layer], 0]);
    for (final value in [100.0, 200.0, 2.0, 3.0]) {
      number(value);
    }
    integer(vertices[layer]);
    integer(indices[layer]);
    integer(300 * bones[layer] * 16);
    for (var vertex = 0; vertex < vertices[layer]; vertex++) {
      for (final value in [1.0, 2.0, 0.0, 0.0, 0.0]) {
        number(value);
      }
      if (kinds[layer] == 1) {
        bytes.add([0, 0, 0, 0]);
        for (final value in [1.0, 0.0, 0.0, 0.0]) {
          number(value);
        }
      }
    }
    for (var index = 0; index < indices[layer]; index++) {
      short(index % vertices[layer]);
    }
    for (var frame = 0; frame < 300; frame++) {
      for (var bone = 0; bone < bones[layer]; bone++) {
        for (var component = 0; component < 16; component++) {
          number(
            component == 12
                ? frame / 30
                : [0, 5, 10, 15].contains(component)
                ? 1
                : 0,
          );
        }
      }
    }
  }
  return bytes.takeBytes();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'CATV decoder preserves all seven layers, baked frames and GL coordinates',
    () {
      final scene = ReadAloudCatsScene.decode(_catsFixture());
      expect(scene.layers.map((layer) => layer.vertexCount), [
        4,
        4,
        328,
        351,
        4,
        167,
        666,
      ]);
      expect(scene.layers.map((layer) => layer.boneCount), [
        0,
        0,
        3,
        3,
        0,
        3,
        8,
      ]);
      expect(scene.layers[0].positionsAt(0, 0).take(2), [102, 1074]);
      expect(scene.layers[2].positionsAt(1, 0).take(2), [104, 1074]);
      expect(
        scene.layers[2].positionsAt(0, 1),
        orderedEquals(scene.layers[2].positionsAt(10, 1)),
      );
      expect(
        scene.layers[2].positionsAt(0, 1),
        isNot(orderedEquals(scene.layers[2].positionsAt(2, 1))),
      );
    },
  );

  test('CATV canopy and foreground sway across the bone loop', () {
    final scene = ReadAloudCatsScene.decode(_catsFixture());
    for (final index in [1, 6]) {
      final layer = scene.layers[index];
      // Subtract the fixture's bone translation to isolate the wind.
      double sway(double t) =>
          layer.positionsAt(t, 1).first - layer.positionsAt(t, 0).first;
      expect(sway(9.999), closeTo(sway(10), .01));
      expect(sway(10), isNot(closeTo(sway(11), .01)));
    }
  });

  test(
    'CATV decoder rejects truncation, wrong protocol, NaN and invalid indices',
    () {
      final valid = _catsFixture();
      expect(
        () => ReadAloudCatsScene.decode(
          Uint8List.sublistView(valid, 0, valid.length - 1),
        ),
        throwsFormatException,
      );
      final magic = Uint8List.fromList(valid)..[0] = 0;
      expect(() => ReadAloudCatsScene.decode(magic), throwsFormatException);
      final nan = Uint8List.fromList(valid);
      ByteData.sublistView(nan).setFloat32(52, double.nan, Endian.little);
      expect(() => ReadAloudCatsScene.decode(nan), throwsFormatException);
      final index = Uint8List.fromList(valid);
      ByteData.sublistView(index).setUint16(132, 999, Endian.little);
      expect(() => ReadAloudCatsScene.decode(index), throwsFormatException);
      expect(
        () => ReadAloudCatsScene.decode(Uint8List.fromList([...valid, 0])),
        throwsFormatException,
      );
    },
  );

  test(
    'cat blinks are brief, offsettable and continuous at loop boundaries',
    () {
      expect(ReadAloudSceneMotion.catBlink(1.6), closeTo(.06, 1e-10));
      expect(ReadAloudSceneMotion.catBlink(6.8), closeTo(.06, 1e-10));
      expect(ReadAloudSceneMotion.catBlink(1.3), 1);
      expect(ReadAloudSceneMotion.catBlink(1.9), 1);
      expect(ReadAloudSceneMotion.catBlink(5), 1);
      expect(ReadAloudSceneMotion.catBlink(0), 1);
      expect(ReadAloudSceneMotion.catBlink(10), 1);
      for (var i = 0; i < 1000; i++) {
        final blink = ReadAloudSceneMotion.catBlink(i / 100);
        expect(blink, inInclusiveRange(.05, 1));
      }
    },
  );

  test('rain keeps all four NG layers and its twenty second cycle', () {
    expect(ReadAloudSceneMotion.rainCounts, [504, 384, 252, 132]);
    expect(ReadAloudSceneMotion.rainCounts.reduce((a, b) => a + b), 1272);
    for (var layer = 0; layer < 4; layer++) {
      for (var i = 0; i < ReadAloudSceneMotion.rainCounts[layer]; i++) {
        final point = ReadAloudSceneMotion.rain(i, layer, 3.25);
        expect(point.dx.isFinite && point.dy.isFinite, isTrue);
        expect(point.dx, inInclusiveRange(-40, 772));
        expect(point.dy, inInclusiveRange(-76, 1726));
        final next = ReadAloudSceneMotion.rain(i, layer, 23.25);
        expect(next.dx, closeTo(point.dx, 1e-9));
        expect(next.dy, closeTo(point.dy, 1e-9));
      }
    }
  });

  test('sakura particles preserve deterministic positions and depth', () {
    for (var i = 0; i < 360; i++) {
      final point = ReadAloudSceneMotion.petal(i, 17.25, 1);
      expect(point, ReadAloudSceneMotion.petal(i, 17.25, 1));
      expect(point.x.isFinite && point.y.isFinite, isTrue);
      expect(point.x, inInclusiveRange(-260, 1110));
      expect(point.y, inInclusiveRange(-190, 1976));
      expect(point.size, inInclusiveRange(7, 29));
      expect(point.flutter, inInclusiveRange(.5, .84));
      expect(point.alpha, inInclusiveRange(.38, .92));
      expect(point.rotation.isFinite, isTrue);
    }
    expect(
      ReadAloudSceneMotion.petal(5, 17.25, .2),
      isNot(ReadAloudSceneMotion.petal(5, 17.25, 1)),
    );
  });

  for (final effect in ReadAloudMotionEffect.values.where((e) => e.isScene)) {
    testWidgets('${effect.name} paints scenery and animates live particles', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: effect,
        colorMode: ReadAloudColorMode.original,
      );
      await tester.pumpWidget(_scene(settings));
      final first = await _pixels(tester);
      await tester.pump(const Duration(seconds: 1));
      final second = await _pixels(tester, artifact: effect.name);
      expect(_painter(tester).seconds, closeTo(1, .001));
      expect(second, isNot(orderedEquals(first)));
      expect(second.length, 360 * 800 * 4);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${effect.name} pauses pixels and resumes the same timeline', (
      tester,
    ) async {
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: effect,
      );
      await tester.pumpWidget(_scene(settings));
      await tester.pump(const Duration(milliseconds: 1200));
      final before = _painter(tester).seconds;
      await tester.pumpWidget(_scene(settings, animated: false));
      final paused = await _pixels(tester);
      await tester.pump(const Duration(seconds: 30));
      expect(_painter(tester, animated: false).seconds, before);
      expect(await _pixels(tester), orderedEquals(paused));
      await tester.pumpWidget(_scene(settings));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_painter(tester).seconds, closeTo(before + .1, .001));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${effect.name} zero intensity retains static scenery', (
      tester,
    ) async {
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: effect,
        intensity: 0,
      );
      await tester.pumpWidget(_scene(settings));
      expect(find.byKey(_animatedKey), findsNothing);
      expect(find.byKey(_stillKey), findsOneWidget);
      final first = await _pixels(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(_painter(tester, animated: false).seconds, 0);
      expect(await _pixels(tester), orderedEquals(first));
      expect(first.toSet().length, greaterThan(30));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'scene switches dispose the previous ticker and restore cleanly',
    (tester) async {
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReadAloudBackdrop(eink: false, oled: false, store: store),
          ),
        ),
      );
      for (final effect in [
        ReadAloudMotionEffect.cats,
        ReadAloudMotionEffect.sakura,
        ReadAloudMotionEffect.rainNight,
        ReadAloudMotionEffect.cats,
      ]) {
        await store.update(
          store.value.copyWith(
            kind: ReadAloudBackgroundKind.motion,
            effect: effect,
          ),
        );
        await tester.pump();
        expect(find.byType(ReadAloudSceneSurface), findsOneWidget);
        expect(
          find.byKey(ValueKey('read-aloud-scene-${effect.name}')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(_painter(tester).seconds, greaterThan(0));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a scene mounted while the app is inactive starts frozen', (
    tester,
  ) async {
    final store = ReadAloudBackgroundStore();
    addTearDown(store.dispose);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await store.update(
      store.value.copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.cats,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReadAloudBackdrop(eink: false, oled: false, store: store),
        ),
      ),
    );
    expect(find.byKey(_animatedKey), findsNothing);
    expect(find.byKey(_stillKey), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(_painter(tester, animated: false).seconds, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_painter(tester).seconds, closeTo(.1, .001));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'paused lifecycle stops the scene clock without a rendered frame',
    (tester) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final settings = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.rainNight,
      );
      await tester.pumpWidget(_scene(settings));
      await tester.pump(const Duration(milliseconds: 450));
      final before = _painter(tester).seconds;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 30));
      expect(_painter(tester).seconds, before);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(_painter(tester).seconds, closeTo(before + .1, .001));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final effect in ReadAloudMotionEffect.values.where((e) => e.isScene)) {
    testWidgets('${effect.name} title scrim provides readable white text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: effect,
          colorMode: ReadAloudColorMode.original,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RepaintBoundary(
              key: _renderKey,
              child: ReadAloudBackdrop(
                eink: false,
                oled: false,
                store: store,
                animationAllowed: false,
              ),
            ),
          ),
        ),
      );
      final pixels = await _pixels(tester);
      for (var y = 280; y < 320; y += 8) {
        for (var x = 72; x < 288; x += 12) {
          final index = (y * 360 + x) * 4;
          final background = Color.fromARGB(
            255,
            pixels[index],
            pixels[index + 1],
            pixels[index + 2],
          );
          expect(
            1.05 / (background.computeLuminance() + .05),
            greaterThanOrEqualTo(4.5),
            reason: '$effect at ($x, $y)',
          );
        }
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final gate in [
    'playback',
    'reduceMotion',
    'accessibility',
    'highContrast',
    'performance',
    'tickerMode',
    'background',
    'eink',
  ]) {
    testWidgets('$gate freezes the player scene and preserves its preference', (
      tester,
    ) async {
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.rainNight,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              disableAnimations: gate == 'reduceMotion',
              accessibleNavigation: gate == 'accessibility',
              highContrast: gate == 'highContrast',
            ),
            child: PerformanceScope(
              preferences: PerformancePreferences(
                enabled: gate == 'performance',
              ),
              child: TickerMode(
                enabled: gate != 'tickerMode',
                child: Scaffold(
                  body: ReadAloudBackdrop(
                    eink: gate == 'eink',
                    oled: false,
                    store: store,
                    animationAllowed: gate != 'playback',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      if (gate == 'background') {
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
      }
      expect(find.byKey(_animatedKey), findsNothing);
      if (gate == 'eink') {
        expect(find.byType(ReadAloudSceneSurface), findsNothing);
      } else {
        expect(find.byKey(_stillKey), findsOneWidget);
        final seconds = _painter(tester, animated: false).seconds;
        await tester.pump(const Duration(seconds: 5));
        expect(_painter(tester, animated: false).seconds, seconds);
      }
      expect(store.value.effect, ReadAloudMotionEffect.rainNight);
      expect(store.value.intensity, 100);
      expect(tester.takeException(), isNull);
      if (gate == 'background') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  const originalDirectory = String.fromEnvironment('NG_SCENE_DIR');
  if (originalDirectory.isEmpty) return;
  // Initialise the singleton in real async time, before any fallback scene
  // starts looking up the application directory inside a fake test clock.
  setUpAll(() async {
    final temp = await Directory.systemTemp.createTemp('ng-original-scenes-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      ReadAloudOriginalSceneTextures.trimCache(memoryPressure: true);
      await temp.delete(recursive: true);
    });
    await ReadAloudSceneAssets.instance.load();
  });
  testWidgets(
    'installed NG originals decode, animate, pause and reload by revision',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final assets = ReadAloudSceneAssets.instance;
      Future<void> ready() async {
        final finder = find.byKey(
          const ValueKey('read-aloud-original-scene-ready'),
        );
        for (var i = 0; i < 500 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(finder, findsOneWidget);
      }

      for (final effect in ReadAloudMotionEffect.values.where(
        (effect) => effect.isScene,
      )) {
        await tester.runAsync(
          () =>
              assets.installFromDirectory(effect, Directory(originalDirectory)),
        );
        final settings = const ReadAloudBackgroundSettings().copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: effect,
          colorMode: ReadAloudColorMode.original,
        );
        await tester.pumpWidget(_scene(settings));
        await ready();
        final painter =
            tester.widget<CustomPaint>(find.byKey(_animatedKey)).painter!
                as ReadAloudOriginalScenePainter;
        expect(painter.textures.effect, effect);
        expect(
          painter.textures.images.length,
          effect == ReadAloudMotionEffect.cats
              ? 7
              : effect == ReadAloudMotionEffect.sakura
              ? 3
              : 1,
        );
        expect(
          effect == ReadAloudMotionEffect.cats
              ? painter.textures.lightProgram
              : painter.textures.program,
          isNotNull,
        );
        final first = await _pixels(tester);
        await tester.pump(const Duration(seconds: 2));
        final animated = await _pixels(
          tester,
          artifact: 'original-${effect.name}',
        );
        expect(animated, isNot(orderedEquals(first)));
        await tester.pumpWidget(_scene(settings, animated: false));
        final paused = await _pixels(tester);
        await tester.pump(const Duration(seconds: 30));
        expect(await _pixels(tester), orderedEquals(paused));
        await tester.pumpWidget(_scene(settings));
        await tester.pump(const Duration(milliseconds: 100));
        final resumed =
            tester.widget<CustomPaint>(find.byKey(_animatedKey)).painter!
                as ReadAloudOriginalScenePainter;
        expect(resumed.seconds, closeTo(2.1, .001));
        final oldRevision = assets.revision(effect);
        await tester.runAsync(
          () =>
              assets.installFromDirectory(effect, Directory(originalDirectory)),
        );
        expect(assets.revision(effect), oldRevision);
        await tester.runAsync(() => assets.remove(effect));
        await tester.pump();
        expect(_painter(tester), isA<ReadAloudScenePainter>());
        await tester.runAsync(
          () =>
              assets.installFromDirectory(effect, Directory(originalDirectory)),
        );
        await ready();
        final reloaded =
            tester.widget<CustomPaint>(find.byKey(_animatedKey)).painter!
                as ReadAloudOriginalScenePainter;
        expect(identical(reloaded.textures, resumed.textures), isFalse);
        expect(assets.revision(effect), greaterThan(oldRevision));
        await tester.pumpWidget(
          _scene(settings.copyWith(intensity: 0), animated: false),
        );
        final originalPixels = await _pixels(tester);
        expect(find.byType(ColorFiltered), findsNothing);
        await tester.pumpWidget(
          _scene(
            settings.copyWith(
              intensity: 0,
              colorMode: ReadAloudColorMode.custom,
            ),
            animated: false,
          ),
        );
        expect(find.byType(ColorFiltered), findsOneWidget);
        expect(await _pixels(tester), isNot(orderedEquals(originalPixels)));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() => assets.remove(effect));
      }
    },
  );
}
