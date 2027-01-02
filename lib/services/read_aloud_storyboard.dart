import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'narration_sentence.dart';
import 'story_performance.dart';
import 'storyboard_candidates.dart';
import 'storyboard_dialogue.dart';

part 'compact_storyboard_protocol.dart';

enum SpeechKind { dialogue, thought, narrator, temporary }

enum StoryIdentityState { stable, pending }

const voiceStages = ['童年', '少年', '青年', '中年', '老年'];
typedef StoryUnit = ({int start, int end, String? suggestion});
typedef StoryPart = ({SpeechKind kind, String speaker, String? stage});
typedef StoryPosition = ({int chapter, int base});

class StoryScene {
  const StoryScene({
    required this.start,
    required this.end,
    required this.title,
    this.location = '',
    this.time = '',
  });
  final int start, end;
  final String title, location, time;
  Map<String, Object> toJson() => {
    'start': start + 1,
    'end': end,
    'title': title,
    if (location.isNotEmpty) 'location': location,
    if (time.isNotEmpty) 'time': time,
  };
}

class StoryboardResult {
  StoryboardResult(
    Map<int, StoryPart> parts,
    List<StoryScene> scenes, {
    this.stageEvidence,
    this.performances = const {},
    this.source,
    this.speakerProfiles = const {},
    this.aliasHints = const [],
    this.optionalWarnings = 0,
  }) : parts = Map.unmodifiable(parts),
       scenes = List.unmodifiable(scenes);
  final Map<int, StoryPart> parts;
  final List<StoryScene> scenes;
  final Map<int, StoryPerformance> performances;
  final StoryStageEvidence? stageEvidence;
  final StoryboardSource? source;
  final Map<String, StorySpeakerProfile> speakerProfiles;
  final List<StoryAliasHint> aliasHints;
  final int optionalWarnings;
}

/// Evidence checked against the supplied chapter before becoming cast memory.
class StorySpeakerProfile {
  const StorySpeakerProfile({this.gender, this.ageBand, this.voiceGenderHint});
  final String? gender, ageBand, voiceGenderHint;
  Map<String, Object> toJson() => {
    'gender': ?gender,
    'ageBand': ?ageBand,
    'voiceGenderHint': ?voiceGenderHint,
  };
  static StorySpeakerProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final gender = {'m', 'f'}.contains(raw['gender'])
        ? raw['gender'] as String
        : null;
    final age = voiceStages.contains(raw['ageBand'])
        ? raw['ageBand'] as String
        : null;
    final hint = {'m', 'f'}.contains(raw['voiceGenderHint'])
        ? raw['voiceGenderHint'] as String
        : null;
    return gender == null && age == null && hint == null
        ? null
        : StorySpeakerProfile(
            gender: gender,
            ageBand: age,
            voiceGenderHint: hint,
          );
  }
}

class StoryAliasHint {
  const StoryAliasHint(this.speaker, this.alias, this.evidence);
  final String speaker, alias, evidence;
  Map<String, String> toJson() => {
    'speaker': speaker,
    'alias': alias,
    'evidence': evidence,
  };
  static StoryAliasHint? fromJson(Object? raw) {
    if (raw is! Map ||
        raw['speaker'] is! String ||
        raw['alias'] is! String ||
        raw['evidence'] is! String) {
      return null;
    }
    final speaker = raw['speaker'] as String,
        alias = raw['alias'] as String,
        evidence = raw['evidence'] as String;
    if (speaker.trim().isEmpty ||
        alias.trim().isEmpty ||
        speaker == alias ||
        speaker.length > 128 ||
        alias.length > 128 ||
        evidence.isEmpty ||
        evidence.length > 160 ||
        !evidence.contains(speaker) ||
        !evidence.contains(alias) ||
        '$speaker$alias$evidence'.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      return null;
    }
    return StoryAliasHint(speaker, alias, evidence);
  }
}

Map<String, StorySpeakerProfile> _readSpeakerProfiles(Object? value) => {
  if (value is Map)
    for (final entry in value.entries)
      if (entry.key is String &&
          (entry.key as String).trim().isNotEmpty &&
          (entry.key as String).length <= 128)
        entry.key as String: ?StorySpeakerProfile.fromJson(entry.value),
};

List<StoryAliasHint> _readAliasHints(Object? value) => [
  if (value is List)
    for (final row in value) ?StoryAliasHint.fromJson(row),
];

/// Only the local splitter defines coordinates. A provider can annotate a unit
/// by number, never rewrite the chapter or choose substring boundaries.
class StoryboardSource {
  StoryboardSource(
    this.text,
    List<({int start, int end, String suggested})> quotes,
  ) {
    void addUntil(int start, int end) {
      while (start < end) {
        final range = nextSentenceRange(text, start, maxLength: 300);
        if (range == null || range.start >= end) break;
        final stop = range.end.clamp(range.start + 1, end);
        units.add((start: range.start, end: stop, suggestion: null));
        start = stop;
      }
    }

    var cursor = 0;
    for (final line in quotes) {
      addUntil(cursor, line.start);
      units.add((start: line.start, end: line.end, suggestion: line.suggested));
      cursor = line.end;
    }
    addUntil(cursor, text.length);
  }
  StoryboardSource.fromUnits(this.text, List<StoryUnit> coordinates) {
    var previous = 0;
    for (final unit in coordinates) {
      if (unit.start < previous ||
          unit.end <= unit.start ||
          unit.end > text.length ||
          !_safeBoundary(text, unit.start) ||
          !_safeBoundary(text, unit.end)) {
        throw const FormatException('分镜原文坐标无效');
      }
      previous = unit.end;
      units.add(unit);
    }
  }
  final String text;
  final units = <StoryUnit>[];
  // NG BasicStoryboardSource separates an explicitly introduced inner voice
  // from its narrator. Only new generations get extra indices. The evidence,
  // manual corrections and speech cursor all stay in original UTF-16 offsets.
  Map<int, String> get candidateKinds => _candidateKinds ?? const {};
  Map<int, String>? _candidateKinds;
  bool _compactWindowed = false;
  List<({int start, int end})>? _visibleRanges;
  StoryboardSource get compactWindow => StoryboardSource.fromUnits(text, units)
    .._candidateKinds = Map.of(candidateKinds)
    .._compactWindowed = true;
  bool _visibleEvidence(int start, int end) =>
      _visibleRanges == null ||
      _visibleRanges!.any((range) => start >= range.start && end <= range.end);
  bool _visibleQuote(String quote) {
    var at = text.indexOf(quote);
    while (at >= 0) {
      if (_visibleEvidence(at, at + quote.length)) return true;
      at = text.indexOf(quote, at + 1);
    }
    return false;
  }

  late final StoryboardSource forGeneration = _splitCandidates();

  /// A window owns complete local units. Its offsets can be lifted back to
  /// this source without allowing the model to choose text boundaries.
  StoryboardSource window(int start, int end) {
    if (start < 0 ||
        end <= start ||
        end > text.length ||
        !_safeBoundary(text, start) ||
        !_safeBoundary(text, end) ||
        units.any(
          (unit) =>
              unit.start < start && unit.end > start ||
              unit.start < end && unit.end > end,
        )) {
      throw const FormatException('分镜窗口切断了原文片段');
    }
    final selected = [
      for (final (i, unit) in units.indexed)
        if (unit.start >= start && unit.end <= end) (i, unit),
    ];
    return StoryboardSource.fromUnits(text.substring(start, end), [
        for (final (_, unit) in selected)
          (
            start: unit.start - start,
            end: unit.end - start,
            suggestion: unit.suggestion,
          ),
      ])
      .._candidateKinds = {
        for (final (local, entry) in selected.indexed)
          local: ?candidateKinds[entry.$1],
      };
  }

