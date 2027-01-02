import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/storyboard_dialogue.dart';
import 'package:fqapp/services/storyboard_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'NG compression keeps original P and D numbers while limiting evidence to visible source',
    () {
      final text = [
        '甲说：“你好。”',
        for (var i = 0; i < 10; i++) '第$i段无人说话。',
        '甲说：“再见。”',
      ].join('\n');
      final original = StoryboardSource(text, const []).forGeneration;
      final compressed = original.compactWindow;
      final prompt = compressed.compactPrompt(const {});
      expect(prompt, contains('【P12】'));
      expect(prompt, contains('⟦D1⟧'));
      expect(prompt, contains('⟦D2⟧'));
      expect(prompt, isNot(contains('第5段无人说话')));
      expect(compressed.signature, original.signature);
      final result = compressed.decodeResult(
        'R [["R1","甲"]]\nA\nD1|R1\nD2|R1\nT [["R1","第5段无人说话"]]',
        performanceFields: const {},
      );
      expect(result.parts, hasLength(2));
      expect(
        () => compressed.decodeResult(
          'R [["R1","甲"]]\nA\nD1|R1\nD2|R1\nS [["P1","开场"],["P7","猜测转场"]]',
          performanceFields: const {'sceneContext'},
        ),
        throwsFormatException,
      );
      expect(
        () => compressed.decodeResult('{"parts":[],"scenes":[]}'),
        throwsFormatException,
      );
    },
  );

  test(
    'planning preserves whole paragraphs candidates and original UTF-16',
    () {
      final text = [for (var i = 0; i < 12; i++) '🌙甲说：“第$i句。”'].join('\n');
      final source = StoryboardSource(text, const []).forGeneration;
      final windows = planStoryboardWindows(
        source,
        (part) => part.text.length < 45,
      );
      expect(windows.length, greaterThan(1));
      expect(windows.map((window) => window.source.text).join(), text);
      for (final window in windows) {
        expect(window.source.compactCandidateIndices, isNotEmpty);
        expect(
          window.source.units.every(
            (unit) => unit.start >= 0 && unit.end <= window.source.text.length,
          ),
          isTrue,
        );
        expect(window.start == 0 || text[window.start - 1] == '\n', isTrue);
      }
      expect(
        () => planStoryboardWindows(
          StoryboardSource('甲' * 200, const []),
          (part) => part.text.length < 20,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'one long paragraph falls back to whole units without splitting quotes or UTF-16 pairs',
    () {
      final quote = '“${'🌙今晚的山风很凉。' * 12}”';
      final text = '${'🌙山风吹过门外。' * 80}林雨说：$quote${'🌙树叶轻轻摇动。' * 80}';
      final source = StoryboardSource(text, const []).forGeneration;
      final windows = planStoryboardWindows(
        source,
        (part) => part.text.length <= 500,
      );
      expect(windows.length, greaterThan(1));
      expect(windows.map((window) => window.source.text).join(), text);
      final quoteStart = text.indexOf(quote),
          quoteEnd = text.indexOf(quote) + quote.length;
      expect(
        windows.where(
          (window) => window.start <= quoteStart && window.end >= quoteEnd,
        ),
        hasLength(1),
      );
      for (final window in windows) {
        expect(window.source.text.length, lessThanOrEqualTo(500));
        expect(
          source.units.any(
            (unit) => unit.start < window.end && unit.end > window.end,
          ),
          isFalse,
        );
        if (window.start > 0) {
          expect(text.codeUnitAt(window.start) & 0xfc00, isNot(0xdc00));
        }
        if (window.end < text.length) {
          expect(text.codeUnitAt(window.end) & 0xfc00, isNot(0xdc00));
        }
      }
    },
  );

  test(
    'paragraph breaks inside a dialogue cannot split its request window',
    () {
      const quote = '“第一句话。\n第二句话。\n最后一句。”';
      final text = '${'开场。' * 5}林雨说：$quote\n门外有人离开。';
      final source = StoryboardSource(text, const []).forGeneration;
      final windows = planStoryboardWindows(
        source,
        (part) => part.text.length <= 30,
      );
      final start = text.indexOf(quote), end = start + quote.length;
      expect(windows.map((window) => window.source.text).join(), text);
      expect(
        windows.where((window) => window.start <= start && window.end >= end),
        hasLength(1),
      );
    },
  );

  test(
    'an oversized atomic quote rejects the entire plan without truncation',
    () {
      final quote = '“${'🌙完整对白' * 100}”';
      final text = '${'开场。' * 40}林雨说：$quote${'结尾。' * 40}';
      final source = StoryboardSource(text, const []).forGeneration;
      final before = List<StoryUnit>.of(source.units);
      expect(
        () => planStoryboardWindows(source, (part) => part.text.length <= 200),
        throwsFormatException,
      );
      expect(source.text, text);
      expect(source.units, before);
      expect(
        storyboardDialogueSpans(text),
        contains((
          start: text.indexOf(quote),
          end: text.indexOf(quote) + quote.length,
        )),
      );
    },
  );

  test(
    'a complete dialogue beyond the playback scan ceiling remains indivisible',
    () {
      final quote = '“${'🌙甲说话。' * 3000}”';
      final text = '${'开场。' * 40}林雨说：$quote${'结尾。' * 40}';
      final source = StoryboardSource(text, const []).forGeneration;
      final before = List<StoryUnit>.of(source.units);
      final start = text.indexOf(quote), end = start + quote.length;
      expect(quote.length, greaterThan(12000));
      expect(storyboardDialogueSpans(text), contains((start: start, end: end)));
      expect(
        () => planStoryboardWindows(source, (part) => part.text.length <= 1000),
        throwsFormatException,
      );
      final windows = planStoryboardWindows(
        source,
        (part) => part.text.length <= quote.length + 8,
      );
      expect(windows.length, greaterThan(1));
      expect(windows.map((window) => window.source.text).join(), text);
      expect(
        windows.where((window) => window.start <= start && window.end >= end),
        hasLength(1),
      );
      for (final window in windows) {
        expect(window.end > start && window.end < end, isFalse);
        if (window.end < text.length) {
          expect(text.codeUnitAt(window.end) & 0xfc00, isNot(0xdc00));
        }
      }
      expect(source.text, text);
      expect(source.units, before);
    },
  );

  test(
    'continued paragraph openers retain one dialogue beyond the scan ceiling',
    () {
      final quote = [for (var i = 0; i < 3000; i++) '“继续说话。'].join('\n');
      final text = '$quote”';
      expect(text.length, greaterThan(12000));
      expect(storyboardDialogueSpans(text), [(start: 0, end: text.length)]);
      final source = StoryboardSource(text, const []).forGeneration;
      expect(
        () => planStoryboardWindows(source, (part) => part.text.length <= 1000),
        throwsFormatException,
      );
    },
  );

  test(
    'window results lift extra thoughts scenes performances and W facts before cache reload',
    () async {
      const first = '🌙甲年满八岁。甲说：“你好。”\n';
      const second = '十年后他长大成为十八岁青年。甲说：“再见。”秘密未说出口';
      const text = '$first$second';
      final original = StoryboardSource(text, const []).forGeneration;
      final windows = <StoryboardWindow>[
        (start: 0, end: first.length, source: original.window(0, first.length)),
        (
          start: first.length,
          end: text.length,
          source: original.window(first.length, text.length),
        ),
      ];
      final results = [
        windows[0].source.decodeResult(
          'R [["R1","甲"]]\nA\nD1|R1\nE [["D1",["低声"],"",null]]\nW [["a","R1",[8,8],"P1","年满八岁"]]',
          performanceFields: const {'styleTags'},
        ),
        windows[1].source.decodeResult(
          'R [["R1","甲"]]\nA\nD1|R1\nT [["R1","秘密未说出口"]]\nW [["g","R1","P1","P1","长大成为十八岁青年",[18,18]],["u","R1",[8,8],["D1"]]]',
          performanceFields: const {},
        ),
      ];
      final merged = mergeStoryboardWindows(original, windows, results);
      expect(merged.source!.text, text);
      expect(
        merged.parts.values.where((part) => part.kind == SpeechKind.thought),
        hasLength(1),
      );
      final thought = merged.parts.entries
          .singleWhere((entry) => entry.value.kind == SpeechKind.thought)
          .key;
      expect(merged.source!.units[thought].start, text.indexOf('秘密未说出口'));
      expect(merged.performances.values.single.styles, ['低声']);
      expect(merged.scenes.first.start, 0);
      expect(merged.scenes.last.end, merged.source!.units.length);
      expect(merged.stageEvidence!.issues, isEmpty);
      expect(
        merged.stageEvidence!.facts
            .singleWhere((fact) => fact.kind == 'g')
            .offset,
        first.length,
      );
      final temporary = merged.stageEvidence!.facts.singleWhere(
        (fact) => fact.kind == 'u',
      );
      expect(merged.source!.units[temporary.unit!].start, temporary.offset);
      final roles = NarrationRoles('window-memory', 'chapter', text, 'engine')
        ..enabled = true;
      roles.manual[0] = '用户人物';
      await roles.save();
      await roles.storyboardCache.save(
        merged.source!,
        merged.parts,
        scenes: merged.scenes,
        performances: merged.performances,
        stageEvidence: merged.stageEvidence,
      );
      await roles.reloadStoryboard();
      expect(roles.speaker(0), '用户人物');
      expect(roles.source.signature, merged.source!.signature);
      final stored = (await StoryboardCache.chapters('window-memory')).single;
      expect(stored.stageEvidence!.signature, stored.signature);
      expect(stored.stageEvidence!.facts, hasLength(3));
    },
  );

  test(
    'merging rejects missing windows and contradictory profile facts stay unknown',
    () {
      const text = '第一段\n第二段\n第三段';
      final original = StoryboardSource(text, const []).forGeneration;
      final windows = <StoryboardWindow>[
        (start: 0, end: 4, source: original.window(0, 4)),
        (start: 4, end: 8, source: original.window(4, 8)),
        (start: 8, end: text.length, source: original.window(8, text.length)),
      ];
      final results = [
        for (final gender in ['m', 'f', 'm'])
          StoryboardResult(
            const {},
            const [],
            speakerProfiles: {'甲': StorySpeakerProfile(gender: gender)},
          ),
      ];
      expect(
        mergeStoryboardWindows(
          original,
          windows,
          results,
        ).speakerProfiles['甲']!.gender,
        isNull,
      );
      expect(
        () =>
            mergeStoryboardWindows(original, windows, results.take(2).toList()),
        throwsFormatException,
      );
    },
  );
}
