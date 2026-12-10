import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import 'platform_channel.dart';
import 'theme_package.dart';

/// Portable theme files and private background images. Saving a returned theme
/// in the library remains the caller's responsibility.
class ThemePackageFiles {
  ThemePackageFiles({Future<Directory> Function()? supportDirectory})
    : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  static const maxImageBytes = 10 * 1024 * 1024;
  static const maxImagePixels = 32 * 1000 * 1000;
  static const maxImageEdge = 1440;
  static const maxPackageBytes = 16 * 1024 * 1024;
  static const _reader = AppMethodChannel('fqapp/reader');
  static const _files = AppMethodChannel('fqapp/library_backup');
  static const _backgroundKeys = ['dayBackground', 'nightBackground'];
  static final _ownedName = RegExp(r'^theme-[0-9a-f]{32}\.png$');
  final Future<Directory> Function() _supportDirectory;

  /// Cancellation returns null. Platform picker errors reach the UI unchanged.
  Future<ThemeBackgroundSpec?> pickBackground(
    ThemeBackgroundSpec previous,
  ) async {
    final selected = await _reader.invokeMapMethod<String, dynamic>(
      'pickImage',
      {'maxBytes': maxImageBytes},
    );
    if (selected == null) return null;
    final raw = selected['bytes'];
    Uint8List bytes;
    if (raw is Uint8List) {
      bytes = raw;
    } else if (raw is List<int>) {
      _checkImageLength(raw.length);
      bytes = Uint8List.fromList(raw);
    } else {
      final path = selected['path'];
      if (path is! String || path.isEmpty) {
        throw const FormatException('未能读取所选背景图片，请重新选择');
      }
      bytes = await _readImage(File(path));
    }
    final normalized = await normalizeImage(bytes);
    return ThemeBackgroundSpec(
      path: await _writeImage(normalized),
      blur: previous.blur,
      dim: previous.dim,
    );
  }

  Future<bool> exportPackage(ThemePackage package) async {
    final bytes = await encodePackage(package);
    final stamp = DateTime.now().toUtc().microsecondsSinceEpoch;
    return await _files.invokeMethod<bool>('saveBackup', {
          'name': 'fqapp-theme-$stamp.json',
          'bytes': bytes,
        }) ??
        false;
  }

  Future<ThemePackage?> importPackage() async {
    final bytes = await _files.invokeMethod<Uint8List>('openBackup', {
      'maxBytes': maxPackageBytes,
    });
    return bytes == null ? null : decodePackage(bytes);
  }