  StoryboardSource _splitCandidates() {
    if (_candidateKinds != null) return this;
    final base = StoryboardSource(
      text,
      storyboardDialogues(text, forGeneration: true),
    );
    final candidates = storyboardCandidates(text, [
      for (final u in base.units)
        if (u.suggestion != null) (u.start, u.end),
    ]);
    final split = <StoryUnit>[];
    final kinds = <int, String>{};
    var index = 0;
    for (final unit in base.units) {
      var start = unit.start;
      while (start < unit.end) {
        while (index < candidates.length && candidates[index].end <= start) {
          index++;
        }
        if (index == candidates.length || candidates[index].start >= unit.end) {
          split.add((start: start, end: unit.end, suggestion: unit.suggestion));
          break;
        }
        final candidate = candidates[index];
        if (candidate.start > start &&
            text.substring(start, candidate.start).trim().isNotEmpty) {
          split.add((start: start, end: candidate.start, suggestion: null));
          start = candidate.start;
        }
        var stop = candidate.end.clamp(start + 1, unit.end);
        if (stop < unit.end && text.substring(stop, unit.end).trim().isEmpty) {
          stop = unit.end;
        }
        kinds[split.length] = candidate.kind;
        split.add((start: start, end: stop, suggestion: unit.suggestion));
        start = stop;
      }
    }
    return StoryboardSource.fromUnits(text, split)
      .._candidateKinds = Map.unmodifiable(kinds);
  }

  /// NG BasicStoryboardProtocol.needsPreviousChapter looks for an early
  /// speech candidate, not the leading narrator units in our local model.
  bool needsPreviousChapter(String title) {
    var count = 0;
    final opening = StringBuffer();
    for (final paragraph in RegExp(r'[^\r\n]+').allMatches(text)) {
      final line = paragraph[0]!.trim();
      if (line.isEmpty || (count == 0 && line == title.trim())) continue;
      if (count++ == 4) break;
      opening.writeln(line);
    }
    final prefix = opening.toString();
    return storyboardDialogues(prefix, forGeneration: true).isNotEmpty ||
        storyboardCandidates(prefix, const []).isNotEmpty;
  }

  /// NG BasicStoryboardProtocol.previousTail. Only include whole paragraphs
  /// from the end of the preceding chapter. Never number them as this chapter.
  static String previousTail(Iterable<String> paragraphs) {
    final tail = <String>[];
    var length = 0;
    for (final paragraph in paragraphs.toList().reversed) {
      final value = paragraph.trim();
      if (value.isEmpty) continue;
      if (tail.length == 7 || length + value.length > 500) break;
      tail.add(value);
      length += value.length + 1;
    }
    return tail.reversed.join('\n');
  }

  late final signature = _digest(
    jsonEncode([
      text,
      for (final u in units) [u.start, u.end],
    ]),
  );
  String prompt(Map<String, String> hints) => jsonEncode({
    '角色与称呼': hints,
    if (candidateKinds.isNotEmpty)
      '候选类型': {for (final e in candidateKinds.entries) '${e.key + 1}': e.value},
    '身体阶段证据段落': [
      for (final (i, paragraph) in _stageParagraphs(text).indexed)
        ['P${i + 1}', paragraph.text],
    ],
    '片段': [
      for (final (i, u) in units.indexed)
        [
          i + 1,
          text.substring(u.start, u.end),
          if (u.suggestion != null) u.suggestion,
        ],
    ],
  });

  Map<int, StoryPart> decode(String raw) {
    final json = jsonDecode(
      raw
          .trim()
          .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
          .replaceFirst(RegExp(r'\s*```$'), ''),
    );
    if (json is! Map || json['parts'] is! List) {
      throw const FormatException('分镜缺少片段列表');
    }
    return _decodeParts(json['parts'] as List, units.length);
  }

  StoryboardResult decodeResult(
    String raw, {
    Set<String> knownNames = const {},
    Set<String>? performanceFields,
  }) {
    final content = raw
        .trim()
        .replaceFirst(RegExp(r'^```[^\n]*\n'), '')
        .replaceFirst(RegExp(r'\s*```$'), '')
        .trimLeft();
    if (!content.startsWith('{')) {
      return _decodeCompactStoryboard(
        this,
        raw,
        knownNames: knownNames,
        performanceFields: performanceFields,
      );
    }
    if (_compactWindowed) throw const FormatException('压缩正文须返回紧凑分镜编号协议');
    final parts = decode(raw);
    final value =
        jsonDecode(
              raw
                  .trim()
                  .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
                  .replaceFirst(RegExp(r'\s*```$'), ''),
            )
            as Map;
    final evidence = value.containsKey('voiceFacts')
        ? _decodeStageEvidence(this, value['voiceFacts'], parts, knownNames)
        : null;
    return StoryboardResult(
      evidence == null
          ? parts
          : {
              for (final entry in parts.entries)
                entry.key: (
                  kind: entry.value.kind,
                  speaker: entry.value.speaker,
                  stage: null,
                ),
            },
      _decodeScenes(value['scenes'], units.length),
      stageEvidence: evidence,
      performances: {
        for (final e in StoryPerformance.decodeOptional(
          value['performances'],
          units.length,
        ).entries)
          if (performanceFields == null)
            e.key: e.value
          else
            e.key: ?e.value.retaining(performanceFields),
      },
    );
  }
}

Map<int, StoryPart> _decodeParts(List rows, int count) {
  final parts = <int, StoryPart>{};
  for (final row in rows) {
    if (row is! List ||
        row.length < 3 ||
        row.length > 4 ||
        row.first is! int ||
        row[2] is! String) {
      throw const FormatException('分镜格式错误');
    }
    final index = (row.first as int) - 1;
    final kind = SpeechKind.values.where((v) => v.name == row[1]).firstOrNull;
    final name = (row[2] as String).trim();
    final stage = row.length == 4 ? row[3] : null;
    if (index < 0 ||
        index >= count ||
        parts.containsKey(index) ||
        kind == null ||
        name.characters.length > 128 ||
        name.contains(RegExp(r'[\x00-\x1f]')) ||
        (stage != null && !voiceStages.contains(stage))) {
      throw const FormatException('分镜标注无效，保留原朗读');
    }
    parts[index] = (
      kind: kind,
      speaker: kind == SpeechKind.narrator
          ? '旁白'
          : name.isEmpty
          ? '对话'
          : name,
      stage: stage as String?,
    );
  }
  return parts;
}

bool _safeBoundary(String text, int offset) =>
    offset == 0 ||
    offset == text.length ||
    !(text.codeUnitAt(offset) >= 0xdc00 &&
        text.codeUnitAt(offset) <= 0xdfff &&
        text.codeUnitAt(offset - 1) >= 0xd800 &&
        text.codeUnitAt(offset - 1) <= 0xdbff);

List<StoryScene> _decodeScenes(Object? raw, int count) {
  if (raw == null) return [];
  if (raw is! List) throw const FormatException('分镜场景格式错误');
  final scenes = <StoryScene>[];
  var end = 0;
  String label(Object? value, {bool required = false}) {
    if (value == null && !required) return '';
    if (value is! String ||
        (required && value.trim().isEmpty) ||
        value.characters.length > 80 ||
        value.contains(RegExp(r'[\x00-\x1f]'))) {
      throw const FormatException('分镜场景标注无效');
    }
    return value.trim();
  }

  for (final row in raw) {
    if (row is! Map || row['start'] is! int || row['end'] is! int) {
      throw const FormatException('分镜场景范围无效');
    }
    final start = (row['start'] as int) - 1;
    final stop = row['end'] as int;
    if (start != end || stop <= start || stop > count) {
      throw const FormatException('分镜场景重叠或缺少原文片段');
    }
    scenes.add(
      StoryScene(
        start: start,
        end: stop,
        title: label(row['title'], required: true),
        location: label(row['location']),
        time: label(row['time']),
      ),
    );
    end = stop;
  }
  if (scenes.isNotEmpty && end != count) {
    throw const FormatException('分镜场景未覆盖本章');
  }
  return scenes;
}

