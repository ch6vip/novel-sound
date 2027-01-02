import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_source_store.dart';

const key = 'fq_legado_book_sources_v1';
const source = LegadoBookSource(
  bookSourceName: '中文😀',
  bookSourceUrl: 'https://books.test#fragment',
  bookSourceGroup: 'fiction',
  searchUrl: '/query?q={{key}}',
  exploreUrl: 'https://books.test/list',
  ruleSearch: LegadoSearchRule(bookList: 'a', name: 'text', bookUrl: 'href'),
  jsLib: 'const test = true;',
  header: '{"x":"1"}',
  loginUrl: '/login',
  extraFields: {
    'nested': [true, 42],
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String path;
  late SharedPreferences prefs;
  late LegadoSourceStore store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    dir = await Directory.systemTemp.createTemp('legado-db-test-');
    path = '${dir.path}/store.db';
    store = LegadoSourceStore.forDatabase(path);
  });
  tearDown(() async {
    store.resetForTest();
    await dir.delete(recursive: true);
  });
  Future<void> reopen() async {
    store.resetForTest();
    await store.init();
  }

  test(
    'legacy migration is atomic, preserves identity, and never replays stale preferences',
    () async {
      final sibling = source.copyWith(
        variantName: 'v1',
        importedName: 'origin',
        bookSourceName: 'local',
      );
      final legacy = jsonEncode([
        source.toJson(),
        {
          ...sibling.toJson(),
          '_fqVariantName': 'v1',
          '_fqImportedName': 'origin',
        },
      ]);
      await prefs.setString(key, legacy);
      await prefs.setString('fq_legado_active_source_url_v1', sibling.sourceId);
      await store.init();
      expect(prefs.containsKey(key), false);
      expect(store.activeSource!.sourceId, sibling.sourceId);
      expect(store.sources.last.importedName, 'origin');
      expect(store.sources.first.toJson(), source.toJson());
      expect(store.sources.last.toJson(), sibling.toJson());
      final backup = store.exportBackup();
      await store.removeAll(store.sources.map((s) => s.sourceId));
      await prefs.setString(key, legacy);
      await reopen();
      expect(store.sources, isEmpty);
      await store.restoreBackup(backup, replace: true);
      await reopen();
      expect(store.exportBackup(), backup);
    },
  );

  test(
    'malformed or duplicate legacy rows roll back schema and can be retried',
    () async {
      for (final invalid in [
        'null',
        '[${jsonEncode(source.toJson())},',
        jsonEncode([source.toJson(), source.toJson()]),
      ]) {
        await prefs.setString(key, invalid);
        await expectLater(store.init(), throwsFormatException);
        expect(prefs.getString(key), invalid);
        expect(store.exportBackup, throwsStateError);
        final db = sqlite3.open(path);
        expect(db.userVersion, 0);
        db.close();
      }
      await prefs.setString(key, jsonEncode(source.toJson()));
      await store.init();
      expect(store.sources.single.jsLib, source.jsLib);
    },
  );

  test(
    'check results and enable changes reuse rule bodies, stale snapshots retain old rules',
    () async {
      await store.upsertAll([source]);
      final old = store.sources.single;
      await store.recordCheckResults({
        old: LegadoSourceCheckResult(
          sourceUrl: old.sourceId,
          ok: true,
          elapsedMs: 35,
        ),
      });
      await store.setEnabled(old.sourceId, false);
      await store.setExploreEnabled(old.sourceId, false);
      expect(store.sources.single.supportsExplore, false);
      final db = sqlite3.open(path);
      expect(db.select('select count(*) from rules').single.values.first, 1);
      db.close();
      await store.upsertAll([source.copyWith(jsLib: 'new')]);
      expect(old.jsLib, source.jsLib);
      expect(store.sources.single.jsLib, 'new');
      await reopen();
      expect(store.sources.single.jsLib, 'new');
      expect(store.sources.single.enabled, false);
      expect(store.searchableSources, isEmpty);
      await store.setEnabled(old.sourceId, true);
      expect(store.searchableSources.single.header, source.header);
    },
  );

  test(
    'multi-batch import rolls back on a later insert and retries in order',
    () async {
      await store.init();
      final session = LegadoImportSession();
      addTearDown(session.close);
      final input = List.generate(
        70,
        (i) => source
            .copyWith(
              bookSourceUrl: 'https://$i.test',
              jsLib: '$i${'x' * 40000}',
            )
            .toJson(),
      );
      final preview = await session.preview(
        '',
        file: Stream.value(utf8.encode(jsonEncode(input))),
      );
      final selected = store.prepareImport(preview.sources);
      final db = sqlite3.open(path);
      addTearDown(db.close);
      db.execute(
        "CREATE TRIGGER fail_insert BEFORE INSERT ON catalog WHEN NEW.position=58 BEGIN SELECT RAISE(ABORT,'test'); END",
      );
      Future<void> save() async {
        await store.importSelected(
          selected,
          const LegadoImportOptions(group: 'imported'),
          reader: session.ruleReader,
        );
      }

      await expectLater(save(), throwsA(isA<SqliteException>()));
      expect(store.sources, isEmpty);
      expect(db.select('select count(*) from rules').single.values.first, 0);
      expect(db.select('select count(*) from catalog').single.values.first, 0);
      db.execute('DROP TRIGGER fail_insert');
      await save();
      expect(prefs.containsKey(key), false);
      await session.close();
      await reopen();
      expect(store.searchableSources, hasLength(70));
      expect(store.sources.last.bookSourceGroup, 'imported');
      expect(store.sources.last.jsLib, input.last['jsLib']);
      expect(
        store.sources.map((s) => s.sourceId),
        preview.sources.map((s) => s.sourceId),
      );
    },
  );

  test(
    'stale database revision cannot overwrite another committed write',
    () async {
      await store.init();
      final other = LegadoSourceStore.forDatabase(path);
      addTearDown(other.resetForTest);
      await other.init();
      await store.upsertAll([source]);
      await expectLater(
        other.upsertAll([source.copyWith(bookSourceName: 'late')]),
        throwsStateError,
      );
      await reopen();
      expect(store.sources.single.bookSourceName, source.bookSourceName);
    },
  );

  test(
    'catalog browsing reads no payloads and validates staged identity before commit',
    () async {
      await store.upsertAll([source]);
      final db = sqlite3.open(path);
      addTearDown(db.close);
      final original =
          db.select('SELECT body FROM rules').single['body'] as String;
      db.execute("UPDATE rules SET body='broken'");
      await reopen();
      expect(
        store.searchableSources.single.bookSourceName,
        source.bookSourceName,
      );
      expect(store.sources.single.supportsExplore, isTrue);
      expect(() => store.sources.single.jsLib, throwsFormatException);
      db.execute('UPDATE rules SET body=?', [original]);
      expect(store.sources.single.jsLib, source.jsLib);

      final session = LegadoImportSession();
      addTearDown(session.close);
      final preview = await session.preview(
        '',
        file: Stream.value(utf8.encode(jsonEncode(source.toJson()))),
      );
      final selected = store.prepareImport(preview.sources);
      await store.setEnabled(source.sourceId, false);
      await expectLater(
        store.importSelected(
          selected,
          const LegadoImportOptions(),
          reader: session.ruleReader,
        ),
        throwsStateError,
      );
      expect(store.sources.single.enabled, isFalse);
    },
  );

  test(
    'a later batch read failure leaves the original catalog, even on restart',
    () async {
      await store.upsertAll([source]);
      final session = LegadoImportSession(temporaryParent: dir);
      addTearDown(session.close);
      final input = List.generate(
        40,
        (i) => source.copyWith(bookSourceUrl: 'https://$i.test').toJson(),
      );
      final preview = await session.preview(
        '',
        file: Stream.value(utf8.encode(jsonEncode(input))),
      );
      final file = dir
          .listSync(recursive: true)
          .whereType<File>()
          .singleWhere((f) => f.path.endsWith('.rules'));
      final handle = file.openSync(mode: FileMode.append);
      handle.truncateSync(handle.lengthSync() - 1);
      handle.closeSync();
      await expectLater(
        store.importSelected(
          store.prepareImport(preview.sources),
          const LegadoImportOptions(),
          reader: session.ruleReader,
        ),
        throwsFormatException,
      );
      expect(store.sources.single.sourceId, source.sourceId);
      await reopen();
      expect(store.sources.single.toJson(), source.toJson());
    },
  );

  test(
    'opening another store preserves uncached snapshots until cold open',
    () async {
      await store.upsertAll([source]);
      final old = store.sources.single;
      await store.upsertAll([source.copyWith(jsLib: 'new')]);
      final other = LegadoSourceStore.forDatabase(path);
      addTearDown(other.resetForTest);
      await other.init();
      expect(other.sources.single.jsLib, 'new');
      expect(old.jsLib, source.jsLib);
      other.resetForTest();
      await reopen();
      final db = sqlite3.open(path);
      addTearDown(db.close);
      expect(db.select('SELECT id FROM rules'), hasLength(1));
      expect(store.sources.single.jsLib, 'new');
    },
  );

  test(
    'opening an existing catalog does not erase unrelated legacy data',
    () async {
      await store.upsertAll([source]);
      final restored = jsonEncode([
        source.copyWith(jsLib: 'restored').toJson(),
      ]);
      await prefs.setString(key, restored);
      await reopen();
      expect(store.sources.single.jsLib, source.jsLib);
      expect(prefs.getString(key), restored);
    },
  );

  test('parallel cold opens share one schema and one migrated rule', () async {
    await prefs.setString(key, jsonEncode([source.toJson()]));
    final stores = [
      store,
      for (var i = 0; i < 7; i++) LegadoSourceStore.forDatabase(path),
    ];
    for (final instance in stores.skip(1)) {
      addTearDown(instance.resetForTest);
    }
    await Future.wait(stores.map((instance) => instance.init()));
    for (final instance in stores) {
      expect(instance.sources.single.jsLib, source.jsLib);
    }
    final db = sqlite3.open(path);
    addTearDown(db.close);
    expect(db.select('SELECT id FROM rules'), hasLength(1));
    expect(db.select('SELECT revision FROM state').single['revision'], 0);
  });

  test(
    'concurrent migration runs once and competing writers cannot mix results',
    () async {
      await prefs.setString(key, jsonEncode([source.toJson()]));
      final other = LegadoSourceStore.forDatabase(path);
      addTearDown(other.resetForTest);
      await Future.wait([store.init(), other.init()]);
      expect(prefs.containsKey(key), isFalse);
      final old = other.sources.single;
      Future<bool> write(LegadoSourceStore writer, String body) async {
        try {
          await writer.upsertAll([source.copyWith(jsLib: body)]);
          return true;
        } on StateError catch (e) {
          expect(e.message, contains('已变化'));
          return false;
        }
      }

      final results = await Future.wait([write(store, 'A'), write(other, 'B')]);
      expect(results.where((won) => won), hasLength(1));
      await reopen();
      expect(old.jsLib, source.jsLib);
      expect(store.sources.single.jsLib, results.first ? 'A' : 'B');
      final db = sqlite3.open(path);
      addTearDown(db.close);
      expect(db.select('SELECT id FROM rules'), hasLength(2));
      expect(db.select('SELECT revision FROM state').single['revision'], 1);
    },
  );

  const fixture = String.fromEnvironment('LEGADO_1372');
  if (fixture.isNotEmpty) {
    test(
      'real staged import, legacy migration, checks and portable backup round trip',
      () async {
        final session = LegadoImportSession();
        addTearDown(session.close);
        final preview = await session.preview(
          '',
          file: File(fixture).openRead(),
        );
        final result = await store.importSelected(
          store.prepareImport(preview.sources),
          const LegadoImportOptions(),
          reader: session.ruleReader,
        );
        expect(result.added, 787);
        await session.close();
        await reopen();
        expect(store.searchableSources, hasLength(684));
        final original = LegadoBookSource.parseJsonText(
          await File(fixture).readAsString(),
        );
        expect(
          store.sources.map((s) => s.toJson()).toList(),
          original.map((s) => s.toJson()).toList(),
        );
        final migrated = LegadoSourceStore.forDatabase('${dir.path}/legacy.db');
        addTearDown(migrated.resetForTest);
        await prefs.setString(key, jsonEncode(store.exportBackup()));
        await migrated.init();
        expect(migrated.exportBackup(), store.exportBackup());
        await store.recordCheckResults({
          for (final s in store.searchableSources)
            s: LegadoSourceCheckResult(
              sourceUrl: s.sourceId,
              ok: true,
              elapsedMs: 123,
            ),
        });
        await reopen();
        expect(
          store.searchableSources.every((s) => s.respondTime == 123),
          true,
        );
        expect(store.sources, hasLength(787));
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
