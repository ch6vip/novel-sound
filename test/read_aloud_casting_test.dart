import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/legado_http_tts_catalog.dart';
import 'package:fqapp/services/ai_reading/ai_context_budget.dart';

void main() {
  List<List<dynamic>> voiceRows(Map data) => [
    for (final group in data['v'] as List)
      for (final row in group['voices'] as List) row as List<dynamic>,
  ];

  Map<int, Map<String, dynamic>> expandedVoices(Map data) => {
    for (final group in data['v'] as List)
      for (final row in group['voices'] as List)
        row[0] as int: {
          for (final entry in (group as Map).entries)
            if (entry.key != 'fields' && entry.key != 'voices')
              entry.key as String: entry.value,
          'name': row[1],
          for (final (i, field) in ((group['fields'] as List?) ?? []).indexed)
            field as String: row.length > i + 2 ? row[i + 2] : null,
        },
  };

  ReadAloudCastTarget target(
    String name,
    String? gender, {
    List<String> samples = const ['你好。'],
  }) => ReadAloudCastTarget(
    key: (name: name, stage: null),
    gender: gender,
    samples: samples,
  );

  test('each target keeps its own gender and language requirements', () {
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', 'm'), target('乙', 'f')],
      voices: {
        'male': '男 young zh-CN',
        'female': '女 young zh-CN',
        'english': 'male en-US',
        'unknown': '未注明',
      },
    );
    final chosen = request.decode('{"a":[[1,2,0.9],[2,1,0.9]]}');
    expect(chosen, isEmpty);
    expect(
      request.decode('{"a":[[1,1,0.9],[2,2,0.8]]}').values.map((v) => v.voice),
      ['male', 'female'],
    );
    expect(request.decode('{"a":[[1,3,0.9]]}'), isEmpty);
    expect(request.decode('{"a":[[1,4,0.6]]}').values.single.voice, 'unknown');
    expect(
      voiceRows(jsonDecode(request.source)),
      isNot(contains([3, 'male en-US'])),
    );
  });

  test(
    'duplicates invalid ids and nonfinite or out of range confidence cannot bind',
    () {
      final request = ReadAloudCastingRequest.build(
        targets: [target('甲', null)],
        voices: {'voice': '中文'},
      );
      for (final reply in [
        '{"a":[[1,1,0.9],[1,1,0.8]]}',
        '{"a":[[1,999,0.9]]}',
        '{"a":[[1,1,1.1]]}',
        '{"a":[[1,1,-0.1]]}',
        '{"a":[[1,1,"0.9"]]}',
        '{"a":[[0,1,0.9]]}',
        '{"a":[[1,1,0.9],[1]]}',
      ]) {
        expect(request.decode(reply), isEmpty, reason: reply);
      }
      expect(() => request.decode('{"wrong":[]}'), throwsFormatException);
    },
  );

  test(
    'large catalogues keep stable original ids and include minority groups',
    () {
      final voices = {
        for (var i = 0; i < 80; i++) 'male-$i': '男 青年 ${'长画像' * 100}',
        'female-only': '女 青年 中文',
      };
      final request = ReadAloudCastingRequest.build(
        targets: [target('甲', 'm'), target('乙', 'f')],
        voices: voices,
        maximumBytes: 5000,
      );
      expect(request.voiceCount, lessThan(voices.length));
      final data = jsonDecode(request.source) as Map;
      expect(voiceRows(data).any((row) => row[0] == 81), isTrue);
      expect(
        request.decode('{"a":[[2,81,0.9]]}').values.single.voice,
        'female-only',
      );
      final selected = voiceRows(data).map((r) => r[0]).toSet();
      final absent = [
        for (var i = 1; i <= 80; i++)
          if (!selected.contains(i)) i,
      ].first;
      expect(request.decode('{"a":[[1,$absent,0.9]]}'), isEmpty);
      expect(voices['female-only'], '女 青年 中文');
    },
  );

  test('request snapshots protect numbering from caller mutation', () {
    final samples = ['你好。'];
    final targets = [target('甲', 'm', samples: samples)];
    final voices = {'one': 'male 中文', 'two': 'female 中文'};
    final request = ReadAloudCastingRequest.build(
      targets: targets,
      voices: voices,
    );
    targets.clear();
    samples.clear();
    voices.clear();
    expect(request.targets.single.samples, ['你好。']);
    expect(request.decode('{"a":[[1,1,0.9]]}').values.single.voice, 'one');
  });

  for (final limit in ['bytes', 'tokens']) {
    test(
      '$limit trimming samples tags and defers occupied voices within each tag',
      () {
        final description = '长资料' * 50;
        final voices = {
          for (var i = 0; i < 80; i++) 'v$i': '男 青年 中文 $description',
          'v80': '男 青年 中文 $description',
          'v81': '男 青年 中文 $description',
          'female': '女 青年 中文 $description',
        };
        final tags = {
          for (var i = 0; i < 80; i++) 'v$i': ['温柔'],
          'v80': ['沉稳'],
          'v81': ['沉稳'],
          'female': ['温柔'],
        };
        var request = ReadAloudCastingRequest.build(
          targets: [target('甲', 'm'), target('乙', 'f')],
          voices: voices,
          speakers: {
            for (final entry in tags.entries)
              entry.key: HttpTtsOption(entry.key, entry.key, tags: entry.value),
          },
          occupied: {'v0', 'v80'},
          maximumBytes: limit == 'bytes' ? 5000 : 62 * 1024,
        );
        if (limit == 'tokens') {
          expect(request.voiceCount, voices.length);
          // Later edits to a source's metadata must leave this snapshot intact.
          for (final value in tags.values) {
            value.clear();
          }
          tags.clear();
          request = request.withTokenLimit(1700);
        }
        final data = jsonDecode(request.source) as Map;
        final ids = voiceRows(data).map((row) => row[0] as int).toList();
        expect(request.voiceCount, lessThan(voices.length));
        expect(ids, containsAll([2, 83, 82]));
        expect(ids, isNot(contains(1)));
        if (ids.contains(81)) {
          expect(ids.indexOf(82), lessThan(ids.indexOf(81)));
        }
        expect(data['o'], ids.where((id) => id == 81).toList());
        final choices = request.decode('{"a":[[1,82,0.9],[2,83,0.8]]}');
        expect(choices[(name: '甲', stage: null)]!.voice, 'v81');
        expect(choices[(name: '乙', stage: null)]!.voice, 'female');
        expect(request.decode('{"a":[[1,83,0.9],[2,82,0.8]]}'), isEmpty);
        final absent = Iterable<int>.generate(
          83,
          (i) => i + 1,
        ).firstWhere((id) => !ids.contains(id));
        expect(request.decode('{"a":[[1,$absent,0.9]]}'), isEmpty);
        expect(voices['v81'], '男 青年 中文 $description');
        if (limit == 'bytes') {
          expect(
            utf8
                .encode(
                  jsonEncode([
                    {
                      'role': 'system',
                      'content': ReadAloudCastingRequest.systemPrompt,
                    },
                    {'role': 'user', 'content': request.source},
                  ]),
                )
                .length,
            lessThanOrEqualTo(5000),
          );
        } else {
          expect(
            estimateAiMessagesTokens([
              {
                'role': 'system',
                'content': ReadAloudCastingRequest.systemPrompt,
              },
              {'role': 'user', 'content': request.source},
            ]),
            lessThanOrEqualTo(1700),
          );
        }
      },
    );
  }

  test('untrimmed metadata keeps the original catalogue and unknown tags', () {
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', null)],
      voices: {'occupied': '中文', 'free': '中文', 'unknown': '中文'},
      speakers: const {
        'occupied': HttpTtsOption('a', '甲', tags: ['温柔']),
        'free': HttpTtsOption('b', '乙', tags: ['沉稳']),
      },
      occupied: {'occupied'},
    );
    final data = jsonDecode(request.source) as Map;
    expect(voiceRows(data).map((row) => row.take(2).toList()), [
      [1, '甲'],
      [2, '乙'],
      [3, '中文'],
    ]);
    expect(data['o'], [1]);
    expect(request.decode('{"a":[[1,3,0.9]]}').values.single.voice, 'unknown');
  });

  test(
    'declared stage leads a small catalogue and never forwards private options',
    () {
      const speaker = HttpTtsOption(
        'z',
        '试音',
        gender: 'female',
        language: 'zh-CN',
        extra: {
          'age_stage': 'teen',
          'age_min': 12,
          'age_max': 17,
          'token': 'private',
        },
      );
      final label = castingVoiceLabel(speaker);
      expect(label, contains('少年'));
      expect(label, contains('12–17岁'));
      expect(label, isNot(contains('private')));
      final request = ReadAloudCastingRequest.build(
        targets: const [
          ReadAloudCastTarget(
            key: (name: '乙', stage: null),
            gender: 'f',
            ageBand: '少年',
          ),
        ],
        voices: {
          for (var i = 0; i < 30; i++) 'v$i': '女 青年 中文 ${'长资料' * 50}',
          'z': label,
        },
        speakers: const {'z': speaker},
        occupied: {},
      ).withTokenLimit(1200);
      expect(voiceRows(jsonDecode(request.source)).first[0], 31);
      expect(request.decode('{"a":[[1,31,0.9]]}').values.single.voice, 'z');
      expect(request.source, isNot(contains('private')));
      expect(
        castingVoiceLabel(
          const HttpTtsOption(
            'a',
            '甲',
            extra: {'age_min': 17, 'age_max': 12, 'age_stage': 'unconfirmed'},
          ),
        ),
        '甲',
      );
    },
  );

  test('shared columns keep complete descriptors under the message budget', () {
    final speakers = {
      for (var i = 0; i < 100; i++)
        'v$i': HttpTtsOption(
          'id$i',
          '音色$i',
          language: 'zh-CN',
          gender: 'female',
          tags: ['温柔沉稳' * 30],
          extra: const {'age_stage': 'young_adult', 'accent': '普通话'},
        ),
    };
    final voices = speakers.map(
      (key, value) => MapEntry(key, castingVoiceLabel(value)),
    );
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', 'f')],
      voices: voices,
      speakers: speakers,
      occupied: {'v99'},
      maximumBytes: 7000,
    );
    expect(request.voiceCount, 100);
    final data = jsonDecode(request.source) as Map;
    final group = (data['v'] as List).single as Map;
    expect(group['language'], 'zh-CN');
    expect(group['gender'], 'female');
    expect(group['age_stage'], 'young_adult');
    expect(group['accent'], '普通话');
    expect(group['tags'], ['温柔沉稳' * 16]);
    expect(group.containsKey('fields'), isFalse);
    expect(voiceRows(data).last, [100, '音色99']);
    expect(data['o'], [100]);
    final flat = jsonEncode({
      ...data,
      'v': [
        for (final (i, entry) in voices.entries.indexed) [i + 1, entry.value],
      ],
    });
    int messageBytes(String source) => utf8
        .encode(
          jsonEncode([
            {'role': 'system', 'content': ReadAloudCastingRequest.systemPrompt},
            {'role': 'user', 'content': source},
          ]),
        )
        .length;
    expect(messageBytes(request.source), lessThanOrEqualTo(7000));
    expect(messageBytes(flat), greaterThan(7000));
    expect(request.decode('{"a":[[1,100,0.9]]}').values.single.voice, 'v99');
  });

  test(
    'infrequent tags and sparse profile rows retain their column positions',
    () {
      final speakers = {
        'a': const HttpTtsOption(
          'a',
          '甲声',
          tags: ['温柔'],
          style: '温柔',
          extra: {'profile': '甲声', 'description': '温柔', 'timbre': '明亮'},
        ),
        'b': const HttpTtsOption(
          'b',
          '乙声',
          tags: ['沉稳'],
          extra: {
            'role_hints': ['师长', '旁白'],
          },
        ),
        'c': const HttpTtsOption('c', '丙声'),
      };
      final request = ReadAloudCastingRequest.build(
        targets: [target('甲', null)],
        voices: speakers.map(
          (key, value) => MapEntry(key, castingVoiceLabel(value)),
        ),
        speakers: speakers,
      );
      final data = jsonDecode(request.source) as Map;
      final group = (data['v'] as List).single as Map;
      expect(group.containsKey('tags'), isFalse);
      expect(group['fields'], ['tags', 'timbre', 'role_hints']);
      expect(group['voices'], [
        [
          1,
          '甲声',
          ['温柔'],
          '明亮',
        ],
        [
          2,
          '乙声',
          ['沉稳'],
          null,
          ['师长', '旁白'],
        ],
        [3, '丙声', <String>[]],
      ]);
      final expanded = expandedVoices(data);
      expect(expanded[1]!['timbre'], '明亮');
      expect(expanded[2]!['role_hints'], ['师长', '旁白']);
      expect(request.source, isNot(contains('description')));
      expect(request.source, isNot(contains('profile')));
    },
  );

  test('profile bounds and whitelist leave imported metadata unchanged', () {
    final tags = List.generate(25, (i) => '$i${'标' * 80}');
    final nested = {'description': '独立画像'};
    final extra = <String, Object?>{
      'profile': '像' * 600,
      'role_hints': ['英雄', '旁白'],
      'age_min': 18,
      'age_max': 30,
      'description': nested,
      'timbre': {'tooLong': '长' * 1024},
      'personality': [],
      'age_stage': 'custom_stage',
      'accent': '音' * 600,
      'gender': 'female',
      'token': 'private-token',
    };
    final speaker = HttpTtsOption(
      'a',
      '名' * 180,
      tags: tags,
      style: '式' * 300,
      gender: 'female',
      extra: extra,
    );
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', null)],
      voices: {'a': castingVoiceLabel(speaker)},
      speakers: {'a': speaker},
    );
    final row = expandedVoices(jsonDecode(request.source))[1]!;
    expect(row['name'], '名' * 160);
    expect(row['style'], '式' * 256);
    expect(row['profile'], '像' * 512);
    expect(row['accent'], '音' * 512);
    expect(row['age_stage'], 'custom_stage');
    expect(row['age_min'], 18);
    expect(row['age_max'], 30);
    expect(row['description'], {'description': '独立画像'});
    expect((row['tags'] as List), hasLength(24));
    expect((row['tags'] as List).first, '0${'标' * 63}');
    expect(row, isNot(contains('timbre')));
    expect(row, isNot(contains('personality')));
    expect(request.source, isNot(contains('private-token')));
    expect(extra['profile'], '像' * 600);
    expect(tags, hasLength(25));
    expect(nested, {'description': '独立画像'});
  });

  test('token trimming reencodes an immutable nested metadata snapshot', () {
    final tags = ['温柔'];
    final profile = {'tone': '原始画像'};
    final speakers = {
      for (var i = 0; i < 40; i++)
        'v$i': HttpTtsOption(
          'id$i',
          '声$i',
          tags: tags,
          extra: {'profile': profile, 'description': '详细画像$i${'长' * 100}'},
        ),
    };
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', null)],
      voices: speakers.map(
        (key, value) => MapEntry(key, castingVoiceLabel(value)),
      ),
      speakers: speakers,
    );
    final tokens = estimateAiMessagesTokens([
      {'role': 'system', 'content': ReadAloudCastingRequest.systemPrompt},
      {'role': 'user', 'content': request.source},
    ]);
    tags.clear();
    profile['tone'] = '外部改动';
    final limited = request.withTokenLimit(tokens - 100);
    expect(limited.voiceCount, lessThan(request.voiceCount));
    for (final row in expandedVoices(jsonDecode(limited.source)).values) {
      expect(row['profile'], {'tone': '原始画像'});
      expect(row['tags'], ['温柔']);
      expect(row['description'], startsWith('详细画像'));
    }
    expect(limited.source, isNot(contains('外部改动')));
  });

  test('nested request parameters never enter descriptive profile columns', () {
    const speaker = HttpTtsOption(
      'a',
      '柔和女声',
      gender: 'female',
      language: 'zh-CN',
      extra: {
        'profile': {
          'tone': '柔和',
          'description': {'Authorization': 'private-nested-description'},
          'headers': {'Authorization': 'private-auth'},
          'token': 'private-token',
          'url': 'private-url',
        },
        'role_hints': [
          '旁白',
          {'body': 'private-body'},
          ['private-nested-list'],
          '师长',
        ],
        'personality': {
          'style': [
            '沉静',
            {'password': 'private-password'},
          ],
        },
      },
    );
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', 'f')],
      voices: {'a': castingVoiceLabel(speaker)},
      speakers: const {'a': speaker},
    );
    final row = expandedVoices(jsonDecode(request.source))[1]!;
    expect(row['profile'], {'tone': '柔和'});
    expect(row['role_hints'], ['旁白', '师长']);
    expect(row['personality'], {
      'style': ['沉静'],
    });
    expect(request.source, isNot(contains('private-')));
    expect(request.source, isNot(contains('Authorization')));
    expect(request.source, isNot(contains('headers')));
    expect(speaker.extra['profile'], contains('headers'));
    expect(speaker.extra['role_hints'] as List, hasLength(4));
  });

  for (final budget in ['bytes', 'tokens']) {
    test('$budget trimming preserves the four-voice shared-tag threshold', () {
      final speakers = {
        for (var i = 0; i < 6; i++)
          'v$i': HttpTtsOption('id$i', '声$i', tags: ['温柔' * 32]),
      };
      final voices = speakers.map(
        (key, value) => MapEntry(key, castingVoiceLabel(value)),
      );
      final four = ReadAloudCastingRequest.build(
        targets: [target('甲', null)],
        voices: Map.fromEntries(voices.entries.take(4)),
        speakers: speakers,
      );
      final messages = [
        {'role': 'system', 'content': ReadAloudCastingRequest.systemPrompt},
        {'role': 'user', 'content': four.source},
      ];
      var request = ReadAloudCastingRequest.build(
        targets: [target('甲', null)],
        voices: voices,
        speakers: speakers,
        maximumBytes: budget == 'bytes'
            ? utf8.encode(jsonEncode(messages)).length
            : 62 * 1024,
      );
      if (budget == 'tokens') {
        request = request.withTokenLimit(estimateAiMessagesTokens(messages));
      }
      expect(request.voiceCount, 4);
      final data = jsonDecode(request.source) as Map;
      expect(voiceRows(data).map((row) => row[0]), [1, 2, 3, 4]);
      expect((data['v'] as List).single['tags'], ['温柔' * 32]);
      expect(request.decode('{"a":[[1,4,0.9]]}').values.single.voice, 'v3');
      expect(request.decode('{"a":[[1,5,0.9]]}'), isEmpty);
    });
  }

  test('token limits retain stable IDs and reject an oversized target set', () {
    final request = ReadAloudCastingRequest.build(
      targets: [target('甲', 'm'), target('乙', 'f')],
      voices: {
        for (var i = 0; i < 40; i++) 'm$i': '男 青年 中文 ${'长资料' * 40}',
        'f': '女 青年 中文',
      },
    );
    final limited = request.withTokenLimit(1700);
    expect(limited.voiceCount, lessThan(request.voiceCount));
    expect(
      estimateAiMessagesTokens([
        {'role': 'system', 'content': ReadAloudCastingRequest.systemPrompt},
        {'role': 'user', 'content': limited.source},
      ]),
      lessThanOrEqualTo(1700),
    );
    expect(limited.decode('{"a":[[2,41,0.9]]}').values.single.voice, 'f');
    expect(
      limited.targets.map((t) => t.key),
      request.targets.map((t) => t.key),
    );
    expect(() => request.withTokenLimit(10), throwsFormatException);
  });

  test(
    'oversized source and duplicate targets fail without dropping a role',
    () {
      expect(
        () => ReadAloudCastingRequest.build(
          targets: [target('甲', null), target('甲', null)],
          voices: {'v': '中文'},
        ),
        throwsFormatException,
      );
      expect(
        () => ReadAloudCastingRequest.build(
          targets: [target('甲', null)],
          voices: {'v': '中文'},
          maximumBytes: 10,
        ),
        throwsFormatException,
      );
    },
  );
}