String _digest(String source) => sha256.convert(utf8.encode(source)).toString();

/// A normalized, locally anchored fact from NG facts2 or maturity2.
/// Offsets always refer to the original UTF-16 source, including temporary ends.
class StoryStageFact {
  const StoryStageFact({
    required this.kind,
    required this.speaker,
    required this.offset,
    required this.evidenceStart,
    required this.evidence,
    this.stage,
    this.end,
    this.unit,
    this.cause = '',
  });
  final String kind, speaker, evidence, cause;
  final String? stage;
  final int offset, evidenceStart;
  final int? end, unit;
  Map<String, Object?> toJson() => {
    'kind': kind,
    'speaker': speaker,
    'stage': stage,
    'offset': offset,
    'evidenceStart': evidenceStart,
    'evidence': evidence,
    if (end != null) 'end': end,
    if (unit != null) 'unit': unit,
    if (cause.isNotEmpty) 'cause': cause,
  };
}

class StoryStageEvidence {
  StoryStageEvidence({
    required this.protocol,
    required this.signature,
    required List<StoryStageFact> facts,
    List<String> issues = const [],
  }) : facts = List.unmodifiable(facts),
       issues = List.unmodifiable(issues);
  final String protocol, signature;
  final List<StoryStageFact> facts;
  final List<String> issues;
  Map<String, Object?> toJson() => {
    'protocol': protocol,
    'signature': signature,
    'facts': [for (final fact in facts) fact.toJson()],
    'issues': issues,
  };

  static StoryStageEvidence fromJson(Object? raw, String signature) {
    final issues = <String>[];
    final facts = <StoryStageFact>[];
    var protocol = 'unknown';
    if (raw is Map && raw['protocol'] is String) {
      protocol = raw['protocol'] as String;
    }
    if (raw is! Map ||
        raw['signature'] != signature ||
        !{'facts2', 'maturity2'}.contains(protocol) ||
        raw['facts'] is! List) {
      return StoryStageEvidence(
        protocol: protocol,
        signature: signature,
        facts: [],
        issues: ['阶段事实缓存失效，保留原声'],
      );
    }
    for (final issue
        in raw['issues'] is List ? raw['issues'] as List : const []) {
      if (issue is String && issue.characters.length <= 160) issues.add(issue);
    }
    for (final row in raw['facts'] as List) {
      if (row is! Map ||
          !{'a', 'g', 'u', 'j'}.contains(row['kind']) ||
          row['speaker'] is! String ||
          row['offset'] is! int ||
          row['offset'] < 0 ||
          row['evidenceStart'] is! int ||
          row['evidenceStart'] < 0 ||
          row['evidence'] is! String ||
          (row['evidence'] as String).isEmpty ||
          (row['evidence'] as String).characters.length > 80 ||
          (row['stage'] != null && !voiceStages.contains(row['stage'])) ||
          ({'a', 'u'}.contains(row['kind']) && row['stage'] == null) ||
          (row['end'] != null &&
              (row['end'] is! int || row['end'] <= row['offset'])) ||
          (row['unit'] != null && (row['unit'] is! int || row['unit'] < 0)) ||
          (row['kind'] == 'u' && (row['end'] == null || row['unit'] == null)) ||
          (row['kind'] != 'j' &&
              ((row['speaker'] as String).isEmpty ||
                  (row['speaker'] as String).characters.length > 128))) {
        issues.add('已忽略无效的阶段事实缓存');
        continue;
      }
      facts.add(
        StoryStageFact(
          kind: row['kind'] as String,
          speaker: row['speaker'] as String,
          stage: row['stage'] as String?,
          offset: row['offset'] as int,
          end: row['end'] as int?,
          unit: row['unit'] as int?,
          evidenceStart: row['evidenceStart'] as int,
          evidence: row['evidence'] as String,
          cause: row['cause'] is String ? row['cause'] as String : '',
        ),
      );
    }
    return StoryStageEvidence(
      protocol: protocol,
      signature: signature,
      facts: facts,
      issues: issues,
    );
  }

  StoryStageEvidence verify(
    StoryboardSource source,
    Map<int, StoryPart> parts,
  ) {
    final issues = [...this.issues];
    final verified = <StoryStageFact>[];
    if (signature != source.signature) {
      return StoryStageEvidence(
        protocol: protocol,
        signature: source.signature,
        facts: [],
        issues: [...issues, '阶段事实原文已变化，保留原声'],
      );
    }
    final paragraphs = _stageParagraphs(source.text);
    for (final fact in facts) {
      final evidenceEnd = fact.evidenceStart + fact.evidence.length;
      var valid =
          {'a', 'g', 'u', 'j'}.contains(fact.kind) &&
          (fact.stage == null || voiceStages.contains(fact.stage)) &&
          (!{'a', 'u'}.contains(fact.kind) || fact.stage != null) &&
          fact.evidence.isNotEmpty &&
          fact.evidence.characters.length <= 80 &&
          !fact.evidence.contains(RegExp(r'[\x00-\x1f]')) &&
          fact.evidenceStart >= 0 &&
          evidenceEnd <= source.text.length &&
          source.text.substring(fact.evidenceStart, evidenceEnd) ==
              fact.evidence &&
          source._visibleEvidence(fact.evidenceStart, evidenceEnd) &&
          paragraphs.any(
            (paragraph) =>
                fact.evidenceStart >= paragraph.start &&
                evidenceEnd <= paragraph.end,
          );
      if (fact.kind == 'u') {
        final unit = fact.unit;
        final part = unit == null ? null : parts[unit];
        valid =
            valid &&
            unit != null &&
            unit >= 0 &&
            unit < source.units.length &&
            source.units[unit].start == fact.offset &&
            source.units[unit].end == fact.end &&
            part?.speaker == fact.speaker &&
            part?.kind != SpeechKind.narrator &&
            part?.kind != SpeechKind.temporary;
      } else {
        valid =
            valid &&
            source._visibleEvidence(fact.offset, fact.offset + 1) &&
            paragraphs.any((paragraph) => paragraph.start == fact.offset);
      }
      if (valid) {
        verified.add(fact);
      } else {
        issues.add('阶段事实锚点或发言归属已变化，未采用');
      }
    }
    return StoryStageEvidence(
      protocol: protocol,
      signature: signature,
      facts: verified,
      issues: issues,
    );
  }
}

typedef _StageParagraph = ({int start, int end, String text});
List<_StageParagraph> _stageParagraphs(String text) {
  final paragraphs = <_StageParagraph>[];
  var start = 0;
  for (final line in text.split('\n')) {
    if (line.trim().isNotEmpty) {
      paragraphs.add((start: start, end: start + line.length, text: line));
    }
    start += line.length + 1;
  }
  return paragraphs;
}

