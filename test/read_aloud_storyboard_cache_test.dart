import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const text = '🌆夜幕降临。林雨说：“请进。”多年以后，她想起故乡。';
  NarrationRoles roles(int chapter, {String book = 'book', int base = 0}) =>
      NarrationRoles(
        book,
        'chapter-$chapter@$base',
        text,
        'engine',
        position: (chapter: chapter, base: base),
      )..enabled = true;
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Map<int, StoryPart> parts(NarrationRoles script, String stage) => {
    0: (kind: SpeechKind.thought, speaker: '林雨', stage: stage),
    script.source.units.length - 1: (
      kind: SpeechKind.dialogue,
      speaker: '林雨',
      stage: null,
    ),
  };

  test('scene result preserves local UTF-16 ranges and legacy replies', () {
    final script = roles(0);
    final count = script.source.units.length;
    final source = script.source;
    final original = List<StoryUnit>.of(source.units);
    final result = source.decodeResult(
      jsonEncode({
        'parts': [
          [1, 'thought', '林雨', '童年'],
        ],
        'scenes': [
          {'start': 1, 'end': count - 1, 'title': '夜色', 'time': '夜晚'},
          {'start': count, 'end': count, 'title': '往事', 'location': '故乡'},
        ],
      }),
    );
    expect(source.units, original);
    expect(result.scenes.map((scene) => (scene.start, scene.end)), [
      (0, count - 1),
      (count - 1, count),
    ]);
    expect(result.parts[0]?.kind, SpeechKind.thought);
    expect(source.decodeResult('{"parts":[]}').scenes, isEmpty);
    expect(() => result.parts.clear(), throwsUnsupportedError);
    expect(() => result.scenes.clear(), throwsUnsupportedError);
  });

  test(
    'scene ranges reject overlap, gaps, invalid labels and missing tail',
    () {
      final source = roles(0).source;
      final count = source.units.length;
      for (final scenes in [
        [
          {'start': 2, 'end': count, 'title': '缺首段'},
        ],
        [
          {'start': 1, 'end': count - 1, 'title': '缺尾段'},
        ],
        [
          {'start': 1, 'end': count, 'title': '重叠'},
          {'start': count, 'end': count, 'title': '重复'},
        ],
        [
          {'start': 1, 'end': count + 1, 'title': '越界'},
        ],
        [
          {'start': 1, 'end': count, 'title': ''},
        ],
        [
          {'start': 1, 'end': count, 'title': 3},
        ],
        [
          {'start': 1, 'end': count, 'title': '换行\n标题'},
        ],
      ]) {
        expect(
          () =>
              source.decodeResult(jsonEncode({'parts': [], 'scenes': scenes})),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'chapter cache stores ids, scene annotations and coordinates without body',
    () async {
      final script = roles(3);
      await script.storyboardCache.save(
        script.source,
        parts(script, '青年'),
        title: '第三章',
        scenes: [
          StoryScene(
            start: 0,
            end: script.source.units.length,
            title: '夜色',
            location: '门外',
          ),
        ],
      );
      final chapters = await StoryboardCache.chapters('book');
      final chapter = chapters.single;
      expect(chapter.chapterId, script.chapterId);
      expect(chapter.displayTitle, '第三章');
      expect(chapter.position, (chapter: 3, base: 0));
      expect(chapter.units, script.source.units);
      expect(chapter.scenes.single.location, '门外');
      expect(chapter.sourceFor(text)?.signature, script.source.signature);
      expect(chapter.sourceFor('不同正文'), isNull);
      expect(chapter.sourceFor(text.replaceFirst('夜幕', '朝阳')), isNull);
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefs.getKeys().single)!;
      expect(raw, isNot(contains('夜幕降临')));
      expect(jsonDecode(raw).containsKey('text'), isFalse);
      expect(jsonDecode(raw).containsKey('body'), isFalse);
    },
  );

  test(
    'coordinate restore rejects surrogate splits and overlapping source',
    () {
      expect(
        () => StoryboardSource.fromUnits('🌆门', [
          (start: 1, end: 3, suggestion: null),
        ]),
        throwsFormatException,
      );
      expect(
        () => StoryboardSource.fromUnits('🌆门', [
          (start: 0, end: 1, suggestion: null),
        ]),
        throwsFormatException,
      );
      expect(
        () => StoryboardSource.fromUnits('门外', [
          (start: 0, end: 2, suggestion: null),
          (start: 1, end: 2, suggestion: null),
        ]),
        throwsFormatException,
      );
    },
  );

  test(
    'book chapter list stays ordered by original chapter and section base',
    () async {
      for (final (chapter, base) in [(8, 0), (2, 50), (2, 0), (4, 0)]) {
        final script = roles(chapter, base: base);
        await script.storyboardCache.save(script.source, parts(script, '青年'));
      }
      final other = roles(0, book: 'other');
      await other.storyboardCache.save(other.source, parts(other, '老年'));
      final chapters = await StoryboardCache.chapters('book');
      expect(chapters.map((chapter) => chapter.position), [
        (chapter: 2, base: 0),
        (chapter: 2, base: 50),
        (chapter: 4, base: 0),
        (chapter: 8, base: 0),
      ]);
      expect(await StoryboardCache.chapters('absent'), isEmpty);
    },
  );

  test(
    'legacy chapters remain browsable and one corrupt cache is isolated',
    () async {
      final script = roles(1);
      await script.storyboardCache.save(script.source, parts(script, '童年'));
      final prefs = await SharedPreferences.getInstance();
      final key = prefs.getKeys().single;
      final old = jsonDecode(prefs.getString(key)!) as Map;
      for (final name in ['chapterId', 'title', 'units', 'scenes']) {
        old.remove(name);
      }
      await prefs.setString(key, jsonEncode(old));
      final prefix = 'tts_board_v1_${sha256.convert(utf8.encode('book'))}_';
      await prefs.setString('${prefix}broken-json', '{');
      await prefs.setString(
        '${prefix}broken-row',
        jsonEncode({
          ...old,
          'parts': [
            [1, 'unknown', '角色'],
          ],
        }),
      );
      final chapter = (await StoryboardCache.chapters('book')).single;
      expect(chapter.chapterId, isNull);
      expect(chapter.units, isEmpty);
      expect(chapter.sourceFor(text), isNull);
      expect(chapter.parts, parts(script, '童年'));
      expect(chapter.displayTitle, '第 2 章');
      final restored = roles(1);
      await restored.reloadStoryboard();
      expect(restored.storyboard, parts(script, '童年'));
    },
  );

  test(
    'selected deletion is persistent, idempotent and isolated by book',
    () async {
      final first = roles(0),
          second = roles(1),
          other = roles(0, book: 'other');
      for (final script in [first, second, other]) {
        await script.storyboardCache.save(script.source, parts(script, '童年'));
      }
      final chapters = await StoryboardCache.chapters('book');
      final id = chapters.first.cacheId;
      expect(await StoryboardCache.clearChapters('book', [id, id]), 1);
      await (await SharedPreferences.getInstance()).reload();
      expect(
        (await StoryboardCache.chapters(
          'book',
        )).map((chapter) => chapter.chapterId),
        [second.chapterId],
      );
      expect(await StoryboardCache.chapters('other'), hasLength(1));
      expect(await StoryboardCache.clearChapters('book', [id]), 0);
      final foreign = (await StoryboardCache.chapters('other')).single.cacheId;
      await expectLater(
        StoryboardCache.clearChapters('book', [chapters.last.cacheId, foreign]),
        throwsArgumentError,
      );
      expect(await StoryboardCache.chapters('book'), hasLength(1));
      expect(await StoryboardCache.chapters('other'), hasLength(1));
    },
  );

  test('selected legacy cache can be deleted without a chapter id', () async {
    final script = roles(1);
    await script.storyboardCache.save(script.source, parts(script, '童年'));
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getKeys().single;
    final legacy = jsonDecode(prefs.getString(key)!) as Map
      ..remove('chapterId')
      ..remove('units');
    await prefs.setString(key, jsonEncode(legacy));
    final chapter = (await StoryboardCache.chapters('book')).single;
    expect(chapter.chapterId, isNull);
    expect(await StoryboardCache.clearChapters('book', [chapter.cacheId]), 1);
    await prefs.reload();
    expect(await StoryboardCache.chapters('book'), isEmpty);
  });

  test(
    'partial deletion continues, reports failures and reloads durable rows',
    () async {
      for (final index in [0, 1, 2]) {
        final script = roles(index);
        await script.storyboardCache.save(script.source, parts(script, '童年'));
      }
      final prefs = await SharedPreferences.getInstance();
      final chapters = await StoryboardCache.chapters('book');
      final failed = chapters[1].cacheId;
      final original = SharedPreferencesStorePlatform.instance;
      SharedPreferencesStorePlatform.instance = _SelectiveRemoveFailure({
        for (final key in prefs.getKeys()) 'flutter.$key': prefs.get(key)!,
      }, 'flutter.$failed');
      addTearDown(() => SharedPreferencesStorePlatform.instance = original);
      await expectLater(
        StoryboardCache.clearChapters(
          'book',
          chapters.map((chapter) => chapter.cacheId),
        ),
        throwsA(
          isA<StoryboardCacheDeleteException>()
              .having((error) => error.deletedCacheIds.length, 'deleted', 2)
              .having((error) => error.failedCacheIds, 'failed', {failed}),
        ),
      );
      expect(
        (await StoryboardCache.chapters(
          'book',
        )).map((chapter) => chapter.cacheId),
        [failed],
      );
      await prefs.reload();
      expect(prefs.getKeys(), {failed});
    },
  );

  test(
    'deleting a jump recomputes later stage evidence without deleting it',
    () async {
      const body = '小雨今年十岁。\n小雨说：“走吧。”\n十年过去，小雨已满二十岁。';
      final scripts = [
        for (var index = 0; index < 3; index++)
          NarrationRoles(
            'stages',
            'c$index',
            body,
            'engine',
            position: (chapter: index, base: 0),
          )..enabled = true,
      ];
      for (var index = 0; index < scripts.length; index++) {
        final script = scripts[index];
        final result = script.source.decodeResult(
          jsonEncode({
            'parts': [
              for (final (i, unit) in script.source.units.indexed)
                if (unit.suggestion != null) [i + 1, 'dialogue', '小雨'],
            ],
            'voiceFacts': {
              'protocol': 'maturity2',
              'j': [
                if (index == 1) ['P3', 'P3', '十年过去'],
              ],
              'g': [],
              'u': [],
              'a': [
                if (index != 1)
                  index == 0
                      ? ['小雨', 'c', 'P1', '今年十岁']
                      : ['小雨', 'y', 'P3', '已满二十岁'],
              ],
            },
          }),
          knownNames: {'小雨'},
        );
        await script.storyboardCache.save(
          script.source,
          result.parts,
          stageEvidence: result.stageEvidence,
        );
      }
      final current = scripts.last;
      await current.reloadStoryboard();
      expect(current.stageAt(0), '青年');
      final before = await StoryboardCache.chapters('stages');
      await StoryboardCache.clearChapters('stages', [before[1].cacheId]);
      await current.reloadStoryboard();
      expect(current.stageAt(0), '童年');
      final after = await StoryboardCache.chapters('stages');
      expect(after.map((chapter) => chapter.chapterId), ['c0', 'c2']);
      expect(after.last.stageEvidence, isNotNull);
      final observation = StoryboardCache.timeline(
        after,
      ).singleWhere((event) => event.chapter.chapterId == 'c2');
      expect(observation.accepted, isTrue);
      expect(observation.stage, '青年');
      expect(observation.reason, '年龄事实已记录，单独观察不改变主线阶段');
      final context = await current.storyboardCache.stageContext(
        current.source,
      );
      expect(context.opening.pending, isEmpty);
      expect(context.resolution!.changes, isEmpty);
      expect(context.resolution!.state.current['小雨'], '童年');
    },
  );

  test(
    'timeline resolves aliases, ignores temporary roles and removes repeated stages',
    () async {
      for (final (index, name, stage) in [
        (5, '林雨', '青年'),
        (0, '小雨', '童年'),
        (2, '林雨', '童年'),
        (8, '林雨', '中年'),
      ]) {
        final script = roles(index);
        await script.storyboardCache.save(script.source, {
          0: (kind: SpeechKind.thought, speaker: name, stage: stage),
          1: (kind: SpeechKind.temporary, speaker: '客人', stage: '老年'),
          2: (kind: SpeechKind.narrator, speaker: '旁白', stage: '老年'),
        });
      }
      final timeline = StoryboardCache.timeline(
        (await StoryboardCache.chapters('book')).reversed.toList(),
        canonical: (name) => name == '小雨' ? '林雨' : name,
      );
      expect(timeline.map((event) => (event.speaker, event.stage)), [
        ('林雨', '童年'),
        ('林雨', '青年'),
        ('林雨', '中年'),
      ]);
      expect(timeline.map((event) => event.chapter.position.chapter), [
        0,
        5,
        8,
      ]);
      expect(timeline.first.offset, 0);
    },
  );

  test(
    'replacement updates timeline and invalid writes preserve valid cache',
    () async {
      final script = roles(0);
      await script.storyboardCache.save(script.source, parts(script, '童年'));
      await script.storyboardCache.save(script.source, parts(script, '青年'));
      expect(
        StoryboardCache.timeline(
          await StoryboardCache.chapters('book'),
        ).single.stage,
        '青年',
      );
      await expectLater(
        script.storyboardCache.save(
          script.source,
          parts(script, '老年'),
          scenes: [const StoryScene(start: 1, end: 2, title: '缺首段')],
        ),
        throwsFormatException,
      );
      expect(
        StoryboardCache.timeline(
          await StoryboardCache.chapters('book'),
        ).single.stage,
        '青年',
      );
    },
  );

  test(
    'staged voice preference defaults on and persists per book across engines',
    () async {
      final script = roles(0)..useStoryboard(parts(roles(0), '童年'));
      script.profiles['林雨'] = '女';
      script.autoAssign({'automatic': '女声'});
      script.stageVoices['林雨'] = {'童年': 'child'};
      expect(script.stagedVoices, isTrue);
      expect(script.voiceAt(0), 'child');
      final draft = script.draft()..stagedVoices = false;
      expect(draft.voiceAt(0), 'automatic');
      expect(draft.allVoices, isNot(contains('child')));
      expect(draft.stageVoices['林雨']?['童年'], 'child');
      expect(script.stagedVoices, isTrue);
      await draft.save();
      final sameBook = NarrationRoles('book', 'next', text, 'other');
      await sameBook.load();
      expect(sameBook.stagedVoices, isFalse);
      final other = roles(0, book: 'other');
      await other.load();
      expect(other.stagedVoices, isTrue);
      draft.bindVoice('林雨', 'manual');
      draft.stagedVoices = true;
      expect(draft.voiceAt(0), 'manual');
    },
  );

  test(
    'all source units can be corrected and restoring reverts narrator to auto',
    () async {
      final script = roles(0);
      expect(script.source.units.first.start, 0);
      script.correctStoryboardUnit(0, '林雨');
      expect(script.lines.first.start, 0);
      expect(script.manual[0], '林雨');
      expect(script.segment(0, text.length).line, 0);
      final generated = parts(script, '青年');
      script.useStoryboard(generated);
      expect(script.speaker(0), '林雨');
      script.correctStoryboardUnit(0, '旁白');
      expect(script.voiceAt(0), isNull);
      await script.save();
      final reloaded = roles(0);
      await reloaded.load();
      expect(reloaded.lines.first.start, 0);
      expect(reloaded.manual[0], '旁白');
      final draft = reloaded.draft();
      expect(draft.lines.first.start, 0);
      expect(draft.manual[0], '旁白');
      draft.correctStoryboardUnit(0, null);
      expect(draft.lines.first.start, isNot(0));
      expect(draft.manual, isEmpty);
      expect(reloaded.manual[0], '旁白');
      expect(() => script.correctStoryboardUnit(-1, '林雨'), throwsRangeError);
      expect(
        () => script.correctStoryboardUnit(0, 'bad\nname'),
        throwsFormatException,
      );
    },
  );
}

class _SelectiveRemoveFailure extends InMemorySharedPreferencesStore {
  _SelectiveRemoveFailure(super.data, this.failedKey) : super.withData();
  final String failedKey;

  @override
  Future<bool> remove(String key) async =>
      key == failedKey ? false : super.remove(key);
}
