import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/media_item.dart';
import 'poster_cache.dart';
import 'shelf_store.dart';

/// A bounded last-known-good copy for each shelf identity. Neither book IDs
/// nor signed URLs are stored in plain text. Rebuild the index from disk.
class ShelfCoverArchive extends ChangeNotifier {
  static final instance = ShelfCoverArchive();
  static String _hash(String value) =>
      sha256.convert(utf8.encode(value)).toString();
  final _files = <String, File>{};
  final _pending = <String, ({String target, Object token})>{};
  final _stale = <String>{};
  static const _budget = 128 << 20;
  int _used = 0;
  Directory? _root;

  Future<void> start() async {
    final shelf = ShelfStore.instance;
    if (!shelf.isReady) return;
    try {
      final base = await getApplicationSupportDirectory();
      await open(
        Directory(p.join(base.path, 'shelf-covers-v1')),
        shelf.storageKeys,
      );
    } catch (_) {
      // An unavailable support directory must not block normal poster loading.
    }
  }

  Future<void> open(Directory root, Iterable<String> keys) async {
    await root.create(recursive: true);
    final live = <String>{};
    if (!await root.list().isEmpty) {
      for (final key in keys.toList()) {
        live.add(_hash(key));
        if (live.length % 128 == 0) await Future<void>.delayed(Duration.zero);
      }
    }
    await enforceImageCacheBudget(root: root, limit: _budget);
    final cutoff = DateTime.now().subtract(PosterCache.stalePeriod);
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      final key = name.split('.').first;
      if (live.contains(key) && name.endsWith('.cover')) {
        final stat = await entity.stat();
        _used += stat.size;
        if (stat.modified.isBefore(cutoff)) _stale.add(entity.path);
        _files[key] = entity;
      } else {
        try {
          await entity.delete();
        } on FileSystemException {
          /* retry next launch */
        }
      }
    }
    _root = root;
    // Startup scans run off the critical path. Refresh already mounted tiles,
    // including offline tiles whose first disk lookup returned nothing.
    notifyListeners();
  }

  File? lookup(String key) => _root == null ? null : _files[_hash(key)];
  bool matches(File file, String url) =>
      !_stale.contains(file.path) && file.path.endsWith('.${_hash(url)}.cover');

  void invalidate(File file) => _stale.add(file.path);

  Future<void> remember(MediaItem item, String url) async {
    if (_root == null) return;
    final shelf = ShelfStore.instance;
    bool current() {
      final record = shelf.recordOf(item);
      return record != null &&
          !record.editedFields.contains('cover') &&
          record.item.cover.trim() == url;
    }

    final key = ShelfStore.keyOf(item);
    final existing = lookup(key);
    if (existing != null && matches(existing, url)) return;
    if (!current()) return;
    try {
      // A stale poster may decode first, then the stream emits its replacement.
      // Check freshness before reserving a write so a stale lookup cannot
      // suppress a concurrent fresh frame for the same URL.
      final info = await PosterCache.instance.getFileFromCache(url);
      if (info == null || !info.validTill.isAfter(DateTime.now())) return;
      await save(key, url, () async => info.file.path, current);
    } catch (_) {
      // The poster cache may be unavailable or being cleared.
    }
  }

  Future<void> save(
    String key,
    String url,
    Future<String?> Function() source,
    bool Function() current,
  ) async {
    final root = _root;
    if (root == null) return;
    final id = _hash(key);
    final target = _hash(url);
    final existing = _files[id];
    if ((existing != null && matches(existing, url)) ||
        _pending[id]?.target == target) {
      return;
    }
    final request = (target: target, token: Object());
    _pending[id] = request;
    var reserved = 0;
    File? temp;
    try {
      final path = await source();
      if (path == null || !current()) return;
      final file = File(path);
      final size = await file.length();
      if (size <= 0 || size > (4 << 20)) return;
      final old = _files[id];
      final previous = old == null ? 0 : (await old.stat()).size;
      if (_used + size - previous > _budget || _pending[id] != request) return;
      reserved = size;
      _used += size;
      // FileImage keys include the path. Replacing the same URL in place
      // would leave previously decoded pixels in Flutter's memory cache.
      final version = DateTime.now().microsecondsSinceEpoch;
      final pathOnDisk = p.join(root.path, '$id.$version.$target.cover');
      temp = await file.copy('$pathOnDisk.part');
      if (_pending[id] != request || !current()) return;
      final installed = await temp.rename(pathOnDisk);
      temp = null;
      reserved = 0;
      _used -= previous;
      _stale.remove(old?.path);
      _files[id] = installed;
      if (old != null && old.path != pathOnDisk) await old.delete();
    } catch (_) {
      // Keep the previous image if copying or renaming failed.
    } finally {
      _used -= reserved;
      if (_pending[id] == request) _pending.remove(id);
      if (temp != null) {
        try {
          await temp.delete();
        } on FileSystemException {
          /* swept on launch */
        }
      }
    }
  }
}
