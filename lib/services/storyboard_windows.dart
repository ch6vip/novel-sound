import 'read_aloud_storyboard.dart';
import 'story_performance.dart';
import 'storyboard_dialogue.dart';

typedef StoryboardWindow = ({int start, int end, StoryboardSource source});

/// Prefer whole paragraphs. A long paragraph can use complete local units,
/// while an indivisible dialogue is rejected before any request is sent.
List<StoryboardWindow> planStoryboardWindows(
  StoryboardSource source,
  bool Function(StoryboardSource source) fits,
) {
  if (fits(source)) {
    return [(start: 0, end: source.text.length, source: source)];
  }
  final ranges = <({int start, int end})>[
    for (final unit in source.units) (start: unit.start, end: unit.end),
    ...storyboardDialogueSpans(source.text),
  ]..sort((a, b) => a.start.compareTo(b.start));
  final protected = <({int start, int end})>[];
  for (final range in ranges) {
    if (protected.isNotEmpty && range.start < protected.last.end) {
      final previous = protected.removeLast();
      protected.add((
        start: previous.start,
        end: range.end > previous.end ? range.end : previous.end,
      ));
    } else {
      protected.add(range);
    }
  }
  bool canEndAt(int end) {
    var low = 0, high = protected.length - 1;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      if (protected[mid].start < end) {
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return high < 0 || protected[high].end <= end;
  }

  final paragraphs = [
    for (final match in RegExp('\n').allMatches(source.text))
      if (match.end < source.text.length && canEndAt(match.end)) match.end,
    source.text.length,
  ];
  final boundaries = {
    ...paragraphs,
    for (final unit in source.units)
      if (canEndAt(unit.end)) unit.end,
  }.toList()..sort();
  final windows = <StoryboardWindow>[];
  var cursor = 0;
  while (cursor < source.text.length) {
    StoryboardWindow? choose(List<int> ends) {
      var low = 0, high = ends.length - 1;
      StoryboardWindow? selected;
      while (low <= high) {
        final mid = (low + high) ~/ 2;
        final end = ends[mid];
        if (end <= cursor) {
          low = mid + 1;
          continue;
        }
        final candidate = source.window(cursor, end);
        if (fits(candidate)) {
          selected = (start: cursor, end: end, source: candidate);
          low = mid + 1;
        } else {
          high = mid - 1;
        }
      }
      return selected;
    }

    final selected = choose(paragraphs) ?? choose(boundaries);
    if (selected == null) {
      throw const FormatException('单个完整对白或分镜片段超过模型窗口，未发送分镜请求。请核对窗口或选择更长上下文模型');
    }
    windows.add(selected);
    cursor = selected.end;
  }
  return List.unmodifiable(windows);
}

StoryboardResult mergeStoryboardWindows(
  StoryboardSource original,
  List<StoryboardWindow> windows,
  List<StoryboardResult> results,
) {
  if (windows.length != results.length || windows.isEmpty) {
    throw const FormatException('分镜窗口结果不完整');
  }
  final units = <StoryUnit>[];
  final parts = <int, StoryPart>{};
  final scenes = <StoryScene>[];
  final performances = <int, StoryPerformance>{};
  final facts = <StoryStageFact>[];
  final issues = <String>[];
  final profiles = <String, StorySpeakerProfile>{};
  final conflictingGenders = <String>{}, conflictingAges = <String>{};
  final aliases = <StoryAliasHint>[];
  var previousEnd = 0, warnings = 0;
  for (final (i, window) in windows.indexed) {
    if (window.start != previousEnd ||
        window.end > original.text.length ||
        window.source.text !=
            original.text.substring(window.start, window.end)) {
      throw const FormatException('分镜窗口缺少或重复了原文');
    }
    final result = results[i], source = results[i].source ?? window.source;
    if (source.text != window.source.text) {
      throw const FormatException('分镜窗口正文发生变化');
    }
    final base = units.length;
    units.addAll([
      for (final unit in source.units)
        (
          start: unit.start + window.start,
          end: unit.end + window.start,
          suggestion: unit.suggestion,
        ),
    ]);
    parts.addAll(
      result.parts.map((index, part) => MapEntry(base + index, part)),
    );
    scenes.addAll([
      for (final scene in result.scenes)
        StoryScene(
          start: scene.start + base,
          end: scene.end + base,
          title: scene.title,
          location: scene.location,
          time: scene.time,
        ),
    ]);
    performances.addAll(
      result.performances.map((index, value) => MapEntry(base + index, value)),
    );
    for (final fact in result.stageEvidence?.facts ?? <StoryStageFact>[]) {
      facts.add(
        StoryStageFact(
          kind: fact.kind,
          speaker: fact.speaker,
          offset: fact.offset + window.start,
          evidenceStart: fact.evidenceStart + window.start,
          evidence: fact.evidence,
          stage: fact.stage,
          end: fact.end == null ? null : fact.end! + window.start,
          unit: fact.unit == null ? null : fact.unit! + base,
          cause: fact.cause,
        ),
      );
    }
    issues.addAll(result.stageEvidence?.issues ?? const []);
    for (final entry in result.speakerProfiles.entries) {
      final before = profiles[entry.key], value = entry.value;
      if (before?.gender != null &&
          value.gender != null &&
          before!.gender != value.gender) {
        conflictingGenders.add(entry.key);
      }
      if (before?.ageBand != null &&
          value.ageBand != null &&
          before!.ageBand != value.ageBand) {
        conflictingAges.add(entry.key);
      }
      // Conflicting observations are not promoted to a stable fact.
      profiles[entry.key] = StorySpeakerProfile(
        gender: conflictingGenders.contains(entry.key)
            ? null
            : value.gender ?? before?.gender,
        ageBand: conflictingAges.contains(entry.key)
            ? null
            : value.ageBand ?? before?.ageBand,
        voiceGenderHint: value.voiceGenderHint ?? before?.voiceGenderHint,
      );
    }
    aliases.addAll(result.aliasHints);
    warnings += result.optionalWarnings;
    previousEnd = window.end;
  }
  if (previousEnd != original.text.length) {
    throw const FormatException('分镜窗口未覆盖完整章节');
  }
  final source = StoryboardSource.fromUnits(original.text, units);
  final evidence = facts.isEmpty && issues.isEmpty
      ? null
      : StoryStageEvidence(
          protocol: 'facts2',
          signature: source.signature,
          facts: facts,
          issues: issues,
        ).verify(source, parts);
  return StoryboardResult(
    parts,
    scenes,
    source: source,
    performances: Map.unmodifiable(performances),
    stageEvidence: evidence,
    speakerProfiles: Map.unmodifiable(profiles),
    aliasHints: List.unmodifiable(aliases),
    optionalWarnings: warnings + (evidence?.issues.length ?? 0),
  );
}
