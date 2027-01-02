import 'dart:convert';

import 'package:characters/characters.dart';

// NG TtsCapabilityRegistry v1. Never include provider-supplied labels in the
// system prompt. Only the fields selected from this allowlist are requested.
const _performanceKeys = {
  'scene_context': 'sceneContext',
  'performance_instruction': 'performanceInstruction',
  'style_tags': 'styleTags',
  'emotion': 'emotion',
  'emotion_intensity': 'emotionIntensity',
};

Set<String> storyboardScriptFields(Iterable<String> capabilities) {
  final fields = <String>{};
  for (final raw in capabilities) {
    final key = raw.trim().toLowerCase().split('@').first;
    if (_performanceKeys[key] case final field?) fields.add(field);
  }
  if (fields.contains('performanceInstruction')) fields.add('sceneContext');
  if (fields.contains('emotionIntensity')) fields.add('emotion');
  return fields;
}

String storyboardPerformancePrompt(Set<String>? supported) {
  const examples = <String, Object>{
    'performanceInstruction': '压低声音，句末停顿',
    'sceneContext': '夜里轻声交谈',
    'styleTags': ['低声'],
    'emotion': '紧张',
    'emotionIntensity': 0.6,
  };
  final selected = {
    for (final field in examples.entries)
      if (supported == null || supported.contains(field.key))
        field.key: field.value,
  };
  if (selected.isEmpty) return '';
  return '在顶层增加performances数组，仅为有明确语气或场景证据的角色片段添加表演提示。'
      '每项包含unit（片段编号）和以下可选字段：${jsonEncode(selected)}，不要返回其他表演字段。'
      '同一编号最多一项。只写简短自然语言，不复述原文，不含控制符。指令最多160字、场景200字、风格最多6个且每个24字以内、情绪32字以内、强度0到1，无依据的字段省略。';
}

/// A cue can direct the synthesizer but cannot replace the spoken text, select
/// a speaker or decide the source range. Indices on the wire are one-based.
class StoryPerformance {
  const StoryPerformance._(
    this.instruction,
    this.emotion,
    this.intensity,
    this.styles,
    this.context,
  );
  final String instruction, emotion, context;
  final double? intensity;
  final List<String> styles;

  StoryPerformance? retaining(Set<String> fields) {
    final result = StoryPerformance._(
      fields.contains('performanceInstruction') ? instruction : '',
      fields.contains('emotion') ? emotion : '',
      fields.contains('emotionIntensity') ? intensity : null,
      fields.contains('styleTags') ? styles : const [],
      fields.contains('sceneContext') ? context : '',
    );
    return result.instruction.isEmpty &&
            result.emotion.isEmpty &&
            result.intensity == null &&
            result.styles.isEmpty &&
            result.context.isEmpty
        ? null
        : result;
  }

  String get description => [
    if (emotion.isNotEmpty) emotion,
    if (intensity != null) '强度 ${(intensity! * 100).round()}%',
    ...styles,
    if (instruction.isNotEmpty) instruction,
    if (context.isNotEmpty) context,
  ].join(' · ');

  Map<String, Object> toJson(int unit) => {
    'unit': unit + 1,
    if (instruction.isNotEmpty) 'performanceInstruction': instruction,
    if (emotion.isNotEmpty) 'emotion': emotion,
    'emotionIntensity': ?intensity,
    if (styles.isNotEmpty) 'styleTags': styles,
    if (context.isNotEmpty) 'sceneContext': context,
  };

  /// Optional model cues are independent of speaker and source attribution.
  /// Discard invalid fields without losing other cues. Repeated valid unit
  /// numbers are ambiguous, so none of their entries may direct synthesis.
  static Map<int, StoryPerformance> decodeOptional(Object? raw, int count) {
    if (raw is! List || count <= 0) return const {};
    String label(Object? value, int max) {
      if (value is! String ||
          value.characters.length > max ||
          value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        return '';
      }
      return value.trim();
    }

    final result = <int, StoryPerformance>{};
    final seen = <int>{};
    for (final row in raw) {
      if (row is! Map || row['unit'] is! int) continue;
      final index = (row['unit'] as int) - 1;
      if (index < 0 || index >= count) continue;
      if (!seen.add(index)) {
        result.remove(index);
        continue;
      }
      final instruction = label(row['performanceInstruction'], 160);
      final emotion = label(row['emotion'], 32);
      final context = label(row['sceneContext'], 200);
      final tags = row['styleTags'];
      final styles = tags is List
          ? tags
                .map((tag) => label(tag, 24))
                .where((tag) => tag.isNotEmpty)
                .toSet()
                .take(6)
                .toList(growable: false)
          : const <String>[];
      final level = row['emotionIntensity'];
      final intensity =
          level is num && level.isFinite && level >= 0 && level <= 1
          ? level.toDouble()
          : null;
      if (instruction.isEmpty &&
          emotion.isEmpty &&
          context.isEmpty &&
          styles.isEmpty &&
          intensity == null) {
        continue;
      }
      result[index] = StoryPerformance._(
        instruction,
        emotion,
        intensity,
        List.unmodifiable(styles),
        context,
      );
    }
    return Map.unmodifiable(result);
  }

  static Map<int, StoryPerformance> decode(Object? raw, int count) {
    if (raw == null) return const {};
    if (raw is! List || raw.length > count) {
      throw const FormatException('分镜表演片段数量无效');
    }
    String label(Object? v, int max) {
      if (v == null) return '';
      if (v is! String ||
          v.characters.length > max ||
          v.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        throw const FormatException('分镜表演信息过长或包含无效字符');
      }
      return v.trim();
    }

    final result = <int, StoryPerformance>{};
    for (final row in raw) {
      if (row is! Map || row['unit'] is! int) {
        throw const FormatException('缺少表演片段编号');
      }
      final index = (row['unit'] as int) - 1;
      final tags = row['styleTags'] ?? const [];
      final level = row['emotionIntensity'];
      if (index < 0 ||
          index >= count ||
          result.containsKey(index) ||
          tags is! List ||
          tags.length > 6 ||
          (level != null &&
              (level is! num || !level.isFinite || level < 0 || level > 1))) {
        throw const FormatException('表演片段、风格或情绪强度无效');
      }
      final styles = tags
          .map((v) => label(v, 24))
          .where((s) => s.isNotEmpty)
          .toSet();
      result[index] = StoryPerformance._(
        label(row['performanceInstruction'], 160),
        label(row['emotion'], 32),
        (level as num?)?.toDouble(),
        List.unmodifiable(styles),
        label(row['sceneContext'], 200),
      );
    }
    return Map.unmodifiable(result);
  }
}
