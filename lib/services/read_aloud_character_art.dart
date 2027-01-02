import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:crypto/crypto.dart';
import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_store.dart' show historyStorageKeyFor;
import 'shelf_store.dart';

enum CharacterSilhouetteStyle {
  auto('自动'),
  generic('通用'),
  ancient('古风'),
  modern('现代'),
  fantasy('幻想');

  const CharacterSilhouetteStyle(this.label);
  final String label;
}

enum CharacterArtGender {
  unknown('未设置'),
  male('男'),
  female('女');

  const CharacterArtGender(this.label);
  final String label;
}

enum CharacterArtRole {
  neutral('未设置'),
  lead('主角'),
  support('配角');

  const CharacterArtRole(this.label);
  final String label;
}

CharacterSilhouetteStyle detectCharacterSilhouetteStyle(
  String description, {
  String? title,
  String? intro,
  String? sourceCategories,
  String? userCategories,
}) {
  const categories = {
    CharacterSilhouetteStyle.ancient: {
      '古风',
      '古代',
      '古言',
      '古代言情',
      '历史',
      '历史架空',
      '架空历史',
      '武侠',
      'wuxia',
    },
    CharacterSilhouetteStyle.modern: {
      '现代',
      '都市',
      '都市小说',
      '都市生活',
      '都市日常',
      '现代言情',
      '现言',
      '青春校园',
      '校园',
      'modern',
      'contemporary',
    },
    CharacterSilhouetteStyle.fantasy: {
      '玄幻',
      '东方玄幻',
      '异世大陆',
      '奇幻',
      '西方奇幻',
      '魔法',
      '仙侠',
      '修真',
      'fantasy',
      'xianxia',
      'xuanhuan',
    },
  };
  CharacterSilhouetteStyle? fromCategories(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final tags = value.toLowerCase().split(RegExp(r'[,，、·•|/；;\s]+')).toSet();
    final matched = categories.entries
        .where((entry) => entry.value.any(tags.contains))
        .map((entry) => entry.key)
        .toList();
    return matched.isEmpty
        ? null
        : matched.length == 1
        ? matched.single
        : CharacterSilhouetteStyle.generic;
  }

  final category =
      fromCategories(userCategories) ?? fromCategories(sourceCategories);
  if (category != null) return category;
  final text = title == null
      ? description.characters.take(2304).toString()
      : '${title.characters.take(256)}\n${(intro ?? '').characters.take(2048)}';
  const clues = {
    CharacterSilhouetteStyle.ancient: [
      '朝堂',
      '科举',
      '县衙',
      '皇宫',
      '王朝',
      '江湖',
      '武林',
      '宫斗',
      '官府',
      '侯府',
    ],
    CharacterSilhouetteStyle.modern: [
      '现代都市',
      '写字楼',
      '地铁',
      '上下班',
      '高考',
      '大学校园',
      '高中同学',
      '职场',
      '出租车',
      '直播间',
      '手机',
    ],
    CharacterSilhouetteStyle.fantasy: [
      '斗罗',
      '武魂',
      '魂师',
      '魂环',
      '魂力',
      '斗气',
      '斗帝',
      '魔法学院',
      '魔法师',
      '魔力',
      '元婴',
      '灵根',
      '渡劫',
    ],
  };
  final found = clues.entries
      .where((entry) => entry.value.where(text.contains).length >= 2)
      .toList();
  return found.length == 1
      ? found.single.key
      : CharacterSilhouetteStyle.generic;
}

final _bookSilhouetteCache =
    <
      ({String bookId, String title}),
      ({int revision, bool ready, CharacterSilhouetteStyle style})
    >{};

