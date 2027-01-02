import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'music/music_models.dart';
import 'narration_mix.dart';
import 'platform_channel.dart';
import 'read_aloud_music_sources.dart';

class ReadAloudMusicReferenceResult {
  const ReadAloudMusicReferenceResult({
    required this.candidate,
    this.track,
    this.added = false,
    this.error,
    this.cancelled = false,
  });

  final ReadAloudMusicCandidate candidate;
  final LocalNarrationTrack? track;
  final bool added, cancelled;
  final Object? error;
}

class ReadAloudMusicLibrary extends ChangeNotifier {
  ReadAloudMusicLibrary({
    Future<Directory> Function()? directory,
    ReadAloudMusicSources? sources,
    bool? validateCopies,
  }) : _directory = directory ?? getApplicationSupportDirectory,
       sources = sources ?? ReadAloudMusicSources.instance,
       _validateCopies =
           validateCopies ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);
  static final instance = ReadAloudMusicLibrary();
  static const preferenceKey = 'read_aloud_music_library_v1';
  static const extensions = [
    'mp3',
    'm4a',
    'aac',
    'wav',
    'ogg',
    'oga',
    'flac',
    'opus',
    'amr',
    '3gp',
  ];
  static const maxCopyBytes = 512 * 1024 * 1024;
  final ReadAloudMusicSources sources;
  final bool _validateCopies;
  final Future<Directory> Function() _directory;
  List<LocalNarrationTrack> _tracks = const [];
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();
  String? loadWarning;
  List<LocalNarrationTrack> get tracks => _tracks;

  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(
        preferenceKey,
      );
      if (raw == null) return;
      final data = jsonDecode(raw);
      if (data is! Map || data['version'] != 1 || data['tracks'] is! List) {
        throw const FormatException('曲库格式不兼容');
      }
      _tracks = List.unmodifiable([
        for (final t in data['tracks'] as List)
          if (t is Map) LocalNarrationTrack.fromJson(t),
      ]);
    } catch (_) {
      loadWarning = '本地曲库读取失败，请重新导入音频。';
    } finally {
      notifyListeners();
    }
  }

  Future<void> _persist(
    List<LocalNarrationTrack> tracks, {
    Map<String, LocalNarrationTrack?> changes = const {},
  }) async {
    final preferences = await SharedPreferences.getInstance();
    final updates = <String, String>{
      preferenceKey: jsonEncode({
        'version': 1,
        'tracks': [for (final t in tracks) t.toJson()],
      }),
    };
    if (changes.isNotEmpty) {
      for (final key in preferences.getKeys().where(
        (key) => key.startsWith('narration_mix_v1_'),
      )) {
        final raw = preferences.getString(key);
        if (raw == null) continue;
        Map<String, dynamic> data;
        try {
          data = (jsonDecode(raw) as Map).cast<String, dynamic>();
        } catch (_) {
          continue;
        }
        final previous = data['localQueue'];
        if (previous is! List ||
            !previous.any(
              (row) => row is Map && changes.containsKey(row['id']),
            )) {
          continue;
        }
        final oldIndex = ((data['localIndex'] as num?)?.toInt() ?? 0).clamp(
          0,
          previous.length - 1,
        );
        final selected = previous[oldIndex] is Map
            ? previous[oldIndex]['id']
            : null;
        final queue = <dynamic>[
          for (final row in previous)
            if (row is! Map || !changes.containsKey(row['id']))
              row
            else if (changes[row['id']] != null)
              changes[row['id']]!.toJson(),
        ];
        final selectedIndex = queue.indexWhere(
          (row) => row is Map && row['id'] == selected,
        );
        data['localQueue'] = queue;
        data['localIndex'] = selectedIndex >= 0
            ? selectedIndex
            : oldIndex.clamp(0, queue.isEmpty ? 0 : queue.length - 1);
        if (queue.isEmpty) data['localEnabled'] = false;
        final active = queue.isEmpty ? null : queue[data['localIndex'] as int];
        if (data['localEnabled'] == true && active is Map) {
          data['musicPath'] = active['reference'] is Map
              ? (active['reference'] as Map)['uri']
              : active['path'];
          data['musicTrackId'] = active['id'];
        } else {
          data.remove('musicPath');
          data.remove('musicTrackId');
          data.remove('musicLoop');
        }
        updates[key] = jsonEncode(data);
      }
    }
    final originals = {
      for (final key in updates.keys) key: preferences.getString(key),
    };
    try {
      for (final entry in updates.entries) {
        if (!await preferences.setString(entry.key, entry.value)) {
          throw StateError('曲库或队列保存失败');
        }
      }
    } catch (_) {
      for (final entry in originals.entries) {
        if (entry.value == null) {
          await preferences.remove(entry.key);
        } else {
          await preferences.setString(entry.key, entry.value!);
        }
      }
      rethrow;
    }
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final pending = _writes.then((_) => operation());
    _writes = pending.catchError((Object _) {});
    return pending;
  }

  /// Copy imports own their bytes. Directory imports retain a SAF reference.
  Future<LocalNarrationTrack> importFile(XFile source) async {
    await load();
    final extension = path
        .extension(source.name)
        .replaceFirst('.', '')
        .toLowerCase();
    if (!extensions.contains(extension)) {
      throw const FormatException('请选择支持的音频文件');
    }
    final bytes = await source.length();
    if (bytes <= 0) throw const FormatException('音频文件为空');
    if (bytes > maxCopyBytes) {
      throw const FormatException('副本单文件不能超过 512 MB，请改用目录引用');
    }
    final owned = Directory(
      path.join((await _directory()).path, 'read-aloud-music'),
    );
    await owned.create(recursive: true);
    final pending = File(
      path.join(
        owned.path,
        '.${DateTime.now().microsecondsSinceEpoch}.pending',
      ),
    );
    try {
      await source.saveTo(pending.path);
      if (await pending.length() != bytes) throw StateError('音频复制不完整');
      final id = (await sha256.bind(pending.openRead()).first).toString();
      final existing = _tracks
          .where((t) => t.id == id || t.reference?.digest == id)
          .firstOrNull;
      if (existing != null &&
          (existing.reference != null || await File(existing.path).exists())) {
        return existing;
      }
      final metadata = _validateCopies
          ? await sources.inspectCopy(pending.path, source.name)
          : null;
      if (metadata != null && !metadata.supported) {
        throw FormatException(metadata.reason ?? '此设备无法解码音频');
      }
      final target = File(path.join(owned.path, '$id.$extension'));
      await pending.rename(target.path);
      final title = path.basenameWithoutExtension(source.name).trim();
      final track = LocalNarrationTrack(
        id: id,
        title: metadata?.title ?? (title.isEmpty ? source.name : title),
        path: target.path,
        bytes: bytes,
        artist: metadata?.artist ?? '',
        album: metadata?.album ?? '',
        mime: metadata?.mime ?? '',
        coverPath: metadata?.coverPath ?? '',
        durationMs: metadata?.durationMs,
        modifiedMs: metadata?.modifiedMs,
      );
      await _enqueue(() async {
        final next = List<LocalNarrationTrack>.unmodifiable([
          ..._tracks.where((t) => t.id != id),
          track,
        ]);
        await _persist(next);
        _tracks = next;
        notifyListeners();
      });
      return track;
    } finally {
      if (await pending.exists()) await pending.delete();
    }
  }

  Future<({LocalNarrationTrack track, bool added})> importReference(
    ReadAloudMusicCandidate candidate, {
    String? batch,
  }) async {
    late ReadAloudMusicReferenceResult result;
    await importReferences(
      [candidate],
      batch: batch,
      onResult: (value) => result = value,
    );
    if (result.error != null) throw result.error!;
    return (track: result.track!, added: result.added);
  }

  /// Registers at most four files at once and saves every twenty new tracks.
  /// All native work finishes before this operation releases the write queue.
  Future<void> importReferences(
    Iterable<ReadAloudMusicCandidate> candidates, {
    String? batch,
    bool Function()? shouldStop,
    void Function(ReadAloudMusicCandidate candidate)? onReading,
    void Function(ReadAloudMusicReferenceResult result)? onResult,
  }) {
    final rows = candidates.toList(growable: false);
    return _enqueue(() async {
      await load();
      final pending = <String, LocalNarrationTrack>{};
      final results = <ReadAloudMusicReferenceResult>[];
      final byId = <String, LocalNarrationTrack>{};
      final byDigest = <String, LocalNarrationTrack>{};
      final byUri = <String, LocalNarrationTrack>{};
      void index(LocalNarrationTrack track) {
        byId[track.id] = track;
        byDigest[track.reference?.digest ?? track.id] = track;
        final uri = track.reference?.uri;
        if (uri != null) byUri[uri] = track;
      }

      void rebuildIndex() {
        byId.clear();
        byDigest.clear();
        byUri.clear();
        _tracks.forEach(index);
      }

      rebuildIndex();
      Future<void> discard(LocalNarrationTrack track) async {
        if (track.reference == null ||
            pending[track.id]?.reference != null ||
            _tracks.any(
              (saved) => saved.id == track.id && saved.reference != null,
            )) {
          return;
        }
        // The native operation keeps shared SAF grants and external files.
        await sources.removeReference(track.id);
      }

      Future<void> flush() async {
        if (pending.isEmpty) return;
        final tracks = pending.values.toList(growable: false);
        final completed = results.toList(growable: false);
        final next = List<LocalNarrationTrack>.unmodifiable([
          ..._tracks,
          ...tracks,
        ]);
        Object? failure;
        try {
          await _persist(next);
        } catch (error) {
          failure = error;
        }
        pending.clear();
        results.clear();
        if (failure == null) {
          _tracks = next;
          notifyListeners();
          for (final result in completed) {
            onResult?.call(result);
          }
          return;
        }
        rebuildIndex();
        final cleanupFailures = <String, Object>{};
        for (final track in tracks) {
          try {
            await discard(track);
          } catch (error) {
            cleanupFailures[track.id] = error;
          }
        }
        for (final result in completed) {
          final cleanup = cleanupFailures[result.track!.id];
          onResult?.call(
            ReadAloudMusicReferenceResult(
              candidate: result.candidate,
              error: cleanup == null
                  ? failure
                  : StateError('$failure，音频引用清理失败 $cleanup'),
            ),
          );
        }
      }

      Future<ReadAloudMusicReferenceResult> read(
        ReadAloudMusicCandidate candidate,
      ) async {
        if (shouldStop?.call() == true) {
          return ReadAloudMusicReferenceResult(
            candidate: candidate,
            cancelled: true,
          );
        }
        try {
          onReading?.call(candidate);
          if (!candidate.supported) {
            throw FormatException(candidate.reason ?? '不支持此音频');
          }
          return ReadAloudMusicReferenceResult(
            candidate: candidate,
            track:
                byUri[candidate.uri] ??
                await sources.register(candidate, batch: batch),
          );
        } catch (error) {
          return ReadAloudMusicReferenceResult(
            candidate: candidate,
            error: error,
            cancelled:
                shouldStop?.call() == true &&
                error is PlatformException &&
                error.code == 'music_cancelled',
          );
        }
      }

      try {
        for (var offset = 0; offset < rows.length;) {
          if (shouldStop?.call() == true) break;
          final count = pending.length > 16 ? 20 - pending.length : 4;
          final end = offset + count < rows.length
              ? offset + count
              : rows.length;
          final prepared = await Future.wait([
            for (var i = offset; i < end; i++) read(rows[i]),
          ]);
          offset = end;
          // Keep selection order even when native reads finish out of order.
          for (final result in prepared) {
            if (result.cancelled || result.error != null) {
              onResult?.call(result);
              continue;
            }
            final track = result.track!;
            final digest = track.reference?.digest ?? track.id;
            final existing = byId[track.id] ?? byDigest[digest] ?? byId[digest];
            if (existing != null) {
              try {
                await discard(track);
              } catch (error) {
                onResult?.call(
                  ReadAloudMusicReferenceResult(
                    candidate: result.candidate,
                    error: error,
                  ),
                );
                continue;
              }
              final duplicate = ReadAloudMusicReferenceResult(
                candidate: result.candidate,
                track: existing,
              );
              if (pending.containsKey(existing.id)) {
                results.add(duplicate);
              } else {
                onResult?.call(duplicate);
              }
              continue;
            }
            pending[track.id] = track;
            index(track);
            results.add(
              ReadAloudMusicReferenceResult(
                candidate: result.candidate,
                track: track,
                added: true,
              ),
            );
            if (pending.length == 20) await flush();
          }
        }
      } finally {
        // A stop preserves completed registrations, including a partial group.
        await flush();
      }
    });
  }

  Future<void> updateDetails(
    String id, {
    required String title,
    required String artist,
    required String album,
  }) => _enqueue(() async {
    await load();
    final previous = _tracks.where((track) => track.id == id).firstOrNull;
    if (previous == null) throw StateError('曲目已移除');
    if (title.trim().isEmpty) throw const FormatException('歌曲名称不能为空');
    final updated = previous.copyWith(
      title: title.trim(),
      artist: artist.trim(),
      album: album.trim(),
    );
    final next = List<LocalNarrationTrack>.unmodifiable([
      for (final track in _tracks) track.id == id ? updated : track,
    ]);
    await _persist(next, changes: {id: updated});
    _tracks = next;
    notifyListeners();
  });

  Future<void> relocate(String id, ReadAloudMusicCandidate candidate) =>
      _enqueue(() async {
        await load();
        final previous = _tracks.where((track) => track.id == id).firstOrNull;
        if (previous == null) throw StateError('曲目已移除');
        final prepared = await sources.register(
          candidate,
          replaceId: id,
          expectedDigest: previous.reference?.digest ?? id,
        );
        final updated = prepared.copyWith(
          title: previous.title,
          artist: previous.artist,
          album: previous.album,
        );
        final next = List<LocalNarrationTrack>.unmodifiable([
          for (final track in _tracks) track.id == id ? updated : track,
        ]);
        try {
          await _persist(next, changes: {id: updated});
        } catch (_) {
          await sources.restoreReference(previous);
          rethrow;
        }
        _tracks = next;
        notifyListeners();
        if (previous.reference == null) await _removeOwnedCopy(previous);
      });

  Future<void> remove(String id) => removeMany({id});
  Future<void> removeMany(Set<String> ids) => _enqueue(() async {
    await load();
    final removed = _tracks.where((t) => ids.contains(t.id)).toList();
    if (removed.isEmpty) return;
    final next = List<LocalNarrationTrack>.unmodifiable(
      _tracks.where((t) => !ids.contains(t.id)),
    );
    await _persist(
      next,
      changes: {for (final track in removed) track.id: null},
    );
    _tracks = next;
    notifyListeners();
    for (final track in removed) {
      if (track.reference != null) {
        await sources.removeReference(track.id);
        continue;
      }
      await _removeOwnedCopy(track);
    }
  });

  Future<void> _removeOwnedCopy(LocalNarrationTrack track) async {
    final owned = path.join((await _directory()).path, 'read-aloud-music');
    if (path.dirname(path.normalize(track.path)) != path.normalize(owned)) {
      return;
    }
    final file = File(track.path);
    if (await file.exists()) await file.delete();
  }
}

