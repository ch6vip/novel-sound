part of 'legado_source_store.dart';

// One transaction per store write, even when the preview reader crosses many
// batches. No database handle or open file is sent between isolates.
typedef _Staged = ({
  LegadoRuleReader reader,
  List<LegadoImportRow> rows,
  LegadoImportOptions options,
});

typedef _Change = ({
  String path,
  int revision,
  Map<String, int> positions,
  Set<String> removed,
  List<LegadoBookSource> updates,
  _Staged? staged,
});

class _Catalog {
  _Catalog(this.path, this.revision, this.lease);
  final Database lease;
  final String path;
  int revision;

  Future<List<LegadoBookSource>> commit(
    List<LegadoBookSource> old,
    List<LegadoBookSource> next,
    _Staged? staged,
  ) async {
    final before = {for (final (i, s) in old.indexed) s.sourceId: i};
    final positions = <String, int>{};
    final updates = <LegadoBookSource>[];
    for (final (i, source) in next.indexed) {
      final key = source.sourceId;
      final index = before.remove(key);
      final changed = index == null || !identical(old[index], source);
      if (changed || i != index) positions[key] = i;
      if (changed && staged == null) updates.add(source);
    }
    final replacements = await compute(_applyChanges, (
      path: path,
      revision: revision,
      positions: positions,
      removed: before.keys.toSet(),
      updates: updates,
      staged: staged,
    ));
    revision++;
    return [for (final source in next) replacements[source.sourceId] ?? source];
  }

  void close() {
    lease.close();
    _readers.remove(path)?.db.close();
  }
}

Future<T> _transaction<T>(
  String path,
  Future<T> Function(Database) work,
) async {
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout = 5000');
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('BEGIN IMMEDIATE');
    try {
      // cache_size can read sqlite_schema. Acquire the writer lock first so
      // this cannot race a competing connection's initial schema creation.
      db.execute('PRAGMA cache_size = -512');
      final result = await work(db);
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  } finally {
    db.close();
  }
}

int _revision(Database db) =>
    db.select('SELECT revision FROM state').single['revision'] as int;

// A separate SQLite file supplies process- and isolate-safe reader locks
// without keeping a transaction open on the actual catalog. Never wait for
// live stores to close. A missed collection can wait until the next launch.
Future<void> _collectDetached(String path) async {
  final lock = sqlite3.open('$path.readers');
  try {
    try {
      lock.execute('BEGIN EXCLUSIVE');
    } on SqliteException catch (e) {
      if (e.resultCode == SqlError.SQLITE_BUSY) return;
      rethrow;
    }
    await _transaction(path, (db) async {
      if (db.userVersion == 1) {
        db.execute(
          'DELETE FROM rules WHERE id NOT IN (SELECT rule FROM catalog)',
        );
      }
    });
  } finally {
    lock.close();
  }
}