/// Uses the shelf's real metadata, including explicitly edited categories.
/// A chapter's dialogue never changes the inferred setting of the whole book.
CharacterSilhouetteStyle bookCharacterSilhouetteStyle({
  required String bookId,
  required String title,
}) {
  final shelf = ShelfStore.instance;
  final revision = shelf.listenable.value;
  final ready = shelf.isReady;
  final key = (bookId: bookId, title: title);
  final previous = _bookSilhouetteCache[key];
  if (previous != null &&
      previous.revision == revision &&
      previous.ready == ready) {
    return previous.style;
  }
  final matches = shelf
      .records()
      .where((record) {
        final item = record.item;
        return item.kind == 'book' &&
            historyStorageKeyFor(
                  item.seriesId ?? item.id,
                  'book',
                  source: item.source,
                ) ==
                bookId;
      })
      .take(2)
      .toList();
  final record = matches.length == 1 ? matches.single : null;
  final edited = record?.editedFields.contains('categories') ?? false;
  final tags = record?.item.categories.join('、');
  final style = detectCharacterSilhouetteStyle(
    '',
    title: record?.item.title.isNotEmpty == true ? record!.item.title : title,
    intro: record?.item.intro,
    sourceCategories: edited ? null : tags,
    userCategories: edited ? tags : null,
  );
  if (_bookSilhouetteCache.length >= 128) {
    _bookSilhouetteCache.remove(_bookSilhouetteCache.keys.first);
  }
  _bookSilhouetteCache[key] = (revision: revision, ready: ready, style: style);
  return style;
}

@immutable
class CharacterPortraitImage {
  const CharacterPortraitImage({
    required this.id,
    required this.path,
    this.title = '',
    this.description = '',
    this.prompt = '',
  });
  final String id, path, title, description, prompt;
  CharacterPortraitImage copyWith({
    String? path,
    String? title,
    String? description,
    String? prompt,
  }) => CharacterPortraitImage(
    id: id,
    path: path ?? this.path,
    title: title ?? this.title,
    description: description ?? this.description,
    prompt: prompt ?? this.prompt,
  );
  Map<String, String> toJson() => {
    'id': id,
    'path': path,
    'title': title,
    'description': description,
    'prompt': prompt,
  };
}

@immutable
class ReadAloudCharacterArt {
  const ReadAloudCharacterArt({
    this.avatarPath,
    this.portraitPath,
    this.gender = CharacterArtGender.unknown,
    this.role = CharacterArtRole.neutral,
    this.images = const [],
    this.imagePrompt = '',
  });
  final String? avatarPath, portraitPath;
  final CharacterArtGender gender;
  final CharacterArtRole role;
  final List<CharacterPortraitImage> images;
  final String imagePrompt;
  List<CharacterPortraitImage> get portraits => images.isNotEmpty
      ? images
      : portraitPath == null
      ? const []
      : [CharacterPortraitImage(id: portraitPath!, path: portraitPath!)];

  ReadAloudCharacterArt copyWith({
    String? avatarPath,
    String? portraitPath,
    CharacterArtGender? gender,
    CharacterArtRole? role,
    bool clearAvatar = false,
    bool clearPortrait = false,
    bool clearCover = false,
    List<CharacterPortraitImage>? images,
    String? imagePrompt,
  }) => ReadAloudCharacterArt(
    avatarPath: clearAvatar ? null : avatarPath ?? this.avatarPath,
    portraitPath: clearPortrait || clearCover
        ? null
        : portraitPath ?? this.portraitPath,
    gender: gender ?? this.gender,
    role: role ?? this.role,
    images: clearPortrait ? const [] : List.unmodifiable(images ?? this.images),
    imagePrompt: imagePrompt ?? this.imagePrompt,
  );
  Map<String, Object?> toJson() => {
    'avatar': avatarPath,
    'portrait': portraitPath,
    'gender': gender.name,
    'role': role.name,
    'images': [for (final image in portraits) image.toJson()],
    'imagePrompt': imagePrompt,
  };
  static ReadAloudCharacterArt read(Map data) => ReadAloudCharacterArt(
    avatarPath: data['avatar'] is String ? data['avatar'] as String : null,
    portraitPath: data['portrait'] is String
        ? data['portrait'] as String
        : null,
    images: List.unmodifiable([
      if (data['images'] is List)
        for (final item in (data['images'] as List))
          if (item is Map && item['id'] is String && item['path'] is String)
            CharacterPortraitImage(
              id: item['id'],
              path: item['path'],
              title: _text(item['title'], 80),
              description: _text(item['description'], 8000),
              prompt: _text(item['prompt'], 24000),
            ),
    ]),
    imagePrompt: _text(data['imagePrompt'], 8000),
    gender:
        CharacterArtGender.values
            .where((v) => v.name == data['gender'])
            .firstOrNull ??
        CharacterArtGender.unknown,
    role:
        CharacterArtRole.values
            .where((v) => v.name == data['role'])
            .firstOrNull ??
        CharacterArtRole.neutral,
  );
  static String _text(Object? value, int max) =>
      value is String ? value.characters.take(max).toString() : '';
}

