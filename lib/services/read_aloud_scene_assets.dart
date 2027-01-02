import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'read_aloud_background.dart';

class SceneAssetCancelled implements Exception {
  const SceneAssetCancelled();
}

typedef _Asset = ({int size, String digest});

// Only the data files used by our renderer are accepted. No plugin code,
// scripts, permissions or shader sources are imported from a theme archive.
const _files = <ReadAloudMotionEffect, Map<String, _Asset>>{
  ReadAloudMotionEffect.cats: {
    'background.webp': (
      size: 1405328,
      digest:
          'd29ed4c0704f74b7d5dd2b0e5bd0fdafa3c414b20463cde7f6c602da3ee809ea',
    ),
    'black_cat.webp': (
      size: 279076,
      digest:
          'f76db775cd75abac6d9640512405b9790c52c59e867ad617872934eabf1df1b8',
    ),
    'canopy.webp': (
      size: 154902,
      digest:
          '29133a4d2b22ec4aaadb38f6e9d9fb185f410f5dd9faccbe376288cf12f9b6a9',
    ),
    'fence.webp': (
      size: 766216,
      digest:
          '9c89527ec42b05387b708a9ca242bf9f308a3442ded4a5c0ebf67959ffa7714d',
    ),
    'foreground.webp': (
      size: 480728,
      digest:
          'd01f9d1f2835c2353628a85d44a15f01f12e974e840a857669e3137fb2e6fe2a',
    ),
    'paws.webp': (
      size: 54836,
      digest:
          '1853c9070d34c391e088f2b2b92cb476302cc672ef83722e98e2971aa21afd0a',
    ),
    'poster.webp': (
      size: 250852,
      digest:
          'c3943276c909d11301e58ecc29a0ecf95ba8b81038ddb7acde0caed1bf29b62e',
    ),
    'scene.catv': (
      size: 402118,
      digest:
          '3f316fe92715e94df972590703c3fa3cb3d60b37cf21653c3b3baa93350c81f3',
    ),
    'white_cat.webp': (
      size: 287626,
      digest:
          '355c8e81850126957c2c5e69f1735484f1fa5bbbde15d07333444f6ba4bd79fc',
    ),
  },
  ReadAloudMotionEffect.rainNight: {
    'background.webp': (
      size: 990426,
      digest:
          '1f0bc75ada212935121e17654ef4492512ba23e8802c661f67962c333384a0f1',
    ),
  },
  ReadAloudMotionEffect.sakura: {
    'background.webp': (
      size: 682104,
      digest:
          '30b03811f2e3f78d5d235fe603f07e699acc100a994ee1c7a07ddb985d1c4ed9',
    ),
    'water_normal.png': (
      size: 171468,
      digest:
          'd3e5882d4e46d04dfc203406115b41ef6c0ed7c73682b0af1a36144e3c523178',
    ),
    'water_phase.png': (
      size: 2618,
      digest:
          'de2329a7dd458c2f3c4408002608bb16a06f034226c02eb0e5dc9be9c7ea0259',
    ),
  },
};

String _folder(ReadAloudMotionEffect effect) => switch (effect) {
  ReadAloudMotionEffect.cats => 'cats',
  ReadAloudMotionEffect.rainNight => 'rain_night',
  ReadAloudMotionEffect.sakura => 'sakura',
  _ => throw ArgumentError.value(effect),
};

bool _valid(Uint8List bytes, _Asset spec) =>
    bytes.length == spec.size &&
    sha256.convert(bytes).toString() == spec.digest;

Map<String, Uint8List> _unpack((ReadAloudMotionEffect, Uint8List) input) {
  final (effect, bytes) = input;
  final files = _files[effect]!;
  final folder = _folder(effect);
  final data = <String, Uint8List>{};
  try {
    var count = 0;
    for (final header in ZipDirectory().headers(InputMemoryStream(bytes))) {
      if (++count > 1024) throw const FormatException('主题包文件过多');
      final file = header.file;
      if (file == null) continue;
      final path = file.filename.replaceAll('\\', '/');
      final name = p.posix.basename(path);
      final spec = files[name];
      if (spec == null || path.endsWith('/')) continue;
      if (path != name && !('/$path').endsWith('/$folder/$name')) continue;
      if (path.split('/').contains('..') ||
          path.startsWith('/') ||
          path.contains(':') ||
          (header.externalFileAttributes >> 16 & 0xf000) == 0xa000 ||
          data.containsKey(name) ||
          file.uncompressedSize != spec.size) {
        throw FormatException('主题包文件无效或重复：$name');
      }
      file.throwOnError = true;
      data[name] = file.getStream().toUint8List();
    }
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('无法读取主题包，请选择完整的 NG 主题 ZIP 文件');
  }
  if (data.length != files.length) {
    throw const FormatException('缺少所选场景的原版素材，请核对主题和版本');
  }
  return data;
}

