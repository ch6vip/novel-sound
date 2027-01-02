part of 'legado_source_io.dart';

// Design reference: Legado NG 18f1160, BookSourceImportReader and
// BookSourceImportStore. Keep only display fields and file offsets in the UI.
// Each attempt owns a private directory, including while a worker is exiting.
typedef _Record = ({String path, int offset, int length});

class _Collection {
  final rows = <LegadoBookSource>[];
  final skipped = <String, int>{};
  final records = <String, _Record>{};
  List<dynamic> links = const [];
  Uri? root;

  void add(dynamic item, {RandomAccessFile? file, String? json}) {
    void skip(String reason) => skipped[reason] = (skipped[reason] ?? 0) + 1;
    if (item is! Map<String, dynamic> ||
        item['bookSourceName'] is! String ||
        item['bookSourceUrl'] is! String) {
      skip('书源格式无效');
      return;
    }
    try {
      final source = LegadoBookSource.fromJson(item);
      if (file == null) {
        rows.add(source);
        return;
      }
      final bytes = utf8.encode(json!);
      records[source.bookSourceUrl] = (
        path: file.path,
        offset: file.positionSync(),
        length: bytes.length,
      );
      file.writeFromSync(bytes);
      rows.add(
        LegadoBookSource(
          bookSourceUrl: source.bookSourceUrl,
          bookSourceName: source.bookSourceName,
          bookSourceType: source.bookSourceType,
          lastUpdateTime: source.lastUpdateTime,
        ),
      );
    } on FormatException catch (error) {
      skip(error.message);
    }
  }
}

class _Cancelled implements Exception {}

class _InvalidUtf8 implements Exception {}

/// One sheet, one attempt. Call [resolve] before passing selected rows to the
/// store. The returned preview contains summaries, never persist them directly.
class LegadoImportSession {
  LegadoImportSession({Directory? temporaryParent})
    : _parent = temporaryParent ?? Directory.systemTemp;
  final Directory _parent;
  final _records = <String, _Record>{};
  Directory? _dir;
  StreamIterator<List<int>>? _input;
  bool _closed = false;
  int _next = 0;
  Future<void>? _running;

  void _check() {
    if (_closed) throw _Cancelled();
  }

  Future<T> _run<T>(Future<T> Function() action) async {
    _check();
    if (_running != null) throw StateError('书源读取中');
    final done = Completer<void>();
    _running = done.future;
    try {
      final result = await action();
      _check();
      return result;
    } finally {
      _running = null;
      done.complete();
    }
  }

  Future<LegadoSourcePreview> preview(
    String text, {
    Stream<List<int>>? file,
    http.Client? client,
    bool Function()? cancelled,
  }) => _run(() {
    _records.clear();
    return LegadoSourceIo._preview(
      text,
      this,
      file: file,
      client: client,
      cancelled: cancelled,
    );
  });

  /// Transfer only the index to the database worker. The sheet's owner keeps
  /// the temporary files alive until the transaction has finished.
  LegadoRuleReader? get ruleReader {
    _check();
    return _records.isEmpty ? null : LegadoRuleReader._(_dir!.path, _records);
  }

  Future<List<LegadoBookSource>> resolve(Iterable<LegadoBookSource> selected) =>
      _run(() async {
        final rows = selected.toList();
        if (_records.isEmpty) return rows;
        return compute(_readSelected, (
          _dir!.path,
          [for (final row in rows) (row, _records[row.bookSourceUrl])],
        ));
      });

  Future<void> close() async {
    _closed = true;
    final dir = _dir;
    if (dir == null) return;
    _dir = null;
    try {
      final running = _running;
      final input = _input;
      if (running != null) {
        // Wait for both the stream and the worker to release their handles
        // before unlinking on platforms which forbid deleting open files.
        await Future.wait<void>([
          running,
          if (input != null) input.cancel(),
          if (dir.existsSync())
            File('${dir.path}/cancel').create().then<void>((_) {}),
        ]);
      }
    } finally {
      _records.clear();
      if (dir.existsSync()) await dir.delete(recursive: true);
    }
  }

  // Spool with backpressure so a non-seekable HTTP/file stream can be retried
  // as GBK without keeping a second in-memory copy. Never trust Content-Length.
  Future<_Collection> _stage(
    Stream<List<int>> stream,
    void Function(int) charge, {
    bool localFile = false,
  }) async {
    _check();
    final dir = _dir ??= _parent.createTempSync('legado-import-');
    final input = File('${dir.path}/input');
    final sink = await input.open(mode: FileMode.write);
    try {
      _check();
      final chunks = _input = StreamIterator(stream);
      try {
        while (await chunks.moveNext()) {
          _check();
          final bytes = chunks.current;
          charge(bytes.length);
          await sink.writeFrom(bytes);
        }
      } finally {
        _input = null;
        await chunks.cancel();
      }
    } finally {
      await sink.close();
    }
    _check();
    final id = _next++;
    try {
      final result = await compute(_indexFile, (dir.path, id, localFile));
      _check();
      _records.addAll(result.records);
      return result;
    } catch (_) {
      final partial = File('${dir.path}/$id.rules');
      if (partial.existsSync()) await partial.delete();
      rethrow;
    } finally {
      if (input.existsSync()) await input.delete();
    }
  }
}