class ReadAloudMusicProgress {
  const ReadAloudMusicProgress({
    this.trackId,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = false,
    this.owner,
    this.revision = 0,
    this.manualPaused = false,
    this.loading = false,
    this.seekable = false,
    this.temporary = false,
    this.preview,
    this.previewError,
  });
  final String? trackId;
  final Duration position, duration;
  final bool playing;
  final String? owner;
  final int revision;
  final bool manualPaused, loading, seekable, temporary;
  final ReadAloudMusicProgress? preview;
  final String? previewError;
  static const _channel = AppMethodChannel('fqapp/system_tts');

  static Future<ReadAloudMusicProgress> read({String? owner}) async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
      'narrationMusicState',
      {'owner': ?owner},
    );
    return _fromMap(raw);
  }

  static ReadAloudMusicProgress _fromMap(
    Map<Object?, Object?>? raw,
  ) => ReadAloudMusicProgress(
    trackId: raw?['trackId'] as String?,
    position: Duration(milliseconds: (raw?['position'] as num?)?.toInt() ?? 0),
    duration: Duration(milliseconds: (raw?['duration'] as num?)?.toInt() ?? 0),
    playing: raw?['playing'] == true,
    owner: raw?['owner'] as String?,
    revision: (raw?['revision'] as num?)?.toInt() ?? 0,
    manualPaused: raw?['manualPaused'] == true,
    loading: raw?['loading'] == true,
    seekable: raw?['seekable'] == true,
    temporary: raw?['temporary'] == true,
    preview: raw?['preview'] is Map
        ? _fromMap((raw!['preview'] as Map).cast<Object?, Object?>())
        : null,
    previewError: raw?['previewError'] as String?,
  );

  static Future<void> seek(
    String trackId,
    Duration position, {
    String? owner,
    int? revision,
  }) => _channel.invokeMethod<void>('seekNarrationMusic', {
    'trackId': trackId,
    'position': position.inMilliseconds,
    'owner': ?owner,
    'revision': ?revision,
  });
}

