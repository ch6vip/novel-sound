import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/audio_history.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/media_history_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LibraryStore.instance;
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('fqapp-history-manage-');
    Hive.init(directory.path);
    await store.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> reopen() async {
    await Hive.close();
    Hive.init(directory.path);
    await store.init();
  }

  test(
    'statistics clear retains history and watched progress after reopen',
    () async {
      await store.addHistory({
        'id': 'kept',
        'kind': 'book',
        'title': '保留进度',
        'chapterId': 'chapter-9',
        'position': 92,
        'time': 1,
      });
      await store.markEpisodeWatched('show', ['episode-1']);
      await store.accumulateReadTime('kept', 'book', 120);
      final history = store.historySnapshot();
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        'read_time_map',
        '{"legacy":{"2026-1-1":50}}',
      );

      expect(store.estimateMissingReadTime, isTrue);
      await store.clearReadingStatistics();
      expect(store.historySnapshot(), history);
      expect(await store.watchedEpisodeIds('show'), {'episode-1'});
      expect(store.readTimeSnapshot(), isEmpty);
      expect(preferences.containsKey('read_time_map'), isFalse);
      expect(store.estimateMissingReadTime, isFalse);

      await reopen();
      expect(store.historySnapshot(), history);
      expect(await store.watchedEpisodeIds('show'), {'episode-1'});
      expect(store.readTimeSnapshot(), isEmpty);
      expect(store.estimateMissingReadTime, isFalse);
    },
  );

  test(
    'clearing an empty statistics box still notifies estimate observers',
    () async {
      var changes = 0;
      void changed() => changes++;
      store.estimateMissingReadTimeListenable.addListener(changed);
      addTearDown(
        () => store.estimateMissingReadTimeListenable.removeListener(changed),
      );

      expect(store.readTimeSnapshot(), isEmpty);
      await store.clearReadingStatistics();
      expect(changes, 1);
      expect(store.estimateMissingReadTimeListenable.value, isFalse);
    },
  );

  test(
    'statistics clear blocks delayed time but retains delayed history',
    () async {
      final audio = AudioHistory(store);
      final pending = audio.save({
        'id': 'old',
        'title': '旧保存',
        'chapterId': 'chapter-1',
        'position': 20,
        'time': 1,
      }, listenedSeconds: 120);
      final cleared = store.clearReadingStatistics();
      final newer = audio.save({
        'id': 'new',
        'title': '新保存',
        'chapterId': 'chapter-2',
        'position': 30,
        'time': 2,
      }, listenedSeconds: 7);
      await Future.wait([pending, cleared, newer]);

      expect(store.historySnapshot().map(historyContentId), ['new', 'old']);
      expect(store.readTimeSnapshot().keys, ['audio:new']);
      expect(store.readTimeSnapshot()['audio:new']!.values.single, 7);
    },
  );

  test(
    'history clear retains measured time and does not change estimate choice',
    () async {
      await store.addHistory({'id': 'book', 'kind': 'book', 'time': 1});
      await store.accumulateReadTime('book', 'book', 120);
      await store.clearHistory();
      expect(store.historySnapshot(), isEmpty);
      expect(store.readTimeSnapshot()['book']!.values.single, 120);
      expect(store.estimateMissingReadTime, isTrue);
    },
  );

  test(
    'take and undo restore metadata without touching matching media or time',
    () async {
      final original = <String, dynamic>{
        'id': '42',
        'kind': 'book',
        'title': '原书名',
        'cover': 'https://example.invalid/original.jpg',
        'author': '作者',
        'chapterId': 'chapter-9',
        'position': 92,
        'time': 1,
        'customProgress': {'page': 7},
      };
      await store.addHistory(original);
      await scopedHistoryStore(
        store,
        'audio',
      ).addHistory({'id': '42', 'kind': 'audio', 'title': '同号听书', 'time': 2});
      await store.accumulateReadTime('42', 'book', 120);
      final before = await store.historyEntry('42');
      final removed = await store.takeHistoryEntries([
        (contentId: '42', kind: 'book', source: 'fanqie'),
      ]);
      expect(removed, [before]);
      expect(store.historySnapshot().single['title'], '同号听书');
      expect(store.readTimeSnapshot()['42']!.values.single, 120);

      expect(await store.restoreHistoryEntries(removed), 1);
      expect(await store.historyEntry('42'), before);
      expect(await store.restoreHistoryEntries(removed), 0);
      await reopen();
      expect(await store.historyEntry('42'), before);
    },
  );

  test('undo cannot overwrite a new read or a colliding storage key', () async {
    await store.addHistory({
      'id': '42',
      'kind': 'book',
      'title': '旧',
      'time': 1,
    });
    final removed = await store.takeHistoryEntries([
      (contentId: '42', kind: 'book', source: 'fanqie'),
    ]);
    await store.addHistory({
      'id': '42',
      'kind': 'book',
      'title': '新',
      'time': 2,
    });
    expect(await store.restoreHistoryEntries(removed), 0);
    expect((await store.historyEntry('42'))!['title'], '新');

    await store.takeHistoryEntries([
      (contentId: '42', kind: 'book', source: 'fanqie'),
    ]);
    await Hive.box(
      'history',
    ).put('42', {'id': '42', 'kind': 'video', 'title': '剧'});
    expect(await store.restoreHistoryEntries(removed), 0);
    expect((await store.historyEntry('42'))!['title'], '剧');
  });

  test('undo already queued before a history clear stays cleared', () async {
    await store.addHistory({
      'id': '42',
      'kind': 'book',
      'title': '旧',
      'time': 1,
    });
    final removed = await store.takeHistoryEntries([
      (contentId: '42', kind: 'book', source: 'fanqie'),
    ]);
    final restore = store.restoreHistoryEntries(removed);
    final cleared = store.clearHistory();
    await Future.wait([restore, cleared]);
    expect(store.historySnapshot(), isEmpty);
  });
}
