import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_read_aloud_art.dart';
import 'package:fqapp/pages/audio_read_aloud_background.dart';
import 'package:fqapp/pages/read_aloud_scene_asset_controls.dart';
import 'package:fqapp/pages/read_aloud_surface.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/services/read_aloud_scene_assets.dart';
import 'package:fqapp/services/read_aloud_soft_light.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:material_color_utilities/hct/hct.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final book = SystemTtsBook(
    bookId: 'background-test',
    title: '山风与纸页',
    chapters: [Chapter(itemId: 'one', title: '第一章', volumeName: '')],
    startIndex: 0,
    initialContent: ChapterContent(blocks: const [ChapterParagraph('风吹过窗边。')]),
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final brightness in Brightness.values) {
    testWidgets(
      '${brightness.name} liquid drawer matches NG tones and readable controls',
      (tester) async {
        final seed = ValueNotifier(const Color(0xff245ad1));
        addTearDown(seed.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: ReadAloudCoverTheme(
              color: seed,
              child: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      builder: (_) => const ReadAloudGlassSurface(
                        eink: false,
                        liquid: true,
                        child: SizedBox(
                          height: 180,
                          child: Center(child: Text('液态抽屉')),
                        ),
                      ),
                    ),
                    child: const Text('打开液态抽屉'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开液态抽屉'));
        await tester.pumpAndSettle();
        double contrast(Color first, Color second) {
          final a = first.computeLuminance(), b = second.computeLuminance();
          return a >= b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
        }

        Color? previous;
        final dark = brightness == Brightness.dark;
        for (final color in [
          const Color(0xff245ad1),
          const Color(0xff16832f),
          const Color(0xffcf3626),
          Colors.white,
          Colors.black,
        ]) {
          seed.value = color;
          await tester.pump();
          final theme = Theme.of(tester.element(find.text('液态抽屉')));
          final scheme = theme.colorScheme;
          final hue = Hct.fromInt(color.toARGB32()).hue;
          Color tone(double chroma, double lightness) =>
              Color(Hct.from(hue, chroma, lightness).toInt());
          expect(theme.brightness, brightness);
          expect(scheme.brightness, brightness);
          expect(scheme.surface, tone(dark ? 26 : 18, dark ? 25 : 94));
          expect(theme.cardColor, tone(dark ? 23 : 4, dark ? 16 : 99));
          expect(scheme.onSurface, tone(12, dark ? 98 : 13));
          expect(scheme.onSurfaceVariant, tone(17, dark ? 94 : 23));
          expect(scheme.primary, tone(36, dark ? 94 : 24));
          expect(scheme.primaryContainer, tone(28, dark ? 32 : 83));
          expect(
            contrast(scheme.onSurface, scheme.surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onSurfaceVariant, scheme.surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onSurface, theme.cardColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onSurfaceVariant, theme.cardColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.primary, scheme.onPrimary),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onPrimaryContainer, scheme.primaryContainer),
            greaterThanOrEqualTo(4.5),
          );
          if (previous != null && color != Colors.black) {
            expect(scheme.surface, isNot(previous));
          }
          expect(theme.extension<ThemeColors>()!.background, scheme.surface);
          expect(theme.extension<ThemeColors>()!.text, scheme.onSurface);
          previous = scheme.surface;
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '${brightness.name} e-ink keeps opaque black and white with liquid enabled',
      (tester) async {
        ThemeData? observed;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Builder(
              builder: (context) => Theme(
                data: readAloudDrawerTheme(context, eink: true, liquid: true),
                child: Builder(
                  builder: (context) {
                    observed = Theme.of(context);
                    return const Scaffold(body: Text('墨水屏抽屉'));
                  },
                ),
              ),
            ),
          ),
        );
        expect(observed!.brightness, Brightness.light);
        expect(observed!.colorScheme.surface, Colors.white);
        expect(observed!.cardColor, Colors.white);
        expect(observed!.colorScheme.onSurface, Colors.black);
        expect(observed!.colorScheme.onSurfaceVariant, Colors.black);
        expect(observed!.colorScheme.primary, Colors.black);
        expect(observed!.colorScheme.surfaceTint, Colors.transparent);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'cover-derived drawer colors stay live after modal theme capture',
    (tester) async {
      ValueNotifier<Color>? seed;
      await tester.pumpWidget(
        MaterialApp(
          home: ReadAloudCoverScope(
            child: Builder(
              builder: (context) {
                seed = ReadAloudCoverTheme.maybeOf(context)!.drawerColor!;
                return Scaffold(
                  body: TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      builder: (_) => const ReadAloudGlassSurface(
                        eink: false,
                        liquid: false,
                        child: SizedBox(
                          height: 180,
                          child: Center(child: Text('封面抽屉')),
                        ),
                      ),
                    ),
                    child: const Text('打开抽屉'),
                  ),
                );
              },
            ),
          ),
        ),
      );
      seed!.value = const Color(0xffc23529);
      await tester.tap(find.text('打开抽屉'));
      await tester.pumpAndSettle();
      Color? previous;
      double contrast(Color first, Color second) {
        final a = first.computeLuminance(), b = second.computeLuminance();
        return a >= b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
      }

      for (final color in [
        const Color(0xff245ad1),
        const Color(0xff16832f),
        Colors.white,
        Colors.black,
      ]) {
        seed!.value = color;
        await tester.pump();
        final context = tester.element(find.text('封面抽屉'));
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        expect(theme.brightness, Brightness.dark);
        expect(
          contrast(scheme.onSurface, scheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(scheme.onSurfaceVariant, theme.cardColor),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(scheme.primary, scheme.onPrimary),
          greaterThanOrEqualTo(4.5),
        );
        if (color != Colors.black) {
          expect(scheme.surface, isNot(previous));
        }
        previous = scheme.surface;
        final material = tester.widget<Material>(
          find
              .ancestor(of: find.text('封面抽屉'), matching: find.byType(Material))
              .first,
        );
        expect(material.color, scheme.surface);
        expect(theme.extension<ThemeColors>()!.background, scheme.surface);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'main backdrop publishes theme cover changes while previews stay isolated',
    (tester) async {
      const red = Color(0xffcf3626), blue = Color(0xff245ad1);
      final files = await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'read-aloud-cover-render-',
        );
        Future<String> solid(String name, Color color) async {
          final bitmap = image.Image(width: 4, height: 4);
          for (var y = 0; y < 4; y++) {
            for (var x = 0; x < 4; x++) {
              bitmap.setPixelRgba(
                x,
                y,
                (color.r * 255).round(),
                (color.g * 255).round(),
                (color.b * 255).round(),
                255,
              );
            }
          }
          final file = File('${directory.path}/$name.png');
          await file.writeAsBytes(image.encodePng(bitmap));
          return file.path;
        }

        return (directory, await solid('red', red), await solid('blue', blue));
      });
      addTearDown(() => files!.$1.delete(recursive: true));
      final seed = ValueNotifier(ReadAloudCoverTheme.fallback);
      final drawerSeed = ValueNotifier(
        ReadAloudSoftLightPalette.neutral.primary,
      );
      final artwork = ValueNotifier<String?>(files!.$2);
      final store = ReadAloudBackgroundStore();
      addTearDown(seed.dispose);
      addTearDown(drawerSeed.dispose);
      addTearDown(artwork.dispose);
      addTearDown(store.dispose);
      await store.load();
      final preview = SystemTtsBook(
        bookId: 'preview',
        title: '预览',
        coverUrl: files.$3,
        chapters: book.chapters,
        startIndex: 0,
        initialContent: book.initialContent,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReadAloudCoverTheme(
            color: seed,
            drawerColor: drawerSeed,
            child: ValueListenableBuilder<String?>(
              valueListenable: artwork,
              builder: (context, path, _) => Theme(
                data: ThemeData.light().copyWith(
                  extensions: [
                    ThemePresentation(
                      covers: ThemeCoverSpec(defaultCoverPath: path),
                    ),
                  ],
                ),
                child: MediaQuery(
                  data: const MediaQueryData(disableAnimations: true),
                  child: Scaffold(
                    body: Stack(
                      fit: StackFit.expand,
                      children: [
                        ReadAloudBackdrop(
                          book: book,
                          eink: false,
                          oled: false,
                          store: store,
                        ),
                        Positioned(
                          width: 50,
                          height: 60,
                          child: ReadAloudBackdrop(
                            book: preview,
                            eink: false,
                            oled: false,
                            store: store,
                            publishCoverColor: false,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> settleArtwork() async {
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
      }

      await settleArtwork();
      expect(seed.value, red);
      final redPalette = await tester.runAsync(
        () async => ReadAloudSoftLightPalette.decode(
          await File(files.$2).readAsBytes(),
        ),
      );
      expect(drawerSeed.value, redPalette!.primary);
      expect(drawerSeed.value, isNot(seed.value));
      artwork.value = files.$3;
      await tester.pump();
      await settleArtwork();
      expect(seed.value, blue);
      final bluePalette = await tester.runAsync(
        () async => ReadAloudSoftLightPalette.decode(
          await File(files.$3).readAsBytes(),
        ),
      );
      expect(drawerSeed.value, bluePalette!.primary);
      artwork.value = null;
      await tester.pump();
      await settleArtwork();
      expect(seed.value, ReadAloudCoverTheme.fallback);
      expect(drawerSeed.value, ReadAloudSoftLightPalette.neutral.primary);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final style in ReadAloudFireStyle.values) {
    testWidgets(
      'renders ${style.name} without animation when motion is disabled',
      (tester) async {
        final store = ReadAloudBackgroundStore();
        addTearDown(store.dispose);
        await store.update(
          store.value.copyWith(
            kind: ReadAloudBackgroundKind.motion,
            fireStyle: style,
          ),
        );
        const boundary = ValueKey('background-render');
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: RepaintBoundary(
                  key: boundary,
                  child: ReadAloudBackdrop(
                    book: book,
                    eink: false,
                    oled: true,
                    store: store,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('read-aloud-background-still')),
          findsOneWidget,
        );
        final painted = await tester.runAsync(() async {
          final render = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(boundary),
          );
          final image = await render.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          return bytes?.lengthInBytes ?? 0;
        });
        expect(painted, greaterThan(100));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'e-ink has no animated layer and settings fit narrow large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.fluid,
          fluidStyle: ReadAloudFluidStyle.water,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Theme(
              data: readAloudDrawerTheme(context, eink: true),
              child: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2.1)),
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: ReadAloudBackgroundPanel(
                        book: book,
                        eink: true,
                        oled: false,
                        store: store,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('read-aloud-background-animated')),
        findsNothing,
      );
      expect(find.text('烟雾'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'scene selectors and previews fit narrow large text and persist each choice',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = ReadAloudBackgroundStore();
      final scenes = _SceneAssetsForUiTest();
      addTearDown(store.dispose);
      addTearDown(scenes.dispose);
      await store.update(
        store.value.copyWith(kind: ReadAloudBackgroundKind.motion),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Theme(
              data: readAloudDrawerTheme(context, eink: false, liquid: true),
              child: MediaQuery(
                data: const MediaQueryData(
                  disableAnimations: true,
                  textScaler: TextScaler.linear(2.1),
                ),
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: ReadAloudBackgroundPanel(
                        book: book,
                        eink: false,
                        oled: false,
                        store: store,
                        sceneAssets: scenes,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final effect in ReadAloudMotionEffect.values.where(
        (e) => e.isScene,
      )) {
        final choice = find.byKey(ValueKey('read-aloud-effect-${effect.name}'));
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pumpAndSettle();
        expect(store.value.effect, effect);
        final fresh = ReadAloudBackgroundStore();
        await fresh.load();
        expect(fresh.value.effect, effect);
        expect(fresh.value.intensity, 100);
        fresh.dispose();
        expect(
          find.byKey(const ValueKey('read-aloud-background-animated')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('read-aloud-background-still')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'each scene shows its source before installation and fits narrow large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final effect in [
        ReadAloudMotionEffect.cats,
        ReadAloudMotionEffect.sakura,
        ReadAloudMotionEffect.rainNight,
      ]) {
        final scenes = _SceneAssetsForUiTest();
        addTearDown(scenes.dispose);
        await tester.pumpWidget(
          _sceneAssetsTestApp(
            ReadAloudSceneAssetControls(effect: effect, assets: scenes),
            largeText: true,
            eink: effect == ReadAloudMotionEffect.cats,
            dark: effect == ReadAloudMotionEffect.rainNight,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('尚未安装，当前保留内置背景。'), findsOneWidget);
        final entry = find.byKey(
          ValueKey('read-aloud-scene-install-${effect.name}'),
        );
        await tester.ensureVisible(entry);
        await tester.tap(entry);
        await tester.pumpAndSettle();
        expect(find.textContaining('18f1160b'), findsOneWidget);
        expect(find.textContaining('原作品著作权归原作者'), findsOneWidget);
        expect(find.textContaining('32 MiB'), findsOneWidget);
        expect(scenes.downloadCalls, 0);
        final download = find.byKey(
          const ValueKey('read-aloud-scene-download'),
        );
        expect(tester.widget<FilledButton>(download).onPressed, isNotNull);
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('read-aloud-scene-import')),
              )
              .onPressed,
          isNotNull,
        );
        expect(scenes.importedBytes, isNull);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets('scene download reports failure, retries and can cancel', (
    tester,
  ) async {
    final scenes = _SceneAssetsForUiTest();
    addTearDown(scenes.dispose);
    await tester.pumpWidget(
      _sceneAssetsTestApp(
        ReadAloudSceneAssetControls(
          effect: ReadAloudMotionEffect.sakura,
          assets: scenes,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _confirmSceneInstall(tester, download: true);
    expect(scenes.downloadCalls, 1);
    scenes.advance(.42);
    await tester.pump();
    expect(find.text('42%'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(
            find.byKey(const ValueKey('read-aloud-scene-progress')),
          )
          .value,
      .42,
    );
    scenes.fail(const FormatException('连接 GitHub 失败，请重试或导入本地主题包'));
    await tester.pumpAndSettle();
    expect(find.text('连接 GitHub 失败，请重试或导入本地主题包'), findsOneWidget);
    expect(find.text('尚未安装，当前保留内置背景。'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('read-aloud-scene-retry')));
    await tester.pump();
    expect(scenes.downloadCalls, 2);
    await tester.tap(find.byKey(const ValueKey('read-aloud-scene-cancel')));
    await tester.pumpAndSettle();
    expect(scenes.cancelCalls, 1);
    expect(find.text('已取消安装，原有背景已保留。'), findsOneWidget);
    expect(scenes.installed(ReadAloudMotionEffect.sakura), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('scene local ZIP installation and removal require confirmation', (
    tester,
  ) async {
    final scenes = _SceneAssetsForUiTest();
    final bytes = Uint8List.fromList([1, 2, 3]);
    addTearDown(scenes.dispose);
    await tester.pumpWidget(
      _sceneAssetsTestApp(
        ReadAloudSceneAssetControls(
          effect: ReadAloudMotionEffect.cats,
          assets: scenes,
          pickZip: () async => bytes,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _confirmSceneInstall(tester, download: false);
    expect(scenes.importedBytes, same(bytes));
    expect(scenes.downloadCalls, 0);
    expect(find.text('正在导入并校验…'), findsOneWidget);
    scenes.succeed();
    await tester.pumpAndSettle();
    expect(find.textContaining('已安装 ·'), findsOneWidget);
    final remove = find.byKey(const ValueKey('read-aloud-scene-remove'));
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(scenes.removeCalls, 0);
    expect(find.textContaining('场景选择、强度和颜色设置都会保留'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(scenes.installed(ReadAloudMotionEffect.cats), isTrue);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-scene-remove-confirm')),
    );
    await tester.pumpAndSettle();
    expect(scenes.removeCalls, 1);
    expect(scenes.installed(ReadAloudMotionEffect.cats), isFalse);
    expect(find.text('已卸载原版素材，当前使用内置背景。'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('scene storage load error has a working retry', (tester) async {
    final scenes = _SceneAssetsForUiTest()..loadFails = true;
    addTearDown(scenes.dispose);
    await tester.pumpWidget(
      _sceneAssetsTestApp(
        ReadAloudSceneAssetControls(
          effect: ReadAloudMotionEffect.rainNight,
          assets: scenes,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('无法读取本机素材，当前保留内置背景。'), findsOneWidget);
    expect(find.text('使用 NG 原版素材'), findsNothing);
    scenes.loadFails = false;
    await tester.tap(find.byKey(const ValueKey('read-aloud-scene-retry')));
    await tester.pumpAndSettle();
    expect(find.text('使用 NG 原版素材'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'changing scene while confirming does not install the wrong theme',
    (tester) async {
      final scenes = _SceneAssetsForUiTest();
      final effect = ValueNotifier(ReadAloudMotionEffect.cats);
      addTearDown(scenes.dispose);
      addTearDown(effect.dispose);
      await tester.pumpWidget(
        _sceneAssetsTestApp(
          ValueListenableBuilder<ReadAloudMotionEffect>(
            valueListenable: effect,
            builder: (context, value, _) =>
                ReadAloudSceneAssetControls(effect: value, assets: scenes),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('使用 NG 原版素材'));
      await tester.pumpAndSettle();
      effect.value = ReadAloudMotionEffect.rainNight;
      await tester.pumpAndSettle();
      final download = find.byKey(const ValueKey('read-aloud-scene-download'));
      await tester.ensureVisible(download);
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(scenes.downloadCalls, 0);
      expect(scenes.installing, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

Widget _sceneAssetsTestApp(
  Widget controls, {
  bool largeText = false,
  bool eink = false,
  bool dark = false,
}) => MaterialApp(
  theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
  home: Builder(
    builder: (context) => Theme(
      data: readAloudDrawerTheme(context, eink: eink, liquid: true),
      child: ReadAloudSurfaceStyle(
        eink: eink,
        liquid: true,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: TextScaler.linear(largeText ? 2.1 : 1),
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: controls,
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _confirmSceneInstall(
  WidgetTester tester, {
  required bool download,
}) async {
  await tester.tap(find.text('使用 NG 原版素材'));
  await tester.pumpAndSettle();
  final action = find.byKey(
    ValueKey(
      download ? 'read-aloud-scene-download' : 'read-aloud-scene-import',
    ),
  );
  await tester.ensureVisible(action);
  await tester.tap(action);
  await tester.pumpAndSettle();
}

/// Isolates widget behavior. Integrity, network and filesystem validation are
/// covered by the scene asset service tests, with no external requests here.
class _SceneAssetsForUiTest extends ReadAloudSceneAssets {
  final _ready = <ReadAloudMotionEffect>{};
  Completer<void>? _pending;
  ReadAloudMotionEffect? _effect;
  double _fraction = 0;
  bool loadFails = false;
  int downloadCalls = 0;
  int cancelCalls = 0;
  int removeCalls = 0;
  Uint8List? importedBytes;

  @override
  bool get busy => _effect != null;
  @override
  ReadAloudMotionEffect? get installing => _effect;
  @override
  double get progress => _fraction;
  @override
  bool installed(ReadAloudMotionEffect effect) => _ready.contains(effect);
  @override
  Future<void> load() async {
    if (loadFails) throw const FileSystemException('storage unavailable');
  }

  Future<void> _install(ReadAloudMotionEffect effect) async {
    _effect = effect;
    _fraction = 0;
    _pending = Completer<void>();
    notifyListeners();
    try {
      await _pending!.future;
      _ready.add(effect);
    } finally {
      _effect = null;
      _pending = null;
      notifyListeners();
    }
  }

  @override
  Future<void> download(ReadAloudMotionEffect effect) {
    downloadCalls++;
    return _install(effect);
  }

  @override
  Future<void> importZip(ReadAloudMotionEffect effect, Uint8List bytes) {
    importedBytes = bytes;
    return _install(effect);
  }

  @override
  Future<void> remove(ReadAloudMotionEffect effect) async {
    removeCalls++;
    _ready.remove(effect);
    notifyListeners();
  }

  void advance(double progress) {
    _fraction = progress;
    notifyListeners();
  }

  void succeed() => _pending!.complete();
  void fail(Object error) => _pending!.completeError(error);
  @override
  void cancel() {
    final pending = _pending;
    if (pending == null || pending.isCompleted) return;
    cancelCalls++;
    pending.completeError(const SceneAssetCancelled());
  }
}