/// Explicit controls use both the reading-session owner and a visible-page
/// token. Runtime pause, preview and progress are never persisted with a book.
class ReadAloudMusicControl {
  static const _channel = AppMethodChannel('fqapp/system_tts');

  static Future<void> visible(String owner, String page, bool visible) =>
      _channel.invokeMethod<void>('narrationMusicVisible', {
        'owner': owner,
        'page': page,
        'visible': visible,
      });

  static Map<String, Object> _selection(
    String owner,
    String page,
    NarrationMix mix,
    bool sessionActive, {
    MusicPlaybackSource? source,
  }) {
    final track = mix.localTrack!;
    return {
      'owner': owner,
      'page': page,
      'enabled': mix.localEnabled,
      'trackId': track.nativeTrackId,
      'path': track.isOnline ? (source?.url ?? '') : track.source,
      'volume': mix.musicVolume,
      'loop': mix.musicMode == NarrationMusicMode.one,
      'sessionActive': sessionActive,
      if (track.isOnline) ...{
        'online': true,
        if (source != null && source.headers.isNotEmpty)
          'headers': source.headers,
        if (source?.standalonePreview == true) 'standalonePreview': true,
      },
    };
  }

  static Future<void> prepare(
    String owner,
    String page,
    NarrationMix mix, {
    required bool sessionActive,
    MusicPlaybackSource? source,
  }) async {
    if (mix.localTrack == null) return;
    await _channel.invokeMethod<void>(
      'prepareNarrationMusic',
      _selection(owner, page, mix, sessionActive, source: source),
    );
  }

