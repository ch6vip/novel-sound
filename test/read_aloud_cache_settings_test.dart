import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/read_aloud_cache_log.dart';
import 'package:fqapp/services/read_aloud_cache_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'cache budget and concurrency persist across settings instances',
    () async {
      final settings = ReadAloudCacheSettings();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.capacityGiB, 5);
      expect(settings.capacityBytes, 5 * 1024 * 1024 * 1024);
      expect(settings.concurrency, 2);
      await settings.setCapacityGiB(10);
      await settings.setConcurrency(7);
      final reopened = ReadAloudCacheSettings();
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.capacityGiB, 10);
      expect(reopened.concurrency, 7);
      expect(reopened.scheduler.limit, 7);
    },
  );

  test(
    'invalid saved settings use defaults and invalid writes are rejected',
    () async {
      SharedPreferences.setMockInitialValues({
        ReadAloudCacheSettings.capacityKey: 1025,
        ReadAloudCacheSettings.concurrencyKey: 0,
      });
      final settings = ReadAloudCacheSettings();
      addTearDown(settings.dispose);
      await settings.load();
      expect(settings.capacityGiB, 5);
      expect(settings.concurrency, 2);
      expect(() => settings.setCapacityGiB(0), throwsRangeError);
      expect(() => settings.setCapacityGiB(1025), throwsRangeError);
      expect(() => settings.setConcurrency(0), throwsRangeError);
      expect(() => settings.setConcurrency(17), throwsRangeError);
      await settings.setCapacityGiB(1024);
      await settings.setConcurrency(16);
      expect(settings.capacityGiB, 1024);
      expect(settings.scheduler.limit, 16);
    },
  );

  test(
    'failed settings save preserves memory and the reopened snapshot',
    () async {
      final original = SharedPreferencesStorePlatform.instance;
      final storage = _FailSettings();
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = storage;
      addTearDown(() {
        SharedPreferences.resetStatic();
        SharedPreferencesStorePlatform.instance = original;
      });
      final settings = ReadAloudCacheSettings();
      addTearDown(settings.dispose);
      await settings.setCapacityGiB(10);
      await settings.setConcurrency(3);
      storage.fail = true;
      await expectLater(settings.setConcurrency(9), throwsStateError);
      await expectLater(settings.setCapacityGiB(20), throwsStateError);
      expect(settings.concurrency, 3);
      expect(settings.scheduler.limit, 3);
      expect(settings.capacityGiB, 10);
      final reopened = ReadAloudCacheSettings();
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.concurrency, 3);
      expect(reopened.capacityGiB, 10);
      storage.fail = false;
      await settings.setConcurrency(4);
      expect(settings.scheduler.limit, 4);
    },
  );

  test('raising concurrency immediately admits waiting work', () async {
    final scheduler = ReadAloudAudioScheduler(limit: 1);
    final gates = List.generate(3, (_) => Completer<int>());
    final started = <int>[];
    final work = [
      for (var i = 0; i < gates.length; i++)
        scheduler.run(
          cancellation: BackendRequest(),
          work: () {
            started.add(i);
            return gates[i].future;
          },
        ),
    ];
    expect(started, [0]);
    expect(scheduler.active, 1);
    expect(scheduler.pending, 2);
    scheduler.setLimit(3);
    expect(started, [0, 1, 2]);
    expect(scheduler.active, 3);
    for (var i = 0; i < gates.length; i++) {
      gates[i].complete(i);
    }
    expect(await Future.wait(work), [0, 1, 2]);
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.active, 0);
  });

  test(
    'lowering concurrency lets in-flight work finish before admitting more',
    () async {
      final scheduler = ReadAloudAudioScheduler(limit: 3);
      final gates = List.generate(4, (_) => Completer<int>());
      final started = <int>[];
      final work = [
        for (var i = 0; i < gates.length; i++)
          scheduler.run(
            cancellation: BackendRequest(),
            work: () {
              started.add(i);
              return gates[i].future;
            },
          ),
      ];
      expect(started, [0, 1, 2]);
      scheduler.setLimit(1);
      gates[0].complete(0);
      gates[1].complete(1);
      await Future.wait(work.take(2));
      await Future<void>.delayed(Duration.zero);
      expect(started, [0, 1, 2]);
      gates[2].complete(2);
      await work[2];
      await Future<void>.delayed(Duration.zero);
      expect(started, [0, 1, 2, 3]);
      gates[3].complete(3);
      await work[3];
    },
  );

  test('queued cancellation never invokes its synthesis callback', () async {
    final scheduler = ReadAloudAudioScheduler(limit: 1);
    final gate = Completer<int>();
    final first = scheduler.run(
      cancellation: BackendRequest(),
      work: () => gate.future,
    );
    final cancellation = BackendRequest();
    var invoked = false;
    final cancelled = scheduler.run(
      cancellation: cancellation,
      work: () async {
        invoked = true;
        return 2;
      },
    );
    final aborted = expectLater(
      cancelled,
      throwsA(isA<BackendRequestAborted>()),
    );
    cancellation.cancel();
    await aborted;
    expect(scheduler.pending, 0);
    gate.complete(1);
    await first;
    expect(invoked, isFalse);
    final alreadyCancelled = BackendRequest()..cancel();
    await expectLater(
      scheduler.run(cancellation: alreadyCancelled, work: () async => 3),
      throwsA(isA<BackendRequestAborted>()),
    );
  });

  test('foreground promotion runs before older speculative work', () async {
    final scheduler = ReadAloudAudioScheduler(limit: 1);
    final gate = Completer<void>();
    final active = scheduler.run(
      cancellation: BackendRequest(),
      work: () => gate.future,
    );
    final started = <String>[];
    final low = scheduler.run(
      cancellation: BackendRequest(),
      work: () async => started.add('prefetch'),
    );
    final foreground = BackendRequest();
    final high = scheduler.run(
      cancellation: foreground,
      work: () async => started.add('foreground'),
    );
    scheduler.promote(foreground);
    gate.complete();
    await Future.wait([active, low, high]);
    expect(started, ['foreground', 'prefetch']);
  });

  test('a failing task frees its scheduler slot', () async {
    final scheduler = ReadAloudAudioScheduler(limit: 1);
    final failed = scheduler.run<void>(
      cancellation: BackendRequest(),
      work: () async => throw StateError('synthesis failed'),
    );
    final failure = expectLater(failed, throwsStateError);
    final next = scheduler.run(
      cancellation: BackendRequest(),
      work: () async => 42,
    );
    await failure;
    expect(await next, 42);
  });

  test('task history is bounded and clears only the selected book', () {
    final log = ReadAloudTaskLog();
    addTearDown(log.dispose);
    for (var i = 0; i < 110; i++) {
      log.begin(bookId: i.isEven ? 'book-a' : 'book-b', chapter: i);
    }
    expect(log.forBook('book-a'), hasLength(50));
    expect(log.forBook('book-b'), hasLength(50));
    expect(log.forBook('book-a').last.chapter, 10);
    log.clear('book-a');
    expect(log.forBook('book-a'), isEmpty);
    expect(log.forBook('book-b'), hasLength(50));
    expect(() => log.forBook('book-b').clear(), throwsUnsupportedError);
  });

  test(
    'cancelled task rejects late success and stores only a hashed book key',
    () {
      final log = ReadAloudTaskLog();
      addTearDown(log.dispose);
      const privateBookId = 'private-book-id';
      final task = log.begin(bookId: privateBookId, chapter: 4, prefetch: true);
      task.update(ReadAloudTaskStage.synthesizing);
      task.update(ReadAloudTaskStage.cancelled);
      task.update(ReadAloudTaskStage.ready);
      final events = log.forBook(privateBookId);
      expect(events.map((event) => event.stage), [
        ReadAloudTaskStage.cancelled,
        ReadAloudTaskStage.synthesizing,
        ReadAloudTaskStage.queued,
      ]);
      expect(events.every((event) => event.bookKey.length == 64), isTrue);
      expect(events.every((event) => event.bookKey != privateBookId), isTrue);
      expect(events.every((event) => event.prefetch), isTrue);
      expect(events.every((event) => event.chapter == 4), isTrue);
      expect(() => ReadAloudTaskLog(capacity: 0), throwsRangeError);
    },
  );
}

class _FailSettings extends InMemorySharedPreferencesStore {
  _FailSettings() : super.withData({});
  bool fail = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (fail) return false;
    return super.setValue(valueType, key, value);
  }
}
