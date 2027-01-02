import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/backup_extras.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/webdav_sync_document.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/sync/multi_device_sync_service.dart';
import 'package:fqapp/services/sync/sync_capture_work.dart';
import 'package:fqapp/services/sync/sync_document.dart';
import 'package:fqapp/services/sync/sync_scope.dart';
import 'package:fqapp/services/sync/sync_snapshot.dart';
import 'package:fqapp/services/sync/upstream_webdav_exchange.dart';
import 'package:fqapp/services/webdav_client.dart';

import 'support/secure_key_storage_mock.dart';

const _actor = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _peer = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _key = SyncDocument.readingStatsEstimateKey;
const _extension = 'readingStatsEstimateMissingReadTime';
const _config = WebDavConfig(
  directory: 'https://dav.example.com/books/',
  username: 'reader',
  password: 'password',
  enabled: false,
);

LibraryBackup _backup(ReadingStatsBackup stats) => LibraryBackup.capture(
  shelf: [],
  history: [],
  watched: {},
  readingStats: stats,
);

SyncDocument _cleared() =>
    SyncDocument()..change(_key, {'v': false}, actor: _actor, wall: 10);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('flag-only statistics survive snapshot and slot round trips', () {
    final snapshot = SyncSnapshot.fromBackup(
      _backup(const ReadingStatsBackup(estimateMissingReadTime: false)),
    );
    expect(snapshot.values, {
      _key: {'v': false},
    });
    final slot = SyncSlot(_actor, 2, _cleared());
    final restored = SyncSnapshot.fromDocument(
      SyncSlot.decode(slot.encode(), slot.filename).document,
    ).toBackup().readingStats!;
    expect(restored.days, isEmpty);
    expect(restored.estimateMissingReadTime, isFalse);
    expect(restored.isEmpty, isFalse);
    expect(
      SyncSnapshot.fromBackup(
        _backup(const ReadingStatsBackup(estimateMissingReadTime: true)),
      ).values,
      isEmpty,
    );
  });

  test('old peers can omit the extension without deleting the clear state', () {
    final document = _cleared()
      ..change(
        SyncDocument.creationFilterKey,
        {'v': 'completed'},
        actor: _actor,
        wall: 11,
      )
      ..change(
        'rt|meta',
        {
          'days': {'2026-12-20': 30.0},
          'kind': 'book',
        },
        actor: _actor,
        wall: 12,
      );
    final wire = document.toJson();
    expect(wire['records'], isNot(contains(_key)));
    expect(wire['records'], isNot(contains(SyncDocument.creationFilterKey)));
    expect(SyncDocument.fromJson(wire).visible[_key], {'v': false});
    wire.remove(_extension);
    final older = SyncDocument.fromJson(wire)
      ..change('w|show|episode', {'at': 20}, actor: _peer, wall: 20);
    final merged = document.copy()..merge(older);
    final stats = SyncSnapshot.fromDocument(merged).toBackup().readingStats!;
    expect(stats.estimateMissingReadTime, isFalse);
    expect(stats.days['meta']?['2026-12-20'], 30.0);
    expect(merged.visible['w|show|episode'], {'at': 20});
  });

  test('extension rejects duplicate records and invalid states', () {
    final wire = _cleared().toJson();
    (wire['records'] as Map)[_key] = wire[_extension];
    expect(() => SyncDocument.fromJson(wire), throwsFormatException);
    for (final value in [
      {'v': true},
      {'v': 0},
      {'v': false, 'unexpected': true},
    ]) {
      final invalid = SyncDocument()
        ..change(_key, value, actor: _actor, wall: 10);
      expect(() => SyncSnapshot.fromDocument(invalid), throwsFormatException);
    }
  });

  test(
    'clear state follows the statistics scope independently of settings',
    () {
      final document = _cleared();
      final snapshot = SyncSnapshot.fromDocument(document);
      final noStats = SyncScope.all.toggle(SyncItem.stats, false);
      final noSettings = SyncScope.all.toggle(SyncItem.settings, false);
      expect(noStats.filter(snapshot).values, isEmpty);
      expect(noStats.project(document).records, isEmpty);
      expect(noSettings.filter(snapshot).values[_key], {'v': false});
      expect(noSettings.project(document).visible[_key], {'v': false});
    },
  );

  test('capture emits the clear state even without measured time', () async {
    final cleared = SyncSnapshot.fromDocument(_cleared());
    final capture = await diffLocalSyncCapture(cleared, SyncSnapshot({}), null);
    expect(capture.changes, {
      _key: {'v': false},
    });
    final paused = await diffLocalSyncCapture(
      SyncSnapshot({}),
      cleared,
      null,
      skippedPrefixes: {'rt|'},
    );
    expect(paused.changes, isEmpty);
    expect(paused.current.values, cleared.values);
  });

  group('WebDAV statistics state', () {
    late _Dav dav;
    late UpstreamWebDavExchange exchange;
    setUp(() {
      dav = _Dav();
      exchange = dav.exchange();
    });
    tearDown(() => exchange.close());

    for (final withMeasuredTime in [false, true]) {
      test(
        'old public projection retains state, measured=$withMeasuredTime',
        () async {
          final document = _cleared();
          if (withMeasuredTime) {
            document.change(
              'rt|book',
              {
                'days': {'2026-12-20': 60.0},
                'kind': 'book',
              },
              actor: _actor,
              wall: 11,
            );
          }
          await exchange.sync(document);
          final oldWire = document.toJson()..remove(_extension);
          final older = SyncDocument.fromJson(oldWire);
          dav.public.seed(
            WebDavSyncDocument(
              SyncSnapshot.fromDocument(older).toBackup(),
            ).encode(),
          );
          final merged = await exchange.sync(older);
          expect(merged.visible[_key], {'v': false});
          final stats = WebDavSyncDocument.decode(
            dav.public.bytes!,
          ).backup.readingStats!;
          expect(stats.estimateMissingReadTime, isFalse);
          expect(stats.days.isNotEmpty, withMeasuredTime);
          final writes = (dav.public.writes, dav.journal.writes);
          await exchange.sync(merged);
          expect((dav.public.writes, dav.journal.writes), writes);
        },
      );
    }

    test('pending flag-only proposal can be recovered', () async {
      final document = _cleared();
      final projection = WebDavSyncDocument(
        SyncSnapshot.fromDocument(document).toBackup(),
      ).encode();
      dav.journal.seed(
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'format': 'fqapp.webdav-state',
              'version': 1,
              'committed': null,
              'pending': {
                'base': null,
                'writer': _actor,
                'projection': utf8.decode(projection),
                'document': document.toJson(),
              },
            }),
          ),
        ),
      );
      final merged = await exchange.sync(SyncDocument());
      expect(merged.visible[_key], {'v': false});
      expect(
        WebDavSyncDocument.decode(
          dav.public.bytes!,
        ).backup.readingStats!.estimateMissingReadTime,
        isFalse,
      );
    });
  });

  group('statistics state through the sync service', () {
    final service = MultiDeviceSyncService.instance;
    final library = LibraryStore.instance;
    late Directory directory;
    late _Dav dav;
    setUp(() async {
      service.resetForTesting();
      mockSecureKeyStorage();
      SharedPreferences.setMockInitialValues({});
      directory = await Directory.systemTemp.createTemp('fqapp-stats-sync-');
      Hive.init(directory.path);
      await library.init();
      await ShelfStore.instance.init();
      dav = _Dav();
    });
    tearDown(() async {
      await service.shutdown();
      service.resetForTesting();
      await Hive.close();
      await directory.delete(recursive: true);
    });

    Future<void> connect() async {
      await service.initialize();
      final connection = {
        'provider': 'webdav',
        'enabled': 'true',
        'endpoint': _config.directory,
        'username': _config.username,
        'password': _config.password,
      };
      final preview = await service.previewWebDav(connection);
      await service.configure({
        ...connection,
        'webdavPreview': preview.revision,
      });
      await service.sync();
      expect(service.status, '同步完成');
      await service.setAutoSync(false);
    }

    test(
      'remote clear disables estimates while retaining local measured time',
      () async {
        final exchange = dav.exchange();
        await exchange.sync(_cleared());
        exchange.close();
        await library.addHistory({
          'id': 'retained',
          'kind': 'book',
          'title': 'Retained',
          'time': 10,
        });
        await library.accumulateReadTime('retained', 'book', 45);
        expect(library.estimateMissingReadTime, isTrue);
        await http.runWithClient(() async {
          await connect();
          expect(library.estimateMissingReadTime, isFalse);
          expect(await library.historyEntry('retained'), isNotNull);
          expect(
            library.readTimeSnapshot()['retained']!.values.reduce(
              (a, b) => a + b,
            ),
            45,
          );
          expect(service.documentForTesting.visible[_key], {'v': false});
          await library.accumulateReadTime('retained', 'book', 15);
          await service.sync();
          expect(service.status, '同步完成');
          final stats = WebDavSyncDocument.decode(
            dav.public.bytes!,
          ).backup.readingStats!;
          expect(stats.estimateMissingReadTime, isFalse);
          expect(stats.days['retained']!.values.reduce((a, b) => a + b), 60);
          expect(service.documentForTesting.records[_key]!.single.value, {
            'v': false,
          });
          expect(
            (await SharedPreferences.getInstance()).getBool(
              'reading_stats_estimate_missing_time_v1',
            ),
            isFalse,
          );
        }, dav.client);
      },
    );

    test(
      'clearing an empty statistics box is captured and published',
      () async {
        await http.runWithClient(() async {
          await connect();
          expect(library.readTimeSnapshot(), isEmpty);
          await library.clearReadingStatistics();
          await service.captureForTesting();
          expect(service.documentForTesting.visible[_key], {'v': false});
          await service.sync();
          expect(service.status, '同步完成');
          expect(
            WebDavSyncDocument.decode(
              dav.public.bytes!,
            ).backup.readingStats!.estimateMissingReadTime,
            isFalse,
          );
        }, dav.client);
      },
    );
  });
}

