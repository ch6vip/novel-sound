import 'dart:convert';

import 'read_aloud_storyboard.dart';

/// Admit optional identity and stage context against the complete serialized
/// prompt. The chapter itself is always retained, including every candidate.
Map<String, dynamic> buildStoryboardContext({
  required StoryboardSource chapter,
  required Map<String, String> hints,
  required StoryStageState stages,
  required bool Function(String encoded) fits,
  String previousTail = '',
  bool previousWindow = false,
}) {
  final selectedHints = <String, String>{};
  final data = <String, dynamic>{
    '紧凑分镜正文': chapter.compactPrompt(selectedHints),
    '已知身体阶段': <String, String>{},
    '原声参考阶段': <String, String>{},
    '前序主线变化待复核人物': <String>[],
  };
  if (!fits(jsonEncode(data))) {
    throw const FormatException('完整章节超过配置的模型上下文窗口，请核对窗口设置或改用支持更长上下文的模型');
  }
  bool admit(String field, Object value) {
    final before = data[field];
    data[field] = value;
    if (fits(jsonEncode(data))) return true;
    if (before == null) {
      data.remove(field);
    } else {
      data[field] = before;
    }
    return false;
  }

  int mention(String name) {
    var first = chapter.text.indexOf(name);
    for (final hint in hints.entries) {
      if (hint.value != name) continue;
      final at = chapter.text.indexOf(hint.key);
      if (at >= 0 && (first < 0 || at < first)) first = at;
    }
    return first;
  }

  final names = {
    ...hints.values,
    ...stages.current.keys,
    ...stages.references.keys,
    ...stages.pending,
  }.toList();
  final mentions = {for (final name in names) name: mention(name)};
  final order = {for (final (i, name) in names.indexed) name: i};
  names.sort((a, b) {
    final left = mentions[a]!, right = mentions[b]!;
    if (left >= 0 && right < 0) return -1;
    if (right >= 0 && left < 0) return 1;
    if (left >= 0 && left != right) return left.compareTo(right);
    return order[a]!.compareTo(order[b]!);
  });

  void addHints(String name, {bool? mentioned}) {
    for (final entry in hints.entries.where(
      (entry) =>
          entry.value == name &&
          (mentioned == null || chapter.text.contains(entry.key) == mentioned),
    )) {
      final candidate = {...selectedHints, entry.key: entry.value};
      if (admit('紧凑分镜正文', chapter.compactPrompt(candidate))) {
        selectedHints.addAll(candidate);
      }
    }
  }

  void addRole(String name, {bool mentionedHintsOnly = false}) {
    addHints(name, mentioned: mentionedHintsOnly ? true : null);
    for (final (field, values) in [
      ('已知身体阶段', stages.current),
      ('原声参考阶段', stages.references),
    ]) {
      if (values[name] case final stage?) {
        admit(field, {...data[field] as Map<String, String>, name: stage});
      }
    }
    if (stages.pending.contains(name)) {
      admit('前序主线变化待复核人物', [...data['前序主线变化待复核人物'] as List<String>, name]);
    }
  }

  // A chapter's named speakers and their stages precede background identities.
  for (final name in names.where((name) => mentions[name]! >= 0)) {
    addRole(name, mentionedHintsOnly: true);
  }
  if (stages.jumpEvidence case final evidence?) {
    admit('前序主线变化证据（不属于本章）', evidence);
  }
  // The newest whole paragraphs can still fit when the entire tail cannot.
  // Never shorten the current chapter to make room for historical context.
  final paragraphs = previousTail.split('\n');
  for (var start = 0; start < paragraphs.length; start++) {
    final tail = paragraphs.skip(start).join('\n').trim();
    if (tail.isNotEmpty &&
        admit(previousWindow ? '前段末尾（仅供衔接）' : '前章末尾（仅供衔接）', tail)) {
      break;
    }
  }
  for (final name in names.where((name) => mentions[name]! >= 0)) {
    addHints(name, mentioned: false);
  }
  for (final name in names.where((name) => mentions[name]! < 0)) {
    addRole(name);
  }
  return data;
}