/// Separate from engine bindings. Each book owns its images and silhouette style.
class ReadAloudCharacterArtStore extends ChangeNotifier {
  ReadAloudCharacterArtStore(
    this.bookId, {
    Future<Directory> Function()? directory,
  }) : _directory = directory ?? getApplicationSupportDirectory;
  static final _shared = <String, WeakReference<ReadAloudCharacterArtStore>>{};
  static ReadAloudCharacterArtStore forBook(String bookId) {
    final current = _shared[bookId]?.target;
    if (current != null) return current;
    _shared.removeWhere((_, reference) => reference.target == null);
    final store = ReadAloudCharacterArtStore(bookId);
    _shared[bookId] = WeakReference(store);
    return store;
  }

  static const maxImageBytes = 32 * 1024 * 1024;
  static const maxImagePixels = 50000000;
  final String bookId;
  final Future<Directory> Function() _directory;
  final _records = <String, ReadAloudCharacterArt>{};
  CharacterSilhouetteStyle _style = CharacterSilhouetteStyle.auto;
  CharacterSilhouetteStyle get style => _style;
  Future<void>? _loading;
  bool _loaded = false;
  int _revision = 0, _serial = 0;
  bool _saving = false;
  String get _bookHash => sha256.convert(utf8.encode(bookId)).toString();
  String get preferenceKey => 'read_aloud_character_art_v1_$_bookHash';
  ReadAloudCharacterArt operator [](String name) =>
      _records[name] ?? const ReadAloudCharacterArt();
  String? get lead => _records.entries
      .where((entry) => entry.value.role == CharacterArtRole.lead)
      .firstOrNull
      ?.key;

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load()
        .then<void>((_) {
          _loaded = true;
        })
        .whenComplete(() => _loading = null);
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = prefs.getString(preferenceKey);
      if (raw == null) return;
      final data = jsonDecode(raw);
      if (data is! Map || data['version'] != 1 || data['roles'] is! Map) return;
      final root = p.normalize((await _root()).absolute.path);
      _style =
          CharacterSilhouetteStyle.values
              .where((v) => v.name == data['style'])
              .firstOrNull ??
          CharacterSilhouetteStyle.auto;
      for (final entry in (data['roles'] as Map).entries.take(302)) {
        if (entry.key is! String || entry.value is! Map) continue;
        final art = ReadAloudCharacterArt.read(entry.value as Map);
        bool local(String? path) =>
            path != null &&
            p.isAbsolute(path) &&
            p.equals(p.dirname(p.normalize(path)), root) &&
            RegExp(
              r'^role-[0-9a-f]{64}-\d+-\d+\.png$',
            ).hasMatch(p.basename(path));
        final images = art.portraits
            .where((image) => local(image.path))
            .toList();
        _records[entry.key] = art.copyWith(
          images: images,
          clearAvatar: !local(art.avatarPath),
          portraitPath: local(art.portraitPath)
              ? null
              : images.firstOrNull?.path,
          clearCover: art.portraitPath == null,
          clearPortrait: !local(art.portraitPath) && images.isEmpty,
        );
      }
    } on FormatException {
      // Keep corrupt preferences untouched until an explicit save.
    } on TypeError {
      // Old or externally edited records fall back to the generated silhouette.
    }
    notifyListeners();
  }

  ReadAloudCharacterArtDraft draft() =>
      ReadAloudCharacterArtDraft._(this, Map.of(_records), style, _revision);
  Future<Directory> _root() async => Directory(
    p.join((await _directory()).path, 'read-aloud-character-art', _bookHash),
  );
  Future<String> _stage(String name, Uint8List bytes) async {
    final root = await _root();
    await root.create(recursive: true);
    final role = sha256.convert(utf8.encode(name));
    final file = File(
      p.join(
        root.path,
        'role-$role-${DateTime.now().microsecondsSinceEpoch}-${++_serial}.png',
      ),
    );
    try {
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }

  Set<String> _paths(Map<String, ReadAloudCharacterArt> records) => {
    for (final art in records.values)
      if (art.avatarPath != null) art.avatarPath!,
    for (final art in records.values)
      if (art.portraitPath != null) art.portraitPath!,
    for (final art in records.values)
      for (final image in art.portraits) image.path,
  };
  Future<void> _cleanup(Iterable<String> paths) async {
    final candidates = paths.toSet();
    if (candidates.isEmpty) return;
    String root;
    try {
      root = p.normalize((await _root()).absolute.path);
    } catch (error) {
      debugPrint('Unable to locate unused character image files: $error');
      return;
    }
    for (final path in candidates) {
      if (!p.equals(p.dirname(p.normalize(File(path).absolute.path)), root) ||
          !RegExp(
            r'^role-[0-9a-f]{64}-\d+-\d+\.png$',
          ).hasMatch(p.basename(path))) {
        continue;
      }
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } on FileSystemException catch (error) {
        debugPrint('Unable to remove unused character image file: $error');
      }
    }
  }

  Future<void> _save(
    ReadAloudCharacterArtDraft draft,
    Future<void> Function()? apply,
  ) async {
    if (_saving || draft._revision != _revision) {
      throw StateError('角色图片配置已改变，请重新打开角色管理');
    }
    _saving = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final previous = prefs.get(preferenceKey);
      final next = jsonEncode({
        'version': 1,
        'style': draft.style.name,
        'roles': {
          for (final entry in draft._records.entries)
            entry.key: entry.value.toJson(),
        },
      });
      try {
        if (!await prefs.setString(preferenceKey, next)) {
          throw StateError('角色图片未能保存');
        }
        await apply?.call();
      } catch (_) {
        final restored = await switch (previous) {
          null => prefs.remove(preferenceKey),
          String value => prefs.setString(preferenceKey, value),
          bool value => prefs.setBool(preferenceKey, value),
          int value => prefs.setInt(preferenceKey, value),
          double value => prefs.setDouble(preferenceKey, value),
          List<String> value => prefs.setStringList(preferenceKey, value),
          _ => Future<bool>.value(false),
        };
        if (!restored) throw StateError('角色配置未应用，图片配置回滚失败，原图片文件已保留');
        rethrow;
      }
      final previousPaths = _paths(_records);
      _records
        ..clear()
        ..addAll(draft._records);
      _style = draft.style;
      _revision++;
      draft._committed = true;
      notifyListeners();
      await _cleanup(previousPaths.difference(_paths(_records)));
    } finally {
      _saving = false;
    }
  }
}

