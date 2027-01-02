import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/media_history_store.dart';

import 'support/fakes.dart' show completeReaderIo;

void main() {
  final store = LibraryStore.instance;
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('fqapp-history-edit-');
    Hive.init(directory.path);
    await store.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> seed(WidgetTester tester) async {
    await tester.runAsync(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await store.addHistory({
        'id': 'shared',
        'kind': 'book',
        'title': '山海小说',
        'author': '小说作者',
        'chapterId': 'chapter-12',
        'lastChapterTitle': '第十二章',
        'position': 23.0,
        'time': now,
      });
      final audio = scopedHistoryStore(store, 'audio');
      await audio.addHistory({
        'id': 'shared',
        'kind': 'audio',
        'title': '山海听书',
        'author': '听书作者',
        'chapterId': 'track-7',
        'chapterTitle': '第七集',
        'position': 85.0,
        'time': now - 60000,
      });
      await store.addHistory({
        'id': 'unrelated',
        'kind': 'book',
        'title': '保留的小说',
        'episode': 3,
        'time': now - 120000,
      });
      await scopedHistoryStore(store, 'manga').addHistory({
        'id': 'comic',
        'kind': 'manga',
        'title': '保留的漫画',
        'episode': 5,
        'time': now - 180000,
      });
      await store.accumulateReadTime('shared', 'book', 840);
      await audio.accumulateReadTime('shared', 'audio', 120);
    });
  }

  Future<void> openHistory(
    WidgetTester tester, {
    AppThemeStyle style = AppThemeStyle.classic,
    Brightness brightness = Brightness.light,
    double textScale = 1,
  }) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await completeReaderIo(tester, Hive.close);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(brightness, style: style),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const MinePage(),
      ),
    );
    await tester.pumpAndSettle();
    final all = find.byKey(const Key('mine-recent-all'));
    await tester.ensureVisible(all);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(find.text('阅读记录'), findsOneWidget);
    expect(find.text('读得最多'), findsNothing);
  }

  Future<void> enterSearch(WidgetTester tester, String query) async {
    await tester.enterText(
      find.byKey(const ValueKey('reading-rank-search')),
      query,
    );
    await tester.pumpAndSettle();
  }

  Future<void> confirmBatchDelete(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('mine-history-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    await completeReaderIo(tester, store.drainWritesForTesting);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mine-history-undo')), findsOneWidget);
  }

  testWidgets('连同时长删除只影响所选媒体，不删除同 ID 小说', (tester) async {
    await seed(tester);
    await openHistory(tester);
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('山海听书'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('mine-history-delete-with-time')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    await completeReaderIo(tester, store.drainWritesForTesting);
    await tester.pumpAndSettle();
    expect(
      store.historySnapshot().map((entry) => entry['title']),
      contains('山海小说'),
    );
    expect(
      store.historySnapshot().map((entry) => entry['title']),
      isNot(contains('山海听书')),
    );
    expect(store.readTimeSnapshot().keys, ['shared']);
    expect(find.byKey(const Key('mine-history-undo')), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets('经典主题 $brightness 撤销文字和提示条对比度至少为 4.5', (tester) async {
      await seed(tester);
      await openHistory(tester, brightness: brightness);
      await tester.tap(find.text('管理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('山海听书'));
      await tester.pumpAndSettle();
      await confirmBatchDelete(tester);
      final label = tester.renderObject<RenderParagraph>(find.text('撤销'));
      final foreground = label.text.style!.color!;
      final background = tester
          .widget<Material>(
            find
                .descendant(
                  of: find.byType(SnackBar),
                  matching: find.byType(Material),
                )
                .first,
          )
          .color!;
      final fg =
          Color.alphaBlend(foreground, background).computeLuminance() + .05;
      final bg = background.computeLuminance() + .05;
      expect(fg > bg ? fg / bg : bg / fg, greaterThanOrEqualTo(4.5));
    });
  }

  testWidgets('搜索及分类后的全选只删除对应小说，撤销保留同 ID 听书和进度', (tester) async {
    await seed(tester);
    final before = store.historySnapshot();
    final times = store.readTimeSnapshot();
    await openHistory(tester);
    await enterSearch(tester, '山海');
    await tester.tap(find.byKey(const Key('mine-recent-book-filter')));
    await tester.pumpAndSettle();
    expect(find.text('山海小说'), findsOneWidget);
    expect(find.text('山海听书'), findsNothing);
    expect(find.text('保留的小说'), findsNothing);
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await confirmBatchDelete(tester);

    expect(store.historySnapshot(), hasLength(3));
    expect(
      store.historySnapshot().map((entry) => entry['title']),
      unorderedEquals(['山海听书', '保留的小说', '保留的漫画']),
    );
    expect(store.readTimeSnapshot(), times);
    expect(find.text('山海小说'), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    await completeReaderIo(tester, store.drainWritesForTesting);
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.historySnapshot(), before);
    expect(store.readTimeSnapshot(), times);
    expect(find.text('山海小说'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索结果批删可跨媒体撤销，不影响未匹配的作品和时长', (tester) async {
    await seed(tester);
    final before = store.historySnapshot();
    final times = store.readTimeSnapshot();
    await openHistory(tester);
    await enterSearch(tester, '山海');
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await confirmBatchDelete(tester);
    expect(
      store.historySnapshot().map((entry) => entry['title']),
      unorderedEquals(['保留的小说', '保留的漫画']),
    );
    expect(store.readTimeSnapshot(), times);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    await completeReaderIo(tester, store.drainWritesForTesting);
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.historySnapshot(), before);
    expect(store.readTimeSnapshot(), times);
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理支持取消全选和取消删除，不改动持久化记录', (tester) async {
    await seed(tester);
    final before = store.historySnapshot();
    final times = store.readTimeSnapshot();
    await openHistory(tester);
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('取消全选'), findsOneWidget);
    await tester.tap(find.text('取消全选'));
    await tester.pumpAndSettle();
    expect(find.text('全选'), findsOneWidget);
    await tester.tap(find.text('山海小说'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('mine-history-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(store.historySnapshot(), before);
    expect(store.readTimeSnapshot(), times);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('管理'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读器遮住历史页时不读快照，返回只刷新一次并保留筛选排序及选择', (tester) async {
    await seed(tester);
    await openHistory(tester);
    await enterSearch(tester, '山海');
    final sort = find.byKey(const ValueKey('reading-rank-sort'));
    await tester.tap(sort);
    await tester.pumpAndSettle();
    await tester.tap(find.text('阅读时长').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('山海小说'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);

    final navigator = Navigator.of(tester.element(find.text('已选 1 条')));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('阅读器覆盖页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('阅读器覆盖页'), findsOneWidget);
    expect(find.byKey(const ValueKey('reading-rank-search')), findsNothing);
    final reads = store.historySnapshotBuilds;
    for (var index = 0; index < 5; index++) {
      await tester.runAsync(
        () => store.accumulateReadTime('shared', 'book', 60),
      );
      await tester.pump(const Duration(milliseconds: 350));
    }
    await tester.runAsync(
      () => scopedHistoryStore(store, 'audio').addHistory({
        'id': 'shared',
        'kind': 'audio',
        'title': '山海听书新章节',
        'chapterId': 'track-8',
        'position': 99.0,
        'time': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.historySnapshotBuilds, reads, reason: '不透明路由下，时长与历史通知只标记待刷新');

    navigator.pop();
    await tester.pumpAndSettle();
    expect(store.historySnapshotBuilds, reads + 1);
    expect(find.text('已选 1 条'), findsOneWidget);
    expect(find.text('山海听书新章节'), findsOneWidget);
    expect(find.text('19分钟'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('reading-rank-search')))
          .controller!
          .text,
      '山海',
    );
    expect(
      tester.widget<DropdownButton<ReadingRankSort>>(sort).value,
      ReadingRankSort.duration,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('隐藏期间删除的选择返回后移除，取消确认和离页后不再刷新', (tester) async {
    await seed(tester);
    await openHistory(tester);
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('山海小说'));
    await tester.pumpAndSettle();
    final navigator = Navigator.of(tester.element(find.text('已选 1 条')));
    unawaited(
      navigator.push<void>(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const Scaffold(body: Text('阅读器覆盖页')),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final reads = store.historySnapshotBuilds;
    await tester.runAsync(() => store.removeHistoryEntry('shared', 'book'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.historySnapshotBuilds, reads);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(store.historySnapshotBuilds, reads + 1);
    expect(find.text('已选 0 条'), findsOneWidget);
    expect(find.text('山海小说'), findsNothing);
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('mine-history-delete')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('山海听书'));
    await tester.pumpAndSettle();
    final beforeCancel = store.historySnapshot();
    await tester.tap(find.byKey(const Key('mine-history-delete')));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => store.accumulateReadTime('audio:shared', 'audio', 60),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);
    expect(find.text('山海听书'), findsOneWidget);
    expect(find.text('3分钟'), findsOneWidget);
    expect(store.historySnapshot(), beforeCancel);

    await tester.runAsync(
      () => store.accumulateReadTime('audio:shared', 'audio', 60),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    final disposedReads = store.historySnapshotBuilds;
    await tester.runAsync(
      () => store.accumulateReadTime('audio:shared', 'audio', 60),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.historySnapshotBuilds, disposedReads);
    expect(tester.takeException(), isNull);
  });

  for (final clearStats in [true, false]) {
    final title = clearStats ? '清空阅读统计' : '清空历史';
    testWidgets('设置中确认$title 后重开数据库仅清除选定的数据', (tester) async {
      await seed(tester);
      final history = store.historySnapshot();
      final times = store.readTimeSnapshot();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await completeReaderIo(tester, Hive.close);
      });
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();
      final data = find.byKey(const ValueKey('settings-entry-数据与同步'));
      await tester.scrollUntilVisible(
        data.hitTestable(),
        150,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('categories')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(data);
      await tester.pumpAndSettle();
      final action = find.text(title);
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清空'));
      await tester.pumpAndSettle();
      await completeReaderIo(tester, store.drainWritesForTesting);
      await tester.pumpAndSettle();
      expect(find.text('已清空'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await completeReaderIo(tester, Hive.close);
      await tester.runAsync(() async {
        Hive.init(directory.path);
        await store.init();
      });
      expect(store.historySnapshot(), clearStats ? history : isEmpty);
      expect(store.readTimeSnapshot(), clearStats ? isEmpty : times);
      final stats = ReadingStats.from(
        history: store.historySnapshot(),
        readTime: store.readTimeSnapshot(),
        estimateMissingReadTime: store.estimateMissingReadTime,
      );
      expect(stats.totalMinutes, clearStats ? 0 : 16);
      expect(tester.takeException(), isNull);
    });
  }

  for (final style in AppThemeStyle.values) {
    testWidgets('统一历史管理在 ${style.name} 窄屏深色大字号下可操作', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await seed(tester);
      await openHistory(
        tester,
        style: style,
        brightness: Brightness.dark,
        textScale: 1.8,
      );
      await enterSearch(tester, '山海');
      final audio = find.byKey(const Key('mine-recent-audio-filter'));
      await tester.ensureVisible(audio);
      await tester.pumpAndSettle();
      await tester.tap(audio);
      await tester.pumpAndSettle();
      expect(find.text('山海听书'), findsOneWidget);
      expect(find.text('山海小说'), findsNothing);
      await tester.tap(find.text('管理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('取消全选'), findsOneWidget);
      await tester.tap(find.text('取消全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('管理'), findsOneWidget);
      expect(store.historySnapshot(), hasLength(4));
      expect(tester.takeException(), isNull);
    });
  }
}