  /// Replaces only understood local path fields with embedded image data.
  /// Unknown extension JSON survives without being interpreted as a resource.
  Future<Uint8List> encodePackage(ThemePackage package) async {
    final json = _jsonObject(package.toJson());
    _validatePackage(json);
    final presentation = _presentation(json);
    if (presentation != null) {
      for (final key in _backgroundKeys) {
        final background = presentation[key];
        if (background is! Map<String, dynamic>) continue;
        final path = background.remove('path');
        background.remove('image');
        if (path == null || path == '') continue;
        if (path is! String) {
          throw const FormatException('主题背景图片路径无效，请重新选择');
        }
        final file = await _ownedFile(path);
        if (file == null) {
          throw const FormatException('主题背景图片已不可用，请重新选择后导出');
        }
        final bytes = await normalizeImage(await _readImage(file));
        background['image'] = {
          'encoding': 'base64',
          'mediaType': 'image/png',
          'data': base64Encode(bytes),
        };
      }
    }
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({'format': 'fqapp-theme', 'version': 1, 'package': json}),
      ),
    );
    _checkPackageLength(bytes.length);
    return bytes;
  }

  /// Fully validates and normalizes all embedded images before writing any
  /// files. Imported path strings are discarded, never opened on this device.
  Future<ThemePackage> decodePackage(Uint8List bytes) async {
    _checkPackageLength(bytes.length);
    late Map<String, dynamic> envelope;
    try {
      envelope = _jsonObject(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      throw const FormatException('主题文件不是有效的 JSON 文件');
    }
    if (envelope['format'] != 'fqapp-theme' || envelope['version'] != 1) {
      throw const FormatException('不支持此主题文件格式或版本');
    }
    final json = _jsonObject(envelope['package']);
    _validatePackage(json);
    final presentation = _presentation(json);
    final normalized = <String, Uint8List>{};
    if (presentation != null) {
      for (final key in _backgroundKeys) {
        final background = presentation[key];
        if (background is! Map<String, dynamic>) continue;
        background.remove('path');
        final image = background.remove('image');
        if (image == null) continue;
        if (image is! Map ||
            image['encoding'] != 'base64' ||
            !const [
              'image/png',
              'image/jpeg',
              'image/webp',
              'image/gif',
              'image/bmp',
            ].contains(image['mediaType']) ||
            image['data'] is! String) {
          throw const FormatException('主题内嵌背景图片格式无效');
        }
        final data = image['data'] as String;
        if (data.length > ((maxImageBytes + 2) ~/ 3) * 4) {
          throw const FormatException('主题背景图片超过 10 MB，请压缩后重试');
        }
        late Uint8List imageBytes;
        try {
          imageBytes = base64Decode(data);
        } on FormatException {
          throw const FormatException('主题内嵌背景图片数据损坏');
        }
        normalized[key] = await normalizeImage(imageBytes);
      }
    }
    json['id'] = 'custom.${_randomId()}';
    // The model's limit is UTF-16 length; take whole graphemes within it.
    var name = '';
    for (final grapheme in (json['name'] as String).trim().characters) {
      if (name.length + grapheme.length > 37) break;
      name += grapheme;
    }
    json['name'] = '$name 副本'.trim();
    final created = <String>[];
    try {
      for (final entry in normalized.entries) {
        final path = await _writeImage(entry.value);
        created.add(path);
        (presentation![entry.key] as Map<String, dynamic>)['path'] = path;
      }
      return ThemePackage.fromJson(json)!;
    } catch (_) {
      await discardDraftBackgrounds(created, retainedPackages: const []);
      rethrow;
    }
  }

  /// Deletes only files created by this service, and only when none of the
  /// supplied saved/draft packages still references them. Call after a library
  /// save/delete succeeds, or on editor cancellation, with current references.
  Future<void> discardDraftBackgrounds(
    Iterable<String?> paths, {
    required Iterable<ThemePackage> retainedPackages,
  }) async {
    final retained = <String>{};
    for (final package in retainedPackages) {
      final presentation = package.extensions['presentation'];
      if (presentation is! Map) continue;
      for (final key in _backgroundKeys) {
        final background = presentation[key];
        final path = background is Map ? background['path'] : null;
        if (path is String) {
          final file = await _ownedFile(path);
          if (file != null) retained.add(file.path);
        }
      }
    }
    for (final path in paths.toSet()) {
      if (path == null || path.isEmpty) continue;
      final file = await _ownedFile(path);
      if (file != null && !retained.contains(file.path)) await file.delete();
    }
  }

  /// CPU-heavy raster decoding and re-encoding runs away from the UI isolate.
  static Future<Uint8List> normalizeImage(Uint8List bytes) async {
    _checkImageLength(bytes.length);
    return compute(_normalizeThemeBackground, bytes);
  }

  Future<Directory> _directory() async {
    final support = await _supportDirectory();
    return Directory(
      '${support.path}${Platform.pathSeparator}theme-backgrounds',
    ).create(recursive: true);
  }

  Future<String> _writeImage(Uint8List bytes) async {
    File? created;
    try {
      final root = await _directory();
      final file = File(
        '${root.path}${Platform.pathSeparator}theme-${_randomId()}.png',
      );
      await file.create(exclusive: true);
      created = file;
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } on FileSystemException {
      if (created != null && await created.exists()) await created.delete();
      throw const FormatException('无法保存主题背景图片，请检查可用存储空间');
    }
  }

  Future<File?> _ownedFile(String path) async {
    try {
      final root = await _directory();
      final file = File(path);
      if (!_ownedName.hasMatch(file.uri.pathSegments.last)) return null;
      final resolvedRoot = await root.resolveSymbolicLinks();
      final resolved = File(await file.resolveSymbolicLinks());
      if (resolved.parent.path != resolvedRoot) return null;
      return resolved;
    } on FileSystemException {
      return null;
    }
  }

  static Future<Uint8List> _readImage(File file) async {
    try {
      _checkImageLength(await file.length());
      // The stream cap also covers a file growing after its size was checked.
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.openRead()) {
        _checkImageLength(bytes.length + chunk.length);
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    } on FileSystemException {
      throw const FormatException('无法读取主题背景图片，请重新选择');
    }
  }

  static void _checkImageLength(int length) {
    if (length <= 0 || length > maxImageBytes) {
      throw const FormatException('背景图片为空或超过 10 MB，请选择较小的图片');
    }
  }

  static void _checkPackageLength(int length) {
    if (length <= 0 || length > maxPackageBytes) {
      throw const FormatException('主题文件为空或超过 16 MB，请使用较小的背景图片');
    }
  }

  static String _randomId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}

Map<String, dynamic> _jsonObject(Object? raw) {
  final copied = _copyJson(raw, 0);
  if (copied is! Map<String, dynamic>) {
    throw const FormatException('主题文件缺少有效的数据对象');
  }
  return copied;
}

Object? _copyJson(Object? raw, int depth) {
  if (depth > 40) throw const FormatException('主题数据嵌套过深');
  if (raw == null || raw is bool || raw is String) return raw;
  if (raw is num && raw.isFinite) return raw;
  if (raw is List) {
    return [for (final value in raw) _copyJson(value, depth + 1)];
  }
  if (raw is Map && raw.keys.every((key) => key is String)) {
    return <String, dynamic>{
      for (final entry in raw.entries)
        entry.key as String: _copyJson(entry.value, depth + 1),
    };
  }
  throw const FormatException('主题数据包含不支持的值');
}

