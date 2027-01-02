import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/read_aloud_shared_cache.dart';

void main() {
  late Directory directory;
  late _SharedCacheProbe coordinator;
  late LegadoHttpTtsCache cache;
  LegadoHttpTtsAudio audio() =>
      LegadoHttpTtsAudio(bytes: Uint8List(30), contentType: 'audio/wav');
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('shared-tts-cache-');
    coordinator = _SharedCacheProbe();
    cache = LegadoHttpTtsCache(
      directory: () async => directory,
      maxBytes: 100,
      sharedCache: coordinator,
      externalBytes: () => throw StateError('obsolete occupancy snapshot'),
    );
  });
  tearDown(() async {
    coordinator.onBegin = null;
    coordinator.onEnd = null;
    await cache.trim();
    await directory.delete(recursive: true);
  });

  Future<HttpTtsCachedClip> obtain({String key = 'clip'}) => cache.obtain(
    key: key,
    cancellation: BackendRequest(),
    synthesize: () async {
      expect(coordinator.operations, isEmpty);
      return audio();
    },
  );

  test(
    'protects lookup and publication while synthesis runs outside the gate',
    () async {
      coordinator.onBegin = (snapshot) async {
        expect(coordinator.operations, isEmpty);
      };
      coordinator.onEnd = (snapshot) async {
        expect(coordinator.operations, contains(snapshot.operation));
        for (final path in snapshot.pins) {
          expect(await File(path).exists(), isTrue);
        }
      };
      final clip = await obtain();
      try {
        expect(coordinator.operations, isEmpty);
        expect(coordinator.pins, {clip.file.path});
        expect(coordinator.events.where((event) => event.begin).length, 2);
        final hit = await cache.obtain(
          key: 'clip',
          cancellation: BackendRequest(),
          synthesize: () => throw StateError('cache hit must be reused'),
          validateFile: (file) async {
            expect(coordinator.operations, isNotEmpty);
            return true;
          },
        );
        expect(hit.file.path, clip.file.path);
        hit.release();
      } finally {
        clip.release();
      }
      await cache.trim();
      expect(coordinator.pins, isEmpty);
      expect(coordinator.operations, isEmpty);
    },
  );

  test(
    'retained leases stay in the shared snapshot until their last release',
    () async {
      final playing = await obtain();
      final paused = playing.retain();
      playing.release();
      await cache.usage();
      expect(coordinator.pins, {paused.file.path});
      expect((await cache.usage()).pinnedBytes, 30);
      paused.release();
      await cache.usage();
      expect(coordinator.pins, isEmpty);
      expect((await cache.usage()).pinnedBytes, 0);
    },
  );

  test(
    'release queues retired audio cleanup before another instance queries usage',
    () async {
      final resolveDirectory = Completer<Directory>();
      var holdDirectory = false;
      var directoryCalls = 0;
      cache = LegadoHttpTtsCache(
        directory: () {
          directoryCalls++;
          return holdDirectory
              ? resolveDirectory.future
              : Future.value(directory);
        },
        maxBytes: 100,
        sharedCache: coordinator,
      );
      final observer = LegadoHttpTtsCache(
        directory: () async => directory,
        maxBytes: 100,
        sharedCache: coordinator,
      );
      final clip = await cache.obtain(
        bookId: 'retired-release',
        key: 'clip',
        cancellation: BackendRequest(),
        synthesize: () async => audio(),
      );
      final paused = clip.retain();
      try {
        expect((await cache.clearBook('retired-release')).deferredFiles, 1);
        holdDirectory = true;
        final callsBeforeRelease = directoryCalls;
        clip.release();
        expect((await observer.usage()).pinnedBytes, 30);
        expect(await paused.file.exists(), isTrue);
        paused.release();
        final settled = await observer.usage();
        expect(settled.totalBytes, 0);
        expect(settled.pinnedBytes, 0);
        expect(await paused.file.exists(), isFalse);
        expect(directoryCalls, callsBeforeRelease);
        expect(coordinator.pins, isEmpty);
        expect(coordinator.operations, isEmpty);
      } finally {
        holdDirectory = false;
        resolveDirectory.complete(directory);
        clip.release();
        paused.release();
      }
    },
  );

  test(
    'failed end releases a new lease and retries with corrected pins',
    () async {
      _CacheSnapshot? failed;
      coordinator.onEnd = (snapshot) async {
        if (failed == null && snapshot.pins.isNotEmpty) {
          failed = snapshot;
          throw StateError('maintenance failed');
        }
      };
      await expectLater(obtain(), throwsStateError);
      expect(failed, isNotNull);
      await cache.usage();
      expect(
        coordinator.events.where(
          (event) =>
              !event.begin &&
              event.operation == failed!.operation &&
              event.pins.isEmpty,
        ),
        hasLength(1),
      );
      expect(coordinator.pins, isEmpty);
      expect(coordinator.operations, isEmpty);
      expect((await cache.usage()).pinnedBytes, 0);
      final recovered = await obtain();
      recovered.release();
    },
  );

  test('begin failure prevents filesystem publication and synthesis', () async {
    var syntheses = 0;
    coordinator.onBegin = (_) => throw StateError('channel unavailable');
    await expectLater(
      cache.obtain(
        key: 'blocked',
        cancellation: BackendRequest(),
        synthesize: () async {
          syntheses++;
          return audio();
        },
      ),
      throwsStateError,
    );
    expect(syntheses, 0);
    expect(await directory.list().toList(), isEmpty);
    expect(coordinator.operations, isEmpty);
    coordinator.onBegin = null;
    final recovered = await obtain();
    recovered.release();
  });

  test(
    'cancellation during synthesis leaves no shared operation or audio',
    () async {
      final started = Completer<void>();
      final synthesis = Completer<LegadoHttpTtsAudio>();
      final request = BackendRequest();
      final pending = cache.obtain(
        bookId: 'cancelled',
        key: 'clip',
        cancellation: request,
        synthesize: () {
          expect(coordinator.operations, isEmpty);
          started.complete();
          return synthesis.future;
        },
      );
      final expected = expectLater(
        pending,
        throwsA(isA<BackendRequestAborted>()),
      );
      await started.future;
      request.cancel();
      await expected;
      synthesis.complete(audio());
      await cache.usage();
      expect(coordinator.pins, isEmpty);
      expect(coordinator.operations, isEmpty);
      expect((await cache.usage()).totalBytes, 0);
    },
  );

  test(
    'release reports a channel failure without an unhandled async error',
    () async {
      final clip = await obtain();
      final failed = Completer<void>();
      coordinator.onEnd = (_) async {
        if (!failed.isCompleted) failed.complete();
        throw PlatformException(code: 'cache-maintenance');
      };
      final before = AppLog.instance.entries.length;
      clip.release();
      await failed.future;
      coordinator.onEnd = null;
      await cache.usage();
      expect(
        AppLog.instance.entries
            .skip(before)
            .any((entry) => entry.message.contains('释放音频后的缓存维护失败')),
        isTrue,
      );
      expect((await cache.usage()).pinnedBytes, 0);
      expect(coordinator.operations, isEmpty);
    },
  );

  test(
    'a request started before clear cannot restart after resolving its directory',
    () async {
      final resolveDirectory = Completer<Directory>();
      final requestedDirectory = Completer<void>();
      var syntheses = 0;
      cache = LegadoHttpTtsCache(
        directory: () {
          if (!requestedDirectory.isCompleted) requestedDirectory.complete();
          return resolveDirectory.future;
        },
        maxBytes: 100,
        sharedCache: coordinator,
      );
      final pending = cache.obtain(
        bookId: 'resolving',
        key: 'clip',
        cancellation: BackendRequest(),
        synthesize: () async {
          syntheses++;
          return audio();
        },
      );
      final rejected = expectLater(
        pending,
        throwsA(isA<BackendRequestAborted>()),
      );
      await requestedDirectory.future;
      final clear = cache.clearBook('resolving');
      resolveDirectory.complete(directory);
      await rejected;
      await clear;
      expect(syntheses, 0);
      expect((await cache.usage()).totalBytes, 0);
      expect(coordinator.operations, isEmpty);
    },
  );

  test(
    'publication waits for another cache instance to resolve its clear directory',
    () async {
      final started = Completer<void>();
      final finish = Completer<void>();
      final resolveDirectory = Completer<Directory>();
      var held = false;
      coordinator.onEnd = (snapshot) async {
        if (!held && snapshot.pins.isNotEmpty) {
          held = true;
          started.complete();
          await finish.future;
        }
      };
      final other = LegadoHttpTtsCache(
        directory: () => resolveDirectory.future,
        maxBytes: 100,
        sharedCache: coordinator,
      );
      HttpTtsCachedClip? returned;
      final pending = cache
          .obtain(
            bookId: 'other-instance',
            key: 'clip',
            cancellation: BackendRequest(),
            synthesize: () async => audio(),
          )
          .then((clip) => returned = clip);
      final rejected = expectLater(
        pending,
        throwsA(isA<BackendRequestAborted>()),
      );
      try {
        await started.future;
        final clear = other.clearBook('other-instance');
        finish.complete();
        // The explicit directory gate remains closed while publication settles.
        await Future<void>.delayed(Duration.zero);
        expect(returned, isNull);
        resolveDirectory.complete(directory);
        await rejected;
        await clear;
        expect(returned, isNull);
        expect((await cache.usage()).totalBytes, 0);
        expect(coordinator.pins, isEmpty);
        expect(coordinator.operations, isEmpty);
      } finally {
        if (!finish.isCompleted) finish.complete();
        if (!resolveDirectory.isCompleted) resolveDirectory.complete(directory);
        returned?.release();
      }
    },
  );

  for (final preserve in [false, true]) {
    test(
      'clear during shared publication respects preservation $preserve',
      () async {
        final started = Completer<void>();
        final finish = Completer<void>();
        var held = false;
        coordinator.onEnd = (snapshot) async {
          if (!held && snapshot.pins.isNotEmpty) {
            held = true;
            started.complete();
            await finish.future;
          }
        };
        final request = BackendRequest();
        HttpTtsCachedClip? returned;
        final pending = cache
            .obtain(
              bookId: 'publishing',
              key: 'clip',
              cancellation: request,
              synthesize: () async => audio(),
            )
            .then((clip) => returned = clip);
        final rejected = preserve
            ? null
            : expectLater(pending, throwsA(isA<BackendRequestAborted>()));
        try {
          await started.future;
          final clear = cache.clearBook(
            'publishing',
            preserveRequests: preserve ? {request} : {},
          );
          finish.complete();
          if (preserve) {
            final clip = await pending;
            expect(clip.isValid, isTrue);
            expect((await clear).deferredFiles, 1);
            expect(await clip.file.exists(), isTrue);
            clip.release();
          } else {
            await rejected;
            await clear;
            expect(returned, isNull);
          }
          expect((await cache.usage()).totalBytes, 0);
          expect(coordinator.pins, isEmpty);
          expect(coordinator.operations, isEmpty);
        } finally {
          if (!finish.isCompleted) finish.complete();
          returned?.release();
        }
      },
    );
  }
}

class _CacheSnapshot {
  const _CacheSnapshot(this.begin, this.operation, this.pins);
  final bool begin;
  final int operation;
  final Set<String> pins;
}

class _SharedCacheProbe implements ReadAloudSharedCache {
  final operations = <int>{};
  final events = <_CacheSnapshot>[];
  Set<String> pins = {};
  Future<void> Function(_CacheSnapshot)? onBegin;
  Future<void> Function(_CacheSnapshot)? onEnd;

  @override
  Future<bool> begin({
    required Directory root,
    required int operation,
    required int capacityBytes,
    required Set<String> pins,
  }) async {
    final event = _CacheSnapshot(true, operation, {...pins});
    events.add(event);
    await onBegin?.call(event);
    operations.add(operation);
    this.pins = {...pins};
    return true;
  }

  @override
  Future<void> end({
    required Directory root,
    required int operation,
    required int capacityBytes,
    required Set<String> pins,
  }) async {
    final event = _CacheSnapshot(false, operation, {...pins});
    events.add(event);
    await onEnd?.call(event);
    operations.remove(operation);
    this.pins = {...pins};
  }
}
