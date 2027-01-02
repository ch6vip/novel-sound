import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';

void main() {
  late Directory directory;
  late LegadoHttpTtsCache cache;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('read-aloud-budget-');
    cache = LegadoHttpTtsCache(
      directory: () async => directory,
      maxBytes: 1000,
    );
  });
  tearDown(() async {
    await cache.trim();
    await directory.delete(recursive: true);
  });

  test('startup budget changes do not inspect the filesystem', () async {
    final startup = LegadoHttpTtsCache(
      directory: () => throw StateError('unexpected startup scan'),
    );
    await startup.updateMaxBytes(5 * 1024 * 1024 * 1024, trimNow: false);
    expect(startup.maxBytes, 5 * 1024 * 1024 * 1024);
  });

  LegadoHttpTtsAudio audio([int size = 20]) =>
      LegadoHttpTtsAudio(bytes: Uint8List(size), contentType: 'audio/wav');
  Future<HttpTtsCachedClip> obtain(
    String bookId,
    String key, [
    int size = 20,
  ]) => cache.obtain(
    bookId: bookId,
    key: key,
    cancellation: BackendRequest(),
    synthesize: () async => audio(size),
  );

  test(
    'failed external budget lookup does not leak a publication lease',
    () async {
      var fail = true;
      cache = LegadoHttpTtsCache(
        directory: () async => directory,
        maxBytes: 1000,
        externalBytes: () async {
          if (fail) throw StateError('native cache query failed');
          return 0;
        },
      );
      await expectLater(
        cache.obtain(
          bookId: 'book',
          key: 'clip',
          cancellation: BackendRequest(),
          synthesize: () async => audio(),
        ),
        throwsStateError,
      );
      final usage = await cache.usage(bookId: 'book');
      expect(usage.bookFiles, 1);
      expect(usage.pinnedBytes, 0);
      fail = false;
      await cache.updateMaxBytes(0);
      expect((await cache.usage()).totalBytes, 0);
    },
  );

  test(
    'one shared budget subtracts native usage while keeping active Dart leases',
    () async {
      var nativeBytes = 0;
      cache = LegadoHttpTtsCache(
        directory: () async => directory,
        maxBytes: 100,
        externalBytes: () async => nativeBytes,
      );
      final old = await obtain('book', 'old', 30);
      old.release();
      await cache.trim();
      nativeBytes = 80;
      final active = await obtain('book', 'active', 30);
      expect(await old.file.exists(), false);
      expect(await active.file.exists(), true);
      expect((await cache.usage()).pinnedBytes, 30);
      active.release();
      await cache.trim();
      expect((await cache.usage()).totalBytes, 0);
    },
  );

  test(
    'book directories isolate identical keys and report real disk usage',
    () async {
      final first = await obtain('private-book-a', 'same', 25);
      final second = await obtain('private-book-b', 'same', 35);
      expect(first.file.parent.path, isNot(second.file.parent.path));
      expect(first.file.path, isNot(contains('private-book-a')));
      final usage = await cache.usage(bookId: 'private-book-a');
      expect(usage.totalBytes, 60);
      expect(usage.bookBytes, 25);
      expect(usage.files, 2);
      expect(usage.bookFiles, 1);
      expect(usage.pinnedBytes, 60);
      first.release();
      second.release();
    },
  );

  test(
    'clearing book A leaves book B intact and a reopened cache reuses B',
    () async {
      final first = await obtain('a', 'clip', 25);
      final second = await obtain('b', 'clip', 35);
      first.release();
      second.release();
      await cache.trim();
      final clear = await cache.clearBook('a');
      expect(clear.removedFiles, 1);
      expect(clear.removedBytes, 25);
      expect(clear.deferredFiles, 0);
      expect(await first.file.exists(), isFalse);
      expect(await second.file.exists(), isTrue);
      final reopened = LegadoHttpTtsCache(directory: () async => directory);
      var hits = 0;
      final hit = await reopened.obtain(
        bookId: 'b',
        key: 'clip',
        cancellation: BackendRequest(),
        onHit: () => hits++,
        synthesize: () => throw StateError('unexpected cache miss'),
      );
      expect(hit.file.path, second.file.path);
      expect(hits, 1);
      hit.release();
      await reopened.trim();
    },
  );

  test(
    'separate players share synthesis and protect each other’s leases',
    () async {
      final other = LegadoHttpTtsCache(directory: () async => directory);
      final started = Completer<void>();
      final gate = Completer<LegadoHttpTtsAudio>();
      var calls = 0;
      final first = cache.obtain(
        bookId: 'book',
        key: 'clip',
        cancellation: BackendRequest(),
        synthesize: () {
          calls++;
          started.complete();
          return gate.future;
        },
      );
      await started.future;
      final second = other.obtain(
        bookId: 'book',
        key: 'clip',
        cancellation: BackendRequest(),
        synthesize: () async {
          calls++;
          return audio(90);
        },
      );
      final cancelled = BackendRequest();
      final waiter = other.obtain(
        bookId: 'book',
        key: 'clip',
        cancellation: cancelled,
        synthesize: () async => audio(70),
      );
      await other.usage();
      cancelled.cancel();
      await expectLater(waiter, throwsA(isA<BackendRequestAborted>()));
      gate.complete(audio(45));
      final playing = await first;
      final paused = await second;
      expect(calls, 1);
      expect(playing.file.path, paused.file.path);
      paused.release();
      expect((await other.usage()).pinnedBytes, 45);
      expect((await other.clearBook('book')).deferredFiles, 1);
      expect(await playing.file.exists(), isTrue);
      playing.release();
      await other.trim();
      expect(await playing.file.exists(), isFalse);
    },
  );

  test('cancelled producer releases the next player to synthesize', () async {
    final started = Completer<void>();
    final cancel = BackendRequest();
    final pending = cache.obtain(
      bookId: 'book',
      key: 'retry',
      cancellation: cancel,
      synthesize: () async {
        started.complete();
        await cancel.whenCancelled;
        throw BackendRequestAborted('cancelled');
      },
    );
    await started.future;
    final next = obtain('book', 'retry', 40);
    final aborted = expectLater(pending, throwsA(isA<BackendRequestAborted>()));
    cancel.cancel();
    await aborted;
    final result = await next;
    expect(await result.file.length(), 40);
    result.release();
  });

  test('playing and paused leases survive clear until both release', () async {
    final playing = await obtain('book', 'clip', 30);
    final paused = playing.retain();
    final clear = await cache.clearBook('book');
    expect(clear.removedFiles, 0);
    expect(clear.deferredFiles, 1);
    expect(playing.isValid, isTrue);
    expect(paused.isValid, isTrue);
    expect(await playing.file.exists(), isTrue);
    final fresh = await obtain('book', 'clip', 40);
    expect(fresh.file.path, isNot(playing.file.path));
    playing.release();
    await cache.trim();
    expect(await paused.file.exists(), isTrue);
    paused.release();
    await cache.trim();
    expect(await paused.file.exists(), isFalse);
    expect(await fresh.file.length(), 40);
    fresh.release();
  });

  test(
    'clear prevents an earlier in-flight producer from publishing',
    () async {
      final gate = Completer<LegadoHttpTtsAudio>();
      final started = Completer<void>();
      final pending = cache.obtain(
        bookId: 'book',
        key: 'stale',
        cancellation: BackendRequest(),
        synthesize: () {
          started.complete();
          return gate.future;
        },
      );
      final aborted = expectLater(
        pending,
        throwsA(isA<BackendRequestAborted>()),
      );
      await started.future;
      await cache.clearBook('book');
      gate.complete(audio());
      await aborted;
      expect((await cache.usage(bookId: 'book')).files, 0);
      final fresh = await obtain('book', 'stale');
      expect(await fresh.file.exists(), isTrue);
      fresh.release();
    },
  );

  test(
    'preserved current preparation completes and retires after release',
    () async {
      final gate = Completer<LegadoHttpTtsAudio>();
      final started = Completer<void>();
      final request = BackendRequest();
      final pending = cache.obtain(
        bookId: 'book',
        key: 'current',
        cancellation: request,
        synthesize: () {
          started.complete();
          return gate.future;
        },
      );
      await started.future;
      await cache.clearBook('book', preserveRequests: {request});
      gate.complete(audio());
      final current = await pending;
      expect(current.isValid, isTrue);
      expect(await current.file.exists(), isTrue);
      current.release();
      await cache.trim();
      expect(await current.file.exists(), isFalse);
      expect((await cache.usage(bookId: 'book')).bookBytes, 0);
    },
  );

  test(
    'shrinking the global budget evicts LRU across books and protects leases',
    () async {
      final old = await obtain('a', 'old', 40);
      old.release();
      await cache.trim();
      await old.file.setLastModified(DateTime(2000));
      final recent = await obtain('b', 'recent', 40);
      recent.release();
      await cache.trim();
      await recent.file.setLastModified(DateTime(2020));
      final playing = await obtain('c', 'playing', 40);
      await cache.updateMaxBytes(80);
      expect(cache.maxBytes, 80);
      expect(await old.file.exists(), isFalse);
      expect(await recent.file.exists(), isFalse);
      expect(await playing.file.exists(), isTrue);
      await cache.updateMaxBytes(0);
      expect(await playing.file.exists(), isTrue);
      playing.release();
      await cache.trim();
      expect(await playing.file.exists(), isFalse);
      expect((await cache.usage()).totalBytes, 0);
    },
  );

  test(
    'legacy flat files count globally but are not cleared as a book',
    () async {
      final legacy = await cache.obtain(
        key: 'legacy',
        cancellation: BackendRequest(),
        synthesize: () async => audio(15),
      );
      legacy.release();
      final book = await obtain('book', 'new', 20);
      book.release();
      await cache.trim();
      final usage = await cache.usage(bookId: 'book');
      expect(usage.totalBytes, 35);
      expect(usage.bookBytes, 20);
      await cache.clearBook('book');
      expect(await legacy.file.exists(), isTrue);
      expect(await book.file.exists(), isFalse);
    },
  );

  test(
    'usage clear and eviction preserve non-audio files and sidecars',
    () async {
      final clip = await obtain('book', 'clip');
      final book = clip.file.parent;
      final unrelated = [
        File('${directory.path}/README').absolute,
        File('${directory.path}/manifest.json').absolute,
        File('${directory.path}/settings.json.timing').absolute,
        File('${book.path}/manifest.json').absolute,
        File('${book.path}/manifest.json.timing').absolute,
        File('${book.path}/clip.wav.1.tmp').absolute,
      ];
      for (final file in unrelated) {
        await file.writeAsString('keep');
      }
      final orphan = File('${book.path}/orphan.opus.timing');
      await orphan.writeAsString('orphan');
      clip.release();
      await cache.trim();
      expect((await cache.usage()).totalBytes, 20);
      expect(await orphan.exists(), isFalse);
      final clear = await cache.clearBook('book');
      expect(clear.removedFiles, 1);
      expect(clear.removedBytes, 20);
      await cache.updateMaxBytes(0);
      for (final file in unrelated) {
        expect(await file.readAsString(), 'keep');
      }
    },
  );
}
