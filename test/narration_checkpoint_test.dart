import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_checkpoint.dart';
import 'package:fqapp/services/narration_restore.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late NarrationCheckpointStore store;
  Map<String, dynamic> snapshot(String book) => {
    'bookId': book,
    'chapterId': 'c',
    'offset': 2,
    'time': 1,
    'title': 'book',
    'content': '第一句。第二句。',
    'chapters': [
      {'id': 'c', 'title': '', 'volume': ''},
    ],
  };
  test(
    'only a matching running owner can restore, including paused background sessions',
    () {
      final saved = {
        ...snapshot('a'),
        'nativeOwner': 'o',
        'nativeActive': true,
        'nativePlan': 'plan',
      };
      final state = {
        'bookId': 'a',
        'owner': 'o',
        'plan': 'plan',
        'wantPlay': false,
      };
      final matches = NarrationCheckpointStore.matchesLiveSession;
      expect(matches(saved, state), isTrue);
      expect(matches(saved, null), isFalse);
      expect(matches({...saved, 'nativeActive': false}, state), isFalse);
      for (final key in ['bookId', 'owner', 'plan']) {
        expect(matches(saved, {...state, key: 'changed'}), isFalse);
      }
    },
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('narration-checkpoint-');
    store = NarrationCheckpointStore(directory: () async => directory);
  });
  tearDown(() async => directory.delete(recursive: true));

  test(
    'Android only reads the saved plan while a matching service is live',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('fqapp/native_player');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(channel, null);
      });
      String? owner;
      var reads = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'nativeNarrationSnapshot') {
          return owner == null
              ? null
              : {'owner': owner, 'bookId': 'a', 'plan': 'p', 'wantPlay': false};
        }
        if (call.method == 'nativeNarrationSaved') {
          reads++;
          return jsonEncode({
            ...snapshot('a'),
            'nativeActive': true,
            'nativeOwner': 'current',
            'nativePlan': 'p',
          });
        }
        throw StateError(call.method);
      });
      await store.save(store.claim(), snapshot('old'));
      expect(await store.liveSession(), isNull);
      expect(reads, 0);
      owner = 'current';
      expect((await store.liveSession())?['bookId'], 'a');
      owner = 'replacement';
      expect(await store.liveSession(), isNull);
      owner = null;
      expect(await store.liveSession(), isNull);
      expect(reads, 2);
    },
  );

  test('same-ID audio or manga cannot restore a deleted book checkpoint', () {
    final saved = snapshot('book')..['time'] = 5;
    for (final kind in ['audio', 'manga']) {
      expect(
        NarrationCheckpointStore.shouldOffer(saved, [
          {'kind': kind, 'bookId': 'book', 'id': '$kind:book', 'time': 1},
        ]),
        isFalse,
      );
    }
    expect(
      NarrationCheckpointStore.shouldOffer(saved, [
        {'id': 'book', 'time': 1},
      ]),
      isTrue,
    );
    expect(
      NarrationCheckpointStore.shouldOffer(saved, [
        {'kind': 'audio', 'bookId': 'book', 'time': 6},
        {'kind': 'book', 'bookId': 'book', 'time': 2},
      ]),
      isFalse,
    );
  });

  test(
    'newer audio for the same book and deleted history do not revive old narration',
    () {
      final saved = snapshot('book');
      expect(NarrationCheckpointStore.shouldOffer(saved, []), isFalse);
      expect(
        NarrationCheckpointStore.shouldOffer(saved, [
          {'bookId': 'book', 'kind': 'audio', 'time': 2},
        ]),
        isFalse,
      );
      expect(
        NarrationCheckpointStore.shouldOffer(saved, [
          {'bookId': 'book', 'kind': 'book', 'time': 2},
        ]),
        isTrue,
      );
      expect(
        NarrationCheckpointStore.shouldOffer(saved, [
          {'bookId': 'other', 'kind': 'book', 'time': 3},
          {'bookId': 'book', 'kind': 'book', 'time': 1},
        ]),
        isTrue,
      );
    },
  );

  test(
    'checkpoint survives a new store and preserves a stable chapter ID',
    () async {
      await store.save(store.claim(), snapshot('book'));
      final reopened = NarrationCheckpointStore(
        directory: () async => directory,
      );
      final saved = (await reopened.load())!;
      final book = restoreNarrationBook(saved);
      expect(book.bookId, 'book');
      expect(book.initialChapterId, 'c');
      expect(book.startOffset, 2);
    },
  );

  test(
    'late retired owner cannot overwrite replacement or explicit removal',
    () async {
      final previous = store.claim();
      final current = store.claim();
      await store.save(current, snapshot('new'));
      await store.save(previous, snapshot('old'));
      expect((await store.load())?['bookId'], 'new');
      await store.clear();
      await store.save(current, snapshot('late'));
      expect(await store.load(), isNull);
    },
  );

  test(
    'replacement during disk preparation discards the old pending write',
    () async {
      final gate = Completer<Directory>();
      final delayed = NarrationCheckpointStore(directory: () => gate.future);
      final write = delayed.save(delayed.claim(), snapshot('old'));
      await Future<void>.delayed(Duration.zero);
      final current = delayed.claim();
      gate.complete(directory);
      await write;
      expect(await delayed.load(), isNull);
      await delayed.save(current, snapshot('new'));
      expect((await delayed.load())?['bookId'], 'new');
    },
  );

  test(
    'partial or incompatible checkpoints are ignored without losing a good file',
    () async {
      await store.save(store.claim(), snapshot('good'));
      await File('${directory.path}/session.tmp').writeAsString('{');
      expect((await store.load())?['bookId'], 'good');
      await File('${directory.path}/session.json').writeAsString('{');
      expect(await store.load(), isNull);
      await File(
        '${directory.path}/session.json',
      ).writeAsString('{"version":99}');
      expect(await store.load(), isNull);
    },
  );
}
