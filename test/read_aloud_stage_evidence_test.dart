import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const text =
      '🌆小雨今年十岁。\n小雨说：“走吧。”\n十年过去，小雨已满二十岁。\n小雨说：“我回来了。”\n录像里，十岁的她说：“真好。”\n小雨说：“继续走。”';
  NarrationRoles script(
    int index, {
    String book = 'book',
    String body = text,
  }) => NarrationRoles(
    book,
    'c$index',
    body,
    'engine',
    position: (chapter: index, base: 0),
  )..enabled = true;
  Map<String, Object?> maturity({
    List j = const [],
    List g = const [],
    List a = const [],
    List u = const [],
  }) => {'protocol': 'maturity2', 'j': j, 'g': g, 'a': a, 'u': u};
  StoryboardResult decode(
    NarrationRoles roles,
    Object facts, {
    bool legacyStages = false,
  }) => roles.source.decodeResult(
    jsonEncode({
      'parts': [
        for (final (i, unit) in roles.source.units.indexed)
          if (unit.suggestion != null)
            [i + 1, 'dialogue', '小雨', legacyStages ? '老年' : null],
      ],
      'voiceFacts': facts,
    }),
    knownNames: {'小雨'},
  );
  Future<void> save(NarrationRoles roles, StoryboardResult result) => roles
      .storyboardCache
      .save(roles.source, result.parts, stageEvidence: result.stageEvidence);
  StoryStageEvidence evidence(Object facts) =>
      decode(script(0), facts).stageEvidence!;
  StoryStageState opening({Set<String> pending = const {}}) => StoryStageState(
    references: {'小雨': '童年'},
    current: {'小雨': '童年'},
    pending: pending,
  );
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'maturity2 accepts exact original anchors and preserves UTF-16 coordinates',
    () {
      final roles = script(0);
      final result = decode(
        roles,
        maturity(
          a: [
            ['小雨', 'c', 'P1', '今年十岁'],
          ],
          g: [
            ['小雨', 'growth', 'P3', 'P3', '十年过去', 'y'],
          ],
          u: [
            [
              '小雨',
              'c',
              ['D3'],
            ],
          ],
        ),
        legacyStages: true,
      );
      final facts = result.stageEvidence!.facts;
      expect(facts.map((fact) => fact.kind).toSet(), {'g', 'a', 'u'});
      expect(
        facts.firstWhere((fact) => fact.kind == 'g').offset,
        text.indexOf('十年过去'),
      );
      expect(
        facts.firstWhere((fact) => fact.kind == 'a').evidenceStart,
        text.indexOf('今年十岁'),
      );
      expect(
        facts.firstWhere((fact) => fact.kind == 'u').offset,
        text.indexOf('“真好'),
      );
      expect(
        facts.firstWhere((fact) => fact.kind == 'u').end,
        text.indexOf('”', text.indexOf('“真好')) + 1,
      );
      expect(result.parts.values.every((part) => part.stage == null), isTrue);
      expect(result.stageEvidence!.issues, isEmpty);
      expect(
        facts.firstWhere((fact) => fact.kind == 'a').evidenceStart,
        greaterThan('🌆小雨'.runes.length),
      );
    },
  );

  test(
    'facts2 W accepts same-band age ranges, role identities and temporary speech ids',
    () {
      final parsed = evidence({
        'protocol': 'facts2',
        'roles': {'R1': '小雨'},
        'W': [
          [
            'a',
            'R1',
            [9, 10],
            'P1',
            '今年十岁',
          ],
          [
            'g',
            'R1',
            'P3',
            'P3',
            '十年过去',
            [20, 21],
          ],
          [
            'u',
            'R1',
            [10, 10],
            ['D3'],
          ],
        ],
      });
      expect(parsed.protocol, 'facts2');
      expect(parsed.facts.map((fact) => fact.stage).toList(), [
        '童年',
        '青年',
        '童年',
      ]);
      expect(parsed.issues, isEmpty);
    },
  );

  test(
    'facts2 rejects ranges spanning maturity bands and unknown role identities independently',
    () {
      final parsed = evidence({
        'protocol': 'facts2',
        'roles': {'R1': '小雨', 'R2': '陌生人'},
        'W': [
          [
            'a',
            'R1',
            [11, 12],
            'P1',
            '今年十岁',
          ],
          [
            'a',
            'R2',
            [10, 10],
            'P1',
            '今年十岁',
          ],
          [
            'a',
            'R1',
            [10, 10],
            'P1',
            '今年十岁',
          ],
          [
            'g',
            'R1',
            'P3',
            'P3',
            '不存在的引用',
            [20, 20],
          ],
        ],
      });
      expect(parsed.facts, hasLength(1));
      expect(parsed.issues, hasLength(3));
    },
  );

  test(
    'anchors correct a wrong P only through a unique exact source quote',
    () {
      final parsed = evidence(
        maturity(
          a: [
            ['小雨', 'c', 'P4', '今年十岁'],
          ],
        ),
      );
      expect(parsed.facts.single.offset, 0);
      expect(parsed.facts.single.evidenceStart, text.indexOf('今年十岁'));
      final invalid = evidence(
        maturity(
          a: [
            ['小雨', 'c', 'P4', '她今年十岁'],
          ],
        ),
      );
      expect(invalid.facts, isEmpty);
      expect(invalid.issues, isNotEmpty);
    },
  );

  test(
    'repeated anchors and invented stages do not change main annotations',
    () {
      final roles = script(0, body: '小雨十岁。\n小雨十岁。\n她说：“走。”');
      final result = decode(roles, {
        'protocol': 'facts2',
        'roles': {'R1': '小雨'},
        'W': [
          [
            'a',
            'R1',
            [10, 10],
            'P1',
            '小雨十岁',
          ],
        ],
      });
      expect(result.parts, isNotEmpty);
      expect(result.stageEvidence!.facts, isEmpty);
      final invalid = evidence(
        maturity(
          a: [
            ['小雨', 'unknown', 'P1', '今年十岁'],
          ],
        ),
      );
      expect(invalid.facts, isEmpty);
      expect(invalid.issues, isNotEmpty);
    },
  );

  test(
    'incomplete optional maturity evidence leaves source routing usable',
    () {
      final result = decode(script(0), {
        'protocol': 'maturity2',
        'a': [],
      }, legacyStages: true);
      expect(result.parts, isNotEmpty);
      expect(result.parts.values.every((part) => part.stage == null), isTrue);
      expect(result.stageEvidence!.facts, isEmpty);
      expect(result.stageEvidence!.issues, isNotEmpty);
    },
  );

  test(
    'first age confirmation establishes original reference without a new voice slot',
    () {
      final resolved = resolveStoryStages(
        evidence(
          maturity(
            a: [
              ['小雨', 'c', 'P1', '今年十岁'],
            ],
          ),
        ),
      );
      expect(resolved.state.references['小雨'], '童年');
      expect(resolved.changes, isEmpty);
      expect(resolved.stageAt('小雨', text.indexOf('“走吧')), '童年');
      expect(resolved.bindingAt('小雨', text.indexOf('“走吧')), isNull);
      expect(resolved.decisions.single.reason, contains('沿用原声'));
    },
  );

  test(
    'an ordinary later age observation cannot silently advance the main timeline',
    () {
      final resolved = resolveStoryStages(
        evidence(
          maturity(
            a: [
              ['小雨', 'y', 'P3', '已满二十岁'],
            ],
          ),
        ),
        opening: opening(),
      );
      expect(resolved.state.current['小雨'], '童年');
      expect(resolved.changes, isEmpty);
      expect(resolved.bindingAt('小雨', text.length - 1), isNull);
    },
  );

  test(
    'verified growth changes stage at the real transition and is deterministic on rewind',
    () {
      final resolved = resolveStoryStages(
        evidence(
          maturity(
            g: [
              ['小雨', 'growth', 'P3', 'P3', '十年过去', 'y'],
            ],
            a: [
              ['小雨', 'y', 'P3', '已满二十岁'],
            ],
          ),
        ),
        opening: opening(),
      );
      final start = text.indexOf('十年过去');
      for (final (offset, stage) in [
        (text.length - 1, '青年'),
        (0, '童年'),
        (start, '青年'),
        (start - 1, '童年'),
      ]) {
        expect(resolved.stageAt('小雨', offset), stage);
      }
      expect(resolved.bindingAt('小雨', start), '青年');
      expect(resolved.state.references['小雨'], '童年');
      expect(resolved.state.current['小雨'], '青年');
    },
  );

  test(
    'temporary past-body speech is limited to its exact known-speaker range',
    () {
      final resolved = resolveStoryStages(
        evidence(
          maturity(
            g: [
              ['小雨', 'growth', 'P3', 'P3', '十年过去', 'y'],
            ],
            u: [
              [
                '小雨',
                'c',
                ['D3'],
              ],
            ],
          ),
        ),
        opening: opening(),
      );
      final start = text.indexOf('“真好'), end = text.indexOf('”', start) + 1;
      expect(resolved.stageAt('小雨', start), '童年');
      expect(resolved.bindingAt('小雨', start), isNull);
      expect(resolved.stageAt('小雨', start - 1), '青年');
      expect(resolved.stageAt('小雨', end), '青年');
      expect(resolved.state.current['小雨'], '青年');
      expect(
        resolved.changes.where((change) => change.end != null),
        hasLength(1),
      );
    },
  );

  test(
    'temporary facts cannot redirect another character or make up a speech id',
    () {
      final parsed = script(0).source
          .decodeResult(
            jsonEncode({
              'parts': [
                [
                  script(0).source.units.indexWhere(
                        (unit) => unit.suggestion != null,
                      ) +
                      1,
                  'dialogue',
                  '小雨',
                  null,
                ],
              ],
              'voiceFacts': maturity(
                u: [
                  [
                    '另一人',
                    'c',
                    ['D1'],
                  ],
                  [
                    '小雨',
                    'c',
                    ['D999'],
                  ],
                ],
              ),
            }),
            knownNames: {'小雨', '另一人'},
          )
          .stageEvidence!;
      expect(parsed.facts, isEmpty);
      expect(parsed.issues, hasLength(2));
    },
  );

  test(
    'global jump leaves every previously registered character pending without guessing ages',
    () {
      final resolved = resolveStoryStages(
        evidence(
          maturity(
            j: [
              ['P3', 'P3', '十年过去'],
            ],
          ),
        ),
        opening: StoryStageState(
          references: {'小雨': '童年', '另一人': '青年'},
          current: {'小雨': '童年', '另一人': '青年'},
        ),
      );
      expect(resolved.state.pending, {'小雨', '另一人'});
      expect(resolved.state.current, {'小雨': '童年', '另一人': '青年'});
      expect(resolved.state.jumpEvidence, '十年过去');
      expect(resolved.changes, isEmpty);
    },
  );

  test(
    'later evidence resolves pending growth only across a contiguous chapter boundary',
    () {
      final pending = opening(pending: {'小雨'});
      final age = evidence(
        maturity(
          a: [
            ['小雨', 'y', 'P3', '已满二十岁'],
          ],
        ),
      );
      final contiguous = resolveStoryStages(age, opening: pending);
      expect(contiguous.state.current['小雨'], '青年');
      expect(contiguous.state.pending, isEmpty);
      expect(contiguous.changes.single.offset, 0);
      final gap = resolveStoryStages(age, opening: pending, contiguous: false);
      expect(gap.state.current['小雨'], '童年');
      expect(gap.changes, isEmpty);
    },
  );

  test(
    'same-band observations keep pending review while conflicting facts preserve original voice',
    () {
      final same = resolveStoryStages(
        evidence(
          maturity(
            a: [
              ['小雨', 'c', 'P1', '今年十岁'],
            ],
          ),
        ),
        opening: opening(pending: {'小雨'}),
      );
      expect(same.state.pending, {'小雨'});
      final conflict = resolveStoryStages(
        evidence(
          maturity(
            g: [
              ['小雨', 'growth', 'P3', 'P3', '十年过去', 'y'],
            ],
            a: [
              ['小雨', 'm', 'P3', '已满二十岁'],
            ],
          ),
        ),
        opening: opening(),
      );
      expect(conflict.changes, isEmpty);
      expect(conflict.state.pending, {'小雨'});
      expect(
        conflict.decisions.any((decision) => decision.reason.contains('矛盾')),
        isTrue,
      );
    },
  );

  test('conflicting facts for the same position are removed independently', () {
    final parsed = evidence(
      maturity(
        a: [
          ['小雨', 'c', 'P1', '今年十岁'],
          ['小雨', 'y', 'P1', '今年十岁'],
        ],
        g: [
          ['小雨', 'growth', 'P3', 'P3', '十年过去', 'y'],
        ],
      ),
    );
    expect(parsed.facts.where((fact) => fact.kind == 'a'), isEmpty);
    expect(parsed.facts.where((fact) => fact.kind == 'g'), hasLength(1));
    expect(parsed.issues, contains('同一位置的阶段事实相互矛盾，未采用'));
  });

  test(
    'cache persists normalized evidence and review reasons without the chapter body',
    () async {
      final roles = script(0);
      final result = decode(
        roles,
        maturity(
          a: [
            ['小雨', 'c', 'P1', '今年十岁'],
          ],
        ),
      );
      await save(roles, result);
      final chapter = (await StoryboardCache.chapters('book')).single;
      expect(chapter.stageEvidence!.protocol, 'maturity2');
      expect(chapter.stageEvidence!.facts.single.evidence, '今年十岁');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(prefs.getKeys().single), isNot(contains('录像里')));
      final review = StoryboardCache.timeline([chapter]).single;
      expect(review.reason, contains('原声'));
      expect(review.evidence, '今年十岁');
    },
  );

  test(
    'book cache recomputes facts from original order and changed predecessor evidence',
    () async {
      final first = script(0), second = script(1), third = script(2);
      await save(
        first,
        decode(
          first,
          maturity(
            a: [
              ['小雨', 'c', 'P1', '今年十岁'],
            ],
          ),
        ),
      );
      await save(
        second,
        decode(
          second,
          maturity(
            j: [
              ['P3', 'P3', '十年过去'],
            ],
          ),
        ),
      );
      await save(
        third,
        decode(
          third,
          maturity(
            a: [
              ['小雨', 'y', 'P3', '已满二十岁'],
            ],
          ),
        ),
      );
      final context = await third.storyboardCache.stageContext(third.source);
      expect(context.opening.pending, {'小雨'});
      expect(context.opening.jumpEvidence, '十年过去');
      expect(context.resolution!.state.current['小雨'], '青年');
      expect(context.resolution!.bindingAt('小雨', 0), '青年');
      await save(
        first,
        decode(
          first,
          maturity(
            a: [
              ['小雨', 'y', 'P3', '已满二十岁'],
            ],
          ),
        ),
      );
      final changed = await third.storyboardCache.stageContext(third.source);
      expect(changed.resolution!.state.references['小雨'], '青年');
      expect(changed.resolution!.bindingAt('小雨', 0), isNull);
      expect(await StoryboardCache.chapters('other'), isEmpty);
    },
  );

  test(
    'narration routing honors original reference, exact temporary span and manual voice priority',
    () async {
      final first = script(0), second = script(1);
      await save(
        first,
        decode(
          first,
          maturity(
            a: [
              ['小雨', 'c', 'P1', '今年十岁'],
            ],
          ),
        ),
      );
      await save(
        second,
        decode(
          second,
          maturity(
            g: [
              ['小雨', 'growth', 'P3', 'P3', '十年过去', 'y'],
            ],
            u: [
              [
                '小雨',
                'c',
                ['D3'],
              ],
            ],
          ),
        ),
      );
      second.profiles['小雨'] = '女';
      second.autoAssign({'normal': '女声'});
      second.stageVoices['小雨'] = {'童年': 'child', '青年': 'young'};
      await second.reloadStoryboard();
      int line(String quote) => second.lines.indexWhere(
        (line) => second.text.substring(line.start, line.end).contains(quote),
      );
      expect(second.voiceAt(line('走吧')), 'normal');
      expect(second.voiceAt(line('回来了')), 'young');
      expect(second.voiceAt(line('真好')), 'normal');
      expect(second.voiceAt(line('继续')), 'young');
      final draft = second.draft()..stagedVoices = false;
      expect(draft.voiceAt(line('回来了')), 'normal');
      draft.bindVoice('小雨', 'fixed');
      draft.stagedVoices = true;
      expect(draft.voiceAt(line('回来了')), 'fixed');
      draft.correctStoryboardUnit(
        draft.source.units.indexWhere(
          (unit) => draft.text.substring(unit.start, unit.end).contains('真好'),
        ),
        '旁白',
      );
      expect(draft.stageAt(line('真好')), isNull);
    },
  );

  test(
    'normalized stale evidence or changed speaker ownership is discarded safely',
    () {
      final roles = script(0);
      final parsed = evidence(
        maturity(
          u: [
            [
              '小雨',
              'c',
              ['D3'],
            ],
          ],
        ),
      );
      final parts = decode(roles, maturity()).parts;
      final unit = parsed.facts.single.unit!;
      final changed = {
        ...parts,
        unit: (kind: SpeechKind.dialogue, speaker: '另一个人', stage: null),
      };
      expect(parsed.verify(roles.source, changed).facts, isEmpty);
      final stale = StoryStageEvidence.fromJson({
        ...parsed.toJson(),
        'signature': 'changed',
      }, roles.source.signature);
      expect(stale.facts, isEmpty);
      expect(stale.issues, isNotEmpty);
      final invalid = StoryStageEvidence.fromJson({
        ...parsed.toJson(),
        'facts': [
          {...parsed.facts.single.toJson(), 'stage': null},
        ],
      }, roles.source.signature);
      expect(invalid.facts, isEmpty);
    },
  );

  test(
    'legacy parts remain loadable beside evidence-driven chapter caches',
    () async {
      final legacy = script(0);
      final first = legacy.source.units.indexWhere(
        (unit) => unit.suggestion != null,
      );
      await legacy.storyboardCache.save(legacy.source, {
        first: (kind: SpeechKind.dialogue, speaker: '小雨', stage: '童年'),
      });
      final next = script(1);
      await save(
        next,
        decode(
          next,
          maturity(
            g: [
              ['小雨', 'growth', 'P3', 'P3', '十年过去', 'y'],
            ],
          ),
        ),
      );
      await next.reloadStoryboard();
      expect(next.stageAt(0), '童年');
      expect(next.stageAt(next.lines.length - 1), '青年');
      final old = script(0);
      await old.reloadStoryboard();
      expect(old.stageAt(0), '童年');
    },
  );
}
