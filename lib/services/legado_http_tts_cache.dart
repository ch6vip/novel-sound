// Listen Time reference (2026-12-30): file reuse and synthesis retry policy.
// Copyright (c) 2026 Listen Time contributors. Upstream portions retain
// AGPL-3.0-or-later. See assets/licenses/listen-time/PORTING.md for scope.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'app_log.dart';
import 'backend_transport.dart';
import 'legado_http_tts_rule.dart';
import 'legado_http_tts_synthesizer.dart';
import 'legado_tts_speech_marks.dart';
import 'read_aloud_shared_cache.dart';

/// A leased file cannot be evicted while queued, playing or paused.
class HttpTtsCachedClip {
  HttpTtsCachedClip._(
    this.file,
    this._release,
    this._retain,
    this._valid,
    this._marks, [
    this.producer,
    this._completed,
    this.settled,
  ]);
  final File file;
  final LegadoTtsSpeechMarks? _marks;
  final BackendRequest? producer;
  final Future<void>? settled;
  HttpTtsCachedClip? get completed => _completed?.call();
  final HttpTtsCachedClip? Function()? _completed;
  bool get isStream => producer != null;
  File? get cachedFile => isStream ? _completed?.call()?.file : file;
  LegadoTtsSpeechMarks? get speechMarks =>
      _marks ?? _completed?.call()?.speechMarks;

  // A growing decoder source is never an LRU entry. Its last lease releases
  // both the transient file and the regular, validated clip when available.
  factory HttpTtsCachedClip.streaming({
    required File file,
    required BackendRequest producer,
    required Future<void> settled,
    required HttpTtsCachedClip? Function() completed,
    required bool Function() valid,
    required void Function() close,
  }) {
    var references = 0;
    HttpTtsCachedClip acquire() {
      references++;
      return HttpTtsCachedClip._(
        file,
        () {
          if (--references == 0) close();
        },
        acquire,
        valid,
        null,
        producer,
        completed,
        settled,
      );
    }

    return acquire();
  }
  final bool Function() _valid;
  bool get isValid => !_released && _valid();
  final void Function() _release;
  final HttpTtsCachedClip Function() _retain;

  HttpTtsCachedClip retain() {
    if (!isValid) throw StateError('Clip already released or invalidated');
    return _retain();
  }

  /// Keep the completed input, or its producer while a growing input is
  /// unavailable. The returned lease belongs to the caller.
  HttpTtsCachedClip? retainForResume() {
    if (_released) return null;
    final full = completed;
    if (full?.isValid == true) return full!.retain();
    if (isValid || isStream && producer?.isCancelled == false) {
      return _retain();
    }
    return null;
  }

  /// A failed growing input can still finish in the regular cache. Waiting
  /// never starts another synthesis and does not consume this lease.
  Future<HttpTtsCachedClip?> retainCompleted({
    BackendRequest? cancellation,
  }) async {
    if (!isStream || _released || cancellation?.isCancelled == true) {
      return null;
    }
    final ready = completed;
    if (ready?.isValid == true) return ready!.retain();
    await Future.any<void>([
      settled!,
      if (cancellation != null) cancellation.whenCancelled,
    ]);
    if (_released || cancellation?.isCancelled == true) return null;
    final full = completed;
    return full?.isValid == true ? full!.retain() : null;
  }

  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _release();
  }
}

class HttpTtsCacheUsage {
  const HttpTtsCacheUsage({
    required this.totalBytes,
    required this.bookBytes,
    required this.files,
    required this.bookFiles,
    required this.pinnedBytes,
  });
  final int totalBytes, bookBytes, files, bookFiles, pinnedBytes;
}

class HttpTtsCacheClearResult {
  const HttpTtsCacheClearResult({
    required this.removedFiles,
    required this.removedBytes,
    required this.deferredFiles,
  });
  final int removedFiles, removedBytes, deferredFiles;
}

/// Persistent, bounded audio cache. Only complete files are published; request
/// credentials and spoken text occur only in the hashed key, never filenames.
class LegadoHttpTtsCache {
  LegadoHttpTtsCache({
    required this.directory,
    this._maxBytes = 40 * 1024 * 1024,
    this.externalBytes,
    ReadAloudSharedCache? sharedCache,
  }) : sharedCache = sharedCache ?? ReadAloudSharedCache.platform;

  final Future<Directory> Function() directory;

