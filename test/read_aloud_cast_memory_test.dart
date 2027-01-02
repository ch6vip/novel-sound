import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:fqapp/services/system_tts_voice_binding.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  NarrationRoles roles(int chapter, String text) => NarrationRoles(
    'cast-memory',
    'c$chapter',
    text,
    'engine',
    position: (chapter: chapter, base: 0),
  )..enabled = true;
  Future<void> save(
    NarrationRoles script,
    String response, {
    Map<String, StoryIdentityState>? identityStates,
  }) async {
    final result = script.generationSource.decodeResult(
      response,
      performanceFields: const {},
    );
    await script.storyboardCache.save(
      result.source ?? script.generationSource,
      result.parts,
      scenes: result.scenes,
      stageEvidence: result.stageEvidence,
      performances: result.performances,
      speakerProfiles: result.speakerProfiles,
      aliasHints: result.aliasHints,
      identityStates: identityStates,
    );
    await script.reloadStoryboard();
  }

  test(
    'ambiguous cross-chapter aliases cannot borrow a voice and deleted evidence retracts the ambiguity',
    () async {
      final first = roles(0, '林雨又名小雨。\n“你好。”');
      await save(first, 'R [["R1","林雨"]]\nA\nD1|R1\nL [["R1","小雨","林雨又名小雨"]]');
      first.applyCastingChoices({
        first.castingTargets.single.key: const ReadAloudVoiceChoice(
          'first-auto',
          .9,
        ),
      });
      await first.save();
      final second = roles(1, '苏雨又名小雨。\n“再见。”');
      await second.load();
      await save(second, 'R [["R1","苏雨"]]\nA\nD1|R1\nL [["R1","小雨","苏雨又名小雨"]]');
      second.applyCastingChoices({
        second.castingTargets
            .singleWhere((target) => target.key.name == '苏雨')
            .key: const ReadAloudVoiceChoice(
          'second-auto',
          .9,
        ),
      });
      await second.save();
      final current = roles(2, '小雨说：“我来了。”');
      await current.load();
      expect(current.speakerHints['小雨'], isNot(anyOf('林雨', '苏雨')));
      expect(current.canonical('小雨'), '小雨');
      expect(current.roleVoice('小雨'), isNull);
      expect(current.voices['林雨'], 'first-auto');
      expect(current.voices['苏雨'], 'second-auto');
      final removed = (await StoryboardCache.chapters(
        first.bookId,
      )).singleWhere((chapter) => chapter.chapterId == second.chapterId);
      await StoryboardCache.clearChapters(first.bookId, [removed.cacheId]);
      await current.reloadStoryboard();
      expect(current.speakerHints['小雨'], '林雨');
      expect(current.canonical('小雨'), '林雨');
      expect(current.roleVoice('林雨'), 'first-auto');
      expect(current.voices['苏雨'], isNull);
      await current.save();
      final reopened = roles(2, current.text);
      await reopened.load();
      expect(reopened.speakerHints['小雨'], '林雨');
      expect(reopened.roleVoice('林雨'), 'first-auto');
    },
  );

  test(
    'a mentioned alias survives a crowded roster and recent identities precede older history',
    () async {
      final crowded = roles(0, '旧称149说：“你好。”');
      for (var i = 0; i < 150; i++) {
        crowded.setIdentity('人物$i', '旧称$i', '');
      }
      expect(crowded.speakerHints, hasLength(120));
      expect(crowded.speakerHints['旧称149'], '人物149');
      final first = roles(0, '“你好。”');
      await save(first, 'R [["R1","旧人物"]]\nA\nD1|R1');
      final recent = roles(1, '“再见。”');
      await save(recent, 'R [["R1","新人物"]]\nA\nD1|R1');
      final later = roles(2, '门外没有动静。');
      await later.load();
      final names = later.speakerHints.keys.toList();
      expect(names.indexOf('新人物'), lessThan(names.indexOf('旧人物')));
      expect(later.draft().speakerHints, later.speakerHints);
    },
  );

  test(
    'pending memory includes chapter twelve and expires at thirteen',
    () async {
      final first = roles(0, '林雨又名小雨。她今年二十岁。\n“你好。”');
      await save(
        first,
        'R [["R1","林雨"]]\nA\nD1|R1\nP [["R1","f","y","她今年","二十岁"]]\nL [["R1","小雨","林雨又名小雨"]]',
        identityStates: {'林雨': StoryIdentityState.pending},
      );
      first.applyCastingChoices({
        first.castingTargets.single.key: const ReadAloudVoiceChoice('auto', .9),
      });
      await first.save();
      final twelve = roles(12, '门外没有动静。');
      await twelve.load();
      expect(twelve.cast, contains('林雨'));
      expect(twelve.speakerHints['小雨'], '林雨');
      expect(twelve.profileLabel('林雨'), '女 · 青年');
      final thirteen = roles(13, '门外没有动静。');
      await thirteen.load();
      expect(thirteen.cast, isNot(contains('林雨')));
      expect(thirteen.speakerHints.keys, isNot(contains('小雨')));
      expect(thirteen.castingProfiles, isNot(contains('林雨')));
      expect(thirteen.allVoices, isNot(contains('auto')));
      expect(thirteen.voices['林雨'], 'auto');
      await thirteen.draft().save();
      final revisited = roles(0, first.text);
      await revisited.load();
      expect(revisited.voices['林雨'], 'auto');
      expect(revisited.allVoices, contains('auto'));
      expect(revisited.cast, contains('林雨'));
    },
  );

  test('new R identities stay stable beyond the pending window', () async {
    final first = roles(0, '“你好。”');
    await save(first, 'R [["R1","林雨"]]\nA\nD1|R1');
    final chapter = (await StoryboardCache.chapters(first.bookId)).single;
    expect(chapter.identityState('林雨'), StoryIdentityState.stable);
    expect(() => chapter.identityStates.clear(), throwsUnsupportedError);
    final later = roles(50, '门外没有动静。');
    await later.load();
    expect(later.cast, contains('林雨'));
  });

  for (final pending in [true, false]) {
    test(
      '${pending ? 'expired pending' : 'future'} automatic voices cannot reach a same-name guest segment',
      () async {
        final first = roles(pending ? 0 : 8, '“你好。”');
        await save(
          first,
          'R [["R1","店员"]]\nA\nD1|R1',
          identityStates: {
            '店员': pending
                ? StoryIdentityState.pending
                : StoryIdentityState.stable,
          },
        );
        first.applyCastingChoices({
          first.castingTargets.single.key: const ReadAloudVoiceChoice(
            'hidden',
            .9,
          ),
        });
        first.useStoryboard({
          first.storyboard!.keys.single: (
            kind: SpeechKind.dialogue,
            speaker: '店员',
            stage: '童年',
          ),
        });
        first.applyCastingChoices({
          first.castingTargets.single.key: const ReadAloudVoiceChoice(
            'hidden-stage',
            .9,
          ),
        });
        first.bindVoice(NarrationRoles.fallback, 'default');
        first.bindVoice(NarrationRoles.narrator, 'narrator');
        await first.save();

        final current = roles(pending ? 13 : 1, '门开了。\n“请进。”');
        await save(current, 'R [["R1","临时：店员"]]\nA\nD1|R1');
        await current.load();
        final line = current.lines.single;
        final guestParts = current.storyboard;
        expect(current.allVoices, isNot(contains('hidden')));
        expect(current.allVoices, isNot(contains('hidden-stage')));
        expect(current.roleVoice('店员'), isNull);
        expect(current.roleStageVoices('店员'), isEmpty);
        expect(current.segment(0, line.start).voice, 'narrator');
        expect(current.segment(line.start, line.end).voice, 'default');
        expect(current.castingTargets.single.key.stage, isNull);
        expect(
          current.applyCastingChoices({
            current.castingTargets.single.key: const ReadAloudVoiceChoice(
              'guest-auto',
              .8,
            ),
          }),
          1,
        );
        expect(current.roleVoice('店员'), 'guest-auto');
        expect(current.roleVoiceAutomatic('店员'), isTrue);
        expect(current.segment(line.start, line.end).voice, 'guest-auto');
        expect(current.voices['店员'], 'hidden');
        expect(current.stageVoices['店员']?['童年'], 'hidden-stage');
        await current.save();
        final restoredAuto = roles(pending ? 13 : 1, current.text);
        await restoredAuto.load();
        expect(restoredAuto.roleVoice('店员'), 'guest-auto');
        expect(restoredAuto.roleVoiceAutomatic('店员'), isTrue);
        expect(restoredAuto.segment(line.start, line.end).voice, 'guest-auto');
        current.bindVoice('店员', null);
        expect(
          current.autoAssign(
            {'guest-local': 'female'},
            genderOverrides: {'店员': 'f'},
          ),
          1,
        );
        expect(current.roleVoice('店员'), 'guest-local');
        expect(current.voices['店员'], 'hidden');
        current.bindVoice('店员', null);
        current.bindVoice(NarrationRoles.fallback, null);
        expect(current.segment(line.start, line.end).voice, 'narrator');
        current.bindVoice(NarrationRoles.narrator, null);
        expect(current.segment(line.start, line.end).voice, isNull);
        current.useStoryboard({
          current.storyboard!.keys.single: (
            kind: SpeechKind.dialogue,
            speaker: '店员',
            stage: '童年',
          ),
        });
        expect(current.segment(line.start, line.end).voice, isNull);
        current.useStoryboard(guestParts);
        current.bindVoice('店员', 'manual');
        expect(current.segment(line.start, line.end).voice, 'manual');
        expect(current.roleVoice('店员'), 'manual');
        expect(current.roleVoiceAutomatic('店员'), isFalse);
        await current.save();
        final restoredManual = roles(pending ? 13 : 1, current.text);
        await restoredManual.load();
        expect(restoredManual.roleVoice('店员'), 'manual');
        expect(restoredManual.roleVoiceAutomatic('店员'), isFalse);
        expect(restoredManual.segment(line.start, line.end).voice, 'manual');
        final original = roles(pending ? 0 : 8, first.text);
        await original.load();
        expect(original.roleVoice('店员'), 'hidden');
        expect(original.roleStageVoices('店员')['童年'], 'hidden-stage');
        expect(original.allVoices, isNot(contains('guest-auto')));
        expect(original.allVoices, isNot(contains('manual')));
        await save(restoredManual, 'R [["R1","临时：店员"]]\nA\nD1|R1');
        expect(restoredManual.roleVoice('店员'), isNull);
        final regenerated = roles(pending ? 13 : 1, current.text);
        await regenerated.load();
        expect(regenerated.roleVoice('店员'), isNull);
      },
    );
  }

  test(
    'isolated guest voice survives deletion of its namesake cache',
    () async {
      final first = roles(8, '“你好。”');
      await save(first, 'R [["R1","店员"]]\nA\nD1|R1');
      first.applyCastingChoices({
        first.castingTargets.single.key: const ReadAloudVoiceChoice(
          'hidden',
          .9,
        ),
      });
      await first.save();
      final current = roles(1, '“请进。”');
      await save(current, 'R [["R1","临时：店员"]]\nA\nD1|R1');
      await current.load();
      current.applyCastingChoices({
        current.castingTargets.single.key: const ReadAloudVoiceChoice(
          'guest',
          .9,
        ),
      });
      await current.save();
      final original = (await StoryboardCache.chapters(
        first.bookId,
      )).singleWhere((chapter) => chapter.chapterId == first.chapterId);
      await StoryboardCache.clearChapters(first.bookId, [original.cacheId]);
      await current.reloadStoryboard();
      expect(current.voices['店员'], isNull);
      expect(current.roleVoice('店员'), 'guest');
      await current.save();
      final reopened = roles(1, current.text);
      await reopened.load();
      expect(reopened.roleVoice('店员'), 'guest');
      expect(reopened.chapterGuest('店员'), isTrue);
      final line = reopened.lines.single;
      expect(reopened.segment(line.start, line.end).voice, 'guest');
    },
  );

  test(
    'legacy caches keep stable identities and honor restored pending metadata',
    () async {
      final first = roles(0, '“你好。”');
      await save(first, 'R [["R1","林雨"]]\nA\nD1|R1');
      final chapter = (await StoryboardCache.chapters(first.bookId)).single;
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(prefs.getString(chapter.cacheId)!) as Map;
      raw.remove('identityStates');
      await prefs.setString(chapter.cacheId, jsonEncode(raw));
      expect(
        (await StoryboardCache.chapters(
          first.bookId,
        )).single.identityState('林雨'),
        StoryIdentityState.stable,
      );
      final later = roles(13, '门外没有动静。');
      await later.load();
      expect(later.cast, contains('林雨'));
      raw['identityStates'] = {'林雨': 'pending'};
      await prefs.setString(chapter.cacheId, jsonEncode(raw));
      await later.reloadStoryboard();
      expect(later.cast, isNot(contains('林雨')));
    },
  );

  test(
    'qualified manual guest voice remains usable after an engine change',
    () async {
      final first = roles(8, '“你好。”');
      await save(first, 'R [["R1","店员"]]\nA\nD1|R1');
      first.applyCastingChoices({
        first.castingTargets.single.key: const ReadAloudVoiceChoice(
          'hidden',
          .9,
        ),
      });
      await first.save();
      final current = roles(1, '“请进。”');
      await save(current, 'R [["R1","临时：店员"]]\nA\nD1|R1');
      await current.load();
      final binding = const SystemTtsVoiceBinding(
        engine: 'selected-engine',
        voice: 'selected-voice',
      ).encode();
      current.bindVoice('店员', binding);
      await current.save();
      final other = NarrationRoles(
        current.bookId,
        current.chapterId,
        current.text,
        'other-engine',
        position: current.position,
      );
      await other.load();
      expect(other.roleVoice('店员'), binding);
      expect(other.roleVoiceAutomatic('店员'), isFalse);
      expect(other.castingTargets, isEmpty);
      final line = other.lines.single;
      expect(other.segment(line.start, line.end).voice, binding);
      expect(other.voices['店员'], isNull);
    },
  );

  test(
    'future stable contributions cannot extend an expired pending identity',
    () async {
      final first = roles(0, '“你好。”');
      await save(
        first,
        'R [["R1","林雨"]]\nA\nD1|R1',
        identityStates: {'林雨': StoryIdentityState.pending},
      );
      final future = NarrationRoles(
        first.bookId,
        'c13@100',
        '林雨又名小雨。\n“再见。”',
        'engine',
        position: (chapter: 13, base: 100),
      )..enabled = true;
      await save(future, 'R [["R1","林雨"]]\nA\nD1|R1\nL [["R1","小雨","林雨又名小雨"]]');
      final earlierSegment = roles(13, '门外没有动静。');
      await earlierSegment.load();
      expect(earlierSegment.cast, isNot(contains('林雨')));
      expect(earlierSegment.speakerHints.keys, isNot(contains('小雨')));
      final later = roles(30, '门外没有动静。');
      await later.load();
      expect(later.cast, contains('林雨'));
      expect(later.speakerHints['小雨'], '林雨');
    },
  );

  test(
    'pending recurrences refresh the window and deletion retracts them',
    () async {
      const response = 'R [["R1","林雨"]]\nA\nD1|R1';
      const pending = {'林雨': StoryIdentityState.pending};
      final first = roles(0, '“你好。”');
      await save(first, response);
      final later = roles(30, '门外没有动静。');
      await later.load();
      expect(later.cast, contains('林雨'));
      await save(first, response, identityStates: pending);
      await later.reloadStoryboard();
      expect(later.cast, isNot(contains('林雨')));
      final recurrence = roles(18, '“再见。”');
      await save(recurrence, response, identityStates: pending);
      await later.reloadStoryboard();
      expect(later.cast, contains('林雨'));
      final chapter = (await StoryboardCache.chapters(
        first.bookId,
      )).singleWhere((chapter) => chapter.chapterId == recurrence.chapterId);
      await StoryboardCache.clearChapters(first.bookId, [chapter.cacheId]);
      await later.reloadStoryboard();
      expect(later.cast, isNot(contains('林雨')));
    },
  );

  for (final manualStage in [false, true]) {
    test(
      '${manualStage ? 'stage' : 'base'} manual binding keeps pending identity available',
      () async {
        final first = roles(0, '“你好。”');
        await save(
          first,
          'R [["R1","林雨"]]\nA\nD1|R1',
          identityStates: {'林雨': StoryIdentityState.pending},
        );
        if (manualStage) {
          first.bindStageVoice('林雨', '童年', 'manual');
        } else {
          first.bindVoice('林雨', 'manual');
        }
        await first.save();
        final later = roles(30, '门外没有动静。');
        await later.load();
        expect(later.cast, contains('林雨'));
        expect(later.speakerHints['林雨'], '林雨');
        expect(later.allVoices, contains('manual'));
      },
    );
  }

  test(
    'reopened manual line protects an expired pending automatic voice',
    () async {
      final first = roles(0, '“你好。”');
      await save(
        first,
        'R [["R1","林雨"]]\nA\nD1|R1',
        identityStates: {'林雨': StoryIdentityState.pending},
      );
      first.applyCastingChoices({
        first.castingTargets.single.key: const ReadAloudVoiceChoice('auto', .9),
      });
      await first.save();
      final later = roles(30, '“再见。”');
      await later.load();
      expect(later.cast, isNot(contains('林雨')));
      later.manual[0] = '林雨';
      await later.save();
      final reopened = roles(30, later.text);
      await reopened.load();
      expect(reopened.speaker(0), '林雨');
      expect(reopened.speakerHints['林雨'], '林雨');
      expect(reopened.allVoices, contains('auto'));
      expect(reopened.voiceAt(0), 'auto');
    },
  );

  test(
    'automatic storyboard identities can be withdrawn after save and reopening',
    () async {
      final script = roles(0, '“你好。”');
      await save(script, 'R [["R1","林雨"]]\nA\nD1|R1');
      script.applyCastingChoices({
        script.castingTargets.single.key: const ReadAloudVoiceChoice(
          'auto',
          0.8,
        ),
      });
      script.bindVoice('手动人物', 'manual');
      await script.save();
      final reopened = roles(0, script.text);
      await reopened.load();
      expect(reopened.voices['林雨'], 'auto');
      expect(reopened.remembered, isNot(contains('林雨')));
      await StoryboardCache.clearBook(script.bookId);
      await reopened.reloadStoryboard();
      expect(reopened.voices['林雨'], isNull);
      expect(reopened.cast, isNot(contains('林雨')));
      expect(reopened.voices['手动人物'], 'manual');
      await reopened.save();
      final again = roles(1, '没有人说话。');
      await again.load();
      expect(again.cast, isNot(contains('林雨')));
      expect(again.voices['手动人物'], 'manual');
    },
  );
  test('evidenced aliases merge unprotected automatic roles', () async {
    final first = roles(0, '小雨说：“你好。”');
    await save(first, 'R [["R1","小雨"]]\nA\nD1|R1');
    first.applyCastingChoices({
      first.castingTargets.single.key: const ReadAloudVoiceChoice('auto', 0.8),
    });
    await first.save();
    final second = roles(1, '林雨又名小雨。林雨说：“再见。”');
    await save(second, 'R [["R1","林雨"]]\nA\nD1|R1\nL [["R1","小雨","林雨又名小雨"]]');
    await second.load();
    expect(second.canonical('小雨'), '林雨');
    expect(second.cast, contains('林雨'));
    expect(second.cast, isNot(contains('小雨')));
    expect(second.voices['小雨'], isNull);
  });
  for (final staged in [false, true]) {
    test(
      '${staged ? 'stage' : 'base'} auto voice survives saving an earlier chapter without future hints',
      () async {
        // Bare dialogue leaves the identity owned by the storyboard cache.
        // A confirmed change from the original young-adult body requires a
        // separate childhood voice. An initial childhood fact uses the base.
        final later = roles(
          8,
          staged ? '林雨二十岁。\n异变后身体变成八岁女孩。\n“你好。”' : '“你好。”',
        );
        await save(
          later,
          'R [["R1","林雨"]]\nA\nD1|R1'
          '${staged ? '\nW [["a","R1",[20,20],"P1","二十岁"],["g","R1","P2","P2","变成八岁女孩",[8,8]]]' : ''}',
        );
        final target = later.castingTargets.single.key;
        expect(target.stage, staged ? '童年' : isNull);
        later.applyCastingChoices({
          target: const ReadAloudVoiceChoice('saved-auto', .9),
        });
        await later.save();

        final earlier = roles(1, '门外没有动静。');
        await earlier.load();
        expect(earlier.cast, isNot(contains('林雨')));
        expect(earlier.speakerHints.keys, isNot(contains('林雨')));
        expect(earlier.speakerHints.values, isNot(contains('林雨')));
        expect(earlier.castingProfiles, isNot(contains('林雨')));
        expect(earlier.allVoices, isNot(contains('saved-auto')));
        expect(earlier.castingTargets, isEmpty);
        // A mode change persists a complete draft, as the player drawer does.
        final draft = earlier.draft()..enabled = false;
        expect(draft.cast, isNot(contains('林雨')));
        expect(draft.speakerHints.keys, isNot(contains('林雨')));
        await draft.save();

        final revisited = roles(8, later.text);
        await revisited.load();
        expect(
          staged
              ? (revisited.stageVoices['林雨']?['童年'])
              : revisited.voices['林雨'],
          'saved-auto',
        );
        expect(revisited.cast, contains('林雨'));
        expect(revisited.allVoices, contains('saved-auto'));
        expect(revisited.castingTargets, isEmpty);

        await StoryboardCache.clearBook(later.bookId);
        await revisited.reloadStoryboard();
        expect(revisited.voices['林雨'], isNull);
        expect(revisited.stageVoices['林雨'], isNull);
        expect(revisited.cast, isNot(contains('林雨')));
        await revisited.save();
        final reopened = roles(8, later.text);
        await reopened.load();
        expect(reopened.voices['林雨'], isNull);
        expect(reopened.stageVoices['林雨'], isNull);
      },
    );
  }
  test(
    'casting snapshot rejects role changes before applying a response',
    () async {
      final script = roles(0, '林雨说：“你好。”');
      await save(script, 'R [["R1","林雨"]]\nA\nD1|R1');
      final target = script.castingTargets.single;
      final snapshot = script.castingSnapshot;
      script.setIdentity('林雨', '小雨', '女青年');
      expect(
        script.applyCastingChoices({
          target.key: const ReadAloudVoiceChoice('male', 0.9),
        }, expectedSnapshot: snapshot),
        0,
      );
      expect(script.voices['林雨'], isNull);
      final current = script.castingSnapshot;
      expect(
        script.applyCastingChoices({
          target.key: const ReadAloudVoiceChoice('female', 0.9),
        }, expectedSnapshot: current),
        1,
      );
      expect(script.voices['林雨'], 'female');
    },
  );
  test(
    'evidenced names profiles and aliases carry forward without future leakage',
    () async {
      final first = roles(0, '林雨又名小雨。她今年二十岁。林雨说：“你好。”');
      await save(
        first,
        'R [["R1","林雨"]]\nA\nD1|R1\nP [["R1","f","y","她今年","二十岁"]]\nL [["R1","小雨","林雨又名小雨"]]',
      );
      final future = roles(8, '小苏说：“再见。”');
      await save(future, 'R [["R1","小苏"]]\nA\nD1|R1');
      final next = roles(1, '“又见面了。”');
      await next.load();
      expect(next.speakerHints['小雨'], '林雨');
      expect(next.cast, contains('林雨'));
      expect(next.cast, isNot(contains('小苏')));
      expect(next.profileLabel('林雨'), '女 · 青年');
      expect(
        next.autoAssign({'female': 'female young', 'male': 'male young'}),
        1,
      );
      expect(next.voices['林雨'], 'female');
      next.bindVoice('林雨', 'manual');
      next.autoAssign({'different': 'female young'});
      expect(next.voices['林雨'], 'manual');
      await StoryboardCache.clearBook('cast-memory');
      await next.reloadStoryboard();
      expect(next.speakerHints.containsKey('小雨'), isFalse);
      expect(next.voices['林雨'], 'manual');
    },
  );

  test(
    'provisional gender helps only this chapter and guest auto voices stay local',
    () async {
      final first = roles(0, '店员说：“请进。”');
      await save(
        first,
        'R [["R1","临时：店员"]]\nA\nD1|R1\nP [["R1","m","","~",""]]',
      );
      expect(first.profileLabel('店员'), '本章男声倾向');
      expect(first.autoAssign({'male': 'male'}), 1);
      await first.save();
      final reopened = roles(0, first.text);
      await reopened.load();
      expect(reopened.voices['店员'], 'male');
      final next = roles(1, '门外没有动静。');
      await next.load();
      expect(next.cast, isNot(contains('店员')));
      expect(next.voices['店员'], isNull);
      expect(next.castingProfiles.containsKey('店员'), isFalse);
    },
  );

  test(
    'provisional named gender is not persisted as a later chapter fact',
    () async {
      final first = roles(0, '林雨说：“你好。”');
      await save(first, 'R [["R1","林雨"]]\nA\nD1|R1\nP [["R1","f","","~",""]]');
      expect(first.profileLabel('林雨'), '本章女声倾向');
      final next = roles(1, '门外没有动静。');
      await next.load();
      expect(next.cast, contains('林雨'));
      expect(next.profileLabel('林雨'), isNull);
      expect(next.autoAssign({'female': 'female'}), 0);
    },
  );

  test(
    'anonymous male and female bindings persist independently of named roles',
    () async {
      final script = roles(0, '“你好。”\n“再见。”');
      await save(script, 'R []\nA\nD1|M\nD2|F');
      script.bindVoice(NarrationRoles.anonymousMale, 'male');
      script.bindVoice(NarrationRoles.anonymousFemale, 'female');
      script.bindVoice(NarrationRoles.fallback, 'default');
      expect(script.voiceAt(0), 'male');
      expect(script.voiceAt(1), 'female');
      await script.save();
      final reopened = roles(0, script.text);
      await reopened.load();
      expect(reopened.voiceAt(0), 'male');
      expect(reopened.voiceAt(1), 'female');
      expect(reopened.remembered, isNot(contains('男声')));
      expect(reopened.remembered, isNot(contains('女声')));
    },
  );

  test(
    'additional thought coordinates reload and keep a saved manual correction',
    () async {
      final script = roles(0, '🌙天色渐暗，我该怎么办？门外仍然无声。');
      await save(script, 'R [["R1","林雨"]]\nA\nT [["R1","我该怎么办？"]]');
      final index = script.lines.indexWhere(
        (line) => script.text.substring(line.start, line.end) == '我该怎么办？',
      );
      expect(index, greaterThanOrEqualTo(0));
      script.manual[index] = '苏雨';
      await script.save();
      final reopened = roles(0, script.text);
      await reopened.load();
      expect(reopened.source.signature, script.source.signature);
      expect(reopened.speaker(index), '苏雨');
      expect(reopened.kindAt(index), SpeechKind.thought);
    },
  );

  test(
    'evidenced model aliases cannot override an explicit user alias',
    () async {
      final first = roles(0, '林雨又名小雨。林雨说：“你好。”');
      await save(first, 'R [["R1","林雨"]]\nA\nD1|R1\nL [["R1","小雨","林雨又名小雨"]]');
      first.setIdentity('苏雨', '小雨', '');
      await first.save();
      final next = roles(1, '小雨说：“请进。”');
      await next.load();
      expect(next.canonical('小雨'), '苏雨');
      expect(next.speakerHints['小雨'], '苏雨');
    },
  );

  test(
    'AI choices only fill still-missing slots and preserve manual decisions',
    () async {
      final script = roles(0, '林雨说：“你好。”');
      await save(script, 'R [["R1","林雨"]]\nA\nD1|R1');
      final target = script.castingTargets.single;
      script.bindVoice('林雨', 'manual');
      expect(
        script.applyCastingChoices({
          target.key: const ReadAloudVoiceChoice('automatic', 0.8),
        }),
        0,
      );
      expect(script.voices['林雨'], 'manual');
      script.bindVoice('林雨', null);
      expect(
        script.applyCastingChoices({
          target.key: const ReadAloudVoiceChoice('automatic', 0.8),
        }),
        1,
      );
      expect(script.automatic('林雨'), isTrue);
      expect(script.castingConfidence.values.single, 0.8);
    },
  );

  test(
    'automatic stage choices remain engine-local while manual stages are shared',
    () async {
      final script = roles(0, '林雨说：“你好。”');
      final unit = script.source.units.indexWhere((u) => u.suggestion != null);
      final parts = {
        unit: (kind: SpeechKind.dialogue, speaker: '林雨', stage: '童年'),
      };
      script.useStoryboard(parts);
      final target = script.castingTargets.single;
      expect(target.key.stage, '童年');
      final auto = const SystemTtsVoiceBinding(
        engine: 'engine',
        voice: 'child',
      ).encode();
      script.applyCastingChoices({target.key: ReadAloudVoiceChoice(auto, 0.9)});
      expect(script.automaticStage('林雨', '童年'), isTrue);
      await script.save();
      final other = NarrationRoles(
        script.bookId,
        script.chapterId,
        script.text,
        'other',
      );
      await other.load();
      expect(other.stageVoices['林雨']?['童年'], isNull);
      script.bindStageVoice('林雨', '童年', auto);
      expect(script.automaticStage('林雨', '童年'), isFalse);
      await script.save();
      final manual = NarrationRoles(
        script.bookId,
        script.chapterId,
        script.text,
        'other',
      );
      await manual.load();
      expect(manual.stageVoices['林雨']?['童年'], auto);
    },
  );

  test(
    'long NG role names retain W age and growth facts after cache reload',
    () async {
      const name = 'Alexandria Montgomery-Wellington';
      final script = roles(
        0,
        '$name年满八岁。\n$name说：“你好。”\n十年后他长大成为十八岁青年。\n$name说：“再见。”',
      );
      await save(
        script,
        'R [["R1","$name"]]\nA\nD1|R1\nD2|R1\nW [["a","R1",[8,8],"P1","年满八岁"],["g","R1","P3","P3","长大成为十八岁青年",[18,18]]]',
      );
      expect(script.stageAt(0), '童年');
      expect(script.stageAt(1), '青年');
      final chapter = (await StoryboardCache.chapters(script.bookId)).single;
      expect(chapter.stageEvidence!.facts.map((f) => f.speaker), [name, name]);
      await script.save();
      final reopened = roles(0, script.text);
      await reopened.load();
      expect(reopened.stageAt(0), '童年');
      expect(reopened.stageAt(1), '青年');
    },
  );
  test(
    'regenerating the same text expires its previous temporary voice',
    () async {
      final script = roles(0, '店员说：“请进。”');
      const reply = 'R [["R1","临时：店员"]]\nA\nD1|R1\nP [["R1","m","","~",""]]';
      await save(script, reply);
      script.autoAssign({'old': 'male'});
      await script.save();
      expect(script.voices['店员'], 'old');
      await save(script, reply);
      expect(script.voices['店员'], isNull);
      final reopened = roles(0, script.text);
      await reopened.load();
      expect(reopened.voices['店员'], isNull);
    },
  );
}
