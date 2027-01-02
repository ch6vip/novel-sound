import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_read_aloud_background.dart';
import 'package:fqapp/pages/read_aloud_color_picker.dart';
import 'package:fqapp/pages/read_aloud_surface.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/services/read_aloud_color_picker.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'support/read_aloud_preview.dart';

class _RejectingPreferences extends InMemorySharedPreferencesStore {
  _RejectingPreferences() : super.empty();
  bool reject = true;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      reject ? false : super.setValue(valueType, key, value);
}

class _ExternalViewController extends PlatformViewController {
  @override
  int get viewId => 777;
  @override
  Future<void> dispatchPointerEvent(PointerEvent event) async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<void> clearFocus() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('120-color palette matches the upstream grayscale and HSV rows', () {
    final colors = ReadAloudColorPickerState.gridColors;
    expect(colors, hasLength(120));
    expect(colors.first, 0xffffffff);
    expect(colors[11], 0xff000000);
    expect(
      colors[12],
      const HSVColor.fromAHSV(1, 190, 1, .28).toColor().toARGB32(),
    );
    expect(colors[71], 0xff00ff00);
    expect(
      colors.last,
      const HSVColor.fromAHSV(1, 120, .2, 1).toColor().toARGB32(),
    );
    expect(colors.every((color) => color >> 24 == 255), isTrue);
  });

  test('hex supports RGB and ARGB while the listening host forces opaque', () {
    final state = ReadAloudColorPickerState(0x12345678);
    addTearDown(state.dispose);
    expect(state.color, 0xff345678);
    state.editHex('#102030');
    expect(state.color, 0xff102030);
    state.editHex(' #22112233 ');
    expect(state.color, 0xff112233);
    expect(state.hexInput, '#FF112233');
    for (final draft in ['#', '#F', '#12345', '#GG1122', '#123456789']) {
      state.editHex(draft);
      expect(state.color, 0xff112233);
      expect(state.isInputValid, isFalse);
    }
    state.setColor(state.color);
    expect(state.isInputValid, isTrue);
  });

  test('RGB drafts cannot update a channel until every channel is valid', () {
    final state = ReadAloudColorPickerState(0xff112233);
    addTearDown(state.dispose);
    state.setMode(ReadAloudColorPickerMode.rgb);
    state.editRgb(0, '');
    state.editRgb(1, '88');
    expect(state.color, 0xff112233);
    expect(state.rgbErrors, [true, false, false]);
    state.editRgb(0, '999');
    expect(state.color, 0xff112233);
    state.editRgb(0, '255');
    expect(state.color, 0xffff5833);
    expect(state.hexInput, '#FFFF5833');
    state.editRgb(2, '');
    expect(state.setMode(ReadAloudColorPickerMode.grid), isTrue);
    expect(state.rgbInputs, ['255', '88', '51']);
    expect(state.isInputValid, isTrue);
  });

  test('gray preserves hue and black preserves both editing coordinates', () {
    final state = ReadAloudColorPickerState(0xffff0000);
    addTearDown(state.dispose);
    state.setHue(220);
    state.setSaturationValue(.8, .6);
    state.setSaturationValue(.8, 0);
    expect(state.color, 0xff000000);
    state.setColor(0xff000000);
    expect(state.hue, 220);
    expect(state.saturation, .8);
    state.setSaturationValue(.8, .6);
    state.setColor(0xff888888);
    expect(state.hue, closeTo(220, .5));
    state.setHue(double.nan);
    state.setSaturationValue(double.infinity, -1);
    expect(state.hue, 0);
    expect(state.saturation, 0);
    expect(state.value, 0);
  });