class ReadAloudCharacterArtDraft extends ChangeNotifier {
  ReadAloudCharacterArtDraft._(
    this._store,
    this._records,
    this._style,
    this._revision,
  );
  final ReadAloudCharacterArtStore _store;
  final Map<String, ReadAloudCharacterArt> _records;
  final int _revision;
  final _created = <String>{};
  CharacterSilhouetteStyle _style;
  CharacterSilhouetteStyle get style => _style;
  bool _committed = false,
      _discarded = false,
      _committing = false,
      _disposed = false;
  ReadAloudCharacterArt operator [](String name) =>
      _records[name] ?? const ReadAloudCharacterArt();
  void _checkEditable() {
    if (_discarded || _committed || _committing || _disposed) {
      throw StateError('角色图片编辑已结束或正在保存');
    }
  }

  void set(String name, ReadAloudCharacterArt art) {
    _checkEditable();
    _records[name] = art;
    if (!_disposed) notifyListeners();
  }

  void setStyle(CharacterSilhouetteStyle value) {
    _checkEditable();
    _style = value;
    if (!_disposed) notifyListeners();
  }

  Future<void> setImage(
    String name,
    Uint8List bytes, {
    required bool avatar,
  }) async {
    if (!avatar) {
      await addPortrait(name, bytes, selectAsCover: true);
      return;
    }
    _checkEditable();
    final normalized = await compute(_normalizeCharacterImage, bytes);
    if (_discarded || _committed || _committing || _disposed) return;
    final path = await _store._stage(name, normalized);
    _created.add(path);
    if (_discarded || _committed || _committing || _disposed) {
      await _store._cleanup([path]);
      return;
    }
    set(name, this[name].copyWith(avatarPath: path));
  }