/// The three NG workshop scenes live in application support storage, outside
/// the distributed application. Merely viewing a scene never makes a request.
class ReadAloudSceneAssets extends ChangeNotifier {
  ReadAloudSceneAssets({
    Future<Directory> Function()? directory,
    http.Client Function()? client,
  }) : _directory = directory ?? getApplicationSupportDirectory,
       _client = client ?? http.Client.new;
  static final instance = ReadAloudSceneAssets();
  static const maxZipBytes = 32 * 1024 * 1024;
  static const upstream = '18f1160bb27a97de246f58b9737a54ac39a57f9e';
  final Future<Directory> Function() _directory;
  final http.Client Function() _client;
  final _installed = <ReadAloudMotionEffect>{};
  final _revisions = <ReadAloudMotionEffect, int>{};
  Future<void>? _loading;
  Directory? _root;
  ReadAloudMotionEffect? _installing;
  double _progress = 0;
  Completer<void>? _abort;
  bool _removing = false;
  bool _closed = false;
  bool get busy => _installing != null || _removing;
  ReadAloudMotionEffect? get installing => _installing;
  double get progress => _progress;
  int sizeOf(ReadAloudMotionEffect effect) =>
      _files[effect]!.values.fold(0, (n, f) => n + f.size);
  int revision(ReadAloudMotionEffect effect) => _revisions[effect] ?? 0;
  bool installed(ReadAloudMotionEffect effect) => _installed.contains(effect);

  Future<void> load() {
    if (_root != null) return Future.value();
    return _loading ??= _load().whenComplete(() => _loading = null);
  }

