import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/read_aloud_caption.dart';
import 'package:material_ui/material_ui.dart';

import 'support/read_aloud_preview.dart';

const _boundary = ValueKey('caption-test-surface');
const _style = TextStyle(
  fontFamily: 'Roboto',
  fontSize: 18,
  height: 29 / 18,
  color: Colors.white,
);
const _text = '第一行风声\n第二行纸页\n第三行脚步\n第四行灯火\n第五行远山\n第六行晨光\n第七行归途\n第八行新章';

ScrollController _scroll(WidgetTester tester) => tester
    .widget<SingleChildScrollView>(
      find.byKey(const ValueKey('read-aloud-caption-scroll')),
    )
    .controller!;

Widget _app({
  String text = _text,
  int offset = 0,
  double scale = 1,
  double width = 260,
  bool eink = false,
  bool reducedMotion = false,
  int? linesPerStep = 2,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(
      textScaler: TextScaler.linear(scale),
      disableAnimations: reducedMotion,
    ),
    child: Scaffold(
      backgroundColor: const Color(0xff101820),
      body: Center(
        child: RepaintBoundary(
          key: _boundary,
          child: ColoredBox(
            color: const Color(0xff101820),
            child: SizedBox(
              width: width,
              height: 29 * scale * 2,
              child: DefaultTextStyle(
                style: _style,
                child: ReadAloudFollowingCaption(
                  text: text,
                  offset: offset,
                  style: _style,
                  linesPerStep: linesPerStep,
                  eink: eink,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _show(WidgetTester tester, Widget app) async {
  await tester.pumpWidget(app);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('simple subtitle advances only after each full pair of lines', (
    tester,
  ) async {
    await loadReadAloudPreviewFonts(tester);
    await _show(tester, _app());
    final scroll = _scroll(tester);
    expect(scroll.position.viewportDimension, closeTo(58, .1));
    expect(scroll.offset, 0);
    await _show(tester, _app(offset: _text.indexOf('第二')));
    expect(scroll.offset, 0);
    await captureReadAloudPreview(
      tester,
      'simple-caption-first-two-lines',
      _boundary,
    );
    await _show(tester, _app(offset: _text.indexOf('第三')));
    expect(scroll.offset, closeTo(58, .1));
    await _show(tester, _app(offset: _text.indexOf('第四')));
    expect(scroll.offset, closeTo(58, .1));
    await captureReadAloudPreview(
      tester,
      'simple-caption-next-two-lines',
      _boundary,
    );
    await _show(tester, _app(offset: _text.indexOf('第五')));
    expect(scroll.offset, closeTo(116, .1));
    final text = tester.widget<Text>(
      find.byKey(const ValueKey('audio-read-aloud-caption')),
    );
    expect(text.data, _text);
    expect(text.maxLines, isNull);
    await _show(tester, _app());
    expect(scroll.offset, 0);
  });

  testWidgets(
    'large text keeps exactly two full lines and bounds the final step',
    (tester) async {
      await loadReadAloudPreviewFonts(tester);
      await _show(tester, _app(scale: 1.6, offset: _text.indexOf('第三')));
      final scroll = _scroll(tester);
      final layout = TextPainter(
        text: const TextSpan(text: _text, style: _style),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        textScaler: const TextScaler.linear(1.6),
      )..layout(maxWidth: 260);
      final twoLines = layout
          .computeLineMetrics()
          .take(2)
          .fold(0.0, (height, line) => height + line.height);
      layout.dispose();
      expect(scroll.position.viewportDimension, closeTo(twoLines, .1));
      expect(scroll.offset, closeTo(twoLines, .1));
      await _show(tester, _app(scale: 1.6, offset: _text.length + 100));
      expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, .1));
      await captureReadAloudPreview(
        tester,
        'simple-caption-large-text-final',
        _boundary,
      );
    },
  );

  for (final eink in [false, true]) {
    testWidgets(
      'reduced motion and eink locate the current pair immediately ($eink)',
      (tester) async {
        await loadReadAloudPreviewFonts(tester);
        await _show(tester, _app(eink: eink, reducedMotion: !eink));
        await tester.pumpWidget(
          _app(offset: _text.indexOf('第五'), eink: eink, reducedMotion: !eink),
        );
        await tester.pump();
        expect(_scroll(tester).offset, closeTo(116, .1));
        expect(_scroll(tester).position.isScrollingNotifier.value, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'wrapped UTF-16 text follows physical lines across width changes',
    (tester) async {
      await loadReadAloudPreviewFonts(tester);
      const text = '🌙山风吹过门外的小路，纸页轻轻翻动，脚步声渐渐走近。👩🏽‍🚀她轻声说我们明天继续看远山。';
      for (final width in [210.0, 170.0]) {
        final painter = TextPainter(
          text: const TextSpan(text: text, style: _style),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
        )..layout(maxWidth: width);
        final lines = painter.computeLineMetrics();
        expect(lines.length, greaterThan(3));
        final current = painter
            .getPositionForOffset(Offset(width / 2, lines[2].baseline))
            .offset;
        await _show(tester, _app(text: text, offset: current, width: width));
        final expected = lines[2].baseline - lines[2].ascent;
        expect(_scroll(tester).offset, closeTo(expected, .1));
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('audio-read-aloud-caption')),
              )
              .data,
          text,
        );
        painter.dispose();
      }
      await captureReadAloudPreview(
        tester,
        'simple-caption-wrapped-unicode',
        _boundary,
      );
    },
  );

  testWidgets('cover card keeps the current line visible near its final line', (
    tester,
  ) async {
    await loadReadAloudPreviewFonts(tester);
    await _show(tester, _app(offset: _text.length, linesPerStep: null));
    final scroll = _scroll(tester);
    expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, .1));
    await _show(tester, _app(text: '短句。', linesPerStep: null));
    expect(scroll.position.maxScrollExtent, 0);
    expect(scroll.offset, 0);
  });
}