  static Future<void> play(
    String owner,
    String page,
    NarrationMix mix, {
    required bool sessionActive,
    MusicPlaybackSource? source,
  }) async {
    if (mix.localTrack == null) return;
    await _channel.invokeMethod<void>(
      'playNarrationMusic',
      _selection(owner, page, mix, sessionActive, source: source),
    );
  }

  static Future<void> pause(String owner) =>
      _channel.invokeMethod<void>('pauseNarrationMusic', {'owner': owner});

  static Future<void> preview(
    String owner,
    String page,
    LocalNarrationTrack track, {
    double volume = .22,
    MusicPlaybackSource? source,
  }) => _channel.invokeMethod<void>('previewNarrationMusic', {
    'owner': owner,
    'page': page,
    'trackId': track.nativeTrackId,
    'path': track.isOnline ? (source?.url ?? '') : track.source,
    'volume': volume,
    if (track.isOnline) ...{
      'online': true,
      if (source != null && source.headers.isNotEmpty)
        'headers': source.headers,
      if (source?.standalonePreview == true) 'standalonePreview': true,
    },
  });

  static Future<void> stopPreview(String owner) => _channel.invokeMethod<void>(
    'stopNarrationMusicPreview',
    {'owner': owner},
  );

  static Future<void> previewCandidate(
    String owner,
    String page,
    ReadAloudMusicCandidate candidate,
  ) => _channel.invokeMethod<void>('previewNarrationMusicCandidate', {
    'owner': owner,
    'page': page,
    'trackId': candidate.uri,
    'path': candidate.uri,
    'rootUri': candidate.rootUri,
    'volume': .22,
  });
}
