import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/services/read_aloud_scene_assets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

const rain = ReadAloudMotionEffect.rainNight;
const cats = ReadAloudMotionEffect.cats;
const originals = String.fromEnvironment('NG_SCENE_DIR');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late ReadAloudSceneAssets store;
  late Future<http.Response> Function(http.Request request) reply;

  ReadAloudSceneAssets open() => ReadAloudSceneAssets(
    directory: () async => temp,
    client: () => MockClient(reply),
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('ng-scenes-');
    reply = (_) async => throw StateError('Unexpected network request');
    store = open();
  });

  tearDown(() async {
    store.dispose();
    await temp.delete(recursive: true);
  });

  test('preview and startup never contact GitHub', () async {
    await store.load();
    expect(await store.read(cats, 'poster.webp'), isNull);
    expect(await store.read(cats, '../cats/scene.catv'), isNull);
    expect(store.installed(cats), isFalse);
    expect(store.busy, isFalse);
    expect(temp.listSync(), isEmpty);
  });

  test('restart clears only abandoned scene staging directories', () async {
    final root = Directory(p.join(temp.path, 'read-aloud-scenes', 'v1'));
    await root.create(recursive: true);
    final staging = await root.createTemp('install-');
    await File(p.join(staging.path, 'background.webp')).writeAsBytes([1, 2]);
    final other = File(p.join(root.path, 'other', 'data'));
    await other.create(recursive: true);
    final marker = File(p.join(root.path, 'install-marker'));
    await marker.create();
    await store.load();
    expect(await staging.exists(), isFalse);
    expect(await other.exists(), isTrue);
    expect(await marker.exists(), isTrue);
  });

  test(
    'only pinned original assets are admitted and failed installs leave no files',
    () async {
      int calls = 0;
      reply = (request) async {
        expect(request.method, 'GET');
        expect(
          request.url.toString(),
          'https://raw.githubusercontent.com/joestar817/legado_NG/${ReadAloudSceneAssets.upstream}/plugins/theme-rain-night/src/main/assets/listening_motion/cartoon/rain_night/background.webp',
        );
        calls++;
        return http.Response.bytes(Uint8List(store.sizeOf(rain)), 200);
      };
      await expectLater(
        store.download(rain),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'digest',
            contains('校验失败'),
          ),
        ),
      );
      expect(calls, 1);
      expect(store.installed(rain), isFalse);
      expect(store.busy, isFalse);
      expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
    },
  );

  test(
    'cancel during response blocks concurrent installs and permits a retry',
    () async {
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      reply = (_) async {
        started.complete();
        return pending.future;
      };
      final install = store.download(cats);
      await started.future;
      expect(store.installing, cats);
      await expectLater(store.remove(cats), throwsFormatException);
      await expectLater(store.download(rain), throwsFormatException);
      store.cancel();
      await expectLater(
        install.timeout(const Duration(seconds: 2)),
        throwsA(isA<SceneAssetCancelled>()),
      );
      expect(pending.isCompleted, isFalse);
      expect(store.installed(cats), isFalse);
      expect(store.busy, isFalse);
      reply = (_) async => http.Response('', 503);
      await expectLater(
        store.download(cats),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'http',
            contains('503'),
          ),
        ),
      );
      pending.complete(http.Response.bytes([1, 2, 3], 200));
      await Future<void>.delayed(Duration.zero);
      expect(store.busy, isFalse);
      expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
    },
  );

  test('ZIP rejects incomplete, mismatched and out-of-root data', () async {
    for (final name in [
      '../rain_night/background.webp',
      'cats/background.webp',
      'background.webp',
      'theme.json',
    ]) {
      final archive = Archive()..addFile(ArchiveFile(name, 3, [1, 2, 3]));
      await expectLater(
        store.importZip(rain, ZipEncoder().encodeBytes(archive)),
        throwsFormatException,
      );
      expect(store.installed(rain), isFalse);
    }
    expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  // Local integration path. The repository does not redistribute workshop art.
  if (originals.isNotEmpty) {
    test(
      'real upstream files survive restart, failed replacement and removal',
      () async {
        final requests = <String>[];
        reply = (req) async {
          final parts = req.url.pathSegments;
          final file = File(
            p.join(originals, parts[parts.length - 2], parts.last),
          );
          requests.add(file.path);
          return http.Response.bytes(await file.readAsBytes(), 200);
        };
        for (final effect in ReadAloudMotionEffect.values.where(
          (e) => e.isScene,
        )) {
          await store.download(effect);
          expect(store.installed(effect), isTrue);
          expect(store.revision(effect), 1);
        }
        expect(requests, hasLength(13));
        final restored = open();
        addTearDown(restored.dispose);
        await restored.load();
        for (final effect in ReadAloudMotionEffect.values.where(
          (e) => e.isScene,
        )) {
          expect(restored.installed(effect), isTrue);
          final before = await restored.read(effect, 'background.webp');
          expect(before, isNotNull);
          await expectLater(
            restored.importZip(effect, Uint8List.fromList([1, 2])),
            throwsFormatException,
          );
          expect(await restored.read(effect, 'background.webp'), before);
          await restored.remove(effect);
          expect(await restored.read(effect, 'background.webp'), isNull);
        }
        expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
      },
    );

    test(
      'original archive admits data only, detects disk corruption and repairs it',
      () async {
        final archive = Archive()
          ..addFile(ArchiveFile('classes.dex', 2, [0, 1]));
        final folder = Directory(p.join(originals, 'cats'));
        for (final file in folder.listSync().whereType<File>()) {
          final raw = await file.readAsBytes();
          archive.addFile(
            ArchiveFile(
              'assets/listening_motion/cartoon/cats/${p.basename(file.path)}',
              raw.length,
              raw,
            ),
          );
        }
        final zip = ZipEncoder().encodeBytes(archive);
        await store.importZip(cats, zip);
        final files = temp.listSync(recursive: true).whereType<File>();
        expect(files, hasLength(9));
        final scene = files.singleWhere(
          (f) => p.basename(f.path) == 'scene.catv',
        );
        final bytes = await scene.readAsBytes();
        await scene.writeAsBytes(Uint8List(bytes.length));
        expect(await store.read(cats, 'scene.catv'), isNull);
        expect(store.installed(cats), isFalse);
        await store.importZip(cats, zip);
        expect(await store.read(cats, 'scene.catv'), bytes);
      },
    );
  }
}