  /// Another cache owner may trim its own files before reporting its usage.
  /// Files leased by that owner never need to be deleted from this cache.
  final Future<int> Function()? externalBytes;
  final ReadAloudSharedCache? sharedCache;
  int _maxBytes;
  int get maxBytes => _maxBytes;
  // Players and settings screens can open the same cache independently.
  // Share leases and publication ordering within this isolate. No network
  // request or native synthesis runs under the filesystem lock.
  static final _pins = <String, int>{};
  static final _invalid = <String>{};
  static final _retired = <String>{};
  static final _preserved = <String, Set<BackendRequest>>{};
  static final _io = <String, Future<void>>{};
  static int _serial = 0;
  static final _bookEpochs = <String, int>{};
  static final _clearing = <String, Set<Future<void>>>{};
  static final _pending = <(String, String, int), Completer<void>>{};
  static final _sharedOperations = <String>{};

  static const _audioExtensions = {
    '.mp3',
    '.wav',
    '.ogg',
    '.opus',
    '.flac',
    '.aac',
    '.m4a',
    '.webm',
  };

  static bool _isAudio(File file) =>
      _audioExtensions.contains(p.extension(file.path));

  static File _timingFile(File audio) => File('${audio.path}.timing');

  static Future<int> _entrySize(File audio) async {
    final timing = _timingFile(audio);
    return await audio.length() +
        (await timing.exists() ? await timing.length() : 0);
  }

  static Future<void> _deleteAudio(File audio) async {
    await audio.delete();
    final timing = _timingFile(audio);
    if (await timing.exists()) await timing.delete();
  }

