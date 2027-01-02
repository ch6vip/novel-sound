import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/story_performance.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'a saved direction reaches the correct cue and the HTTP request only',
    () async {
      const text = '雨落下。\n“等等！”';
      final roles = NarrationRoles('book', 'c1', text, 'voice')..enabled = true;
      final source = roles.source;
      final i = source.units.indexWhere((u) => u.start == text.indexOf('“'));
      expect(i, greaterThan(0));
      final result = source.decodeResult(
        jsonEncode({
          'parts': [
            [i + 1, 'dialogue', '小雨'],
          ],
          'scenes': [
            {
              'start': 1,
              'end': source.units.length,
              'title': '门外',
              'time': '夜间',
            },
          ],
          'performances': [
            {
              'unit': i + 1,
              'emotion': '紧张',
              'styleTags': ['急切', '低声', '低声'],
              'performanceInstruction': '压低"声音"&轻读',
              'emotionIntensity': 0.8,
            },
          ],
        }),
      );
      await roles.storyboardCache.save(
        source,
        result.parts,
        scenes: result.scenes,
        performances: result.performances,
      );
      await roles.reloadStoryboard();
      final draft = roles.draft();
      final cue = draft.expressionAt(text.indexOf('等'));
      expect(cue['sceneContext'], '门外 · 夜间');
      expect(cue['sceneTitle'], '门外');
      expect(cue['roleName'], '小雨');
      expect(draft.expressionAt(0)['roleName'], '旁白');
      expect(cue['styleTags'], '急切,低声');
      expect(draft.expressionAt(0).containsKey('emotion'), isFalse);
      expect(draft.expressionAt(text.length), isEmpty);
      const rule = LegadoHttpTtsRule(
        id: 'v',
        name: 'v',
        urlRule:
            'https://example.org/tts,{"method":"POST","contentType":"application/json","body":{"text":"{{speakText}}","voice":"{{currentEmotionTag}}","instruction":"{{performanceInstruction}}","style":"{{styleTags}}","emotion":"{{emotion}}","scene":"{{sceneContext}}"}}',
        emotions: [HttpTtsOption('tense', '紧张'), HttpTtsOption('calm', '平静')],
      );
      final applied = rule.forExpression(cue);
      final request = LegadoHttpTtsSynthesizer.prepareRequest(
        rule: applied,
        text: '等等！',
        rate: 1,
      );
      final fields = jsonDecode(
        utf8.decode(base64Decode(request['body'] as String)),
      );
      expect(fields['instruction'], cue['performanceInstruction']);
      expect(fields['voice'], 'tense');
      expect(fields['scene'], cue['sceneContext']);
      expect(fields['style'], cue['styleTags']);
      expect(fields['text'], '等等！');
      expect(rule.activeEmotion, isNull);
      expect(applied.toJson().toString(), isNot(contains('压低')));
      final manual = rule
          .copyWith(selectedEmotionTag: 'calm')
          .forExpression(cue);
      expect(manual.expression['emotion'], '平静');
      expect(manual.activeEmotion!.id, 'calm');
      expect(
        LegadoHttpTtsCache.key(applied, '等等！', 1),
        isNot(
          LegadoHttpTtsCache.key(
            rule.forExpression({...cue, 'performanceInstruction': '加速'}),
            '等等！',
            1,
          ),
        ),
      );
      draft.enabled = false;
      expect(draft.expressionAt(text.indexOf('等')), isEmpty);
      await StoryboardCache.clearBook('book');
      await roles.reloadStoryboard();
      expect(roles.expressionAt(text.indexOf('等')), isEmpty);
    },
  );
  test(
    'undeclared directions are omitted and numeric strength is JSON-safe',
    () {
      const rule = LegadoHttpTtsRule(
        id: 'v',
        name: 'v',
        urlRule: 'https://example.org/?q={{speakText}}',
      );
      expect(rule.forExpression({'sceneContext': 'unknown'}), same(rule));
      final template = rule.copyWith(
        urlRule: 'https://example.org/?q={{speakText}}&e={{emotionIntensity}}',
      );
      String body(LegadoHttpTtsRule r) => r.expandBody(
        '{"e":{{emotionIntensity}}}',
        contentType: 'application/json',
        text: 'a',
        rate: 1,
      );
      expect(jsonDecode(body(template))['e'], isNull);
      expect(
        jsonDecode(
          body(template.forExpression({'emotionIntensity': '0.65'})),
        )['e'],
        .65,
      );
    },
  );
  group('optional performance cues', () {
    test(
      'ignore invalid containers and unit numbers without shifting cues',
      () {
        for (final raw in [null, 'invalid', 1, <String, Object>{}]) {
          expect(StoryPerformance.decodeOptional(raw, 3), isEmpty);
        }
        final rows = [
          null,
          false,
          ['invalid'],
          {'unit': '1', 'emotion': '错误'},
          {'unit': 1.0, 'emotion': '错误'},
          {'unit': true, 'emotion': '错误'},
          {'unit': 0, 'emotion': '错误'},
          {'unit': -1, 'emotion': '错误'},
          {'unit': 4, 'emotion': '错误'},
          {'emotion': '错误'},
          {'unit': 3, 'emotion': '平静'},
          {'unit': 1, 'emotion': '紧张'},
        ];
        final result = StoryPerformance.decodeOptional(rows, 3);
        expect(result.keys, unorderedEquals([0, 2]));
        expect(result[0]!.emotion, '紧张');
        expect(result[2]!.emotion, '平静');
        expect(StoryPerformance.decodeOptional(rows, 0), isEmpty);
        expect(StoryPerformance.decodeOptional(rows, -1), isEmpty);
      },
    );

    test(
      'preserve independent fields and valid style tags from malformed rows',
      () {
        final result = StoryPerformance.decodeOptional([
          {
            'unit': 1,
            'performanceInstruction': '  压低声音  ',
            'emotion': '紧张',
            'emotionIntensity': double.nan,
            'styleTags': [
              '低声',
              2,
              'a\nb',
              '低声',
              List.filled(25, '长').join(),
              '轻柔',
              '急促',
              '认真',
              '迟疑',
              '沉重',
              '额外标签',
            ],
            'sceneContext': {'invalid': true},
          },
          {
            'unit': 2,
            'performanceInstruction': List.filled(161, '长').join(),
            'emotion': '不安全\x7f',
            'emotionIntensity': 0.4,
            'styleTags': '低声',
            'sceneContext': '  雨夜  ',
          },
          {
            'unit': 3,
            'performanceInstruction': '\x00',
            'emotionIntensity': double.infinity,
            'styleTags': [null, '\n'],
          },
        ], 3);
        expect(result.keys, unorderedEquals([0, 1]));
        expect(result[0]!.instruction, '压低声音');
        expect(result[0]!.emotion, '紧张');
        expect(result[0]!.intensity, isNull);
        expect(result[0]!.styles, ['低声', '轻柔', '急促', '认真', '迟疑', '沉重']);
        expect(result[0]!.context, isEmpty);
        expect(result[1]!.instruction, isEmpty);
        expect(result[1]!.emotion, isEmpty);
        expect(result[1]!.styles, isEmpty);
        expect(result[1]!.intensity, 0.4);
        expect(result[1]!.context, '雨夜');
        final restored = StoryPerformance.decode([
          for (final entry in result.entries) entry.value.toJson(entry.key),
        ], 3);
        expect(restored[0]!.toJson(0), result[0]!.toJson(0));
        expect(restored[1]!.toJson(1), result[1]!.toJson(1));
        expect(() => result.clear(), throwsUnsupportedError);
        expect(() => result[0]!.styles.add('额外'), throwsUnsupportedError);
      },
    );

    test('remove every duplicate unit even when a preceding cue is empty', () {
      final result = StoryPerformance.decodeOptional([
        {'unit': 1, 'emotion': '紧张'},
        {'unit': 2, 'emotion': 42},
        {'unit': 1, 'emotion': '平静'},
        {'unit': 2, 'emotion': '悲伤'},
        {'unit': 1, 'emotion': '喜悦'},
        {'unit': '3', 'emotion': '错误'},
        {'unit': 3, 'emotion': '平静'},
      ], 3);
      expect(result.keys, [2]);
      expect(result[2]!.emotion, '平静');
    });

    test(
      'drop each invalid strength without discarding other valid fields',
      () {
        for (final level in [
          -0.1,
          1.1,
          double.nan,
          double.infinity,
          '0.5',
          true,
        ]) {
          final cue = StoryPerformance.decodeOptional([
            {'unit': 1, 'emotion': '紧张', 'emotionIntensity': level},
          ], 1)[0]!;
          expect(cue.emotion, '紧张');
          expect(cue.intensity, isNull);
        }
        for (final level in [0, 0.5, 1]) {
          expect(
            StoryPerformance.decodeOptional([
              {'unit': 1, 'emotionIntensity': level},
            ], 1)[0]!.intensity,
            level.toDouble(),
          );
        }
      },
    );

    test(
      'sanitized model cues survive storage and reach the actual HTTP fields',
      () async {
        const text = '雨落下。\n“快走！”\n“等等！”';
        final roles = NarrationRoles('optional-book', 'c1', text, 'voice')
          ..enabled = true;
        final source = roles.source;
        final first = source.units.indexWhere(
          (u) => u.start == text.indexOf('“'),
        );
        final second = source.units.indexWhere(
          (u) => u.start == text.lastIndexOf('“'),
        );
        expect(first, greaterThanOrEqualTo(0));
        expect(second, greaterThan(first));
        final result = source.decodeResult(
          jsonEncode({
            'parts': [
              [first + 1, 'dialogue', '小雨'],
              [second + 1, 'dialogue', '小风'],
            ],
            'performances': [
              'invalid row',
              {
                'unit': first + 1,
                'performanceInstruction': '压低"声音"&快读',
                'sceneContext': '雨夜街口',
                'emotion': '紧张',
                'emotionIntensity': 2,
                'styleTags': ['低声', 17, 'a\nb'],
              },
              {'unit': second + 1, 'emotion': '平静'},
            ],
          }),
        );
        expect(result.parts[first]!.speaker, '小雨');
        expect(result.performances.keys, unorderedEquals([first, second]));
        await roles.storyboardCache.save(
          source,
          result.parts,
          performances: result.performances,
        );
        await roles.reloadStoryboard();
        final cue = roles.expressionAt(text.indexOf('快'));
        expect(cue['roleName'], '小雨');
        expect(cue['performanceInstruction'], '压低"声音"&快读');
        expect(cue['styleTags'], '低声');
        expect(cue.containsKey('emotionIntensity'), isFalse);
        expect(roles.expressionAt(text.indexOf('等'))['emotion'], '平静');
        final rule = LegadoHttpTtsRule(
          id: 'optional',
          name: 'optional',
          urlRule:
              'https://example.org/tts,${jsonEncode({'method': 'POST', 'contentType': 'application/json', 'body': '{"text":"{{speakText}}","voice":"{{currentEmotionTag}}","instruction":"{{performanceInstruction}}","style":"{{styleTags}}","scene":"{{sceneContext}}","strength":{{emotionIntensity}}}'})}',
          emotions: const [HttpTtsOption('tense', '紧张')],
        );
        final request = LegadoHttpTtsSynthesizer.prepareRequest(
          rule: rule.forExpression(cue),
          text: '快走！',
          rate: 1,
        );
        final fields = jsonDecode(
          utf8.decode(base64Decode(request['body'] as String)),
        );
        expect(fields, {
          'text': '快走！',
          'voice': 'tense',
          'instruction': '压低"声音"&快读',
          'style': '低声',
          'scene': '雨夜街口',
          'strength': null,
        });
        expect(rule.activeEmotion, isNull);
        expect(rule.expression, isEmpty);
      },
    );
  });
  test('reject invalid cues without replacing the saved chapter', () {
    for (final invalid in [
      [
        {'unit': 0},
      ],
      [
        {'unit': 2},
      ],
      [
        {'unit': 1, 'emotionIntensity': 2},
      ],
      [
        {
          'unit': 1,
          'styleTags': ['a\nb'],
        },
      ],
      [
        {'unit': 1},
        {'unit': 1},
      ],
    ]) {
      expect(() => StoryPerformance.decode(invalid, 1), throwsFormatException);
    }
  });
}
