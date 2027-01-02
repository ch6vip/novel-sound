import 'dart:async';

import 'package:flutter/foundation.dart';

import 'read_aloud_music.dart';
import 'read_aloud_music_sources.dart';

enum ReadAloudMusicSort { name, artist, duration, size, modified }

/// A directory page owns one scan and one cancellable import batch.
class ReadAloudMusicImport extends ChangeNotifier {
  ReadAloudMusicImport(this.library, {ReadAloudMusicSources? sources})
    : sources = sources ?? library.sources;
  final ReadAloudMusicLibrary library;
  final ReadAloudMusicSources sources;
  final Map<String, ReadAloudMusicCandidate> candidates = {};
  final Map<String, ReadAloudMusicDirectory> directories = {};
  final Set<String> selected = {};
  final Map<String, String> failed = {};
  String? root, rootName, error, currentName;
  String? currentDirectory;
  String query = '';
  ReadAloudMusicSort sort = ReadAloudMusicSort.name;
  bool includeHidden = false, includeRecordings = true;
  bool includeSubdirectories = true;
  int minimumSeconds = 0, scanned = 0, checked = 0;
  int added = 0, duplicates = 0, total = 0, unprocessed = 0;
  bool scanning = false, adding = false, stopped = false;
  String? _scan, _batch;
  int _generation = 0;
  bool _disposed = false;

  bool alreadyAdded(ReadAloudMusicCandidate row) =>
      library.tracks.any((track) => track.reference?.uri == row.uri);
  bool selectable(ReadAloudMusicCandidate row) =>
      row.supported && !alreadyAdded(row);
  List<String> get currentPath => [
    ?rootName,
    ...?directories[currentDirectory]?.relativePath,
  ];
  String? get parentDirectory => directories[currentDirectory]?.parentUri;
  List<ReadAloudMusicDirectory> get visibleDirectories {
    final children = directories.values
        .where(
          (directory) =>
              directory.parentUri == currentDirectory &&
              (includeHidden ||
                  !directory.relativePath.any((name) => name.startsWith('.'))),
        )
        .toList();
    children.sort((left, right) {
      final compared = left.name.toLowerCase().compareTo(
        right.name.toLowerCase(),
      );
      return compared == 0 ? left.uri.compareTo(right.uri) : compared;
    });
    return children;
  }

  void navigateTo(String uri) {
    if (adding || !directories.containsKey(uri)) return;
    currentDirectory = uri;
    _notify();
  }

  bool _withinCurrentDirectory(ReadAloudMusicCandidate row) {
    if (currentDirectory == null) return true;
    var directory = row.directoryUri.isEmpty ? row.rootUri : row.directoryUri;
    if (directory == currentDirectory) return true;
    if (!includeSubdirectories) return false;
    final visited = <String>{};
    while (visited.add(directory)) {
      final parent = directories[directory]?.parentUri;
      if (parent == null) return false;
      if (parent == currentDirectory) return true;
      directory = parent;
    }
    return false;
  }

  bool _hidden(ReadAloudMusicCandidate row) {
    return row.name.startsWith('.') ||
        row.relativePath.any((name) => name.startsWith('.'));
  }

  List<ReadAloudMusicCandidate> get visible {
    final search = query.trim().toLowerCase();
    final rows = candidates.values.where((row) {
      if (!_withinCurrentDirectory(row)) return false;
      if (!includeHidden && _hidden(row)) {
        return false;
      }
      if (!includeRecordings &&
          RegExp(
            r'录音|record(?:ing)?',
            caseSensitive: false,
          ).hasMatch('${row.name} ${row.relativePath.join('/')}')) {
        return false;
      }
      if (row.durationMs != null && row.durationMs! < minimumSeconds * 1000) {
        return false;
      }
      return search.isEmpty ||
          '${row.name} ${row.title} ${row.artist} ${row.album} ${row.relativePath.join(' ')}'
              .toLowerCase()
              .contains(search);
    }).toList();
    int number(int? left, int? right) {
      if (left == null) return right == null ? 0 : 1;
      if (right == null) return -1;
      return right.compareTo(left);
    }

    rows.sort((left, right) {
      final compared = switch (sort) {
        ReadAloudMusicSort.name => left.title.toLowerCase().compareTo(
          right.title.toLowerCase(),
        ),
        ReadAloudMusicSort.artist => left.artist.toLowerCase().compareTo(
          right.artist.toLowerCase(),
        ),
        ReadAloudMusicSort.duration => number(
          left.durationMs,
          right.durationMs,
        ),
        ReadAloudMusicSort.size => number(left.size, right.size),
        ReadAloudMusicSort.modified => number(
          left.modifiedMs,
          right.modifiedMs,
        ),
      };
      return compared == 0 ? left.uri.compareTo(right.uri) : compared;
    });
    return rows;
  }