  Future<void> addPortrait(
    String name,
    Uint8List bytes, {
    String title = '',
    String description = '',
    String prompt = '',
    bool selectAsCover = false,
    bool Function()? shouldKeep,
  }) async {
    _checkEditable();
    _validatePortraitText(title, prompt, description);
    final normalized = await prepareCharacterImage(bytes);
    if (_discarded ||
        _committed ||
        _committing ||
        _disposed ||
        shouldKeep?.call() == false) {
      return;
    }
    final path = await _store._stage(name, normalized);
    _created.add(path);
    if (_discarded ||
        _committed ||
        _committing ||
        _disposed ||
        shouldKeep?.call() == false) {
      await _store._cleanup([path]);
      return;
    }
    final current = this[name];
    final image = CharacterPortraitImage(
      id: p.basenameWithoutExtension(path),
      path: path,
      title: title.trim(),
      description: description.trim(),
      prompt: prompt.trim(),
    );
    set(
      name,
      current.copyWith(
        portraitPath: selectAsCover || current.portraits.isEmpty
            ? path
            : current.portraitPath,
        images: [...current.portraits, image],
      ),
    );
  }

  void selectPortrait(String name, String id) {
    _checkEditable();
    final current = this[name];
    final image = current.portraits
        .where((image) => image.id == id)
        .firstOrNull;
    if (image == null) throw StateError('立绘已不在相册中');
    set(name, current.copyWith(portraitPath: image.path));
  }

  Future<void> replacePortrait(
    String name,
    String id,
    Uint8List bytes, {
    bool Function()? shouldKeep,
  }) async {
    _checkEditable();
    if (!this[name].portraits.any((image) => image.id == id)) {
      throw StateError('立绘已不在相册中');
    }
    final normalized = await prepareCharacterImage(bytes);
    if (_discarded ||
        _committed ||
        _committing ||
        _disposed ||
        shouldKeep?.call() == false) {
      return;
    }
    final path = await _store._stage(name, normalized);
    _created.add(path);
    if (_discarded ||
        _committed ||
        _committing ||
        _disposed ||
        shouldKeep?.call() == false) {
      await _store._cleanup([path]);
      return;
    }
    final current = this[name];
    final previous = current.portraits
        .where((image) => image.id == id)
        .firstOrNull;
    if (previous == null) {
      await _store._cleanup([path]);
      throw StateError('立绘已不在相册中');
    }
    set(
      name,
      current.copyWith(
        portraitPath: current.portraitPath == previous.path ? path : null,
        images: [
          for (final image in current.portraits)
            image.id == id
                ? image.copyWith(path: path, description: '', prompt: '')
                : image,
        ],
      ),
    );
  }

  void updatePortrait(
    String name,
    String id, {
    required String title,
    required String prompt,
    String? description,
  }) {
    _checkEditable();
    _validatePortraitText(title, prompt, description ?? '');
    final current = this[name];
    if (!current.portraits.any((image) => image.id == id)) {
      throw StateError('立绘已不在相册中');
    }
    set(
      name,
      current.copyWith(
        images: [
          for (final image in current.portraits)
            image.id == id
                ? image.copyWith(
                    title: title.trim(),
                    description: description?.trim(),
                    prompt: prompt.trim(),
                  )
                : image,
        ],
      ),
    );
  }

