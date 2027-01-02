import 'dart:convert';

import 'package:flutter/foundation.dart';

@immutable
class HttpTtsVoiceStyle {
  const HttpTtsVoiceStyle(this.id, this.name, {this.value, this.tag});

  final String id, name;
  final String? value, tag;
  String get scriptValue => value ?? id;
  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'value': ?value,
    'tag': ?tag,
  };
}

/// A speaker (tone ID) or emotion (tag) from a Legado HTTP TTS catalog.
@immutable
class HttpTtsOption {
  const HttpTtsOption(
    this.id,
    this.name, {
    this.group,
    this.tags = const [],
    this.language,
    this.gender,
    this.style,
    this.sampleText,
    this.extra = const {},
  });

  final String id;
  final String name;
  final String? group;
  final List<String> tags;
  final String? language, gender, style, sampleText;
  final Map<String, Object?> extra;

  List<HttpTtsVoiceStyle> get styles {
    final raw = extra['styles'];
    String? text(Object? value) =>
        value is String || value is num || value is bool
        ? value.toString().trim().nullIfEmpty
        : null;
    HttpTtsVoiceStyle? parse(Object? value, String fallback) {
      if (value is Map) {
        final id =
            text(value['id']) ??
            text(value['value']) ??
            text(value['name']) ??
            fallback;
        if (id.isEmpty) {
          return null;
        }
        return HttpTtsVoiceStyle(
          id,
          text(value['name']) ?? text(value['label']) ?? id,
          value: text(value['value']),
          tag: text(value['tag']),
        );
      }
      final label = text(value);
      return label == null
          ? null
          : HttpTtsVoiceStyle(
              fallback.isEmpty ? label : fallback,
              label,
              value: label,
            );
    }

    final result = <String, HttpTtsVoiceStyle>{};
    void add(Object? value, String fallback) {
      final option = parse(value, fallback);
      if (option != null) {
        result.putIfAbsent(option.id, () => option);
      }
    }

    if (raw is List) {
      for (var i = 0; i < raw.length; i++) {
        add(raw[i], '$i');
      }
    } else if (raw is Map) {
      for (final item in raw.entries) {
        add(item.value, item.key.toString());
      }
    } else if (raw is String) {
      for (final value in raw.split(RegExp(r'[,，|/]'))) {
        add(value.trim(), value.trim());
      }
    }
    return List.unmodifiable(result.values);
  }

  HttpTtsVoiceStyle? styleById(String? id) => id == null || id.isEmpty
      ? null
      : styles
            .where((style) => style.id == id || style.value == id)
            .firstOrNull;

  Map<String, Object?> scriptVoice({HttpTtsVoiceStyle? selectedStyle}) => {
    'id': id,
    'name': name,
    'language': language,
    'gender': gender,
    'style': selectedStyle?.name ?? style,
    'style_id': selectedStyle?.id,
    'style_value': selectedStyle?.scriptValue,
    'style_tag': selectedStyle?.tag,
    'selected_style': selectedStyle?.toJson(),
    'tags': tags,
    'sample_text': sampleText,
    'extra': extra,
  };

  String get label => [?group, name, ...tags].join(' · ');

  Map<String, Object> toJson({required bool speaker}) => {
    (speaker ? 'toneID' : 'emotionTag'): id,
    (speaker ? 'speakerName' : 'emotionName'): name,
    'groupName': ?group,
    if (tags.isNotEmpty) 'tags': tags,
    'language': ?language,
    'gender': ?gender,
    'style': ?style,
    'sample_text': ?sampleText,
    if (extra.isNotEmpty) 'extra': extra,
  };

  static List<HttpTtsOption> parse(Map raw, {required bool speaker}) {
    final keys = speaker
        ? const ['speakersJson', 'speakers', 'voices']
        : const ['emotionsJson', 'emotions'];
    Object? catalog;
    for (final key in keys) {
      final value = raw[key];
      if (value == null || value == '' || value == 'null') {
        continue;
      }
      catalog = value is String ? jsonDecode(value) : value;
      break;
    }
    if (catalog == null) {
      return const [];
    }
    final entries = catalog is List ? catalog : [catalog];
    final result = <String, HttpTtsOption>{};
    const invalid = FormatException('说话人和情绪目录需要提供有效的名称和标识');

    String? read(Map item, List<String> keys) {
      for (final key in keys) {
        final value = item[key];
        if (value is! String && value is! num) {
          continue;
        }
        final text = value.toString().trim();
        if (text.length > 256 || text.contains(RegExp(r'[\r\n]'))) {
          throw invalid;
        }
        if (text.isNotEmpty) {
          return text;
        }
      }
      return null;
    }

    for (final entry in entries) {
      if (entry is! Map) {
        throw invalid;
      }
      final items = entry['items'];
      if (items != null && items is! List) {
        throw invalid;
      }
      final group = items == null
          ? null
          : read(entry, const ['groupName', 'group', 'name']);
      for (final item in (items is List ? items : [entry])) {
        if (item is! Map) {
          throw invalid;
        }
        final id = read(
          item,
          speaker
              ? const [
                  'toneID',
                  'toneId',
                  'tone_id',
                  'speakerId',
                  'id',
                  'value',
                ]
              : const ['emotionTag', 'tag', 'value'],
        );
        final name = read(
          item,
          speaker
              ? const ['speakerName', 'name', 'displayName']
              : const ['emotionName', 'name'],
        );
        if (id == null || name == null) {
          throw invalid;
        }
        final tags = item['tags'];
        final rawExtra = item['extra'];
        if (rawExtra != null && rawExtra is! Map) {
          throw invalid;
        }
        final extra = <String, Object?>{
          if (rawExtra is Map)
            for (final entry in rawExtra.entries)
              if (entry.key is String) entry.key as String: entry.value,
          if (item['styles'] != null &&
              !(rawExtra is Map && rawExtra.containsKey('styles')))
            'styles': item['styles'],
        };
        result.putIfAbsent(
          id,
          () => HttpTtsOption(
            id,
            name,
            group: group ?? read(item, const ['groupName', 'group']),
            tags: tags is List
                ? List.unmodifiable(tags.whereType<String>())
                : const [],
            language: read(item, const ['language']),
            gender: read(item, const ['gender']),
            style: read(item, const ['style']),
            sampleText: item['sample_text'] is String
                ? item['sample_text'] as String
                : item['sampleText'] is String
                ? item['sampleText'] as String
                : null,
            extra: Map.unmodifiable(extra),
          ),
        );
      }
    }
    return List.unmodifiable(result.values);
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}
