import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_downloader.dart';
import 'package:fqapp/widgets/audio/audio_offline_section.dart';
import 'package:fqapp/widgets/chapter_cache_sheet.dart';
import 'package:fqapp/services/chapter_cache_store.dart';

import 'support/fakes.dart';

class _StubStore implements AudioDownloadStore {
  _StubStore(this.dir);

  final Directory dir;
  final Map<String, CachedAudioChapter> chapters = {};
  final List<String> removedBooks = [];

  @override
  bool isReady = true;

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  @override
  Future<void> warmUp() async {}

  @override
  Future<Directory> directory() async => dir;

  @override
  Future<void> ensureBook(CachedAudioBook book) async {}

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) async {
    chapters['${chapter.itemId}|${chapter.toneId}'] = chapter;
    changes.value++;
  }

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async =>
      chapters.containsKey('$itemId|$toneId');

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => chapters['$itemId|$toneId'];

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async => {
    for (final entry in chapters.values)
      if (entry.bookId == bookId && entry.toneId == toneId) entry.itemId,
  };

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) async {
    chapters.remove('$itemId|$toneId');
    changes.value++;
  }

  @override
  Future<void> removeBook(String bookId, {required String toneId}) async {
    removedBooks.add('$bookId|$toneId');
    chapters.removeWhere(
      (_, value) => value.bookId == bookId && value.toneId == toneId,
    );
    changes.value++;
  }

  @override
  Future<AudioDownloadSummary> summary({String? bookId, String? toneId}) async {
    var downloadedChapters = 0;
    var downloadedBytes = 0;
    var encryptedChapters = 0;
    var encryptedBytes = 0;
    String? latestExportLabel;
    var latestExportAt = -1;
    for (final chapter in chapters.values) {
      if (bookId != null && chapter.bookId != bookId) continue;
      if (toneId != null && chapter.toneId != toneId) continue;
      downloadedChapters++;
      downloadedBytes += chapter.bytes;
      if (!chapter.plain || chapter.encryptedPath.isNotEmpty) {
        encryptedChapters++;
        encryptedBytes += chapter.plain
            ? chapter.encryptedBytes
            : chapter.bytes;
      }
      if (chapter.plain &&
          chapter.targetLabel.isNotEmpty &&
          chapter.cachedAt >= latestExportAt) {
        latestExportAt = chapter.cachedAt;
        latestExportLabel = chapter.targetLabel;
      }
    }
    return AudioDownloadSummary(
      downloadedChapters: downloadedChapters,
      downloadedBytes: downloadedBytes,
      encryptedChapters: encryptedChapters,
      encryptedBytes: encryptedBytes,
      latestExportLabel: latestExportLabel,
    );
  }

  @override
  Future<List<CachedAudioEncryptedBook>> encryptedBooks() async {
    final grouped = <String, List<CachedAudioChapter>>{};
    for (final chapter in chapters.values) {
      if (chapter.plain && chapter.encryptedPath.isEmpty) continue;
      final key = '${chapter.bookId}|${chapter.toneId}';
      grouped.putIfAbsent(key, () => []).add(chapter);
    }
    return [
      for (final entry in grouped.entries)
        CachedAudioEncryptedBook(
          bookId: entry.value.first.bookId,
          toneId: entry.value.first.toneId,
          title: '测试书',
          toneName: 'toneA',
          cover: '',
          chapters: entry.value,
        ),
    ];
  }

  @override
  Future<void> removeEncryptedChapter(
    String itemId, {
    required String toneId,
  }) async {
    final key = '$itemId|$toneId';
    final chapter = chapters[key];
    if (chapter == null) return;
    if (chapter.plain) {
      chapters[key] = CachedAudioChapter(
        bookId: chapter.bookId,
        itemId: chapter.itemId,
        toneId: chapter.toneId,
        title: chapter.title,
        index: chapter.index,
        keyHex: chapter.keyHex,
        bytes: chapter.bytes,
        filePath: chapter.filePath,
        cachedAt: chapter.cachedAt,
        durationMs: chapter.durationMs,
        plain: true,
        targetLabel: chapter.targetLabel,
      );
    } else {
      chapters.remove(key);
    }
    changes.value++;
  }

  @override
  Future<void> clearEncryptedCache({String? bookId, String? toneId}) async {
    chapters.removeWhere(
      (_, chapter) =>
          (bookId == null || chapter.bookId == bookId) &&
          (toneId == null || chapter.toneId == toneId) &&
          !chapter.plain,
    );
    changes.value++;
  }

  @override
  Future<int> totalBytes() async =>
      chapters.values.fold<int>(0, (sum, chapter) => sum + chapter.bytes);
}

