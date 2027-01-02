import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_dialogue_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('paint end includes trailing punctuation and keeps graphemes whole', () {
    expect(dialoguePaintEnd('你好。”下一句', 2), 4);
    expect(dialoguePaintEnd('你好。“下一句', 2), 3);
    expect(dialoguePaintEnd('hello"', 5), 6);
    expect(dialoguePaintEnd('hello"next', 5), 5);
    expect(dialoguePaintEnd('你好', 0), 0);
    expect(dialoguePaintEnd('', 10), 0);
    const joined = '👩‍👩‍👧‍👧';
    expect(dialoguePaintEnd('$joined！继续', 1), joined.length + 1);
    expect(dialoguePaintEnd('e\u0301接着', 1), 2);
    expect(dialogueGraphemeRange('$joined接着', 3), (
      start: 0,
      end: joined.length,
    ));
    expect(dialogueGraphemeRange('🌆再见', 1), (start: 0, end: 2));
  });

  test(
    'short dialogue centers the whole row and long dialogue follows its line',
    () {
      final short = dialogueScrollOffset(
        viewport: 400,
        padding: 200,
        rowHeight: 80,
        lineCenter: 10,
        reveal: false,
      );
      expect(short, closeTo(44, .001));
      final first = dialogueScrollOffset(
        viewport: 400,
        padding: 244,
        rowHeight: 900,
        lineCenter: 40,
        reveal: true,
      );
      final last = dialogueScrollOffset(
        viewport: 400,
        padding: 244,
        rowHeight: 900,
        lineCenter: 700,
        reveal: true,
      );
      expect(first, closeTo(40, .001));
      expect(last, closeTo(700, .001));
      expect(
        dialogueScrollOffset(
          viewport: 0,
          padding: 0,
          rowHeight: 500,
          lineCenter: 20,
          reveal: true,
          header: 40,
          footer: 40,
        ).isFinite,
        isTrue,
      );
    },
  );
  test('short last lines tighten width by at most one eighth', () {
    expect(dialogueWrapCandidate(200, 16, 20), closeTo(179.2, .001));
    expect(dialogueWrapCandidate(200, 16, 50), 200);
    expect(dialogueWrapCandidate(70, 16, 10), 70);
  });
  for (final scale in [1.0, 2.0]) {
    test('bubble fitting stays within narrow bounds at text scale $scale', () {
      const text = '林雨走进屋内，说：“你好，我们很快就会再见。”🌆';
      final fit = fitReadAloudDialogueBubble(
        text: text,
        style: const TextStyle(fontSize: 17, height: 1.61),
        width: 180,
        scaler: TextScaler.linear(scale),
        direction: TextDirection.ltr,
      );
      expect(fit.width, inInclusiveRange(1, 180));
      expect(fit.endPadding, inInclusiveRange(14 / 3, 14));
      expect(fit.multiline, isTrue);
      expect(text, '林雨走进屋内，说：“你好，我们很快就会再见。”🌆');
    });
  }
}