StoryStageEvidence _decodeStageEvidence(
  StoryboardSource source,
  Object? raw,
  Map<int, StoryPart> parts,
  Set<String> knownNames,
) {
  final issues = <String>[];
  final facts = <StoryStageFact>[];
  final protocol = raw is Map && raw['protocol'] is String
      ? raw['protocol'] as String
      : 'unknown';
  final paragraphs = _stageParagraphs(source.text);
  StoryStageEvidence result() => StoryStageEvidence(
    protocol: protocol,
    signature: source.signature,
    facts: facts,
    issues: issues,
  ).verify(source, parts);
  if (raw is! Map || !{'facts2', 'maturity2'}.contains(protocol)) {
    issues.add('阶段事实协议无法识别，保留原声');
    return result();
  }
  final known =
      {
            ...knownNames,
            for (final part in parts.values)
              if (part.kind != SpeechKind.narrator &&
                  part.kind != SpeechKind.temporary &&
                  part.speaker != '对话' &&
                  part.speaker != '旁白')
                part.speaker,
          }
          .where(
            (name) =>
                name.isNotEmpty &&
                name != '旁白' &&
                name != '对话' &&
                name.characters.length <= 128 &&
                !name.contains(RegExp(r'[\x00-\x1f]')),
          )
          .toSet();
  int? paragraph(Object? value, {bool inRange = true}) {
    if (value is! String || !RegExp(r'^P[1-9][0-9]*$').hasMatch(value)) {
      return null;
    }
    final number = int.tryParse(value.substring(1));
    if (number == null || (inRange && number > paragraphs.length)) return null;
    return number - 1;
  }

  ({int paragraph, int offset, String text})? anchor(
    Object? proposed,
    Object? quote,
  ) {
    final p = paragraph(proposed, inRange: false);
    if (p == null ||
        quote is! String ||
        quote.isEmpty ||
        quote.characters.length > 80 ||
        quote.contains(RegExp(r'[\x00-\x1f]'))) {
      return null;
    }
    bool exact(_StageParagraph row) =>
        row.text.contains(quote) &&
        row.text.indexOf(quote) == row.text.lastIndexOf(quote);
    final matches = <int>[
      for (var i = 0; i < paragraphs.length; i++)
        if (exact(paragraphs[i])) i,
    ];
    final index =
        protocol == 'maturity2' && p < paragraphs.length && exact(paragraphs[p])
        ? p
        : matches.length == 1
        ? matches.single
        : null;
    if (index == null) return null;
    return (
      paragraph: index,
      offset: paragraphs[index].start + paragraphs[index].text.indexOf(quote),
      text: quote,
    );
  }

  String? age(Object? raw) {
    if (raw is! List ||
        raw.length != 2 ||
        raw[0] is! int ||
        raw[1] is! int ||
        raw[0] < 0 ||
        raw[1] < raw[0] ||
        raw[1] > 1000) {
      return null;
    }
    String band(int value) => value <= 11
        ? '童年'
        : value <= 17
        ? '少年'
        : value <= 35
        ? '青年'
        : value <= 59
        ? '中年'
        : '老年';
    final first = band(raw[0] as int), last = band(raw[1] as int);
    return first == last ? first : null;
  }

  String? maturity(Object? value) =>
      const {'c': '童年', 't': '少年', 'y': '青年', 'm': '中年', 'o': '老年'}[value];
  final roles = <String, String>{};
  if (raw['roles'] is Map) {
    for (final entry in (raw['roles'] as Map).entries) {
      if (entry.key is String &&
          RegExp(r'^R[1-9][0-9]*$').hasMatch(entry.key) &&
          entry.value is String &&
          known.contains(entry.value)) {
        roles[entry.key] = entry.value;
      }
    }
  }
  final spoken = <String, ({int unit, StoryPart part})>{};
  final counters = <String, int>{};
  final ordered = parts.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  for (final entry in ordered) {
    final prefix = switch (entry.value.kind) {
      SpeechKind.dialogue => 'D',
      SpeechKind.thought => 'T',
      SpeechKind.temporary => 'V',
      SpeechKind.narrator => null,
    };
    if (prefix == null) continue;
    final number = (counters[prefix] ?? 0) + 1;
    counters[prefix] = number;
    spoken['$prefix$number'] = (unit: entry.key, part: entry.value);
  }
  void addTemporary(String name, String? stage, Object? units) {
    if (stage == null || units is! List) throw const FormatException();
    for (final id in units) {
      final match = spoken[id];
      if (match == null ||
          match.part.speaker != name ||
          match.part.kind == SpeechKind.temporary) {
        issues.add('临时阶段发言归属不符，未采用');
        continue;
      }
      final unit = source.units[match.unit];
      final quote = source.text
          .substring(unit.start, unit.end)
          .characters
          .take(80)
          .toString();
      facts.add(
        StoryStageFact(
          kind: 'u',
          speaker: name,
          stage: stage,
          offset: unit.start,
          end: unit.end,
          unit: match.unit,
          evidenceStart: unit.start,
          evidence: quote,
        ),
      );
    }
  }

  void parse(String kind, Object? value) {
    if (value is! List) throw const FormatException();
    if (kind == 'j') {
      if (value.length != 3) throw const FormatException();
      final start = paragraph(value[0]), proof = anchor(value[1], value[2]);
      if (start == null || proof == null) throw const FormatException();
      facts.add(
        StoryStageFact(
          kind: kind,
          speaker: '',
          offset: paragraphs[start].start,
          evidenceStart: proof.offset,
          evidence: proof.text,
        ),
      );
      return;
    }
    if (value.isEmpty || value[0] is! String) throw const FormatException();
    final name = protocol == 'facts2' ? roles[value[0]] : value[0] as String;
    if (name == null || !known.contains(name)) throw const FormatException();
    if (kind == 'u') {
      if (value.length != 3) throw const FormatException();
      addTemporary(
        name,
        protocol == 'facts2' ? age(value[1]) : maturity(value[1]),
        value[2],
      );
      return;
    }
    if (kind == 'a') {
      if (value.length != 4) throw const FormatException();
      final stage = protocol == 'facts2' ? age(value[1]) : maturity(value[1]);
      final proof = anchor(value[2], value[3]);
      if (stage == null || proof == null) throw const FormatException();
      facts.add(
        StoryStageFact(
          kind: kind,
          speaker: name,
          stage: stage,
          offset: paragraphs[proof.paragraph].start,
          evidenceStart: proof.offset,
          evidence: proof.text,
        ),
      );
      return;
    }
    final offset = protocol == 'facts2' ? 1 : 2;
    if (kind != 'g' ||
        value.length != offset + 4 ||
        (protocol == 'maturity2' &&
            !{'birth', 'growth', 'transform'}.contains(value[1]))) {
      throw const FormatException();
    }
    final start = paragraph(value[offset]),
        proof = anchor(value[offset + 1], value[offset + 2]);
    final target = value[offset + 3];
    final stage = protocol == 'facts2' ? age(target) : maturity(target);
    if (start == null || proof == null || (target != null && stage == null)) {
      throw const FormatException();
    }
    facts.add(
      StoryStageFact(
        kind: kind,
        speaker: name,
        stage: stage,
        offset: paragraphs[start].start,
        evidenceStart: proof.offset,
        evidence: proof.text,
        cause: protocol == 'facts2' ? 'growth' : value[1] as String,
      ),
    );
  }

  final sections = <String, List>{};
  if (protocol == 'facts2') {
    if (raw['W'] is List) {
      for (final row in raw['W'] as List) {
        if (row is! List ||
            row.isEmpty ||
            !{'a', 'g', 'u'}.contains(row.first)) {
          issues.add('已忽略无效的 facts2 事实');
          continue;
        }
        try {
          parse(row.first as String, row.skip(1).toList());
        } on FormatException {
          issues.add('facts2 年龄范围、身份或原文锚点无效，未采用');
        }
      }
    } else {
      issues.add('facts2 缺少 W 事实列表');
    }
  } else {
    for (final kind in ['j', 'g', 'a', 'u']) {
      if (raw[kind] is! List) {
        issues.add('maturity2 缺少 $kind 事实列表');
        return result();
      }
      sections[kind] = raw[kind] as List;
    }
    for (final section in sections.entries) {
      for (final row in section.value) {
        try {
          parse(section.key, row);
        } on FormatException {
          issues.add('maturity2 ${section.key} 身份、身体阶段或原文锚点无效，未采用');
        }
      }
    }
  }
  final grouped = <String, List<StoryStageFact>>{};
  for (final fact in facts) {
    (grouped[jsonEncode([fact.kind, fact.speaker, fact.offset, fact.end])] ??=
            [])
        .add(fact);
  }
  facts.clear();
  for (final group in grouped.values) {
    if (group.map((fact) => (fact.stage, fact.cause)).toSet().length > 1) {
      issues.add('同一位置的阶段事实相互矛盾，未采用');
    } else {
      facts.add(group.first);
    }
  }
  return result();
}

