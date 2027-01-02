import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_dialogue_text.dart';
import 'package:fqapp/services/read_aloud_dialogue_layout.dart';
import 'package:material_ui/material_ui.dart';

import 'support/read_aloud_preview.dart';

const _boundary = ValueKey('dialogue-paint');
const _paragraph = ValueKey('dialogue-paragraph');
const _text =
    'The wind crosses the lake. The trees move beside the quiet road.';

ReadAloudDialogueTextPainter _painter(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is CustomPaint &&
                    widget.painter is ReadAloudDialogueTextPainter,
              ),
            )
            .painter!
        as ReadAloudDialogueTextPainter;

Widget _app({
  String text = _text,
  int end = 1,
  int seek = 0,
  bool current = true,
  bool advancing = true,
  bool reveal = true,
  bool precise = true,
  bool eink = false,
  bool reducedMotion = false,
  bool accessible = false,
  bool contrast = false,
  double scale = 1,
  TextDirection direction = TextDirection.ltr,
}) => MaterialApp(
  theme: ThemeData.dark(),
  home: MediaQuery(
    data: MediaQueryData(
      textScaler: TextScaler.linear(scale),
      disableAnimations: reducedMotion,
      accessibleNavigation: accessible,
      highContrast: contrast,
    ),
    child: Directionality(
      textDirection: direction,
      child: Scaffold(
        body: SingleChildScrollView(
          child: Center(
            child: SizedBox(
              width: 220,
              child: RepaintBoundary(
                key: _boundary,
                child: ColoredBox(
                  color: eink ? Colors.white : const Color(0xff101820),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: ReadAloudDialogueText(
                      paragraphKey: _paragraph,
                      text: text,
                      style: TextStyle(
                        fontSize: 18,
                        height: 1.61,
                        color: eink ? Colors.black : const Color(0xfff2f9ff),
                      ),
                      current: current,
                      advancing: advancing,
                      reveal: reveal,
                      end: end,
                      seek: seek,
                      precise: precise,
                      eink: eink,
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

Future<Uint8List> _pixels(WidgetTester tester) async {
  final data = await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_boundary),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return bytes!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  });
  return data!;
}

void main() {
  for (final scale in [1.0, 2.1]) {
    testWidgets('reveal keeps the complete paragraph bounds at scale $scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_app(end: 1, scale: scale, reducedMotion: true));
      final before = tester.getSize(find.byKey(_paragraph));
      final first = await _pixels(tester);
      for (final end in [5, 20, _text.length]) {
        await tester.pumpWidget(
          _app(end: end, scale: scale, reducedMotion: true),
        );
        expect(tester.widget<Text>(find.byKey(_paragraph)).data, _text);
        expect(tester.getSize(find.byKey(_paragraph)), before);
      }
      final complete = await _pixels(tester);
      expect(first, isNot(orderedEquals(complete)));
      expect(first.length, complete.length);
      await captureReadAloudPreview(
        tester,
        'dialogue-full-layout-$scale',
        _boundary,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'normal dialogue paints read and unread text with different colors',
    (tester) async {
      await tester.pumpWidget(_app(end: 2, reveal: false, reducedMotion: true));
      final first = await _pixels(tester);
      await tester.pumpWidget(
        _app(end: 16, reveal: false, reducedMotion: true),
      );
      final later = await _pixels(tester);
      expect(first, isNot(orderedEquals(later)));
      int readPixels(Uint8List bytes) {
        var count = 0;
        for (var i = 0; i < bytes.length; i += 4) {
          if ((bytes[i] - 120).abs() <= 2 &&
              (bytes[i + 1] - 213).abs() <= 2 &&
              bytes[i + 2] >= 253) {
            count++;
          }
        }
        return count;
      }

      expect(readPixels(first), greaterThan(0));
      expect(readPixels(later), greaterThan(readPixels(first)));
      await captureReadAloudPreview(
        tester,
        'dialogue-progress-colors',
        _boundary,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'only adjacent reported progress interpolates and pause stops it',
    (tester) async {
      await tester.pumpWidget(_app(end: 1));
      expect(_painter(tester).progress, 1);
      await tester.pumpWidget(_app(end: 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_painter(tester).progress, greaterThan(1));
      expect(_painter(tester).progress, lessThan(2));
      await tester.pumpWidget(_app(end: 2, advancing: false));
      expect(_painter(tester).progress, 2);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_painter(tester).progress, 2);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('seek, rewind and larger jumps immediately position the cursor', (
    tester,
  ) async {
    await tester.pumpWidget(_app(end: 2));
    await tester.pumpWidget(_app(end: 3, seek: 1));
    expect(_painter(tester).progress, 3);
    await tester.pumpWidget(_app(end: 1, seek: 1));
    expect(_painter(tester).progress, 1);
    await tester.pumpWidget(_app(end: 12, seek: 1));
    expect(_painter(tester).progress, 12);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the completed current line fades as a whole after moving on', (
    tester,
  ) async {
    await tester.pumpWidget(_app(end: _text.length));
    await tester.pumpWidget(_app(end: _text.length, current: false));
    expect(_painter(tester).emphasis.value, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(_painter(tester).emphasis.value, closeTo(.5, .05));
    await tester.pump(const Duration(milliseconds: 150));
    expect(_painter(tester).emphasis.value, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'reveal semantics expose whole spoken graphemes and punctuation',
    (tester) async {
      const text = '👩‍👩‍👧‍👧！你好。”下一句';
      await tester.pumpWidget(_app(text: text, end: 1, accessible: true));
      final widget = find.byType(ReadAloudDialogueText);
      final spoken = text.substring(0, dialoguePaintEnd(text, 1));
      expect(tester.getSemantics(widget).label, spoken);
      expect(tester.widget<Text>(find.byKey(_paragraph)).data, text);
      await tester.pumpWidget(
        _app(text: text, end: text.indexOf('。”'), accessible: true),
      );
      expect(tester.getSemantics(widget).label, '👩‍👩‍👧‍👧！你好。”');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final mode in ['eink', 'reducedMotion', 'accessible', 'contrast']) {
    testWidgets('$mode updates progress without interpolation', (tester) async {
      Widget host(int end) => _app(
        end: end,
        eink: mode == 'eink',
        reducedMotion: mode == 'reducedMotion',
        accessible: mode == 'accessible',
        contrast: mode == 'contrast',
      );
      await tester.pumpWidget(host(1));
      await tester.pumpWidget(host(2));
      expect(_painter(tester).progress, 2);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.binding.transientCallbackCount, 0);
      if (mode == 'eink') {
        final bytes = await _pixels(tester);
        var coloredPixels = 0;
        for (var i = 0; i < bytes.length; i += 4) {
          if (bytes[i] != bytes[i + 1] || bytes[i] != bytes[i + 2]) {
            coloredPixels++;
          }
        }
        expect(coloredPixels, 0);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('unknown progress retains the complete readable sentence', (
    tester,
  ) async {
    await tester.pumpWidget(_app(end: 1, precise: false));
    expect(_painter(tester).revealing, isFalse);
    expect(
      tester.getSemantics(find.byType(ReadAloudDialogueText)).label,
      _text,
    );
    expect(tester.widget<Text>(find.byKey(_paragraph)).data, _text);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'RTL text uses the same complete layout as its painted progress',
    (tester) async {
      const text = 'שלום עולם — שלום שוב';
      await tester.pumpWidget(
        _app(
          text: text,
          end: 2,
          direction: TextDirection.rtl,
          reducedMotion: true,
        ),
      );
      final size = tester.getSize(find.byKey(_paragraph));
      final first = await _pixels(tester);
      await tester.pumpWidget(
        _app(
          text: text,
          end: 8,
          direction: TextDirection.rtl,
          reducedMotion: true,
        ),
      );
      expect(tester.getSize(find.byKey(_paragraph)), size);
      expect(tester.widget<Text>(find.byKey(_paragraph)).data, text);
      expect(first, isNot(orderedEquals(await _pixels(tester))));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('mixed direction follows logical prefix inside an RTL run', (
    tester,
  ) async {
    const text = 'abc אבג def';
    await tester.pumpWidget(_app(text: text, end: 5, reducedMotion: true));
    final paragraph = tester.renderObject<RenderParagraph>(
      find.byKey(_paragraph),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_boundary),
    );
    final data = await _pixels(tester);
    int visible(int start, int end) {
      final bounds = paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: end),
          )
          .single
          .toRect()
          .shift(paragraph.localToGlobal(Offset.zero, ancestor: boundary));
      var count = 0;
      for (var y = bounds.top.ceil(); y < bounds.bottom.floor(); y++) {
        for (var x = bounds.left.ceil(); x < bounds.right.floor(); x++) {
          final offset = (y * boundary.size.width.round() + x) * 4;
          if (data[offset + 2] > 100) count++;
        }
      }
      return count;
    }

    expect(visible(0, 3), greaterThan(0), reason: 'read prefix');
    expect(visible(8, 11), 0, reason: 'unread suffix');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Chinese dialogue keeps each line in place as speech advances', (
    tester,
  ) async {
    await loadReadAloudPreviewFonts(tester);
    const sentence = '“别着急，我们一起去门口看看，等听清楚是谁的脚步声再开门。”';
    for (final mode in ['normal', 'large', 'eink']) {
      Widget sample(int end) => _app(
        text: sentence,
        end: end,
        reducedMotion: true,
        reveal: mode != 'normal',
        eink: mode == 'eink',
        scale: mode == 'large' ? 1.8 : 1,
      );
      await tester.pumpWidget(sample(4));
      final layout = tester.getSize(find.byKey(_paragraph));
      final first = await _pixels(tester);
      await tester.pumpWidget(sample(17));
      expect(tester.getSize(find.byKey(_paragraph)), layout);
      expect(await _pixels(tester), isNot(orderedEquals(first)));
      await captureReadAloudPreview(tester, 'dialogue-zh-$mode', _boundary);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