  Future<void> _load() async {
    final base = await _directory();
    final directory = Directory(p.join(base.path, 'read-aloud-scenes', 'v1'));
    // The singleton completes its first load before creating any staging
    // directory. A previous process may have been killed before its finally.
    if (await directory.exists()) {
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is Directory &&
            p.basename(entry.path).startsWith('install-')) {
          try {
            await entry.delete(recursive: true);
          } on FileSystemException catch (error) {
            debugPrint('Could not remove interrupted NG scene install: $error');
          }
        }
      }
    }
    final found = <ReadAloudMotionEffect>{};
    for (final effect in _files.keys) {
      final path = p.join(directory.path, _folder(effect));
      if (!await Directory(path).exists()) continue;
      var ok = true;
      for (final file in _files[effect]!.entries) {
        final stat = await File(p.join(path, file.key)).stat();
        if (stat.type != FileSystemEntityType.file ||
            stat.size != file.value.size) {
          ok = false;
          break;
        }
      }
      if (ok) found.add(effect);
    }
    _root = directory;
    _installed.addAll(found);
    if (!_closed && found.isNotEmpty) notifyListeners();
  }

  Directory _scene(ReadAloudMotionEffect effect) =>
      Directory(p.join(_root!.path, _folder(effect)));

  Future<Uint8List?> read(ReadAloudMotionEffect effect, String filename) async {
    final spec = _files[effect]?[filename];
    if (spec == null) return null;
    final version = revision(effect);
    try {
      await load();
      if (!installed(effect)) return null;
      final file = File(p.join(_scene(effect).path, filename));
      if (await file.length() == spec.size) {
        final bytes = await file.readAsBytes();
        if (_valid(bytes, spec)) {
          return revision(effect) == version ? bytes : null;
        }
      }
    } on MissingPluginException {
      return null;
    } on FileSystemException {
      // A missing or truncated layer invalidates the entire scene.
    }
    if (revision(effect) == version && _installed.remove(effect)) {
      _changed(effect);
    }
    return null;
  }

  void _changed(ReadAloudMotionEffect effect) {
    _revisions[effect] = revision(effect) + 1;
    if (!_closed) notifyListeners();
  }

  void cancel() {
    final abort = _abort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  void _check() {
    if (_closed || _abort?.isCompleted == true) {
      throw const SceneAssetCancelled();
    }
  }

  Future<void> download(ReadAloudMotionEffect effect) async {
    final client = _client();
    try {
      await _install(effect, (name, spec) async {
        final folder = _folder(effect);
        final uri = Uri.https(
          'raw.githubusercontent.com',
          '/joestar817/legado_NG/$upstream/plugins/theme-${folder.replaceAll('_', '-')}/src/main/assets/listening_motion/cartoon/$folder/$name',
        );
        final abort = _abort!.future;
        final request = http.AbortableRequest('GET', uri, abortTrigger: abort)
          ..followRedirects = false;
        // A transport can still be opening its socket when the user cancels.
        // Release the installation lock without waiting for its first byte.
        final response = await Future.any<http.StreamedResponse>([
          client.send(request),
          abort.then<http.StreamedResponse>(
            (_) => throw const SceneAssetCancelled(),
          ),
        ]).timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) {
          throw FormatException(
            '素材下载失败（HTTP ${response.statusCode}），请重试或导入本地主题包',
          );
        }
        final data = BytesBuilder(copy: false);
        final start = _progress;
        await for (final bytes in response.stream.timeout(
          const Duration(seconds: 30),
        )) {
          _check();
          if (data.length + bytes.length > spec.size) {
            throw FormatException('素材大小不符：$name');
          }
          data.add(bytes);
          _progress = (start + data.length / sizeOf(effect)).clamp(0.0, 1.0);
          if (!_closed) notifyListeners();
        }
        return data.takeBytes();
      });
    } on TimeoutException {
      throw const FormatException('素材下载超时，请重试或导入本地主题包');
    } on http.ClientException {
      throw const FormatException('连接 GitHub 失败，请重试或导入本地主题包');
    } finally {
      client.close();
    }
  }

  Future<void> importZip(ReadAloudMotionEffect effect, Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxZipBytes) {
      throw const FormatException('请选择不超过 32 MiB 的 NG 主题包');
    }
    Map<String, Uint8List>? data;
    return _install(effect, (name, _) async {
      data ??= await compute(_unpack, (effect, bytes));
      return data![name]!;
    });
  }

  Future<void> installFromDirectory(
    ReadAloudMotionEffect effect,
    Directory root,
  ) => _install(effect, (name, spec) async {
    final file = File(p.join(root.path, _folder(effect), name));
    if (await file.length() != spec.size) throw FormatException('素材大小不符：$name');
    return file.readAsBytes();
  });

  Future<void> _install(
    ReadAloudMotionEffect effect,
    Future<Uint8List> Function(String, _Asset) source,
  ) async {
    if (busy) throw const FormatException('请等待当前素材操作完成');
    final files = _files[effect];
    if (files == null) throw ArgumentError.value(effect);
    _abort = Completer<void>();
    _installing = effect;
    _progress = 0;
    notifyListeners();
    Directory? staging;
    try {
      await load();
      _check();
      final root = _root!;
      await root.create(recursive: true);
      staging = await root.createTemp('install-');
      int received = 0;
      for (final entry in files.entries) {
        _check();
        final bytes = await source(entry.key, entry.value);
        _check();
        if (!_valid(bytes, entry.value)) {
          throw FormatException('原版素材校验失败：${entry.key}，请核对版本 18f1160b');
        }
        await File(
          p.join(staging.path, entry.key),
        ).writeAsBytes(bytes, flush: true);
        received += bytes.length;
        _progress = received / sizeOf(effect);
        if (!_closed) notifyListeners();
      }
      _check();
      _abort = null;
      final dest = _scene(effect);
      if (await dest.exists()) {
        // A complete installation of this pinned version is immutable.
        // Replace only incomplete or corrupted installations.
        if (installed(effect)) {
          for (final name in files.keys) {
            if (await read(effect, name) == null) break;
          }
          if (installed(effect)) return;
        }
        await dest.delete(recursive: true);
      }
      await staging.rename(dest.path);
      staging = null;
      _installed.add(effect);
      _changed(effect);
    } catch (_) {
      _check();
      rethrow;
    } finally {
      try {
        if (staging != null && await staging.exists()) {
          await staging.delete(recursive: true);
        }
      } finally {
        _abort = null;
        _installing = null;
        _progress = 0;
        if (!_closed) notifyListeners();
      }
    }
  }

  Future<void> remove(ReadAloudMotionEffect effect) async {
    if (busy) throw const FormatException('请等待当前素材操作完成');
    _removing = true;
    notifyListeners();
    try {
      await load();
      final directory = _scene(effect);
      if (await directory.exists()) await directory.delete(recursive: true);
      _installed.remove(effect);
      _changed(effect);
    } finally {
      _removing = false;
      if (!_closed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _closed = true;
    cancel();
    super.dispose();
  }
}