  test(
    'favorites retain insertion order, detect duplicates, and stop at seven',
    () async {
      final store = ReadAloudSavedColorsStore();
      final colors = [for (var i = 0; i < 7; i++) 0xff112200 + i];
      final results = await Future.wait(colors.map(store.add));
      expect(results, everyElement(ReadAloudSavedColorResult.added));
      expect(store.colors, colors);
      expect(
        await store.add(colors.first),
        ReadAloudSavedColorResult.alreadySaved,
      );
      expect(await store.add(0xffabcdef), ReadAloudSavedColorResult.full);
      final restarted = ReadAloudSavedColorsStore();
      await restarted.load();
      expect(restarted.colors, colors);
      await restarted.remove(colors[3]);
      expect(await restarted.add(0xffabcdef), ReadAloudSavedColorResult.added);
      final reopened = ReadAloudSavedColorsStore();
      await reopened.load();
      expect(reopened.colors, [
        ...colors.where((v) => v != colors[3]),
        0xffabcdef,
      ]);
    },
  );

  test(
    'favorite loading normalizes, deduplicates, and bounds corrupt entries',
    () async {
      SharedPreferences.setMockInitialValues({
        ReadAloudSavedColorsStore.preferenceKey: [
          '#112233',
          '#00112233',
          'invalid',
          '#445566',
          for (var i = 0; i < 10; i++) '#${(0xff223300 + i).toRadixString(16)}',
        ],
      });
      final store = ReadAloudSavedColorsStore();
      await store.load();
      expect(store.colors, hasLength(7));
      expect(store.colors.take(2), [0xff112233, 0xff445566]);
    },
  );

  test(
    'a rejected favorite write keeps prior colors and supports retry',
    () async {
      final platform = _RejectingPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final store = ReadAloudSavedColorsStore();
      await expectLater(store.add(0xff112233), throwsStateError);
      expect(store.colors, isEmpty);
      final reopened = ReadAloudSavedColorsStore();
      await reopened.load();
      expect(reopened.colors, isEmpty);
      platform.reject = false;
      expect(await store.add(0xff112233), ReadAloudSavedColorResult.added);
      expect(store.colors, [0xff112233]);
    },
  );

