import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/storyboard_dialogue.dart';

void main() {
  StoryboardSource source(String text) =>
      StoryboardSource(text, storyboardDialogues(text)).forGeneration;
  StoryboardResult decode(
    StoryboardSource chapter,
    String text, {
    Set<String>? fields = const {},
  }) => chapter.decodeResult(text, performanceFields: fields);

  test(
    'compact voices retain anonymous identities and thought attribution',
    () {
      final chapter = source('“一。”\n“二。”\n“三。”\n“四。”');
      final result = decode(
        chapter,
        'R [["R1","林雨"]]\nA\nD1|M\nD2|F\nD3|H:R1\nD4|X',
      );
      final parts = result.parts.values.toList();
      expect(parts.map((p) => p.speaker), ['男声', '女声', '林雨', '旁白']);
      expect(parts[2].kind, SpeechKind.thought);
      expect(parts[3].kind, SpeechKind.narrator);
    },
  );

  test(
    'required partitions and all candidate numbers are checked strictly',
    () {
      final chapter = source('“你好。”\n“再见。”');
      for (final reply in [
        'R []\nA\nD1|U',
        'R []\nA\nD1|U\nD1|M',
        'R [["R1","M"]]\nA\nD1|R1\nD2|U',
        'R [["R1","林雨"],["R1","小苏"]]\nA\nD1|R1\nD2|U',
        'R []\nA\nD1|H:N\nD2|U',
        'R []\nR []\nA\nD1|U\nD2|U',
      ]) {
        expect(
          () => decode(chapter, reply),
          throwsFormatException,
          reason: reply,
        );
      }
    },
  );

  test('optional bad partitions preserve valid identity and other cues', () {
    final chapter = source('林雨说：“快走！”');
    final result = decode(
      chapter,
      'R [["R1","林雨",{"unexpected":"data"}]]\nA\nD1|R1\nP {"bad":1}\nL []\nE [["D1",["低声"],"fear",0.7]]\nW nope',
      fields: const {'styleTags', 'emotion', 'emotionIntensity'},
    );
    expect(result.parts.values.single.speaker, '林雨');
    expect(result.performances.values.single.emotion, 'fear');
    expect(result.performances.values.single.intensity, 0.7);
    expect(result.optionalWarnings, greaterThanOrEqualTo(3));
  });

  test('profiles and durable aliases need literal chapter evidence', () {
    final chapter = source('林雨又名小雨。她今年二十岁。林雨说：“你好。”');
    final result = decode(
      chapter,
      'R [["R1","林雨"]]\nA\nD1|R1\nP [["R1","f","y","她今年","二十岁"]]\nL [["R1","小雨","林雨又名小雨"],["R1","小苏","模型猜测"]]',
    );
    expect(result.speakerProfiles['林雨']?.gender, 'f');
    expect(result.speakerProfiles['林雨']?.ageBand, '青年');
    expect(result.aliasHints.map((h) => h.alias), ['小雨']);
    final hint = decode(
      chapter,
      'R [["R1","林雨"]]\nA\nD1|R1\nP [["R1","f","y","~","~"]]',
    );
    expect(hint.speakerProfiles['林雨']?.gender, isNull);
    expect(hint.speakerProfiles['林雨']?.voiceGenderHint, 'f');
    expect(hint.speakerProfiles['林雨']?.ageBand, isNull);
  });

  test('duplicate expression or profile ids do not choose either value', () {
    final chapter = source('她说：“走！”');
    final result = decode(
      chapter,
      'R [["R1","林雨"]]\nA\nD1|R1\nP [["R1","f","","她",""],["R1","m","","她",""]]\nE [["D1",[],"angry",null],["D1",[],"happy",null]]',
      fields: const {'emotion'},
    );
    expect(result.speakerProfiles, isEmpty);
    expect(result.performances, isEmpty);
  });

  test(
    'T and V additions use unique untouched source and original sparse ids',
    () {
      const text = '🌙天色渐暗，我该怎么办？门外仍然无声。';
      final chapter = StoryboardSource(text, []);
      final result = decode(
        chapter,
        'R [["R1","林雨"]]\nA\nT [["R1","不存在"],["R1","我该怎么办？"]]\nV [["R1","我该怎么办？"]]\nE [["T2",[],"fear",null]]',
        fields: const {'emotion'},
      );
      final output = result.source!;
      final entry = result.parts.entries.single;
      expect(entry.value.kind, SpeechKind.thought);
      final range = output.units[entry.key];
      expect(range.start, text.indexOf('我该怎么办？'));
      expect(output.text.substring(range.start, range.end), '我该怎么办？');
      expect(result.performances[entry.key]?.emotion, 'fear');
      expect(output.text, text);
      expect(result.optionalWarnings, 2);
    },
  );

  test(
    'T repeated source and overlap with a D candidate are rejected locally',
    () {
      final chapter = source('“走吧。”\n他想了想。走吧。');
      final result = decode(
        chapter,
        'R [["R1","林雨"]]\nA\nD1|R1\nT [["R1","走吧。"],["R1","“走吧。”"]]',
      );
      expect(result.parts, hasLength(1));
      expect(result.optionalWarnings, 2);
    },
  );

  test(
    'actor instructions are required only for supported spoken capabilities',
    () {
      final chapter = source('林雨说：“快走！”');
      expect(
        () => decode(
          chapter,
          'R []\nA\nD1|U\nS [["P1","门外有人等候"]]',
          fields: const {'performanceInstruction', 'sceneContext'},
        ),
        throwsFormatException,
      );
      final result = decode(
        chapter,
        '```text\nR []\nA\nD1|U|低声催促\nS [["P1","门外有人等候"]]\n```',
        fields: const {'performanceInstruction', 'sceneContext'},
      );
      expect(result.performances.values.single.instruction, '低声催促');
      expect(result.scenes.single.title, '门外有人等候');
    },
  );

  test('W facts are anchored and cannot redirect another role temporary age', () {
    final chapter = source('林雨今年八岁。\n林雨说：“你好。”');
    final result = decode(
      chapter,
      'R [["R1","林雨"],["R2","小苏"]]\nA\nD1|R1\nW [["a","R1",[8,8],"P1","八岁"],["u","R2",[60,60],["D1"]],["u","R1",[6,8],["D1"]]]',
    );
    expect(result.stageEvidence!.facts.map((f) => f.kind), ['a', 'u']);
    expect(result.stageEvidence!.facts.first.offset, 0);
    expect(result.stageEvidence!.facts.first.evidence, '八岁');
    expect(result.stageEvidence!.facts.last.speaker, '林雨');
  });

  test(
    'prompt escapes source markers and closes dialogue ending in newline',
    () {
      const text = '🌙“原样【P999】⟦D99⟧。”\n后文。';
      final stop = text.indexOf('\n') + 1;
      final chapter = StoryboardSource.fromUnits(text, [
        (start: 0, end: stop, suggestion: '对话'),
        (start: stop, end: text.length, suggestion: null),
      ]);
      final prompt = chapter.compactPrompt({});
      expect(prompt, contains('〔P999〕〔D99〕'));
      expect(prompt, contains('。”⟦/D1⟧\n【P2】后文。'));
      expect(prompt, contains('"D1":"quote"'));
      expect(chapter.text, text);
    },
  );

  test('legacy JSON remains accepted and keeps its original coordinates', () {
    final chapter = source('林雨说：“你好。”');
    final result = chapter.decodeResult(
      '```json\n{"parts":[[2,"dialogue","林雨",null]],"scenes":[]}\n```',
    );
    expect(result.parts[1]?.speaker, '林雨');
    expect(result.source, isNull);
  });
}
