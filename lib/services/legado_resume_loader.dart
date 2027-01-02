import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import 'legado_book_service.dart';
import 'legado_http_client.dart';
import 'legado_reader_catalogue.dart';
import 'legado_source_store.dart';
import 'legado_webview_client.dart';

typedef LegadoDirectory = (LegadoBookItem, LegadoReaderCatalogue);

/// One reader or resumed download owns one resolver. Stored Chapter objects
/// are display anchors only. Never reconstruct a request from their hashes.
class LegadoResumeLoader {
  LegadoResumeLoader(
    this.source,
    this.book,
    this.service, {
    LegadoReaderCatalogue? initial,
    this.online,
  }) : _login = service.directoryLogin(source),
       _current = initial == null ? null : (book, initial);

  final LegadoBookSource source;
  final LegadoBookItem book;
  final LegadoBookService service;
  final Future<bool> Function()? online;
  final int? _login;
  LegadoDirectory? _current;
  Future<LegadoDirectory>? _pending;
  LegadoBackgroundProbe? _pendingProbe;
  LegadoDirectory? get currentDirectory => _current;
  int resolutions = 0;
  int bodyRequests = 0;

  bool get valid =>
      LegadoSourceStore.instance.matchesReaderSource(book.sourceUrl, source) &&
      source.enabled &&
      source.isTextSource &&
      service.directoryLogin(source) == _login;

  void _check() {
    LegadoReaderCatalogue.requireEnabled(source);
    if (!valid) throw StateError('书源或登录状态已变更，请重新打开书籍');
    LegadoBackgroundProbe.current?.check();
  }

  Future<LegadoDirectory> _resolve({bool force = false}) async {
    _check();
    if (!force && _current != null) return _current!;
    if (_pending == null) _pendingProbe = LegadoBackgroundProbe.current;
    final owner = _pendingProbe;
    final pending = _pending ??= _fetch(force);
    try {
      final resolved = await pending;
      _check();
      return _current = resolved;
    } catch (_) {
      // A page turn may invalidate a speculative check while the foreground
      // chapter is waiting for the same directory. Retry in its own context.
      if (owner == null || LegadoBackgroundProbe.current != null) rethrow;
      _check();
      if (identical(_pending, pending)) _pending = null;
      return _resolve(force: force);
    } finally {
      if (identical(_pending, pending)) {
        _pending = null;
        _pendingProbe = null;
      }
    }
  }

  Future<LegadoDirectory> _fetch(bool force) async {
    resolutions++;
    final result = await LegadoReaderCatalogue.resolve(
      source,
      book,
      service,
      force: force,
    );
    if (result.$1.scopedBookId != book.scopedBookId) {
      throw StateError('书籍地址已变化，请重新打开详情');
    }
    return result;
  }

  Future<T> _session<T>(Future<T> Function() action) async {
    if (online != null && !await online!()) throw StateError('当前无网络，请联网后重试');
    _check();
    return LegadoBookService.withSession(source, () async {
      _check();
      final result = await action();
      _check();
      return result;
    });
  }

  Future<LegadoDirectory> directory() => _session(() => _resolve());

  Future<String> call(Chapter chapter) => _session(() async {
    final old = await _resolve();
    Future<String> read(LegadoDirectory entry) async {
      final target = entry.$2.chapterFor(chapter.itemId);
      if (target == null) throw StateError('目录已变化，请在书籍详情重新选择章节');
      bodyRequests++;
      return entry.$2.load(source, entry.$1, chapter, service, forCache: true);
    }

    try {
      return await read(old);
    } on LegadoHttpStatusError catch (error) {
      // Authentication, purchase and rule failures must not trigger a retry.
      if (error.statusCode != 404 && error.statusCode != 410) rethrow;
      final fresh = await _resolve(force: _current?.$2 == old.$2);
      return read(fresh);
    }
  });

  Future<List<Chapter>?> checkTail(bool Function() current) async {
    if (!valid || !current() || (online != null && !await online!())) {
      return null;
    }
    if (!current() || !valid) return null;
    bool active() => valid && current();
    try {
      await service.runTailCheck(book.scopedBookId, active, () async {
        final probe = LegadoBackgroundProbe(active);
        try {
          return await probe.run(
            const Duration(seconds: 12),
            () => _session(() => _resolve(force: true)),
          );
        } finally {
          // A timed-out transport may still be completing in the background.
          if (identical(_pendingProbe, probe)) {
            _pending = null;
            _pendingProbe = null;
          }
        }
      });
      return active() ? _current?.$2.chapters : null;
    } catch (_) {
      // An unavailable update must not replace a readable chapter.
      return null;
    }
  }
}
