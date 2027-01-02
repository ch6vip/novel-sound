// Portrait presets and per-book selection follow NG 18f1160b PortraitStyleStore.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ReaderAiSceneStyle {
  const ReaderAiSceneStyle(this.label, this.prompt);
  final String label;
  final String prompt;
}

const portraitTemplates = <String, ReaderAiSceneStyle>{
  'campus': ReaderAiSceneStyle(
    '清透校园插画',
    '清透的校园小说人物插画。用纤细线条表现眼神和神态，淡彩、柔和的日光、通透留白，衣物褶皱自然。保留人物原本年龄和服装。',
  ),
  'cel_animation': ReaderAiSceneStyle(
    '日式赛璐璐动画',
    '日式赛璐璐动画人物设定图。线条干净，发束和服装以大色块分组，用两到三层清晰的硬边阴影表现体积，强调眼神和姿态。',
  ),
  'donghua_2d': ReaderAiSceneStyle(
    '电影感二维国漫',
    '二维国漫电影人物立绘。线稿利落有变化，五官、发型和衣料层次清晰，冷暖光影勾勒人物剪影，保留东方人物的年龄与气质。',
  ),
  'donghua_3d': ReaderAiSceneStyle(
    '三维国风幻想',
    '国风幻想动画的半写实三维人物。发丝成束，肤色自然，布料、刺绣与金属有不同质感，用柔和主光和轮廓光凸显造型。',
  ),
  'urban_3d': ReaderAiSceneStyle(
    '三维都市动画',
    '都市题材半写实三维动画人设。比例自然，眼神生动，皮肤、头发与衣料有细腻的材质变化，柔和漫射光，克制的反光。',
  ),
};

Map<String, ReaderAiSceneStyle> get portraitStyles =>
    PortraitStyleStore.instance.enabled;

// A compatible endpoint may have private model IDs. Never silently submit
// a generation without a reference if the requested edit is unsupported.
bool portraitReferenceSupported(String modelId) =>
    modelId.trim().toLowerCase().split('/').last != 'dall-e-3';

String characterPortraitPrompt({
  required String name,
  required String description,
  String gender = '',
  String? styleId,
  bool hasReference = false,
}) {
  final style = portraitStyles[styleId];
  if (styleId != null && styleId.isNotEmpty && style == null) {
    throw const FormatException('所选画风已停用，请重新选择');
  }
  return [
    if (gender == '男' || gender == '女')
      '角色为$gender性。保持本人面部特征，服装和神态遵照下面的描述，即使换装也保持同一人物。',
    '为小说人物「${name.trim()}」绘制单人立绘。完整呈现人物外貌和服饰，背景简洁，不添加文字、水印或边框。',
    description.trim(),
    if (style != null) style.prompt,
    if (hasReference) '所附图片仅作为同一人物的容貌参考，保留五官、脸型、肤色和体型。服装、姿态与发式以这一次的造型描述为准。',
  ].join('\n');
}

class PortraitStyleStore extends ChangeNotifier {
  static final instance = PortraitStyleStore();
  static const _key = 'read_aloud_portrait_styles_v1';
  Map<String, ReaderAiSceneStyle> _all = portraitTemplates;
  Set<String> _disabled = const {};
  Future<void>? _loading;
  SharedPreferences? _preferences;
  Future<void>? _pending;

  Map<String, ReaderAiSceneStyle> get all => Map.unmodifiable(_all);
  Map<String, ReaderAiSceneStyle> get enabled => Map.unmodifiable({
    for (final entry in _all.entries)
      if (!_disabled.contains(entry.key)) entry.key: entry.value,
  });

  Future<void> load() {
    if (_preferences != null) return Future<void>.value();
    return _loading ??= _read().whenComplete(() => _loading = null);
  }

