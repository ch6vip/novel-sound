import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/backup_extras.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/services/backup_snapshot_store.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/text_replacement_store.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorage = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final library = LibraryStore.instance;
  final groups = ShelfGroupStore.instance;
  final directories = <Directory>[];
  late Directory directory;

  Future<void> openStores(Directory target) async {
    Hive.init(target.path);
    await library.init();
    await ShelfStore.instance.init();
    await groups.init();
    await TextReplacementStore.instance.reload();
  }

  Future<void> closeStores() async {
    await groups.whenIdle();
    await Hive.close();
  }

  Future<void> reopenStores() async {
    await closeStores();
    await openStores(directory);
  }

  ReadingStats statistics() => ReadingStats.from(
    history: library.historySnapshot(),
    readTime: library.readTimeSnapshot(),
    readTimeKinds: library.readTimeKindSnapshot(),
    estimateMissingReadTime: library.estimateMissingReadTime,
  );

  BackupSnapshotStore snapshots() => BackupSnapshotStore(
    supportDirectoryProvider: () async => directory,
    bookmarksReader: () async => [],
    underlinesReader: () async =>
        (paragraphs: <ReaderUnderline>[], selections: <ReaderRangeUnderline>[]),
  );

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorage,
      (_) => throw PlatformException(code: 'unavailable'),
    );
    SecureKeyProvider.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('stats-backup-clear-');
    directories.add(directory);
    await openStores(directory);
  });

  tearDown(() async {
    await closeStores();
    for (final entry in directories) {
      await entry.delete(recursive: true);
    }
    directories.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorage,
      null,
    );
    SecureKeyProvider.instance.resetForTest();
  });

  test('empty statistics retain a reset through portable backup encoding', () {
    final stats = ReadingStatsBackup.capture(
      days: const {},
      estimateMissingReadTime: false,
    );
    expect(stats.isEmpty, isFalse);
    expect(stats.dayCount, 0);
    final backup = LibraryBackup.capture(
      shelf: const [],
      history: const [],
      watched: const {},
      readingStats: stats,
    );
    final decoded = LibraryBackup.decode(backup.encode());
    expect(decoded.readingStats?.days, isEmpty);
    expect(decoded.readingStats?.estimateMissingReadTime, isFalse);
    expect(
      ReadingStatsBackup.capture(
        days: const {},
        estimateMissingReadTime: true,
      ).isEmpty,
      isTrue,
    );
    expect(
      () => ReadingStatsBackup.fromJson({
        'days': <String, Object>{},
        'estimateMissingReadTime': 'false',
      }),
      throwsFormatException,
    );
  });

  test('statistics reset takes precedence in either portable merge order', () {
    const reset = ReadingStatsBackup(estimateMissingReadTime: false);
    final older = ReadingStatsBackup.capture(
      days: const {
        'book-1': {'2026-1-2': 120},
      },
      kinds: const {'book-1': 'book'},
    );
    final merged = ReadingStatsBackup.merge(older, reset);
    expect(merged.estimateMissingReadTime, isFalse);
    expect(ReadingStatsBackup.merge(reset, older).toJson(), merged.toJson());
    expect(ReadingStatsBackup.merge(merged, merged).toJson(), merged.toJson());
    expect(ReadingStatsBackup.merge(null, reset).isEmpty, isFalse);
    expect(
      ReadingStatsBackup.fromJson({
        'days': <String, Object>{},
      }).estimateMissingReadTime,
      isNull,
    );
  });

  test(
    'cleared statistics stay cleared after restore to a fresh store',
    () async {
      await library.addHistory({
        'id': 'book-1',
        'kind': 'book',
        'title': '旧阅读记录',
        'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
      });
      await library.accumulateReadTime(
        'book-1',
        'book',
        120,
        at: DateTime(2026, 1, 2),
      );
      await library.clearReadingStatistics();
      final service = LibraryBackupService();
      final backup = LibraryBackup.decode(
        (await service.capture(includeAi: false, includeStats: true)).encode(),
      );
      expect(backup.readingStats?.estimateMissingReadTime, isFalse);
      expect(backup.readingStats?.days, isEmpty);
      expect((await service.capture(includeAi: false)).readingStats, isNull);

      await closeStores();
      SharedPreferences.setMockInitialValues({});
      directory = await Directory.systemTemp.createTemp('stats-backup-import-');
      directories.add(directory);
      await openStores(directory);
      expect(library.estimateMissingReadTime, isTrue);
      await service.restore(backup, captureSnapshot: false);
      await reopenStores();
      expect(library.historySnapshot(), hasLength(1));
      expect(library.estimateMissingReadTime, isFalse);
      expect(statistics().totalMinutes, 0);

      await library.accumulateReadTime(
        'book-1',
        'book',
        90,
        at: DateTime(2026, 1, 3),
      );
      await reopenStores();
      expect(statistics().totalMinutes, 1.5);
      expect(library.readTimeSnapshot()['book-1']?['2026-1-2'], isNull);
    },
  );

  test('an older portable backup preserves the local reset choice', () async {
    await library.clearReadingStatistics();
    final oldBackup = LibraryBackup.capture(
      shelf: const [],
      history: [
        {
          'id': 'old-book',
          'kind': 'book',
          'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
        },
      ],
      watched: const {},
      readingStats: ReadingStatsBackup.capture(
        days: const {
          'measured-book': {'2026-1-2': 60},
        },
      ),
    );
    await LibraryBackupService().restore(oldBackup, captureSnapshot: false);
    await reopenStores();
    expect(library.estimateMissingReadTime, isFalse);
    expect(statistics().totalMinutes, 1);
  });

  test('local rollback restores the exact statistics reset state', () async {
    await library.addHistory({
      'id': 'book-1',
      'kind': 'book',
      'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
    });
    await library.accumulateReadTime(
      'book-1',
      'book',
      60,
      at: DateTime(2026, 1, 2),
    );
    final store = snapshots();
    final beforeClear = await store.capture(reason: '清空统计之前');
    await library.clearReadingStatistics();
    final afterClear = await store.capture(reason: '清空统计之后');
    await library.accumulateReadTime(
      'book-1',
      'book',
      30,
      at: DateTime(2026, 1, 3),
    );

    await store.rollback(beforeClear.id, restoreLegado: false);
    await reopenStores();
    expect(library.estimateMissingReadTime, isTrue);
    expect(statistics().totalMinutes, 1);
    await store.rollback(afterClear.id, restoreLegado: false);
    await reopenStores();
    expect(library.estimateMissingReadTime, isFalse);
    expect(library.historySnapshot(), hasLength(1));
    expect(library.readTimeSnapshot(), isEmpty);
    expect(statistics().totalMinutes, 0);
  });

  test('older local snapshots preserve the local reset choice', () async {
    await library.addHistory({
      'id': 'book-1',
      'kind': 'book',
      'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
    });
    final store = snapshots();
    final checkpoint = await store.capture(reason: '旧版本快照');
    await _rewriteSnapshot(directory, checkpoint.id, (payload) {
      payload.remove('estimateMissingReadTime');
    });
    await library.clearReadingStatistics();
    await store.rollback(checkpoint.id, restoreLegado: false);
    await reopenStores();
    expect(library.estimateMissingReadTime, isFalse);
    expect(statistics().totalMinutes, 0);
  });

  test('invalid snapshot reset state fails before changing history', () async {
    await library.addHistory({'id': 'book-1', 'kind': 'book'});
    final store = snapshots();
    final checkpoint = await store.capture(reason: '无效标记');
    await _rewriteSnapshot(directory, checkpoint.id, (payload) {
      payload['estimateMissingReadTime'] = 'false';
    });
    await library.addHistory({'id': 'book-2', 'kind': 'book'});
    await expectLater(
      store.rollback(checkpoint.id, restoreLegado: false),
      throwsFormatException,
    );
    expect(library.historySnapshot(), hasLength(2));
    expect(library.estimateMissingReadTime, isTrue);
  });
}

Future<void> _rewriteSnapshot(
  Directory support,
  String id,
  void Function(Map<String, dynamic>) change,
) async {
  final root = '${support.path}${Platform.pathSeparator}backup_snapshots';
  final payloadFile = File('$root${Platform.pathSeparator}$id.json.gz');
  final payload =
      jsonDecode(utf8.decode(gzip.decode(await payloadFile.readAsBytes())))
          as Map<String, dynamic>;
  change(payload);
  final bytes = gzip.encode(utf8.encode(jsonEncode(payload)));
  await payloadFile.writeAsBytes(bytes, flush: true);
  final indexFile = File('$root${Platform.pathSeparator}index.json');
  final index = jsonDecode(await indexFile.readAsString()) as List;
  for (final entry in index.whereType<Map>()) {
    if (entry['id'] == id) {
      entry['sha256'] = sha256.convert(bytes).toString();
      entry['byteLength'] = bytes.length;
    }
  }
  await indexFile.writeAsString(jsonEncode(index), flush: true);
}
