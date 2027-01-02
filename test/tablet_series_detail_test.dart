import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/series_detail/series_detail_hero.dart';

import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

void main() {
  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('tablet-series-');
    Hive.init(directory.path);
    await ShelfStore.instance.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> mount(
    WidgetTester tester,
    Size size, {
    double scale = 1,
    Brightness brightness = Brightness.light,
    ValueChanged<int>? onPlay,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final style = AppThemeStyleStore()..value = AppThemeStyle.classic;
    addTearDown(style.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(brightness, style: AppThemeStyle.classic),
        builder: (context, child) => AppUiScope(
          store: style,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              padding: const EdgeInsets.only(left: 12, right: 12, bottom: 16),
            ),
            child: child!,
          ),
        ),
        home: SeriesDetailPage(
          seriesId: 'series-1',
          historyStore: MemoryReaderStore(),
          initialDetail: seriesDetailFixture(
            episodeCount: 36,
            intro: '用于验证左右独立滚动的简介。' * 12,
            originalBook: const SeriesRelateBook(id: 'book-1', title: '原著小说'),
          ),
          episodes: [
            for (var i = 0; i < 36; i++) chapterAt(i, disabled: i == 5),
          ],
          startIndex: 11,
          commentLoader: (_) async => commentsFixture(),
          onPlayEpisode: onPlay,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final (size, brightness, scale) in [
    (const Size(800, 600), Brightness.light, 1.0),
    (const Size(1280, 800), Brightness.dark, 1.0),
    (const Size(1024, 768), Brightness.dark, 1.8),
  ]) {
    testWidgets('平板详情双栏布局与选集 $size $scale', (tester) async {
      final plays = <int>[];
      await mount(
        tester,
        size,
        brightness: brightness,
        scale: scale,
        onPlay: plays.add,
      );
      expect(
        find.byKey(const ValueKey('series-detail-tablet-columns')),
        findsOneWidget,
      );
      expect(
        tester.widget<SeriesDetailHero>(find.byType(SeriesDetailHero)).tablet,
        isTrue,
      );
      final left = find.byKey(const ValueKey('series-detail-content'));
      final right = find.byKey(const ValueKey('series-detail-tablet-episodes'));
      expect(
        tester.getRect(left).right,
        lessThanOrEqualTo(tester.getRect(right).left),
      );
      final coverY = tester
          .getTopLeft(find.byKey(const ValueKey('series-detail-title')))
          .dy;
      await tester.drag(right, const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('series-detail-title'))).dy,
        coverY,
      );
      await tester.drag(right, const Offset(0, 500));
      await tester.pumpAndSettle();
      final disabled = find.byKey(const ValueKey('series-episode-5'));
      await tester.ensureVisible(disabled);
      await tester.pumpAndSettle();
      await tester.tap(disabled);
      expect(plays, isEmpty);
      final episode = find.byKey(const ValueKey('series-episode-12'));
      await tester.ensureVisible(episode);
      await tester.pumpAndSettle();
      await tester.tap(episode);
      expect(plays, [12]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('平板详情旋转恢复手机单栏', (tester) async {
    await mount(tester, const Size(1280, 800));
    expect(
      find.byKey(const ValueKey('series-detail-tablet-columns')),
      findsOneWidget,
    );
    tester.view.physicalSize = const Size(600, 900);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('series-detail-tablet-columns')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('series-detail-content')), findsOneWidget);
    expect(
      tester.widget<SeriesDetailHero>(find.byType(SeriesDetailHero)).tablet,
      isFalse,
    );
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('series-detail-tablet-columns')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
