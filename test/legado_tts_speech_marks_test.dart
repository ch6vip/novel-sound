import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legado_tts_speech_marks.dart';

void main() {
  test(
    'measured silence windows preserve pauses and round reverse seeks upward',
    () {
      final window = LegadoTtsSpeechWindow.fromJson({
        'durationMs': 1000,
        'firstMs': 80,
        'lastMs': 920,
        'pauses': [
          [420, 580],
        ],
      })!;
      final timing = window.timing('甲乙，丙丁。', const Duration(seconds: 2))!;
      expect(timing.offset(const Duration(milliseconds: 159)), -1);
      expect(timing.offset(const Duration(milliseconds: 1000)), 1);
      expect(timing.offset(const Duration(milliseconds: 1160)), 3);
      expect(timing.position(2), const Duration(milliseconds: 1160));
      final rounded = window.timing(
        '甲乙，丙丁。',
        const Duration(milliseconds: 1001),
      )!;
      expect(rounded.position(1), const Duration(milliseconds: 251));
      expect(rounded.offset(const Duration(milliseconds: 251)), 1);
      expect(window.timing('甲乙，丙丁。', Duration.zero), isNotNull);
      for (final bad in [
        {'durationMs': 1000, 'firstMs': -1, 'lastMs': 920, 'pauses': []},
        {'durationMs': 1000, 'firstMs': 80, 'lastMs': 1020, 'pauses': []},
        {
          'durationMs': 1000,
          'firstMs': 80,
          'lastMs': 920,
          'pauses': [
            [580, 420],
          ],
        },
        {
          'durationMs': 1000,
          'firstMs': 80,
          'lastMs': 920,
          'pauses': [
            [200, 500],
            [400, 600],
          ],
        },
      ]) {
        expect(LegadoTtsSpeechWindow.fromJson(bad), isNull);
      }
    },
  );
  test('word timing distributes within words and keeps inter-word silence', () {
    final marks = LegadoTtsSpeechMarks.fromResponse('你好，世界。', {
      'metadata': {
        'words': [
          {'word': '你好', 'start': .1, 'end': .5},
          {'word': '世界', 'start': 1.5, 'end': 2.1},
        ],
      },
    })!;
    expect(marks.startsMs, [100, 300, 1500, 1800]);
    final timing = marks.timing('你好，世界。', const Duration(seconds: 3))!;
    expect(timing.offset(const Duration(milliseconds: 99)), -1);
    expect(timing.offset(const Duration(milliseconds: 100)), 0);
    expect(timing.offset(const Duration(milliseconds: 1000)), 1);
    expect(timing.offset(const Duration(milliseconds: 1500)), 3);
    expect(timing.position(2), const Duration(milliseconds: 1500));
    expect(timing.position(6), const Duration(milliseconds: 1800));
  });

  test(
    'character alignment preserves source UTF-16 after whitespace normalization',
    () {
      const supplementaryLetter = '\u{10400}';
      final marks = LegadoTtsSpeechMarks.fromResponse(
        '甲 $supplementaryLetter 乙',
        {
          'result': {
            'alignment': {
              'characters': ['甲', ' ', supplementaryLetter, ' ', '乙'],
              'character_start_times_seconds': [.1, .2, .3, .4, .5],
            },
          },
        },
      )!;
      final timing = marks.timing(
        ' 甲\r\n\t$supplementaryLetter  乙 ',
        const Duration(seconds: 1),
      )!;
      expect(marks.startsMs, [100, 300, 500]);
      expect(timing.offset(const Duration(milliseconds: 300)), 5);
      expect(timing.offset(const Duration(milliseconds: 500)), 9);
      expect(timing.position(6), const Duration(milliseconds: 500));
    },
  );

  test('millisecond aliases and nested data are supported', () {
    final marks = LegadoTtsSpeechMarks.fromResponse('AB', {
      'data': {
        'word_timestamps': [
          {'text': 'AB', 'startTimeMs': 50, 'endTimeMs': 250},
        ],
      },
    });
    expect(marks?.startsMs, [50, 150]);
    expect(
      LegadoTtsSpeechMarks.fromResponse('甲', {
        'chars': ['甲'],
        'charStartTimesMs': [10],
      })?.startsMs,
      [10],
    );
  });

  test('incomplete, mismatched and malformed metadata are discarded', () {
    for (final payload in <Object?>[
      null,
      [],
      {
        'words': [
          {'word': '甲', 'start_ms': 0},
        ],
      },
      {
        'words': [
          {'word': '甲丙', 'start_ms': 0, 'end_ms': 200},
        ],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': 0},
        ],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': 10, 'end_ms': 9},
        ],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': 0, 'end_ms': .1},
        ],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': double.nan, 'end_ms': 200},
        ],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': 0, 'end_ms': double.infinity},
        ],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': -1, 'end_ms': 200},
        ],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': 3600001, 'end_ms': 3600002},
        ],
      },
      {
        'characters': ['甲乙'],
        'charStartTimesMs': [0],
      },
      {
        'characters': ['甲', '乙'],
        'charStartTimesMs': [0],
      },
      {
        'characters': ['甲', '乙'],
        'charStartTimesMs': [0, 0],
      },
      {
        'words': [
          {'word': '甲乙', 'start_ms': 0, 'end_ms': 'bad'},
        ],
      },
    ]) {
      expect(
        LegadoTtsSpeechMarks.fromResponse('甲乙', payload),
        isNull,
        reason: '$payload',
      );
    }
  });

  test('untrusted cache timing and duration mismatch fall back', () {
    for (final value in [
      [],
      [0, 0],
      [-1],
      [0, '1'],
      [3600001],
    ]) {
      expect(LegadoTtsSpeechMarks.fromStoredStarts(value), isNull);
    }
    final marks = LegadoTtsSpeechMarks.fromStoredStarts([100, 200])!;
    expect(marks.timing('甲乙', const Duration(milliseconds: 200)), isNull);
    expect(marks.timing('甲', const Duration(seconds: 1)), isNull);
    expect(marks.timing('甲乙', const Duration(milliseconds: 201)), isNotNull);
    expect(() => marks.startsMs[0] = 0, throwsUnsupportedError);
  });

  test(
    'numbers follow Java letter-or-digit semantics and limits are bounded',
    () {
      expect(LegadoTtsSpeechMarks.spokenOffsets('①Ⅷ1١甲'), [2, 3, 4]);
      expect(
        LegadoTtsSpeechMarks.fromStoredStarts(List.generate(32769, (i) => i)),
        isNull,
      );
      expect(LegadoTtsSpeechMarks.fromResponse('甲' * 32769, {}), isNull);
      expect(
        LegadoTtsSpeechMarks.fromResponse('甲', {
          'words': [
            {'word': '甲' * 4097, 'start_ms': 0, 'end_ms': 100},
          ],
        }),
        isNull,
      );
    },
  );
}