// Take the shared lock BEFORE loading any snapshot. Another opener may have
// started collection between our own collection and this call.
Future<Database> _acquireLease(String path) async {
  final lock = sqlite3.open('$path.readers');
  try {
    lock.execute('BEGIN');
    final elapsed = Stopwatch()..start();
    while (true) {
      try {
        lock.select('SELECT count(*) FROM sqlite_schema');
        return lock;
      } on SqliteException catch (e) {
        if (e.resultCode != SqlError.SQLITE_BUSY ||
            elapsed.elapsedMilliseconds >= 5000) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  } catch (_) {
    lock.close();
    rethrow;
  }
}

Future<({int revision, List<_StoredSource> rows, bool migrated})> _openCatalog(
  (String, String?) input,
) async {
  final (path, legacy) = input;
  return _transaction(path, (db) async {
    final version = db.select('PRAGMA user_version').single.values.first;
    if (version == 0) {
      db.execute('CREATE TABLE state(revision INTEGER NOT NULL)');
      db.execute('INSERT INTO state VALUES (0)');
      db.execute(
        'CREATE TABLE rules(id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT NOT NULL)',
      );
      db.execute(
        'CREATE TABLE catalog(source TEXT PRIMARY KEY, position INTEGER NOT NULL, summary TEXT NOT NULL, rule INTEGER NOT NULL REFERENCES rules(id))',
      );
      if (legacy != null) {
        final seen = <String>{};
        await for (final item in LegadoSourceIo.legacyRecords(legacy)) {
          final source = LegadoSourceStore._parseRows([item]).single;
          if (!seen.add(source.sourceId)) {
            throw const FormatException('本地书源标识重复');
          }
          _put(db, path, source, seen.length - 1);
        }
      }
      db.execute('PRAGMA user_version = 1');
    } else if (version != 1) {
      throw StateError('无法读取此版本的书源数据库');
    }
    if (db.select('PRAGMA foreign_key_check').isNotEmpty) {
      throw const FormatException('书源数据库缺失规则');
    }
    final rows = <_StoredSource>[];
    for (final row in db.select(
      'SELECT source,summary,rule FROM catalog ORDER BY position',
    )) {
      final map = jsonDecode(row['summary'] as String) as Map<String, dynamic>;
      final source = _StoredSource(
        path,
        row['rule'] as int,
        LegadoSourceStore._parseRows([map]).single,
        map['_search'] as bool,
        map['_explore'] as bool,
      );
      if (source.sourceId != row['source']) {
        throw const FormatException('本地书源标识不匹配');
      }
      rows.add(source);
    }
    return (
      revision: _revision(db),
      rows: rows,
      migrated: version == 0 && legacy != null,
    );
  });
}

Future<Map<String, _StoredSource>> _applyChanges(_Change change) =>
    _transaction(change.path, (db) async {
      if (_revision(db) != change.revision) throw StateError('本地书源已变化，请重新加载');
      for (final id in change.removed) {
        db.execute('DELETE FROM catalog WHERE source=?', [id]);
      }
      final replacements = <String, _StoredSource>{};
      void save(LegadoBookSource source) {
        final key = source.sourceId;
        final position = change.positions.remove(key);
        if (position == null) throw const FormatException('预览记录已变化');
        replacements[key] = _put(db, change.path, source, position);
      }

      final staged = change.staged;
      if (staged != null) {
        final selected = staged.rows;
        var i = 0;
        for (final source in staged.reader.read(
          selected.map((s) => s.incoming),
        )) {
          final row = selected[i++];
          if (source.bookSourceName != row.incoming.bookSourceName ||
              source.lastUpdateTime != row.incoming.lastUpdateTime) {
            throw const FormatException('预览记录已变化');
          }
          save(LegadoImportRow(source, row.local).resolve(staged.options));
        }
        if (i != selected.length) throw const FormatException('预览记录不完整');
      }
      for (final source in change.updates) {
        save(source);
      }
      for (final entry in change.positions.entries) {
        db.execute('UPDATE catalog SET position=? WHERE source=?', [
          entry.value,
          entry.key,
        ]);
      }
      db.execute('UPDATE state SET revision=revision+1');
      return replacements;
    });

_StoredSource _put(
  Database db,
  String path,
  LegadoBookSource source,
  int position,
) {
  final _StoredSource stored;
  if (source is _StoredSource && source.path == path) {
    stored = source;
  } else {
    db.execute('INSERT INTO rules(body) VALUES (?)', [
      jsonEncode(source.toJson()),
    ]);
    stored = _StoredSource(
      path,
      db.lastInsertRowId,
      source,
      source.supportsSearch,
      source.isTextSource &&
          source.exploreUrl.trim().isNotEmpty &&
          ((source.ruleExplore?.bookList.trim().isNotEmpty ?? false) ||
              (source.ruleSearch?.bookList.trim().isNotEmpty ?? false)),
    );
  }
  final summary = jsonEncode({
    ...LegadoSourceStore._localRecord(stored.metadata),
    '_search': stored.supportsSearch,
    '_explore': stored.explorable,
  });
  db.execute(
    'INSERT OR REPLACE INTO catalog(source,position,summary,rule) VALUES (?,?,?,?)',
    [stored.sourceId, position, summary, stored.rule],
  );
  return stored;
}

// Per-isolate reader, bounded by both count and serialized size. Old objects
// are keyed by immutable row ID, never by URL (an import may reuse a URL).
final _readers = <String, _RuleCache>{};

class _RuleCache {
  _RuleCache(String path) : db = sqlite3.open(path, mode: OpenMode.readOnly) {
    try {
      db.execute('PRAGMA busy_timeout=5000');
      db.execute('PRAGMA cache_size=-512');
    } catch (_) {
      db.close();
      rethrow;
    }
  }
  final Database db;
  final _entries = <int, (int, LegadoBookSource)>{};
  int _size = 0;
  LegadoBookSource get(int id) {
    final hit = _entries.remove(id);
    if (hit != null) {
      _entries[id] = hit;
      return hit.$2;
    }
    final json =
        db.select('SELECT body FROM rules WHERE id=?', [id]).single['body']
            as String;
    final value = LegadoBookSource.fromJson(jsonDecode(json));
    while (_entries.isNotEmpty &&
        (_entries.length >= 16 || _size + json.length > 512 * 1024)) {
      _size -= _entries.remove(_entries.keys.first)!.$1;
    }
    _entries[id] = (json.length, value);
    _size += json.length;
    return value;
  }
}

class _StoredSource extends LegadoBookSource {
  _StoredSource(
    this.path,
    this.rule,
    LegadoBookSource s,
    this.supportsSearch,
    this.explorable,
  ) : super(
        bookSourceUrl: s.bookSourceUrl,
        bookSourceName: s.bookSourceName,
        importedName: s.importedName,
        variantName: s.variantName,
        bookSourceGroup: s.bookSourceGroup,
        bookSourceType: s.bookSourceType,
        bookSourceComment: s.bookSourceComment,
        customOrder: s.customOrder,
        enabled: s.enabled,
        enabledExplore: s.enabledExplore,
        enabledCookieJar: s.enabledCookieJar,
        lastUpdateTime: s.lastUpdateTime,
        respondTime: s.respondTime,
        weight: s.weight,
      );

  final String path;
  final int rule;
  @override
  final bool supportsSearch;
  final bool explorable;
  @override
  bool get supportsExplore => enabledExplore && explorable;

  LegadoBookSource get metadata => LegadoBookSource(
    bookSourceUrl: bookSourceUrl,
    bookSourceName: bookSourceName,
    importedName: importedName,
    variantName: variantName,
    bookSourceGroup: bookSourceGroup,
    bookSourceType: bookSourceType,
    bookSourceComment: bookSourceComment,
    customOrder: customOrder,
    enabled: enabled,
    enabledExplore: enabledExplore,
    enabledCookieJar: enabledCookieJar,
    lastUpdateTime: lastUpdateTime,
    respondTime: respondTime,
    weight: weight,
  );

  LegadoBookSource get _full => (_readers[path] ??= _RuleCache(path)).get(rule);
  @override
  String get bookUrlPattern => _full.bookUrlPattern;
  @override
  String get header => _full.header;
  @override
  String get loginUrl => _full.loginUrl;
  @override
  String get loginUi => _full.loginUi;
  @override
  String get loginCheckJs => _full.loginCheckJs;
  @override
  String get concurrentRate => _full.concurrentRate;
  @override
  String get jsLib => _full.jsLib;
  @override
  String get variableComment => _full.variableComment;
  @override
  String get exploreUrl => _full.exploreUrl;
  @override
  String get searchUrl => _full.searchUrl;
  @override
  LegadoExploreRule? get ruleExplore => _full.ruleExplore;
  @override
  LegadoSearchRule? get ruleSearch => _full.ruleSearch;
  @override
  LegadoBookInfoRule? get ruleBookInfo => _full.ruleBookInfo;
  @override
  LegadoTocRule? get ruleToc => _full.ruleToc;
  @override
  LegadoContentRule? get ruleContent => _full.ruleContent;
  @override
  LegadoCommentRule? get ruleComment => _full.ruleComment;
  @override
  Map<String, dynamic> get extraFields => _full.extraFields;
}

LegadoBookSource _editMetadata(
  LegadoBookSource s,
  LegadoBookSource Function(LegadoBookSource) edit,
) => s is _StoredSource
    ? _StoredSource(
        s.path,
        s.rule,
        edit(s.metadata),
        s.supportsSearch,
        s.explorable,
      )
    : edit(s);
