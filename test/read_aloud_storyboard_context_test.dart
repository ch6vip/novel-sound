import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/read_aloud_storyboard_context.dart';

void main() {
  final chapter = StoryboardSource('小雨说：“🌙又见面了。”', const []).forGeneration;

  test(
    'current alias and stage and preceding tail precede unrelated history',
    () {
      const tail = '林雨回到门口。';
      final needed = buildStoryboardContext(
        chapter: chapter,
        hints: const {'小雨': '林雨'},
        stages: StoryStageState(
          current: const {'林雨': '青年'},
          references: const {'林雨': '童年'},
        ),
        previousTail: tail,
        fits: (_) => true,
      );
      final limit = jsonEncode(needed).length;
      final result = buildStoryboardContext(
        chapter: chapter,
        hints: {for (var i = 0; i < 100; i++) '旧称呼$i': '旧人物$i', '小雨': '林雨'},
        stages: StoryStageState(
          current: {for (var i = 0; i < 100; i++) '旧人物$i': '中年', '林雨': '青年'},
          references: {for (var i = 0; i < 100; i++) '旧人物$i': '少年', '林雨': '童年'},
        ),
        previousTail: tail,
        fits: (encoded) => encoded.length <= limit,
      );
      expect(jsonEncode(result).length, lessThanOrEqualTo(limit));
      expect(result, needed);
      expect(result['紧凑分镜正文'], contains('🌙又见面了。'));
      expect(result['紧凑分镜正文'], contains('"小雨":"林雨"'));
    },
  );

  test(
    'unmentioned aliases cannot crowd out the present alias or its stage',
    () {
      final stages = StoryStageState(
        current: const {'林雨': '青年'},
        references: const {'林雨': '童年'},
        pending: const {'林雨'},
      );
      final needed = buildStoryboardContext(
        chapter: chapter,
        hints: const {'小雨': '林雨'},
        stages: stages,
        previousTail: '前章末尾',
        fits: (_) => true,
      );
      final result = buildStoryboardContext(
        chapter: chapter,
        hints: {for (var i = 0; i < 100; i++) '旧称$i': '林雨', '小雨': '林雨'},
        stages: stages,
        previousTail: '前章末尾',
        fits: (encoded) => encoded.length <= jsonEncode(needed).length,
      );
      expect(result, needed);
    },
  );

  test(
    'limited history uses the newest whole paragraph and preserves current text',
    () {
      final needed = buildStoryboardContext(
        chapter: chapter,
        hints: const {},
        stages: StoryStageState(),
        previousTail: '最后一段🌙',
        fits: (_) => true,
      );
      final result = buildStoryboardContext(
        chapter: chapter,
        hints: const {},
        stages: StoryStageState(),
        previousTail: '${'过往' * 100}\n最后一段🌙',
        fits: (encoded) => encoded.length <= jsonEncode(needed).length,
      );
      expect(result, needed);
      expect(chapter.text, '小雨说：“🌙又见面了。”');
    },
  );

  test(
    'a roomy window retains unmentioned identities and stage review evidence',
    () {
      final result = buildStoryboardContext(
        chapter: chapter,
        hints: const {'小雨': '林雨', '阿苏': '苏雨'},
        stages: StoryStageState(
          current: const {'林雨': '青年', '苏雨': '中年'},
          references: const {'林雨': '童年', '苏雨': '少年'},
          pending: const {'苏雨'},
          jumpEvidence: '十年过去了',
        ),
        previousTail: '🌙前一段',
        previousWindow: true,
        fits: (_) => true,
      );
      expect(result['紧凑分镜正文'], contains('"阿苏":"苏雨"'));
      expect(result['已知身体阶段'], {'林雨': '青年', '苏雨': '中年'});
      expect(result['原声参考阶段'], {'林雨': '童年', '苏雨': '少年'});
      expect(result['前序主线变化待复核人物'], ['苏雨']);
      expect(result['前序主线变化证据（不属于本章）'], '十年过去了');
      expect(result['前段末尾（仅供衔接）'], '🌙前一段');
      expect(result.containsKey('前章末尾（仅供衔接）'), isFalse);
    },
  );

  test(
    'mandatory source is rejected instead of shortened to admit optional context',
    () {
      expect(
        () => buildStoryboardContext(
          chapter: chapter,
          hints: const {'小雨': '林雨'},
          stages: StoryStageState(),
          fits: (_) => false,
        ),
        throwsFormatException,
      );
      expect(chapter.text, '小雨说：“🌙又见面了。”');
    },
  );
}