  Future<void> _read() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_key);
    final entries = raw == null ? const [] : jsonDecode(raw);
    if (entries is! List) throw const FormatException('立绘画风存储格式无效');
    final all = <String, ReaderAiSceneStyle>{};
    final disabled = <String>{};
    for (final data in entries) {
      if (data is! Map || data['id'] is! String) {
        throw const FormatException('立绘画风缺少编号');
      }
      final id = data['id'] as String;
      final preset = portraitTemplates[id];
      if (id.isEmpty || all.containsKey(id)) {
        throw const FormatException('立绘画风编号无效或重复');
      }
      if (preset != null) {
        all[id] = preset;
      } else if (data['label'] is String && data['prompt'] is String) {
        all[id] = ReaderAiSceneStyle(data['label'], data['prompt']);
      } else {
        throw const FormatException('自定义画风缺少名称或提示词');
      }
      if (data['enabled'] == false) disabled.add(id);
    }
    for (final entry in portraitTemplates.entries) {
      all.putIfAbsent(entry.key, () => entry.value);
    }
    _preferences = sp;
    _all = all;
    _disabled = disabled;
  }

  String selected(String bookId, {String? fallback}) {
    final last = _preferences?.getString('$_key.book.$bookId');
    if (last == '') return '';
    final id = fallback == 'GUOMAN' ? 'donghua_2d' : fallback?.toLowerCase();
    for (final candidate in [last, id]) {
      if (candidate != null && enabled.containsKey(candidate)) return candidate;
    }
    return '';
  }

  Future<void> remember(String bookId, String id) async {
    await load();
    if (id.isNotEmpty && !enabled.containsKey(id)) {
      throw const FormatException('画风已删除或停用');
    }
    if (!await _preferences!.setString('$_key.book.$bookId', id)) {
      throw StateError('未能保存本书立绘画风');
    }
    notifyListeners();
  }

  String? imageSize(String bookId) =>
      _preferences?.getString('$_key.size.$bookId');

  Future<void> rememberImageSize(String bookId, String value) async {
    await load();
    if (value.length > 64 || value.contains(RegExp(r'[\r\n]'))) {
      throw const FormatException('立绘尺寸无效');
    }
    if (!await _preferences!.setString('$_key.size.$bookId', value.trim())) {
      throw StateError('未能保存立绘尺寸');
    }
    notifyListeners();
  }

  Future<void> _change(
    void Function(Map<String, ReaderAiSceneStyle>, Set<String>) action,
  ) {
    final result = (_pending ?? Future<void>.value()).then((_) async {
      await load();
      final next = {..._all};
      final disabled = {..._disabled};
      action(next, disabled);
      final serialized = jsonEncode([
        for (final entry in next.entries)
          {
            'id': entry.key,
            'enabled': !disabled.contains(entry.key),
            if (!portraitTemplates.containsKey(entry.key)) ...{
              'label': entry.value.label,
              'prompt': entry.value.prompt,
            },
          },
      ]);
      if (!await _preferences!.setString(_key, serialized)) {
        throw StateError('立绘画风未能保存');
      }
      _all = next;
      _disabled = disabled;
      notifyListeners();
    });
    // Propagate a failed write to its caller without poisoning later saves.
    final pending = result.then<void>((_) {}, onError: (Object _) {});
    _pending = pending;
    pending.whenComplete(() {
      if (identical(pending, _pending)) _pending = null;
    });
    return result;
  }

  Future<void> save({
    String? id,
    required String label,
    required String prompt,
  }) => _change((next, _) {
    if (id != null &&
        (!next.containsKey(id) || portraitTemplates.containsKey(id))) {
      throw const FormatException('请选择已有的自定义画风');
    }
    if (label.trim().isEmpty ||
        label.trim().length > 64 ||
        prompt.trim().isEmpty ||
        prompt.trim().length > 4000) {
      throw const FormatException('请填写画风名称和提示词，分别不超过 64 和 4000 字');
    }
    final key = id ?? 'custom_${DateTime.now().microsecondsSinceEpoch}';
    next[key] = ReaderAiSceneStyle(label.trim(), prompt.trim());
  });
  Future<void> setEnabled(Set<String> ids, bool value) =>
      _change((next, disabled) {
        for (final id in ids.where(next.containsKey)) {
          if (value) {
            disabled.remove(id);
          } else {
            disabled.add(id);
          }
        }
      });
  Future<void> delete(Set<String> ids) => _change((next, disabled) {
    for (final id in ids.where((id) => !portraitTemplates.containsKey(id))) {
      next.remove(id);
      disabled.remove(id);
    }
  });
  Future<void> reorder(List<String> ids) => _change((next, _) {
    if (ids.length != next.length ||
        ids.toSet().length != next.length ||
        !ids.every(next.containsKey)) {
      throw const FormatException('画风列表已更改，请刷新后再排序');
    }
    final sorted = {for (final id in ids) id: next[id]!};
    next
      ..clear()
      ..addAll(sorted);
  });
}