  void removePortrait(String name, String id) {
    _checkEditable();
    final current = this[name];
    final removed = current.portraits
        .where((image) => image.id == id)
        .firstOrNull;
    if (removed == null) return;
    final index = current.portraits.indexWhere((image) => image.id == id);
    final images = current.portraits.where((image) => image.id != id).toList();
    set(
      name,
      current.copyWith(
        images: images,
        clearPortrait: images.isEmpty,
        portraitPath: current.portraitPath == removed.path
            ? images.isEmpty
                  ? null
                  : images[index.clamp(0, images.length - 1)].path
            : null,
      ),
    );
  }

  void movePortrait(String name, String id, int offset) {
    _checkEditable();
    final current = this[name];
    final images = current.portraits.toList();
    final index = images.indexWhere((image) => image.id == id);
    if (index < 0) throw StateError('立绘已不在相册中');
    final target = (index + offset).clamp(0, images.length - 1);
    if (target == index) return;
    images.insert(target, images.removeAt(index));
    set(name, current.copyWith(images: images));
  }

  void _validatePortraitText(String title, String prompt, String description) {
    if (title.characters.length > 80 ||
        prompt.characters.length > 24000 ||
        description.characters.length > 8000) {
      throw const FormatException('立绘标题最多 80 字，造型描述最多 8000 字，完整提示词最多 24000 字');
    }
  }

  void mergeAliases(String name, Iterable<String> aliases) {
    _checkEditable();
    var target = this[name];
    for (final alias in aliases.toSet()..remove(name)) {
      final source = _records.remove(alias);
      if (source == null) continue;
      final paths = target.portraits.map((image) => image.path).toSet();
      target = target.copyWith(
        avatarPath: target.avatarPath ?? source.avatarPath,
        portraitPath: target.portraitPath ?? source.portraitPath,
        images: [
          ...target.portraits,
          for (final image in source.portraits)
            if (paths.add(image.path)) image,
        ],
        gender: target.gender == CharacterArtGender.unknown
            ? source.gender
            : target.gender,
        role: target.role == CharacterArtRole.neutral
            ? source.role
            : target.role,
        imagePrompt: target.imagePrompt.isEmpty
            ? source.imagePrompt
            : target.imagePrompt,
      );
    }
    set(name, target);
  }

  Future<void> commit({Future<void> Function()? apply}) async {
    if (_discarded || _committed || _committing) throw StateError('角色图片编辑已结束');
    _committing = true;
    try {
      await _store._save(this, apply);
    } finally {
      _committing = false;
      if (_discarded || _committed) {
        await _store._cleanup(
          _created.difference(_store._paths(_store._records)),
        );
      }
    }
  }