List<LegadoBookSource> _readSelected(
  (String, List<(LegadoBookSource, _Record?)>) args,
) {
  final cancel = File('${args.$1}/cancel');
  RandomAccessFile? file;
  final rows = <LegadoBookSource>[];
  try {
    for (final (summary, record) in args.$2) {
      if (cancel.existsSync()) throw _Cancelled();
      if (record == null) throw const FormatException('预览记录不存在');
      if (file == null || file.path != record.path) {
        file?.closeSync();
        file = null;
        file = File(record.path).openSync();
      }
      file.setPositionSync(record.offset);
      final bytes = file.readSync(record.length);
      if (bytes.length != record.length) throw const FormatException('预览记录不完整');
      final row = LegadoBookSource.fromJson(jsonDecode(utf8.decode(bytes)));
      if (row.bookSourceUrl != summary.bookSourceUrl) {
        throw const FormatException('预览记录已变化');
      }
      rows.add(row);
    }
    return rows;
  } finally {
    file?.closeSync();
  }
}

Future<_Collection> _indexFile((String, int, bool) args) async {
  final (dir, id, localFile) = args;
  final input = File('$dir/input');
  final cancel = File('$dir/cancel');
  final output = File('$dir/$id.rules');

  Future<_Collection> parse(Encoding encoding) async {
    final result = _Collection();
    final file = output.openSync(mode: FileMode.write);
    try {
      final chunks = input.openRead().transform(encoding.decoder).handleError((
        Object e,
      ) {
        if (encoding == utf8 && e is FormatException) throw _InvalidUtf8();
        throw e;
      });
      await for (final (array, raw) in _splitCollection(chunks, cancel)) {
        final value = localFile && !array ? LegadoSourceIo.unwrap(raw) : raw;
        if (localFile && !array) {
          result.root = LegadoSourceIo._remoteUri(value);
          if (result.root != null) continue;
        }
        final item = jsonDecode(value);
        if (!array && item is Map && item['sourceUrls'] is List) {
          result.links = item['sourceUrls'] as List;
        } else if (!array && item is List) {
          // A single URL-encoded legado:// wrapper can embed a JSON array.
          for (final row in item) {
            result.add(row, file: file, json: jsonEncode(row));
          }
        } else {
          result.add(item, file: file, json: value);
        }
      }
      return result;
    } finally {
      file.closeSync();
    }
  }

  try {
    return await parse(utf8);
  } on _InvalidUtf8 {
    return parse(gbk);
  }
}

// Frame top-level array elements only. jsonDecode validates each complete
// element. Escape state, nesting and partial strings survive chunk boundaries.
Stream<(bool, String)> _splitCollection(
  Stream<String> chunks,
  File? cancel,
) async* {
  final buffer = StringBuffer();
  bool? array;
  var quoted = false, escaped = false, ended = false, hadItem = false;
  var depth = 0;
  const invalid = FormatException('书源 JSON 数组格式错误');
  await for (final chunk in chunks) {
    if (cancel?.existsSync() == true) throw _Cancelled();
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      final c = chunk.codeUnitAt(i);
      if (array == null || ended) {
        if (c == 32 ||
            c == 9 ||
            c == 10 ||
            c == 13 ||
            (!ended && c == 0xfeff)) {
          start = i + 1;
          continue;
        }
        if (ended) throw invalid;
        array = c == 91;
        if (array) {
          start = i + 1;
          continue;
        }
      }
      if (!array) break;
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (c == 92) {
          escaped = true;
        } else if (c == 34) {
          quoted = false;
        }
      } else if (c == 34) {
        quoted = true;
      } else if (c == 91 || c == 123) {
        depth++;
      } else if (depth == 0 && (c == 44 || c == 93)) {
        buffer.write(chunk.substring(start, i));
        final record = buffer.toString().trim();
        buffer.clear();
        ended = c == 93;
        if (record.isNotEmpty) {
          yield (true, record);
          hadItem = true;
        } else if (hadItem || !ended) {
          throw invalid;
        }
        start = i + 1;
      } else if (c == 93 || c == 125) {
        if (--depth < 0) throw invalid;
      }
    }
    if (start < chunk.length) buffer.write(chunk.substring(start));
  }
  if (array == null) throw const FormatException('内容为空');
  if (!array) {
    yield (false, buffer.toString().trim());
  } else if (!ended) {
    throw invalid;
  }
}

/// Rehydrate only one bounded batch at a time, in selection order.
class LegadoRuleReader {
  LegadoRuleReader._(this._directory, this._index);
  final String _directory;
  final Map<String, _Record> _index;

  Iterable<LegadoBookSource> read(Iterable<LegadoBookSource> summaries) sync* {
    final batch = <(LegadoBookSource, _Record?)>[];
    var bytes = 0;
    for (final summary in summaries) {
      final record = _index[summary.bookSourceUrl];
      if (record == null) throw const FormatException('缺少书源预览记录');
      if (batch.isNotEmpty &&
          (batch.length >= 32 || bytes + record.length > 1024 * 1024)) {
        yield* _readSelected((_directory, batch));
        batch.clear();
        bytes = 0;
      }
      batch.add((summary, record));
      bytes += record.length;
    }
    if (batch.isNotEmpty) yield* _readSelected((_directory, batch));
  }
}