class _Dav {
  final public = _Resource();
  final journal = _Resource();
  final probe = _Resource();

  http.Client client() => MockClient((request) async {
    final name = request.url.pathSegments.last;
    if (name.startsWith('fqapp-probe-')) {
      if (request.method == 'DELETE') {
        probe.bytes = null;
        return http.Response('', 204);
      }
      return probe.handle(request);
    }
    return (name == WebDavClient.metadataName ? journal : public).handle(
      request,
    );
  });

  UpstreamWebDavExchange exchange() => UpstreamWebDavExchange(
    WebDavClient(_config, client: client()),
    WebDavClient(_config, forSyncMetadata: true, client: client()),
  );
}

class _Resource {
  Uint8List? bytes;
  int version = 0;
  int writes = 0;

  void seed(Uint8List value) {
    bytes = value;
    version++;
  }

  http.Response handle(http.Request request) {
    final value = bytes;
    if (request.method == 'GET') {
      return value == null
          ? http.Response('', 404)
          : http.Response.bytes(value, 200, headers: {'etag': '"$version"'});
    }
    if (request.method != 'PUT') return http.Response('', 405);
    if ((value == null && request.headers['if-none-match'] != '*') ||
        (value != null && request.headers['if-match'] != '"$version"')) {
      return http.Response('', 412);
    }
    writes++;
    seed(request.bodyBytes);
    return http.Response('', value == null ? 201 : 204);
  }
}
