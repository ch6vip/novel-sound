import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/reader_content_config.dart';
import 'package:fqapp/services/storyboard_dialogue.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  NarrationRoles roles(String body) =>
      NarrationRoles('book', 'chapter', body, 'engine')..enabled = true;
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'opening the reader is independent of an unfinished voice dictionary lookup',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const key = 'assets/reader/chinese/t2s.txt';
      ByteData table(String text) => ByteData.sublistView(utf8.encode(text));
      final pending = Completer<ByteData?>();
      final started = Completer<void>();
      ReaderChineseConverter.resetForTest();
      rootBundle.evict(key);
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final path = utf8.decode(
          message!.buffer.asUint8List(
            message.offsetInBytes,
            message.lengthInBytes,
          ),
        );
        if (path == key && !started.isCompleted) {
          started.complete();
          return pending.future;
        }
        return table(path == key ? '雲=云' : '云=雲');
      });
      final warmup = NarrationRoles.prepareNames();
      try {
        await started.future.timeout(const Duration(seconds: 3));
        await ReaderChineseConverter.load().timeout(const Duration(seconds: 3));
        expect(pending.isCompleted, isFalse);
        expect(ReaderChineseConverter.convert('林雲', 1), '林云');
        expect(ReaderChineseConverter.convert('林云', 2), '林雲');
      } finally {
        pending.complete(table('雲=云'));
        await warmup;
        messenger.setMockMessageHandler('flutter/assets', null);
        rootBundle.evict(key);
        rootBundle.evict('assets/reader/chinese/s2t.txt');
        ReaderChineseConverter.resetForTest();
      }
    },
  );
  test('possessives stay in a turn and speech tags close the turn', () {
    const text =
        "'It was James' idea,' she said.\n"
        "‘We walked near James’ Palace,’ she said.\n"
        "'Yes' he said. 'Thanks' she replied.";
    expect(roles(text).lines.map((l) => text.substring(l.start, l.end)), [
      "'It was James' idea,'",
      '‘We walked near James’ Palace,’',
      "'Yes'",
      "'Thanks'",
    ]);
  });
  test('dash turns need two speech anchors and exclude editorial credits', () {
    const text = '林雨说：\n——你好。\n——好久不见。\n她问道：\n——你怎么看？\n——作者有话说。';
    final r = roles(text);
    expect(r.lines.map((l) => text.substring(l.start, l.end)), [
      '你好。',
      '好久不见。',
      '你怎么看？',
    ]);
    expect(roles('——前言。\n——作者按。').lines, isEmpty);
    expect(
      roles("'You came back,' she whispered.").source.needsPreviousChapter(''),
      isTrue,
    );
    expect(
      roles("Alice's hat was white.").source.needsPreviousChapter(''),
      isFalse,
    );
    expect(roles('他口中的‘约定’很重要。').lines, hasLength(1));
  });
  test(
    'continued speech, single quotes and apostrophes stay in source coordinates',
    () {
      const text =
          "林雨说：“你先走。\n“我随后就来！”\nIt's Alice's turn. 'Don't wait,' she said.\n‘It’s late.’";
      final r = roles(text);
      expect(r.lines.map((l) => text.substring(l.start, l.end)), [
        '“你先走。',
        '“我随后就来！”',
        "'Don't wait,'",
        '‘It’s late.’',
      ]);
      expect(r.speaker(0), '林雨');
      expect(r.speaker(1), '林雨');
      expect(r.lines[2].start, text.indexOf("'Don"));
      expect(roles("I'd read James' notes.").lines, isEmpty);
      expect(roles("“还没有结束\n新的段落").lines, isEmpty);
    },
  );
  test('a new turn keeps the original IDs of earlier saved boards', () async {
    const text = "'Wait,' she said.\n林雨说：“好。”";
    final legacy = StoryboardSource(
      text,
      storyboardDialogues(text, legacy: true),
    );
    final r = roles(text);
    expect(legacy.signature, isNot(r.generationSource.signature));
    final i = legacy.units.indexWhere((u) => u.suggestion != null);
    await r.storyboardCache.save(legacy, {
      i: (kind: SpeechKind.dialogue, speaker: '林雨', stage: null),
    });
    await r.reloadStoryboard();
    expect(r.source.signature, legacy.signature);
    r.correctStoryboardUnit(i, '苏雨');
    await r.save();
    final reopened = roles(text);
    await reopened.load();
    expect(reopened.speaker(0), '苏雨');
    final updated = reopened.generationSource;
    await reopened.storyboardCache.save(updated, {});
    await reopened.reloadStoryboard();
    expect(reopened.speaker(1), '苏雨');
    expect(reopened.speaker(0), NarrationRoles.fallback);
  });
  test(
    'only unique names or aliases inherit a voice and normalized guests stay separate',
    () async {
      await ReaderChineseConverter.load();
      final r = roles('“去哪儿？”\n“回家。”');
      r.bindVoice('林云', 'voice-a');
      r.bindVoice('José', 'voice-c');
      expect(r.canonical('Jose\u0301'), 'José');
      r.bindVoice('ユキ', 'voice-d');
      expect(r.canonical('ﾕｷ'), 'ユキ');
      r.setIdentity('林云', 'Cloud', '');
      r.useStoryboard({
        0: (kind: SpeechKind.dialogue, speaker: '林雲', stage: null),
        1: (kind: SpeechKind.temporary, speaker: 'ＣＬＯＵＤ', stage: null),
      });
      expect(r.speaker(0), '林云');
      expect(r.voiceAt(0), 'voice-a');
      expect(r.canonical('ＣＬＯＵＤ'), '林云');
      expect(r.voiceAt(1), isNull);
      r.bindVoice('林雲', 'voice-b');
      expect(r.voiceAt(0), 'voice-b');
      r.setIdentity('乙', 'cloud', '');
      expect(r.canonical('ＣＬＯＵＤ'), 'ＣＬＯＵＤ');
      expect(r.canonical('Cloud'), '林云');
      expect(r.canonical('cloud'), '乙');
      r.manual[0] = '乙';
      expect(r.speaker(0), '乙');
    },
  );
  test(
    'engine script capability dependencies survive export and filter each cue',
    () {
      const r = LegadoHttpTtsRule(
        id: 's',
        name: 's',
        urlRule: 'https://example.org',
        script: 'function synthesize(){}',
        capabilities: [
          'emotion_intensity@1',
          'performance_instruction',
          'future_field',
        ],
      );
      final rule = LegadoHttpTtsRule.fromJson(r.toJson());
      expect(rule.performanceFields, {
        'emotionIntensity',
        'emotion',
        'performanceInstruction',
        'sceneContext',
      });
      final selected = rule.forExpression({
        'emotion': '紧张',
        'emotionIntensity': '0.7',
        'styleTags': '快',
        'sceneTitle': '夜',
        'roleName': '甲',
      });
      expect(selected.expression, {
        'emotion': '紧张',
        'emotionIntensity': '0.7',
        'sceneTitle': '夜',
        'roleName': '甲',
      });
      expect(selected.toJson().containsKey('expression'), isFalse);
    },
  );
  test(
    'mapped emotion never guesses a shared tag or overrides a manual choice',
    () {
      const r = LegadoHttpTtsRule(
        id: 'a',
        name: 'a',
        urlRule: 'https://example.org/?q={{speakText}}&e={{currentEmotionTag}}',
        emotions: [
          HttpTtsOption('tense', '紧张', tags: ['tension', 'high']),
          HttpTtsOption('happy', '开心', tags: ['high']),
        ],
      );
      expect(r.performanceFields, {'emotion'});
      expect(
        r.forExpression({'emotion': 'Tension'}).activeEmotion?.id,
        'tense',
      );
      expect(r.forExpression({'emotion': 'high'}).activeEmotion, isNull);
      expect(
        r
            .copyWith(selectedEmotionTag: 'happy')
            .forExpression({'emotion': 'Tension'})
            .activeEmotion
            ?.name,
        '开心',
      );
    },
  );
}