class StoryStageState {
  StoryStageState({
    Map<String, String> references = const {},
    Map<String, String> current = const {},
    Set<String> pending = const {},
    this.jumpEvidence,
  }) : references = Map.unmodifiable(references),
       current = Map.unmodifiable(current),
       pending = Set.unmodifiable(pending);
  final Map<String, String> references, current;
  final Set<String> pending;
  final String? jumpEvidence;
}

class StoryStageChange {
  const StoryStageChange({
    required this.speaker,
    required this.stage,
    required this.offset,
    required this.fact,
    this.end,
  });
  final String speaker, stage;
  final int offset;
  final int? end;
  final StoryStageFact fact;
}

class StoryStageDecision {
  const StoryStageDecision(this.fact, this.accepted, this.reason);
  final StoryStageFact fact;
  final bool accepted;
  final String reason;
}

class StoryStageResolution {
  StoryStageResolution({
    required this.opening,
    required this.state,
    required List<StoryStageChange> changes,
    required List<StoryStageDecision> decisions,
  }) : changes = List.unmodifiable(changes),
       decisions = List.unmodifiable(decisions);
  final StoryStageState opening, state;
  final List<StoryStageChange> changes;
  final List<StoryStageDecision> decisions;
  String? stageAt(String name, int offset) {
    String? stage = opening.current[name] ?? state.references[name];
    for (final change in changes) {
      if (change.speaker == name &&
          change.offset <= offset &&
          (change.end == null || offset < change.end!)) {
        stage = change.stage;
      }
    }
    return stage == '' ? null : stage;
  }

  String? bindingAt(String name, int offset) {
    final stage = stageAt(name, offset);
    return stage == state.references[name] ? null : stage;
  }
}

StoryStageResolution resolveStoryStages(
  StoryStageEvidence evidence, {
  StoryStageState? opening,
  bool contiguous = true,
  String Function(String)? canonical,
  Set<String> knownNames = const {},
}) {
  final before = opening ?? StoryStageState();
  final references = Map<String, String>.of(before.references);
  final current = Map<String, String>.of(before.current);
  final pending = contiguous ? Set<String>.of(before.pending) : <String>{};
  final changes = <StoryStageChange>[];
  final decisions = <StoryStageDecision>[];
  final facts = evidence.facts;
  final jumps = facts.where((fact) => fact.kind == 'j').toList()
    ..sort((a, b) => a.offset.compareTo(b.offset));
  final byName = <String, List<StoryStageFact>>{};
  for (final fact in facts.where((fact) => fact.kind != 'j')) {
    final name = canonical?.call(fact.speaker) ?? fact.speaker;
    (byName[name] ??= []).add(fact);
  }
  final names = {
    ...byName.keys,
    ...pending,
    if (jumps.isNotEmpty) ...references.keys,
  };
  for (final name in names) {
    final rows = byName[name] ?? const <StoryStageFact>[];
    final ages = rows.where((fact) => fact.kind == 'a').toList();
    final growth = rows.where((fact) => fact.kind == 'g').toList()
      ..sort((a, b) => a.offset.compareTo(b.offset));
    final unambiguous = <StoryStageFact>[];
    for (var i = 0; i < growth.length; i++) {
      final fact = growth[i];
      final ambiguous =
          (i > 0 && growth[i - 1].stage == fact.stage) ||
          (i + 1 < growth.length && growth[i + 1].stage == fact.stage);
      if (ambiguous) {
        decisions.add(StoryStageDecision(fact, false, '同一成长变化有多个起点，保留原声'));
      } else {
        unambiguous.add(fact);
      }
    }
    final checkpoints = [
      ...unambiguous,
      for (final jump in jumps)
        if (references.containsKey(name) &&
            !growth.any((fact) => fact.offset == jump.offset))
          jump,
    ]..sort((a, b) => a.offset.compareTo(b.offset));
    final first = checkpoints.firstOrNull?.offset ?? 0x7fffffff;
    final baseline = ages.where((fact) => fact.offset < first).toList();
    final initial = baseline
        .map((fact) => fact.stage)
        .whereType<String>()
        .toSet();
    if ((references[name] ?? '').isEmpty && initial.length == 1) {
      references[name] = initial.single;
      current.putIfAbsent(name, () => initial.single);
      for (final fact in baseline) {
        decisions.add(StoryStageDecision(fact, true, '首次确认身体阶段，沿用原声'));
      }
    }
    void accept(StoryStageFact fact, int start, int end, String? target) {
      if (target == null) {
        pending.add(name);
        decisions.add(StoryStageDecision(fact, false, '主线已变化，身体阶段仍待确认'));
        return;
      }
      if (rows.any(
        (row) =>
            row.kind == 'u' &&
            row.stage == target &&
            row.offset >= start &&
            row.offset < end,
      )) {
        pending.add(name);
        decisions.add(StoryStageDecision(fact, false, '与过去发言的身体阶段冲突，保留主线原声'));
        return;
      }
      final old = current[name] ?? references[name];
      if (old == target) {
        decisions.add(StoryStageDecision(fact, false, '同档观察不足以结束阶段复核，沿用原声'));
        return;
      }
      pending.remove(name);
      if (old == null || old.isEmpty) {
        references[name] = target;
        current[name] = target;
        decisions.add(StoryStageDecision(fact, true, '首次确认身体阶段，沿用原声'));
        return;
      }
      current[name] = target;
      changes.add(
        StoryStageChange(
          speaker: name,
          stage: target,
          offset: start,
          fact: fact,
        ),
      );
      decisions.add(
        StoryStageDecision(
          fact,
          true,
          target == references[name] ? '有身体变化依据，恢复原声阶段' : '有主线身体变化依据，采用新阶段',
        ),
      );
    }

    if (pending.contains(name) && baseline.isNotEmpty) {
      accept(
        baseline.first,
        0,
        first,
        initial.length == 1 ? initial.single : null,
      );
    }
    for (var i = 0; i < checkpoints.length; i++) {
      final fact = checkpoints[i];
      final end = i + 1 < checkpoints.length
          ? checkpoints[i + 1].offset
          : 0x7fffffff;
      if (jumps.any((jump) => jump.offset == fact.offset) &&
          references.containsKey(name)) {
        pending.add(name);
      }
      final observed = ages
          .where((age) => age.offset >= fact.offset && age.offset < end)
          .map((age) => age.stage)
          .whereType<String>()
          .toSet();
      if (fact.stage != null && observed.any((stage) => stage != fact.stage)) {
        pending.add(name);
        decisions.add(StoryStageDecision(fact, false, '身体变化与当期年龄证据矛盾，保留原声'));
        continue;
      }
      accept(
        fact,
        fact.offset,
        end,
        fact.stage ?? (observed.length == 1 ? observed.single : null),
      );
    }
    for (final fact in ages) {
      if (!decisions.any((decision) => identical(decision.fact, fact))) {
        decisions.add(
          StoryStageDecision(
            fact,
            initial.length > 1 ? false : true,
            initial.length > 1 ? '年龄事实互相矛盾，保留原声' : '年龄事实已记录，单独观察不改变主线阶段',
          ),
        );
      }
    }
    references.putIfAbsent(name, () => '');
  }
  final permanent = List<StoryStageChange>.of(changes);
  for (final name in byName.keys) {
    if ((references[name] ?? '').isEmpty) continue;
    final local = byName[name]!.where((fact) => fact.kind == 'u').toList();
    for (final fact in local) {
      final at = StoryStageResolution(
        opening: before,
        state: StoryStageState(
          references: references,
          current: current,
          pending: pending,
        ),
        changes: permanent,
        decisions: [],
      ).stageAt(name, fact.offset);
      if (fact.stage == at ||
          permanent.any(
            (change) => change.speaker == name && change.offset == fact.offset,
          )) {
        decisions.add(StoryStageDecision(fact, false, '当前主线阶段已覆盖该发言，不添加临时覆盖'));
        continue;
      }
      changes.add(
        StoryStageChange(
          speaker: name,
          stage: fact.stage!,
          offset: fact.offset,
          end: fact.end,
          fact: fact,
        ),
      );
      decisions.add(StoryStageDecision(fact, true, '仅在已确认归属的本句临时覆盖，句后恢复主线阶段'));
    }
  }
  for (final name in knownNames) {
    references.putIfAbsent(canonical?.call(name) ?? name, () => '');
  }
  for (final fact in facts) {
    if (!decisions.any((decision) => identical(decision.fact, fact))) {
      decisions.add(
        StoryStageDecision(
          fact,
          false,
          fact.kind == 'u' ? '原声身体阶段尚未知，无法采用临时覆盖' : '主线时间证据已记录，尚无可确认的身体阶段变化',
        ),
      );
    }
  }
  changes.sort((a, b) => a.offset.compareTo(b.offset));
  return StoryStageResolution(
    opening: before,
    state: StoryStageState(
      references: references,
      current: current,
      pending: pending,
      jumpEvidence: pending.isEmpty
          ? null
          : jumps.isNotEmpty
          ? jumps.last.evidence
          : contiguous
          ? before.jumpEvidence
          : null,
    ),
    changes: changes,
    decisions: decisions,
  );
}