  test(
    'rejected background colors never reappear through the preferences cache',
    () async {
      final platform = _RejectingPreferences()..reject = false;
      SharedPreferencesStorePlatform.instance = platform;
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      final original = store.value.copyWith(customColor: 0xff123456);
      await store.update(original);
      platform.reject = true;
      final edited = original.copyWith(customColor: 0xffabcdef);
      await expectLater(store.update(edited), throwsStateError);
      expect(store.value.customColor, original.customColor);
      final reopened = ReadAloudBackgroundStore();
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.value.customColor, original.customColor);
      platform.reject = false;
      await store.update(edited);
      final retry = ReadAloudBackgroundStore();
      addTearDown(retry.dispose);
      await retry.load();
      expect(retry.value.customColor, edited.customColor);
    },
  );

  test('pixel mapping floors the displayed pixel and clamps all edges', () {
    expect(ReadAloudColorSnapshot.coordinate(0, 200, 4), 0);
    expect(ReadAloudColorSnapshot.coordinate(49.99, 200, 4), 0);
    expect(ReadAloudColorSnapshot.coordinate(50, 200, 4), 1);
    expect(ReadAloudColorSnapshot.coordinate(199.99, 200, 4), 3);
    expect(ReadAloudColorSnapshot.coordinate(200, 200, 4), 3);
    expect(ReadAloudColorSnapshot.coordinate(-10, 200, 4), 0);
    expect(ReadAloudColorSnapshot.coordinate(double.nan, 200, 4), 0);
    expect(ReadAloudColorSnapshot.coordinate(10, 0, 4), 0);
    expect(ReadAloudColorSnapshot.coordinate(10, double.nan, 4), 0);
  });

  testWidgets(
    'full-size capture excludes controls and unregisters when the book changes',
    (tester) async {
      tester.view.physicalSize = const Size(240, 160);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Future<void> show(String bookId, Color color) => tester.pumpWidget(
        MaterialApp(
          home: Stack(
            fit: StackFit.expand,
            children: [
              ReadAloudBackgroundCapture(
                bookId: bookId,
                child: ColoredBox(color: color),
              ),
              const ColoredBox(color: Colors.black),
            ],
          ),
        ),
      );
      await show('capture-one', const Color(0xffff0000));
      await tester.pumpAndSettle();
      expect(ReadAloudBackgroundCapture.captureFor('different-book'), isNull);
      final capturing = ReadAloudBackgroundCapture.captureFor('capture-one')!;
      await tester.pump();
      final snapshot = (await tester.runAsync(() => capturing))!;
      expect(snapshot.image.width, 240);
      expect(snapshot.image.height, 160);
      expect(snapshot.pixel(239, 159), 0xffff0000);
      snapshot.dispose();
      await show('capture-two', const Color(0xff0000ff));
      await tester.pumpAndSettle();
      expect(ReadAloudBackgroundCapture.captureFor('capture-one'), isNull);
      final secondCapture = ReadAloudBackgroundCapture.captureFor(
        'capture-two',
      )!;
      await tester.pump();
      final second = (await tester.runAsync(() => secondCapture))!;
      expect(second.pixel(0, 0), 0xff0000ff);
      second.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(ReadAloudBackgroundCapture.captureFor('capture-two'), isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'hybrid native effect surfaces are refused before sampling their fallback',
    (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Colors.red),
                PlatformViewSurface(
                  controller: _ExternalViewController(),
                  hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                  gestureRecognizers: const {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final capture = ReadAloudColorSnapshot.capture(key, pixelRatio: 1);
      final failure = expectLater(
        capture,
        throwsA(isA<ReadAloudColorCaptureException>()),
      );
      await tester.pump();
      await failure;
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  Future<void> mount(
    WidgetTester tester, {
    Future<void> Function(int)? onChanged,
    Future<ReadAloudColorSnapshot> Function()? capture,
    ReadAloudSavedColorsStore? history,
    Brightness brightness = Brightness.light,
    double textScale = 1,
    bool eink = false,
    GlobalKey? boundary,
  }) async {
    await loadReadAloudPreviewFonts(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Builder(
          builder: (context) => Theme(
            data: readAloudDrawerTheme(context, eink: eink, liquid: !eink),
            child: ReadAloudSurfaceStyle(
              eink: eink,
              liquid: !eink,
              child: MediaQuery(
                data: MediaQueryData(
                  textScaler: TextScaler.linear(textScale),
                  disableAnimations: true,
                ),
                child: RepaintBoundary(
                  key: boundary,
                  child: Scaffold(
                    body: SingleChildScrollView(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: ReadAloudColorPicker(
                          initialColor: 0xff112233,
                          onColorChanged: onChanged ?? (_) async {},
                          onBack: () {},
                          savedColors: history ?? ReadAloudSavedColorsStore(),
                          captureBackground:
                              capture ??
                              () async => throw StateError(
                                'No preview in this fixture',
                              ),
                        ),
                      ),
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
  }

  testWidgets(
    'valid color edits apply immediately and invalid drafts do not save',
    (tester) async {
      final writes = <int>[];
      await mount(tester, onChanged: (v) async => writes.add(v));
      final hex = find.byKey(const ValueKey('read-aloud-color-hex'));
      await tester.ensureVisible(hex);
      await tester.enterText(hex, '#abcdef');
      await tester.pumpAndSettle();
      expect(writes, [0xffabcdef]);
      await tester.enterText(hex, '#');
      await tester.pumpAndSettle();
      expect(writes, [0xffabcdef]);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('read-aloud-color-save')),
            )
            .onPressed,
        isNull,
      );
      final original = find.byKey(const ValueKey('read-aloud-color-original'));
      await tester.ensureVisible(original);
      await tester.tap(original);
      await tester.pumpAndSettle();
      expect(writes.last, 0xff112233);
      final reset = find.byKey(const ValueKey('read-aloud-color-reset'));
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(writes.last, ReadAloudColorPickerState.defaultColor);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed background writes show a retry that persists the current color',
    (tester) async {
      var reject = true;
      final writes = <int>[];
      await mount(
        tester,
        onChanged: (v) async {
          if (reject) throw StateError('disk unavailable');
          writes.add(v);
        },
      );
      final hex = find.byKey(const ValueKey('read-aloud-color-hex'));
      await tester.ensureVisible(hex);
      await tester.enterText(hex, '#abcdef');
      await tester.pumpAndSettle();
      expect(find.text('背景颜色未能保存，请重试。'), findsOneWidget);
      expect(writes, isEmpty);
      reject = false;
      final retry = find.byKey(const ValueKey('read-aloud-color-retry'));
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(writes, [0xffabcdef]);
      expect(find.text('背景颜色未能保存，请重试。'), findsNothing);
    },
  );

  testWidgets(
    'unsupported native effect sampling explains the limitation without changing color',
    (tester) async {
      final writes = <int>[];
      await mount(
        tester,
        onChanged: (v) async => writes.add(v),
        capture: () async => throw const ReadAloudColorCaptureException(
          '当前外部原生特效不支持吸管取色。请切换为内置背景或静态备用图后重试。',
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-color-eyedropper')),
      );
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      expect(find.text('当前外部原生特效不支持吸管取色。请切换为内置背景或静态备用图后重试。'), findsOneWidget);
      expect(find.byType(ReadAloudColorEyedropper), findsNothing);
    },
  );

  testWidgets(
    'favorite add, duplicate feedback, and confirmed long-press delete persist',
    (tester) async {
      final store = ReadAloudSavedColorsStore();
      await mount(tester, history: store);
      final save = find.byKey(const ValueKey('read-aloud-color-save'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(store.colors, [0xff112233]);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('此颜色已经保存。'), findsOneWidget);
      final swatch = find.byKey(
        ValueKey('read-aloud-saved-color-${0xff112233}'),
      );
      await tester.ensureVisible(swatch);
      await tester.longPress(swatch);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();
      expect(store.colors, isEmpty);
      final restarted = ReadAloudSavedColorsStore();
      await restarted.load();
      expect(restarted.colors, isEmpty);
    },
  );

  testWidgets('spectrum reaches white, black, and hue keyboard adjustments', (
    tester,
  ) async {
    final writes = <int>[];
    await mount(tester, onChanged: (v) async => writes.add(v));
    final mode = find.byKey(const ValueKey('read-aloud-color-mode-spectrum'));
    await tester.tap(mode);
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('read-aloud-color-spectrum'));
    final rect = tester.getRect(field);
    await tester.tapAt(rect.topLeft + const Offset(12, 12));
    await tester.pumpAndSettle();
    expect(writes.last, 0xffffffff);
    await tester.tapAt(Offset(rect.right - 12, rect.bottom - 12));
    await tester.pumpAndSettle();
    expect(writes.last, 0xff000000);
    final hue = find.byKey(const ValueKey('read-aloud-color-hue'));
    final focus = Focus.of(
      tester.element(
        find.descendant(of: hue, matching: find.byType(GestureDetector)).first,
      ),
    );
    // Keyboard navigation is exercised through the focusable gradient control.
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'eyedropper reads actual source pixels and cancellation preserves the chosen color',
    (tester) async {
      final shots = <ReadAloudColorSnapshot>[
        (await _snapshot(tester))!,
        (await _snapshot(tester))!,
      ];
      final writes = <int>[];
      var next = 0;
      await mount(
        tester,
        onChanged: (v) async => writes.add(v),
        capture: () async => shots[next++],
      );
      final open = find.byKey(const ValueKey('read-aloud-color-eyedropper'));
      await tester.tap(open);
      await tester.pumpAndSettle();
      final surface = tester.getRect(
        find.byKey(const ValueKey('read-aloud-eyedropper-surface')),
      );
      await tester.tapAt(
        Offset(
          surface.left + surface.width * .9,
          surface.top + surface.height * .6,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('#FFFFFF'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('read-aloud-eyedropper-use')));
      await tester.pumpAndSettle();
      expect(writes, [0xffffffff]);
      await tester.tap(open);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-eyedropper-cancel')),
      );
      await tester.pumpAndSettle();
      expect(writes, [0xffffffff]);
      expect(tester.takeException(), isNull);
    },
  );

  for (final variant in [
    (
      name: 'light',
      brightness: Brightness.light,
      eink: false,
      scale: 1.0,
      width: 420.0,
    ),
    (
      name: 'dark',
      brightness: Brightness.dark,
      eink: false,
      scale: 1.0,
      width: 420.0,
    ),
    (
      name: 'eink',
      brightness: Brightness.light,
      eink: true,
      scale: 1.0,
      width: 420.0,
    ),
    (
      name: 'large',
      brightness: Brightness.light,
      eink: false,
      scale: 2.1,
      width: 320.0,
    ),
  ]) {
    testWidgets(
      '${variant.name} picker modes fit and produce real render screenshots',
      (tester) async {
        tester.view.physicalSize = Size(variant.width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final boundary = GlobalKey();
        await mount(
          tester,
          brightness: variant.brightness,
          eink: variant.eink,
          textScale: variant.scale,
          boundary: boundary,
        );
        for (final mode in ReadAloudColorPickerMode.values) {
          final select = find.byKey(
            ValueKey('read-aloud-color-mode-${mode.name}'),
          );
          await tester.ensureVisible(select);
          await tester.tap(select);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await captureReadAloudPreview(
            tester,
            'read-aloud-color-picker-${variant.name}-${mode.name}',
            boundary,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'background settings open the real picker and restore saved colors after reopen',
    (tester) async {
      final store = ReadAloudBackgroundStore();
      addTearDown(store.dispose);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          colorMode: ReadAloudColorMode.custom,
        ),
      );
      final book = SystemTtsBook(
        bookId: 'color-picker-book',
        title: '山风与纸页',
        chapters: [Chapter(itemId: 'one', title: '第一章', volumeName: '')],
        startIndex: 0,
        initialContent: ChapterContent(
          blocks: const [ChapterParagraph('风吹过窗边。')],
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: ReadAloudBackgroundPanel(
                    book: book,
                    eink: false,
                    oled: false,
                    store: store,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final open = find.byKey(
        const ValueKey('read-aloud-background-color-picker'),
      );
      await tester.ensureVisible(open);
      final rowY = tester.getCenter(open).dy;
      await tester.tap(open);
      await tester.pumpAndSettle();
      final back = find.byKey(const ValueKey('read-aloud-color-picker-back'));
      expect(back.hitTestable(), findsOneWidget);
      final hex = find.byKey(const ValueKey('read-aloud-color-hex'));
      await tester.ensureVisible(hex);
      await tester.enterText(hex, '#2468ac');
      await tester.pumpAndSettle();
      expect(store.value.customColor, 0xff2468ac);
      final restarted = ReadAloudBackgroundStore();
      await restarted.load();
      expect(restarted.value.customColor, 0xff2468ac);
      restarted.dispose();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.ensureVisible(back);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.text('#2468AC'), findsOneWidget);
      expect(tester.getCenter(open).dy, closeTo(rowY, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

Future<ReadAloudColorSnapshot?> _snapshot(WidgetTester tester) =>
    tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      for (final cell in [
        (const Offset(0, 0), const Color(0xffff0000)),
        (const Offset(1, 0), const Color(0xff0000ff)),
        (const Offset(0, 1), const Color(0xff00ff00)),
        (const Offset(1, 1), const Color(0xffffffff)),
      ]) {
        canvas.drawRect(cell.$1 & const Size(1, 1), Paint()..color = cell.$2);
      }
      final picture = recorder.endRecording();
      final image = await picture.toImage(2, 2);
      picture.dispose();
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return ReadAloudColorSnapshot(image: image, rgba: rgba!);
    });
