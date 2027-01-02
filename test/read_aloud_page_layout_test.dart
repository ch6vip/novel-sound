import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_page_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ReadAloudPageLayout layout({
    double width = 360,
    double height = 300,
    double scale = 1,
    TextDirection direction = TextDirection.ltr,
  }) => ReadAloudPageLayout(
    viewport: Size(width, height),
    scaler: TextScaler.linear(scale),
    style: const TextStyle(fontFamily: 'Ahem'),
    direction: direction,
  );

  final text = List.filled(18, '这是真实排版的分页正文，带有表情😀和连续文字。').join();
  List<ReadAloudPageRange> pages(ReadAloudPageLayout spec) =>
      spec.pages(text: text, cues: [(start: 0, end: text.length)]);

  test('actual width height and accessibility scaling change page edges', () {
    final original = pages(layout());
    final narrow = pages(layout(width: 200));
    final large = pages(layout(scale: 1.7));
    final tall = pages(layout(height: 600));
    expect(original.length, greaterThan(1));
    expect(narrow.length, greaterThan(original.length));
    expect(large.length, greaterThan(original.length));
    expect(tall.length, lessThan(original.length));
  });

  test('UTF-16 ranges cover every character without splitting an emoji', () {
    for (final direction in TextDirection.values) {
      final ranges = pages(layout(width: 201, direction: direction));
      expect(ranges.first.start, 0);
      expect(ranges.last.end, text.length);
      for (var i = 0; i < ranges.length; i++) {
        final page = ranges[i];
        expect(page.end, greaterThan(page.start));
        if (i > 0) expect(page.start, ranges[i - 1].end);
        if (page.end < text.length) {
          expect(
            text.codeUnitAt(page.end),
            isNot(inInclusiveRange(0xdc00, 0xdfff)),
          );
        }
      }
    }
  });

  test('title prefix stays outside pages when cues start at the body', () {
    final content = '标题\n$text';
    final ranges = layout().pages(
      text: content,
      cues: [(start: 3, end: content.length)],
    );
    expect(ranges.first.start, 3);
    expect(ranges.last.end, content.length);
  });

  test('missing or unbounded geometry never invents pages', () {
    expect(
      layout(
        width: double.infinity,
      ).pages(text: text, cues: [(start: 0, end: text.length)]),
      isEmpty,
    );
    expect(layout().pages(text: text, cues: const []), isEmpty);
  });

  test('pagination shares current and surrounding transcript text metrics', () {
    final normal = readAloudTranscriptStyle(active: false, short: false);
    final active = readAloudTranscriptStyle(active: true, short: false);
    final short = readAloudTranscriptStyle(active: true, short: true);
    expect(normal.fontSize, 17);
    expect(normal.fontSize! * normal.height!, 27);
    expect(active.fontSize, 23);
    expect(active.fontSize! * active.height!, 34);
    expect(short.fontSize, 20);
    expect(short.fontSize! * short.height!, 30);
  });
}