class StoryStageContext {
  const StoryStageContext(this.opening, this.resolution);
  final StoryStageState opening;
  final StoryStageResolution? resolution;
}

StoryStageState _legacyStageState(
  StoryboardChapter chapter,
  StoryStageState opening,
  String Function(String)? canonical, [
  bool contiguous = true,
]) {
  final references = Map<String, String>.of(opening.references);
  final current = Map<String, String>.of(opening.current);
  final parts = chapter.parts.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  for (final entry in parts) {
    final part = entry.value;
    if (part.stage == null ||
        part.kind == SpeechKind.temporary ||
        part.kind == SpeechKind.narrator ||
        part.speaker == '对话' ||
        part.speaker == '旁白') {
      continue;
    }
    final name = canonical?.call(part.speaker) ?? part.speaker;
    references.putIfAbsent(name, () => part.stage!);
    current[name] = part.stage!;
  }
  return StoryStageState(
    references: references,
    current: current,
    pending: contiguous ? opening.pending : const {},
    jumpEvidence: contiguous ? opening.jumpEvidence : null,
  );
}

class StoryboardChapter {
  StoryboardChapter._({
    required this.cacheId,
    required this.chapterId,
    required this.title,
    required this.signature,
    required this.position,
    required Map<int, StoryPart> parts,
    required List<StoryUnit> units,
    required List<StoryScene> scenes,
    this.stageEvidence,
    required this.performances,
    required this.speakerProfiles,
    required this.aliasHints,
    required this.identityStates,
    required this.revision,
  }) : parts = Map.unmodifiable(parts),
       units = List.unmodifiable(units),
       scenes = List.unmodifiable(scenes);

  final String cacheId, title, signature;
  final String? chapterId;
  final StoryPosition position;
  final Map<int, StoryPart> parts;
  final List<StoryUnit> units;
  final List<StoryScene> scenes;
  final Map<int, StoryPerformance> performances;
  final StoryStageEvidence? stageEvidence;
  final Map<String, StorySpeakerProfile> speakerProfiles;
  final List<StoryAliasHint> aliasHints;
  final Map<String, StoryIdentityState> identityStates;
  final String revision;

  // Legacy non-guest registrations used the same stable-candidate contract
  // as today's R table. Missing metadata must preserve those identities.
  StoryIdentityState identityState(String name) =>
      identityStates[name] ?? StoryIdentityState.stable;
  String get displayTitle =>
      title.isEmpty ? '第 ${position.chapter + 1} 章' : title;
  int get unitCount => units.isEmpty
      ? parts.keys.fold(0, (count, index) => index >= count ? index + 1 : count)
      : units.length;

  /// Only a locally available, byte-identical spoken source can show excerpts.
  /// The annotation cache deliberately contains no copy of the chapter body.
  StoryboardSource? sourceFor(String text) {
    if (units.isEmpty) return null;
    try {
      final source = StoryboardSource.fromUnits(text, units);
      return source.signature == signature ? source : null;
    } on FormatException {
      return null;
    }
  }

  static StoryboardChapter _decode(String key, Object? value) {
    if (value is! Map ||
        value['chapter'] is! int ||
        value['base'] is! int ||
        (value['chapter'] as int) < 0 ||
        (value['base'] as int) < 0 ||
        value['signature'] is! String ||
        value['parts'] is! List) {
      throw const FormatException('分镜缓存无效');
    }
    final units = <StoryUnit>[];
    final coordinates = value['units'];
    if (coordinates != null) {
      if (coordinates is! List) throw const FormatException('分镜坐标无效');
      var end = 0;
      for (final row in coordinates) {
        if (row is! List ||
            row.length != 3 ||
            row[0] is! int ||
            row[1] is! int ||
            row[0] < end ||
            row[1] <= row[0] ||
            (row[2] != null && row[2] is! String)) {
          throw const FormatException('分镜坐标无效');
        }
        units.add((
          start: row[0] as int,
          end: row[1] as int,
          suggestion: row[2] as String?,
        ));
        end = row[1] as int;
      }
    }
    final count = coordinates == null ? 0x7fffffff : units.length;
    return StoryboardChapter._(
      cacheId: key,
      chapterId: value['chapterId'] is String
          ? value['chapterId'] as String
          : null,
      title: value['title'] is String ? value['title'] as String : '',
      signature: value['signature'] as String,
      position: (chapter: value['chapter'] as int, base: value['base'] as int),
      parts: _decodeParts(value['parts'] as List, count),
      units: units,
      scenes: _decodeScenes(value['scenes'], units.length),
      performances: StoryPerformance.decode(
        value['performances'],
        units.length,
      ),
      stageEvidence: value.containsKey('stageEvidence')
          ? StoryStageEvidence.fromJson(
              value['stageEvidence'],
              value['signature'] as String,
            )
          : null,
      speakerProfiles: _readSpeakerProfiles(value['speakerProfiles']),
      aliasHints: _readAliasHints(value['aliasHints']),
      identityStates: Map.unmodifiable({
        if (value['identityStates'] case final Map states)
          for (final entry in states.entries)
            if (entry.key is String)
              for (final state in StoryIdentityState.values)
                if (entry.value == state.name) entry.key as String: state,
      }),
      revision: value['revision'] is String
          ? value['revision'] as String
          : value['signature'] as String,
    );
  }
}