  Future<void> discard() async {
    _discarded = true;
    if (!_committing) {
      await _store._cleanup(
        _created.difference(_store._paths(_store._records)),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(discard());
    super.dispose();
  }
}

img.Image _decodeCharacterImage(Uint8List bytes) {
  if (bytes.isEmpty ||
      bytes.length > ReadAloudCharacterArtStore.maxImageBytes) {
    throw const FormatException('请选择不超过 32 MB 的图片');
  }
  try {
    final decoder = img.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null ||
        info.width <= 0 ||
        info.height <= 0 ||
        info.width * info.height > ReadAloudCharacterArtStore.maxImagePixels) {
      throw const FormatException('图片尺寸无效或超过 5000 万像素');
    }
    final decoded = decoder!.decodeFrame(0);
    if (decoded == null) throw const FormatException('图片损坏或不支持此格式');
    final oriented = img.bakeOrientation(decoded);
    oriented.exif = img.ExifData();
    oriented.textData = null;
    oriented.iccProfile = null;
    return oriented;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('图片损坏或不支持此格式');
  }
}

Uint8List _normalizeCharacterImage(Uint8List bytes) {
  final normalized = Uint8List.fromList(
    img.encodePng(_decodeCharacterImage(bytes), singleFrame: true),
  );
  if (normalized.length > ReadAloudCharacterArtStore.maxImageBytes) {
    throw const FormatException('完整像素图片保存后超过 32 MiB，请选择文件较小的图片');
  }
  return normalized;
}

/// Retains the complete oriented pixels. Preview and upload limits never
/// replace the artwork stored in a character's album.
Future<Uint8List> prepareCharacterImage(Uint8List bytes) =>
    compute(_normalizeCharacterImage, bytes);

Uint8List _normalizeCharacterReference(Uint8List bytes) {
  var image = _decodeCharacterImage(bytes);
  var longest = math.min(2048, math.max(image.width, image.height));
  while (true) {
    if (math.max(image.width, image.height) > longest) {
      image = img.copyResize(
        image,
        width: image.width >= image.height ? longest : null,
        height: image.height > image.width ? longest : null,
      );
    }
    final encoded = Uint8List.fromList(img.encodePng(image, singleFrame: true));
    if (encoded.length <= 8 * 1024 * 1024) return encoded;
    // Preserve transparency and avoid replacing the saved original. Only the
    // explicitly uploaded reference is reduced to the native providers' cap.
    longest = (longest * .75).floor();
    if (longest < 64) {
      throw const FormatException('参考图无法缩减至 8 MiB，请重新选择图片');
    }
  }
}

Future<Uint8List> prepareCharacterReference(Uint8List bytes) =>
    compute(_normalizeCharacterReference, bytes);

@immutable
class CharacterAvatarCrop {
  const CharacterAvatarCrop({
    this.zoom = 1,
    this.center = const Offset(.5, .5),
  });
  final double zoom;
  final Offset center;
  factory CharacterAvatarCrop.initial(Size image) {
    if (image.height <= image.width) return const CharacterAvatarCrop();
    final edge = math.min(image.width, image.height * .28);
    return CharacterAvatarCrop(
      zoom: (image.width / edge).clamp(1.0, 10.0).toDouble(),
      center: const Offset(.5, .16),
    );
  }
  Rect bounds(Size image) {
    final edge = math.min(image.width, image.height) / zoom.clamp(1, 10);
    final half = edge / 2;
    return Rect.fromCenter(
      center: Offset(
        (center.dx * image.width).clamp(half, image.width - half),
        (center.dy * image.height).clamp(half, image.height - half),
      ),
      width: edge,
      height: edge,
    );
  }

  CharacterAvatarCrop transform(
    Size image,
    double diameter,
    Offset focus,
    Offset pan,
    double zoomChange,
  ) {
    if (diameter <= 0 || !zoomChange.isFinite || zoomChange <= 0) return this;
    final current = bounds(image);
    final nextZoom = (zoom * zoomChange).clamp(1.0, 10.0);
    final oldPixels = current.width / diameter,
        newPixels = oldPixels * zoom / nextZoom;
    final next =
        current.center + focus * (oldPixels - newPixels) - pan * newPixels;
    final clamped = CharacterAvatarCrop(
      zoom: nextZoom,
      center: Offset(next.dx / image.width, next.dy / image.height),
    ).bounds(image).center;
    return CharacterAvatarCrop(
      zoom: nextZoom,
      center: Offset(clamped.dx / image.width, clamped.dy / image.height),
    );
  }
}

Future<Uint8List> cropCharacterAvatar(
  Uint8List bytes,
  CharacterAvatarCrop crop,
) => compute(_cropCharacterAvatar, (
  bytes,
  crop.zoom,
  crop.center.dx,
  crop.center.dy,
));
Uint8List _cropCharacterAvatar((Uint8List, double, double, double) input) {
  final bytes = _normalizeCharacterImage(input.$1);
  final image = img.decodePng(bytes)!;
  final bounds = CharacterAvatarCrop(
    zoom: input.$2,
    center: Offset(input.$3, input.$4),
  ).bounds(Size(image.width.toDouble(), image.height.toDouble()));
  final square = img.copyCrop(
    image,
    x: bounds.left.round(),
    y: bounds.top.round(),
    width: bounds.width.round(),
    height: bounds.height.round(),
  );
  return Uint8List.fromList(
    img.encodePng(
      img.copyResize(square, width: 512, height: 512),
      singleFrame: true,
    ),
  );
}