  void updateView({
    String? query,
    ReadAloudMusicSort? sort,
    bool? includeHidden,
    bool? includeRecordings,
    int? minimumSeconds,
    bool? includeSubdirectories,
  }) {
    this.query = query ?? this.query;
    this.sort = sort ?? this.sort;
    this.includeHidden = includeHidden ?? this.includeHidden;
    this.includeRecordings = includeRecordings ?? this.includeRecordings;
    this.minimumSeconds = minimumSeconds ?? this.minimumSeconds;
    this.includeSubdirectories =
        includeSubdirectories ?? this.includeSubdirectories;
    _notify();
  }

  void toggle(String uri) {
    final row = candidates[uri];
    if (adding || row == null || !selectable(row)) return;
    if (!selected.remove(uri)) selected.add(uri);
    _notify();
  }

  void selectVisible({bool invert = false}) {
    if (adding) return;
    final rows = visible.where(selectable).map((row) => row.uri).toList();
    final previous = selected.toSet();
    if (invert) selected.removeAll(rows);
    selected.addAll(rows.where((uri) => !invert || !previous.contains(uri)));
    _notify();
  }

  Future<void> scan(String uri, String name) async {
    if (adding) return;
    final generation = ++_generation;
    final previous = _scan;
    _scan = null;
    if (previous != null) await sources.stopScan(previous);
    if (_disposed || generation != _generation) return;
    if (root != uri) {
      selected.clear();
      currentDirectory = uri;
    }
    currentDirectory ??= uri;
    root = uri;
    rootName = name;
    candidates.clear();
    directories.clear();
    directories[uri] = ReadAloudMusicDirectory(uri: uri, name: name);
    failed.clear();
    error = null;
    scanning = true;
    stopped = false;
    scanned = 0;
    checked = 0;
    _notify();
    try {
      final id = await sources.startScan(uri);
      if (_disposed || generation != _generation) {
        await sources.stopScan(id);
        return;
      }
      _scan = id;
      while (!_disposed && generation == _generation) {
        final batch = await sources.nextScan(id);
        if (_disposed || generation != _generation) return;
        for (final item in batch['directories'] as List? ?? const []) {
          if (item is! Map) continue;
          final directory = ReadAloudMusicDirectory.fromMap(item);
          if (directory.uri.isNotEmpty) directories[directory.uri] = directory;
        }
        for (final item in batch['items'] as List? ?? const []) {
          if (item is! Map) continue;
          final row = ReadAloudMusicCandidate.fromMap(item);
          if (row.uri.isNotEmpty) candidates[row.uri] = row;
        }
        scanned = (batch['scanned'] as num?)?.toInt() ?? scanned;
        checked = (batch['checked'] as num?)?.toInt() ?? checked;
        error = batch['error'] as String?;
        stopped = batch['stopped'] == true;
        _notify();
        if (batch['done'] == true) break;
      }
    } catch (failure) {
      if (!_disposed && generation == _generation) {
        error = '扫描未完成，请重新选择目录或重试。';
      }
    } finally {
      if (!_disposed && generation == _generation) {
        scanning = false;
        _scan = null;
        if (!directories.containsKey(currentDirectory)) currentDirectory = root;
        selected.removeWhere(
          (uri) =>
              !candidates.containsKey(uri) || !selectable(candidates[uri]!),
        );
        _notify();
      }
    }
  }

  Future<void> stopScan() async {
    final id = _scan;
    if (id != null) await sources.stopScan(id);
  }

  Future<void> addSelected() async {
    if (adding || selected.isEmpty) return;
    final rows = [
      for (final uri in selected)
        if (candidates[uri] != null) candidates[uri]!,
    ];
    final batch = 'music-import-${DateTime.now().microsecondsSinceEpoch}';
    _batch = batch;
    adding = true;
    stopped = false;
    added = 0;
    duplicates = 0;
    unprocessed = rows.length;
    total = rows.length;
    failed.clear();
    error = null;
    _notify();
    try {
      await library.importReferences(
        rows,
        batch: batch,
        shouldStop: () => _disposed || stopped,
        onReading: (row) {
          currentName = row.title;
          _notify();
        },
        onResult: (result) {
          if (result.cancelled) return;
          if (result.error != null) {
            failed[result.candidate.uri] = result.error.toString();
          } else {
            if (result.added) {
              added++;
            } else {
              duplicates++;
            }
            selected.remove(result.candidate.uri);
          }
          unprocessed--;
          _notify();
        },
      );
    } finally {
      try {
        await sources.finishBatch(batch);
      } catch (_) {
        error = '批次清理失败，已添加的曲目会保留。';
      }
      _batch = null;
      adding = false;
      currentName = null;
      _notify();
    }
  }

  Future<void> stopAdding() async {
    stopped = true;
    final batch = _batch;
    if (batch != null) await sources.cancelBatch(batch);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    final scan = _scan, batch = _batch;
    if (scan != null) {
      unawaited(sources.stopScan(scan).catchError((Object _) {}));
    }
    if (batch != null) {
      unawaited(sources.cancelBatch(batch).catchError((Object _) {}));
    }
    super.dispose();
  }
}