class StoryboardStageEvent {
  const StoryboardStageEvent({
    required this.chapter,
    required this.unit,
    required this.speaker,
    required this.stage,
    this.reason = '',
    this.evidence = '',
    this.accepted = true,
    this.hasLocation = true,
    this.evidenceOffset,
  });
  final StoryboardChapter chapter;
  final int unit;
  final String speaker, stage;
  final String reason, evidence;
  final bool accepted, hasLocation;
  final int? evidenceOffset;
  int? get offset =>
      evidenceOffset ??
      (unit < chapter.units.length ? chapter.units[unit].start : null);
}

/// Reports partial deletion without hiding the chapters that remain on disk.
class StoryboardCacheDeleteException implements Exception {
  StoryboardCacheDeleteException({
    required Iterable<String> deletedCacheIds,
    required Iterable<String> failedCacheIds,
  }) : deletedCacheIds = Set.unmodifiable(deletedCacheIds),
       failedCacheIds = Set.unmodifiable(failedCacheIds);

  final Set<String> deletedCacheIds, failedCacheIds;

  @override
  String toString() =>
      '分镜缓存已删除 ${deletedCacheIds.length} 章，${failedCacheIds.length} 章删除失败';
}

/// Store labels, coordinates and text digest only. The key is stable when a
/// chapter changes, so regenerating replaces its outdated stage observations.
class StoryboardCache {
  StoryboardCache(this.bookId, this.chapterId, this.position);
  final String bookId, chapterId;
  final StoryPosition position;
  static String _prefix(String bookId) => 'tts_board_v1_${_digest(bookId)}_';
  String get _key => '${_prefix(bookId)}${_digest(chapterId)}';

  Future<StoryStageContext> stageContext(
    StoryboardSource source, {
    String Function(String)? canonical,
  }) async {
    var state = StoryStageState();
    StoryPosition? previous;
    for (final chapter in await chapters(bookId)) {
      final at = chapter.position;
      if (at.chapter > position.chapter ||
          (at.chapter == position.chapter && at.base > position.base)) {
        break;
      }
      final current = chapter.cacheId == _key;
      if (current && chapter.signature != source.signature) continue;
      final contiguous =
          previous == null ||
          at.chapter == previous.chapter + 1 ||
          (at.chapter == previous.chapter && at.base > previous.base);
      final evidence = chapter.stageEvidence;
      if (evidence != null) {
        final resolved = resolveStoryStages(
          current ? evidence.verify(source, chapter.parts) : evidence,
          opening: state,
          contiguous: contiguous,
          canonical: canonical,
          knownNames: chapter.parts.values
              .where(
                (part) =>
                    part.kind != SpeechKind.narrator &&
                    part.kind != SpeechKind.temporary &&
                    part.speaker != '对话',
              )
              .map((part) => part.speaker)
              .toSet(),
        );
        if (current) return StoryStageContext(state, resolved);
        state = resolved.state;
      } else {
        if (current) return StoryStageContext(state, null);
        state = _legacyStageState(chapter, state, canonical, contiguous);
      }
      previous = at;
    }
    return StoryStageContext(state, null);
  }

  static Future<List<StoryboardChapter>> chapters(String bookId) async {
    final prefs = await SharedPreferences.getInstance();
    final chapters = <StoryboardChapter>[];
    for (final key in prefs.getKeys().where(
      (key) => key.startsWith(_prefix(bookId)),
    )) {
      final raw = prefs.get(key);
      if (raw is! String) continue;
      try {
        chapters.add(StoryboardChapter._decode(key, jsonDecode(raw)));
      } on FormatException {
        // One damaged optional annotation does not hide other cached chapters.
      }
    }
    chapters.sort((a, b) {
      final chapter = a.position.chapter.compareTo(b.position.chapter);
      final base = a.position.base.compareTo(b.position.base);
      return chapter != 0
          ? chapter
          : base != 0
          ? base
          : a.cacheId.compareTo(b.cacheId);
    });
    return List.unmodifiable(chapters);
  }

  static List<StoryboardStageEvent> timeline(
    List<StoryboardChapter> chapters, {
    String Function(String)? canonical,
  }) {
    final ordered = List<StoryboardChapter>.of(chapters)
      ..sort(
        (a, b) => a.position.chapter == b.position.chapter
            ? a.position.base.compareTo(b.position.base)
            : a.position.chapter.compareTo(b.position.chapter),
      );
    final latest = <String, String>{};
    final events = <StoryboardStageEvent>[];
    var state = StoryStageState();
    StoryPosition? previous;
    for (final chapter in ordered) {
      final at = chapter.position;
      final contiguous =
          previous == null ||
          at.chapter == previous.chapter + 1 ||
          (at.chapter == previous.chapter && at.base > previous.base);
      final evidence = chapter.stageEvidence;
      if (evidence != null) {
        final resolution = resolveStoryStages(
          evidence,
          opening: state,
          contiguous: contiguous,
          canonical: canonical,
          knownNames: chapter.parts.values
              .where(
                (part) =>
                    part.kind != SpeechKind.narrator &&
                    part.kind != SpeechKind.temporary &&
                    part.speaker != '对话',
              )
              .map((part) => part.speaker)
              .toSet(),
        );
        state = resolution.state;
        for (final decision in resolution.decisions) {
          final fact = decision.fact;
          final unit = chapter.units.indexWhere(
            (unit) => unit.end > fact.offset,
          );
          events.add(
            StoryboardStageEvent(
              chapter: chapter,
              unit: fact.unit ?? (unit < 0 ? 0 : unit),
              speaker: fact.kind == 'j'
                  ? '主线'
                  : canonical?.call(fact.speaker) ?? fact.speaker,
              stage: fact.stage ?? '待确认',
              reason: decision.reason,
              evidence: fact.evidence,
              accepted: decision.accepted,
              evidenceOffset: fact.offset,
            ),
          );
        }
        for (final issue in evidence.issues) {
          events.add(
            StoryboardStageEvent(
              chapter: chapter,
              unit: 0,
              speaker: '阶段复核',
              stage: '未采用',
              reason: issue,
              accepted: false,
              hasLocation: false,
            ),
          );
        }
        previous = at;
        continue;
      }
      state = _legacyStageState(chapter, state, canonical, contiguous);
      previous = at;
      final parts = chapter.parts.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      for (final part in parts) {
        final value = part.value;
        final name = canonical?.call(value.speaker) ?? value.speaker;
        if (value.stage == null ||
            value.kind == SpeechKind.temporary ||
            value.kind == SpeechKind.narrator ||
            name == '旁白' ||
            name == '对话' ||
            latest[name] == value.stage) {
          continue;
        }
        latest[name] = value.stage!;
        events.add(
          StoryboardStageEvent(
            chapter: chapter,
            unit: part.key,
            speaker: name,
            stage: value.stage!,
          ),
        );
      }
    }
    events.sort((a, b) {
      final chapter = a.chapter.position.chapter.compareTo(
        b.chapter.position.chapter,
      );
      if (chapter != 0) return chapter;
      final base = a.chapter.position.base.compareTo(b.chapter.position.base);
      if (base != 0) return base;
      final offset = (a.hasLocation ? a.offset ?? 0x7fffffff : 0x7fffffff)
          .compareTo(b.hasLocation ? b.offset ?? 0x7fffffff : 0x7fffffff);
      return offset != 0 ? offset : a.speaker.compareTo(b.speaker);
    });
    return List.unmodifiable(events);
  }

