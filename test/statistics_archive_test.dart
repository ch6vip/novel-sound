import 'dart:io';
import 'package:fl_chart/fl_chart.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reading_statistics_page.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/settings/settings_archive_page.dart';

import 'support/app_ui_host.dart';

/// Regression coverage for the statistics route moved onto the Wenku8 archive
/// shell: the archive sections render and the rhythm chart keeps its day
/// selection behaviour.
void main() {
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('fqapp-statistics-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('统计页以档案分区呈现，节律图可选日期', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(const MaterialApp(home: ReadingStatisticsPage()));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsArchivePage), findsOneWidget);
    expect(find.text('阅读总览'), findsOneWidget);

    final list = find.byKey(const ValueKey('reading-statistics-list'));
    await tester.scrollUntilVisible(
      find.text('阅读节律'),
      200,
      scrollable: find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first,
    );
    expect(find.text('阅读节律'), findsOneWidget);
    final chart = find.byKey(const ValueKey('misc-reading-rhythm-gesture'));
    await tester.ensureVisible(chart);
    await tester.pumpAndSettle();
    expect(chart, findsOneWidget);

    final today = DateTime.now();
    final todayLabel = '${today.year}年${today.month}月${today.day}日';
    expect(find.text(todayLabel), findsOneWidget);

    // Tapping the middle of the trace moves the selected day away from today.
    await tester.tap(chart);
    await tester.pump();
    expect(find.text(todayLabel), findsNothing);
  });

  testWidgets('Expressive statistics switches period and selects a day', (
    t,
  ) async {
    final style = AppThemeStyleStore()..value = AppThemeStyle.expressive;
    addTearDown(style.dispose);
    addTearDown(() => t.pumpWidget(const SizedBox.shrink()));
    await t.runAsync(
      () => LibraryStore.instance.accumulateReadTime(
        'stats',
        'book',
        600,
        at: DateTime.now(),
      ),
    );
    await t.pumpWidget(
      AppUiHost(store: style, home: const ReadingStatisticsPage()),
    );
    await t.pumpAndSettle();
    final chart = find.byType(BarChart);
    await Scrollable.ensureVisible(t.element(chart), alignment: .65);
    await t.pumpAndSettle();
    final bars = t.widget<BarChart>(chart).data.barGroups;
    expect(bars, hasLength(7));
    expect(bars.last.barRods.single.toY, greaterThan(0));
    final rect = t.getRect(chart);
    await t.tapAt(rect.centerLeft + Offset(rect.width / 14, 0));
    await t.pumpAndSettle();
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, now.day - 6);
    expect(
      find.text('${first.year}年${first.month}月${first.day}日'),
      findsOneWidget,
    );
    await t.tap(find.text('近 30 天').hitTestable().first);
    await t.pumpAndSettle();
    expect(t.widget<BarChart>(chart).data.barGroups, hasLength(30));
    await t.tap(find.text('趋势').hitTestable().first);
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('misc-reading-rhythm-gesture')),
      findsOneWidget,
    );
  });

  testWidgets('当前文库展示本机藏书与有阅读记录', (tester) async {
    await tester.runAsync(
      () => ShelfStore.instance.add(
        MediaItem(
          id: 'shelf-book',
          title: '书架里的书',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      ),
    );
    await tester.runAsync(
      () => LibraryStore.instance.accumulateReadTime('read-book', 'book', 120),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(const MaterialApp(home: ReadingStatisticsPage()));
    await tester.pumpAndSettle();

    final overview = find.textContaining('当前文库 · ');
    await tester.scrollUntilVisible(
      overview,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('reading-statistics-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(overview, findsOneWidget);
    expect(_metricValue(tester, 'mine-metric-shelf'), '1');
    expect(
      _metricValue(tester, 'mine-metric-reading'),
      '0',
      reason: '孤立时长不算现存历史',
    );
  });

  testWidgets('统一阅读记录在各主题支持搜索和三种排序', (tester) async {
    await tester.runAsync(() async {
      final now = DateTime.now();
      for (var index = 0; index < 6; index++) {
        final id = 'statistics-book-$index';
        final opened = now.subtract(Duration(days: index));
        await LibraryStore.instance.addHistory({
          'id': id,
          'bookId': id,
          'title': index == 0 ? 'Needle book' : 'Book $index',
          'author': index == 0 ? 'Target Author' : 'Author $index',
          'cover': '',
          'kind': 'book',
          'time': opened.millisecondsSinceEpoch,
        });
        await LibraryStore.instance.accumulateReadTime(
          id,
          'book',
          60.0 * (index + 1),
          at: opened,
        );
      }
    });
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    final style = AppThemeStyleStore()..value = AppThemeStyle.archive;
    addTearDown(style.dispose);
    await tester.pumpWidget(AppUiHost(store: style, home: const MinePage()));
    await tester.pumpAndSettle();
    final all = find.byKey(const Key('mine-recent-all'));
    await tester.ensureVisible(all);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(find.text('阅读记录'), findsOneWidget);
    expect(find.byKey(const ValueKey('reading-rank-sort')), findsOneWidget);
    final search = find.byKey(const ValueKey('reading-rank-search')).first;
    await tester.enterText(search, 'target author');
    await tester.pumpAndSettle();
    expect(find.text('Needle book'), findsOneWidget);
    expect(find.byKey(const ValueKey('reading-rank-no-match')), findsNothing);

    // Literal matching treats regex metacharacters as ordinary text.
    await tester.enterText(search, '[');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reading-rank-no-match')), findsOneWidget);
    expect(find.text('没有匹配的阅读记录'), findsOneWidget);
    await tester.enterText(search, '');
    await tester.pumpAndSettle();

    for (final theme in const [
      AppThemeStyle.classic,
      AppThemeStyle.minimal,
      AppThemeStyle.archive,
    ]) {
      style.value = theme;
      await tester.pumpAndSettle();
      expect(find.text('读得最多'), findsNothing);
      expect(find.byKey(const ValueKey('reading-rank-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('reading-rank-sort')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    final sort = find.byKey(const ValueKey('reading-rank-sort'));
    expect(
      tester.widget<DropdownButton<ReadingRankSort>>(sort).value,
      ReadingRankSort.recent,
    );
    expect(
      tester.getTopLeft(find.text('Needle book')).dy,
      lessThan(tester.getTopLeft(find.text('Book 1')).dy),
    );
    for (final option in [ReadingRankSort.duration, ReadingRankSort.title]) {
      await tester.tap(sort);
      await tester.pumpAndSettle();
      final label = find.text(option.label).hitTestable();
      expect(label, findsOneWidget);
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(
        tester.widget<DropdownButton<ReadingRankSort>>(sort).value,
        option,
      );
      final first = option == ReadingRankSort.duration ? 'Book 5' : 'Book 1';
      expect(
        tester.getTopLeft(find.text(first)).dy,
        lessThan(tester.getTopLeft(find.text('Book 3')).dy),
      );
      expect(find.text('共 6 条'), findsOneWidget);
    }
  });
}

/// The numeric value inside one statistics metric, found by its stable key.
String? _metricValue(WidgetTester tester, String key) {
  final metric = find.byKey(ValueKey(key));
  final texts = tester.widgetList<Text>(
    find.descendant(
      of: metric,
      matching: find.byWidgetPredicate((widget) => widget is Text),
    ),
  );
  return texts
      .map((text) => text.data)
      .firstWhere((data) => data != null && RegExp(r'^\d+$').hasMatch(data));
}