class _RecordingDownloader extends AudioDownloader {
  _RecordingDownloader({required AudioDownloadStore store})
    : super(store: store);

  List<Chapter>? lastChapters;
  List<AudioDownloadTask>? published;

  @override
  Future<void> enqueue({
    required CachedAudioBook book,
    required List<Chapter> chapters,
  }) async {
    lastChapters = chapters;
    final tasks = published;
    if (tasks != null) value = tasks;
  }
}

void main() {
  late Directory temp;
  late _StubStore store;
  late AudioDownloader downloader;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fqapp-audio-section-');
    store = _StubStore(temp);
    downloader = AudioDownloader(
      store: store,
      resolve: (bookId, itemId, toneId) async => throw StateError('本用例不触发真实下载'),
    );
  });

  tearDown(() async {
    temp.deleteSync(recursive: true);
    await Future<void>.delayed(Duration.zero);
  });

  CachedAudioChapter cached(
    String itemId, {
    int bytes = 1024,
    bool plain = false,
    String targetLabel = '',
    int cachedAt = 1,
  }) => CachedAudioChapter(
    bookId: 'book',
    itemId: itemId,
    toneId: 'toneA',
    title: '第$itemId章',
    index: 0,
    keyHex: plain ? '' : '00112233445566778899aabbccddeeff',
    bytes: bytes,
    filePath: plain
        ? 'content://com.android.externalstorage.documents/document/'
              'primary%3AMusic%2F$itemId.m4a'
        : '${temp.path}${Platform.pathSeparator}$itemId.m4a',
    cachedAt: cachedAt,
    plain: plain,
    targetLabel: targetLabel,
  );

  Widget harness({Widget? child, AudioDownloader? active}) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child:
            child ??
            AudioOfflineSection(
              bookId: 'book',
              title: '测试书',
              cover: '',
              toneId: 'toneA',
              chapters: [
                Chapter(itemId: '1', title: '第1章', volumeName: ''),
                Chapter(itemId: '2', title: '第2章', volumeName: ''),
              ],
              downloader: active ?? downloader,
              store: store,
            ),
      ),
    ),
  );

  testWidgets('shows the empty state and offers the whole-book download', (
    tester,
  ) async {
    await tester.pumpWidget(harness());
    await tester.pump();

    expect(find.text('离线音频'), findsOneWidget);
    expect(find.text('尚未缓存加密音频'), findsOneWidget);
    expect(find.text('下载剩余 2 集音频'), findsOneWidget);
    // 没有加密缓存时不提供删除。
    expect(
      find.byKey(const Key('audio_offline_remove_encrypted')),
      findsNothing,
    );
    expect(find.byKey(const Key('audio_offline_range')), findsOneWidget);
  });

  testWidgets('plain exports are not counted as encrypted audio', (
    tester,
  ) async {
    store.chapters['1|toneA'] = cached(
      '1',
      plain: true,
      targetLabel: '我不是戏神-主播：导演：辰羽/001 第1章.m4a',
    );
    await tester.pumpWidget(harness());
    await tester.pump();
    await tester.pump();

    expect(find.text('尚未缓存加密音频'), findsOneWidget);
    expect(find.text('已下载加密音频 1 / 2 集'), findsNothing);
    expect(
      find.byKey(const Key('audio_offline_remove_encrypted')),
      findsNothing,
    );
  });

  testWidgets('reports how many chapters and how much space are on disk', (
    tester,
  ) async {
    store.chapters['1|toneA'] = cached('1', bytes: 3 * 1024 * 1024);
    await tester.pumpWidget(harness());
    await tester.pump();
    await tester.pump();

    expect(find.text('已下载加密音频 1 / 2 集'), findsOneWidget);
    expect(find.text('加密缓存占用：3.0 MB'), findsOneWidget);
    expect(find.text('下载剩余 1 集音频'), findsOneWidget);
    expect(
      find.byKey(const Key('audio_offline_remove_encrypted')),
      findsOneWidget,
    );
  });

  testWidgets('shows the newest exported path as file name plus folder', (
    tester,
  ) async {
    store.chapters['1|toneA'] = cached(
      '1',
      plain: true,
      targetLabel: '我不是戏神-主播：导演：辰羽/001 第1章.m4a',
      cachedAt: 2,
    );
    store.chapters['2|toneA'] = cached(
      '2',
      plain: true,
      targetLabel: '我不是戏神-主播：导演：辰羽/002 第2章.m4a',
      cachedAt: 3,
    );
    await tester.pumpWidget(harness());
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('audio_offline_export_file')), findsOneWidget);
    expect(find.text('已导出：002 第2章.m4a'), findsOneWidget);
    expect(find.text('目录：我不是戏神-主播：导演：辰羽'), findsOneWidget);
  });

  testWidgets('custom range only downloads the chapters inside it', (
    tester,
  ) async {
    final recording = _RecordingDownloader(store: store);
    await tester.pumpWidget(harness(active: recording));
    await tester.pump();

    await tester.tap(find.byKey(const Key('audio_offline_range')));
    await tester.pumpAndSettle();
    expect(find.text('选择集数范围'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('audio_offline_range_from')),
      '2',
    );
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_to')),
      '2',
    );
    await tester.tap(find.byKey(const Key('audio_offline_range_confirm')));
    await tester.pumpAndSettle();

    expect(recording.lastChapters?.map((chapter) => chapter.itemId), ['2']);
  });

  testWidgets('custom range progress uses the selected chapter count', (
    tester,
  ) async {
    final recording = _RecordingDownloader(store: store)
      ..published = [
        const AudioDownloadTask(
          bookId: 'book',
          itemId: '2',
          toneId: 'toneA',
          title: '第2章',
          index: 1,
          status: AudioDownloadStatus.downloading,
        ),
        const AudioDownloadTask(
          bookId: 'book',
          itemId: '3',
          toneId: 'toneA',
          title: '第3章',
          index: 2,
          status: AudioDownloadStatus.downloading,
        ),
      ];
    await tester.pumpWidget(
      harness(
        active: recording,
        child: AudioOfflineSection(
          bookId: 'book',
          title: '测试书',
          cover: '',
          toneId: 'toneA',
          chapters: [
            Chapter(itemId: '1', title: '第1章', volumeName: ''),
            Chapter(itemId: '2', title: '第2章', volumeName: ''),
            Chapter(itemId: '3', title: '第3章', volumeName: ''),
          ],
          downloader: recording,
          store: store,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('audio_offline_range')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_from')),
      '2',
    );
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_to')),
      '3',
    );
    await tester.tap(find.byKey(const Key('audio_offline_range_confirm')));
    await tester.pumpAndSettle();

    // 分母是本次选中的 2 集，而不是全书 3 集。
    expect(find.text('正在下载 0 / 2 集'), findsOneWidget);

    await store.saveChapter(cached('2'));
    await tester.pump();
    await tester.pump();

    expect(find.text('正在下载 1 / 2 集'), findsOneWidget);
  });

  testWidgets('custom range includes an encrypted chapter for export', (
    tester,
  ) async {
    store.chapters['10|toneA'] = cached('10');
    final recording = _RecordingDownloader(store: store);
    final chapters = [
      for (var i = 1; i <= 10; i++)
        Chapter(itemId: '$i', title: '第$i章', volumeName: ''),
    ];
    await tester.pumpWidget(
      harness(
        active: recording,
        child: AudioOfflineSection(
          bookId: 'book',
          title: '测试书',
          cover: '',
          toneId: 'toneA',
          chapters: chapters,
          downloader: recording,
          store: store,
          plainExportReadyOverride: true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('下载 9 集 · 导出 1 集'), findsOneWidget);

    await tester.tap(find.byKey(const Key('audio_offline_range')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_from')),
      '1',
    );
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_to')),
      '10',
    );
    await tester.tap(find.byKey(const Key('audio_offline_range_confirm')));
    await tester.pumpAndSettle();

    expect(recording.lastChapters?.map((chapter) => chapter.itemId), [
      '1',
      '2',
      '3',
      '4',
      '5',
      '6',
      '7',
      '8',
      '9',
      '10',
    ]);
  });

  testWidgets('plain-only exports do not block re-downloading a range', (
    tester,
  ) async {
    for (var i = 1; i <= 9; i++) {
      store.chapters['$i|toneA'] = cached('$i');
    }
    for (var i = 10; i <= 20; i++) {
      store.chapters['$i|toneA'] = cached('$i', plain: true);
    }
    final recording = _RecordingDownloader(store: store);
    final chapters = [
      for (var i = 1; i <= 21; i++)
        Chapter(itemId: '$i', title: '第$i章', volumeName: ''),
    ];
    await tester.pumpWidget(
      harness(
        active: recording,
        child: AudioOfflineSection(
          bookId: 'book',
          title: '测试书',
          cover: '',
          toneId: 'toneA',
          chapters: chapters,
          downloader: recording,
          store: store,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('已下载加密音频 9 / 21 集'), findsOneWidget);

    await tester.tap(find.byKey(const Key('audio_offline_range')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_from')),
      '10',
    );
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_to')),
      '20',
    );
    await tester.tap(find.byKey(const Key('audio_offline_range_confirm')));
    await tester.pumpAndSettle();

    expect(recording.lastChapters?.map((chapter) => chapter.itemId), [
      '10',
      '11',
      '12',
      '13',
      '14',
      '15',
      '16',
      '17',
      '18',
      '19',
      '20',
    ]);
  });

  testWidgets('custom range rejects an invalid range', (tester) async {
    await tester.pumpWidget(harness());
    await tester.pump();

    await tester.tap(find.byKey(const Key('audio_offline_range')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('audio_offline_range_from')),
      '0',
    );
    await tester.tap(find.byKey(const Key('audio_offline_range_confirm')));
    await tester.pump();

    expect(find.text('范围需在 1-2 内，且起始不大于结束'), findsOneWidget);
  });

  testWidgets(
    'deleting encrypted audio asks for confirmation and calls the store',
    (tester) async {
      store.chapters['1|toneA'] = cached('1');
      await tester.pumpWidget(harness());
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byKey(const Key('audio_offline_remove_encrypted')));
      await tester.pumpAndSettle();
      expect(find.text('删除加密音频'), findsWidgets);

      await tester.tap(
        find.byKey(const Key('audio_offline_remove_encrypted_confirm')),
      );
      await tester.pump();
      await tester.pump();

      expect(store.chapters.containsKey('1|toneA'), isFalse);
      expect(find.text('尚未缓存加密音频'), findsOneWidget);
    },
  );

  testWidgets('the chapter cache sheet renders the audio section it is given', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        child: ChapterCacheSheet(
          book: CachedBook(
            id: 'book',
            title: '测试书',
            cover: '',
            chapters: [Chapter(itemId: '1', title: '第1章', volumeName: '')],
          ),
          currentIndex: 0,
          cache: MemoryChapterCache(),
          loader: (chapter) async => '',
          extraSection: const Text('离线音频占位'),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('离线音频占位'), findsOneWidget);
    expect(find.text('离线下载'), findsOneWidget);
    expect(find.text('正文缓存'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('离线音频占位')).dy,
      lessThan(tester.getTopLeft(find.text('正文缓存')).dy),
    );
  });
}