  static Future<int> clearBook(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs
        .getKeys()
        .where((key) => key.startsWith(_prefix(id)))
        .toList();
    return clearChapters(id, keys);
  }

  /// Cache ids come from [chapters], including legacy entries without a
  /// chapter id. Validate the whole selection before changing any preference.
  static Future<int> clearChapters(String id, Iterable<String> cacheIds) async {
    final keys = cacheIds.toSet();
    final prefix = _prefix(id);
    if (keys.any((key) => !key.startsWith(prefix))) {
      throw ArgumentError.value(cacheIds, 'cacheIds', '分镜缓存不属于当前书籍');
    }
    final prefs = await SharedPreferences.getInstance();
    final deleted = <String>{}, failed = <String>{};
    for (final key in keys) {
      if (!prefs.containsKey(key)) continue;
      try {
        if (await prefs.remove(key)) {
          deleted.add(key);
        } else {
          failed.add(key);
        }
      } catch (_) {
        failed.add(key);
      }
    }
    if (failed.isNotEmpty) {
      // Legacy SharedPreferences updates its in-memory map before awaiting the
      // platform write. Reload so failed removals remain visible and retryable.
      await prefs.reload();
      throw StoryboardCacheDeleteException(
        deletedCacheIds: deleted,
        failedCacheIds: failed,
      );
    }
    return deleted.length;
  }

  Future<void> save(
    StoryboardSource source,
    Map<int, StoryPart> parts, {
    String title = '',
    List<StoryScene> scenes = const [],
    StoryStageEvidence? stageEvidence,
    Map<int, StoryPerformance> performances = const {},
    Map<String, StorySpeakerProfile> speakerProfiles = const {},
    List<StoryAliasHint> aliasHints = const [],
    Map<String, StoryIdentityState>? identityStates,
    void Function()? beforeInsert,
  }) async {
    // Revalidate callers before any persistent changes are made.
    source.decode(
      jsonEncode({
        'parts': [
          for (final e in parts.entries)
            [e.key + 1, e.value.kind.name, e.value.speaker, e.value.stage],
        ],
      }),
    );
    _decodeScenes([
      for (final scene in scenes) scene.toJson(),
    ], source.units.length);
    final directions = [
      for (final e in performances.entries) e.value.toJson(e.key),
    ];
    StoryPerformance.decode(directions, source.units.length);
    final prefs = await SharedPreferences.getInstance();
    final data = jsonEncode({
      'signature': source.signature,
      'revision': DateTime.now().microsecondsSinceEpoch.toRadixString(36),
      'chapterId': chapterId,
      'title': title,
      'chapter': position.chapter,
      'base': position.base,
      'units': [
        for (final unit in source.units)
          [unit.start, unit.end, unit.suggestion],
      ],
      if (scenes.isNotEmpty)
        'scenes': [for (final scene in scenes) scene.toJson()],
      if (directions.isNotEmpty) 'performances': directions,
      if (speakerProfiles.isNotEmpty)
        'speakerProfiles': {
          for (final e in speakerProfiles.entries) e.key: e.value.toJson(),
        },
      if (aliasHints.isNotEmpty)
        'aliasHints': [for (final hint in aliasHints) hint.toJson()],
      // NG registers new non-guest R entries as STABLE_CANDIDATE. Callers
      // restoring provisional identities can retain their pending state.
      'identityStates': {
        for (final part in parts.values)
          if (part.kind != SpeechKind.narrator &&
              part.kind != SpeechKind.temporary)
            part.speaker:
                (identityStates == null
                        ? StoryIdentityState.stable
                        : identityStates[part.speaker] ??
                              StoryIdentityState.pending)
                    .name,
      },
      if (stageEvidence != null)
        'stageEvidence': stageEvidence.verify(source, parts).toJson(),
      'parts': [
        for (final e in parts.entries)
          [
            e.key + 1,
            e.value.kind.name,
            e.value.speaker,
            stageEvidence == null ? e.value.stage : null,
          ],
      ],
    });
    // A background request may finish after a manual edit. Do the final
    // consent and existence checks without awaiting before the write.
    if (beforeInsert != null) {
      beforeInsert();
      if (prefs.containsKey(_key)) return;
    }
    if (!await prefs.setString(_key, data)) throw StateError('分镜保存失败');
  }

  Future<
    ({
      StoryboardSource source,
      Map<int, StoryPart>? parts,
      Map<String, String> stages,
      Map<int, StoryPerformance> performances,
      List<StoryScene> scenes,
    })
  >
  load(
    StoryboardSource source, {
    StoryboardSource Function()? legacySource,
    bool invalidateMismatch = true,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = _prefix(bookId);
    final stages = <String, String>{};
    Map<int, StoryPart>? parts;
    Map<int, StoryPerformance> performances = const {};
    List<StoryScene> scenes = const [];
    final previous = <({int chapter, int base, List rows})>[];
    for (final key in prefs.getKeys().where((key) => key.startsWith(prefix))) {
      final raw = prefs.get(key);
      if (raw is! String) continue;
      try {
        final json = jsonDecode(raw);
        if (json is! Map ||
            json['chapter'] is! int ||
            json['base'] is! int ||
            json['parts'] is! List) {
          continue;
        }
        final chapter = json['chapter'] as int;
        final base = json['base'] as int;
        if (key == _key) {
          if (json['signature'] != source.signature &&
              json['signature'] == source.forGeneration.signature) {
            source = source.forGeneration;
          }
          if (json['signature'] != source.signature && legacySource != null) {
            final legacy = legacySource();
            if (json['signature'] == legacy.signature) {
              source = legacy;
            } else if (json['signature'] == legacy.forGeneration.signature) {
              source = legacy.forGeneration;
            }
          }
          if (json['signature'] != source.signature && json['units'] is List) {
            // T/V additions and newer splitters have their own validated UTF-16
            // coordinates. Reuse them only with byte-identical chapter text.
            final cached = StoryboardChapter._decode(
              key,
              json,
            ).sourceFor(source.text);
            if (cached != null) source = cached;
          }
          if (json['signature'] == source.signature) {
            parts = source.decode(raw);
            scenes = _decodeScenes(json['scenes'], source.units.length);
            performances = StoryPerformance.decode(
              json['performances'],
              source.units.length,
            );
          } else if (invalidateMismatch) {
            await prefs.remove(key);
          }
        } else if (chapter < position.chapter ||
            chapter == position.chapter && base < position.base) {
          previous.add((
            chapter: chapter,
            base: base,
            rows: json['parts'] as List,
          ));
        }
      } on FormatException {
        // A broken optional cache must never prevent normal speech.
        continue;
      }
    }
    previous.sort(
      (a, b) => a.chapter == b.chapter
          ? a.base.compareTo(b.base)
          : a.chapter.compareTo(b.chapter),
    );
    for (final p in previous) {
      final latest = <String, int>{};
      for (final row in p.rows) {
        if (row is! List ||
            row.length != 4 ||
            row[0] is! int ||
            row[2] is! String ||
            !voiceStages.contains(row[3]) ||
            row[1] == 'temporary' ||
            row[1] == 'narrator' ||
            row[2] == '对话' ||
            row[2] == '旁白') {
          continue;
        }
        final name = row[2] as String;
        if ((latest[name] ?? 0) >= row[0]) continue;
        latest[name] = row[0] as int;
        stages[name] = row[3] as String;
      }
    }
    return (
      source: source,
      parts: parts,
      stages: stages,
      performances: performances,
      scenes: scenes,
    );
  }
}