Map<String, dynamic>? _presentation(Map<String, dynamic> json) {
  final extensions = json['extensions'];
  if (extensions is! Map<String, dynamic>) return null;
  final presentation = extensions['presentation'];
  return presentation is Map<String, dynamic> ? presentation : null;
}

void _validatePackage(Map<String, dynamic> json) {
  if (ThemePackage.fromJson(json) == null ||
      (json.containsKey('extensions') &&
          json['extensions'] is! Map<String, dynamic>)) {
    throw const FormatException('主题名称、颜色、圆角或版本无效');
  }
  final extensions = json['extensions'];
  if (extensions is! Map<String, dynamic> ||
      !extensions.containsKey('presentation')) {
    return;
  }
  final presentation = _presentation(json);
  if (presentation == null) {
    throw const FormatException('主题外观设置格式无效');
  }
  for (final key in ThemePackageFiles._backgroundKeys) {
    if (!presentation.containsKey(key)) continue;
    final background = presentation[key];
    if (background is! Map<String, dynamic> ||
        !_range(background, 'blur', 0, 24) ||
        !_range(background, 'dim', 0, .85)) {
      throw const FormatException('主题背景模糊或遮罩设置无效');
    }
  }
  if (presentation.containsKey('dock')) {
    final dock = presentation['dock'];
    if (dock is! Map<String, dynamic> ||
        (dock.containsKey('floating') && dock['floating'] is! bool) ||
        !_range(dock, 'opacity', .25, 1) ||
        !_range(dock, 'bottomInset', 0, 40) ||
        (dock.containsKey('position') &&
            !const ['left', 'center', 'right'].contains(dock['position']))) {
      throw const FormatException('主题底栏位置或透明度设置无效');
    }
  }
  if (presentation.containsKey('navigation')) {
    final navigation = presentation['navigation'];
    if (navigation is! Map<String, dynamic> ||
        !_stringValue(navigation, 'iconSet')) {
      throw const FormatException('主题导航图标设置无效');
    }
  }
  if (presentation.containsKey('typography')) {
    final typography = presentation['typography'];
    if (typography is! Map<String, dynamic> ||
        !_stringValue(typography, 'fontFamily')) {
      throw const FormatException('主题字体设置无效');
    }
  }
  if (presentation.containsKey('covers')) {
    final covers = presentation['covers'];
    if (covers is! Map<String, dynamic> ||
        !_stringValue(covers, 'shape') ||
        (covers.containsKey('overlay') && covers['overlay'] is! bool)) {
      throw const FormatException('主题封面样式设置无效');
    }
  }
  if (presentation.containsKey('effects')) {
    final effects = presentation['effects'];
    if (effects is! Map<String, dynamic> ||
        !_stringValue(effects, 'mode') ||
        (effects.containsKey('gradient') && effects['gradient'] is! bool)) {
      throw const FormatException('主题背景效果设置无效');
    }
  }
}

bool _stringValue(Map<String, dynamic> map, String key) =>
    !map.containsKey(key) || map[key] is String;

bool _range(Map<String, dynamic> map, String key, num min, num max) {
  if (!map.containsKey(key)) return true;
  final value = map[key];
  return value is num && value.isFinite && value >= min && value <= max;
}

Uint8List _normalizeThemeBackground(Uint8List bytes) {
  try {
    img.Decoder.defaultMaxPixels = ThemePackageFiles.maxImagePixels;
    // Limit input to raster formats also accepted by the platform picker.
    final decoders = <img.Decoder>[
      img.JpegDecoder(maxPixels: ThemePackageFiles.maxImagePixels),
      img.PngDecoder(maxPixels: ThemePackageFiles.maxImagePixels),
      img.WebPDecoder(),
      img.GifDecoder(),
      img.BmpDecoder(maxPixels: ThemePackageFiles.maxImagePixels),
    ];
    final decoder = decoders.where((d) => d.isValidFile(bytes)).firstOrNull;
    final info = decoder?.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) {
      throw const FormatException('不支持此背景图片，请选择 PNG、JPG 或 WebP 图片');
    }
    if (info.width * info.height > ThemePackageFiles.maxImagePixels) {
      throw const FormatException('背景图片超过 3200 万像素，请缩小后重试');
    }
    final decoded = decoder!.decodeFrame(0);
    if (decoded == null) throw const FormatException('背景图片损坏或无法解码');
    final oriented = img.bakeOrientation(decoded);
    final wide = oriented.width >= oriented.height;
    final normalized =
        oriented.width > ThemePackageFiles.maxImageEdge ||
            oriented.height > ThemePackageFiles.maxImageEdge
        ? img.copyResize(
            oriented,
            width: wide ? ThemePackageFiles.maxImageEdge : null,
            height: wide ? null : ThemePackageFiles.maxImageEdge,
          )
        : oriented;
    // Do not include source filenames, EXIF or textual metadata in exports.
    normalized.exif = img.ExifData();
    normalized.textData = null;
    normalized.iccProfile = null;
    final output = img.encodePng(normalized, singleFrame: true);
    ThemePackageFiles._checkImageLength(output.length);
    return output;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('背景图片损坏、尺寸过大或无法解码，请更换图片');
  }
}