  static Future<LegadoTtsSpeechMarks?> _readSpeechMarks(File audio) async {
    try {
      final timing = _timingFile(audio);
      if (!await timing.exists() || await timing.length() > 512 * 1024) {
        return null;
      }
      final value = jsonDecode(await timing.readAsString());
      if (value is! Map ||
          value['version'] != 1 ||
          value['audioSha256'] !=
              (await sha256.bind(audio.openRead()).first).toString()) {
        return null;
      }
      return LegadoTtsSpeechMarks.fromStoredStarts(value['startsMs']);
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<void> _writeSpeechMarks(
    File file,
    LegadoHttpTtsAudio audio,
  ) async {
    final timing = _timingFile(file);
    final temporary = File('${timing.path}.${++_serial}.tmp');
    try {
      if (await timing.exists()) await timing.delete();
      final marks = audio.speechMarks;
      if (marks == null) return;
      await temporary.writeAsString(
        jsonEncode({
          'version': 1,
          'audioSha256': sha256.convert(audio.bytes).toString(),
          'startsMs': marks.startsMs,
        }),
        flush: true,
      );
      await temporary.rename(timing.path);
    } on FileSystemException {
      // Optional timing must never turn playable audio into a failed request.
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
      } on FileSystemException {
        /* Best-effort cache cleanup. */
      }
    }
  }

  static Future<void> _removeOrphanTiming(Directory root) async {
    if (!await root.exists()) return;
    await for (final entry in root.list(followLinks: false)) {
      if (entry is File && entry.path.endsWith('.timing')) {
        final audio = entry.path.substring(
          0,
          entry.path.length - '.timing'.length,
        );
        if (_isAudio(File(audio)) &&
            !_pins.containsKey(audio) &&
            !await File(audio).exists()) {
          await entry.delete();
        }
      } else if (entry is Directory &&
          RegExp(r'^book-[0-9a-f]{64}$').hasMatch(p.basename(entry.path))) {
        await _removeOrphanTiming(entry);
      }
    }
  }

  Future<Directory> _root() async {
    final root = Directory(p.normalize((await directory()).absolute.path));
    var existing = root;
    final missing = <String>[];
    while (!await existing.exists()) {
      final parent = existing.parent;
      if (parent.path == existing.path) return root;
      missing.add(p.basename(existing.path));
      existing = parent;
    }
    // Aliases of Android's cache directory must share the same IO queue and
    // pin keys, even before this particular cache directory has been created.
    return Directory(
      p.joinAll([await existing.resolveSymbolicLinks(), ...missing.reversed]),
    );
  }

  static String _bookScope(String bookId) =>
      'book-${sha256.convert(utf8.encode(bookId))}';

  static Directory _bookDirectory(Directory root, String bookId) =>
      Directory('${root.path}${Platform.pathSeparator}${_bookScope(bookId)}');

  Future<void> updateMaxBytes(int value, {bool trimNow = true}) {
    RangeError.checkNotNegative(value, 'maxBytes');
    _maxBytes = value;
    return trimNow ? trim() : Future<void>.value();
  }

  /// Traverse only our flat legacy cache and hashed book directories. Links,
  /// unrelated directories and unfinished writes never participate in eviction.
  Stream<File> _files(Directory root) async* {
    if (!await root.exists()) return;
    await for (final entry in root.list(followLinks: false)) {
      if (entry is File && _isAudio(entry)) {
        yield entry;
      } else if (entry is Directory &&
          RegExp(r'^book-[0-9a-f]{64}$').hasMatch(
            entry.uri.pathSegments.where((part) => part.isNotEmpty).last,
          )) {
        await for (final file in entry.list(followLinks: false)) {
          if (file is File && _isAudio(file)) yield file;
        }
      }
    }
  }

  Future<HttpTtsCacheUsage> usage({String? bookId}) async {
    final root = await _root();
    return _locked(root, () async {
      final scope = bookId == null ? null : _bookDirectory(root, bookId).path;
      var total = 0, book = 0, files = 0, bookFiles = 0, pinned = 0;
      await for (final file in _files(root)) {
        final size = await _entrySize(file);
        total += size;
        files++;
        if (file.parent.path == scope) {
          book += size;
          bookFiles++;
        }
        if (_pins.containsKey(file.path)) pinned += size;
      }
      return HttpTtsCacheUsage(
        totalBytes: total,
        bookBytes: book,
        files: files,
        bookFiles: bookFiles,
        pinnedBytes: pinned,
      );
    });
  }

  /// Retire only this book. Producers that started before this call cannot
  /// publish afterwards. A decoder's file survives until its final lease ends.
  Future<HttpTtsCacheClearResult> clearBook(
    String bookId, {
    Set<BackendRequest> preserveRequests = const {},
  }) async {
    // Register before resolving the directory. A publication can finish its
    // platform transaction while path_provider or canonicalization is pending.
    final ready = Completer<void>();
    final pending = _clearing.putIfAbsent(bookId, () => {});
    pending.add(ready.future);
    final epoch = ++_serial;
    late Directory root;
    late Directory dir;
    try {
      root = await _root();
      dir = _bookDirectory(root, bookId);
      final scope = dir.path;
      if (epoch > (_bookEpochs[scope] ?? 0)) {
        _preserved[scope] = {...preserveRequests};
        _bookEpochs[scope] = epoch;
      }
    } finally {
      pending.remove(ready.future);
      if (pending.isEmpty && identical(_clearing[bookId], pending)) {
        _clearing.remove(bookId);
      }
      // Publication waits only for the generation change, never for the
      // filesystem cleanup that must join its own IO queue afterwards.
      ready.complete();
    }
    return _locked(root, () async {
      var removedFiles = 0, removedBytes = 0, deferredFiles = 0;
      if (await dir.exists()) {
        await for (final entry in dir.list(followLinks: false)) {
          if (entry is! File || !_isAudio(entry)) continue;
          _retired.add(entry.path);
          if (_pins.containsKey(entry.path)) {
            deferredFiles++;
          } else {
            final size = await _entrySize(entry);
            await _deleteAudio(entry);
            _retired.remove(entry.path);
            _invalid.remove(entry.path);
            removedFiles++;
            removedBytes += size;
          }
        }
        await _removeOrphanTiming(dir);
      }
      return HttpTtsCacheClearResult(
        removedFiles: removedFiles,
        removedBytes: removedBytes,
        deferredFiles: deferredFiles,
      );
    });
  }

  static Future<void> _awaitPendingClears(
    String? bookId,
    BackendRequest cancellation,
  ) async {
    if (bookId == null) return;
    while (true) {
      final pending = _clearing[bookId]?.toList();
      if (pending == null || pending.isEmpty) return;
      await Future.any([Future.wait(pending), cancellation.whenCancelled]);
      if (cancellation.isCancelled) throw BackendRequestAborted('朗读请求已取消');
    }
  }

  static String key(LegadoHttpTtsRule rule, String text, double rate) {
    Object? canonical(Object? value) {
      if (value is Map) {
        final keys = value.keys.cast<String>().toList()..sort();
        return {for (final k in keys) k: canonical(value[k])};
      }
      if (value is List) return value.map(canonical).toList();
      return value;
    }

    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              2, // Includes listen-time speech whitespace normalization.
              canonical(rule.toJson()),
              if (rule.expression.isNotEmpty) canonical(rule.expression),
              rule.validate().usesSpeakSpeed ? rate : 1,
              LegadoHttpTtsSynthesizer.normalizeSpeakText(text),
            ]),
          ),
        )
        .toString();
  }

  Future<T> _locked<T>(Directory root, Future<T> Function() action) async {
    final previous = _io[root.path];
    final done = Completer<void>();
    _io[root.path] = done.future;
    final operation = ++_serial;
    final coordinator = sharedCache;
    var coordinated = false;
    T? value;
    Object? error;
    StackTrace? stack;
    Set<String> pins() => {
      for (final path in _pins.keys)
        if (p.isWithin(root.path, path)) path,
    };
    try {
      if (previous != null) await previous;
      if (coordinator != null) {
        coordinated = await coordinator.begin(
          root: root,
          operation: operation,
          capacityBytes: maxBytes,
          pins: pins(),
        );
      }
      if (coordinated) _sharedOperations.add(root.path);
      value = await action();
    } catch (caught, trace) {
      error = caught;
      stack = trace;
    } finally {
      if (coordinated) {
        try {
          await coordinator!.end(
            root: root,
            operation: operation,
            capacityBytes: maxBytes,
            pins: pins(),
          );
        } catch (caught, trace) {
          // A publication whose maintenance failed never hands a hidden pin
          // to the caller. Publish the corrected snapshot in one bounded retry.
          if (value case final HttpTtsCachedClip clip) clip.release();
          error ??= caught;
          stack ??= trace;
          try {
            await coordinator!.end(
              root: root,
              operation: operation,
              capacityBytes: maxBytes,
              pins: pins(),
            );
          } catch (_) {
            // The original failure reaches the caller. Engine disposal also
            // releases its native protection if the channel has detached.
          }
        }
        _sharedOperations.remove(root.path);
      }
      if (identical(_io[root.path], done.future)) _io.remove(root.path);
      done.complete();
    }
    if (error != null) Error.throwWithStackTrace(error, stack!);
    return value as T;
  }

  HttpTtsCachedClip _lease(
    Directory root,
    File file, [
    LegadoTtsSpeechMarks? speechMarks,
  ]) {
    _pins.update(file.path, (count) => count + 1, ifAbsent: () => 1);
    return HttpTtsCachedClip._(
      file,
      () {
        _unpin(file);
        // Queue maintenance before release returns. Resolving the directory
        // again would let a following usage query overtake this cleanup.
        unawaited(_trimAfterRelease(root));
      },
      () => _lease(root, file, speechMarks),
      () => !_invalid.contains(file.path),
      speechMarks,
    );
  }

  Future<void> _trimAfterRelease(Directory root) async {
    try {
      await _locked(root, () => _trim(root));
    } on FileSystemException {
      // OS cache cleanup or a busy decoder must not interrupt playback.
    } catch (error) {
      // Release is synchronous. Keep maintenance failures visible without
      // sending an unhandled channel error into the playback event loop.
      AppLog.w('read-aloud-cache', '释放音频后的缓存维护失败（${error.runtimeType}）');
    }
  }

  static void _unpin(File file) {
    final count = _pins[file.path]! - 1;
    if (count == 0) {
      _pins.remove(file.path);
    } else {
      _pins[file.path] = count;
    }
  }

  /// Retire a failed decoder input without deleting another player's lease.
  /// New requests bypass it; the last release removes the retired file.
  Future<void> invalidate(HttpTtsCachedClip clip) {
    if (clip.isStream) return Future.value();
    _invalid.add(clip.file.path);
    return trim();
  }

  Future<HttpTtsCachedClip> obtain({
    required String key,
    required BackendRequest cancellation,
    required Future<LegadoHttpTtsAudio> Function() synthesize,
    String? bookId,
    void Function()? onHit,
    Future<bool> Function(File file)? validateFile,
    bool Function(Object error)? shouldRetry,
  }) async {
    // Run beneath the IO lock for both the initial hit and the second
    // lookup after synthesis. An invalid pinned file is retired on release.
    Future<bool> reusable(File file) async {
      if (_invalid.contains(file.path)) return false;
      try {
        if (await file.length() > 0 &&
            (validateFile == null || await validateFile(file))) {
          await file.setLastModified(DateTime.now());
          return !_invalid.contains(file.path);
        }
      } on FileSystemException {
        // The OS can evict a cache entry between listing, validation and
        // touching it. Treat that as a miss, including after synthesis.
        if (_pins.containsKey(file.path)) _invalid.add(file.path);
        return false;
      }
      if (_pins.containsKey(file.path)) {
        _invalid.add(file.path);
      } else {
        try {
          await _deleteAudio(file);
        } on PathNotFoundException {
          // Already evicted.
        } on FileSystemException {
          _invalid.add(file.path);
        }
      }
      return false;
    }

    if (cancellation.isCancelled) throw BackendRequestAborted('请求已取消');
    final requested = ++_serial;
    final root = await _root();
    while (_clearing[bookId]?.isNotEmpty == true) {
      await _awaitPendingClears(bookId, cancellation);
    }
    final dir = bookId == null ? root : _bookDirectory(root, bookId);
    final scope = dir.path;
    final epoch = _bookEpochs[scope] ?? 0;
    void requireCurrent() {
      if (cancellation.isCancelled ||
          (((_bookEpochs[scope] ?? 0) != epoch ||
                  (_bookEpochs[scope] ?? 0) > requested) &&
              !(_preserved[scope]?.contains(cancellation) ?? false))) {
        throw BackendRequestAborted('音频任务已取消或缓存已清理');
      }
    }

    // Coalesce book-scoped playback and prefetch. Waiters own their own
    // cancellation and retry after a failed or cancelled producer. Legacy
    // unscoped callers retain their independent writer semantics.
    final job = (scope, key, epoch);
    Completer<void>? owned;
    try {
      if (bookId != null) {
        while (true) {
          final prior = _pending[job];
          if (prior == null) break;
          await Future.any([prior.future, cancellation.whenCancelled]);
          requireCurrent();
        }
        _pending[job] = owned = Completer<void>();
      }
      requireCurrent();
      final clip = await _loadOrCreate(
        root: root,
        dir: dir,
        key: key,
        epoch: epoch,
        requireCurrent: requireCurrent,
        cancellation: cancellation,
        synthesize: synthesize,
        onHit: onHit,
        reusable: reusable,
        shouldRetry: shouldRetry,
      );
      try {
        // Clear may advance this book while publication awaits filesystem
        // maintenance. No stale result may acquire a playback owner afterwards.
        while (_clearing[bookId]?.isNotEmpty == true) {
          await _awaitPendingClears(bookId, cancellation);
        }
        requireCurrent();
        return clip;
      } catch (_) {
        clip.release();
        rethrow;
      }
    } finally {
      _preserved[scope]?.remove(cancellation);
      if (owned != null) {
        _pending.remove(job);
        owned.complete();
      }
    }
  }

  Future<HttpTtsCachedClip> _loadOrCreate({
    required Directory root,
    required Directory dir,
    required String key,
    required int epoch,
    required void Function() requireCurrent,
    required BackendRequest cancellation,
    required Future<LegadoHttpTtsAudio> Function() synthesize,
    required Future<bool> Function(File file) reusable,
    void Function()? onHit,
    bool Function(Object error)? shouldRetry,
  }) async {
    final scope = dir.path;
    final hit = await _locked(root, () async {
      await dir.create(recursive: true);
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is! File ||
            !entry.uri.pathSegments.last.startsWith('$key.')) {
          continue;
        }
        if (!_isAudio(entry) ||
            _invalid.contains(entry.path) ||
            _retired.contains(entry.path)) {
          continue;
        }
        if (!await reusable(entry)) continue;
        requireCurrent();
        return _lease(root, entry, await _readSpeechMarks(entry));
      }
      return null;
    });
    if (hit != null) {
      try {
        requireCurrent();
      } catch (_) {
        hit.release();
        rethrow;
      }
      onHit?.call();
      return hit;
    }
    requireCurrent();
    // A transport may take arbitrarily long to settle after cancellation.
    // Release this key and its scheduler slot immediately. Only the caller
    // that won the race may enter the publication step below.
    Future<LegadoHttpTtsAudio> produce() async {
      final stopped = Completer<LegadoHttpTtsAudio>();
      void cancel() => stopped.completeError(BackendRequestAborted('朗读请求已取消'));
      requireCurrent();
      cancellation.register(cancel);
      try {
        return await Future.any([stopped.future, Future.sync(synthesize)]);
      } finally {
        cancellation.unregister(cancel);
      }
    }

    LegadoHttpTtsAudio audio;
    try {
      audio = await produce();
    } catch (error) {
      requireCurrent();
      if (shouldRetry != null && !shouldRetry(error)) rethrow;
      // listen-time retries one whole synthesis before surfacing a failure.
      await Future.any([
        Future<void>.delayed(const Duration(milliseconds: 400)),
        cancellation.whenCancelled,
      ]);
      requireCurrent();
      audio = await produce();
    }
    requireCurrent();
    final extension = audio.extension;
    if (extension == null || audio.bytes.isEmpty) {
      throw const LegadoHttpTtsException(
        '收到的音频格式无法识别；请检查服务器音频编码和 Content-Type',
      );
    }
    return _locked(root, () async {
      requireCurrent();
      // Directory.list returns native separators. Lease and invalidation keys
      // must match those paths on Windows as well as on mobile.
      final prefix = '${dir.path}${Platform.pathSeparator}$key';
      var file = File('$prefix.$extension');
      final exists = await file.exists();
      // Another caller may have published this key while synthesis ran.
      // Never replace a file already open in a native decoder.
      if ((_bookEpochs[scope] ?? 0) == epoch &&
          !_retired.contains(file.path) &&
          exists &&
          await reusable(file)) {
        requireCurrent();
        onHit?.call();
        return _lease(root, file, await _readSpeechMarks(file));
      }
      // A pinned entry may already be absent from the directory listing.
      if (!exists && _pins.containsKey(file.path)) _invalid.add(file.path);
      if ((_bookEpochs[scope] ?? 0) != epoch ||
          _invalid.contains(file.path) ||
          _retired.contains(file.path)) {
        file = File(
          '$prefix.retry-${DateTime.now().microsecondsSinceEpoch}-${++_serial}.$extension',
        );
      }
      final temporary = File(
        '${file.path}.${identityHashCode(this)}-${++_serial}.tmp',
      );
      try {
        await temporary.writeAsBytes(audio.bytes, flush: true);
        requireCurrent();
        await temporary.rename(file.path);
        await _writeSpeechMarks(file, audio);
        if ((_bookEpochs[scope] ?? 0) != epoch) _retired.add(file.path);
        final clip = _lease(root, file, audio.speechMarks);
        try {
          await _trim(root);
        } catch (_) {
          // No lease reaches the caller when publication maintenance fails.
          // Release its pin without scheduling the same failed maintenance.
          _unpin(file);
          rethrow;
        }
        return clip;
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    });
  }

  Future<void> trim() async {
    try {
      final root = await _root();
      await _locked(root, () => _trim(root));
    } on FileSystemException {
      // OS cache cleanup or a busy decoder must not interrupt playback.
    }
  }

  Future<void> _trim(Directory dir) async {
    try {
      if (!await dir.exists()) return;
      final coordinated = _sharedOperations.contains(dir.path);
      final external = coordinated ? 0 : await externalBytes?.call() ?? 0;
      final available = (maxBytes - external).clamp(0, maxBytes);
      await _removeOrphanTiming(dir);
      final entries = <({File file, FileStat stat, int size})>[];
      final missing = _invalid
          .union(_retired)
          .where((path) => p.isWithin(dir.path, path))
          .toSet()
          .difference(_pins.keys.toSet());
      var total = 0;
      await for (final file in _files(dir)) {
        missing.remove(file.path);
        if ((_invalid.contains(file.path) || _retired.contains(file.path)) &&
            !_pins.containsKey(file.path)) {
          await _deleteAudio(file);
          _invalid.remove(file.path);
          _retired.remove(file.path);
          continue;
        }
        final stat = await file.stat();
        final size = await _entrySize(file);
        total += size;
        entries.add((file: file, stat: stat, size: size));
      }
      // Eviction may remove a retired file before its last lease ends.
      _invalid.removeAll(missing);
      _retired.removeAll(missing);
      // Android ends this transaction with one fresh LRU pass over both
      // trees. A per-owner remainder would reintroduce the snapshot race.
      if (coordinated) return;
      if (total <= available) return;
      entries.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
      for (final entry in entries) {
        if (total <= available * 3 ~/ 4) break;
        if (_pins.containsKey(entry.file.path)) continue;
        await _deleteAudio(entry.file);
        total -= entry.size;
      }
    } on FileSystemException {
      // Eviction is best effort; leased files are never deleted here.
    }
  }
}
